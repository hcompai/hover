import DiveKit
import SwiftUI

// Motion for the setup window, ported with restraint from component libraries the team likes:
// Magic UI's Dot Pattern and Border Beam, React Bits' Click Spark, Magic UI's Blur Fade.
// Transforms and opacity only, the house ease, and one moving thing per screen.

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
    private static let logo = CursorLoop.logo

    var body: some View {
        TimelineView(.animation) { timeline in
            let t = fixedTime ?? timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: CursorLoop.period)
            let f = CursorLoop(home: home, target: target).frame(at: t)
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
