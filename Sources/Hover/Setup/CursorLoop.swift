import AppKit
import DiveKit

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

/// Where Hover's cursor is on the welcome page, at each moment of its loop: it rests as the logo, then visits the button.
struct CursorLoop {
    /// Where the logo rests, and the button it visits. `y` grows downwards.
    let home: CGRect, target: CGRect
    static let period = 7.5
    static let logo: CGFloat = 56, pointer: CGFloat = 30
    /// The mark's share of its square, and where the corner of its tip is in it, 0 to 1.
    static let share: CGFloat = 0.66
    static let tip: CGPoint = {
        let box = Mark(share).box
        return CGPoint(x: (1 - box.width) / 2, y: (1 - box.height) / 2)
    }()

    struct Frame { var tip: CGPoint; var size: CGFloat; var tilt: Double; var spark: Double; var press: CGPoint }

    func frame(at t: Double) -> Frame {
        // The tip's resting place: the logo's own tip inside its 56-pt box.
        let rest = CGPoint(x: home.minX + Self.logo * Self.tip.x, y: home.minY + Self.logo * Self.tip.y)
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
