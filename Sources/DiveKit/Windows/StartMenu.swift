#if os(Windows)
    import AppKit
    import CHoverWin
    import Foundation

    /// What the Start menu offers: programs and store apps, under the names the user sees, in their language.
    enum StartMenu {
        struct App: Equatable {
            let name: String, id: String
            /// Empty for a store app.
            let program: String

            /// Names a store app to the code that expects an address.
            static let scheme = "hover-app"
            var url: URL {
                if !program.isEmpty { return URL(fileURLWithPath: program) }
                var c = URLComponents()
                c.scheme = Self.scheme; c.host = "open"; c.path = "/" + id
                return c.url!
            }
        }

        private static let lock = NSLock()
        nonisolated(unsafe) private static var known: (at: TimeInterval, apps: [App])?

        /// Read again after a minute: an app may just have been installed.
        static func apps() -> [App] {
            let now = ProcessInfo.processInfo.systemUptime
            if let known = lock.withLock({ known }), now - known.at < 60 { return known.apps }
            let list = AppScript.text(hv_apps()).split(separator: "\n").compactMap { line -> App? in
                let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                guard parts.count == 3, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
                // Help pages, websites and uninstallers are in the menu too.
                let target = parts[2].lowercased()
                if parts[1] == "Microsoft.Windows.Explorer" { return App(name: parts[0], id: parts[1], program: NSWorkspace.explorer) }
                // Shortcuts to a folder open it with Explorer.
                if target.hasSuffix("\\explorer.exe") { return nil }
                // Some of Windows' own have a number for a target, and no program.
                if target.hasPrefix("::{") { return App(name: parts[0], id: parts[1], program: "") }
                guard target.isEmpty ? parts[1].contains("!") || !parts[1].lowercased().contains("://") : target.hasSuffix(".exe") || target.hasSuffix(".msc")
                else {
                    return nil
                }
                guard target.range(of: #"\\(unins\w*|uninstall\w*|setup)\.exe$"#, options: .regularExpression) == nil else { return nil }
                return App(name: parts[0], id: parts[1], program: parts[2])
            }
            lock.withLock { known = (now, list) }
            return list
        }

        static func app(_ url: URL) -> App? {
            url.scheme == App.scheme
                ? apps().first { "/" + $0.id == url.path } : apps().first { !$0.program.isEmpty && URL(fileURLWithPath: $0.program) == url }
        }
    }

    /// The programs of this PC, for the user to choose one: how Hover knows it, and its name.
    public enum InstalledApps {
        public static func all() -> [(id: String, name: String)] {
            StartMenu.apps().compactMap { app in AppLauncher.identifier(app.url).map { ($0, app.name) } }
        }
        public static func name(_ url: URL) -> String { AppLauncher.displayName(url) }
    }

    extension AppLauncher {
        /// The names people say, and what they are called in a Start menu.
        private static let said: [String: [String]] = [
            "chrome": ["googlechrome"], "edge": ["microsoftedge"], "finder": ["fileexplorer", "explorateurdefichiers", "explorer"],
            "explorer": ["fileexplorer", "explorateurdefichiers"], "systemsettings": ["settings", "paramètres"], "control panel": ["panneaudeconfiguration"],
            "textedit": ["notepad", "bloc-notes"], "calculator": ["calculatrice"], "notepad": ["bloc-notes"], "store": ["microsoftstore"],
            "vscode": ["visualstudiocode"], "mail": ["outlook"], "terminal": ["windowsterminal"],
        ]

        static func identifier(_ app: URL) -> String? {
            app.scheme == StartMenu.App.scheme ? "app." + app.path.dropFirst() : NSWorkspace.identifier(ofProgram: app.path)
        }
        static func displayName(_ app: URL) -> String { StartMenu.app(app)?.name ?? NSWorkspace.name(ofProgram: app.path) }

        private static func queries(_ query: String) -> [String] {
            let q = normalize(query.lowercased().hasSuffix(".exe") ? String(query.dropLast(4)) : query)
            return [q] + (said[q] ?? [])
        }

        public static func resolve(_ query: String) -> URL? {
            let apps = StartMenu.apps()
            for q in queries(query) {
                if let best = apps.compactMap({ app in fit(app.name, q).map { (app, $0) } }).min(by: { ($0.1, $0.0.name.count) < ($1.1, $1.0.name.count) }) {
                    return best.0.url
                }
            }
            return aliases[normalize(query)].flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
        }

        /// Only an exact name or alias match (for requests handled without the model).
        public static func resolveExact(_ query: String) -> URL? {
            let wanted = queries(query)
            guard wanted[0].count >= 2 else { return nil }
            return StartMenu.apps().first { wanted.contains(normalize($0.name)) }?.url
        }

        /// Opens or activates the app and waits up to 6 s for it to be frontmost.
        @MainActor public static func open(_ query: String) async throws -> String {
            guard let url = resolve(query) else { throw InputError("No installed app matches \"\(query)\".") }
            let name = displayName(url), before = NSWorkspace.shared.frontmostApplication?.processIdentifier
            var wanted: (NSRunningApplication) -> Bool = { $0.processIdentifier != before }
            if StartMenu.app(url)?.program == NSWorkspace.explorer {
                // It always runs, for the taskbar and the desktop: what is asked for is a window with a folder.
                for i in 0..<60 {
                    if NSWorkspace.shared.showsFolder { return "\(name) is frontmost" }
                    if i % 30 == 0 { NSWorkspace.shared.showFolder() }
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
                return "\(name) launched but is not frontmost yet"
            }
            if let app = StartMenu.app(url), app.program.isEmpty, let open = NSRunningApplication.running(app: app.id) {
                // Opened again, it would only get another window.
                open.activate()
                wanted = { $0 == open }
            } else if let app = StartMenu.app(url),
                app.program.isEmpty || identifier(url).map({ NSRunningApplication.runningApplications(withBundleIdentifier: $0) })?.isEmpty != false
            {
                let id = Array(app.id.utf16) + [0]
                let pid = await Task.detached { hv_app_open(id) }.value
                guard pid >= 0 else { throw InputError("Windows could not open \(name).") }
                // A store app's window can belong to a host process; a program can hand over to one that was running.
                let program = app.program
                wanted = { front in
                    Int64(front.processIdentifier) == pid || front.processIdentifier != before
                        || (!program.isEmpty && front.bundleIdentifier == NSWorkspace.identifier(ofProgram: program))
                }
                if program.isEmpty, pid > 0, Int64(before ?? 0) == pid { return "\(name) is frontmost" }
            } else {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                _ = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
                let id = identifier(url)
                wanted = { $0.bundleIdentifier == id }
            }
            for i in 0..<60 {
                if let front = NSWorkspace.shared.frontmostApplication, front != .current, wanted(front) {
                    // A just-launched app may still be opening its first window.
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    return "\(name) is frontmost"
                }
                if i % 10 == 9, let id = identifier(url) { NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.activate() }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            return "\(name) launched but is not frontmost yet"
        }
    }
#endif
