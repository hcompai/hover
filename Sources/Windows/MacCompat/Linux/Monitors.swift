#if os(Linux)
    import CX11
    import Foundation

    /// AppKit's events and global monitors. Hover drives a display nobody touches here: a global monitor hears nothing, so that
    /// Hover's own XTest input, which X does not mark, is never taken for the user's hand.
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
            public static let magnify = of(.magnify), rotate = of(.rotate), swipe = of(.swipe), smartMagnify = of(.smartMagnify), gesture = of(.gesture)
        }
        public struct Phase: OptionSet, Sendable {
            public let rawValue: UInt
            public init(rawValue: UInt) { self.rawValue = rawValue }
        }

        public let cgEvent: CGEvent?
        public init?(cgEvent: CGEvent) { self.cgEvent = cgEvent }
        public private(set) var locationInWindow = CGPoint.zero, clickCount = 1

        public struct ModifierFlags: OptionSet, Sendable {
            public let rawValue: UInt
            public init(rawValue: UInt) { self.rawValue = rawValue }
            public static let shift = Self(rawValue: 1 << 17), control = Self(rawValue: 1 << 18), option = Self(rawValue: 1 << 19),
                command = Self(rawValue: 1 << 20)
        }
        /// Those held now: `control` is Ctrl, `option` is Alt and `command` the Super key.
        public var modifierFlags: ModifierFlags {
            let mask = Self.pointerState().mask
            let pairs: [(UInt32, ModifierFlags)] = [
                (UInt32(ShiftMask), .shift), (UInt32(ControlMask), .control), (UInt32(Mod1Mask), .option), (UInt32(Mod4Mask), .command),
            ]
            return pairs.reduce(into: ModifierFlags()) { if mask & $1.0 != 0 { $0.insert($1.1) } }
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

        private static func pointerState() -> (point: CGPoint, mask: UInt32) {
            X11.with { d in
                var root: Window = 0, child: Window = 0, x: Int32 = 0, y: Int32 = 0, wx: Int32 = 0, wy: Int32 = 0, mask: UInt32 = 0
                XQueryPointer(d, XDefaultRootWindow(d), &root, &child, &x, &y, &wx, &wy, &mask)
                return (CGPoint(x: Int(x), y: Int(y)), mask)
            } ?? (.zero, 0)
        }

        /// Bit 0 the left button, bit 1 the right one, bit 2 the middle one.
        public static var pressedMouseButtons: Int {
            let mask = pointerState().mask
            return [UInt32(Button1Mask), UInt32(Button3Mask), UInt32(Button2Mask)].enumerated().reduce(0) { $0 | (mask & $1.element != 0 ? 1 << $1.offset : 0) }
        }
        /// From the bottom left of the display, as AppKit gives it.
        public static var mouseLocation: CGPoint {
            let p = pointerState().point
            return CGPoint(x: p.x, y: CGDisplayBounds(CGMainDisplayID()).height - p.y)
        }

        private final class Monitor {}
        public static func addLocalMonitorForEvents(matching mask: EventTypeMask, handler: @escaping (NSEvent) -> NSEvent?) -> Any? { Monitor() }
        public static func addGlobalMonitorForEvents(matching mask: EventTypeMask, handler: @escaping (NSEvent) -> Void) -> Any? { Monitor() }
        public static func removeMonitor(_ monitor: Any) {}
    }

    public enum NSEventType: UInt, Sendable {
        case none = 0, leftMouseDown = 1, leftMouseUp, rightMouseDown, rightMouseUp, mouseMoved, leftMouseDragged, rightMouseDragged
        case keyDown = 10, keyUp, flagsChanged
        case rotate = 18, scrollWheel = 22, otherMouseDown = 25, otherMouseUp, otherMouseDragged, gesture = 29, magnify, swipe, smartMagnify
        init(_ type: CGEventType) { self = NSEventType(rawValue: UInt(type.rawValue)) ?? .none }
    }
    public typealias CGEventMask = UInt64

    public enum NSTouch {
        public struct Phase: OptionSet, Sendable {
            public let rawValue: UInt
            public init(rawValue: UInt) { self.rawValue = rawValue }
            public static let began = Self(rawValue: 1), moved = Self(rawValue: 2), stationary = Self(rawValue: 4), ended = Self(rawValue: 8)
            public static let cancelled = Self(rawValue: 16)
        }
    }
#endif
