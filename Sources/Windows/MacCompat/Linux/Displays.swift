#if os(Linux)
    import CX11
    import Foundation

    // The display and its windows, in pixels with a top-left origin. One X screen is one display here: a point is a pixel.

    public typealias CGDirectDisplayID = UInt32
    public typealias CGWindowID = UInt32
    public enum CGError: Int32, Sendable { case success = 0, failure = 1000, illegalArgument = 1001 }

    private let screenID: CGDirectDisplayID = 1

    public func CGMainDisplayID() -> CGDirectDisplayID { screenID }
    public func CGDisplayBounds(_ id: CGDirectDisplayID) -> CGRect {
        guard id == screenID else { return .zero }
        return X11.with { d in
            let s = XDefaultScreen(d)
            return CGRect(x: 0, y: 0, width: Int(XDisplayWidth(d, s)), height: Int(XDisplayHeight(d, s)))
        } ?? .zero
    }

    @discardableResult public func CGGetActiveDisplayList(
        _ max: UInt32, _ ids: UnsafeMutablePointer<CGDirectDisplayID>?, _ count: UnsafeMutablePointer<UInt32>?
    ) -> CGError {
        let here = max > 0 && !CGDisplayBounds(screenID).isEmpty
        if here { ids?[0] = screenID }
        count?.pointee = here ? 1 : 0
        return .success
    }

    @discardableResult public func CGGetDisplaysWithPoint(
        _ point: CGPoint, _ max: UInt32, _ ids: UnsafeMutablePointer<CGDirectDisplayID>?, _ count: UnsafeMutablePointer<UInt32>?
    ) -> CGError {
        let here = max > 0 && CGDisplayBounds(screenID).contains(point)
        if here { ids?[0] = screenID }
        count?.pointee = here ? 1 : 0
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

    /// The windows the window manager keeps (EWMH), as a person sees them.
    public enum DesktopWindow {
        public static func id(_ hwnd: HWND) -> CGWindowID { CGWindowID(truncatingIfNeeded: X11.window(hwnd)) }
        public static func handle(_ id: CGWindowID) -> HWND? { X11.handle(Window(id)) }

        /// The class of WM_CLASS ("Chromium", "Google-chrome").
        static func className(_ hwnd: HWND) -> String {
            X11.with { d in
                let parts = X11.string(d, X11.window(hwnd), "WM_CLASS")?.split(separator: "\0").map(String.init) ?? []
                return parts.last ?? ""
            } ?? ""
        }

        static func title(_ hwnd: HWND) -> String {
            X11.with { d in
                let w = X11.window(hwnd)
                return X11.string(d, w, "_NET_WM_NAME") ?? X11.string(d, w, "WM_NAME") ?? ""
            } ?? ""
        }

        /// The window's content on the screen, without the frame the window manager draws.
        public static func frame(_ hwnd: HWND) -> CGRect {
            X11.with { d in
                let w = X11.window(hwnd)
                var a = XWindowAttributes(), x: Int32 = 0, y: Int32 = 0, child: Window = 0
                guard XGetWindowAttributes(d, w, &a) != 0, XTranslateCoordinates(d, w, XDefaultRootWindow(d), 0, 0, &x, &y, &child) != 0 else {
                    return CGRect.zero
                }
                return CGRect(x: Int(x), y: Int(y), width: Int(a.width), height: Int(a.height))
            } ?? .zero
        }

        public static func owner(_ hwnd: HWND) -> pid_t {
            X11.with { d in X11.longs(d, X11.window(hwnd), "_NET_WM_PID").first.map { pid_t(truncatingIfNeeded: $0) } ?? 0 } ?? 0
        }

        static func isDesktop(_ hwnd: HWND) -> Bool { type(hwnd).contains("_NET_WM_WINDOW_TYPE_DESKTOP") }

        private static func type(_ hwnd: HWND) -> [String] {
            X11.with { d in
                X11.longs(d, X11.window(hwnd), "_NET_WM_WINDOW_TYPE").compactMap { atom -> String? in
                    guard let name = XGetAtomName(d, Atom(atom)) else { return nil }
                    defer { XFree(name) }
                    return String(cString: name)
                }
            } ?? []
        }

        /// Front to back.
        public static func onScreen() -> [HWND] { all().filter { !IsIconic($0) } }
        /// The minimized ones too.
        static func all() -> [HWND] {
            X11.with { d in
                // Bottom to top; a server without a window manager has its top-level windows only.
                var list = X11.longs(d, XDefaultRootWindow(d), "_NET_CLIENT_LIST_STACKING")
                if list.isEmpty { list = topLevel(d) }
                return list.reversed().compactMap { X11.handle(Window($0)) }
            } ?? []
        }

        private static func topLevel(_ d: OpaquePointer) -> [UInt] {
            var root: Window = 0, parent: Window = 0, children: UnsafeMutablePointer<Window>?, count: UInt32 = 0
            guard XQueryTree(d, XDefaultRootWindow(d), &root, &parent, &children, &count) != 0, let children else { return [] }
            defer { XFree(children) }
            return (0..<Int(count)).map { UInt(children[$0]) }.filter { X11.string(d, Window($0), "WM_CLASS") != nil }
        }

        /// 0 for an ordinary window, more for what floats above them: a panel, a menu, a tooltip.
        static func layer(_ hwnd: HWND) -> Int {
            let types = type(hwnd)
            if types.contains("_NET_WM_WINDOW_TYPE_DOCK") { return 20 }
            let floating = ["MENU", "POPUP_MENU", "DROPDOWN_MENU", "TOOLTIP", "NOTIFICATION", "COMBO"].map { "_NET_WM_WINDOW_TYPE_" + $0 }
            return types.contains(where: floating.contains) ? 101 : 0
        }

        /// The screen is read as it is composed: a window hides what is under it.
        public static func isOpaque(_ hwnd: HWND) -> Bool { true }

        static func alpha(_ hwnd: HWND) -> Double { 1 }

        /// Raises it and gives it the keyboard, through the window manager.
        @discardableResult static func activate(_ hwnd: HWND) -> Bool {
            X11.with { d in
                let w = X11.window(hwnd)
                // 2: a pager asks, which window managers do not refuse.
                X11.tell(d, w, "_NET_ACTIVE_WINDOW", [2, Int(CurrentTime), 0])
                XMapRaised(d, w)
                XFlush(d)
            }
            for _ in 0..<30 {
                if GetForegroundWindow() == hwnd { return true }
                Sleep(10)
            }
            return false
        }
    }

    /// Moves, sizes or minimizes a window, for Accessibility's position, size and minimized attributes.
    func place(_ hwnd: HWND, _ name: String, _ value: Any) -> Bool {
        X11.with { d in
            let w = X11.window(hwnd)
            defer { XFlush(d) }
            if name == kAXMinimizedAttribute {
                if value as? Bool == true { return XIconifyWindow(d, w, XDefaultScreen(d)) != 0 }
                return DesktopWindow.activate(hwnd)
            }
            switch (value as? AXValue)?.content {
            case .point(let p): return XMoveWindow(d, w, Int32(p.x), Int32(p.y)) != 0
            case .size(let s): return XResizeWindow(d, w, UInt32(max(1, s.width)), UInt32(max(1, s.height))) != 0
            default: return false
            }
        } ?? false
    }

    /// One of this program's own windows: it has none here.
    public struct OwnWindow {
        public let windowNumber: Int
        public let ignoresMouseEvents: Bool
    }

    public func CGWindowListCopyWindowInfo(_ options: CGWindowListOption, _ relative: CGWindowID) -> CFArray? {
        let windows = options.contains(.optionIncludingWindow) ? [DesktopWindow.handle(relative)].compactMap { $0 }.filter(IsWindow) : DesktopWindow.onScreen()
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
#endif
