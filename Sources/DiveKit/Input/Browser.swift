import AppKit

/// The user's own browser (macOS default for https), so Hover never reaches for another one.
public enum Browser {
    /// Browser apps by display name, folded to lowercase without spaces.
    static let known: Set<String> = [
        "safari", "googlechrome", "chrome", "firefox", "arc", "microsoftedge", "edge", "brave",
        "bravebrowser", "opera", "vivaldi", "orion", "chromium", "zen", "dia",
    ]

    public static func isBrowser(_ name: String) -> Bool {
        known.contains(name.lowercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: ".app", with: ""))
    }

    /// The default browser's display name, e.g. "Google Chrome".
    public static func defaultName() -> String? {
        guard let url = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!) else { return nil }
        #if os(Windows)
            return AppLauncher.displayName(url)
        #elseif os(Linux)
            return NSWorkspace.name(ofProgram: url.path)
        #else
            let bundle = Bundle(url: url)
            return (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? url.deletingPathExtension().lastPathComponent
        #endif
    }

    @MainActor public static var frontmostIsBrowser: Bool {
        NSWorkspace.shared.frontmostApplication?.localizedName.map(isBrowser) ?? false
    }

    /// The browser in front, else the user's default one when it runs.
    @MainActor static func running() -> NSRunningApplication? {
        if frontmostIsBrowser { return NSWorkspace.shared.frontmostApplication }
        guard let url = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!), let id = AppLauncher.identifier(url)
        else { return nil }
        return NSRunningApplication.runningApplications(withBundleIdentifier: id).first
    }

    /// "youtube.com" → https://youtube.com; anything that is not a URL → nil.
    public static func url(_ address: String) -> URL? {
        let t = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.contains(" "), t.contains(".") || t.hasPrefix("http") else { return nil }
        return URL(string: t.hasPrefix("http://") || t.hasPrefix("https://") ? t : "https://" + t)
    }

    /// App links can hand control to an unrelated process. Background navigation
    /// is scoped to the selected browser and HTTP(S) pages.
    static func backgroundURL(_ address: String) -> URL? {
        if let scheme = URL(string: address)?.scheme, !["http", "https"].contains(scheme.lowercased()) { return nil }
        guard let page = url(address), let host = page.host, !host.isEmpty else { return nil }
        return page
    }

    /// Holo asked for a browser the user did not name: use theirs instead.
    public static func substitute(_ app: String, request: String) -> String? {
        guard isBrowser(app), let mine = defaultName(), mine.lowercased() != app.lowercased(),
            !request.lowercased().contains(app.lowercased())
        else { return nil }
        return mine
    }
}
