import DiveKit
import SwiftUI

// Motion for the setup window, ported with restraint from component libraries the team likes:
// Magic UI's Dot Pattern and Border Beam, React Bits' Click Spark, Magic UI's Blur Fade.
// Transforms and opacity only, the house ease, and one moving thing per screen.

/// The house ease (cubic-bezier .23, 1, .32, 1) as a function of 0…1.
func houseEase(_ x: Double) -> Double {
    let t = min(1, max(0, x))
    // Solve the bezier's x(s) = t by Newton steps, then return y(s).
    let p1x = 0.23, p1y = 1.0, p2x = 0.32, p2y = 1.0
    func bez(_ s: Double, _ a: Double, _ b: Double) -> Double { 3 * a * s * (1 - s) * (1 - s) + 3 * b * s * s * (1 - s) + s * s * s }
    var s = t
    for _ in 0..<6 {
        let x = bez(s, p1x, p2x) - t
        let dx = 3 * p1x * (1 - s) * (1 - s) + 6 * (p2x - p1x) * s * (1 - s) + 3 * (1 - p2x) * s * s
        if abs(dx) < 1e-6 { break }
        s = min(1, max(0, s - x / dx))
    }
    return bez(s, p1y, p2y)
}

/// A faint dot grid that fades towards the edges (Magic UI's Dot Pattern; the H charter's grid).
struct DotGrid: View {
    @Environment(\.palette) private var p
    var spacing: CGFloat = 18
    var body: some View {
        Canvas { ctx, size in
            let dot = Path(ellipseIn: CGRect(x: 0, y: 0, width: 1.6, height: 1.6))
            var y: CGFloat = spacing / 2
            while y < size.height {
                var x: CGFloat = spacing / 2
                while x < size.width {
                    ctx.fill(dot.offsetBy(dx: x, dy: y), with: .color(p.faint.opacity(0.35)))
                    x += spacing
                }
                y += spacing
            }
        }
        .mask(RadialGradient(colors: [.black, .black.opacity(0)], center: .center, startRadius: 40, endRadius: 360))
        .allowsHitTesting(false)
    }
}

/// Content that arrives: fades in and rises a few points, after a delay (Magic UI's Blur Fade, without the blur).
struct Arrive: ViewModifier {
    let delay: Double
    @State private var shown = false
    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 8)
            .onAppear { withAnimation(SetupTheme.ease.delay(delay)) { shown = true } }
    }
}
extension View { func arrive(_ delay: Double = 0) -> some View { modifier(Arrive(delay: delay)) } }

/// A short bright arc travelling round a rounded rectangle's edge (Magic UI's Border Beam), in Iris.
struct BorderBeam: ViewModifier {
    @Environment(\.palette) private var p
    var radius: CGFloat = 10
    var period: Double = 3.2
    func body(content: Content) -> some View {
        content.overlay {
            TimelineView(.animation) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                let angle = Angle.degrees((t.truncatingRemainder(dividingBy: period) / period) * 360)
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        AngularGradient(
                            stops: [
                                .init(color: .clear, location: 0),
                                .init(color: .clear, location: 0.72),
                                .init(color: p.accent.opacity(0.9), location: 0.9),
                                .init(color: .clear, location: 1),
                            ],
                            center: .center, angle: angle), lineWidth: 1.5)
            }
            .allowsHitTesting(false)
        }
    }
}
extension View { func borderBeam(_ radius: CGFloat = 10) -> some View { modifier(BorderBeam(radius: radius)) } }

/// Hover's cursor, alive: on the welcome screen the logo itself hovers in place, then every few seconds
/// shrinks to pointer size, glides to the button, presses it with a spark (React Bits' Click Spark) and
/// flies home. It never clicks for real.
struct AgentCursor: View {
    @Environment(\.palette) private var p
    /// Where the logo rests, and the button it visits, in this view's coordinates.
    let home: CGRect
    let target: CGRect
    /// For snapshots: a fixed moment of the loop instead of the clock.
    var fixedTime: Double?
    static let period = 7.5
    static let logo: CGFloat = 56, pointer: CGFloat = 30

    var body: some View {
        TimelineView(.animation) { timeline in
            let t = fixedTime ?? timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.period)
            let f = frame(at: t)
            ZStack(alignment: .topLeading) {
                Spark(progress: f.spark).position(f.press)
                // Drawn at logo size and scaled about its tip, so the tip sits exactly on the point.
                HoverMark(size: Self.logo, edge: p.ground)
                    .scaleEffect(f.size / Self.logo, anchor: HoverMark.tip)
                    .rotationEffect(.degrees(f.tilt), anchor: HoverMark.tip)
                    .position(x: f.tip.x + Self.logo * (0.5 - HoverMark.tip.x), y: f.tip.y + Self.logo * (0.5 - HoverMark.tip.y))
            }
        }
        .allowsHitTesting(false)
    }

    struct Frame { var tip: CGPoint; var size: CGFloat; var tilt: Double; var spark: Double; var press: CGPoint }

    func frame(at t: Double) -> Frame {
        // The tip's resting place: the logo's own tip inside its 56-pt box.
        let rest = CGPoint(x: home.minX + Self.logo * HoverMark.tip.x, y: home.minY + Self.logo * HoverMark.tip.y)
        let press = CGPoint(x: target.maxX - 24, y: target.midY + 3)
        func hover(_ t: Double) -> CGPoint {
            CGPoint(x: rest.x + 3 * sin(t * 1.7), y: rest.y + 4 * sin(t * 2.1 + 0.6))
        }
        // The curves of Hover's real pointer, wider: the way back follows from the way there.
        let there = PointerPath(from: hover(3.2), to: press, bow: 0.4)
        let back = PointerPath(from: press, to: hover(5.9), heading: there.heading, bow: 0.4)
        let idleTilt = { (t: Double) in 2.5 * sin(t * 1.3) }
        switch t {
        case ..<3.2:
            return Frame(tip: hover(t), size: Self.logo, tilt: idleTilt(t), spark: 0, press: press)
        case ..<4.2:
            let k = PointerPath.ease(t - 3.2)
            let size = Self.logo + (Self.pointer - Self.logo) * CGFloat(min(1, k * 1.6))
            return Frame(tip: there.point(k), size: size, tilt: idleTilt(3.2) * (1 - k), spark: 0, press: press)
        case ..<4.65:
            let k = (t - 4.2) / 0.45
            let size = Self.pointer * (1 - 0.14 * CGFloat(sin(min(1, k * 2) * .pi)))  // a press: down and back up
            return Frame(tip: press, size: size, tilt: 0, spark: k, press: press)
        case ..<5.9:
            let k = PointerPath.ease((t - 4.65) / 1.25)
            let size = Self.pointer + (Self.logo - Self.pointer) * CGFloat(k)
            return Frame(tip: back.point(k), size: size, tilt: idleTilt(5.9) * k, spark: 0, press: press)
        default:
            return Frame(tip: hover(t), size: Self.logo, tilt: idleTilt(t), spark: 0, press: press)
        }
    }
}

/// The glass look (`glassLook`): the octopus rests where the logo was, and watches its arrow of glass go to the button and back.
struct Welcomer: View {
    let home: CGRect
    let target: CGRect
    /// For snapshots: a fixed moment of the loop instead of the clock.
    var fixedTime: Double?
    @State private var greeter = Greeter()
    @State private var isRead = false
    /// The size of the arrow's image, and where its tip is in it.
    private static let arrow: CGFloat = 52, tip = UnitPoint(x: 0.18, y: 0.16)

    var body: some View {
        // The arrow floats beside the head.
        let rest = CGRect(x: home.maxX - 6, y: home.minY + 14, width: AgentCursor.logo, height: AgentCursor.logo)
        let path = AgentCursor(home: rest, target: target)
        TimelineView(.animation) { timeline in
            let now = fixedTime ?? timeline.date.timeIntervalSinceReferenceDate
            let f = path.frame(at: now.truncatingRemainder(dividingBy: AgentCursor.period))
            let gaze = SIMD2(Double(f.tip.x + 8 - home.midX), Double(home.midY - f.tip.y - 8)) / Double(home.width / 3.42)
            ZStack(alignment: .topLeading) {
                Spark(progress: f.spark).position(f.press)
                if isRead {
                    if let body = greeter.image(at: now, gaze: gaze) {
                        Image(decorative: body, scale: 2).resizable().frame(width: home.width, height: home.height).position(x: home.midX, y: home.midY)
                    }
                    if let arrow = greeter.arrow(at: now) {
                        Image(decorative: arrow, scale: 2).resizable().frame(width: Self.arrow, height: Self.arrow)
                            .scaleEffect(0.72 + 0.28 * (f.size - AgentCursor.pointer) / (AgentCursor.logo - AgentCursor.pointer), anchor: Self.tip)
                            .rotationEffect(.degrees(f.tilt), anchor: Self.tip)
                            .position(x: f.tip.x + Self.arrow * (0.5 - Self.tip.x), y: f.tip.y + Self.arrow * (0.5 - Self.tip.y))
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .task {
            await greeter.read(); isRead = true
        }
    }
}

/// Eight short strokes thrown out from a click, fading as they go.
struct Spark: View {
    @Environment(\.palette) private var p
    let progress: Double
    var body: some View {
        Canvas { ctx, size in
            guard progress > 0, progress < 1 else { return }
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let e = houseEase(progress)
            for i in 0..<8 {
                let a = Double(i) / 8 * 2 * .pi
                let r0 = 8 + 14 * e, r1 = r0 + 7 * (1 - e)
                var line = Path()
                line.move(to: CGPoint(x: c.x + cos(a) * r0, y: c.y + sin(a) * r0))
                line.addLine(to: CGPoint(x: c.x + cos(a) * r1, y: c.y + sin(a) * r1))
                ctx.stroke(line, with: .color(p.accent.opacity(1 - e)), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            }
        }
        .frame(width: 70, height: 70)
    }
}
