import AppKit
import DiveKit

/// The agent's hand on the mouse, and nothing else: a ring around the pointer (or Hover's own arrow, of glass with `glassLook`), a wave where it presses, and a small tag that
/// says what it touched.
///
/// One pointer at a time. From the agent's first move to the end of its task, only its own arrow shows; the user's comes back as soon as they
/// touch the mouse. Between two moves too: an arrow that changed at each step looked like two. The ring, which goes around the real arrow,
/// leaves 1.2 s after a move. What Hover is doing overall (listening, thinking, done) is the orb's job.
@MainActor final class Companion {
    private let panel = OverlayPanel()
    private let hand = HandView()
    /// Where the tip is, on screen (y up).
    private var tip = NSPoint.zero
    private var shown = false
    /// It shows where something waits for the user's yes: their own moves do not hide it.
    private var marks = false
    private var actionText = ""
    private var letGo: DispatchWorkItem?
    private var link: FrameLink?
    private var last: CFTimeInterval = 0

    /// The ring leaves this long after the last move.
    private static let release: Double = 1.2
    /// Farther than this from the agent's arrow, the mouse was moved by the user, whether or not the agent was told. A hand that rests
    /// on the trackpad moves it by less.
    private static let astray: CGFloat = 12

    init() { panel.contentView = hand }

    /// The agent moved the mouse (Quartz coordinates).
    func point(at quartz: CGPoint) {
        marks = false
        // With the ring, the real arrow is the one that shows.
        let arrow = Preferences.glassLook || Preferences.agentPointer == "arrow"
        show(at: quartz, arrow: arrow)
        guard !arrow else { return }
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        letGo = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.release, execute: work)
    }

    func press(at quartz: CGPoint) {
        point(at: quartz)
        // What was clicked, right where it happened, for a moment ("New Game", "“Best AI”").
        hand.press(saying: actionText)
    }

    /// Where an action will happen, until `hide`.
    func mark(_ quartz: CGPoint) {
        marks = true
        show(at: quartz, arrow: false)
    }

    /// What the agent is about to do ("Click · Dark mode" → "Dark mode"): shown for a moment where it clicks (a tag that
    /// stayed by the pointer all the time was noise).
    func say(_ text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        actionText = clean.isEmpty ? "" : Self.short(clean)
    }

    /// The user moved the mouse: it is theirs again.
    func userMoved() { if shown, !marks { hide() } }

    /// The task is over (any way): the agent lets go.
    func finish() { hide(); actionText = "" }

    func hide() {
        letGo?.cancel(); letGo = nil
        shown = false; marks = false
        hand.leave()
        SystemCursor.hidden = false
        link?.rate = 120
    }

    private func show(at quartz: CGPoint, arrow: Bool) {
        letGo?.cancel(); letGo = nil
        tip = NSScreen.point(quartz)
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(tip, $0.frame, false) }) ?? NSScreen.main else { return }
        let moved = panel.frame != screen.frame
        if moved { panel.setFrame(screen.frame, display: false) }
        let visible = screen.visibleFrame.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
        hand.go(to: NSPoint(x: tip.x - screen.frame.minX, y: tip.y - screen.frame.minY), in: visible, arrow: arrow, jump: moved || link == nil)
        shown = true
        SystemCursor.hidden = arrow
        guard link == nil else { link?.rate = 120; return }
        panel.orderFrontRegardless()
        last = 0
        link = FrameLink(hand) { [weak self] in self?.frame($0) }
    }

    private func frame(_ now: CFTimeInterval) {
        SystemCursor.stayHidden()
        if shown, hand.still {
            // Nothing to draw: it only looks at where the mouse is.
            let mouse = NSEvent.mouseLocation
            guard SystemCursor.hidden, hypot(mouse.x - tip.x, mouse.y - tip.y) > Self.astray else { link?.rate = 30; return }
            hide()
        }
        let dt = last == 0 ? 1 / 60 : min(0.05, now - last)
        last = now
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let gone = hand.tick(CGFloat(dt))
        CATransaction.commit()
        guard gone, !shown else { return }
        link?.invalidate()
        link = nil
        panel.orderOut(nil)
    }

    /// "Click · Dark mode thumbnail" → "Dark mode thumbnail"; "Type · bonjour" → "“bonjour”".
    nonisolated static func short(_ caption: String) -> String {
        let parts = caption.components(separatedBy: " · ")
        guard parts.count >= 2 else { return caption }
        let verb = parts[0], what = parts.dropFirst().joined(separator: " · ")
        switch verb {
        case "Click", "Double-click", "Right-click", "Hover", "Here": return what
        case "Type": return "“" + what + "”"
        case "Keys": return what
        case "Open": return "Opening " + what
        case "Go to": return what
        default: return caption
        }
    }
}

/// What the hand looks like, in a view as large as the screen.
private final class HandView: LayerView {
    private static let radius: CGFloat = 17
    private let ring = CAShapeLayer(), wave = CAShapeLayer(), arrow = CALayer(), drawn = CALayer(), glass = CALayer()
    /// The arrow of glass, its light turning: one loop, read the first time it shows.
    private var light: [CGImage] = []
    private var reading = false
    private var clock: CGFloat = 0
    private let label = TagView(frame: .zero)
    /// The real arrow is ahead by less than a frame: the ring trails just enough to feel held by it.
    private let x = Spring(0, 0.12, 0.86), y = Spring(0, 0.12, 0.86)
    private let on = Spring(0, 0.4, 0.7), give = Spring(1, 0.28, 0.5), lean = Spring(0, 0.4, 0.6), says = Spring(0, 0.38, 0.72)
    private var visible = NSRect.zero
    /// Since the last press, and how long the tag still stays.
    private var pressed: CGFloat = 9, hold: CGFloat = 0
    /// Drawn, and nothing of it moves until the next `go` or `press`.
    private(set) var still = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        let circle = CGPath(ellipseIn: CGRect(x: -Self.radius, y: -Self.radius, width: 2 * Self.radius, height: 2 * Self.radius), transform: nil)
        for shape in [ring, wave] {
            shape.path = circle; shape.lineWidth = 2; shape.fillColor = nil
            shape.strokeColor = H.Pointer.edge.withAlphaComponent(0.85).cgColor
            shape.opacity = 0
            layer?.addSublayer(shape)
        }
        ring.fillColor = H.Pointer.edge.withAlphaComponent(0.16).cgColor
        let mark = Mark(H.Pointer.size)
        // Both edges first: together they fill the gap, and the mark reads on any background.
        for (path, color, width) in [
            (mark.tip, H.paper, 2 * H.Pointer.outline), (mark.ball, H.paper, 2 * H.Pointer.outline), (mark.tip, H.ink, 0), (mark.ball, H.Pointer.ball, 0),
        ] {
            let shape = CAShapeLayer()
            shape.path = path
            shape.fillColor = color.cgColor; shape.strokeColor = color.cgColor
            shape.lineWidth = width; shape.lineJoin = .round
            // The mark has y down.
            shape.setAffineTransform(CGAffineTransform(scaleX: 1, y: -1))
            drawn.addSublayer(shape)
        }
        // The tip of the arrow in its image.
        glass.frame = CGRect(x: -0.18 * H.Pointer.glass, y: -0.84 * H.Pointer.glass, width: H.Pointer.glass, height: H.Pointer.glass)
        glass.isHidden = true  // until its images are read
        arrow.addSublayer(drawn); arrow.addSublayer(glass)
        arrow.shadowOpacity = 0.35; arrow.shadowRadius = 3; arrow.shadowOffset = CGSize(width: 0, height: -4)
        arrow.opacity = 0
        layer?.addSublayer(arrow)
        label.alphaValue = 0
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// `jump`: it was not there. It grows where it is instead of coming from afar.
    func go(to p: NSPoint, in visible: NSRect, arrow shows: Bool, jump: Bool) {
        self.visible = visible
        still = false
        if jump { x.jump(p.x); y.jump(p.y) } else { x.to = p.x; y.to = p.y }
        on.to = 1
        arrow.isHidden = !shows; ring.isHidden = shows
        if shows { dress() }
    }

    #if !os(macOS)
        /// The outline of the arrow of glass, from its tip, y up.
        private static let glassEdge: CGPath = {
            let path = CGMutablePath(), side = H.Pointer.glass
            path.addLines(between: [(0.18, 0.84), (0.82, 0.55), (0.60, 0.41), (0.45, 0.16)].map { CGPoint(x: ($0.0 - 0.18) * side, y: ($0.1 - 0.84) * side) })
            path.closeSubpath()
            return path
        }()
    #endif

    /// The drawn arrow stands in until the images are read.
    private func dress() {
        let wanted = Preferences.glassLook
        glass.isHidden = !wanted || light.isEmpty; drawn.isHidden = !glass.isHidden
        #if !os(macOS)
            // There, only a path casts a shadow: a picture needs its outline.
            arrow.shadowPath = glass.isHidden ? nil : Self.glassEdge
        #endif
        guard wanted, light.isEmpty, !reading else { return }
        reading = true
        Task {
            guard let images = await Acts.images("pointer", count: 36, columns: 9, side: 120) else { return NSLog("Hover has no images for its pointer") }
            light = images
            glass.contents = images[0]
            dress()
        }
    }

    func press(saying text: String) {
        give.v = -9
        pressed = 0
        still = false
        guard !text.isEmpty else { return }
        label.text = text
        says.to = 1; hold = 1.5
    }

    /// The arrow goes at once, since the real one is back in its place.
    func leave() {
        if arrow.isHidden {
            on.to = 0
        } else {
            on.jump(0)
            CATransaction.begin(); CATransaction.setDisableActions(true)
            arrow.opacity = 0
            CATransaction.commit()
        }
        says.to = 0; hold = 0; still = false
    }

    /// True once nothing of it is left.
    func tick(_ dt: CGFloat) -> Bool {
        pressed += dt
        if hold > 0 { hold -= dt; if hold <= 0 { says.to = 0 } }
        // The arrow hangs from its tip: its body stays behind for a moment.
        lean.to = -0.24 * Motion.pace(x.v, half: 1500)
        let moving = Motion.step([x, y, on, give, lean, says], dt)
        let seen = on.x.clamped(0, 1), size = max(0.01, on.x * give.x)

        // It stretches along its way.
        let speed = hypot(x.v, y.v), stretch = Motion.pace(speed, half: 900) * 0.28
        var shape = CATransform3DMakeTranslation(x.x, y.x, 0)
        let way = atan2(y.v, x.v)
        if stretch > 0.01 { shape = CATransform3DRotate(shape, way, 0, 0, 1) }
        shape = CATransform3DScale(shape, size * (1 + stretch), size * (1 - stretch * 0.6), 1)
        if stretch > 0.01 { shape = CATransform3DRotate(shape, -way, 0, 0, 1) }
        ring.transform = shape; ring.opacity = Float(seen)
        arrow.transform = CATransform3DScale(CATransform3DRotate(CATransform3DMakeTranslation(x.x, y.x, 0), lean.x, 0, 0, 1), size, size, 1)
        arrow.opacity = Float(seen)
        if !glass.isHidden, !Motion.still {
            clock += dt
            glass.contents = light[Int(clock * 15) % light.count]
        }

        let k = (pressed / 0.6).clamped(0, 1), out = 1 - pow(1 - k, 3)
        wave.transform = CATransform3DScale(CATransform3DMakeTranslation(x.x, y.x, 0), 0.6 + 1.5 * out, 0.6 + 1.5 * out, 1)
        wave.opacity = Motion.still ? 0 : Float(0.9 * (1 - k))

        label.alphaValue = says.x.clamped(0, 1)
        if says.x > 0.01 { label.hang(from: NSPoint(x: x.x, y: y.x), in: visible.insetBy(dx: 8, dy: 8), out: says.x) }
        still = !moving && k == 1 && hold <= 0
        return still && seen < 0.02
    }
}

/// The small label under the agent's pointer: one square corner, the one toward the tip.
private final class TagView: LayerView {
    private enum Corner { case topLeft, topRight, bottomLeft, bottomRight }

    var text = "" { didSet { if text != oldValue { needsDisplay = true } } }
    private var square = Corner.topLeft { didSet { if square != oldValue { needsDisplay = true } } }

    /// Room around the label for its shadow.
    private static let margin: CGFloat = 14
    private static let padH: CGFloat = 10, padV: CGFloat = 5

    private var words: NSAttributedString {
        let lines = NSMutableParagraphStyle(); lines.lineBreakMode = .byWordWrapping; lines.lineHeightMultiple = 1.1
        return NSAttributedString(string: text, attributes: [.font: H.sans(12.5, 500), .foregroundColor: H.paper, .paragraphStyle: lines])
    }

    private func size(maxWidth: CGFloat) -> NSSize {
        let limit = maxWidth - 2 * Self.padH
        let r = words.boundingRect(with: NSSize(width: limit, height: 400), options: [.usesLineFragmentOrigin, .usesFontLeading])
        return NSSize(width: ceil(min(limit, r.width)) + 2 * Self.padH + 1, height: max(22, ceil(r.height) + 2 * Self.padV))
    }

    /// Under the tip; it flips left or up near an edge of the screen. `out`: how far it has come, 0…1.
    func hang(from tip: NSPoint, in room: NSRect, out: CGFloat) {
        let size = size(maxWidth: min(360, room.width - 40))
        let left = tip.x + 11 + size.width > room.maxX, above = tip.y - 17 - size.height < room.minY
        square = left ? (above ? .bottomRight : .topRight) : (above ? .bottomLeft : .topLeft)
        let near = (1 - out) * 10
        let x = left ? tip.x - 10 - size.width + near : tip.x + 11 - near
        let y = above ? tip.y + 18 - near : tip.y - 17 - size.height + near
        let place = NSRect(x: x, y: y, width: size.width, height: size.height).insetBy(dx: -Self.margin, dy: -Self.margin)
        if frame.size != place.size { needsDisplay = true }
        frame = place
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: Self.margin, dy: Self.margin)
        guard r.width > 0, r.height > 0 else { return }
        let path = Self.shape(r, radius: min(9, r.height / 2), square: square)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.3); shadow.shadowBlurRadius = 10
        shadow.shadowOffset = NSSize(width: 0, height: -3)
        shadow.set()
        H.body.setFill(); path.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSColor(white: 1, alpha: 0.13).setStroke(); path.lineWidth = 0.75; path.stroke()
        let inner = r.insetBy(dx: Self.padH, dy: Self.padV)
        words.draw(
            with: NSRect(x: inner.minX, y: inner.minY - 1, width: inner.width, height: inner.height + 2),
            options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine])
    }

    /// A rounded rectangle with one square corner (the one toward the pointer).
    private static func shape(_ r: NSRect, radius: CGFloat, square: Corner) -> NSBezierPath {
        let p = NSBezierPath()
        let rTL = square == .topLeft ? 1.5 : radius, rTR = square == .topRight ? 1.5 : radius
        let rBL = square == .bottomLeft ? 1.5 : radius, rBR = square == .bottomRight ? 1.5 : radius
        p.move(to: NSPoint(x: r.minX + rBL, y: r.minY))
        p.line(to: NSPoint(x: r.maxX - rBR, y: r.minY))
        p.appendArc(withCenter: NSPoint(x: r.maxX - rBR, y: r.minY + rBR), radius: rBR, startAngle: 270, endAngle: 360)
        p.line(to: NSPoint(x: r.maxX, y: r.maxY - rTR))
        p.appendArc(withCenter: NSPoint(x: r.maxX - rTR, y: r.maxY - rTR), radius: rTR, startAngle: 0, endAngle: 90)
        p.line(to: NSPoint(x: r.minX + rTL, y: r.maxY))
        p.appendArc(withCenter: NSPoint(x: r.minX + rTL, y: r.maxY - rTL), radius: rTL, startAngle: 90, endAngle: 180)
        p.line(to: NSPoint(x: r.minX, y: r.minY + rBL))
        p.appendArc(withCenter: NSPoint(x: r.minX + rBL, y: r.minY + rBL), radius: rBL, startAngle: 180, endAngle: 270)
        p.close()
        return p
    }
}

/// Borderless, never key, on every Space and over full-screen apps. Clicks go through it.
private final class OverlayPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .screenSaver
        isOpaque = false; backgroundColor = .clear; hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

#if os(macOS)
    /// Hides the system arrow while the agent drives, so only the agent's pointer shows.
    /// Needs the "SetsCursorInBackground" connection property.
    enum SystemCursor {
        @_silgen_name("_CGSDefaultConnection") private static func defaultConnection() -> Int32
        @_silgen_name("CGSSetConnectionProperty")
        private static func setProperty(_ cid: Int32, _ target: Int32, _ key: CFString, _ value: CFTypeRef) -> Int32
        private static var enabled = false
        private static var isHidden = false
        static var hidden: Bool {
            get { isHidden }
            set {
                guard newValue != isHidden else { return }
                if !enabled {
                    let cid = defaultConnection()
                    _ = setProperty(cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
                    enabled = true
                }
                isHidden = newValue
                if newValue { CGDisplayHideCursor(CGMainDisplayID()) } else { CGDisplayShowCursor(CGMainDisplayID()) }
            }
        }
        @_silgen_name("CGCursorIsVisible") private static func visible() -> Int32
        /// macOS shows its arrow again each time another app comes to the front, and hiding it once more needs a show first.
        static func stayHidden() {
            guard isHidden, visible() != 0 else { return }
            CGDisplayShowCursor(CGMainDisplayID())
            CGDisplayHideCursor(CGMainDisplayID())
        }
    }
#endif
