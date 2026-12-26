import WinSDK

// Synthetic input. The shared code builds Quartz events; `post` turns each one into a SendInput call. Windows gives no way to
// set the modifiers of a single event: the shared code presses them as keys of their own, which is what an app sees here.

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
    public static let mouseEventClickState = Self(1), eventSourceUserData = Self(42)
}

public final class CGEvent {
    public let type: CGEventType
    public var flags: CGEventFlags = []
    public var location: CGPoint
    private var fields: [CGEventField: Int64] = [:]
    private enum What {
        case none
        case key(CGKeyCode, down: Bool)
        case mouse(DWORD, moves: Bool)
        case wheel(down: Int32, right: Int32)
    }
    private let what: What
    private var text: [UniChar] = []

    private init(_ type: CGEventType, _ what: What, at location: CGPoint) { self.type = type; self.what = what; self.location = location }

    static var pointer: CGPoint {
        var p = POINT()
        GetPhysicalCursorPos(&p)
        return CGPoint(x: Int(p.x), y: Int(p.y))
    }

    /// Where the pointer is.
    public convenience init?(source: CGEventSource?) { self.init(.null, .none, at: Self.pointer) }

    public convenience init?(keyboardEventSource source: CGEventSource?, virtualKey: CGKeyCode, keyDown: Bool) {
        self.init(keyDown ? .keyDown : .keyUp, .key(virtualKey, down: keyDown), at: Self.pointer)
    }

    public convenience init?(mouseEventSource source: CGEventSource?, mouseType: CGEventType, mouseCursorPosition p: CGPoint, mouseButton: CGMouseButton) {
        let button: Int32, moves: Bool
        // A press goes where the pointer is, as from a hand. The move comes first and on its own.
        switch mouseType {
        case .leftMouseDown: (button, moves) = (MOUSEEVENTF_LEFTDOWN, false)
        case .leftMouseUp: (button, moves) = (MOUSEEVENTF_LEFTUP, false)
        case .rightMouseDown: (button, moves) = (MOUSEEVENTF_RIGHTDOWN, false)
        case .rightMouseUp: (button, moves) = (MOUSEEVENTF_RIGHTUP, false)
        case .otherMouseDown: (button, moves) = (MOUSEEVENTF_MIDDLEDOWN, false)
        case .otherMouseUp: (button, moves) = (MOUSEEVENTF_MIDDLEUP, false)
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged: (button, moves) = (0, true)
        default: return nil
        }
        self.init(mouseType, .mouse(DWORD(button), moves: moves), at: p)
    }

    public convenience init?(
        scrollWheelEvent2Source source: CGEventSource?, units: CGScrollEventUnit, wheelCount: UInt32, wheel1: Int32, wheel2: Int32, wheel3: Int32
    ) {
        // A notch is 120 and scrolls three lines, about 100 pixels.
        let unit: Double = units == .line ? 120.0 / 3 : 120.0 / 100
        self.init(.scrollWheel, .wheel(down: Int32(Double(wheel1) * unit), right: Int32(Double(-wheel2) * unit)), at: Self.pointer)
    }

    public func setIntegerValueField(_ field: CGEventField, value: Int64) { fields[field] = value }
    public func getIntegerValueField(_ field: CGEventField) -> Int64 { fields[field] ?? 0 }
    public func keyboardSetUnicodeString(stringLength: Int, unicodeString: UnsafePointer<UniChar>?) {
        text = unicodeString.map { Array(UnsafeBufferPointer(start: $0, count: stringLength)) } ?? []
    }

    /// The last events Windows refused: another program with more rights is in front (UIPI), or the desktop is locked.
    nonisolated(unsafe) public private(set) static var refused = 0

    public func post(tap: CGEventTapLocation) {
        let tag = ULONG_PTR(truncatingIfNeeded: getIntegerValueField(.eventSourceUserData))
        var inputs: [INPUT] = []
        func mouse(_ flags: Int32, x: LONG = 0, y: LONG = 0, data: Int32 = 0) {
            var i = INPUT(); i.type = DWORD(INPUT_MOUSE)
            i.mi = MOUSEINPUT(dx: x, dy: y, mouseData: DWORD(bitPattern: data), dwFlags: DWORD(flags), time: 0, dwExtraInfo: tag)
            inputs.append(i)
        }
        func key(_ vk: WORD, _ scan: WORD, _ flags: DWORD) {
            var i = INPUT(); i.type = DWORD(INPUT_KEYBOARD)
            i.ki = KEYBDINPUT(wVk: vk, wScan: scan, dwFlags: flags, time: 0, dwExtraInfo: tag)
            inputs.append(i)
        }
        func move(to p: CGPoint) {
            // 0 to 65535 over the whole virtual desktop, aimed at the middle of the pixel.
            let x = Double(GetSystemMetrics(SM_XVIRTUALSCREEN)), y = Double(GetSystemMetrics(SM_YVIRTUALSCREEN))
            let w = Double(GetSystemMetrics(SM_CXVIRTUALSCREEN)), h = Double(GetSystemMetrics(SM_CYVIRTUALSCREEN))
            guard w > 0, h > 0 else { return }
            let nx = ((Double(p.x).rounded(.down) - x) * 65536 + 32768) / w, ny = ((Double(p.y).rounded(.down) - y) * 65536 + 32768) / h
            mouse(
                MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK, x: LONG(min(65535, max(0, nx))), y: LONG(min(65535, max(0, ny))))
        }
        switch what {
        case .none: return
        case .mouse(let button, let moves):
            if moves { move(to: location) } else { mouse(Int32(bitPattern: button)) }
        case .wheel(let down, let right):
            if down != 0 { mouse(MOUSEEVENTF_WHEEL, data: down) }
            if right != 0 { mouse(MOUSEEVENTF_HWHEEL, data: right) }
        case .key(let code, let down):
            let up = down ? 0 : DWORD(KEYEVENTF_KEYUP)
            if !text.isEmpty {
                for unit in text { key(0, unit, DWORD(KEYEVENTF_UNICODE) | up) }
            } else if let k = WindowsKey(code) {
                key(k.vk, k.scan, (k.extended ? DWORD(KEYEVENTF_EXTENDEDKEY) : 0) | up)
            }
        }
        guard !inputs.isEmpty else { return }
        let sent = SendInput(UINT(inputs.count), &inputs, Int32(MemoryLayout<INPUT>.size))
        Self.refused = sent == UINT(inputs.count) ? 0 : Self.refused + 1
    }
}
