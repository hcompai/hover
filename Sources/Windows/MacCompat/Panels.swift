import CHoverWin
import Foundation
import WinSDK

// Screens, windows and the loop that runs them. AppKit's space, in points with `y` going up, over Windows' pixels: each display keeps
// the corner it has in pixels and its own scale, so that two displays never cover each other.

public final class NSScreen: @unchecked Sendable {
    let id: CGDirectDisplayID
    /// In pixels, from the top.
    public let pixels: CGRect
    public let frame: CGRect, visibleFrame: CGRect, backingScaleFactor: CGFloat
    public var deviceDescription: [NSDeviceDescriptionKey: Any] { [NSDeviceDescriptionKey("NSScreenNumber"): id] }

    private init(_ m: Monitor, scale: CGFloat, base: CGFloat) {
        (id, pixels) = (m.id, m.frame)
        func points(_ r: CGRect) -> CGRect {
            let x = m.frame.minX + (r.minX - m.frame.minX) / scale, y = m.frame.minY + (r.minY - m.frame.minY) / scale
            return CGRect(x: x, y: base - y - r.height / scale, width: r.width / scale, height: r.height / scale)
        }
        (frame, visibleFrame, backingScaleFactor) = (points(m.frame), points(m.work), scale)
    }
    private static func scale(_ m: Monitor) -> CGFloat {
        var x: UINT = 96, y: UINT = 96
        GetDpiForMonitor(m.handle, MDT_EFFECTIVE_DPI, &x, &y)
        return max(1, CGFloat(x) / 96)
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var known: [NSScreen] = []
    /// The main one first.
    public static var screens: [NSScreen] {
        lock.withLock {
            if known.isEmpty {
                known = arranged(monitors().map { ($0, scale($0)) })
            }
            return known
        }
    }
    private static func arranged(_ all: [(Monitor, CGFloat)]) -> [NSScreen] {
        let all = all.sorted { $0.0.main && !$1.0.main }, base = all.first.map { $0.0.frame.minY + $0.0.frame.height / $0.1 } ?? 0
        return all.map { NSScreen($0.0, scale: $0.1, base: base) }
    }
    /// Displays that are not there, for the checks: the main one first, each by its pixels and its scale.
    public static func pretend(_ all: [(pixels: CGRect, scale: CGFloat)]) {
        let made = arranged(
            all.enumerated().map { i, one in
                (Monitor(id: CGDirectDisplayID(i + 1), handle: HMONITOR(bitPattern: 1)!, frame: one.pixels, work: one.pixels, main: i == 0), one.scale)
            })
        lock.withLock { known = made }
    }
    /// The displays changed.
    public static func forget() { lock.withLock { known = [] } }
    public static var main: NSScreen? { screens.first }

    /// Where a pixel of the desktop is.
    public static func point(_ pixel: CGPoint) -> CGPoint {
        let all = screens
        func away(_ s: NSScreen) -> CGFloat {
            let r = s.pixels
            return max(r.minX - pixel.x, pixel.x - r.maxX + 1, 0) + max(r.minY - pixel.y, pixel.y - r.maxY + 1, 0)
        }
        guard let s = all.min(by: { away($0) < away($1) }) else { return pixel }
        return CGPoint(x: s.frame.minX + (pixel.x - s.pixels.minX) / s.backingScaleFactor, y: s.frame.maxY - (pixel.y - s.pixels.minY) / s.backingScaleFactor)
    }
    /// The one a rectangle is on.
    static func holding(_ r: CGRect) -> NSScreen? {
        func shared(_ s: NSScreen) -> CGFloat {
            let common = s.frame.intersection(r)
            return common.isNull ? 0 : common.width * common.height
        }
        return screens.max { shared($0) < shared($1) }
    }
    /// A rectangle in pixels of the desktop, from the top.
    public func pixels(_ r: CGRect) -> CGRect {
        let k = backingScaleFactor
        return CGRect(x: pixels.minX + (r.minX - frame.minX) * k, y: pixels.minY + (frame.maxY - r.maxY) * k, width: r.width * k, height: r.height * k).integral
    }
}
public struct NSDeviceDescriptionKey: Hashable, Sendable {
    let name: String
    public init(_ name: String) { self.name = name }
}

@MainActor public final class NSCursor {
    private let shape: HCURSOR?
    private init(_ number: Int) { shape = LoadCursorW(nil, UnsafePointer(bitPattern: number)) }
    public static let arrow = NSCursor(32512), iBeam = NSCursor(32513), pointingHand = NSCursor(32649)
    private(set) static var current = arrow
    public func set() {
        guard Self.current !== self else { return }
        Self.current = self
        // Only over Hover's own windows: the others say theirs.
        if NSWindow.hasPointer { SetCursor(shape) }
    }
    static func show() { SetCursor(current.shape) }
}

/// Clicks land in a window of this class, all but clear, over what Hover draws.
let touchClass = "HoverTouch", faceClass = "HoverFace"

/// What Hover shows over the other programs is drawn in a window as large as the display, which never takes the mouse: it moves and
/// grows without its window moving, so that both reach the screen together. A second one, under the pointer, takes the clicks.
@MainActor open class NSWindow: NSResponder {
    public struct StyleMask: OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }
        public static let borderless: Self = [], titled = Self(rawValue: 1), closable = Self(rawValue: 2), miniaturizable = Self(rawValue: 4)
        public static let resizable = Self(rawValue: 8), nonactivatingPanel = Self(rawValue: 128)
    }
    public enum BackingStoreType: Sendable { case buffered }
    public struct Level: Hashable, Sendable {
        let value: Int
        public static let normal = Self(value: 0), floating = Self(value: 3), statusBar = Self(value: 25), screenSaver = Self(value: 1000)
    }
    public struct CollectionBehavior: OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }
        public static let canJoinAllSpaces = Self(rawValue: 1), stationary = Self(rawValue: 16), ignoresCycle = Self(rawValue: 64)
        public static let fullScreenAuxiliary = Self(rawValue: 256)
    }
    public enum AnimationBehavior: Sendable { case `default`, none }
    public static let didResignKeyNotification = Notification.Name("NSWindowDidResignKeyNotification")
    public static let didBecomeKeyNotification = Notification.Name("NSWindowDidBecomeKeyNotification")

    public var isOpaque = true, backgroundColor: NSColor? = .white, hasShadow = true, hidesOnDeactivate = false, isReleasedWhenClosed = true
    public var animationBehavior = AnimationBehavior.default, collectionBehavior: CollectionBehavior = []

    /// A window like those of the other programs, with a title and a place in the taskbar. Its frame is what is under the title.
    let isTitled: Bool
    public var title = "" { didSet { if isTitled, let face { title.withCString(encodedAs: UTF16.self) { _ = SetWindowTextW(face, $0) } } } }
    /// The user closed it.
    public var onClose: (() -> Void)?
    /// The colour of the title, and whether it is dark.
    public var titleColor: NSColor? { didSet { paintTitle() } }

    public init(contentRect: CGRect, styleMask: StyleMask, backing: BackingStoreType, defer: Bool) {
        isTitled = styleMask.contains(.titled)
        frame = contentRect
        super.init()
        contentView = NSView(frame: .zero)
    }
    isolated deinit { release() }

    // MARK: what it holds

    public var contentView: NSView? {
        didSet {
            oldValue?.window = nil
            contentView?.frame = CGRect(origin: .zero, size: frame.size)
            contentView?.window = self
            changed()
        }
    }
    public private(set) var frame: CGRect
    public func setFrame(_ r: CGRect, display: Bool) {
        guard r != frame else { return }
        let scale = backingScaleFactor
        frame = r
        contentView?.frame = CGRect(origin: .zero, size: r.size)
        changed()
        if scale != backingScaleFactor { contentView.map(Self.rescaled) }
        if isVisible { settle() }
    }
    private static func rescaled(_ view: NSView) {
        view.viewDidChangeBackingProperties()
        view.subviews.forEach(rescaled)
    }
    var screen: NSScreen? { NSScreen.holding(frame) }
    public var backingScaleFactor: CGFloat { screen?.backingScaleFactor ?? 1 }
    public func convertFromScreen(_ r: CGRect) -> CGRect { r.offsetBy(dx: -frame.minX, dy: -frame.minY) }
    public func convertToScreen(_ r: CGRect) -> CGRect { r.offsetBy(dx: frame.minX, dy: frame.minY) }

    // MARK: Windows' own

    private var face: HWND?, touch: HWND?, stage: OpaquePointer?
    private var facePlace = CGRect.null, touchPlace = CGRect.null, touches = false
    private static var windows: [HWND: NSWindow] = [:], visible: [NSWindow] = []
    public private(set) var isVisible = false
    public var windowNumber: Int { face.map { Int(DesktopWindow.id($0)) } ?? 0 }
    /// Clicks go to what is under it.
    public var ignoresMouseEvents = false { didSet { if ignoresMouseEvents != oldValue, isVisible { settle() } } }
    public var level = Level.normal { didSet { if level != oldValue, isVisible { Self.stack() } } }

    static let instance = GetModuleHandleW(nil)
    private static let classes: Void = {
        for name in [touchClass, faceClass] {
            name.withCString(encodedAs: UTF16.self) {
                var c = WNDCLASSEXW()
                c.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
                c.style = UINT(CS_DBLCLKS)
                c.lpfnWndProc = { hwnd, message, w, l in
                    MainActor.assumeIsolated { NSWindow.windows[hwnd!]?.heard(hwnd!, message, w, l) } ?? DefWindowProcW(hwnd, message, w, l)
                }
                c.hInstance = instance
                c.hbrBackground = name == touchClass ? GetSysColorBrush(COLOR_WINDOWTEXT) : nil
                c.lpszClassName = $0
                RegisterClassExW(&c)
            }
        }
    }()
    private func make(_ kind: String, _ style: Int32, opacity: BYTE) -> HWND? {
        _ = Self.classes
        let made = kind.withCString(encodedAs: UTF16.self) { kind in
            "Hover".withCString(encodedAs: UTF16.self) {
                CreateWindowExW(
                    DWORD(style | WS_EX_LAYERED | WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE), kind, $0, DWORD(WS_POPUP), 0, 0, 1, 1, nil, nil,
                    Self.instance, nil)
            }
        }
        guard let made else { return nil }
        SetLayeredWindowAttributes(made, 0, opacity, DWORD(LWA_ALPHA))
        Self.exclude(made)
        var off = true
        DwmSetWindowAttribute(made, DWORD(DWMWA_TRANSITIONS_FORCEDISABLED.rawValue), &off, DWORD(MemoryLayout<Bool>.size))
        Self.windows[made] = self
        hv_spoken_open(Int64(Int(bitPattern: made)), Self.spoken)
        return made
    }
    /// What Hover shows is not part of what it looks at, nor of what the user shares.
    private static func exclude(_ hwnd: HWND) {
        #if DEBUG
            if ProcessInfo.processInfo.environment["HOVER_SEEN"] != nil { return }
        #endif
        SetWindowDisplayAffinity(hwnd, DWORD(WDA_EXCLUDEFROMCAPTURE))
    }
    private func release() {
        if let stage { hv_stage_free(stage) }
        for hwnd in Set([face, touch].compactMap { $0 }) {
            hv_spoken_close(Int64(Int(bitPattern: hwnd)))
            Self.windows[hwnd] = nil
            DestroyWindow(hwnd)
        }
        (stage, face, touch, facePlace, touchPlace) = (nil, nil, nil, .null, .null)
    }

    private static let titled = DWORD(WS_CAPTION | WS_SYSMENU | WS_MINIMIZEBOX)
    private func makeTitled() -> HWND? {
        _ = Self.classes
        let made = faceClass.withCString(encodedAs: UTF16.self) { kind in
            title.withCString(encodedAs: UTF16.self) {
                CreateWindowExW(
                    DWORD(WS_EX_NOREDIRECTIONBITMAP | WS_EX_APPWINDOW), kind, $0, Self.titled, 0, 0, 1, 1, nil, nil, Self.instance, nil)
            }
        }
        guard let made else { return nil }
        for (kind, side) in [(ICON_SMALL, SM_CXSMICON), (ICON_BIG, SM_CXICON)] {
            let size = GetSystemMetrics(side), icon = LoadImageW(Self.instance, UnsafePointer(bitPattern: 1), UINT(IMAGE_ICON), size, size, UINT(LR_SHARED))
            if let icon { SendMessageW(made, UINT(WM_SETICON), WPARAM(kind), LPARAM(Int(bitPattern: icon))) }
        }
        Self.exclude(made)
        Self.windows[made] = self
        hv_spoken_open(Int64(Int(bitPattern: made)), Self.spoken)
        return made
    }
    private func paintTitle() {
        guard isTitled, let face, let ink = titleColor?.color else { return }
        func value(_ c: CGColor) -> DWORD { DWORD(c.r * 255) | DWORD(c.g * 255) << 8 | DWORD(c.b * 255) << 16 }
        var dark = WindowsBool(ink.r + ink.g + ink.b < 1.5), color = value(ink)
        DwmSetWindowAttribute(face, DWORD(DWMWA_USE_IMMERSIVE_DARK_MODE.rawValue), &dark, DWORD(MemoryLayout<WindowsBool>.size))
        // Windows 11 only; the title keeps the system's colour before.
        DwmSetWindowAttribute(face, DWORD(DWMWA_CAPTION_COLOR.rawValue), &color, DWORD(MemoryLayout<DWORD>.size))
    }
    /// Where the whole window goes for its inside to be there.
    private func around(_ inside: CGRect, _ scale: CGFloat) -> RECT {
        var r = RECT(left: LONG(inside.minX), top: LONG(inside.minY), right: LONG(inside.maxX), bottom: LONG(inside.maxY))
        AdjustWindowRectExForDpi(&r, Self.titled, false, DWORD(WS_EX_APPWINDOW), UINT(scale * 96))
        return r
    }
    private func settleTitled(_ screen: NSScreen) {
        if face == nil {
            face = makeTitled()
            touch = face
            stage = face.flatMap { hv_stage_make(Int64(Int(bitPattern: $0))) }
            paintTitle()
        }
        guard let face else { return }
        let inside = screen.pixels(frame)
        guard inside != facePlace else { return }
        (facePlace, touchPlace) = (inside, inside)
        let r = around(inside, screen.backingScaleFactor)
        SetWindowPos(face, nil, r.left, r.top, r.right - r.left, r.bottom - r.top, UINT(SWP_NOACTIVATE | SWP_NOZORDER))
        changed()
    }
    /// The user moved it.
    private func moved() {
        guard isTitled, let face, !IsIconic(face) else { return }
        var corner = POINT()
        ClientToScreen(face, &corner)
        let at = CGPoint(x: Int(corner.x), y: Int(corner.y))
        guard at != facePlace.origin, !facePlace.isNull else { return }
        facePlace.origin = at
        touchPlace = facePlace
        let top = NSScreen.point(at)
        frame.origin = CGPoint(x: top.x, y: top.y - frame.height)
    }
    /// In the middle of the display the pointer is on.
    public func center() {
        let p = NSEvent.mouseLocation
        guard let room = (NSScreen.screens.first { $0.frame.contains(p) } ?? .main)?.visibleFrame else { return }
        setFrame(
            CGRect(x: (room.midX - frame.width / 2).rounded(), y: (room.midY - frame.height / 2).rounded(), width: frame.width, height: frame.height),
            display: false)
    }
    public func setContentSize(_ size: CGSize) {
        setFrame(CGRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height), display: false)
    }

    /// Puts Windows' windows where this one is.
    private func settle() {
        guard let screen else { return }
        if isTitled { return settleTitled(screen) }
        if face == nil {
            face = make(faceClass, WS_EX_TRANSPARENT | WS_EX_NOREDIRECTIONBITMAP, opacity: 255)
            stage = face.flatMap { hv_stage_make(Int64(Int(bitPattern: $0))) }
        }
        guard let face else { return }
        let quiet = UINT(SWP_NOACTIVATE | SWP_NOZORDER | SWP_NOOWNERZORDER)
        if facePlace != screen.pixels {
            facePlace = screen.pixels
            SetWindowPos(face, nil, Int32(facePlace.minX), Int32(facePlace.minY), Int32(facePlace.width), Int32(facePlace.height), quiet)
            changed()
        }
        let wants = isVisible && (!ignoresMouseEvents || isKeyWindow || taking)
        if wants, touch == nil { touch = make(touchClass, 0, opacity: 1) }
        guard let touch else { return }
        if wants {
            let place = screen.pixels(frame)
            if place != touchPlace {
                touchPlace = place
                SetWindowPos(touch, nil, Int32(place.minX), Int32(place.minY), Int32(place.width), Int32(place.height), quiet)
            }
            let style = GetWindowLongW(touch, GWL_EXSTYLE), clear = ignoresMouseEvents ? style | LONG(WS_EX_TRANSPARENT) : style & ~LONG(WS_EX_TRANSPARENT)
            if style != clear { SetWindowLongW(touch, GWL_EXSTYLE, clear) }
        }
        if wants != touches {
            touches = wants
            ShowWindow(touch, wants ? SW_SHOWNOACTIVATE : SW_HIDE)
            if wants { Self.stack() }
        }
    }
    /// Over all that is not, the highest levels last.
    private static func stack() {
        let keep = UINT(SWP_NOACTIVATE | SWP_NOMOVE | SWP_NOSIZE | SWP_NOOWNERZORDER)
        for window in visible.filter({ !$0.isTitled }).sorted(by: { $0.level.value < $1.level.value }) {
            for hwnd in [window.touch, window.face].compactMap({ $0 }) { SetWindowPos(hwnd, HWND(bitPattern: -1), 0, 0, 0, 0, keep) }
        }
    }

    public func orderFrontRegardless() {
        if !isVisible {
            isVisible = true
            Self.visible.append(self)
        }
        settle()
        changed()
        // Shown once it is drawn: see `render`.
        Self.stack()
    }
    public func orderOut(_ sender: Any?) {
        guard isVisible else { return }
        isVisible = false
        Self.visible.removeAll { $0 === self }
        if let face { ShowWindow(face, SW_HIDE) }
        faceShown = false
        settle()
        if isKeyWindow || taking { giveBack() }
    }
    public func close() { orderOut(nil); release() }
    static var all: [NSWindow] { visible }

    // MARK: drawing

    private var dirty = true, faceShown = false
    /// An animation of its own runs: it is drawn at each frame.
    public func keepsMoving() { moving = true }
    private var moving = false
    func changed() {
        dirty = true
        if isVisible { Heart.shared.wake() }
    }
    var wantsDrawing: Bool { isVisible && dirty }

    func render() {
        guard wantsDrawing, let stage, let face, let content = contentView, let screen else { return }
        dirty = false
        moving = false
        let k = screen.backingScaleFactor, whole = screen.pixels(frame)
        let base = CGAffineTransform(a: k, b: 0, c: 0, d: -k, tx: 0, ty: frame.height * k)
        let size = CGRect(x: 0, y: 0, width: frame.width * k, height: frame.height * k)
        var box = content.extent(base).intersection(size)
        box = box.isNull || box.isEmpty ? CGRect(x: 0, y: 0, width: 1, height: 1) : box.integral
        // The same corner as Windows' pixels, or edges would blur.
        #if DEBUG
            if ProcessInfo.processInfo.environment["HOVER_SEEN"] == "log" {
                FileHandle.standardError.write(Data("draw \(box) in \(facePlace) \(frame)\n".utf8))
            }
        #endif
        guard hv_stage_begin(stage, Int32(box.width), Int32(box.height)) else { return Heart.shared.wake(dirtied: self) }
        let canvas = Canvas(base.concatenating(CGAffineTransform(translationX: -box.minX, y: -box.minY)))
        content.render(CGContext(canvas, width: Int(box.width), height: Int(box.height)))
        let at = CGPoint(x: whole.minX - facePlace.minX + box.minX, y: whole.minY - facePlace.minY + box.minY)
        guard hv_stage_end(stage, Float(at.x), Float(at.y)) else { return Heart.shared.wake(dirtied: self) }
        if !faceShown {
            faceShown = true
            ShowWindow(face, isTitled && wantsKey ? SW_SHOW : SW_SHOWNOACTIVATE)
            if isTitled, wantsKey { bringForward(face) }
            Self.stack()
        }
        if moving { dirty = true }
    }
    fileprivate func redraw() { dirty = true }

    // MARK: the keyboard

    open var canBecomeKey: Bool { true }
    open var canBecomeMain: Bool { true }
    public private(set) var isKeyWindow = false
    /// Being brought to the keyboard.
    private var taking = false
    private var before: HWND?
    public private(set) var firstResponder: NSResponder?
    @discardableResult public func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        guard responder !== firstResponder else { return true }
        firstResponder?.focused(false)
        firstResponder = responder
        if isKeyWindow { responder?.focused(true) }
        changed()
        focusMoved()
        return true
    }
    /// To be given the keyboard once it is on the screen.
    private var wantsKey = false
    public func makeKeyAndOrderFront(_ sender: Any?) {
        orderFrontRegardless()
        if isTitled {
            wantsKey = true
            guard let face, faceShown else { return }
            if IsIconic(face) { ShowWindow(face, SW_RESTORE) }
            return bringForward(face)
        }
        guard canBecomeKey, !isKeyWindow else { return }
        let now = GetForegroundWindow()
        if let now, Self.windows[now] == nil { before = now }
        taking = true
        settle()
        if let touch { Foreground.give(to: touch) }
        taking = false
        settle()
    }
    /// Over the others even when Windows keeps the keyboard where it is.
    private func bringForward(_ face: HWND) {
        let keep = UINT(SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE)
        for place in [-1, -2] { SetWindowPos(face, HWND(bitPattern: place), 0, 0, 0, 0, keep) }
        Foreground.give(to: face)
        Self.stack()
    }
    /// The keyboard goes to the program that had it.
    private func giveBack() {
        if let before, IsWindow(before), GetForegroundWindow().map({ Self.windows[$0] != nil }) ?? true { Foreground.give(to: before) }
        before = nil
    }

    // MARK: for screen readers

    private static let spoken = hv_spoken_source(
        list: { window, sink, to in
            // Asked from elsewhere, it says nothing rather than read windows that are changing.
            guard Thread.isMainThread else { return }
            MainActor.assumeIsolated {
                guard let hwnd = HWND(bitPattern: Int(window)), let mine = NSWindow.windows[hwnd], let sink, mine.isVisible else { return }
                for item in mine.contentView?.spoken() ?? [] {
                    let r = mine.screen?.pixels(mine.convertToScreen(item.rect)) ?? .zero
                    item.label.withCString(encodedAs: UTF16.self) { name in
                        item.value.withCString(encodedAs: UTF16.self) { value in
                            var out = hv_spoken(
                                kind: item.kind.rawValue, x: r.minX, y: r.minY, width: r.width, height: r.height, on: item.isOn, enabled: item.enabled,
                                focused: item.focused && mine.isKeyWindow, secret: item.secret, name: name, value: value)
                            sink(to, &out)
                        }
                    }
                }
            }
        },
        act: { window, index, focus in
            // Not from inside the question: what it does may close the window.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let hwnd = HWND(bitPattern: Int(window)), let items = NSWindow.windows[hwnd]?.contentView?.spoken(),
                        items.indices.contains(Int(index))
                    else { return }
                    if focus { items[Int(index)].focus?() } else { items[Int(index)].press?() }
                }
            }
        })
    /// The keyboard went to another thing in it.
    public func focusMoved() { if let hwnd = touch ?? face { hv_spoken_changed(Int64(Int(bitPattern: hwnd)), true) } }
    /// It shows other things.
    public func contentChanged() { if let hwnd = touch ?? face { hv_spoken_changed(Int64(Int(bitPattern: hwnd)), false) } }
    /// Read aloud by a screen reader.
    public func announce(_ words: String) {
        if let face { words.withCString(encodedAs: UTF16.self) { hv_spoken_say(Int64(Int(bitPattern: face)), $0) } }
    }

    // MARK: what it hears

    static var hasPointer: Bool {
        var p = POINT()
        GetCursorPos(&p)
        return WindowFromPoint(p).map { windows[$0] != nil } ?? false
    }
    /// The view that took the press gets what follows.
    private var pressed: NSView?
    private var clicks = 0, high: UInt16 = 0
    /// The letter on the last key pressed.
    static var letter = ""

    private func event(_ type: CGEventType, _ l: LPARAM, clicks: Int = 1) -> NSEvent {
        let x = Int(Int16(truncatingIfNeeded: l)), y = Int(Int16(truncatingIfNeeded: l >> 16)), k = backingScaleFactor
        let pixel = CGPoint(x: touchPlace.minX + CGFloat(x), y: touchPlace.minY + CGFloat(y))
        let made = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: pixel, mouseButton: .left)!
        return tagged(made, at: CGPoint(x: CGFloat(x) / k, y: frame.height - CGFloat(y) / k), clicks: clicks)
    }
    private func tagged(_ made: CGEvent, at p: CGPoint, clicks: Int = 1) -> NSEvent {
        made.timestamp = CGEventTimestamp(ProcessInfo.processInfo.systemUptime * 1e9)
        made.setIntegerValueField(.eventSourceUserData, value: Int64(GetMessageExtraInfo()))
        return NSEvent(made, window: self, at: p, clicks: clicks)
    }
    private func give(_ event: NSEvent) { if let event = NSEvent.filtered(event) { sendEvent(event) } }

    open func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            pressed = contentView?.hitTest(event.locationInWindow)
            pressed?.mouseDown(with: event)
        case .leftMouseDragged: pressed?.mouseDragged(with: event)
        case .leftMouseUp:
            let view = pressed
            pressed = nil
            view?.mouseUp(with: event)
        case .rightMouseUp:
            guard let view = contentView?.hitTest(event.locationInWindow) else { return }
            if let menu = view.menu(for: event) { menu.popUp() } else { view.rightMouseDown(with: event) }
        case .scrollWheel: contentView?.hitTest(event.locationInWindow)?.scrollWheel(with: event)
        case .keyDown: firstResponder?.keyDown(with: event)
        default: break
        }
    }

    /// nil: Windows does what it does by itself.
    private func heard(_ hwnd: HWND, _ message: UINT, _ w: WPARAM, _ l: LPARAM) -> LRESULT? {
        switch Int32(message) {
        case WM_MOUSEACTIVATE: return isTitled ? nil : LRESULT(MA_NOACTIVATE)
        case WM_MOVE:
            moved()
            return nil
        case WM_DPICHANGED where isTitled:
            // The size in points stays: Windows says where it goes with the new scale.
            NSScreen.forget()
            if let r = UnsafePointer<RECT>(bitPattern: Int(l))?.pointee {
                SetWindowPos(hwnd, nil, r.left, r.top, r.right - r.left, r.bottom - r.top, UINT(SWP_NOACTIVATE | SWP_NOZORDER))
                facePlace = .null
                var corner = POINT()
                ClientToScreen(hwnd, &corner)
                let top = NSScreen.point(CGPoint(x: Int(corner.x), y: Int(corner.y)))
                frame.origin = CGPoint(x: top.x, y: top.y - frame.height)
                settle()
                contentView.map(Self.rescaled)
            }
            return 0
        case WM_MOUSELEAVE:
            contentView?.mouseExited()
            return 0
        case WM_SETCURSOR:
            if isTitled, l & 0xFFFF != LPARAM(HTCLIENT) { return nil }
            NSCursor.show()
            return 1
        case WM_LBUTTONDOWN, WM_LBUTTONDBLCLK:
            clicks = Int32(message) == WM_LBUTTONDBLCLK ? 2 : 1
            SetCapture(hwnd)
            give(event(.leftMouseDown, l, clicks: clicks))
            return 0
        case WM_MOUSEMOVE:
            if pressed != nil {
                give(event(.leftMouseDragged, l))
            } else if isTitled {
                var track = TRACKMOUSEEVENT(cbSize: DWORD(MemoryLayout<TRACKMOUSEEVENT>.size), dwFlags: DWORD(TME_LEAVE), hwndTrack: hwnd, dwHoverTime: 0)
                TrackMouseEvent(&track)
                contentView?.mouseMoved(with: event(.mouseMoved, l))
            }
            return 0
        case WM_LBUTTONUP:
            ReleaseCapture()
            give(event(.leftMouseUp, l, clicks: clicks))
            return 0
        case WM_CAPTURECHANGED:
            // Taken away in the middle of a press: it ends there.
            if pressed != nil, HWND(bitPattern: Int(l)) != hwnd {
                var p = POINT()
                GetCursorPos(&p)
                ScreenToClient(hwnd, &p)
                give(event(.leftMouseUp, LPARAM(Int(p.y) << 16 | Int(p.x) & 0xFFFF)))
            }
            return 0
        case WM_RBUTTONDOWN:
            give(event(.rightMouseDown, l))
            return 0
        case WM_RBUTTONUP:
            give(event(.rightMouseUp, l))
            return 0
        case WM_MOUSEWHEEL, WM_MOUSEHWHEEL:
            // A notch is 120. A precision touchpad sends smaller steps.
            let turn = Int32(Int16(truncatingIfNeeded: w >> 16)), precise = turn % 120 != 0, amount = precise ? turn * 100 / 120 : turn / 40
            let down = Int32(message) == WM_MOUSEWHEEL
            guard
                let made = CGEvent(
                    scrollWheelEvent2Source: nil, units: precise ? .pixel : .line, wheelCount: 2, wheel1: down ? amount : 0, wheel2: down ? 0 : -amount,
                    wheel3: 0)
            else { return 0 }
            let p = NSEvent.mouseLocation
            give(tagged(made, at: CGPoint(x: p.x - frame.minX, y: p.y - frame.minY)))
            return 0
        case WM_KEYDOWN, WM_SYSKEYDOWN:
            let scan = UInt16(truncatingIfNeeded: l >> 16) & 0xFF,
                code = WindowsKey.code(vk: UInt16(truncatingIfNeeded: w), scan: scan, extended: l & 1 << 24 != 0)
            guard let made = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true) else { return nil }
            Self.letter = Unicode.Scalar(UInt32(w)).map { String(Character($0)) } ?? ""
            give(tagged(made, at: .zero))
            // Alt+F4 and Alt+Space stay Windows' own.
            return Int32(message) == WM_SYSKEYDOWN ? nil : 0
        case WM_CHAR:
            let unit = UInt16(truncatingIfNeeded: w)
            if UTF16.isLeadSurrogate(unit) { high = unit; return 0 }
            let text = String(decoding: UTF16.isTrailSurrogate(unit) ? [high, unit] : [unit], as: UTF16.self)
            if unit >= 32, unit != 127 { firstResponder?.insert(text) }
            return 0
        case WM_IME_STARTCOMPOSITION:
            (firstResponder as? NSTextView)?.placeComposition(hwnd)
            return nil
        case WM_ACTIVATE:
            let on = w & 0xFFFF != 0
            guard on != isKeyWindow else { return 0 }
            isKeyWindow = on
            firstResponder?.focused(on)
            changed()
            NotificationCenter.default.post(name: on ? Self.didBecomeKeyNotification : Self.didResignKeyNotification, object: self)
            if !on, isVisible { settle() }
            return 0
        case WM_GETOBJECT:
            let answer = hv_spoken_answer(Int64(Int(bitPattern: hwnd)), UInt64(w), Int64(l))
            return answer == 0 ? nil : LRESULT(answer)
        case WM_CLOSE:
            // Alt+F4 in the orb's text field is not a wish to end Hover.
            if isTitled { close(); onClose?() }
            return 0
        case WM_THEMECHANGED, WM_SETTINGCHANGE:
            changed()
            return nil
        default: return nil
        }
    }
    /// Where the caret is on the screen, in pixels of the window that has the keyboard.
    func client(_ r: CGRect) -> CGPoint {
        CGPoint(x: r.minX * backingScaleFactor, y: (frame.height - r.minY) * backingScaleFactor)
    }
}

open class NSPanel: NSWindow {
    /// Windows has no place for one: it is only for a window that is not over the others.
    public var isFloatingPanel = false
}

/// Windows lets only the program in use hand over the keyboard.
enum Foreground {
    static func give(to hwnd: HWND) {
        if SetForegroundWindow(hwnd), GetForegroundWindow() == hwnd { return }
        // Joined for a moment to the program in use, Hover may.
        guard let now = GetForegroundWindow() else { return }
        let theirs = GetWindowThreadProcessId(now, nil), ours = GetCurrentThreadId()
        guard theirs != ours, !IsHungAppWindow(now), AttachThreadInput(ours, theirs, true) else { return }
        SetForegroundWindow(hwnd)
        SetFocus(hwnd)
        AttachThreadInput(ours, theirs, false)
    }
}

// MARK: the loop

/// Beats with the display while something moves or waits to be drawn.
@MainActor final class Heart {
    static let shared = Heart()
    /// Its window hears messages while it is still being made.
    private static var made: Heart?
    private var hwnd: HWND?
    private var links: [FrameLink] = []
    private let gate = DispatchSemaphore(value: 0)
    private let state = OSAllocatedUnfairLock(initialState: (beating: false, posted: false))
    private static let beat = UINT(WM_APP) + 1

    private init() {
        "HoverHeart".withCString(encodedAs: UTF16.self) {
            var c = WNDCLASSEXW()
            c.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
            c.lpfnWndProc = { hwnd, message, w, l in
                MainActor.assumeIsolated { Heart.made?.heard(message, w, l) } ?? DefWindowProcW(hwnd, message, w, l)
            }
            c.hInstance = NSWindow.instance
            c.lpszClassName = $0
            RegisterClassExW(&c)
            hwnd = CreateWindowExW(0, $0, $0, DWORD(WS_POPUP), 0, 0, 0, 0, nil, nil, NSWindow.instance, nil)
        }
        Self.made = self
        let window = Int(bitPattern: hwnd), state = state, gate = gate
        let thread = Thread {
            while true {
                if !state.withLock({ $0.beating }) { gate.wait() }
                hv_frame_wait()
                let post = state.withLock { s in
                    defer { s.posted = true }
                    return !s.posted
                }
                if post { PostMessageW(HWND(bitPattern: window), Heart.beat, 0, 0) }
            }
        }
        thread.name = "Hover frames"
        thread.start()
    }
    /// The window menus and messages of the whole program belong to.
    var window: HWND? { hwnd }
    /// Asked by others for messages of their own.
    var listeners: [UINT: (WPARAM, LPARAM) -> LRESULT?] = [:]
    /// The colours of Windows changed.
    var whenThemed: (() -> Void)?
    /// Asked twice a second: Windows only tells the program in use.
    var whenLayoutChanges: (() -> Void)? { didSet { SetTimer(hwnd, 1, 500, nil) } }
    private var layout: HKL?

    func wake() {
        let slept = state.withLock { s in
            defer { s.beating = true }
            return !s.beating
        }
        if slept { gate.signal() }
    }
    func wake(dirtied window: NSWindow) {
        window.redraw()
        wake()
    }
    func add(_ link: FrameLink) { links.append(link); wake() }
    func remove(_ link: FrameLink) { links.removeAll { $0 === link } }

    private func heard(_ message: UINT, _ w: WPARAM, _ l: LPARAM) -> LRESULT? {
        switch Int32(message) {
        case Int32(Self.beat):
            state.withLock { $0.posted = false }
            // In a menu or while a window is dragged, Windows runs its own loop: what waits in the queue runs from here.
            if !MainLoop.isRunning { MainLoop.drain() }
            let now = ProcessInfo.processInfo.systemUptime
            for link in links { link.tick(now) }
            for window in NSWindow.all { window.render() }
            if links.isEmpty, !NSWindow.all.contains(where: \.wantsDrawing) { state.withLock { $0.beating = false } }
            return 0
        case WM_DISPLAYCHANGE, WM_DPICHANGED, WM_SETTINGCHANGE:
            guard Int32(message) != WM_SETTINGCHANGE || w == WPARAM(SPI_SETWORKAREA) else {
                whenThemed?()
                return nil
            }
            NSScreen.forget()
            NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
            return nil
        case WM_TIMER:
            let now = GetKeyboardLayout(GetWindowThreadProcessId(GetForegroundWindow(), nil))
            if now != layout {
                layout = now
                whenLayoutChanges?()
            }
            return 0
        case WM_ENDSESSION:
            // Windows closes: this is the last thing Hover hears.
            if w != 0 {
                NSApplication.isWindowsClosing = true
                NSApplication.shared.terminate(nil)
            }
            return 0
        case WM_CLOSE:
            // The installer or the uninstaller needs the files.
            NSApplication.shared.terminate(nil)
            return 0
        default: return listeners[message]?(w, l)
        }
    }
}

/// A call at each frame of the display.
@MainActor public final class FrameLink {
    /// At most this many a second.
    public var rate = 120.0
    private var last = 0.0
    private let body: (CFTimeInterval) -> Void
    public init(_ view: NSView, _ body: @escaping (CFTimeInterval) -> Void) {
        self.body = body
        Heart.shared.add(self)
    }
    public func invalidate() { Heart.shared.remove(self) }
    fileprivate func tick(_ now: CFTimeInterval) {
        // A little early rather than a whole frame late.
        guard now - last >= 1 / rate - 0.004 else { return }
        last = now
        body(now)
    }
}

/// Windows' messages and the main queue, on the main thread.
@MainActor enum MainLoop {
    private typealias Handle = @convention(c) () -> HANDLE?
    private typealias Callback = @convention(c) (UnsafeMutableRawPointer?) -> Void
    private static let library = "dispatch.dll".withCString(encodedAs: UTF16.self) { GetModuleHandleW($0) }
    private static let queue: HANDLE? = GetProcAddress(library, "_dispatch_get_main_queue_handle_4CF").flatMap { unsafeBitCast($0, to: Handle.self)() }
    private static let callback = GetProcAddress(library, "_dispatch_main_queue_callback_4CF").map { unsafeBitCast($0, to: Callback.self) }

    /// The loop itself waits for messages, and not one of Windows' own inside it.
    private(set) static var isRunning = false
    private static var draining = false, over: Int32?

    static func drain() {
        guard !draining else { return }
        draining = true
        callback?(nil)
        draining = false
    }
    static func stop(_ code: Int32) { over = code }

    static func run() -> Int32 {
        precondition(queue != nil && callback != nil, "no main queue")
        var handles = [queue]
        while over == nil {
            var message = MSG()
            isRunning = true
            drain()
            // Timers of the run loop.
            let next = RunLoop.main.limitDate(forMode: .default)?.timeIntervalSinceNow ?? 1
            if over == nil { MsgWaitForMultipleObjectsEx(1, &handles, DWORD(min(1, max(0, next)) * 1000), DWORD(QS_ALLINPUT), DWORD(MWMO_INPUTAVAILABLE)) }
            while over == nil, PeekMessageW(&message, nil, 0, 0, UINT(PM_REMOVE)) {
                if Int32(message.message) == WM_QUIT { return Int32(truncatingIfNeeded: message.wParam) }
                isRunning = false
                TranslateMessage(&message)
                DispatchMessageW(&message)
                isRunning = true
            }
        }
        return over ?? 0
    }
}

// MARK: the program

public final class NSApplication: Sendable {
    public static let shared = NSApplication()
    public static let didChangeScreenParametersNotification = Notification.Name("NSApplicationDidChangeScreenParametersNotification")
    public var windows: [OwnWindow] { DesktopWindow.onScreen().filter { DesktopWindow.owner($0) == getpid() }.map(OwnWindow.init) }

    /// The session ends, and not only Hover.
    @MainActor public internal(set) static var isWindowsClosing = false
    /// Called before the program ends.
    @MainActor public static var willTerminate: (() -> Void)?
    /// The window that waits for an answer.
    @MainActor public var modalWindow: NSWindow? {
        get { Self.modal }
        set { Self.modal = newValue }
    }
    @MainActor private static weak var modal: NSWindow?
    @MainActor public func activate(ignoringOtherApps: Bool) { NSWindow.all.last { $0.isTitled }?.makeKeyAndOrderFront(nil) }
    /// "Dark" as the colour of the apps, in the settings of Windows.
    public static var isDark: Bool {
        var light: DWORD = 1, size = DWORD(MemoryLayout<DWORD>.size)
        let path = "Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize"
        path.withCString(encodedAs: UTF16.self) { path in
            "AppsUseLightTheme".withCString(encodedAs: UTF16.self) {
                _ = RegGetValueW(HKEY_CURRENT_USER, path, $0, DWORD(RRF_RT_REG_DWORD), nil, &light, &size)
            }
        }
        return light == 0
    }
    /// Runs until `terminate`.
    @MainActor public func run() -> Int32 {
        _ = Heart.shared
        return MainLoop.run()
    }
    @MainActor public func terminate(_ sender: Any?) {
        Self.willTerminate?()
        Self.willTerminate = nil
        MainLoop.stop(0)
        // From inside a menu, the loop has to hear it.
        PostMessageW(Heart.shared.window, UINT(WM_NULL), 0, 0)
    }
    /// First thing, on the main thread. The sizes this program is told are those of the pixels, and what others ask of its windows (a
    /// screen reader) comes to this thread, which must say so before it uses anything of COM's.
    public static func begin() {
        SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT(bitPattern: -4))
        OleInitialize(nil)
    }
}
public var NSApp: NSApplication? { .shared }

extension NSWorkspace {
    /// "Animation effects" off in the settings of Windows. Asked once a second at most: this is read at each frame.
    public var accessibilityDisplayShouldReduceMotion: Bool {
        let now = ProcessInfo.processInfo.systemUptime
        return Self.motion.withLock { kept in
            guard now - kept.at > 1 else { return kept.still }
            var on: WindowsBool = true
            SystemParametersInfoW(UINT(SPI_GETCLIENTAREAANIMATION), 0, &on, 0)
            kept = (now, !on.boolValue)
            return kept.still
        }
    }
    private static let motion = OSAllocatedUnfairLock(initialState: (at: -10.0, still: false))
}

/// Hides the arrow of the whole desktop, until this program shows it again or ends.
@MainActor public enum DesktopCursor {
    private typealias Plain = @convention(c) () -> Int32
    private typealias Show = @convention(c) (Int32) -> Int32
    private static let library = "magnification.dll".withCString(encodedAs: UTF16.self) { LoadLibraryExW($0, nil, DWORD(LOAD_LIBRARY_SEARCH_SYSTEM32)) }
    private static let show: Show? = {
        guard let library, let start = GetProcAddress(library, "MagInitialize"), let show = GetProcAddress(library, "MagShowSystemCursor"),
            unsafeBitCast(start, to: Plain.self)() != 0
        else { return nil }
        return unsafeBitCast(show, to: Show.self)
    }()
    public static var isHidden = false { didSet { if isHidden != oldValue { _ = show?(isHidden ? 0 : 1) } } }
}

// MARK: next to the clock, and from any program

/// An icon next to the clock.
@MainActor public final class TrayIcon {
    private static let message = UINT(WM_APP) + 2
    private static let created = "TaskbarCreated".withCString(encodedAs: UTF16.self) { RegisterWindowMessageW($0) }
    private let draw: (CGContext, CGFloat, Bool) -> Void, pressed: () -> Void
    private var icon: HICON?, dark: Bool?
    public var tip: String { didSet { show(UINT(NIM_MODIFY)) } }

    /// `draw`: in a square of this side, over a dark taskbar or a light one.
    public init(tip: String, draw: @escaping (CGContext, CGFloat, Bool) -> Void, pressed: @escaping () -> Void) {
        (self.tip, self.draw, self.pressed) = (tip, draw, pressed)
        Heart.shared.listeners[Self.message] = { [weak self] _, l in
            // A click of either button, or the keyboard.
            if [UInt32(WM_LBUTTONUP), UInt32(WM_CONTEXTMENU), UInt32(NIN_SELECT) + 1].contains(UInt32(l & 0xFFFF)) { self?.pressed() }
            return 0
        }
        // Explorer started again: the icons of everyone went with it.
        Heart.shared.listeners[Self.created] = { [weak self] _, _ in
            self?.show(UINT(NIM_ADD)); return 0
        }
        Heart.shared.whenThemed = { [weak self] in self?.show(UINT(NIM_MODIFY)) }
        show(UINT(NIM_ADD))
    }
    public func remove() {
        var data = self.data
        Shell_NotifyIconW(DWORD(NIM_DELETE), &data)
    }
    private var data: NOTIFYICONDATAW {
        var d = NOTIFYICONDATAW()
        d.cbSize = DWORD(MemoryLayout<NOTIFYICONDATAW>.size)
        d.hWnd = Heart.shared.window
        d.uID = 1
        return d
    }
    private func show(_ how: UINT) {
        let dark = NSApplication.isTaskbarDark
        if icon == nil || dark != self.dark {
            if let icon { DestroyIcon(icon) }
            let side = Int(GetSystemMetricsForDpi(SM_CXSMICON, GetDpiForSystem()))
            icon = drawnPicture(width: side, height: side) { draw($0, CGFloat(side), dark) }.flatMap(Self.icon)
            self.dark = dark
        }
        var data = self.data
        data.uFlags = UINT(NIF_MESSAGE | NIF_ICON | NIF_TIP | NIF_SHOWTIP)
        data.uCallbackMessage = Self.message
        data.hIcon = icon
        withUnsafeMutableBytes(of: &data.szTip) { room in
            let tip = Array(tip.utf16.prefix(127)) + [0]
            tip.withUnsafeBytes { room.copyMemory(from: $0) }
        }
        Shell_NotifyIconW(how, &data)
        guard how == UINT(NIM_ADD) else { return }
        data.uVersion = UINT(NOTIFYICON_VERSION_4)
        Shell_NotifyIconW(DWORD(NIM_SETVERSION), &data)
    }
    private static func icon(_ picture: CGImage) -> HICON? {
        // Windows wants the colours as they were before the opacity.
        let store = picture.copied()
        for i in 0..<store.width * store.height {
            let p = store.base + i * 4, a = Int(p[3])
            if a > 0, a < 255 { for k in 0..<3 { p[k] = UInt8(min(255, (Int(p[k]) * 255 + a / 2) / a)) } }
        }
        let color = CreateBitmap(Int32(store.width), Int32(store.height), 1, 32, store.base),
            mask = CreateBitmap(Int32(store.width), Int32(store.height), 1, 1, nil)
        defer { DeleteObject(color); DeleteObject(mask) }
        var info = ICONINFO(fIcon: true, xHotspot: 0, yHotspot: 0, hbmMask: mask, hbmColor: color)
        return CreateIconIndirect(&info)
    }
}

/// Keys that reach Hover whichever program has the keyboard.
@MainActor public enum GlobalKeys {
    public struct Held: OptionSet, Sendable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }
        public static let alt = Self(rawValue: 1), control = Self(rawValue: 2), shift = Self(rawValue: 4), windows = Self(rawValue: 8)
    }
    private static var actions: [Int32: () -> Void] = [:]
    /// False when another program has them. `key`: the number Windows gives it.
    @discardableResult public static func set(_ id: Int32, _ held: Held, key: UInt32, _ action: @escaping () -> Void) -> Bool {
        remove(id)
        Heart.shared.listeners[UINT(WM_HOTKEY)] = { w, _ in
            actions[Int32(truncatingIfNeeded: w)]?(); return 0
        }
        guard RegisterHotKey(Heart.shared.window, id, held.rawValue | UINT(MOD_NOREPEAT), key) else { return false }
        actions[id] = action
        return true
    }
    public static func remove(_ id: Int32) { if actions.removeValue(forKey: id) != nil { UnregisterHotKey(Heart.shared.window, id) } }
    /// Called when the user changes the layout of the keyboard.
    public static var whenLayoutChanges: (() -> Void)? {
        get { nil }
        set { Heart.shared.whenLayoutChanges = newValue }
    }
    /// The key at a place of the shared code's, on the layout in use.
    public static func number(_ code: UInt32) -> UInt32? {
        WindowsKey(CGKeyCode(code)).flatMap { $0.vk == 0 ? nil : UInt32($0.vk) }
    }
}

/// One Hover at a time: another copy gives it what it was opened with, and leaves.
@MainActor public enum OneAtATime {
    /// False when there is one already, now told.
    public static func begin(with words: String, heard: @escaping (String) -> Void) -> Bool {
        let first = "Local\\HCompany.Hover".withCString(encodedAs: UTF16.self) {
            SetLastError(0)
            // Kept until the program ends.
            _ = CreateMutexW(nil, true, $0)
            return GetLastError() != DWORD(ERROR_ALREADY_EXISTS)
        }
        guard first else {
            tell(words)
            return false
        }
        Heart.shared.listeners[UINT(WM_COPYDATA)] = { _, l in
            guard let data = UnsafePointer<COPYDATASTRUCT>(bitPattern: Int(l))?.pointee, data.dwData == 1, data.cbData < 200_000, let bytes = data.lpData else {
                return 0
            }
            let words = String(decoding: UnsafeRawBufferPointer(start: bytes, count: Int(data.cbData)), as: UTF8.self)
            // The other copy waits for this to come back.
            DispatchQueue.main.async { heard(words) }
            return 1
        }
        return true
    }
    /// Asks the one that runs to end, and waits for it.
    public static func end() {
        for i in 0..<100 {
            guard let window = "HoverHeart".withCString(encodedAs: UTF16.self, { FindWindowW($0, nil) }) else { return }
            if i == 0 { PostMessageW(window, UINT(WM_CLOSE), 0, 0) }
            Sleep(100)
        }
    }
    private static func tell(_ words: String) {
        // The first one may still be opening.
        for _ in 0..<50 {
            if let window = "HoverHeart".withCString(encodedAs: UTF16.self, { FindWindowW($0, nil) }) {
                var pid: DWORD = 0
                GetWindowThreadProcessId(window, &pid)
                AllowSetForegroundWindow(pid)
                var bytes = Array(words.utf8)
                let count = DWORD(bytes.count)
                bytes.withUnsafeMutableBytes { raw in
                    var data = COPYDATASTRUCT(dwData: 1, cbData: count, lpData: raw.baseAddress), result: DWORD_PTR = 0
                    withUnsafeMutablePointer(to: &data) {
                        _ = SendMessageTimeoutW(window, UINT(WM_COPYDATA), 0, LPARAM(Int(bitPattern: $0)), UINT(SMTO_ABORTIFHUNG), 5000, &result)
                    }
                }
                return
            }
            Sleep(100)
        }
    }
}

extension NSApplication {
    /// The colour of the taskbar, which is not always that of the apps.
    static var isTaskbarDark: Bool {
        var light: DWORD = 0, size = DWORD(MemoryLayout<DWORD>.size)
        "Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize".withCString(encodedAs: UTF16.self) { path in
            "SystemUsesLightTheme".withCString(encodedAs: UTF16.self) {
                _ = RegGetValueW(HKEY_CURRENT_USER, path, $0, DWORD(RRF_RT_REG_DWORD), nil, &light, &size)
            }
        }
        return light == 0
    }
    /// The windows and the shortcuts of Hover are one program in the taskbar.
    public static func name(_ id: String) { id.withCString(encodedAs: UTF16.self) { _ = SetCurrentProcessExplicitAppUserModelID($0) } }
}
