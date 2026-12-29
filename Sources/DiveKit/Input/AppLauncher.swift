import AppKit

/// Resolves the requested application by name and opens it with LaunchServices.
public enum AppLauncher {
    static let aliases: [String: String] = [
        "chrome": "com.google.Chrome", "googlechrome": "com.google.Chrome", "谷歌浏览器": "com.google.Chrome",
        "safari": "com.apple.Safari", "finder": "com.apple.finder", "访达": "com.apple.finder",
        "terminal": "com.apple.Terminal", "终端": "com.apple.Terminal", "notes": "com.apple.Notes",
        "rappels": "com.apple.reminders", "calendrier": "com.apple.iCal", "raccourcis": "com.apple.shortcuts", "musique": "com.apple.Music",
        "excel": "com.microsoft.Excel", "备忘录": "com.apple.Notes", "systemsettings": "com.apple.systempreferences", "系统设置": "com.apple.systempreferences",
    ]

    /// What a user may call this app: its name, without its maker's, and the names above.
    static func names(of app: String) -> Set<String> {
        let url = resolveExact(app), id = url.flatMap(identifier)
        var names = Set([app, url?.deletingPathExtension().lastPathComponent].compactMap { $0 }.map(Agent.normalize))
        for maker in ["microsoft ", "google ", "adobe "] { names.formUnion(names.filter { $0.hasPrefix(maker) }.map { String($0.dropFirst(maker.count)) }) }
        if let id { names.formUnion(aliases.filter { $0.value == id }.keys) }
        return names.filter { !$0.isEmpty }
    }

    static func normalize(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: ".app", with: "")
    }

    /// How well an app's name fits a normalized query, best first: the name, whole words of it, its start, the start of one
    /// of its words. "word" is Microsoft Word, never Passwords.
    static func fit(_ name: String, _ query: String) -> Int? {
        if normalize(name) == query { return 0 }
        let words = name.split { $0 == " " || $0 == "-" }.map { normalize(String($0)) }
        let ends = words.indices.map { words[$0...].joined() }
        if words.indices.contains(where: { i in words.indices[i...].contains { words[i...$0].joined() == query } }) { return 1 }
        if normalize(name).hasPrefix(query) { return 2 }
        return ends.contains { $0.hasPrefix(query) } ? 3 : nil
    }
}

#if !os(Windows)
    extension AppLauncher {
        /// The bundle identifier of an installed app.
        static func identifier(_ app: URL) -> String? {
            #if os(Linux)
                return NSWorkspace.identifier(ofProgram: app.path)
            #else
                return Bundle(url: app)?.bundleIdentifier
            #endif
        }

        public static func resolve(_ query: String) -> URL? {
            let q = normalize(query)
            if let id = aliases[q], let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { return url }
            if q.contains("."), let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: query) { return url }
            let roots = [
                "/Applications", "/System/Applications", "/System/Applications/Utilities",
                "/Applications/Utilities", NSHomeDirectory() + "/Applications",
            ]
            var best: (url: URL, fit: Int)?
            for root in roots {
                let items = (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: root), includingPropertiesForKeys: nil)) ?? []
                for url in items where url.pathExtension == "app" {
                    let bundle = Bundle(url: url)
                    var names = [url.deletingPathExtension().lastPathComponent]
                    for key in ["CFBundleDisplayName", "CFBundleName"] {
                        if let n = bundle?.object(forInfoDictionaryKey: key) as? String { names.append(n) }
                        if let n = bundle?.localizedInfoDictionary?[key] as? String { names.append(n) }
                    }
                    guard let fit = names.compactMap({ Self.fit($0, q) }).min(), fit < best?.fit ?? .max else { continue }
                    best = (url, fit)
                }
            }
            return best?.url
        }

        /// Only an exact name or alias match (for requests handled without the model).
        public static func resolveExact(_ query: String) -> URL? {
            let q = normalize(query)
            guard q.count >= 2 else { return nil }
            if let id = aliases[q], let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { return url }
            let roots = [
                "/Applications", "/System/Applications", "/System/Applications/Utilities",
                "/Applications/Utilities", NSHomeDirectory() + "/Applications",
            ]
            for root in roots {
                let items = (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: root), includingPropertiesForKeys: nil)) ?? []
                for url in items where url.pathExtension == "app" {
                    let bundle = Bundle(url: url)
                    var names = [url.deletingPathExtension().lastPathComponent]
                    for key in ["CFBundleDisplayName", "CFBundleName"] {
                        if let n = bundle?.object(forInfoDictionaryKey: key) as? String { names.append(n) }
                        if let n = bundle?.localizedInfoDictionary?[key] as? String { names.append(n) }
                    }
                    if names.map(normalize).contains(q) { return url }
                }
            }
            return nil
        }

        /// Opens or activates the app and waits up to 6 s for it to be frontmost.
        @MainActor public static func open(_ query: String) async throws -> String {
            guard let url = resolve(query) else { throw InputError("No installed app matches \"\(query)\".") }
            let name = url.deletingPathExtension().lastPathComponent
            let id = identifier(url)
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
            for _ in 0..<60 {
                if let id, NSWorkspace.shared.frontmostApplication?.bundleIdentifier == id {
                    // A just-launched app may still be opening its first window.
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    return "\(name) is frontmost"
                }
                if let id { NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.activate() }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            return "\(name) launched but is not frontmost yet"
        }
    }
#endif
