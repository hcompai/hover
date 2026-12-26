import AppKit
import CoreMedia
import ScreenCaptureKit
import VideoToolbox

/// A live capture of one display (ScreenCaptureKit, up to 30 frames a second) while a session runs.
///
/// - The latest picture is always in memory: an observation costs a JPEG encode, not a capture.
/// - "Settled" comes from the frames themselves: ScreenCaptureKit reports which rectangles changed,
///   so Hover waits only until the area around the last action has been still for a moment.
///   A video or a clock elsewhere on screen does not hold it back.
public final class ScreenStream: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    public let displayID: CGDirectDisplayID
    private let maxWidth: Int
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "hover.screenstream", qos: .userInteractive)
    private let lock = NSLock()
    private var latest: CVPixelBuffer?
    private var sampleID: UInt64 = 0
    private var encoded: Frame?
    var revision: UInt64 { lock.withLock { sampleID } }
    private var lastChange: TimeInterval = 0
    private var pixelSize = CGSize.zero
    /// The area that counts for "settled", in stream pixels (nil: the whole display).
    private var watch: CGRect?
    /// Recent changed rectangles, to learn what moves on its own (ads, videos, clocks).
    private var recent: [(t: TimeInterval, rect: CGRect)] = []
    /// Rectangles that were already changing just before the action: ignored while settling.
    private var ambient: [CGRect] = []
    private var ignored = 0
    /// Only what keeps moving is ignored, not everything that changed just before (`settleSustained`).
    private let sustainedOnly: Bool
    /// What the current filter leaves out, and whether a new filter is on its way.
    private var cover: ScreenCover?
    private var refiltering = false
    public private(set) var running = false
    /// Background mode: only this process's windows are captured (even under other windows), framed on them.
    public let app: pid_t?
    /// What the pictures show, in global points (top-left origin): the display, or the app's windows.
    public private(set) var bounds: CGRect

    public init(display: CGDirectDisplayID, maxWidth: Int, app: pid_t? = nil, sustainedOnly: Bool = Preferences.settleSustained) {
        self.sustainedOnly = sustainedOnly
        displayID = display
        self.maxWidth = maxWidth
        self.app = app
        bounds = CGDisplayBounds(display)
    }

    private static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    public func start() async throws {
        // Windows off the screen count too: a hidden app may show one later.
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: app != nil)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else { throw ScreenError.noDisplay }
        let look = HiddenWindows.look()
        let cover: ScreenCover
        var size = CGSize(width: display.width, height: display.height)
        var sourceRect: CGRect?
        if let app {
            guard let target = content.applications.first(where: { $0.processID == app }) else { throw ScreenError.capture("the app has no window on screen") }
            cover = ScreenCover(display, of: content, hiding: look, only: target)
            // The picture is framed on the app's normal windows on this display (global points, top-left origin).
            let screenRect = CGDisplayBounds(displayID)
            let windows = content.windows.filter {
                $0.owningApplication?.processID == app && look.hidden[$0.windowID] == nil && $0.windowLayer == 0 && $0.frame.width > 60 && $0.frame.height > 60
            }
            var all: CGRect?
            for w in windows { all = all.map { $0.union(w.frame) } ?? w.frame }
            guard let union = all?.intersection(screenRect), union.width > 10, union.height > 10 else {
                throw ScreenError.capture("the app has no window on this display")
            }
            bounds = union
            size = union.size
            sourceRect = union.offsetBy(dx: -screenRect.minX, dy: -screenRect.minY)
        } else {
            cover = ScreenCover(display, of: content, hiding: look)
            bounds = CGDisplayBounds(displayID)
        }
        lock.withLock { self.cover = cover }
        let config = SCStreamConfiguration()
        // A display as before (at most one pixel per point); an app's windows up to their Retina sharpness.
        let scale = min(app == nil ? 1 : Double(cover.filter.pointPixelScale), Double(maxWidth) / Double(size.width))
        config.width = Int(Double(size.width) * scale)
        config.height = Int(Double(size.height) * scale)
        if let sourceRect { config.sourceRect = sourceRect }
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        // The user's pointer has nothing to do with an app worked on in the background.
        config.showsCursor = app == nil
        config.queueDepth = 4
        lock.withLock { pixelSize = CGSize(width: config.width, height: config.height) }
        let s = SCStream(filter: cover.filter, configuration: config, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await s.startCapture()
        stream = s
        running = true
        // The first frame arrives within a few tens of ms.
        for _ in 0..<40 where lock.withLock({ latest == nil }) { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    public func stop() {
        running = false
        let s = stream; stream = nil
        Task { try? await s?.stopCapture() }
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
            let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
            let info = attachments.first, let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
            let buffer = sampleBuffer.imageBuffer
        else { return }
        let dirty = (info[.dirtyRects] as? [[String: Any]])?.compactMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) }
        receive(buffer, dirty: dirty)
    }

    /// Every complete sample invalidates the JPEG, even when the dirty area is ambient.
    func receive(_ buffer: CVPixelBuffer, dirty: [CGRect]?) {
        let t = Self.now()
        lock.withLock {
            latest = buffer
            sampleID &+= 1
            encoded = nil
            guard let dirty, !dirty.isEmpty else { lastChange = t; return }
            recent.append(contentsOf: dirty.map { (t, $0) })
            recent.removeAll { t - $0.t > MovingAreas.memory }
            // A change counts if it touches the watched area and is not something that moves on its own.
            let relevant = dirty.filter { r in
                guard watch.map({ r.intersects($0) }) ?? true else { return false }
                if sustainedOnly { return !MovingAreas.holds(ambient, r) }
                return !ambient.contains { $0.insetBy(dx: -4, dy: -4).contains(r) || $0.intersects(r) && r.width * r.height < $0.width * $0.height * 1.5 }
            }
            if relevant.isEmpty { ignored += 1 } else { lastChange = t }
        }
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) { running = false }

    /// Call just before acting, and before the pointer starts to move: what moves on its own (ads, videos, a clock)
    /// will not count as the effect of the action.
    public func markAction() {
        let t = Self.now()
        lock.withLock {
            ambient = sustainedOnly ? MovingAreas.find(in: recent, at: t) : recent.filter { t - $0.t < 0.7 }.map(\.rect)
            ignored = 0
        }
    }

    /// For the log: how many areas move on their own, and how many samples were ignored for it since the last action.
    var ambientReport: (areas: Int, ignored: Int) { lock.withLock { (ambient.count, ignored) } }

    /// Watch the area around a point of the 0–1000 grid (nil: the whole display).
    public func watch(around grid: (x: Double, y: Double)?, radius: Double = 350) {
        lock.withLock {
            guard let grid, pixelSize.width > 0 else { watch = nil; return }
            let r = FrameDiff.region(around: grid.x, grid.y, radius: radius)
            watch = CGRect(
                x: r.minX / 1000 * pixelSize.width, y: r.minY / 1000 * pixelSize.height,
                width: r.width / 1000 * pixelSize.width, height: r.height / 1000 * pixelSize.height)
        }
    }

    /// A hidden app opened a window, or a browser reached or left a hidden page, since the filter was made: no picture
    /// is handed out until a new one is in place.
    private func exposed() -> Bool {
        guard running, let cover = lock.withLock({ cover }) else { return false }
        let now = HiddenWindows.look()
        let fits = cover.fits(app.map(now.only) ?? now)
        guard !fits || (app == nil && HiddenApps.onScreen(HiddenApps.running().subtracting(cover.apps))) else { return false }
        let first = lock.withLock {
            latest = nil; encoded = nil
            defer { refiltering = true }
            return !refiltering
        }
        if first { Task { await refilter() } }
        return true
    }

    private func refilter() async {
        defer { lock.withLock { refiltering = false } }
        guard let stream, let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false),
            let display = content.displays.first(where: { $0.displayID == displayID })
        else { return }
        let target = app.flatMap { pid in content.applications.first { $0.processID == pid } }
        guard app == nil || target != nil else { return }
        let next = ScreenCover(display, of: content, hiding: HiddenWindows.look(), only: target)
        do { try await stream.updateContentFilter(next.filter) } catch { return }
        // Pictures taken with the old filter can still be on their way.
        try? await Task.sleep(nanoseconds: 100_000_000)
        lock.withLock {
            cover = next; latest = nil; encoded = nil
        }
    }

    /// A part of the latest picture (0 to 1000 of the display), for this Mac's own eye. Nil when nothing may be shown, as in `frame`.
    /// `checked`: whether a hidden window came is looked at now; the caller does so a few times a second.
    func pixels(_ zone: CGRect, checked: Bool, side: Int = Pixels.side) -> Pixels? {
        let source = lock.withLock { latest }
        if checked, exposed() { return nil }
        return source.flatMap { Pixels($0, zone: zone, side: side) }
    }

    /// Reuse a JPEG only for the same sample and display geometry. Never hold the
    /// capture lock while encoding or publish an old encode over a newer sample.
    public func frame() -> Frame? {
        let bounds = app == nil ? CGDisplayBounds(displayID) : self.bounds
        let (source, id, cached) = lock.withLock { (latest, sampleID, encoded) }
        // After taking the picture, so that it cannot show a page newer than the check.
        guard !exposed() else { return nil }
        if let cached, cached.bounds == bounds { return cached }
        guard let source else { return nil }
        var image: CGImage?
        VTCreateCGImageFromCVPixelBuffer(source, options: nil, imageOut: &image)
        guard let image, let jpeg = ScreenCapture.encodeJPEG(image) else { return nil }
        let frame = Frame(
            jpeg: jpeg, pixelSize: CGSize(width: image.width, height: image.height),
            bounds: bounds, displayID: displayID)
        lock.withLock { if sampleID == id { encoded = frame } }
        return frame
    }

    /// Count only time after execution. Keep at least a full quiet window
    /// available even if a response took much longer than the settle timeout.
    static func settleStart(actionEnded: TimeInterval?, navigated: Bool, timeout: TimeInterval) -> TimeInterval {
        let t = now()
        let limit = navigated ? 0.6 : min(0.12, max(0, timeout - 0.12))
        return min(t, max(t - limit, actionEnded ?? t))
    }

    /// The wait tool asks for a screen change, not a fixed delay. Compare each
    /// new sample at most once. A stalled stream still respects the deadline.
    func waitForChange(from frame: Frame, timeout: TimeInterval) async -> Bool {
        let deadline = Self.now() + max(0, min(5, timeout))
        let all = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        var checked: UInt64?
        while !Task.isCancelled && Self.now() < deadline {
            let id = revision
            if id != checked {
                checked = id
                if let current = self.frame(), current.jpeg != frame.jpeg,
                    let change = FrameDiff.change(frame, current, region: all), change > 0.5
                {
                    return true
                }
            }
            let remaining = max(0, deadline - Self.now())
            try? await Task.sleep(nanoseconds: UInt64(min(remaining, 0.025) * 1e9))
        }
        return false
    }

    /// Waits until the watched area has been still for `quiet` seconds, starting at least `minimum`
    /// after `since` (an action's effect can take a frame or two to begin), at most `timeout`.
    public func settled(since: TimeInterval, minimum: TimeInterval = 0.08, quiet: TimeInterval = 0.12, timeout: TimeInterval = 1.0) async -> Frame? {
        while true {
            if Task.isCancelled { return nil }
            let t = Self.now()
            let last = lock.withLock { lastChange }
            if t - since >= timeout { break }
            if t - since >= minimum, t - max(last, since) >= quiet { break }
            try? await Task.sleep(nanoseconds: 12_000_000)
        }
        return frame()
    }
}
