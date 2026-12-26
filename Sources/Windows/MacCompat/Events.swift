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

/// Nanoseconds since the PC started.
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
        case mouse(DWORD, moves: Bool)
        case wheel(down: Int32, right: Int32)
    }
    private let what: What
    var key: CGKeyCode { if case .key(let code, _) = what { return code } else { return 0 } }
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
        fields[.scrollWheelEventIsContinuous] = units == .pixel ? 1 : 0
        fields[.scrollWheelEventPointDeltaAxis1] = Int64(wheel1)
        fields[.scrollWheelEventPointDeltaAxis2] = Int64(wheel2)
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
                // The two halves of an emoji go together.
                var i = 0
                while down, i < text.count {
                    let letter = text[i..<min(text.count, UTF16.isLeadSurrogate(text[i]) ? i + 2 : i + 1)]
                    i += letter.count
                    if let stroke = WindowsKey.stroke(letter.first!) {
                        let altGr = DWORD(KEYEVENTF_EXTENDEDKEY)
                        for held in stroke.held { key(held, 0, held == WORD(VK_RMENU) ? altGr : 0) }
                        key(stroke.vk, stroke.scan, 0)
                        key(stroke.vk, stroke.scan, DWORD(KEYEVENTF_KEYUP))
                        for held in stroke.held.reversed() { key(held, 0, DWORD(KEYEVENTF_KEYUP) | (held == WORD(VK_RMENU) ? altGr : 0)) }
                    } else {
                        for unit in letter { key(0, unit, DWORD(KEYEVENTF_UNICODE)) }
                        for unit in letter { key(0, unit, DWORD(KEYEVENTF_UNICODE | KEYEVENTF_KEYUP)) }
                    }
                }
            } else if let k = WindowsKey(code) {
                key(k.vk, k.scan, (k.extended ? DWORD(KEYEVENTF_EXTENDEDKEY) : 0) | up)
            }
        }
        guard !inputs.isEmpty else { return }
        let sent = SendInput(UINT(inputs.count), &inputs, Int32(MemoryLayout<INPUT>.size))
        Self.refused = sent == UINT(inputs.count) ? 0 : Self.refused + 1
    }
}

// MARK: to one program, without the real pointer or keyboard

extension CGEvent {
    /// Sent as messages to the window of `pid` that has the keyboard there, or that is under the point. False when there is none.
    /// A program asks Windows, not the message, which modifiers are down: a shortcut would arrive as its bare letter, so none is sent.
    @discardableResult public func postToPid(_ pid: pid_t) -> Bool {
        let windows = DesktopWindow.onScreen().filter { DesktopWindow.owner($0) == pid && DesktopWindow.layer($0) == 0 }
        guard let top = windows.first else { return false }
        switch what {
        case .none: return true
        case .key(let code, let down):
            var info = GUITHREADINFO()
            info.cbSize = DWORD(MemoryLayout<GUITHREADINFO>.size)
            guard GetGUIThreadInfo(GetWindowThreadProcessId(top, nil), &info), let field = info.hwndFocus else { return false }
            if !text.isEmpty { return !down || text.allSatisfy { PostMessageW(field, UINT(WM_CHAR), WPARAM($0), 1) } }
            guard flags.isDisjoint(with: [.maskCommand, .maskControl, .maskAlternate, .maskShift]), let k = WindowsKey(code) else { return false }
            let about = 1 | LPARAM(k.scan) << 16 | (k.extended ? 1 << 24 : 0) | (down ? 0 : 0xC000_0000)
            return PostMessageW(field, UINT(down ? WM_KEYDOWN : WM_KEYUP), WPARAM(k.vk), about)
        case .mouse, .wheel:
            guard let root = windows.first(where: { DesktopWindow.frame($0).contains(location) }) else { return false }
            let at = POINT(x: LONG(location.x), y: LONG(location.y))
            var window = root, p = at
            while true {
                p = at
                ScreenToClient(window, &p)
                guard let child = ChildWindowFromPointEx(window, p, UINT(CWP_SKIPINVISIBLE | CWP_SKIPDISABLED | CWP_SKIPTRANSPARENT)), child != window
                else { break }
                window = child
            }
            func pack(_ x: LONG, _ y: LONG) -> LPARAM {
                LPARAM(Int32(bitPattern: UInt32(truncatingIfNeeded: y) << 16 | UInt32(truncatingIfNeeded: x) & 0xffff))
            }
            if case .wheel(let down, let right) = what {
                func turn(_ message: Int32, _ by: Int32) -> Bool {
                    by == 0 || PostMessageW(window, UINT(message), WPARAM(UInt32(truncatingIfNeeded: by) << 16), pack(at.x, at.y))
                }
                return turn(WM_MOUSEWHEEL, down) && turn(WM_MOUSEHWHEEL, right)
            }
            guard flags.isDisjoint(with: [.maskCommand, .maskControl, .maskAlternate, .maskShift]) else { return false }
            let twice = getIntegerValueField(.mouseEventClickState) == 2
            switch type {
            case .leftMouseDown: return PostMessageW(window, UINT(twice ? WM_LBUTTONDBLCLK : WM_LBUTTONDOWN), WPARAM(MK_LBUTTON), pack(p.x, p.y))
            case .leftMouseUp: return PostMessageW(window, UINT(WM_LBUTTONUP), 0, pack(p.x, p.y))
            default: return false
            }
        }
    }
}

extension WindowsKey {
    struct Stroke { let vk: WORD, scan: WORD, held: [WORD] }
    /// The keys that write a letter on the layout in use, as a hand would press them. Windows also takes a letter without a key, but a
    /// program that is slow to ask for it is given the last one sent in its place: such letters go one by one (`isTyped`).
    static func stroke(_ letter: UInt16) -> Stroke? {
        guard letter >= 32, let layout, !ImmIsIME(layout) else { return nil }
        let found = VkKeyScanExW(letter, layout)
        guard found != -1 else { return nil }
        let vk = WORD(found & 0xFF), scan = WORD(truncatingIfNeeded: MapVirtualKeyExW(UINT(vk), UINT(MAPVK_VK_TO_VSC), layout)),
            caps = GetKeyState(VK_CAPITAL) & 1
        guard scan != 0 else { return nil }
        // Caps Lock changes more than the letters on some layouts: what the keys give is asked, not guessed.
        for held in [[], [VK_SHIFT], [VK_CONTROL, VK_MENU]] as [[Int32]] {
            var state = [BYTE](repeating: 0, count: 256), out = [WCHAR](repeating: 0, count: 8)
            for key in held { state[Int(key)] = 0x80 }
            state[Int(VK_CAPITAL)] = BYTE(caps)
            // 4: asking changes nothing for the next key.
            guard ToUnicodeEx(UINT(vk), UINT(scan), &state, &out, 8, 4, layout) == 1, out[0] == letter else { continue }
            return Stroke(vk: vk, scan: scan, held: held == [VK_CONTROL, VK_MENU] ? [WORD(VK_RMENU)] : held.map(WORD.init))
        }
        return nil
    }
}
extension CGEvent {
    /// A key of the layout in use writes it. Anything else has to be given the time to be read.
    public static func isTyped(_ letter: UInt16) -> Bool { WindowsKey.stroke(letter) != nil }
}
