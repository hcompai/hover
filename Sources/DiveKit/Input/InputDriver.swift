import AppKit
import Carbon.HIToolbox
import CoreGraphics

public struct InputError: Error, CustomStringConvertible, Sendable {
    public let message: String
    public init(_ message: String) { self.message = localWords(message) }
    public var description: String { message }
}

/// Posts synthetic HID events and tracks what is held (hold/release model).
///
/// Main-actor isolated on purpose: the Text Input Sources (TIS) API hangs when it is
/// called from a background executor, and typing needs it to bypass input methods.
/// Every event carries `InputDriver.tag` so the takeover monitor can tell our input
/// from the user's.
@MainActor public final class InputDriver {
    #if os(Windows)
        /// Windows gives back 32 bits of it.
        public static let tag: Int64 = 0x4D45_3031
    #else
        public static let tag: Int64 = 0x4850_5249_4D45_3031  // "HPRIME01"
    #endif
    private let source = CGEventSource(stateID: .privateState)
    /// Called with every pointer position we move to (drives the on-screen companion).
    public var onPointer: ((CGPoint) -> Void)?
    /// Called at each press of a click (the companion plays its press there).
    public var onClick: ((CGPoint) -> Void)?
    /// Default pointer speed for `move` without SPEED.
    public var defaultSpeed: Command.Speed = .balanced

    private var heldKeys: [String: CGKeyCode] = [:]
    private var heldModifiers: [String: (code: CGKeyCode, flag: CGEventFlags)] = [:]
    private var heldButtons: Set<Command.Button> = []

    public init() {}

    public var pointer: CGPoint { CGEvent(source: nil)?.location ?? .zero }

    /// Human-readable list for the context header, e.g. "shift, left button".
    public var heldDescription: String {
        let parts = heldModifiers.keys.sorted() + heldKeys.keys.sorted() + heldButtons.map { "\($0.rawValue) button" }.sorted()
        return parts.isEmpty ? "none" : parts.joined(separator: ", ")
    }
    /// The user has taken over (`TouchPause`): what is held goes up, and nothing else goes out until they let go.
    var halted = false { didSet { if halted { releaseAll() } } }
    nonisolated static let interrupted = "Blocked or interrupted by user input."
    /// Before anything goes down. Never between down and up.
    private func mayGoOn() throws {
        try Task.checkCancellation()
        if halted { throw InputError(Self.interrupted) }
    }

    public var holdsAnything: Bool { !heldKeys.isEmpty || !heldModifiers.isEmpty || !heldButtons.isEmpty }
    private var heldFlags: CGEventFlags { heldModifiers.values.reduce(CGEventFlags()) { $0.union($1.flag) } }

    /// For the self-tests: told of what would reach the Mac, which is then dropped.
    static var reached: ((String) -> Void)?

    private func post(_ event: CGEvent?, extraFlags: CGEventFlags = []) {
        guard let event else { return }
        if let reached = Self.reached { return reached("event \(event.type.rawValue)") }
        event.flags = heldFlags.union(extraFlags)
        event.setIntegerValueField(.eventSourceUserData, value: Self.tag)
        event.post(tap: .cghidEventTap)
    }

    private func mouse(_ type: CGEventType, _ p: CGPoint, _ button: CGMouseButton = .left, clicks: Int64 = 1) {
        let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: button)
        e?.setIntegerValueField(.mouseEventClickState, value: clicks)
        post(e)
    }

    private static func events(for button: Command.Button) -> (down: CGEventType, up: CGEventType, drag: CGEventType, cg: CGMouseButton) {
        switch button {
        case .left: return (.leftMouseDown, .leftMouseUp, .leftMouseDragged, .left)
        case .right: return (.rightMouseDown, .rightMouseUp, .rightMouseDragged, .right)
        case .middle: return (.otherMouseDown, .otherMouseUp, .otherMouseDragged, .center)
        }
    }

    // MARK: pointer

    /// Motion duration: T = (600 / rate) · ln(1 + d/150) / ln 5, capped at 1.2 s.
    nonisolated public static func motionDuration(distance: Double, rate: Double = 1600) -> Double {
        guard distance > 1 else { return 0 }
        return min(1.2, (600 / rate) * log(1 + distance / 150) / log(5))
    }

    nonisolated public static func duration(distance: Double, speed: Command.Speed) -> Double {
        switch speed {
        case .fast: return motionDuration(distance: distance, rate: 2600)
        case .balanced: return motionDuration(distance: distance)
        case .deliberate: return motionDuration(distance: distance, rate: 900)
        case .pointsPerSecond(let v): return min(3, distance / v)
        }
    }

    /// Where our last move ended (to tell whether the user moved the pointer since).
    public private(set) var lastMoveEnd: CGPoint?

    /// The direction it ended in.
    private var heading: CGVector?

    /// The displays that both ends are on.
    private static func room(_ a: CGPoint, _ b: CGPoint) -> CGRect? {
        let places = [a, b].compactMap { point -> CGRect? in
            var display = CGDirectDisplayID(), count: UInt32 = 0
            guard CGGetDisplaysWithPoint(point, 1, &display, &count) == .success, count > 0 else { return nil }
            return CGDisplayBounds(display)
        }
        return places.count == 2 ? places[0].union(places[1]) : nil
    }

    public func move(to target: CGPoint, speed: Command.Speed? = nil) async {
        let start = pointer
        let duration = Self.duration(distance: hypot(target.x - start.x, target.y - start.y), speed: speed ?? defaultSpeed)
        let held = heldButtons.first.map { Self.events(for: $0) }
        // Drags stay straight so what they draw or select is exact.
        let followed = lastMoveEnd.map { hypot($0.x - start.x, $0.y - start.y) < 3 } ?? false
        let path = PointerPath(
            from: start, to: target, heading: followed ? heading : nil, in: Self.room(start, target), bow: held == nil ? 0.15 : 0)
        defer { lastMoveEnd = target; heading = path.heading ?? heading }
        func go(_ p: CGPoint) {
            if let held { mouse(held.drag, p, held.cg) } else { mouse(.mouseMoved, p) }
            onPointer?(p)
        }
        // The clock says where it is: a late frame never slows it down nor makes it stutter.
        let began = ContinuousClock.now
        while duration > 0 {
            try? await Task.sleep(nanoseconds: 8_000_000)
            // Stop means stop: no more pointer events once the task is cancelled.
            if Task.isCancelled || halted { return }
            let time = (ContinuousClock.now - began) / .seconds(duration)
            if time >= 1 { break }
            go(path.point(PointerPath.ease(time)))
        }
        if Task.isCancelled || halted { return }
        go(target)
    }

    /// Clicks at the current pointer position, with the modifiers in `holding` down only for the click.
    public func click(button: Command.Button = .left, count: Int = 1, holding: [String] = []) async throws {
        if heldButtons.contains(button) { throw InputError("The \(button.rawValue) button is already held. Use release before clicking it.") }
        let p = pointer
        let ev = Self.events(for: button)
        try mayGoOn()
        var added: [String] = []
        defer { releaseModifiers(added) }
        for name in holding {
            guard let m = KeyMap.modifier(name), !heldFlags.contains(m.flag) else { continue }
            try hold(name)
            added.append(name)
        }
        // The app sees the key go down before the click.
        if !added.isEmpty { try? await Task.sleep(nanoseconds: 30_000_000) }
        for i in 1...max(1, count) {
            try mayGoOn()  // never between down and up
            if i == 1 { onClick?(p) }
            mouse(ev.down, p, ev.cg, clicks: Int64(i))
            try? await Task.sleep(nanoseconds: 30_000_000)
            mouse(ev.up, p, ev.cg, clicks: Int64(i))
            if i < count { try? await Task.sleep(nanoseconds: 60_000_000) }
        }
    }

    public func click(_ p: CGPoint, button: Command.Button = .left, count: Int = 1, holding: [String] = []) async throws {
        try await checkedClick(p, button: button, count: count, holding: holding, beforePress: nil)
    }

    /// The last check belongs here, after animations, human review and pointer travel.
    func checkedClick(
        _ p: CGPoint, button: Command.Button, count: Int, holding: [String] = [],
        beforePress: ((CGPoint) async throws -> Void)?
    ) async throws {
        await move(to: p)
        try await Task.sleep(nanoseconds: 70_000_000)
        if let beforePress {
            let actual = pointer
            try await beforePress(actual)
            try Task.checkCancellation()
            guard hypot(pointer.x - actual.x, pointer.y - actual.y) <= 1 else { throw InputError("Pointer moved during validation.") }
        }
        try await click(button: button, count: count, holding: holding)
    }

    public func drag(from a: CGPoint, to b: CGPoint) async throws {
        await move(to: a)
        try mayGoOn()
        try hold("left")
        try? await Task.sleep(nanoseconds: 90_000_000)
        // A small first step past the drag threshold, so canvases and calendars start the drag before the long move.
        let len = max(1, hypot(b.x - a.x, b.y - a.y))
        await move(to: CGPoint(x: a.x + (b.x - a.x) / len * 6, y: a.y + (b.y - a.y) / len * 6), speed: .deliberate)
        try? await Task.sleep(nanoseconds: 50_000_000)
        await move(to: b, speed: .deliberate)
        try? await Task.sleep(nanoseconds: 120_000_000)  // the drop lands before the button goes up
        releaseAll()
        if halted { throw InputError(Self.interrupted) }
    }

    public func scroll(at p: CGPoint, direction: Command.Direction, notches: Int) async {
        await move(to: p)
        let (dy, dx): (Int32, Int32) =
            switch direction {
            case .up: (3, 0);
            case .down: (-3, 0);
            case .left: (0, 3);
            case .right: (0, -3)
            }
        for _ in 0..<notches {
            if Task.isCancelled || halted { return }
            let e = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0)
            e?.location = p
            post(e)
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
    }

    /// Pixel scroll at the pointer; positive = content moves so you see further down/right.
    public func scroll(pixelsDown dy: Double, right dx: Double) async {
        let steps = max(1, Int(max(abs(dy), abs(dx)) / 60))
        for _ in 0..<steps {
            if Task.isCancelled || halted { return }
            let e = CGEvent(
                scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                wheel1: Int32(-dy / Double(steps)), wheel2: Int32(-dx / Double(steps)), wheel3: 0)
            e?.location = pointer
            post(e)
            try? await Task.sleep(nanoseconds: 16_000_000)
        }
    }

    // MARK: keys

    public func hold(_ name: String) throws {
        if halted { throw InputError(Self.interrupted) }
        if let button = Command.Button(rawValue: name) {
            guard !heldButtons.contains(button) else { throw InputError("\(name) is already held. Use release before holding it again.") }
            let ev = Self.events(for: button)
            mouse(ev.down, pointer, ev.cg)
            heldButtons.insert(button)
        } else if let m = KeyMap.modifier(name) {
            guard heldModifiers[name] == nil else { throw InputError("\(name) is already held.") }
            heldModifiers[name] = m
            post(CGEvent(keyboardEventSource: source, virtualKey: m.code, keyDown: true))
        } else if KeyMap.code(name) != nil {
            guard heldKeys[name] == nil else { throw InputError("\(name) is already held.") }
            let key = try resolve([name])
            heldKeys[name] = key.code
            post(key, down: true)
        } else {
            throw InputError("Unknown key \(name).")
        }
    }

    /// Lets go of one key that `hold` pressed.
    func release(_ name: String) {
        guard let code = heldKeys.removeValue(forKey: name) else { return }
        post(CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false))
    }

    /// A key down and up as fast as a page still sees it, without `press`'s time for an app to follow.
    func tap(_ name: String) async throws {
        try mayGoOn()
        try hold(name)
        try? await Task.sleep(nanoseconds: 20_000_000)
        release(name)
    }

    /// The modifiers held down now, by name.
    var heldNames: [String] { Array(heldModifiers.keys) }

    /// Releases every held key, modifier and mouse button. Safe to call any time.
    public func releaseAll() {
        let p = pointer
        for button in heldButtons { let ev = Self.events(for: button); mouse(ev.up, p, ev.cg) }
        heldButtons.removeAll()
        for (_, code) in heldKeys { post(CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)) }
        heldKeys.removeAll()
        releaseModifiers(heldModifiers.keys.sorted())
    }

    private func releaseModifiers(_ names: [String]) {
        for name in names.reversed() {
            guard let m = heldModifiers.removeValue(forKey: name) else { continue }
            post(CGEvent(keyboardEventSource: source, virtualKey: m.code, keyDown: false))
        }
    }

    /// The key press that means `keys` on the layout in use now.
    private func resolve(_ keys: [String]) throws -> KeyPress {
        #if os(Windows) || os(Linux)
            let keys = WindowsKeys.here(keys, explorer: NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder")
        #endif
        return try KeyPress.resolve(
            keys, held: heldFlags, layouts: .now(keyboardType: source?.keyboardType ?? UInt32(LMGetKbdType())), browser: Browser.frontmostIsBrowser)
    }

    private func post(_ key: KeyPress, down: Bool) {
        let event = CGEvent(keyboardEventSource: source, virtualKey: key.code, keyDown: down)
        if let text = key.text { event?.type(text) }
        post(event, extraFlags: key.flags.union(KeyMap.deviceFlags(key.code)))
    }

    /// `keys`: one shortcut, its modifiers and its key apart (["cmd", "l"]).
    public func press(_ keys: [String], count: Int = 1) async throws {
        let key = try resolve(keys)
        if let held = heldKeys.first(where: { $0.value == key.code }) {
            throw InputError("\(held.key) is already held. Use release before tapping it.")
        }
        // Held modifiers are down already; the rest go down with the key, those the layout needs included.
        let mods = KeyPress.modifiers.filter { key.flags.contains($0.flag) && !heldFlags.contains($0.flag) }
        for i in 0..<count {
            try mayGoOn()  // never between key down and key up
            var down = CGEventFlags()
            for m in mods {
                down.insert(m.flag)
                post(CGEvent(keyboardEventSource: source, virtualKey: m.code, keyDown: true), extraFlags: down)
            }
            post(key, down: true)
            try? await Task.sleep(nanoseconds: 25_000_000)
            post(key, down: false)
            for m in mods.reversed() {
                down.remove(m.flag)
                post(CGEvent(keyboardEventSource: source, virtualKey: m.code, keyDown: false), extraFlags: down)
            }
            // Allow the focused app to process each repeat.
            if i < count - 1 { try? await Task.sleep(nanoseconds: 140_000_000) }
        }
        try? await Task.sleep(nanoseconds: 40_000_000)
    }

    /// Types literal text as Unicode key events. Input methods (Pinyin, Japanese…)
    /// would intercept them, so an ASCII layout is selected while typing.
    public func type(_ text: String) async throws {
        try await type(text, lineBreak: .full, checking: {})
    }

    func type(_ text: String, lineBreak: LineBreak, checking validate: () throws -> Void = {}) async throws {
        if IsSecureEventInputEnabled() { throw InputError("A password field has secure input on. Ask the user to type it.") }
        if !heldModifiers.isEmpty || !heldKeys.isEmpty { throw InputError("Keys are held (\(heldDescription)). Use release before typing text.") }
        let previous = InputSource.selectASCII()
        if previous != nil { try? await Task.sleep(nanoseconds: 80_000_000) }
        defer { if let previous { InputSource.restore(previous) } }
        for stroke in lineBreak.strokes(text) {
            guard case .text(let line) = stroke else {
                if case .keys(let keys) = stroke { try validate(); try await press(keys) }
                continue
            }
            var chunk: [UniChar] = []
            func flush() throws {
                guard !chunk.isEmpty else { return }
                try mayGoOn()
                try validate()
                for down in [true, false] {
                    let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                    e?.type(chunk)
                    post(e)
                }
                chunk.removeAll()
            }
            let units = Array(line.utf16)
            for (i, unit) in units.enumerated() {
                if Task.isCancelled { throw CancellationError() }
                chunk.append(unit)
                #if os(Windows) || os(Linux)
                    // An emoji or a letter of another alphabet goes alone, and is read before the next.
                    let whole = !(0xD800...0xDBFF).contains(unit), typed = CGEvent.isTyped(unit)
                    if whole, !typed || chunk.count >= 4 {
                        try flush()
                        try? await Task.sleep(nanoseconds: typed ? 8_000_000 : 16_000_000)
                    }
                    if whole { continue }
                #endif
                if Self.ends(chunk, before: i + 1 < units.count ? units[i + 1] : nil) {
                    try flush()
                    try? await Task.sleep(nanoseconds: 10_000_000)
                }
            }
            try flush()
        }
        if previous != nil, !Task.isCancelled {
            // Restore only after the queued key events have been delivered.
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
    }

    /// Whether a key event ends with these units, `next` being the one that follows. It never cuts a scalar in two. A tab that
    /// starts an event is the Tab key, and the app drops what comes with it: at the start of a line it goes alone, elsewhere it
    /// goes with the text before it (macOS takes 20 units at most).
    nonisolated static func ends(_ units: [UniChar], before next: UniChar?) -> Bool {
        let tab: UniChar = 9
        if units == [tab] { return true }
        guard units.count >= 16, let last = units.last, !(0xD800...0xDBFF).contains(last) else { return false }
        return next != tab || units.count >= 20
    }
}

extension CGEvent {
    /// The text a keyboard event types, whatever its key.
    func type(_ units: [UniChar]) { units.withUnsafeBufferPointer { keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress) } }
    func type(_ text: String) { type(Array(text.utf16)) }
}

@MainActor enum InputSource {
    static func selectASCII() -> TISInputSource? {
        guard let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(), !isPlainLayout(current),
            let ascii = TISCopyCurrentASCIICapableKeyboardInputSource()?.takeRetainedValue()
        else { return nil }
        TISSelectInputSource(ascii)
        return current
    }
    static func restore(_ source: TISInputSource) { TISSelectInputSource(source) }

    /// Input methods such as Pinyin report ASCII-capable but still intercept keys,
    /// so only a plain keyboard layout counts.
    private static func isPlainLayout(_ source: TISInputSource) -> Bool {
        guard let rawType = TISGetInputSourceProperty(source, kTISPropertyInputSourceType) else { return false }
        let type = Unmanaged<CFString>.fromOpaque(rawType).takeUnretainedValue() as String
        return type == (kTISTypeKeyboardLayout as String)
    }
}
