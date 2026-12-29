import CHoverWin
import Foundation
#if os(Windows)
    import WinSDK
#endif

// ScreenCaptureKit over GDI. The Mac leaves a window out of the picture and shows what is behind; Windows cannot do that for
// another app's window, so its place is painted over. A picture is given only when no window moved while it was taken: else the
// paint could have missed.

public final class SCDisplay: @unchecked Sendable {
    public let displayID: CGDirectDisplayID, frame: CGRect
    public var width: Int { Int(frame.width) }
    public var height: Int { Int(frame.height) }
    init(_ id: CGDirectDisplayID) { (displayID, frame) = (id, CGDisplayBounds(id)) }
}
public final class SCRunningApplication: @unchecked Sendable {
    public let processID: pid_t, bundleIdentifier: String, applicationName: String
    init(_ pid: pid_t) {
        let identity = RunningPrograms.path(pid).map(ProgramIdentity.of)
        (processID, bundleIdentifier, applicationName) = (pid, identity?.id ?? "", identity?.name ?? "")
    }
}
public final class SCWindow: @unchecked Sendable {
    public let windowID: CGWindowID, frame: CGRect, windowLayer: Int, title: String?, owningApplication: SCRunningApplication?
    init(_ hwnd: HWND, _ app: SCRunningApplication?) {
        (windowID, frame, windowLayer) = (DesktopWindow.id(hwnd), DesktopWindow.frame(hwnd), DesktopWindow.layer(hwnd))
        (title, owningApplication) = (DesktopWindow.title(hwnd), app)
    }
}

public final class SCShareableContent: @unchecked Sendable {
    public let displays: [SCDisplay], windows: [SCWindow], applications: [SCRunningApplication]
    private init() {
        displays = ScreenList.ids().map(SCDisplay.init)
        var apps: [pid_t: SCRunningApplication] = [:]
        windows = DesktopWindow.onScreen().map { hwnd in
            let pid = DesktopWindow.owner(hwnd), app = apps[pid] ?? SCRunningApplication(pid)
            apps[pid] = app
            return SCWindow(hwnd, app)
        }
        // An app may show its first window later: those that run without one are listed too.
        for app in NSWorkspace.shared.runningApplications where apps[app.processIdentifier] == nil {
            apps[app.processIdentifier] = SCRunningApplication(app.processIdentifier)
        }
        applications = Array(apps.values)
    }
    public static func excludingDesktopWindows(_ desktop: Bool, onScreenWindowsOnly: Bool) async throws -> SCShareableContent { SCShareableContent() }
}

enum ScreenList {
    static func ids() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &count)
        return Array(ids.prefix(Int(count)))
    }
}

public final class SCContentFilter: @unchecked Sendable {
    enum Kind { case display(without: Set<pid_t>, windows: Set<CGWindowID>), apps(Set<pid_t>, without: Set<CGWindowID>), window(CGWindowID) }
    let kind: Kind, display: SCDisplay?
    /// Windows gives every coordinate in pixels already.
    public let pointPixelScale: Float = 1

    public init(display: SCDisplay, excludingApplications apps: [SCRunningApplication], exceptingWindows windows: [SCWindow]) {
        self.display = display
        kind = .display(without: Set(apps.map(\.processID)), windows: Set(windows.map(\.windowID)))
    }
    public init(display: SCDisplay, including apps: [SCRunningApplication], exceptingWindows windows: [SCWindow]) {
        self.display = display
        kind = .apps(Set(apps.map(\.processID)), without: Set(windows.map(\.windowID)))
    }
    public init(desktopIndependentWindow window: SCWindow) {
        display = nil
        kind = .window(window.windowID)
    }
}

public final class SCStreamConfiguration: @unchecked Sendable {
    public var width = 0, height = 0, showsCursor = true, pixelFormat = kCVPixelFormatType_32BGRA, queueDepth = 3, ignoreShadowsSingleWindow = false
    public var sourceRect = CGRect.zero
    public var minimumFrameInterval = CMTime(value: 1, timescale: 60)
    public init() {}
}

public struct SCStreamError: Error, LocalizedError {
    let why: String
    public var errorDescription: String? { why }
}

private struct Shown: Equatable {
    let id: CGWindowID, pid: pid_t, frame: CGRect, solid: Bool
    static func all() -> [Shown] {
        DesktopWindow.onScreen().map {
            Shown(id: DesktopWindow.id($0), pid: DesktopWindow.owner($0), frame: DesktopWindow.frame($0), solid: DesktopWindow.isOpaque($0))
        }
    }
}

extension CGRect {
    var pixels: HVRect { let r = integral; return HVRect(x: Int32(r.minX), y: Int32(r.minY), width: Int32(r.width), height: Int32(r.height)) }

    /// What is left of it once `other` covers a part.
    func minus(_ other: CGRect) -> [CGRect] {
        let i = intersection(other)
        guard !i.isNull, i.width > 0, i.height > 0 else { return [self] }
        return [
            CGRect(x: minX, y: minY, width: width, height: i.minY - minY), CGRect(x: minX, y: i.maxY, width: width, height: maxY - i.maxY),
            CGRect(x: minX, y: i.minY, width: i.minX - minX, height: i.height), CGRect(x: i.maxX, y: i.minY, width: maxX - i.maxX, height: i.height),
        ].filter { $0.width > 0 && $0.height > 0 }
    }
}

public enum SCScreenshotManager {
    public static func captureImage(contentFilter filter: SCContentFilter, configuration: SCStreamConfiguration) async throws -> CGImage {
        CGImage(
            try await withCheckedThrowingContinuation { c in
                queue.async { c.resume(with: Result { try shoot(filter, configuration) }) }
            })
    }
    private static let queue = DispatchQueue(label: "hover.capture", qos: .userInitiated, attributes: .concurrent)

    /// The visible part of the windows to hide: all of their place but what a solid window of another app covers well inside its edges,
    /// since corners are round and shadows see-through.
    private static func masks(_ windows: [Shown], _ hides: (Shown) -> Bool) -> [CGRect] {
        var masks: [CGRect] = []
        for (i, w) in windows.enumerated() where hides(w) {
            var left = [w.frame.insetBy(dx: -2, dy: -2)]
            for above in windows[..<i] where above.solid && !hides(above) && above.frame.width > 32 && above.frame.height > 32 {
                left = left.flatMap { $0.minus(above.frame.insetBy(dx: 12, dy: 12)) }
                if left.count > 64 { left = [w.frame.insetBy(dx: -2, dy: -2)]; break }
            }
            masks += left
        }
        return masks
    }

    /// The time it takes, for the checks.
    public static func shootForTest(_ filter: SCContentFilter, _ config: SCStreamConfiguration) throws { _ = try shoot(filter, config) }

    static func shoot(_ filter: SCContentFilter, _ config: SCStreamConfiguration) throws -> PixelStore {
        guard config.width > 0, config.height > 0 else { throw SCStreamError(why: "empty picture") }
        let out = PixelStore(width: config.width, height: config.height)
        switch filter.kind {
        case .window(let id):
            guard let hwnd = DesktopWindow.handle(id), IsWindow(hwnd) else { throw SCStreamError(why: "the window is gone") }
            let frame = DesktopWindow.frame(hwnd)
            let whole = PixelStore(width: max(1, Int(frame.width)), height: max(1, Int(frame.height)))
            guard hv_capture_window(Int64(Int(bitPattern: hwnd)), frame.pixels, whole.base) else { throw SCStreamError(why: "the window cannot be drawn") }
            hv_image_scale(
                whole.base, Int32(whole.width), Int32(whole.height), Int32(whole.stride), out.base, Int32(out.width), Int32(out.height), Int32(out.stride))
            return out
        case .display(let pids, let ids):
            guard let display = filter.display else { throw SCStreamError(why: "no display") }
            let bounds = CGDisplayBounds(display.displayID)
            guard bounds.width > 0 else { throw SCStreamError(why: "the display is gone") }
            let part = config.sourceRect.isEmpty ? bounds : config.sourceRect.offsetBy(dx: bounds.minX, dy: bounds.minY)
            let own = pid_t(bitPattern: GetCurrentProcessId())
            // Hover's own windows keep themselves out of every capture; they need no paint.
            let hides = { (w: Shown) in ids.contains(w.id) || pids.contains(w.pid) && w.pid != own }
            for _ in 0..<4 {
                let before = Shown.all()
                let masks = masks(before, hides).map(\.pixels)
                guard hv_capture_desktop(part.pixels, Int32(out.width), Int32(out.height), config.showsCursor, masks, Int32(masks.count), out.base) else {
                    throw SCStreamError(why: "Windows does not let the screen be read now")
                }
                if !before.contains(where: hides) && !Shown.all().contains(where: hides) || Shown.all() == before { return out }
                Sleep(15)
            }
            throw SCStreamError(why: "a hidden window keeps moving")
        case .apps(let pids, let without):
            // Each window is asked to draw itself, so that nothing over it shows; the furthest first.
            guard let display = filter.display else { throw SCStreamError(why: "no display") }
            let bounds = CGDisplayBounds(display.displayID)
            let part = config.sourceRect.isEmpty ? bounds : config.sourceRect.offsetBy(dx: bounds.minX, dy: bounds.minY)
            let whole = PixelStore(width: max(1, Int(part.width)), height: max(1, Int(part.height)))
            for i in 0..<whole.width * whole.height { whole.base[i * 4 + 3] = 255 }
            var drawn = 0
            for w in Shown.all().reversed() where pids.contains(w.pid) && !without.contains(w.id) {
                let r = w.frame.integral, seen = r.intersection(part)
                guard !seen.isNull, seen.width >= 1, seen.height >= 1, let hwnd = DesktopWindow.handle(w.id) else { continue }
                let one = PixelStore(width: max(1, Int(r.width)), height: max(1, Int(r.height)))
                guard hv_capture_window(Int64(Int(bitPattern: hwnd)), r.pixels, one.base) else { continue }
                drawn += 1
                for y in Int(seen.minY)..<Int(seen.maxY) {
                    (whole.base + ((y - Int(part.minY)) * whole.width + Int(seen.minX - part.minX)) * 4)
                        .update(from: one.base + ((y - Int(r.minY)) * one.width + Int(seen.minX - r.minX)) * 4, count: Int(seen.width) * 4)
                }
            }
            guard drawn > 0 else { throw SCStreamError(why: "the app draws nothing") }
            hv_image_scale(
                whole.base, Int32(whole.width), Int32(whole.height), Int32(whole.stride), out.base, Int32(out.width), Int32(out.height), Int32(out.stride))
            return out
        }
    }
}

// MARK: a live picture

public struct CMTime: Sendable {
    public let value: Int64, timescale: Int32
    public init(value: Int64, timescale: Int32) { (self.value, self.timescale) = (value, timescale) }
    public var seconds: Double { Double(value) / Double(timescale) }
}
public enum SCStreamOutputType: Sendable { case screen, audio }
public enum SCFrameStatus: Int, Sendable { case complete, idle, blank, suspended, started, stopped }
public enum SCStreamFrameInfo: Hashable, Sendable { case status, dirtyRects }

public final class CMSampleBuffer: @unchecked Sendable {
    public let imageBuffer: CVPixelBuffer?
    let info: [SCStreamFrameInfo: Any]
    public var isValid: Bool { imageBuffer != nil }
    init(_ image: CVPixelBuffer, _ info: [SCStreamFrameInfo: Any] = [:]) { (imageBuffer, self.info) = (image, info) }
}
public func CMSampleBufferGetSampleAttachmentsArray(_ b: CMSampleBuffer, createIfNecessary: Bool) -> CFArray? { [b.info] }
extension CGRect {
    public init?(dictionaryRepresentation d: CFDictionary) {
        guard let x = d["X"] as? CGFloat, let y = d["Y"] as? CGFloat, let w = d["Width"] as? CGFloat, let h = d["Height"] as? CGFloat else { return nil }
        self.init(x: x, y: y, width: w, height: h)
    }
}

public protocol SCStreamOutput: AnyObject {
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType)
}
public protocol SCStreamDelegate: AnyObject {
    func stream(_ stream: SCStream, didStopWithError error: Error)
}

public final class SCStream: @unchecked Sendable {
    private let configuration: SCStreamConfiguration, lock = NSLock()
    private var filter: SCContentFilter, running = false, fresh = true
    private weak var delegate: SCStreamDelegate?
    private weak var output: SCStreamOutput?
    private var queue: DispatchQueue?

    public init(filter: SCContentFilter, configuration: SCStreamConfiguration, delegate: SCStreamDelegate?) {
        (self.filter, self.configuration, self.delegate) = (filter, configuration, delegate)
    }
    public func addStreamOutput(_ output: SCStreamOutput, type: SCStreamOutputType, sampleHandlerQueue: DispatchQueue?) throws {
        (self.output, queue) = (output, sampleHandlerQueue)
    }
    public func updateContentFilter(_ filter: SCContentFilter) async throws {
        lock.withLock {
            self.filter = filter
            fresh = true  // the next picture is given even if nothing moved
        }
    }
    public func startCapture() async throws {
        _ = try SCScreenshotManager.shoot(filter, configuration)
        lock.withLock { running = true }
        let thread = Thread { [weak self] in Self.run { self } }
        thread.name = "hover.screen"
        thread.qualityOfService = .userInitiated
        thread.start()
    }
    public func stopCapture() async throws { lock.withLock { running = false } }

    /// Takes pictures and gives those that differ. When nothing moves it looks less often.
    private static func run(_ me: () -> SCStream?) {
        var last: PixelStore?, still = 0, failures = 0
        let interval = me()?.configuration.minimumFrameInterval.seconds ?? 1.0 / 30
        while let stream = me(), let (filter, fresh) = stream.next() {
            let start = ProcessInfo.processInfo.systemUptime
            do {
                let picture = try SCScreenshotManager.shoot(filter, stream.configuration)
                failures = 0
                var changes: [HVRect] = [], count: Int32 = -1
                if let last, !fresh {
                    changes = [HVRect](repeating: HVRect(), count: 64)
                    count = hv_image_changes(last.base, picture.base, Int32(picture.width), Int32(picture.height), &changes, 64)
                }
                if count != 0 {
                    still = 0
                    last = picture
                    var info: [SCStreamFrameInfo: Any] = [.status: SCFrameStatus.complete.rawValue]
                    if count > 0 {
                        info[.dirtyRects] = changes.prefix(Int(count)).map { r -> NSDictionary in
                            ["X": CGFloat(r.x), "Y": CGFloat(r.y), "Width": CGFloat(r.width), "Height": CGFloat(r.height)]
                        }
                    }
                    let sample = CMSampleBuffer(CVPixelBuffer(picture), info)
                    stream.queue?.async { [weak stream] in
                        guard let stream, stream.isRunning else { return }
                        stream.output?.stream(stream, didOutputSampleBuffer: sample, of: .screen)
                    }
                } else {
                    still += 1
                }
            } catch {
                // A locked session or an administrator prompt passes; the last picture stays the last.
                failures += 1
                last = nil
                if failures > 40 {
                    stream.lock.withLock { stream.running = false }
                    stream.delegate?.stream(stream, didStopWithError: error)
                    return
                }
                Thread.sleep(forTimeInterval: 0.25)
            }
            let spent = ProcessInfo.processInfo.systemUptime - start
            Thread.sleep(forTimeInterval: max(0.002, (still > 60 ? 2 : 1) * interval - spent))
        }
    }
    private var isRunning: Bool { lock.withLock { running } }
    private func next() -> (SCContentFilter, Bool)? {
        lock.withLock {
            guard running else { return nil }
            defer { fresh = false }
            return (filter, fresh)
        }
    }
}

/// Windows asks for no permission to read the screen.
public func CGPreflightScreenCaptureAccess() -> Bool { true }
@discardableResult public func CGRequestScreenCaptureAccess() -> Bool { true }

public final class CGDisplayMode: Sendable {
    public let pixelWidth: Int, pixelHeight: Int
    init(_ size: CGSize) { (pixelWidth, pixelHeight) = (Int(size.width), Int(size.height)) }
}
public func CGDisplayCopyDisplayMode(_ id: CGDirectDisplayID) -> CGDisplayMode? {
    let size = CGDisplayBounds(id).size
    return size.width > 0 ? CGDisplayMode(size) : nil
}
