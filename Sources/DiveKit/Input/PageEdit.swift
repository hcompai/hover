import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Text for a web page whose editor cannot be read, in a browser or in an app that is a page of its own (WebShell): Google
/// Docs draws its page itself and takes keys through a tiny hidden element, and a page can stay closed to Accessibility.
/// The text goes to the caret after Hover's own click in the page, and the model is told to check it on the screenshot.
@MainActor struct PageEdit {
    /// Hover's last click in a page, while nothing since then could have moved the focus out of the page.
    struct Click {
        let pid: pid_t
        let window: AXUIElement?
        let point: CGPoint
    }

    /// What has the keyboard focus in the browser.
    enum Focus: Equatable {
        /// A field that can be read: the usual checks apply.
        case field
        /// An editable element nobody sees, which only takes the keys.
        case hidden
        /// Nothing, or only the page's outer frame: Accessibility does not show the page.
        case unreadable
        /// The page itself, with no field focused.
        case page
        /// A button, a link…: keys would press it or run a page shortcut.
        case other
        case secure
    }

    enum Decision: Equatable { case usual, type, refuse(String) }

    let pid: pid_t
    let window: AXUIElement?
    let text: String
    let append: Bool
    /// Select everything first: only when no focus can be read (`focusUnreadable`), where Holo sees the field on the screenshot.
    var replace = false

    /// No accessibility tree (Linux with `HOVER_AX` off): Holo still sees the screenshot, but which element has the keys can't be
    /// read, so the keys go where Holo clicked, as in a game.
    static var focusUnreadable: Bool {
        #if os(Linux)
            !accessibilityOn
        #else
            false
        #endif
    }

    nonisolated static let typed =
        "Typed, but this page does not let Hover read its text back. Check the screenshot. Do not type it again unless it is missing."
    /// Said once for the same words: an effect Hover cannot read must not be repeated by reflex.
    nonisolated static let again =
        "Not typed again: you just typed these words here. Look for them on the screenshot. If they really are missing, write them once more."
    nonisolated static func repeats(_ text: String, last: String?) -> Bool { text.count > 3 && text == last }
    nonisolated static let replaceUnseen =
        "Nothing typed: Hover cannot see what is selected in this page, and replacing could erase the whole document. "
        + "Select the text to replace, check the selection on the screenshot, then write without replace and without x and y."
    nonisolated static let lineBreak = "Nothing typed: this page cannot be read, and a line break could send the text. Write one line at a time."

    /// `canvas`: Google Docs, Slides or Sheets. `clicked`: Hover clicked in this page and nothing moved the focus since.
    /// `app`: the page is an app's own window. There a shortcut opens a new file or message: the click is not the only way in.
    nonisolated static func decide(
        _ focus: Focus, clicked: Bool, canvas: Bool, app: Bool = false, mode: WriteEvidence.Mode, text: String
    ) -> Decision {
        switch focus {
        case .secure: return .refuse(WriteEvidence.blocked)
        case .field, .other: return .usual
        case .page: guard clicked, canvas else { return .usual }
        case .unreadable: guard clicked else { return .usual }
        case .hidden: guard clicked || canvas else { return app ? .usual : .refuse(WriteEvidence.conflict) }
        }
        if mode == .replace { return .refuse(replaceUnseen) }
        if !canvas, focus != .hidden {
            if text.contains(where: \.isNewline) { return .refuse(lineBreak) }
            if !app, let why = WriteEvidence.leaves(text, oneLine: true, page: true) { return .refuse(why) }
        }
        return .type
    }

    /// Google's editors, by the page's address or the window's title (the same words in every language).
    nonisolated static func isCanvas(url: String, title: String) -> Bool {
        if !url.isEmpty {
            return URL(string: url).map {
                $0.host == "docs.google.com" && $0.path.range(of: "^/(document|presentation|spreadsheets)/", options: .regularExpression) != nil
            }
                ?? false
        }
        return ["- Google Docs", "- Google Slides", "- Google Sheets"].contains { title.contains($0) }
    }

    /// A key sink: a few points across, or outside its window.
    nonisolated static func isHidden(_ field: CGRect, in window: CGRect?) -> Bool {
        field.width < 12 || field.height < 6 || window.map { !$0.isEmpty && !$0.intersects(field) } == true
    }

    /// Whether a shortcut leaves the focus where the click put it (selection, clipboard, undo and formatting do).
    nonisolated static func keepsFocus(_ keys: [String]) -> Bool {
        let main = keys.last { KeyMap.modifier($0) == nil }?.lowercased() ?? ""
        let modifiers = keys.compactMap { KeyMap.modifier($0)?.flag }
        // ⌘← and ⌘→ go back and forward when no text has the focus.
        if ["left", "right"].contains(main) { return modifiers.isEmpty || modifiers == [.maskShift] || modifiers == [.maskAlternate] }
        if ["up", "down", "home", "end", "delete", "backspace", "forwarddelete", "pageup", "pagedown", "return", "enter"].contains(main) {
            return !modifiers.contains(.maskControl) && !(modifiers.contains(.maskCommand) && modifiers.contains(.maskAlternate))
        }
        return modifiers.contains(.maskCommand) && !modifiers.contains(.maskAlternate) && ["a", "c", "x", "v", "z", "b", "i", "u"].contains(main)
    }

    /// Nil: the usual path decides (a field that can be read, another app, no click to go by).
    /// `log` gets what had the focus, whatever is decided.
    static func prepare(_ command: Command, intent: FieldText.Intent, click: Click?, log: ([String: Any]) -> Void) async throws -> Self? {
        let text: String, mode: WriteEvidence.Mode
        switch command {
        case .type(let s): (text, mode) = (s, .insert)
        case .typeReplacing(let s): (text, mode) = (s, .replace)
        case .typeAppending(let s): (text, mode) = (s, .append)
        default: return nil
        }
        guard let pid = intent.pid, let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier == pid else { return nil }
        if focusUnreadable {
            log(["focus": "unknown", "blind": true])
            if text.contains(where: \.isNewline) { throw InputError(lineBreak) }
            return Self(pid: pid, window: nil, text: text, append: mode == .append, replace: mode == .replace)
        }
        let shell = Browser.frontmostIsBrowser ? nil : WebShell.of(app)
        guard shell != nil || Browser.frontmostIsBrowser else { return nil }
        FieldText.exposeWebContent()
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.045)
        var now = look(pid)
        // Chrome needs a second or two to show a page the first time it is asked, and a moment to report the focus a
        // click just moved. Nothing is typed or refused before.
        let started = ProcessInfo.processInfo.systemUptime, exposure = AXTarget.exposure(pid)
        while true {
            let waited = ProcessInfo.processInfo.systemUptime - started
            let ready =
                switch now.focus {
                case .hidden, .secure: true
                case .field: intent.point.map { now.frame.contains($0) } ?? true || waited > 0.35
                case .page, .other: intent.point == nil || waited > 0.35
                case .unreadable: waited > 0.5 && started + waited > (exposure?.ready ?? 0)
                }
            if ready { break }
            try await Task.sleep(nanoseconds: 100_000_000)
            now = look(pid)
        }
        let window = AXRead.node(root, kAXFocusedWindowAttribute)
        let canvas = isCanvas(url: now.url, title: window.map { AXRead.string($0, kAXTitleAttribute) } ?? "")
        var clicked = false
        if let click, click.pid == pid, same(click.window, window), intent.point.map({ hypot($0.x - click.point.x, $0.y - click.point.y) <= 4 }) ?? true {
            clicked = inPage(click.point, pid: pid, window: window, app: shell != nil)
        }
        // A click on the page of a document always leaves the focus in the element that takes its keys, wherever that is.
        if clicked, canvas, now.focus == .field, let click, !now.frame.contains(click.point) { now.focus = .hidden }
        let decision = decide(now.focus, clicked: clicked, canvas: canvas, app: shell != nil, mode: mode, text: text)
        log([
            "focus": "\(now.focus)", "role": now.role, "shell": shell.map { "\($0)" } ?? "",
            "clicked": clicked, "canvas": canvas, "asked": exposure?.codes ?? "",
            "waitedMs": Int((ProcessInfo.processInfo.systemUptime - started) * 1000), "blind": decision == .type,
        ])
        switch decision {
        case .usual: return nil
        case .refuse(let why): throw InputError(why)
        case .type:
            // Chrome turns secure input on in password fields, readable or not.
            guard !IsSecureEventInputEnabled() else { throw InputError(WriteEvidence.blocked) }
            return Self(pid: pid, window: window, text: text, append: mode == .append)
        }
    }

    /// Before each few characters: the same window of the same app, and no field that must not get them.
    func isCurrent() -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid, !IsSecureEventInputEnabled() else { return false }
        if Self.focusUnreadable { return true }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.045)
        return Self.same(window, AXRead.node(root, kAXFocusedWindowAttribute))
    }

    private static func same(_ a: AXUIElement?, _ b: AXUIElement?) -> Bool {
        guard let a, let b else { return false }
        return CFEqual(a, b)
    }

    /// The focused element's kind and frame, and the address of the page around it.
    private static func look(_ pid: pid_t) -> (focus: Focus, role: String, frame: CGRect, url: String) {
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.045)
        guard let focused = AXRead.node(root, kAXFocusedUIElementAttribute).map(FieldText.takesKeys) else { return (.unreadable, "", .null, "") }
        let role = AXRead.string(focused, kAXRoleAttribute), subrole = AXRead.string(focused, kAXSubroleAttribute)
        // The outermost page: an editor's own frame has no address of its own.
        var url = "", inPage = false, node: AXUIElement? = focused
        let deadline = ProcessInfo.processInfo.systemUptime + 0.25
        for _ in 0..<40 {
            guard let e = node, ProcessInfo.processInfo.systemUptime < deadline else { break }
            if AXRead.string(e, kAXRoleAttribute) == "AXWebArea" {
                inPage = true
                if let address = AXRead.attr(e, kAXURLAttribute) as? URL { url = address.absoluteString }
            }
            node = AXRead.node(e, kAXParentAttribute)
        }
        if (role + subrole).range(of: "secure|password", options: [.regularExpression, .caseInsensitive]) != nil { return (.secure, role, .null, url) }
        if AXTarget.textRoles.contains(role) {
            let window = AXRead.node(focused, kAXWindowAttribute).flatMap(AXRead.rect)
            let frame = AXRead.rect(focused)
            // An element without a size is hidden too.
            guard inPage else { return (.field, role, frame ?? .null, url) }
            return (frame.map { isHidden($0, in: window) } ?? true ? .hidden : .field, role, frame ?? .null, url)
        }
        if role == "AXWebArea" { return (.page, role, .null, url) }
        if role.isEmpty || !inPage && ["AXScrollArea", "AXWindow", "AXGroup", "AXUnknown"].contains(role) { return (.unreadable, role, .null, url) }
        // Anything that is not a control counts as the page.
        return (AXTarget.actionRoles.contains(role) || !inPage ? .other : .page, role, .null, url)
    }

    /// The point is in the page, not on the browser's own toolbar or on a control of the page. `app`: the window is the page.
    private static func inPage(_ point: CGPoint, pid: pid_t, window: AXUIElement?, app: Bool) -> Bool {
        guard let hit = AXTarget.element(at: point, pid: pid), hit.pid == pid, !AXTarget.actionRoles.contains(hit.role) || AXTarget.textRoles.contains(hit.role)
        else { return false }
        var node: AXUIElement? = hit.ref
        let deadline = ProcessInfo.processInfo.systemUptime + 0.25
        for _ in 0..<40 {
            guard let e = node, ProcessInfo.processInfo.systemUptime < deadline else { break }
            let role = AXRead.string(e, kAXRoleAttribute)
            if role == "AXWebArea" { return true }
            if role == "AXToolbar" || role == "AXTabGroup" { return false }
            // A page that stays closed is one scroll area over most of the window, and in an app's own window only a group, or the
            // window itself.
            if role == "AXScrollArea" || app && ["AXGroup", "AXUnknown", "AXWindow"].contains(role),
                let area = AXRead.rect(e), let whole = window.flatMap(AXRead.rect),
                area.width * area.height > whole.width * whole.height / 2
            {
                return true
            }
            node = AXRead.node(e, kAXParentAttribute)
        }
        return false
    }
}
