import AppKit
import CoreText
import QuartzCore

/// H brand (September 2026 charter): five neutrals, Iris as the only accent, Plus Jakarta Sans
/// for words and Fira Code for measures.
enum H {
    static func hex(_ v: UInt32, _ a: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
            blue: CGFloat(v & 0xFF) / 255, alpha: a)
    }
    static let ink = hex(0x0A0A0A)
    static let graphite = hex(0x1F1F1E)
    /// The orb and everything that comes out of it.
    static let body = hex(0x131312)
    static let steel = hex(0x8A8A8A)
    static let limestone = hex(0xE6E5E2)
    static let paper = NSColor.white
    /// Accent strokes, dots and progress on Ink.
    static let iris300 = hex(0x9A5BEC)
    static let iris200 = hex(0xC2A0EE)
    /// Something failed.
    static let alarm = hex(0xFA8C8C)

    /// The ring around the agent's pointer, and Hover's own pointer: the mark in black and Iris, with a white edge to show on
    /// any background.
    enum Pointer {
        static let edge = hex(0xB48CF5)
        static let ball = hex(0x7C4AE8)
        /// The microphone while it hears the user.
        static let spark = hex(0x7C3AED)
        static let size: CGFloat = 25, outline: CGFloat = 1.4
    }

    /// cubic-bezier(.23, 1, .32, 1): the house ease for every transition.
    static let ease = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)

    static func registerFonts() {
        guard let dir = Bundle.main.resourceURL?.appendingPathComponent("Fonts"),
            let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        else { return }
        for url in files where url.pathExtension == "ttf" {
            #if os(Windows)
                registerFont(url)
            #else
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            #endif
        }
    }

    /// Plus Jakarta Sans at a weight (variable font, ≤ 600 per the house rules).
    static func sans(_ size: CGFloat, _ weight: CGFloat = 500) -> NSFont {
        variable("Plus Jakarta Sans", size, weight) ?? .systemFont(ofSize: size, weight: weight >= 600 ? .semibold : .medium)
    }
    /// Fira Code, for measures and counters only.
    static func mono(_ size: CGFloat, _ weight: CGFloat = 450) -> NSFont {
        variable("Fira Code", size, weight) ?? .monospacedDigitSystemFont(ofSize: size, weight: .regular)
    }
    private static func variable(_ family: String, _ size: CGFloat, _ weight: CGFloat) -> NSFont? {
        #if os(Windows)
            return NSFont(family: family, size: size, weight: weight)
        #else
            let wght = 0x77676874  // 'wght'
            let desc = NSFontDescriptor(fontAttributes: [
                .family: family,
                NSFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [wght: weight],
            ])
            guard let font = NSFont(descriptor: desc, size: size), font.familyName == family else { return nil }
            return font
        #endif
    }
}

/// Hover's mark: the tip of a cursor and, after an even gap, a ball in place of its stem.
struct Mark {
    /// `box`: the mark's own, the corner of the tip at the origin and y down.
    let tip: CGPath, ball: CGPath, box: CGSize

    /// `size`: its longer side.
    init(_ size: CGFloat) {
        let half = 26 * CGFloat.pi / 180, lean = 57 * CGFloat.pi / 180
        let length: CGFloat = 66, stem: CGFloat = 70, radius: CGFloat = 19, gap: CGFloat = 5.5, round: CGFloat = 7.5
        let wing = length * tan(half), notch = radius + gap + round / 2
        let from = atan2(-sqrt(notch * notch - (stem - length) * (stem - length)), length - stem)
        let sharp = CGMutablePath()
        sharp.move(to: .zero)
        sharp.addLine(to: CGPoint(x: length, y: -wing))
        sharp.addArc(center: CGPoint(x: stem, y: 0), radius: notch, startAngle: from, endAngle: -from, clockwise: true)
        sharp.addLine(to: CGPoint(x: length, y: wing))
        sharp.closeSubpath()
        let soft = sharp.union(sharp.copy(strokingWithWidth: round, lineCap: .round, lineJoin: .round, miterLimit: 1))
        let circle = CGPath(ellipseIn: CGRect(x: stem - radius, y: -radius, width: 2 * radius, height: 2 * radius), transform: nil)
        var turn = CGAffineTransform(rotationAngle: lean)
        let whole = [soft, circle].map { $0.copy(using: &turn)!.boundingBoxOfPath }.reduce(CGRect.null) { $0.union($1) }
        let k = size / max(whole.width, whole.height)
        var place = turn.concatenating(CGAffineTransform(translationX: -whole.minX, y: -whole.minY)).concatenating(CGAffineTransform(scaleX: k, y: k))
        tip = soft.copy(using: &place)!
        ball = circle.copy(using: &place)!
        box = CGSize(width: whole.width * k, height: whole.height * k)
    }
}

/// A layer-backed view whose layers follow the screen's scale.
class LayerView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { false }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let s = window?.backingScaleFactor ?? 2
        func walk(_ l: CALayer) { l.contentsScale = s; l.sublayers?.forEach(walk) }
        if let layer { walk(layer) }
    }
}
