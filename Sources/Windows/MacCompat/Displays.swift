import WinSDK

// Displays and windows, in physical pixels of the virtual desktop with a top-left origin: the process is per-monitor DPI
// aware, so these are the numbers UI Automation and SendInput use too.

public typealias CGDirectDisplayID = UInt32
public typealias CGWindowID = UInt32
public enum CGError: Int32, Sendable { case success = 0, failure = 1000, illegalArgument = 1001 }

extension RECT {
    var cgRect: CGRect { CGRect(x: Int(left), y: Int(top), width: Int(right - left), height: Int(bottom - top)) }
}

struct Monitor { let id: CGDirectDisplayID, handle: HMONITOR, frame: CGRect, work: CGRect, main: Bool }

/// Windows names a display by its device ("\\.\DISPLAY1"); the number in it stays the same while the display is plugged in.
func monitors() -> [Monitor] {
    final class Found { var all: [Monitor] = [] }
    let found = Found()
    _ = EnumDisplayMonitors(
        nil, nil,
        { handle, _, _, context in
            var info = MONITORINFOEXW()
            info.cbSize = DWORD(MemoryLayout<MONITORINFOEXW>.size)
            let read = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: MONITORINFO.self, capacity: 1) { GetMonitorInfoW(handle, $0) } }
            guard read, let handle, let raw = UnsafeRawPointer(bitPattern: Int(context)) else { return true }
            let list = Unmanaged<Found>.fromOpaque(raw).takeUnretainedValue()
            let name = withUnsafeBytes(of: info.szDevice) { String(decodingCString: $0.bindMemory(to: WCHAR.self).baseAddress!, as: UTF16.self) }
            let id = CGDirectDisplayID(name.drop { !$0.isNumber }) ?? CGDirectDisplayID(list.all.count + 1)
            list.all.append(
                Monitor(id: id, handle: handle, frame: info.rcMonitor.cgRect, work: info.rcWork.cgRect, main: info.dwFlags & DWORD(MONITORINFOF_PRIMARY) != 0))
            return true
        }, LPARAM(Int(bitPattern: Unmanaged.passUnretained(found).toOpaque())))
    return withExtendedLifetime(found) { found.all }
}

public func CGMainDisplayID() -> CGDirectDisplayID { monitors().first(where: \.main)?.id ?? 1 }
public func CGDisplayBounds(_ id: CGDirectDisplayID) -> CGRect { monitors().first { $0.id == id }?.frame ?? .zero }

@discardableResult public func CGGetActiveDisplayList(
    _ max: UInt32, _ ids: UnsafeMutablePointer<CGDirectDisplayID>?, _ count: UnsafeMutablePointer<UInt32>?
) -> CGError {
    let all = monitors().prefix(Int(max))
    for (i, m) in all.enumerated() { ids?[i] = m.id }
    count?.pointee = UInt32(all.count)
    return .success
}

@discardableResult public func CGGetDisplaysWithPoint(
    _ point: CGPoint, _ max: UInt32, _ ids: UnsafeMutablePointer<CGDirectDisplayID>?, _ count: UnsafeMutablePointer<UInt32>?
) -> CGError {
    let here = monitors().filter { $0.frame.contains(point) }.prefix(Int(max))
    for (i, m) in here.enumerated() { ids?[i] = m.id }
    count?.pointee = UInt32(here.count)
    return .success
}

// MARK: windows

public let kCGNullWindowID: CGWindowID = 0
public enum CGWindowLevelKey { case popUpMenuWindow, normalWindow }
public func CGWindowLevelForKey(_ key: CGWindowLevelKey) -> Int32 { key == .popUpMenuWindow ? 101 : 0 }

public let kCGWindowOwnerPID = "kCGWindowOwnerPID", kCGWindowNumber = "kCGWindowNumber", kCGWindowLayer = "kCGWindowLayer"
public let kCGWindowBounds = "kCGWindowBounds", kCGWindowAlpha = "kCGWindowAlpha", kCGWindowOwnerName = "kCGWindowOwnerName"
public let kCGWindowName = "kCGWindowName"

public struct CGWindowListOption: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let optionOnScreenOnly = Self(rawValue: 1), excludeDesktopElements = Self(rawValue: 16), optionIncludingWindow = Self(rawValue: 8)
    public static let optionAll: Self = []
}

/// Windows as a person sees them.
public enum DesktopWindow {
    public static func id(_ hwnd: HWND) -> CGWindowID { CGWindowID(truncatingIfNeeded: Int(bitPattern: hwnd)) }
    public static func handle(_ id: CGWindowID) -> HWND? { HWND(bitPattern: Int(id)) }

    static func className(_ hwnd: HWND) -> String {
        var name = [WCHAR](repeating: 0, count: 256)
        let n = GetClassNameW(hwnd, &name, 256)
        return String(decoding: name.prefix(Int(max(0, n))), as: UTF16.self)
    }

    static func title(_ hwnd: HWND) -> String {
        // InternalGetWindowText never sends a message, so a window that hangs cannot hold Hover.
        var text = [WCHAR](repeating: 0, count: 512)
        let n = InternalGetWindowText(hwnd, &text, 512)
        return String(decoding: text.prefix(Int(max(0, n))), as: UTF16.self)
    }

    /// Without the invisible borders that GetWindowRect counts.
    public static func frame(_ hwnd: HWND) -> CGRect {
        var r = RECT()
        if DwmGetWindowAttribute(hwnd, DWORD(DWMWA_EXTENDED_FRAME_BOUNDS.rawValue), &r, DWORD(MemoryLayout<RECT>.size)) != S_OK { GetWindowRect(hwnd, &r) }
        return r.cgRect
    }

    /// Hidden by Windows although it says it is visible: a suspended store app, a window of another virtual desktop.
    static func cloaked(_ hwnd: HWND) -> Bool {
        var state: DWORD = 0
        return DwmGetWindowAttribute(hwnd, DWORD(DWMWA_CLOAKED.rawValue), &state, DWORD(MemoryLayout<DWORD>.size)) == S_OK && state != 0
    }

    /// The process whose app this is. A store app's window belongs to ApplicationFrameHost: its content says whose it is.
    public static func owner(_ hwnd: HWND) -> pid_t {
        var pid: DWORD = 0
        GetWindowThreadProcessId(hwnd, &pid)
        guard className(hwnd) == "ApplicationFrameWindow" else { return pid_t(bitPattern: pid) }
        let inner = "Windows.UI.Core.CoreWindow".withCString(encodedAs: UTF16.self) { FindWindowExW(hwnd, nil, $0, nil) }
        guard let inner else { return pid_t(bitPattern: pid) }
        var real: DWORD = 0
        GetWindowThreadProcessId(inner, &real)
        return pid_t(bitPattern: real == 0 ? pid : real)
    }

    static func isDesktop(_ hwnd: HWND) -> Bool { ["Progman", "WorkerW"].contains(className(hwnd)) }

    /// Front to back.
    public static func onScreen() -> [HWND] { all().filter { !IsIconic($0) } }
    /// The minimized ones too.
    static func all() -> [HWND] {
        final class Found { var all: [HWND] = [] }
        let found = Found()
        EnumWindows(
            { hwnd, context in
                guard let hwnd, let raw = UnsafeRawPointer(bitPattern: Int(context)) else { return true }
                if IsWindowVisible(hwnd), !DesktopWindow.cloaked(hwnd) {
                    Unmanaged<Found>.fromOpaque(raw).takeUnretainedValue().all.append(hwnd)
                }
                return true
            }, LPARAM(Int(bitPattern: Unmanaged.passUnretained(found).toOpaque())))
        return withExtendedLifetime(found) { found.all }
    }

    /// 0 for an ordinary window, more for what floats above them: a menu, a tooltip, the taskbar.
    static func layer(_ hwnd: HWND) -> Int {
        let ex = GetWindowLongW(hwnd, GWL_EXSTYLE)
        if ["Shell_TrayWnd", "Shell_SecondaryTrayWnd"].contains(className(hwnd)) { return 20 }
        if ex & LONG(WS_EX_TOOLWINDOW) != 0 || className(hwnd) == "#32768" { return 101 }
        return 0
    }

    /// Whether nothing shows through it in a picture of the desktop. Only what is sure counts: a program that draws its own transparency
    /// (an overlay as large as the display, such as Hover's own), a cut shape, or a window that keeps itself out of pictures hides nothing
    /// of what is under it.
    public static func isOpaque(_ hwnd: HWND) -> Bool {
        guard GetWindowLongW(hwnd, GWL_EXSTYLE) & LONG(WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_NOREDIRECTIONBITMAP) == 0 else { return false }
        var affinity: DWORD = 0
        guard GetWindowDisplayAffinity(hwnd, &affinity), affinity == DWORD(WDA_NONE) else { return false }
        var region = RECT()
        return GetWindowRgnBox(hwnd, &region) == 0
    }

    static func alpha(_ hwnd: HWND) -> Double {
        // All but clear, yet it takes the mouse: it counts as what Hover shows there.
        if className(hwnd) == touchClass { return 1 }
        guard GetWindowLongW(hwnd, GWL_EXSTYLE) & LONG(WS_EX_LAYERED) != 0 else { return 1 }
        var value: BYTE = 255, flags: DWORD = 0
        guard GetLayeredWindowAttributes(hwnd, nil, &value, &flags), flags & DWORD(LWA_ALPHA) != 0 else { return 1 }
        return Double(value) / 255
    }
}

/// One of this program's own windows, for the shared code that asks which ones let clicks through.
public struct OwnWindow {
    public let windowNumber: Int
    public let ignoresMouseEvents: Bool
    init(_ hwnd: HWND) {
        windowNumber = Int(DesktopWindow.id(hwnd))
        ignoresMouseEvents = GetWindowLongW(hwnd, GWL_EXSTYLE) & LONG(WS_EX_TRANSPARENT) != 0
    }
}

public func CGWindowListCopyWindowInfo(_ options: CGWindowListOption, _ relative: CGWindowID) -> CFArray? {
    let windows =
        options.contains(.optionIncludingWindow) ? [DesktopWindow.handle(relative)].compactMap { $0 }.filter { IsWindow($0) } : DesktopWindow.onScreen()
    var names: [pid_t: String] = [:]
    return windows.compactMap { hwnd -> [String: Any]? in
        if options.contains(.excludeDesktopElements), DesktopWindow.isDesktop(hwnd) { return nil }
        let r = DesktopWindow.frame(hwnd), pid = DesktopWindow.owner(hwnd)
        guard r.width > 0, r.height > 0 else { return nil }
        let name = names[pid] ?? RunningPrograms.name(pid)
        names[pid] = name
        let bounds: [String: CGFloat] = ["X": r.minX, "Y": r.minY, "Width": r.width, "Height": r.height]
        return [
            kCGWindowOwnerPID: NSNumber(value: pid), kCGWindowNumber: NSNumber(value: DesktopWindow.id(hwnd)),
            kCGWindowLayer: NSNumber(value: DesktopWindow.layer(hwnd)), kCGWindowAlpha: NSNumber(value: DesktopWindow.alpha(hwnd)),
            kCGWindowBounds: bounds, kCGWindowOwnerName: name, kCGWindowName: DesktopWindow.title(hwnd),
        ]
    }
}
