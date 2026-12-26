import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Background mode: Hover works in one app while the user keeps their screen.
///
/// The agent sees only that app's windows (captured even when other windows cover them), and acts without
/// the real pointer or keyboard: controls are pressed and fields filled through Accessibility, keys go to
/// that app's process only. The user's pointer never moves, the app never comes to the front, and the user
/// can type and click in their own app meanwhile.
///
/// What macOS allows (measured on 20-21 Dec 2026): native apps, WebKit (Safari, Mail, Notes…) and Electron
/// apps answer Accessibility while in the background, and take keys sent to their process. Chrome and the
/// browsers built on it neither show their pages to Accessibility nor take input sent to a window that is
/// not in front: their pages need the foreground.
public struct BackgroundTarget: Sendable, Equatable {
    public var pid: pid_t
    public var name: String
    public var bundleID: String?

    public init(pid: pid_t, name: String, bundleID: String?) { self.pid = pid; self.name = name; self.bundleID = bundleID }

    @MainActor public init?(_ app: NSRunningApplication) {
        guard !app.isTerminated else { return nil }
        self.init(pid: app.processIdentifier, name: app.localizedName ?? "the app", bundleID: app.bundleIdentifier)
    }

    /// Browsers built on Chromium: their pages ignore background input and hide from Accessibility.
    static let chromium: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary", "com.google.Chrome.dev",
        "com.google.chrome.for.testing", "com.brave.Browser", "com.microsoft.edgemac", "company.thebrowser.Browser",
        "com.operasoftware.Opera", "com.vivaldi.Vivaldi", "org.chromium.Chromium",
    ]
    public var drivable: Bool { !Self.chromium.contains(bundleID ?? "") }

    @MainActor var available: Bool {
        guard drivable, !HiddenApps.hides(bundleID), let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
            bundleID == nil || app.bundleIdentifier == bundleID, !Self.screenLocked()
        else { return false }
        return windowsFrame() != nil
    }

    /// Behind the lock screen, Accessibility finds an app but nothing in its windows: clicks and fields miss, while keys
    /// still arrive (measured on 23 Dec 2026: 33 steps that jumbled a document).
    static func screenLocked(_ session: [String: Any]? = CGSessionCopyCurrentDictionary() as? [String: Any]) -> Bool {
        session?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }
    static let locked = "The Mac is locked, so I stopped. Unlock it and ask again."

    /// Why nothing can be done there, for the user.
    @MainActor var whyUnavailable: String {
        guard drivable else {
            return "\(name) works only in front: it ignores input in the background. For the web, name Safari, or let me take over the screen."
        }
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return "\(name) has quit, so I stopped." }
        if Self.screenLocked() { return Self.locked }
        return "I can't see a window of \(name): it is closed, minimized, hidden or on another desktop. Bring it back and ask again."
    }

    /// The union of the app's normal windows on screen that Holo may see, in global points (top-left origin).
    public func windowsFrame() -> CGRect? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let hidden = HiddenWindows.look().hidden
        var union: CGRect?
        for w in list where (w[kCGWindowOwnerPID as String] as? Int32) == pid && (w[kCGWindowLayer as String] as? Int) == 0 {
            if let n = w[kCGWindowNumber as String] as? CGWindowID, hidden[n] != nil { continue }
            guard let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
            let r = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            guard r.width > 60, r.height > 60 else { continue }
            union = union.map { $0.union(r) } ?? r
        }
        return union
    }

    /// The app's frontmost normal window (for events tagged with it).
    func windowNumber() -> Int64 {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let w = list.first { ($0[kCGWindowOwnerPID as String] as? Int32) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }
        return Int64(w?[kCGWindowNumber as String] as? Int ?? 0)
    }
}

/// Input sent to one process: it never touches the real pointer or the app in front.
@MainActor enum ProcessInput {
    static let source = CGEventSource(stateID: .privateState)

    static func post(_ e: CGEvent?, to target: BackgroundTarget, window: Int64) {
        guard let e else { return }
        e.setIntegerValueField(.eventSourceUserData, value: InputDriver.tag)
        // The window under the "pointer" is the target's: some apps check it before taking a mouse event.
        if window != 0 {
            e.setIntegerValueField(CGEventField(rawValue: 91)!, value: window)
            e.setIntegerValueField(CGEventField(rawValue: 92)!, value: window)
        }
        e.postToPid(target.pid)
    }

    static func press(_ keys: [String], to target: BackgroundTarget, count: Int = 1) async throws {
        let key = try KeyPress.resolve(
            keys, layouts: .now(keyboardType: source?.keyboardType ?? UInt32(LMGetKbdType())), browser: Browser.isBrowser(target.name))
        #if os(Windows)
            // Windows does not carry modifiers to a window that is not in front: Ctrl+S would type "s".
            guard key.text != nil || key.flags.isDisjoint(with: [.maskCommand, .maskControl, .maskAlternate, .maskShift]) else {
                throw InputError("Shortcuts do not reach \(target.name) in the background on Windows. Use its buttons and menus.")
            }
        #endif
        let window = target.windowNumber()
        for i in 0..<max(1, count) {
            try Task.checkCancellation()
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: source, virtualKey: key.code, keyDown: down)
                e?.flags = key.flags
                if let text = key.text { e?.type(text) }
                post(e, to: target, window: window)
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            if i < count - 1 { try? await Task.sleep(nanoseconds: 120_000_000) }
        }
        try? await Task.sleep(nanoseconds: 40_000_000)
    }

    static func type(_ text: String, lineBreak: LineBreak, to target: BackgroundTarget) async throws {
        let window = target.windowNumber()
        for stroke in lineBreak.strokes(text) {
            guard case .text(let line) = stroke else {
                if case .keys(let keys) = stroke { try await press(keys, to: target) }
                continue
            }
            for scalar in line.unicodeScalars {
                if Task.isCancelled { throw CancellationError() }
                for down in [true, false] {
                    let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                    e?.type(String(scalar))
                    post(e, to: target, window: window)
                }
                try? await Task.sleep(nanoseconds: 6_000_000)
            }
        }
    }

    static func click(_ p: CGPoint, count: Int, holding: [String] = [], to target: BackgroundTarget) async {
        let window = target.windowNumber()
        let flags = KeyMap.flags(holding)
        for i in 1...max(1, count) {
            for type in [CGEventType.leftMouseDown, .leftMouseUp] {
                let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: .left)
                e?.setIntegerValueField(.mouseEventClickState, value: Int64(i))
                e?.flags = flags
                post(e, to: target, window: window)
                try? await Task.sleep(nanoseconds: 30_000_000)
            }
        }
    }

    static func wheel(at p: CGPoint, dy: Int32, dx: Int32, to target: BackgroundTarget) {
        let e = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0)
        e?.location = p
        post(e, to: target, window: target.windowNumber())
    }
}

extension Executor {
    /// How a background click that reached no control starts its result.
    nonisolated static let noControl = "no control to press there"

    /// Runs one desktop command in the background target. Never falls back to the real pointer or keyboard:
    /// what cannot be done there fails with a reason Holo can act on.
    func executeInBackground(_ command: Command, frame: Frame, target: BackgroundTarget, witness: ClickWitness?) async throws -> String? {
        try Task.checkCancellation()
        guard target.available, background == target, !heldForVoice, !userInterrupted else { throw InputError("Background app unavailable.") }
        if let app = NSRunningApplication(processIdentifier: target.pid), HiddenWindows.hidesTop(of: app) {
            throw InputError("\(target.name) shows a private or sensitive page, hidden from you. Tell the user to do this part.")
        }
        let list = backgroundList
        switch command {
        case .type, .typeReplacing, .typeAppending: break
        default: backgroundField = nil; backgroundList = nil
        }
        switch command {
        case .open(let name):
            guard let url = AppLauncher.resolve(name) else { throw InputError("No installed app matches \"\(name)\".") }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            let app = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
            guard let next = BackgroundTarget(app) else { throw InputError("\(name) did not start.") }
            guard next.drivable else {
                throw InputError("\(next.name) cannot be used in the background (it ignores input while it is not in front). Tell the user.")
            }
            try Task.checkCancellation()
            background = next
            AXTarget.warm(next.pid)
            // A just-launched app may still be opening its first window.
            for _ in 0..<30 where next.windowsFrame() == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
            focus = nil
            return "\(next.name) is open in the background; the next screenshot shows only its windows"
        case .url(let address):
            guard let url = Browser.backgroundURL(address) else { throw InputError("Background navigation requires a web address.") }
            // A web page goes to the target app if it is a browser that works in the background (Safari), else nowhere.
            guard Browser.isBrowser(target.name), target.drivable,
                let appURL = NSRunningApplication(processIdentifier: target.pid)?.bundleURL
            else {
                throw InputError(
                    "In the background, pages open only in a browser that works there (Safari). The user's browser needs the front: tell the user.")
            }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            _ = try await NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: config)
            return "opened in \(target.name), in the background"
        case .click(let x, let y, let button, let count, let holding):
            guard let x, let y else { throw InputError("In the background, a click needs a point.") }
            let p = frame.point(x, y)
            focus = (x, y)
            let element = AXTarget.element(at: p, pid: target.pid)
            if let witness {
                guard let element, CFEqual(element.ref, witness.ref), witness.identity.pid == target.pid,
                    hypot(witness.point.x - p.x, witness.point.y - p.y) <= 2,
                    let current = AXRead.read(element.ref, forBackground: true), current.frame.contains(p),
                    witness.identity.unchanged(current)
                else {
                    throw InputError("Background control changed. Inspect a fresh image.")
                }
            }
            if let element, element.pid != target.pid || element.isSecure || !element.enabled {
                throw InputError("This background control is unavailable.")
            }
            try Task.checkCancellation()
            if button == .right {
                // A page's own menu opens inside its window; a system menu would open over the user's screen: closed at once.
                guard let e = element, AXUIElementPerformAction(e.ref, kAXShowMenuAction as CFString) == .success else {
                    throw InputError("Nothing there takes a right-click in the background.")
                }
                try? await Task.sleep(nanoseconds: 150_000_000)
                if target.hasMenuOpen() {
                    try? await ProcessInput.press(["escape"], to: target)
                    throw InputError("That right-click opens a system menu, which needs the user's screen: not in the background. Use a visible control.")
                }
                return "right-clicked \(e)"
            }
            // Accessibility presses and focuses without keys: a click that holds some goes as mouse events.
            if let e = element, button == .left, count == 1, holding.isEmpty {
                if e.isText {
                    guard AXTarget.focus(e) else { throw InputError("Cannot focus the background field.") }
                    backgroundField = e
                    return "focused \(e)"
                }
                if let pressable = AXTarget.pressable(from: e) {
                    if pressable.role == "AXPopUpButton", pressable.pid == target.pid { return try await readList(pressable, known: list, target: target) }
                    guard pressable.pid == target.pid, !pressable.isSecure, AXTarget.press(pressable) else {
                        throw InputError("Could not confirm the background press. Inspect the window before retrying.")
                    }
                    return "pressed \(pressable)"
                }
            }
            // Words in a web page that react to a click without being a control for Accessibility (a menu the page draws).
            if let e = element, button == .left, count == 1, holding.isEmpty, AXTarget.pressesWords(e) {
                return Self.noControl + "; pressed \(e) all the same: look whether it did something"
            }
            // No control to press there (a canvas, a game): mouse events to the app, which many apps ignore in the background.
            await ProcessInput.click(p, count: count, holding: holding, to: target)
            return Self.noControl + "; a click was sent to \(target.name)" + (element.map { " on \($0)" } ?? "")
                + ", which apps often ignore in the background. Aim at the words of the item, not beside them"
        case .type(let text):
            return try await typeInBackground(text, mode: .insert, target: target)
        case .typeReplacing(let text):
            return try await typeInBackground(text, mode: .replace, target: target)
        case .typeAppending(let text):
            return try await typeInBackground(text, mode: .append, target: target)
        case .press(let keys, let count):
            let isCommand = keys.contains { KeyMap.modifier($0)?.flag == .maskCommand }
            if isCommand, let k = keys.last, ["c", "x", "v"].contains(k) {
                throw InputError("The clipboard is shared with the foreground. Use a direct field edit.")
            }
            if isCommand, let k = keys.last, ["q", "w", "h", "m", "tab"].contains(k) {
                throw InputError("That shortcut would close, hide or switch the app: not in the background.")
            }
            try await ProcessInput.press(keys, to: target, count: count)
            return nil
        case .scroll(let x, let y, let direction, let n):
            let p = frame.point(x, y)
            focus = (x, y)
            let step: Int32 = 60
            let (dy, dx): (Int32, Int32) =
                switch direction {
                case .up: (step, 0);
                case .down: (-step, 0);
                case .left: (0, step);
                case .right: (0, -step)
                }
            return scrollInBackground(at: p, notches: n, dy: dy, dx: dx, target: target)
        case .scrollBy(let dy, let dx):
            let p = focus.map { frame.point($0.x, $0.y) } ?? CGPoint(x: frame.bounds.midX, y: frame.bounds.midY)
            let pixels = dy * frame.bounds.height / 1000, side = dx * frame.bounds.width / 1000
            let n = max(1, Int(max(abs(pixels), abs(side)) / 60))
            return scrollInBackground(at: p, notches: n, dy: Int32(-pixels / Double(n)), dx: Int32(-side / Double(n)), target: target)
        case .move(let x, let y, _):
            // No pointer here: the place is kept for a scroll that follows; nothing hovers.
            focus = (x, y)
            return "(no pointer in the background: nothing is hovered)"
        case .moveBy:
            return "(no pointer in the background: nothing is hovered)"
        case .drag:
            throw InputError("Dragging needs the user's pointer: not in the background.")
        case .hold, .release:
            throw InputError("Holding keys or buttons is not possible in the background.")
        case .display:
            throw InputError("In the background, Hover looks only at \(target.name).")
        default:
            throw InputError("Unsupported background command.")
        }
    }

    enum WriteMode { case insert, replace, append }

    /// Text into the target's focused field: Accessibility where the field takes it (checked by reading it
    /// back), else keys sent to the app.
    private func typeInBackground(_ text: String, mode: WriteMode, target: BackgroundTarget) async throws -> String? {
        if let list = backgroundList { return try await pick(text, from: list, target: target) }
        let app = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(app, AXTarget.timeout)
        let current = AXRead.node(app, kAXFocusedUIElementAttribute).flatMap(AXTarget.read)
        let field: AXElement?
        if let prior = backgroundField {
            guard prior.pid == target.pid, let fresh = AXTarget.read(prior.ref),
                fresh.pid == prior.pid, fresh.frame == prior.frame, fresh.role == prior.role, fresh.name == prior.name,
                current.map({ CFEqual($0.ref, prior.ref) }) ?? true
            else {
                backgroundField = nil
                throw InputError("The background field changed. Inspect the window before typing.")
            }
            field = fresh
        } else {
            field = current
        }
        if let field, field.isSecure || !field.enabled || field.pid != target.pid {
            throw InputError("The background field is unavailable or secure.")
        }
        guard let field, field.isText else {
            // No field reported (a canvas, a custom editor): keys to the app.
            try await ProcessInput.type(text, lineBreak: .kind(app: target.bundleID), to: target)
            return "typed into \(target.name)"
        }
        func value() -> String {
            var v: CFTypeRef?
            AXUIElementCopyAttributeValue(field.ref, kAXValueAttribute as CFString, &v)
            return (v as? String) ?? ""
        }
        let before = value()
        let singleLine = field.role != "AXTextArea"
        // A one-line field holding something else is replaced, as in the foreground.
        let replace = mode == .replace || (mode == .insert && singleLine && !before.isEmpty && before != text)
        let wanted = replace ? text : before + text
        var settable = DarwinBoolean(false)
        AXUIElementIsAttributeSettable(field.ref, kAXValueAttribute as CFString, &settable)
        if settable.boolValue {
            // Writing the whole value would drop the formatting of what the field holds: add at its end when it can.
            if !replace, !before.isEmpty, addAtEnd(text, of: field.ref, length: before.utf16.count) {
                for _ in 0..<10 {
                    if value() == wanted { return report(field, value(), replaced: nil) }
                    try? await Task.sleep(nanoseconds: 10_000_000)
                }
                guard value() == before else { throw InputError("Could not verify the background edit. Check the field before retrying.") }
            }
            guard AXUIElementSetAttributeValue(field.ref, kAXValueAttribute as CFString, wanted as CFString) == .success else {
                throw InputError("Background edit was not confirmed. Inspect the window.")
            }
            for _ in 0..<10 {
                if value() == wanted { return report(field, value(), replaced: replace && !before.isEmpty ? before : nil) }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            throw InputError("Could not verify the background edit. Check the field before retrying.")
        }
        // A non-settable field can still accept process-local keys when it has focus.
        guard let current, CFEqual(current.ref, field.ref) else { throw InputError("Cannot confirm keyboard focus.") }
        if replace {
            var range = CFRange(location: 0, length: value().utf16.count)
            if let r = AXValueCreate(.cfRange, &range) {
                AXUIElementSetAttributeValue(field.ref, kAXSelectedTextRangeAttribute as CFString, r)
            } else {
                try await ProcessInput.press(["cmd", "a"], to: target)
            }
        } else {
            var range = CFRange(location: value().utf16.count, length: 0)
            if let r = AXValueCreate(.cfRange, &range) { AXUIElementSetAttributeValue(field.ref, kAXSelectedTextRangeAttribute as CFString, r) }
        }
        try await ProcessInput.type(text, lineBreak: .kind(of: field.ref, app: target.bundleID), to: target)
        try? await Task.sleep(nanoseconds: 60_000_000)
        if value() == before, !text.isEmpty { throw InputError("The field did not take the text in the background (it still holds “\(before.prefix(60))”).") }
        return report(field, value(), replaced: replace && !before.isEmpty ? before : nil)
    }

    /// Puts the caret at the end of the field and inserts there. False: nothing was sent.
    private func addAtEnd(_ text: String, of field: AXUIElement, length: Int) -> Bool {
        var settable = DarwinBoolean(false)
        AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &settable)
        var end = CFRange(location: length, length: 0), now = CFRange()
        guard settable.boolValue, let caret = AXValueCreate(.cfRange, &end),
            AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, caret) == .success,
            let read = AXRead.attr(field, kAXSelectedTextRangeAttribute), CFGetTypeID(read) == AXValueGetTypeID(),
            AXValueGetValue(read as! AXValue, .cfRange, &now), now.location == length, now.length == 0
        else { return false }
        return AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, text as CFString) == .success
    }

    private func report(_ field: AXElement, _ now: String, replaced: String?) -> String {
        let shown = now.count > 140 ? String(now.prefix(140)) + "…" : now
        return (replaced.map { "replaced “\(String($0.prefix(40)))”; " } ?? "") + "the field now holds “\(shown.replacingOccurrences(of: "\n", with: " ⏎ "))”"
    }

    /// Scrolls the area under a point: its scroll bar through Accessibility when it has one, else wheel events
    /// to the app (which some apps ignore in the background).
    private func scrollInBackground(at p: CGPoint, notches: Int, dy: Int32, dx: Int32, target: BackgroundTarget) -> String? {
        // A list or a page: the item about that far below (or above) is brought into view (Accessibility's own scrolling).
        if dx == 0, let moved = AXTarget.scrollToVisible(at: p, by: -Double(dy) * Double(max(1, notches)), pid: target.pid, clip: target.windowsFrame()) {
            return moved
        }
        if dx == 0, let bar = AXTarget.scrollBar(at: p, pid: target.pid) {
            var v: CFTypeRef?
            AXUIElementCopyAttributeValue(bar.bar, kAXValueAttribute as CFString, &v)
            let current = (v as? Double) ?? (v as? NSNumber)?.doubleValue ?? 0
            // A notch is about 60 points of a page `bar.page` points tall.
            let delta = Double(-dy) * Double(notches) / max(1, bar.content - bar.page)
            let next = min(1, max(0, current + delta))
            if AXUIElementSetAttributeValue(bar.bar, kAXValueAttribute as CFString, NSNumber(value: next)) == .success {
                return next == current ? "already at the \(dy < 0 ? "end" : "top")" : nil
            }
        }
        for _ in 0..<max(1, notches) { ProcessInput.wheel(at: p, dy: dy, dx: dx, to: target) }
        return "scroll sent to \(target.name)"
    }
}

extension BackgroundTarget {
    /// A system menu (right-click, pop-up) of the app is open: it would sit over the user's screen.
    func hasMenuOpen() -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.contains {
            ($0[kCGWindowOwnerPID as String] as? Int32) == pid && ($0[kCGWindowLayer as String] as? Int ?? 0) == Int(CGWindowLevelForKey(.popUpMenuWindow))
        }
    }
}

extension AXTarget {
    /// The element or the nearest ancestor that can be pressed (a row whose text was hit), at most 6 levels up.
    static func pressable(from e: AXElement) -> AXElement? {
        if e.pressable { return e }
        var node = e.ref
        for _ in 0..<6 {
            guard let parent: AXUIElement = attribute(node, kAXParentAttribute), let r = read(parent) else { return nil }
            if ["AXWebArea", "AXWindow", "AXApplication"].contains(r.role) { return nil }
            if r.pressable { return r.name.isEmpty && !e.name.isEmpty ? r.renamed(e.name) : r }
            node = parent
        }
        return nil
    }

    /// Words or a picture in a WebKit page: WebKit offers no press for them, yet clicks what is under them when asked to.
    /// It answers yes even when nothing there reacts. False: not such a place, nothing was done.
    static func pressesWords(_ e: AXElement) -> Bool {
        guard ["AXStaticText", "AXImage", "AXHeading"].contains(e.role), e.enabled, !e.isSecure,
            WebShell.of(NSRunningApplication(processIdentifier: e.pid)) == nil
        else { return false }
        var node = e.ref
        for _ in 0..<40 {
            guard let parent: AXUIElement = attribute(node, kAXParentAttribute) else { return false }
            let role: String = attribute(parent, kAXRoleAttribute) ?? ""
            if role == "AXWebArea" { return AXUIElementPerformAction(e.ref, kAXPressAction as CFString) == .success }
            if role == "AXWindow" || role == "AXApplication" { return false }
            node = parent
        }
        return false
    }

    /// The item to bring into view to scroll by `points` (positive: down), among `items` past the visible edge. Apps put it in
    /// the middle of the view (WebKit) or just inside its edge: the one that lands in the middle is never too far.
    static func scrollItem(_ items: [CGRect], view: CGRect, by points: Double) -> Int? {
        let aim = view.midY + points
        return items.indices.min { abs(items[$0].midY - aim) < abs(items[$1].midY - aim) }
    }

    /// Scrolls the list or page under a point by about `points` (positive: down) without the pointer, by bringing an item
    /// past the visible edge into view. At most one view less one item, so that no item is skipped. nil when there is no
    /// such list (nothing past the edge, or no tree).
    static func scrollToVisible(at p: CGPoint, by points: Double, pid: pid_t, clip: CGRect?) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(p.x), Float(p.y), &hit) == .success, var node = hit else { return nil }
        // The container: the nearest ancestor with children past the visible edge in that direction.
        func past(_ container: AXUIElement) -> (view: CGRect, items: [(AXUIElement, CGRect)])? {
            guard let frame = read(container)?.frame, let children: [AXUIElement] = attribute(container, kAXChildrenAttribute), children.count > 1 else {
                return nil
            }
            let view = clip.map { frame.intersection($0) } ?? frame
            guard !view.isEmpty else { return nil }
            let items = children.prefix(800).compactMap { c -> (AXUIElement, CGRect)? in
                AXUIElementSetMessagingTimeout(c, timeout)
                return read(c).map { (c, $0.frame) }
            }.filter { $0.1.height > 0 }
            let beyond = points > 0 ? items.filter { $0.1.maxY > view.maxY + 2 } : items.filter { $0.1.minY < view.minY - 2 }
            return beyond.isEmpty ? nil : (view, beyond)
        }
        var found: AXUIElement?
        for _ in 0..<12 {
            if past(node) != nil { found = node; break }
            guard let parent: AXUIElement = attribute(node, kAXParentAttribute) else { break }
            let role: String = attribute(parent, kAXRoleAttribute) ?? ""
            if role == "AXWindow" || role == "AXApplication" { break }
            node = parent
        }
        guard let container = found, let (view, first) = past(container) else { return nil }
        let height = min(first.map(\.1.height).min() ?? 0, view.height / 2)
        let wanted = min(abs(points), view.height - height), way: Double = points > 0 ? 1 : -1
        var total = 0.0
        for _ in 0..<12 {
            guard let (_, items) = past(container), let i = scrollItem(items.map(\.1), view: view, by: way * (wanted - total)) else { break }
            let next = items[i]
            guard AXUIElementPerformAction(next.0, "AXScrollToVisible" as CFString) == .success else { break }
            let moved = abs((read(next.0)?.frame ?? next.1).minY - next.1.minY)
            if moved < 1 { break }
            total += moved
            if total >= wanted * 0.8 { break }
        }
        guard total > 0 else { return nil }
        return "scrolled \(Int(total.rounded())) pt; " + (past(container) == nil ? "this is the \(points > 0 ? "end" : "top")" : "there is more")
    }

    /// The vertical scroll bar of the scroll area under a point, with the sizes that turn points into its 0…1 value.
    static func scrollBar(at p: CGPoint, pid: pid_t) -> (bar: AXUIElement, page: Double, content: Double)? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(p.x), Float(p.y), &hit) == .success, var node = hit else { return nil }
        for _ in 0..<12 {
            let role: String = attribute(node, kAXRoleAttribute) ?? ""
            if role == "AXScrollArea", let bar: AXUIElement = attribute(node, kAXVerticalScrollBarAttribute) {
                let page = read(node)?.frame.height ?? 600
                // The content's height: the scroll area's first child (the document, the web area).
                let content = ((attribute(node, kAXChildrenAttribute) as [AXUIElement]?)?.compactMap { read($0)?.frame.height }.max()) ?? page * 3
                return (bar, Double(page), Double(max(content, page + 1)))
            }
            guard let parent: AXUIElement = attribute(node, kAXParentAttribute) else { break }
            node = parent
        }
        return nil
    }
}
