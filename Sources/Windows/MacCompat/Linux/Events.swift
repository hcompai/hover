#if os(Linux)
    import Carbon.HIToolbox
    import CX11
    import Foundation

    // Synthetic input. The shared code builds Quartz events; `post` turns each one into XTest calls. As on Windows, an event carries
    // no modifiers of its own: the shared code presses them as keys, and X knows them from those.

    public typealias CGKeyCode = UInt16
    public enum CGMouseButton: UInt32, Sendable { case left = 0, right, center }
    public enum CGEventTapLocation: Sendable { case cghidEventTap, cgSessionEventTap }
    public enum CGScrollEventUnit: Sendable { case pixel, line }
    public enum CGEventSourceStateID: Sendable { case privateState, hidSystemState, combinedSessionState }

    public final class CGEventSource: @unchecked Sendable {
        public init?(stateID: CGEventSourceStateID) {}
        public var keyboardType: UInt32 { 0 }
    }

    public enum CGEventType: UInt32, Sendable {
        case null = 0, leftMouseDown = 1, leftMouseUp, rightMouseDown, rightMouseUp, mouseMoved, leftMouseDragged, rightMouseDragged
        case keyDown = 10, keyUp, flagsChanged
        case scrollWheel = 22, otherMouseDown = 25, otherMouseUp, otherMouseDragged
        case gesture = 29, magnify, swipe, rotate = 18, smartMagnify = 32
        case tapDisabledByTimeout = 0xFFFF_FFFE, tapDisabledByUserInput = 0xFFFF_FFFF
    }

    public struct CGEventFlags: OptionSet, Hashable, Sendable {
        public let rawValue: UInt64
        public init(rawValue: UInt64) { self.rawValue = rawValue }
        public static let maskShift = Self(rawValue: 0x20000), maskControl = Self(rawValue: 0x40000), maskAlternate = Self(rawValue: 0x80000)
        public static let maskCommand = Self(rawValue: 0x100000), maskNumericPad = Self(rawValue: 0x200000), maskSecondaryFn = Self(rawValue: 0x800000)
    }

    public struct CGEventField: Hashable, Sendable {
        public let rawValue: UInt32
        public init?(rawValue: UInt32) { self.rawValue = rawValue }
        private init(_ value: UInt32) { rawValue = value }
        public static let mouseEventClickState = Self(1), mouseEventDeltaX = Self(4), mouseEventDeltaY = Self(5), eventSourceUserData = Self(42)
        public static let scrollWheelEventPointDeltaAxis1 = Self(96), scrollWheelEventPointDeltaAxis2 = Self(97)
        public static let scrollWheelEventIsContinuous = Self(88), scrollWheelEventScrollPhase = Self(99), scrollWheelEventMomentumPhase = Self(123)
    }

    /// Nanoseconds since the computer started.
    public typealias CGEventTimestamp = UInt64

    public final class CGEvent {
        public var type: CGEventType
        public var timestamp: CGEventTimestamp = 0
        public var flags: CGEventFlags = []
        public var location: CGPoint
        private var fields: [CGEventField: Int64] = [:]
        private enum What {
            case none
            case key(CGKeyCode, down: Bool)
            case mouse(button: UInt32, down: Bool)
            case move
            /// In notches: up and left are positive, as on the Mac.
            case wheel(up: Int, left: Int)
        }
        private let what: What
        var key: CGKeyCode { if case .key(let code, _) = what { return code } else { return 0 } }
        private var text: [UniChar] = []

        private init(_ type: CGEventType, _ what: What, at location: CGPoint) { self.type = type; self.what = what; self.location = location }

        static var pointer: CGPoint {
            X11.with { d in
                var root: Window = 0, child: Window = 0, x: Int32 = 0, y: Int32 = 0, wx: Int32 = 0, wy: Int32 = 0, mask: UInt32 = 0
                XQueryPointer(d, XDefaultRootWindow(d), &root, &child, &x, &y, &wx, &wy, &mask)
                return CGPoint(x: Int(x), y: Int(y))
            } ?? .zero
        }

        /// Where the pointer is.
        public convenience init?(source: CGEventSource?) { self.init(.null, .none, at: Self.pointer) }

        public convenience init?(keyboardEventSource source: CGEventSource?, virtualKey: CGKeyCode, keyDown: Bool) {
            self.init(keyDown ? .keyDown : .keyUp, .key(virtualKey, down: keyDown), at: Self.pointer)
        }

        public convenience init?(mouseEventSource source: CGEventSource?, mouseType: CGEventType, mouseCursorPosition p: CGPoint, mouseButton: CGMouseButton) {
            // A press goes where the pointer is, as from a hand. The move comes first and on its own.
            let what: What
            switch mouseType {
            case .leftMouseDown: what = .mouse(button: 1, down: true)
            case .leftMouseUp: what = .mouse(button: 1, down: false)
            case .rightMouseDown: what = .mouse(button: 3, down: true)
            case .rightMouseUp: what = .mouse(button: 3, down: false)
            case .otherMouseDown: what = .mouse(button: 2, down: true)
            case .otherMouseUp: what = .mouse(button: 2, down: false)
            case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged: what = .move
            default: return nil
            }
            self.init(mouseType, what, at: p)
        }

        public convenience init?(
            scrollWheelEvent2Source source: CGEventSource?, units: CGScrollEventUnit, wheelCount: UInt32, wheel1: Int32, wheel2: Int32, wheel3: Int32
        ) {
            // A notch scrolls three lines, about 100 pixels; a smaller step still scrolls one.
            let per = units == .line ? 3.0 : 100.0
            func notches(_ v: Int32) -> Int { v == 0 ? 0 : Int(v.signum()) * max(1, Int((Double(abs(v)) / per).rounded())) }
            self.init(.scrollWheel, .wheel(up: notches(wheel1), left: notches(wheel2)), at: Self.pointer)
            fields[.scrollWheelEventIsContinuous] = units == .pixel ? 1 : 0
            fields[.scrollWheelEventPointDeltaAxis1] = Int64(wheel1)
            fields[.scrollWheelEventPointDeltaAxis2] = Int64(wheel2)
        }

        public func setIntegerValueField(_ field: CGEventField, value: Int64) { fields[field] = value }
        public func getIntegerValueField(_ field: CGEventField) -> Int64 { fields[field] ?? 0 }
        public func keyboardSetUnicodeString(stringLength: Int, unicodeString: UnsafePointer<UniChar>?) {
            text = unicodeString.map { Array(UnsafeBufferPointer(start: $0, count: stringLength)) } ?? []
        }

        /// X refuses nothing that XTest sends.
        public static let refused = 0

        public func post(tap: CGEventTapLocation) {
            X11.with { d in
                switch what {
                case .none: return
                case .move: XTestFakeMotionEvent(d, -1, Int32(location.x.rounded(.down)), Int32(location.y.rounded(.down)), 0)
                case .mouse(let button, let down): XTestFakeButtonEvent(d, button, down ? 1 : 0, 0)
                case .wheel(let up, let left):
                    for (count, positive, negative) in [(up, UInt32(4), UInt32(5)), (left, UInt32(6), UInt32(7))] where count != 0 {
                        for _ in 0..<abs(count) {
                            XTestFakeButtonEvent(d, count > 0 ? positive : negative, 1, 0)
                            XTestFakeButtonEvent(d, count > 0 ? positive : negative, 0, 0)
                        }
                    }
                case .key(let code, let down):
                    if !text.isEmpty {
                        // Typed on the key up of the pair, as the Mac types it on the key down only.
                        if down { LinuxKey.type(d, String(decoding: text, as: UTF16.self)) }
                    } else if let keysym = LinuxKey.keysym(code) {
                        let kc = XKeysymToKeycode(d, keysym)
                        if kc != 0 { XTestFakeKeyEvent(d, UInt32(kc), down ? 1 : 0, 0) }
                    }
                }
                XFlush(d)
            }
        }
    }

    extension CGEvent {
        /// Input to a program that is not in front: X gives no way to do it that programs trust.
        @discardableResult public func postToPid(_ pid: pid_t) -> Bool { false }

        /// A key of the keyboard in use writes it. Anything else has to be given the time to be read.
        public static func isTyped(_ letter: UInt16) -> Bool {
            guard let scalar = UnicodeScalar(letter) else { return false }
            return X11.with { d in LinuxKey.stroke(d, LinuxKey.keysym(of: scalar)) != nil } ?? false
        }
    }

    /// The keys of X behind the shared code's key numbers. ⌘ is Ctrl here, where copy, paste, save and send are; ⌃ is the Super key.
    enum LinuxKey {
        static let fixed: [Int: KeySym] = {
            var m: [Int: KeySym] = [
                kVK_Return: 0xFF0D, kVK_Tab: 0xFF09, kVK_Space: 0x20, kVK_Delete: 0xFF08, kVK_ForwardDelete: 0xFFFF, kVK_Escape: 0xFF1B,
                kVK_Home: 0xFF50, kVK_End: 0xFF57, kVK_PageUp: 0xFF55, kVK_PageDown: 0xFF56, kVK_LeftArrow: 0xFF51, kVK_UpArrow: 0xFF52,
                kVK_RightArrow: 0xFF53, kVK_DownArrow: 0xFF54, kVK_Shift: 0xFFE1, kVK_Option: 0xFFE9, kVK_Command: 0xFFE3, kVK_Control: 0xFFEB,
                kVK_ANSI_KeypadPlus: 0xFFAB, kVK_ANSI_KeypadMinus: 0xFFAD,
            ]
            let f = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12]
            for (i, code) in f.enumerated() { m[code] = KeySym(0xFFBE + i) }
            return m
        }()

        /// Places of the character keys, as Linux numbers them (evdev, as PC scan codes): X adds 8.
        static let places: [Int: UInt8] = [
            kVK_ANSI_Grave: 41, kVK_ANSI_1: 2, kVK_ANSI_2: 3, kVK_ANSI_3: 4, kVK_ANSI_4: 5, kVK_ANSI_5: 6, kVK_ANSI_6: 7, kVK_ANSI_7: 8,
            kVK_ANSI_8: 9, kVK_ANSI_9: 10, kVK_ANSI_0: 11, kVK_ANSI_Minus: 12, kVK_ANSI_Equal: 13, kVK_ANSI_Q: 16, kVK_ANSI_W: 17, kVK_ANSI_E: 18,
            kVK_ANSI_R: 19, kVK_ANSI_T: 20, kVK_ANSI_Y: 21, kVK_ANSI_U: 22, kVK_ANSI_I: 23, kVK_ANSI_O: 24, kVK_ANSI_P: 25, kVK_ANSI_LeftBracket: 26,
            kVK_ANSI_RightBracket: 27, kVK_ANSI_A: 30, kVK_ANSI_S: 31, kVK_ANSI_D: 32, kVK_ANSI_F: 33, kVK_ANSI_G: 34, kVK_ANSI_H: 35,
            kVK_ANSI_J: 36, kVK_ANSI_K: 37, kVK_ANSI_L: 38, kVK_ANSI_Semicolon: 39, kVK_ANSI_Quote: 40, kVK_ANSI_Backslash: 43, kVK_ANSI_Z: 44,
            kVK_ANSI_X: 45, kVK_ANSI_C: 46, kVK_ANSI_V: 47, kVK_ANSI_B: 48, kVK_ANSI_N: 49, kVK_ANSI_M: 50, kVK_ANSI_Comma: 51,
            kVK_ANSI_Period: 52, kVK_ANSI_Slash: 53,
        ]

        /// What a key gives on the keyboard in use, at a level: 0 alone, 1 with Shift, 2 with AltGr.
        static func keysym(_ d: OpaquePointer, place: UInt8, level: Int32) -> KeySym {
            XkbKeycodeToKeysym(d, KeyCode(place + 8), 0, level)
        }

        static func keysym(_ code: CGKeyCode) -> KeySym? {
            if let fixed = fixed[Int(code)] { return fixed }
            guard let place = places[Int(code)] else { return nil }
            return X11.with { d in keysym(d, place: place, level: 0) }
        }

        /// Latin-1 has its own keysyms; the rest of Unicode is 0x0100_0000 more than its number.
        static func keysym(of scalar: UnicodeScalar) -> KeySym {
            switch scalar.value {
            case 0x0A, 0x0D: return 0xFF0D
            case 0x09: return 0xFF09
            case 0x20...0x7E, 0xA0...0xFF: return KeySym(scalar.value)
            default: return KeySym(0x0100_0000 + scalar.value)
            }
        }

        static func character(_ keysym: KeySym) -> Character? {
            switch keysym {
            case 0x20...0x7E, 0xA0...0xFF: return UnicodeScalar(UInt32(keysym)).map(Character.init)
            case 0x0100_0100...0x0110_FFFF: return UnicodeScalar(UInt32(keysym - 0x0100_0000)).map(Character.init)
            default: return nil
            }
        }

        /// The key that types it, with Shift or not; nil when the keyboard has none.
        static func stroke(_ d: OpaquePointer, _ keysym: KeySym) -> (code: KeyCode, shift: Bool)? {
            let code = XKeysymToKeycode(d, keysym)
            guard code != 0 else { return nil }
            if XkbKeycodeToKeysym(d, code, 0, 0) == keysym { return (code, false) }
            if XkbKeycodeToKeysym(d, code, 0, 1) == keysym { return (code, true) }
            return nil
        }

        /// A key without a symbol, lent to the characters the keyboard does not have.
        nonisolated(unsafe) private static var spare: KeyCode?

        private static func findSpare(_ d: OpaquePointer) -> KeyCode? {
            var low: Int32 = 0, high: Int32 = 0
            XDisplayKeycodes(d, &low, &high)
            var per: Int32 = 0
            guard let map = XGetKeyboardMapping(d, KeyCode(low), high - low + 1, &per) else { return nil }
            defer { XFree(map) }
            for code in stride(from: high, through: low, by: -1) {
                let row = Int(code - low) * Int(per)
                if (0..<Int(per)).allSatisfy({ map[row + $0] == 0 }) { return KeyCode(code) }
            }
            return nil
        }

        static func type(_ d: OpaquePointer, _ text: String) {
            let shift = XKeysymToKeycode(d, 0xFFE1)
            for scalar in text.unicodeScalars {
                let keysym = keysym(of: scalar)
                if let (code, shifted) = stroke(d, keysym) {
                    if shifted { XTestFakeKeyEvent(d, UInt32(shift), 1, 0) }
                    XTestFakeKeyEvent(d, UInt32(code), 1, 0)
                    XTestFakeKeyEvent(d, UInt32(code), 0, 0)
                    if shifted { XTestFakeKeyEvent(d, UInt32(shift), 0, 0) }
                    continue
                }
                if spare == nil { spare = findSpare(d) }
                guard let spare else { continue }
                // The program reads the key's symbol when it gets the key: it must not change before then.
                var both = [keysym, keysym]
                XChangeKeyboardMapping(d, Int32(spare), 2, &both, 1)
                XSync(d, 0)
                usleep(20_000)
                XTestFakeKeyEvent(d, UInt32(spare), 1, 0)
                XTestFakeKeyEvent(d, UInt32(spare), 0, 0)
                XSync(d, 0)
                usleep(20_000)
            }
        }
    }
#endif
