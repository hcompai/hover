import AppKit
import ApplicationServices
import ScreenCaptureKit

/// Browser windows no model sees: private windows, and those whose open tab is one of `HiddenSites`. Read again at
/// every look, since the same window shows one page now and another a moment later. A window that cannot be read is hidden.
enum HiddenWindows {
    struct Look {
        /// The hidden windows on screen, with the process of each.
        var hidden: [CGWindowID: pid_t] = [:]
        /// Every window of a browser on screen, and each browser's frontmost one.
        var browsers: Set<CGWindowID> = []
        var top: [pid_t: CGWindowID] = [:]

        func only(_ pid: pid_t) -> Look { Look(hidden: hidden.filter { $0.value == pid }, browsers: browsers, top: top) }
    }

    enum Engine { case safari, firefox, other }
    /// `part`: a menu, a bubble or a dialog, which shows no page of its own.
    private enum Verdict { case visible, hidden, part }

    static func look() -> Look {
        var look = Look()
        #if os(Linux)
            // AT-SPI does not tie its windows to X's: none could be told visible, and every browser would be blanked out.
            return look
        #endif
        var engines: [pid_t: Engine] = [:]
        for app in NSWorkspace.shared.runningApplications { engines[app.processIdentifier] = engine(app) }
        guard !engines.isEmpty else { return look }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var windows: [pid_t: [(id: CGWindowID, page: Bool)]] = [:]
        for info in list {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, engines[pid] != nil, let id = info[kCGWindowNumber as String] as? CGWindowID,
                let b = info[kCGWindowBounds as String] as? [String: CGFloat]
            else { continue }
            let normal = info[kCGWindowLayer as String] as? Int == 0
            windows[pid, default: []].append((id, normal && (b["Width"] ?? 0) >= 300 && (b["Height"] ?? 0) >= 300))
            look.browsers.insert(id)
            if normal, look.top[pid] == nil { look.top[pid] = id }
        }
        for (pid, mine) in windows {
            let read = verdicts(pid, engines[pid] ?? .other, among: Set(mine.map(\.id)))
            // One large enough to hold a page that Accessibility does not list has just opened: not known yet.
            let all = mine.map { ($0.id, read?[$0.id] ?? (read == nil || $0.page ? .hidden : .part)) }
            guard all.contains(where: { $0.1 == .hidden }) else { continue }
            // A menu or a bubble may belong to the hidden window.
            for (id, verdict) in all where verdict != .visible { look.hidden[id] = pid }
        }
        return look
    }

    /// What is in front, when Holo may not see it: a hidden app, or a hidden window of a browser.
    static var front: String? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let name = app.localizedName ?? "an app"
        if HiddenApps.hides(app.bundleIdentifier) { return name }
        return hidesTop(of: app) ? "a private or sensitive page in \(name)" : nil
    }

    static func hidesTop(of app: NSRunningApplication) -> Bool {
        guard engine(app) != nil else { return false }
        let look = look()
        return look.top[app.processIdentifier].map { look.hidden[$0] != nil } ?? false
    }

    static func hides(_ window: AXUIElement) -> Bool {
        #if os(Linux)
            return false
        #endif
        guard let pid = AXRead.pid(window), let app = NSRunningApplication(processIdentifier: pid), let engine = engine(app) else { return false }
        return verdict(window, id: id(of: window) ?? 0, engine) == .hidden
    }

    /// The place in this app that only the user may use (SensitivePlace): a password manager, or a page of `HiddenSites`. Nil for what is
    /// hidden for another reason, a private window or a page that cannot be read.
    static func sensitivePlace(in app: NSRunningApplication?) -> SensitivePlace? {
        guard let app, !app.isTerminated else { return nil }
        if HiddenApps.hides(app.bundleIdentifier), HiddenApps.hides(app.bundleIdentifier, in: HiddenApps.passwordManagers) {
            return SensitivePlace(name: app.localizedName ?? "this app", isSite: false, pid: app.processIdentifier)
        }
        guard let engine = engine(app) else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, timeout)
        guard let window = AXRead.node(root, kAXFocusedWindowAttribute) ?? AXRead.node(root, kAXMainWindowAttribute) else { return nil }
        AXUIElementSetMessagingTimeout(window, timeout)
        let id = id(of: window)
        var address = AXRead.string(window, kAXDocumentAttribute)
        if engine == .other { address = Self.address(page: address, bar: id.flatMap { chromeBar(of: window, id: $0) }) }
        if address.isEmpty, engine != .other {
            guard let id, addressBar(of: window, id: id, title: AXRead.string(window, kAXTitleAttribute), engine) == .hidden,
                lock.withLock({ pages[id]?.hidden }) == true
            else { return nil }
            address = lock.withLock { bars[id] }.map { AXRead.string($0, kAXValueAttribute) } ?? ""
        } else if !HiddenSites.hides(address) {
            return nil
        }
        let host = HiddenSites.hides(address) ? HiddenSites.host(of: address) : nil
        return SensitivePlace(name: host.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 }, isSite: true, pid: app.processIdentifier)
    }

    // MARK: reading

    static func engine(_ app: NSRunningApplication) -> Engine? {
        let bundle = app.bundleIdentifier ?? ""
        if bundle.hasPrefix("com.apple.Safari"), !bundle.contains("WebApp") { return .safari }
        if bundle.hasPrefix("org.mozilla.") || bundle == "app.zen-browser.zen" { return .firefox }
        return BackgroundTarget.chromium.contains(bundle) || Browser.isBrowser(app.localizedName ?? "") ? .other : nil
    }

    private static let timeout: Float = 0.25

    /// nil when the browser does not answer.
    private static func verdicts(_ pid: pid_t, _ engine: Engine, among onScreen: Set<CGWindowID>) -> [CGWindowID: Verdict]? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        guard let windows = AXRead.attr(app, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        var out: [CGWindowID: Verdict] = [:]
        for window in windows {
            guard let id = id(of: window), onScreen.contains(id) else { continue }
            out[id] = verdict(window, id: id, engine)
        }
        return out
    }

    private static func verdict(_ window: AXUIElement, id: CGWindowID, _ engine: Engine) -> Verdict {
        AXUIElementSetMessagingTimeout(window, timeout)
        let names = [kAXTitleAttribute, kAXDocumentAttribute, kAXSubroleAttribute, kAXIdentifierAttribute]
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(window, names as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &values) == .success,
            let list = values as? [Any], list.count == names.count
        else { return .hidden }
        // Without its title or its page, nothing says that the window may be seen.
        guard !unreadable(list[0]), !unreadable(list[1]) else { return .hidden }
        let text = list.map { $0 as? String ?? "" }
        if Preferences.hidePrivateWindows, isPrivate(title: text[0]) { return .hidden }
        #if os(Windows)
            if Preferences.hidePrivateWindows, PrivateWindows.mayBe(window, id: id) { return .hidden }
        #endif
        // Chrome and the browsers built on it give the page's address on the window itself.
        if !text[1].isEmpty {
            let bar = engine == .other && !HiddenSites.hides(text[1]) ? chromeBar(of: window, id: id) : nil
            return HiddenSites.hides(address(page: text[1], bar: bar)) ? .hidden : .visible
        }
        switch engine {
        case .safari where !text[3].hasPrefix("SafariWindow"): return .part
        case .firefox where text[2] != kAXStandardWindowSubrole: return .part
        case .other where text[2] != kAXStandardWindowSubrole: return .part
        case .other: return HiddenSites.hides(address(page: "", bar: chromeBar(of: window, id: id))) ? .hidden : .visible
        case .safari, .firefox: return addressBar(of: window, id: id, title: text[0], engine)
        }
    }

    /// An error in place of a value, unless it says that there is none.
    static func unreadable(_ value: Any) -> Bool {
        let value = value as CFTypeRef
        var error = AXError.success
        guard CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetValue(value as! AXValue, .axError, &error) else { return false }
        return error != .noValue && error != .attributeUnsupported
    }

    /// The address that decides, of the page's and the one in Chrome's address bar: whichever is hidden from Holo.
    static func address(page: String, bar: String?) -> String {
        guard !HiddenSites.hides(page), let bar, HiddenSites.hides(bar) else { return page }
        return bar
    }

    /// What Chrome's address bar says, unless the user is typing there. For up to a second after an address is opened in a new tab, the page is
    /// drawn while the window still gives the address of the empty tab: the bar has the right one. Nil in a window without a bar.
    private static func chromeBar(of window: AXUIElement, id: CGWindowID) -> String? {
        let now = ProcessInfo.processInfo.systemUptime
        var (bar, missed) = lock.withLock { (bars[id], barless[id]) }
        if bar.map({ AXRead.attr($0, kAXRoleAttribute) == nil }) ?? true {
            if let missed, now - missed < 1 { return nil }
            bar = findBar(in: window, .other)
            lock.withLock {
                bars[id] = bar
                barless[id] = bar == nil ? now : nil
            }
        }
        guard let bar, AXRead.attr(bar, kAXFocusedAttribute) as? Bool != true else { return nil }
        return AXRead.string(bar, kAXValueAttribute)
    }

    /// Safari and Firefox: the page is known from the address bar, which can also hold what the user is typing.
    private static func addressBar(of window: AXUIElement, id: CGWindowID, title: String, _ engine: Engine) -> Verdict {
        var bar = lock.withLock { bars[id] }
        if bar.map({ AXRead.attr($0, kAXRoleAttribute) == nil }) ?? true { bar = findBar(in: window, engine) }
        guard let bar, let address = AXRead.attr(bar, kAXValueAttribute) as? String else {
            // Firefox shows its address bar to Accessibility only once asked, and not while it is starting.
            if engine == .firefox, let pid = AXRead.pid(window) {
                AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            }
            return .hidden
        }
        let typing = AXRead.attr(bar, kAXFocusedAttribute) as? Bool == true || (!address.isEmpty && HiddenSites.host(of: address) == nil)
        return lock.withLock {
            bars[id] = bar
            // A hidden page stays the one open while the user types; an empty bar with another title is a new tab.
            let stays = typing && pages[id].map { $0.hidden && ($0.title == title || !address.isEmpty) } ?? false
            let hidden = stays || HiddenSites.hides(address)
            pages[id] = (title, hidden)
            return hidden ? .hidden : .visible
        }
    }

    private static func findBar(in window: AXUIElement, _ engine: Engine) -> AXUIElement? {
        var queue = [window], next = 0
        let deadline = ProcessInfo.processInfo.systemUptime + 0.5
        while next < queue.count, next < 500, ProcessInfo.processInfo.systemUptime < deadline {
            let node = queue[next]
            next += 1
            AXUIElementSetMessagingTimeout(node, timeout)
            let role = AXRead.string(node, kAXRoleAttribute)
            if role == "AXWebArea" { continue }
            if ["AXTextField", "AXComboBox"].contains(role) {
                let isBar =
                    switch engine {
                    case .safari: AXRead.string(node, kAXIdentifierAttribute) == "WEB_BROWSER_ADDRESS_AND_SEARCH_FIELD"
                    case .firefox: AXRead.string(node, "AXDOMIdentifier") == "urlbar-input"
                    case .other: (AXRead.attr(node, "AXDOMClassList") as? [String])?.contains("OmniboxViewViews") == true
                    }
                if isBar { return node }
            }
            queue.append(contentsOf: AXRead.attr(node, kAXChildrenAttribute) as? [AXUIElement] ?? [])
        }
        return nil
    }

    private static let lock = NSLock()
    private static var bars: [CGWindowID: AXUIElement] = [:]
    /// Chrome windows where no address bar was found, and when.
    private static var barless: [CGWindowID: TimeInterval] = [:]
    private static var pages: [CGWindowID: (title: String, hidden: Bool)] = [:]

    /// The window server's number of an Accessibility window. No public call gives it; without it, browsers stay hidden.
    private static func id(of window: AXUIElement) -> CGWindowID? {
        #if os(Windows) || os(Linux)
            return AXWindowID(window)
        #else
            typealias Call = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
            guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow") else { return nil }
            var id = CGWindowID(0)
            return unsafeBitCast(symbol, to: Call.self)(window, &id) == .success && id != 0 ? id : nil
        #endif
    }

    // MARK: private windows

    /// Browsers say it only in the window's title, in the user's language.
    static func isPrivate(title: String) -> Bool {
        // "Page - [InPrivate] - Microsoft Edge" on Windows.
        if title.contains(" [InPrivate] ") { return true }
        // "Page - Google Chrome (Incognito)". A named profile comes after a dash instead: "Page - Google Chrome - Work (H)".
        if title.range(of: #"[-–—] (Google Chrome|Chromium|Microsoft Edge|Brave|Vivaldi|Opera)( \w+)? ?[(（][^()（）]+[)）]$"#, options: .regularExpression) != nil
        {
            return true
        }
        // "Page, Private Browsing" in Safari, "Page — Private Browsing" in Firefox.
        let end = title.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " \"“”„「」«»\u{200e}\u{200f}\u{2068}\u{2069}"))
        return privateWords.contains { end.hasSuffix($0) } || end.hasPrefix("ท่องเว็บแบบส่วนตัวเรื่อง")
    }

    /// Safari's own words, then Firefox's where they differ.
    private static let privateWords = [
        "private browsing", "navigation privée", "privates surfen", "navegación privada", "navigazione privata", "privémodus",
        "navegação privada", "التصفح الخاص", "navegació privada", "anonymní procházení", "privat browser", "ιδιωτική περιήγηση",
        "yksityinen selaus", "גלישה פרטית", "गोपनीय ब्राउज़िंग", "privatno pretraživanje", "privát böngészés", "penelusuran pribadi",
        "プライベートブラウズ", "개인정보 보호 브라우징", "pelayaran peribadi", "privat nettlesing", "przeglądanie prywatne", "navigare privată",
        "частный доступ", "anonymné prezeranie", "zasebno brskanje", "privat surfning", "özel dolaşma", "приватний перегляд",
        "duyệt riêng tư", "无痕浏览", "私密瀏覽",
        "privater modus", "navigazione anonima", "privénavigatie", "navegação privativa", "プライベートブラウジング",
    ]
}

/// What a picture leaves out: the hidden apps, the hidden windows of browsers and, unless asked otherwise, Hover itself.
struct ScreenCover {
    let filter: SCContentFilter
    let apps: Set<pid_t>
    let windows: Set<CGWindowID>
    /// Hidden windows ScreenCaptureKit does not list yet: their whole app is left out.
    let unlisted: Set<CGWindowID>

    /// `app`: a picture of this app's windows only.
    init(_ display: SCDisplay, of content: SCShareableContent, hiding look: HiddenWindows.Look, own: Bool = true, only app: SCRunningApplication? = nil) {
        let listed = content.windows.filter { look.hidden[$0.windowID] != nil }
        let missing = Set(look.hidden.keys).subtracting(listed.map(\.windowID))
        if let app {
            let mine = listed.filter { $0.owningApplication?.processID == app.processID }
            filter = SCContentFilter(display: display, including: [app], exceptingWindows: mine)
            apps = []
            windows = Set(mine.map(\.windowID))
            unlisted = []
            return
        }
        let hiddenApps = HiddenApps.excluded(from: content, own: own)
        let late = Set(missing.compactMap { look.hidden[$0] })
        let out = hiddenApps + content.applications.filter { a in late.contains(a.processID) && !hiddenApps.contains { $0.processID == a.processID } }
        let pids = Set(out.map(\.processID))
        // An exception to an app that is left out would bring its window back.
        let alone = listed.filter { !pids.contains($0.owningApplication?.processID ?? 0) }
        filter = SCContentFilter(display: display, excludingApplications: out, exceptingWindows: alone)
        apps = pids
        windows = Set(alone.map(\.windowID))
        unlisted = missing
    }

    /// Nothing hidden now shows in a picture taken with this filter.
    func protects(_ look: HiddenWindows.Look) -> Bool {
        look.hidden.allSatisfy { windows.contains($0.key) || apps.contains($0.value) }
    }

    /// It also leaves out nothing that Holo may see again (a browser that moved on from a hidden page).
    func fits(_ look: HiddenWindows.Look) -> Bool {
        protects(look) && windows.allSatisfy { look.hidden[$0] != nil || !look.browsers.contains($0) }
            && (unlisted.isEmpty || unlisted.contains { look.hidden[$0] != nil })
    }
}
