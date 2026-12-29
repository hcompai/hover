#if os(Linux)
    import CX11
    import Foundation

    /// A window of the X server, as the shared files of MacCompat name a window: its id in the pointer's bits.
    public typealias HWND = OpaquePointer

    /// The X server of `$DISPLAY`: one connection for the whole process, behind a lock, since Xlib is not safe across threads.
    enum X11 {
        private static let lock = NSRecursiveLock()
        nonisolated(unsafe) private static var opened: OpaquePointer?
        nonisolated(unsafe) private static var tried = false
        nonisolated(unsafe) private static var atoms: [String: Atom] = [:]

        /// Nil when there is no display.
        static func with<R>(_ body: (OpaquePointer) -> R) -> R? {
            lock.lock()
            defer { lock.unlock() }
            if !tried {
                tried = true
                // A window that closes between two calls must not end the process, as Xlib's own handler does.
                XSetErrorHandler { _, _ in 0 }
                opened = XOpenDisplay(nil)
            }
            guard let d = opened else { return nil }
            return body(d)
        }

        static var root: Window { with { XDefaultRootWindow($0) } ?? 0 }

        static func atom(_ d: OpaquePointer, _ name: String) -> Atom {
            if let known = atoms[name] { return known }
            let made = XInternAtom(d, name, 0)
            atoms[name] = made
            return made
        }

        /// A property as raw items: 32-bit ones come as `long`s, as Xlib gives them.
        private static func raw(_ d: OpaquePointer, _ w: Window, _ name: String) -> (format: Int32, items: Int, data: UnsafeMutablePointer<UInt8>)? {
            var type: Atom = 0, format: Int32 = 0, count: UInt = 0, after: UInt = 0
            var data: UnsafeMutablePointer<UInt8>?
            let anyPropertyType: Atom = 0
            guard XGetWindowProperty(d, w, atom(d, name), 0, 1 << 16, 0, anyPropertyType, &type, &format, &count, &after, &data) == 0,
                let data
            else { return nil }
            guard count > 0 else {
                XFree(data)
                return nil
            }
            return (format, Int(count), data)
        }

        static func longs(_ d: OpaquePointer, _ w: Window, _ name: String) -> [UInt] {
            guard let (format, count, data) = raw(d, w, name) else { return [] }
            defer { XFree(data) }
            guard format == 32 else { return [] }
            return data.withMemoryRebound(to: UInt.self, capacity: count) { Array(UnsafeBufferPointer(start: $0, count: count)) }
        }

        static func string(_ d: OpaquePointer, _ w: Window, _ name: String) -> String? {
            guard let (format, count, data) = raw(d, w, name) else { return nil }
            defer { XFree(data) }
            guard format == 8 else { return nil }
            return String(decoding: UnsafeBufferPointer(start: data, count: count), as: UTF8.self)
        }

        static func window(_ hwnd: HWND) -> Window { Window(UInt(bitPattern: Int(bitPattern: hwnd))) }
        static func handle(_ w: Window) -> HWND? { HWND(bitPattern: Int(bitPattern: UInt(w))) }

        /// Sends a client message to the root window, as EWMH asks of a pager.
        static func tell(_ d: OpaquePointer, _ w: Window, _ name: String, _ values: [Int]) {
            var e = XEvent()
            e.xclient.type = ClientMessage
            e.xclient.window = w
            e.xclient.message_type = atom(d, name)
            e.xclient.format = 32
            withUnsafeMutableBytes(of: &e.xclient.data) { raw in
                let longs = raw.bindMemory(to: Int.self)
                for (i, v) in values.prefix(5).enumerated() { longs[i] = v }
            }
            XSendEvent(d, XDefaultRootWindow(d), 0, SubstructureRedirectMask | SubstructureNotifyMask, &e)
            XFlush(d)
        }
    }

    // MARK: the few Win32 calls the shared files of MacCompat make

    func IsWindow(_ hwnd: HWND) -> Bool {
        X11.with { d in
            var a = XWindowAttributes()
            return XGetWindowAttributes(d, X11.window(hwnd), &a) != 0
        } ?? false
    }

    /// Minimized, or not shown at all.
    func IsIconic(_ hwnd: HWND) -> Bool {
        X11.with { d in
            let w = X11.window(hwnd)
            if X11.longs(d, w, "_NET_WM_STATE").contains(UInt(X11.atom(d, "_NET_WM_STATE_HIDDEN"))) { return true }
            var a = XWindowAttributes()
            return XGetWindowAttributes(d, w, &a) == 0 || a.map_state != IsViewable
        } ?? true
    }

    func GetForegroundWindow() -> HWND? {
        X11.with { d -> HWND? in
            guard let w = X11.longs(d, XDefaultRootWindow(d), "_NET_ACTIVE_WINDOW").first, w != 0 else { return nil }
            return X11.handle(Window(w))
        } ?? nil
    }

    func GetCurrentProcessId() -> UInt32 { UInt32(bitPattern: getpid()) }

    func Sleep(_ milliseconds: UInt32) { usleep(milliseconds * 1000) }
#endif
