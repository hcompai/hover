import CHoverWin
import Foundation
import WinSDK

/// The user's input in other programs, seen through Windows' low-level hooks under the names of AppKit's global monitors.
public final class NSEvent: @unchecked Sendable {
    public typealias EventType = NSEventType
    public struct EventTypeMask: OptionSet, Sendable {
        public let rawValue: UInt64
        public init(rawValue: UInt64) { self.rawValue = rawValue }
        static func of(_ type: EventType) -> Self { Self(rawValue: 1 << UInt64(type.rawValue)) }
        public static let keyDown = of(.keyDown), keyUp = of(.keyUp), flagsChanged = of(.flagsChanged)
        public static let leftMouseDown = of(.leftMouseDown), rightMouseDown = of(.rightMouseDown), otherMouseDown = of(.otherMouseDown)
        public static let leftMouseUp = of(.leftMouseUp), rightMouseUp = of(.rightMouseUp), otherMouseUp = of(.otherMouseUp)
        public static let scrollWheel = of(.scrollWheel), mouseMoved = of(.mouseMoved), leftMouseDragged = of(.leftMouseDragged)
        public static let rightMouseDragged = of(.rightMouseDragged), otherMouseDragged = of(.otherMouseDragged)
        // Windows turns these into scrolls and keys before a program sees them.
        public static let magnify = of(.magnify), rotate = of(.rotate), swipe = of(.swipe), smartMagnify = of(.smartMagnify), gesture = of(.gesture)
    }
    public struct Phase: OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }
    }

    public let cgEvent: CGEvent?
    public init?(cgEvent: CGEvent) { self.cgEvent = cgEvent }
    /// One that went to a window of Hover's own. `at`: from its lower left corner.
    init(_ event: CGEvent, window: NSWindow, at: CGPoint, clicks: Int = 1) {
        (cgEvent, self.window, locationInWindow, clickCount) = (event, window, at, clicks)
    }
    public private(set) weak var window: NSWindow?
    public private(set) var locationInWindow = CGPoint.zero, clickCount = 1

    public struct ModifierFlags: OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }
        public static let shift = Self(rawValue: 1 << 17), control = Self(rawValue: 1 << 18), option = Self(rawValue: 1 << 19),
            command = Self(rawValue: 1 << 20)
    }
    /// Those held now: `control` is Ctrl and `option` is Alt.
    public var modifierFlags: ModifierFlags {
        var held: ModifierFlags = []
        for (key, flag) in [(VK_SHIFT, ModifierFlags.shift), (VK_CONTROL, .control), (VK_MENU, .option), (VK_LWIN, .command), (VK_RWIN, .command)]
        where GetKeyState(key) < 0 { held.insert(flag) }
        return held
    }

    public var type: EventType { EventType(cgEvent?.type ?? .null) }
    public var keyCode: UInt16 { cgEvent?.key ?? 0 }
    public var timestamp: TimeInterval { Double(cgEvent?.timestamp ?? 0) / 1e9 }
    private func field(_ f: CGEventField) -> Int64 { cgEvent?.getIntegerValueField(f) ?? 0 }
    public var deltaX: CGFloat { CGFloat(field(.mouseEventDeltaX)) }
    public var deltaY: CGFloat { CGFloat(field(.mouseEventDeltaY)) }
    public var hasPreciseScrollingDeltas: Bool { field(.scrollWheelEventIsContinuous) != 0 }
    public var scrollingDeltaX: CGFloat { CGFloat(field(.scrollWheelEventPointDeltaAxis2)) }
    public var scrollingDeltaY: CGFloat { CGFloat(field(.scrollWheelEventPointDeltaAxis1)) }
    public var momentumPhase: Phase { Phase(rawValue: UInt(field(.scrollWheelEventMomentumPhase))) }
    public var phase: Phase { Phase(rawValue: UInt(field(.scrollWheelEventScrollPhase))) }
    public var magnification: CGFloat { 0 }
    public var rotation: Float { 0 }

    /// Bit 0 the left button, bit 1 the right one, bit 2 the middle one.
    public static var pressedMouseButtons: Int {
        [VK_LBUTTON, VK_RBUTTON, VK_MBUTTON].enumerated().reduce(0) { $0 | (GetAsyncKeyState($1.element) < 0 ? 1 << $1.offset : 0) }
    }
    public static var mouseLocation: CGPoint { NSScreen.point(CGEvent.pointer) }

    /// Those that go to Hover's own windows, before they get there. The handler may change or keep one.
    @MainActor static var local: [LocalMonitor] = []
    @MainActor final class LocalMonitor {
        let mask: EventTypeMask, handler: (NSEvent) -> NSEvent?
        init(_ mask: EventTypeMask, _ handler: @escaping (NSEvent) -> NSEvent?) { (self.mask, self.handler) = (mask, handler) }
    }
    @MainActor public static func addLocalMonitorForEvents(matching mask: EventTypeMask, handler: @escaping (NSEvent) -> NSEvent?) -> Any? {
        let monitor = LocalMonitor(mask, handler)
        local.append(monitor)
        return monitor
    }
    @MainActor static func filtered(_ event: NSEvent) -> NSEvent? {
        local.filter { $0.mask.contains(.of(event.type)) }.reduce(event) { now, monitor in now.flatMap(monitor.handler) }
    }

    // MARK: monitors

    private final class Monitor {
        let mask: EventTypeMask, handler: (NSEvent) -> Void
        init(_ mask: EventTypeMask, _ handler: @escaping (NSEvent) -> Void) { (self.mask, self.handler) = (mask, handler) }
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var monitors: [Monitor] = []
    nonisolated(unsafe) private static var watch: OpaquePointer?

    /// Not told of what goes to Hover's own windows. The handler runs on the main queue. Nil when Windows refuses the hooks.
    public static func addGlobalMonitorForEvents(matching mask: EventTypeMask, handler: @escaping (NSEvent) -> Void) -> Any? {
        lock.lock()
        defer { lock.unlock() }
        if watch == nil {
            watch = hv_watch_start({ _, input in if let input { NSEvent.saw(input.pointee) } }, nil)
            guard watch != nil else { return nil }
        }
        let monitor = Monitor(mask, handler)
        monitors.append(monitor)
        return monitor
    }
    public static func removeMonitor(_ monitor: Any) {
        if let monitor = monitor as? LocalMonitor { return MainActor.assumeIsolated { local.removeAll { $0 === monitor } } }
        let idle: OpaquePointer? = lock.withLock {
            monitors.removeAll { $0 === monitor as AnyObject }
            guard monitors.isEmpty else { return nil }
            defer { watch = nil }
            return watch
        }
        if let idle { hv_watch_stop(idle) }  // outside the lock, which the hooks' thread takes
    }

    /// On the hooks' thread, which must not wait.
    private static func saw(_ input: hv_input) {
        #if DEBUG
            if ProcessInfo.processInfo.environment["HOVER_SEEN"] == "input" {
                FileHandle.standardError.write(
                    Data(
                        "input \(input.kind) \(input.x),\(input.y) by \(input.dx),\(input.dy) vk \(input.vk) down \(input.down) tag \(input.tag) own \(input.own)\n"
                            .utf8))
            }
        #endif
        guard !input.own, let event = event(input) else { return }
        let kind = EventTypeMask.of(event.type)
        DispatchQueue.main.async {
            // One removed meanwhile hears nothing more.
            for monitor in lock.withLock({ monitors }) where monitor.mask.contains(kind) { monitor.handler(event) }
        }
    }

    private static let modifiers: Set<Int32> = [
        VK_SHIFT, VK_LSHIFT, VK_RSHIFT, VK_CONTROL, VK_LCONTROL, VK_RCONTROL, VK_MENU, VK_LMENU, VK_RMENU, VK_LWIN, VK_RWIN, VK_CAPITAL,
    ]

    static func event(_ i: hv_input) -> NSEvent? {
        let kind: CGEventType
        let at = CGPoint(x: Int(i.x), y: Int(i.y))
        let made: CGEvent?
        switch Int(i.kind) {
        case HV_INPUT_KEY:
            let modifier = modifiers.contains(Int32(i.vk))
            guard modifier || i.down else { return nil }
            made = CGEvent(keyboardEventSource: nil, virtualKey: WindowsKey.code(vk: i.vk, scan: i.scan, extended: i.extended), keyDown: i.down)
            kind = modifier ? .flagsChanged : .keyDown
        case HV_INPUT_MOVE:
            let held = pressedMouseButtons
            kind = held & 1 != 0 ? .leftMouseDragged : held & 2 != 0 ? .rightMouseDragged : held & 4 != 0 ? .otherMouseDragged : .mouseMoved
            made = CGEvent(mouseEventSource: nil, mouseType: kind, mouseCursorPosition: at, mouseButton: .left)
            made?.setIntegerValueField(.mouseEventDeltaX, value: Int64(i.dx))
            made?.setIntegerValueField(.mouseEventDeltaY, value: Int64(i.dy))
        case HV_INPUT_LEFT, HV_INPUT_RIGHT, HV_INPUT_OTHER:
            kind =
                Int(i.kind) == HV_INPUT_LEFT
                ? (i.down ? .leftMouseDown : .leftMouseUp)
                : Int(i.kind) == HV_INPUT_RIGHT ? (i.down ? .rightMouseDown : .rightMouseUp) : (i.down ? .otherMouseDown : .otherMouseUp)
            made = CGEvent(mouseEventSource: nil, mouseType: kind, mouseCursorPosition: at, mouseButton: .left)
        default:
            // A notch is 120. A precision touchpad sends smaller steps, a few pixels each.
            let precise = i.wheel % 120 != 0, amount = precise ? i.wheel * 100 / 120 : i.wheel / 40
            let down = Int(i.kind) == HV_INPUT_WHEEL
            made = CGEvent(
                scrollWheelEvent2Source: nil, units: precise ? .pixel : .line, wheelCount: 2, wheel1: down ? amount : 0, wheel2: down ? 0 : amount, wheel3: 0)
            kind = .scrollWheel
        }
        guard let made else { return nil }
        made.type = kind
        made.timestamp = CGEventTimestamp(ProcessInfo.processInfo.systemUptime * 1e9)
        made.setIntegerValueField(.eventSourceUserData, value: i.tag)
        return NSEvent(cgEvent: made)
    }
}

public enum NSEventType: UInt, Sendable {
    case none = 0, leftMouseDown = 1, leftMouseUp, rightMouseDown, rightMouseUp, mouseMoved, leftMouseDragged, rightMouseDragged
    case keyDown = 10, keyUp, flagsChanged
    case rotate = 18, scrollWheel = 22, otherMouseDown = 25, otherMouseUp, otherMouseDragged, gesture = 29, magnify, swipe, smartMagnify
    init(_ type: CGEventType) { self = NSEventType(rawValue: UInt(type.rawValue)) ?? .none }
}
public typealias CGEventMask = UInt64

extension WindowsKey {
    private static let codes: [WORD: CGKeyCode] = Dictionary(places.map { ($1, CGKeyCode($0)) }, uniquingKeysWith: { a, _ in a })
    private static let named: [Int32: CGKeyCode] = {
        var m: [Int32: CGKeyCode] = [VK_RSHIFT: 60, VK_RCONTROL: 54, VK_RMENU: 61, VK_RWIN: 62, VK_CAPITAL: 57]
        for (code, key) in fixed { m[key.0] = CGKeyCode(code) }
        return m
    }()
    /// The shared code's number of a key the user pressed; 0xFFFF for one it has no name for.
    static func code(vk: UInt16, scan: UInt16, extended: Bool) -> CGKeyCode {
        named[Int32(vk)] ?? (extended ? nil : codes[scan]) ?? 0xFFFF
    }
}

public enum NSTouch {
    public struct Phase: OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }
        public static let began = Self(rawValue: 1), moved = Self(rawValue: 2), stationary = Self(rawValue: 4), ended = Self(rawValue: 8)
        public static let cancelled = Self(rawValue: 16)
    }
}
