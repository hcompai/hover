#if os(Windows)
    import AppKit
    import ApplicationServices

    /// Private windows, as the browsers tell them on Windows. Chrome gives an Incognito window the very title of an ordinary one: only the
    /// button of the profile says it, in the user's language. Firefox gives its private windows a place of their own in the taskbar.
    /// A window that has not said what it is yet is taken for a private one.
    enum PrivateWindows {
        private struct Known { let pid: pid_t; var isPrivate: Bool; var since: TimeInterval, sure: Bool, looked: TimeInterval }
        private static let lock = NSLock()
        nonisolated(unsafe) private static var known: [CGWindowID: Known] = [:]

        static func mayBe(_ window: AXUIElement, id: CGWindowID) -> Bool {
            guard let pid = AXRead.pid(window), let app = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else { return true }
            let now = ProcessInfo.processInfo.systemUptime, old = lock.withLock { known[id] }.flatMap { $0.pid == pid ? $0 : nil }
            // A window stays what it was opened as.
            if let old, old.sure || now - old.looked < 1 { return old.isPrivate }
            let since = old?.since ?? now
            let found: Bool?
            if app.hasPrefix("org.mozilla.") || app == "app.zen-browser.zen" {
                found = appOfWindow(id).map(isPrivate(app:))
            } else {
                found = button(in: window).map { isPrivate(button: $0, ofChrome: app == "com.google.Chrome" || app.hasPrefix("com.microsoft.")) }
            }
            // An app window of Chrome's has no such button. It has said nothing after a moment: it is private if another one of that
            // browser is, since the two share a program.
            let guess = now - since < 3 || lock.withLock { known.values.contains { $0.pid == pid && $0.sure && $0.isPrivate } }
            let made = Known(pid: pid, isPrivate: found ?? guess, since: since, sure: found != nil, looked: now)
            lock.withLock {
                if known.count > 300 { known = known.filter { now - $0.value.looked < 600 } }
                known[id] = made
            }
            return made.isPrivate
        }

        static func isPrivate(app: String) -> Bool { app.contains("PrivateBrowsing") }

        /// `button`: what the button of the profile says: "Incognito", or the name of a profile.
        static func isPrivate(button: String, ofChrome: Bool) -> Bool {
            let said = plain(button)
            return words.contains { said.contains($0) } || !ofChrome && others.contains { said.contains($0) }
        }
        private static func plain(_ text: String) -> String {
            text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        }

        /// What stays the same in the button of an Incognito window of Chrome 150, read in each of its languages.
        private static let words = [
            "incognito", "inkognito", "incògnit", "navigation privée", "anônima", "anónima", "anonymní", "анонімн", "инкогнито", "gizli mod",
            "ανώνυμη περιήγηση",
            "シークレット", "المتخفي", "אנונימי", "ẩn danh", "ไม่ระบุตัวตน", "시크릿", "गुप्त", "无痕", "無痕", "anonimn", "без архивирања", "samaran",
            "ማንነት የማያሳውቅ", "ಅಜ್ಞಾತ", "છૂપો", "ছদ্মবেশী", "ناشناس", "అజ్ఞాత", "மறைநிலை", "അദൃശ്യ", "dirisha fiche", "پوشیدگی", "inprivate",
        ].map(plain)
        /// The browsers built on Chrome that say it in words a profile of Chrome may be called by.
        private static let others = ["private", "privé", "privat", "privad", "privat", "プライベート", "приватн", "隐私", " tor"].map(plain)

        /// Nil when there is none, or it is not drawn yet.
        private static func button(in window: AXUIElement) -> String? {
            var queue = [window], next = 0
            let deadline = ProcessInfo.processInfo.systemUptime + 0.4
            while next < queue.count, next < 400, ProcessInfo.processInfo.systemUptime < deadline {
                let node = queue[next]
                next += 1
                AXUIElementSetMessagingTimeout(node, 0.25)
                if AXRead.string(node, kAXRoleAttribute) == "AXWebArea" { continue }
                if (AXRead.attr(node, "AXDOMClassList") as? [String])?.contains(where: { $0.hasSuffix("AvatarToolbarButton") }) == true {
                    let name = [kAXTitleAttribute, kAXDescriptionAttribute].lazy.map { AXRead.string(node, $0) }.first { !$0.isEmpty }
                    return name
                }
                queue.append(contentsOf: AXRead.attr(node, kAXChildrenAttribute) as? [AXUIElement] ?? [])
            }
            return nil
        }
    }
#endif
