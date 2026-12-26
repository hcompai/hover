import AppKit
#if os(macOS)
    import SwiftUI
#endif

/// The outlines of what Hover shows. Coordinates grow downwards.
enum Outline {
    private static let round: CGFloat = 0.5523

    /// Round corners, thinner in the middle while it stretches, the leading edge ahead. `rx`, `ry`: how fast it widens and
    /// lengthens, from -1 to 1. `up`: it lengthens upwards.
    static func body(_ r: CGRect, radius: CGFloat, rx: CGFloat = 0, ry: CGFloat = 0, up: Bool = false) -> CGPath {
        let w = r.width, h = r.height, left = r.minX, right = r.maxX
        let y = min(radius, h / 2), a = min(radius, w / 2), b = (a + rx * 7).clamped(6, max(6, w - a)), k = round
        let pinch = abs(rx) * 3.2 * ramp(w, 60, 130) * (1 - ramp(h, 44, 140))
        let side = abs(ry) * 3 * ramp(h, 70, 160), bulge = ry * 5 * ramp(w, 60, 200)
        let c = (w - b - a) / 3, s = (h - 2 * y) / 3
        // `near`: the edge it lengthens from.
        func at(_ px: CGFloat, _ depth: CGFloat) -> CGPoint { CGPoint(x: px, y: up ? r.maxY - depth : r.minY + depth) }
        let p = CGMutablePath()
        p.move(to: at(left + a, 0))
        p.addCurve(to: at(right - b, 0), control1: at(left + a + c, pinch), control2: at(right - b - c, pinch))
        p.addCurve(to: at(right, y), control1: at(right - b + b * k, 0), control2: at(right, y - y * k))
        p.addCurve(to: at(right, h - y), control1: at(right - side, y + s), control2: at(right - side, h - y - s))
        p.addCurve(to: at(right - b, h), control1: at(right, h - y + y * k), control2: at(right - b + b * k, h))
        p.addCurve(to: at(left + a, h), control1: at(right - b - c, h - pinch + bulge), control2: at(left + a + c, h - pinch + bulge))
        p.addCurve(to: at(left, h - y), control1: at(left + a - a * k, h), control2: at(left, h - y + y * k))
        p.addCurve(to: at(left, y), control1: at(left + side, h - y - s), control2: at(left + side, y + s))
        p.addCurve(to: at(left + a, 0), control1: at(left, y - y * k), control2: at(left + a - a * k, 0))
        p.closeSubpath()
        return p
    }

    /// What still holds a drop to the edge at `a`: thinner as the gap opens, gone before the drop is at its place.
    static func neck(from x: CGFloat, edge a: CGFloat, to drop: CGRect, up: Bool, gap most: CGFloat) -> CGPath? {
        let near = up ? drop.maxY : drop.minY
        let k = 1 - ramp(abs(a - near), 1, most * 0.86)
        let aside = abs(x.clamped(drop.minX + 14, drop.maxX - 14) - x)
        guard up ? near < a : near > a, k > 0.02, aside < 30 else { return nil }
        let end = x.clamped(drop.minX + 12, max(drop.minX + 12, drop.maxX - 12))
        let y0 = a + (up ? 5 : -5), y1 = near + (up ? -9 : 9), m = (y0 + y1) / 2, middle = (x + end) / 2
        let n0 = 7 + 9 * k, n1 = max(1, min(8 + 10 * k, end - drop.minX - 7, drop.maxX - end - 7)), q = 9 * k
        let p = CGMutablePath()
        p.move(to: CGPoint(x: x - n0, y: y0))
        p.addCurve(to: CGPoint(x: middle - q, y: m), control1: CGPoint(x: x - n0 * 0.6, y: mix(y0, m, 0.6)), control2: CGPoint(x: x - q, y: m))
        p.addCurve(to: CGPoint(x: end - n1, y: y1), control1: CGPoint(x: end - q, y: m), control2: CGPoint(x: end - n1 * 0.6, y: mix(y1, m, 0.5)))
        p.addLine(to: CGPoint(x: end + n1, y: y1))
        p.addCurve(to: CGPoint(x: middle + q, y: m), control1: CGPoint(x: end + n1 * 0.6, y: mix(y1, m, 0.5)), control2: CGPoint(x: end + q, y: m))
        p.addCurve(to: CGPoint(x: x + n0, y: y0), control1: CGPoint(x: x + q, y: m), control2: CGPoint(x: x + n0 * 0.6, y: mix(y0, m, 0.6)))
        p.closeSubpath()
        return p
    }
}

/// The one material: the orb, its drops and what joins them are a single shape, with one edge and one shadow. It is Liquid
/// Glass under a coat of Ink that keeps white text readable over a white page, and plain Ink before macOS 26 and on Windows.
final class Skin: NSView {
    /// Room for the shadow around the shape.
    static let shadow: CGFloat = 32
    private let coat = CAShapeLayer(), edge = CAShapeLayer(), glow = CAShapeLayer()
    /// Only where the glass does not cast its own.
    private var shadows: [CAShapeLayer] = []
    private var glass: NSView?
    private var pour: ((CGPath) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        appearance = NSAppearance(named: .darkAqua)
        if !pourGlass() {
            coat.fillColor = H.body.cgColor
            shadows = [(Float(0.26), CGFloat(8), CGFloat(5)), (0.25, 1, 1)].map { opacity, radius, drop in
                let layer = CAShapeLayer()
                layer.fillColor = H.body.cgColor
                layer.shadowColor = NSColor.black.cgColor
                layer.shadowOpacity = opacity; layer.shadowRadius = radius; layer.shadowOffset = CGSize(width: 0, height: drop)
                return layer
            }
        }
        edge.fillColor = nil; edge.lineWidth = 0.75; edge.strokeColor = NSColor(white: 1, alpha: 0.13).cgColor
        glow.fillColor = nil; glow.lineWidth = 1.25; glow.strokeColor = H.iris300.cgColor
        // Over the glass, which is a view.
        let over = FlippedView(frame: .zero)
        over.wantsLayer = true
        over.autoresizingMask = [.width, .height]
        addSubview(over)
        for part in parts { over.layer?.addSublayer(part) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    private var parts: [CAShapeLayer] { shadows + [coat, edge, glow] }

    /// False where there is none.
    private func pourGlass() -> Bool {
        #if os(macOS)
            guard #available(macOS 26.0, *) else { return false }
            let form = GlassForm(), view = NSHostingView(rootView: GlassPane(form: form))
            view.sizingOptions = []
            addSubview(view)
            glass = view
            pour = { form.path = $0 }
            coat.fillColor = H.ink.withAlphaComponent(0.78).cgColor
            return true
        #else
            return false
        #endif
    }

    /// `lit`: how much of the Iris edge the orb shows, 0…1.
    func show(_ shape: CGPath, orb: CGPath, lit: CGFloat) {
        for part in shadows { part.path = shape; part.shadowPath = shape }
        coat.path = shape
        edge.path = shape
        glow.path = orb
        glow.opacity = Float(0.75 * lit)
        guard let glass, let pour else { return }
        // No larger than what it covers: the glass samples all the screen behind it.
        let box = shape.boundingBoxOfPath.insetBy(dx: -4, dy: -4).integral
        var toBox = CGAffineTransform(translationX: -box.minX, y: -box.minY)
        glass.frame = box
        if let path = shape.copy(using: &toBox) { pour(path) }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        for part in parts { part.contentsScale = window?.backingScaleFactor ?? 2 }
    }
}

#if os(macOS)
    @available(macOS 26.0, *) @Observable private final class GlassForm {
        var path: CGPath = CGMutablePath()
    }

    @available(macOS 26.0, *) private struct GlassPane: View {
        let form: GlassForm

        private struct Form: Shape {
            let path: CGPath
            func path(in rect: CGRect) -> Path { Path(path) }
        }
        var body: some View {
            // No tint: it would flatten what shows through.
            SwiftUI.Color.clear.glassEffect(.regular, in: Form(path: form.path))
        }
    }
#endif
