import AppKit
import simd

/// One sphere of dots. A state never replaces the figure: it bends the same sphere, lights it, or pulls some dots forward to
/// draw a sign. Each dot hangs on its own spring, so everything overlaps and settles by itself.
struct Sphere {
    enum State: String, CaseIterable {
        case waiting, listening, thinking, planning, searching, reading, working, writing, saving, asking, done, failed

        /// Turns a second, in radians.
        fileprivate var spin: Double {
            switch self {
            case .waiting: 0.16
            case .listening: 0.22
            case .thinking: 0.75
            case .planning: 0.5
            case .searching: 0.45
            case .reading: 0.2
            case .working: 0.9
            case .writing: 0.3
            case .saving: 0.4
            case .done, .asking: 0.12
            case .failed: 0.08
            }
        }
    }
    enum Ink {
        case steel, iris, red, paper

        /// The colour of the dots at the back and in the shade, and of the lit ones in front.
        fileprivate var shades: (SIMD3<Double>, SIMD3<Double>) {
            switch self {
            case .steel: ([104, 104, 112] / 255, [222, 222, 228] / 255)
            case .iris: ([118, 52, 232] / 255, [232, 220, 253] / 255)
            case .red: ([206, 62, 74] / 255, [255, 186, 184] / 255)
            case .paper: ([150, 150, 156] / 255, [255, 255, 255] / 255)
            }
        }
    }

    struct Dot {
        /// On a sphere of radius 1: x to the right, y up, z towards the user.
        var at: SIMD3<Double>
        var speed = SIMD3<Double>()
        var light = 0.3
        var size = 1.0
        /// Its place in the sign: x, y and how far along the stroke.
        var sign: SIMD3<Double>?
        let pull: Double
    }
    private struct Aim { var at: SIMD3<Double>; var light: Double; var size: Double }

    static let count = 40
    /// The radius of a dot in front, the sphere's being 1.
    static let dot = 0.125
    private static let golden = Double.pi * (3 - 5.0.squareRoot())
    private static let tilt = (cos: cos(0.38), sin: sin(0.38))

    private(set) var dots: [Dot] = []
    private(set) var state = State.waiting
    var ink = Ink.steel
    private(set) var dark = Ink.steel.shades.0, lit = Ink.steel.shades.1
    /// The voice, 0…1.
    var level = 0.0
    /// The user's pointer, in the units of the dots. The dots lean to it.
    var pointer: SIMD2<Double>?
    /// What the eyes of the octopus look at: the pointer, whoever has it.
    var gaze: SIMD2<Double>?
    private var felt = SIMD2<Double>()
    private var touch = 0.0
    private(set) var time = Double.random(in: 0...9)
    /// Since the state began.
    private(set) var age = 0.0
    private var turn = 0.0, spin = State.waiting.spin

    init() {
        dots = (0..<Self.count).map { i in
            let pull = 2 * .pi / (0.26 + 0.2 * Double((i * 7) % 13) / 13)
            return Dot(at: .zero, pull: pull * pull)
        }
        for i in dots.indices {
            let aim = aim(i)
            dots[i].at = aim.at; dots[i].light = aim.light
        }
    }

    /// Where the pointer pulls, once it is felt.
    var lean: SIMD2<Double>? { touch > 0.3 ? felt : nil }

    /// It has settled: under Reduce Motion, another frame would show nothing new.
    var isCalm: Bool { age > 1 && touch < 0.004 && pointer == nil }

    mutating func show(_ next: State) {
        guard next != state else { return }
        state = next
        age = 0
        for i in dots.indices { dots[i].sign = nil }
        // The dots already closest to the sign make it.
        var free = Set(dots.indices)
        for point in Self.signs[next] ?? [] {
            func distance(_ i: Int) -> Double { hypot(dots[i].at.x - point.x, dots[i].at.y - point.y) - dots[i].at.z * 0.35 }
            guard let best = free.min(by: { distance($0) < distance($1) }) else { break }
            free.remove(best)
            dots[best].sign = point
        }
    }

    /// Pushes the dots outwards: a click, a drop that comes home.
    mutating func kick(_ strength: Double) {
        guard !Motion.still else { return }
        for i in dots.indices { dots[i].speed += SIMD3(dots[i].at.x, dots[i].at.y, 0) * strength }
    }

    /// The body moved: the dots lag behind it, the near ones the most.
    mutating func slosh(_ dx: Double, _ dy: Double) {
        guard !Motion.still, dx != 0 || dy != 0 else { return }
        for i in dots.indices { dots[i].speed -= SIMD3(dx, dy, 0) * (0.55 + 0.45 * dots[i].at.z) }
    }

    mutating func tick(_ dt: Double) {
        let still = Motion.still
        time += still ? 0 : dt
        age += dt
        spin += (state.spin - spin) * (1 - exp(-dt / 0.35))
        turn += still ? 0 : spin * dt
        feel(dt)
        let (darkest, lightest) = ink.shades, change = 1 - exp(-dt / 0.16)
        dark += (darkest - dark) * change
        lit += (lightest - lit) * change
        let turns = max(1, Int((dt * 140).rounded(.up))), h = dt / Double(turns), glow = 1 - exp(-dt / 0.06)
        for i in dots.indices {
            var aim = aim(i)
            if touch > 0.004 {
                let d = felt - SIMD2(aim.at.x, aim.at.y)
                let close = exp(-simd_length_squared(d) / 0.42) * touch * (0.4 + 0.3 * (aim.at.z + 1))
                aim.at += SIMD3(d.x, d.y, 0) * 0.34 * close
                aim.light = min(1, aim.light + 0.4 * close); aim.size += 0.35 * close
            }
            if still {
                dots[i].at = aim.at
            } else {
                let pull = dots[i].pull, friction = 1.36 * pull.squareRoot()
                for _ in 0..<turns {
                    dots[i].speed += (pull * (aim.at - dots[i].at) - friction * dots[i].speed) * h
                    dots[i].at += dots[i].speed * h
                }
            }
            dots[i].light += (aim.light - dots[i].light) * glow
            dots[i].size += (aim.size - dots[i].size) * glow
        }
    }

    /// They notice the pointer with a little delay, and let go of it slowly.
    private mutating func feel(_ dt: Double) {
        let near = pointer.flatMap { simd_length($0) < 1.25 ? $0 : nil }
        if let near { felt += (near - felt) * (touch < 0.01 ? 1 : 1 - exp(-dt / 0.05)) }
        touch += ((near == nil ? 0 : 1) - touch) * (1 - exp(-dt / (near == nil ? 0.25 : 0.12)))
    }

    /// Where a dot wants to be now.
    private func aim(_ i: Int) -> Aim {
        let t = time
        var height = 1 - 2 * (Double(i) + 0.5) / Double(Self.count), turn = turn, light = 0.0, size = 1.0, reach = 0.85
        switch state {
        case .planning:
            // The cloud settles into rows, then lets go.
            let k = Self.ramp(sin(t * 1.5), -0.35, 0.5)
            height += ((((height + 1) * 2).rounded(.down) + 0.5) / 2 - 1 - height) * k
            light += 0.22 * k
        case .thinking: turn += 0.55 * sin(t * 0.9) * height
        case .saving: height += ((((height + 1) * 2).rounded(.down) + 0.5) / 2 - 1 - height) * 0.75
        default: break
        }
        let wide = max(0, 1 - height * height).squareRoot(), angle = Double(i) * Self.golden + turn
        let x = cos(angle) * wide, depth = sin(angle) * wide
        var y = height * Self.tilt.cos - depth * Self.tilt.sin
        let z = height * Self.tilt.sin + depth * Self.tilt.cos
        let near = 0.5 + 0.5 * z
        /// A crest of light passes over the dot.
        func crest(_ k: Double, reach out: Double, light glow: Double, size swell: Double) {
            reach += out * k; light += glow * k; size += swell * k
        }
        func bell(_ d: Double, _ width: Double) -> Double { exp(-(d / width) * (d / width)) }
        switch state {
        case .waiting:
            let breath = sin(t * 1.5)
            reach = 0.8 + 0.03 * breath + 0.025 * sin(t * 0.9 + x * 2.2 + y * 1.7)
            light += 0.22 + 0.05 * breath + 0.2 * near * near
        case .listening:
            let voice = 0.22 + 0.78 * level, wave = sin(t * 6.2 - acos(min(1, max(-1, z))) * 3.4)
            reach = 0.78 + 0.11 * voice * wave + 0.05 * voice
            light += 0.26 + 0.2 * near
            crest(voice * max(0, wave), reach: 0, light: 0.55, size: 0.4)
        case .thinking:
            let side = max(0, x * cos(t * 1.3) * 0.75 + y * sin(t * 1.3) * 0.6 + z * 0.55)
            reach = 0.84; light += 0.16 + 0.18 * near
            crest(side * side * side, reach: 0.05, light: 0.85, size: 0.45)
        case .planning: light += 0.2 + 0.3 * near
        case .searching:
            let k = bell(y - 0.85 * sin(t * 2.1), 0.2)
            reach = 0.84 + 0.06 * k; light += 0.16 + 0.14 * near + 0.8 * k * (0.35 + 0.65 * near); size += 0.5 * k
        case .reading:
            let behind = (t * 19).truncatingRemainder(dividingBy: Double(Self.count) * 1.35) - Double(i)
            light += 0.2 + 0.16 * near
            crest(behind > 0 ? exp(-behind / 2.7) : 0, reach: 0, light: 0.75, size: 0.5)
        case .working:
            var k = 0.0
            for j in 0..<3 {
                let b = t * (2.5 - Double(j) * 0.35) * (j == 1 ? -1 : 1) + Double(j) * 2.1, lean = Double(j) * 1.05
                k += exp((x * cos(b) * cos(lean) + y * cos(b) * sin(lean) + z * sin(b) - 1) * 7)
            }
            reach = 0.83; light += 0.16 + 0.18 * near
            crest(min(1, k), reach: 0.07, light: 0.75, size: 0.5)
        case .writing:
            y = y * 0.5 + 0.2 * sin(x * 3.2 - t * 4)
            reach = 0.92; light += 0.2 + 0.2 * near
            crest(bell(x - sin(t * 2.3) * 0.8, 0.2), reach: 0, light: 0.65, size: 0.45)
        case .saving:
            let filled = (t * 0.55).truncatingRemainder(dividingBy: 1.35), level = (y + 1) / 2
            reach = 0.84; light += 0.16 + 0.16 * near + (level < filled ? 0.3 : 0)
            crest(bell(level - filled, 0.12), reach: 0, light: 0.5, size: 0.3)
        case .done, .failed, .asking:
            if let sign = dots.isEmpty ? nil : dots[i].sign { return self.sign(sign) }
            // The sphere dims behind its sign.
            let out = hypot(x, y), wave = state == .done ? bell(out - age * 2.2, 0.22) : 0
            reach = 0.88 + 0.05 * wave
            light += (0.1 + 0.1 * near) * (z > 0.2 && out < 0.5 ? 0.3 : 1) + 0.7 * wave
            size = z > 0 && out < 0.62 ? 0.35 : 0.7
        }
        return Aim(at: SIMD3(x * reach, y * reach, z), light: min(1, max(0, light)), size: size)
    }

    /// The sign is drawn from one end of its stroke to the other.
    private func sign(_ p: SIMD3<Double>) -> Aim {
        let breath = state == .asking ? 0.5 + 0.5 * sin(age * 2.6) : 1
        let drawn = Self.ramp(age * (state == .asking ? 3 : 2.6), p.z - 0.1, p.z + 0.45)
        let shake = state == .failed && !Motion.still ? 0.07 * exp(-age * 5) * sin(age * 46) : 0
        return Aim(
            at: SIMD3(p.x + shake, p.y, 0.9), light: 0.45 + 0.55 * drawn * (0.75 + 0.25 * breath),
            size: 0.92 + 0.3 * drawn * (1 - Self.ramp(age, 0.5, 0.9)))
    }

    private static func ramp(_ x: Double, _ a: Double, _ b: Double) -> Double {
        let k = min(1, max(0, (x - a) / (b - a)))
        return k * k * (3 - 2 * k)
    }

    // MARK: signs

    private static let signs: [State: [SIMD3<Double>]] = [.done: tick, .failed: cross, .asking: mark]
    private static let tick = stroke([[-0.46, 0.02], [-0.14, -0.3], [0.48, 0.38]], 7)
    private static let cross: [SIMD3<Double>] = {
        let ways: [SIMD2<Double>] = [[1, 1], [1, -1], [-1, 1], [-1, -1]]
        return [.zero] + [0.185, 0.37].flatMap { k in ways.map { SIMD3($0.x * k, $0.y * k, k / 0.37) } }
    }()
    private static let mark: [SIMD3<Double>] = stroke(hook + [[0, -0.14]], 7) + [[0, -0.52, 1]]
    private static let hook: [SIMD2<Double>] = (0..<13).map { i in
        let a = Double.pi * 0.95 - Double(i) / 12 * Double.pi * 1.32
        return [cos(a) * 0.31, 0.316 + sin(a) * 0.31]
    }

    /// Points evenly spread along a line, from one end to the other.
    private static func stroke(_ path: [SIMD2<Double>], _ count: Int) -> [SIMD3<Double>] {
        let legs = zip(path, path.dropFirst()).map { simd_distance($0, $1) }, whole = legs.reduce(0, +)
        return (0..<count).map { m in
            let share = Double(m) / Double(count - 1)
            var left = share * whole, leg = 0
            while leg < legs.count - 1, left > legs[leg] { left -= legs[leg]; leg += 1 }
            let p = path[leg] + (path[leg + 1] - path[leg]) * (left / legs[leg])
            return SIMD3(p.x, p.y, share)
        }
    }
}

/// The sphere on screen, with room for the dots that fly past its edge.
final class SphereView: NSView {
    var sphere = Sphere()
    /// An octopus of glass instead of the dots.
    var glass = false {
        didSet {
            guard glass != oldValue else { return }
            octopus = glass ? Octopus { [weak self] in self?.tick(0) } : nil
            tick(0)
        }
    }
    private var octopus: Octopus?
    /// The user is speaking.
    var hearing = false
    /// The image before a jump, on its way out.
    private let ghost = CALayer()
    private var cuts = 0
    private let radius: CGFloat

    /// `size`: the sphere's own, in the middle of a view that may be larger.
    init(size: CGFloat) {
        radius = size / 2
        super.init(frame: .zero)
        wantsLayer = true
        ghost.opacity = 0
        layer?.addSublayer(ghost)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func tick(_ dt: CGFloat) {
        sphere.tick(Double(dt))
        let scale = window?.backingScaleFactor ?? 2
        octopus?.tick(sphere, hearing: hearing, Double(dt))
        let painted = octopus.map { $0.isMissing ? image(scale: scale) : $0.image() } ?? image(scale: scale)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        ghost.opacity = max(0, ghost.opacity - Float(dt) / 0.2)
        if let octopus, octopus.cuts != cuts {
            cuts = octopus.cuts
            ghost.frame = bounds
            ghost.contents = layer?.contents
            ghost.opacity = 1
        }
        layer?.contents = painted
        CATransaction.commit()
    }

    /// The dots, painted pixel by pixel from back to front: it runs all day, and a path for each dot costs far more.
    private func image(scale: CGFloat) -> CGImage? {
        let side = Int(bounds.width * scale), radius = Double(radius * scale), middle = Double(side) / 2
        guard side > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let dot = Sphere.dot * radius
        // Blue, green, red, already multiplied by the opacity: the order the display takes without converting.
        var pixels = [SIMD4<Float>](repeating: .zero, count: side * side)
        for d in sphere.dots.sorted(by: { $0.at.z < $1.at.z }) {
            let near = min(1, max(0, 0.5 + 0.5 * d.at.z))
            let shade = min(1, max(0, 0.42 + 0.3 * (d.at.x + d.at.y) + 0.45 * (d.light - 0.4)))
            let color = sphere.dark + (sphere.lit - sphere.dark) * shade
            let ink = SIMD4<Float>(Float(color.z), Float(color.y), Float(color.x), 1)
            let alpha = Float(min(1, max(0, 0.12 + 0.6 * near * near.squareRoot() + 0.75 * d.light * (0.2 + 0.8 * near))))
            let r = max(0.1, dot * (0.25 + 0.85 * near) * d.size)
            let x = middle + d.at.x * radius, y = middle - d.at.y * radius
            let left = max(0, Int(x - r - 1)), right = min(side - 1, Int(x + r + 1))
            let top = max(0, Int(y - r - 1)), bottom = min(side - 1, Int(y + r + 1))
            guard left <= right, top <= bottom else { continue }
            for row in top...bottom {
                for column in left...right {
                    let dx = Double(column) + 0.5 - x, dy = Double(row) + 0.5 - y
                    let covered = Float(min(1, max(0, r + 0.5 - (dx * dx + dy * dy).squareRoot())))
                    // A dot hides the ones behind it, even where it lets the glass through.
                    if covered > 0 { pixels[row * side + column] = pixels[row * side + column] * (1 - covered) + ink * (alpha * covered) }
                }
            }
        }
        return Self.image(pixels, side: side, space: space)
    }

    private static func image(_ pixels: [SIMD4<Float>], side: Int, space: CGColorSpace) -> CGImage? {
        var bytes = Data(count: 4 * side * side)
        bytes.withUnsafeMutableBytes { raw in
            let out = raw.bindMemory(to: UInt32.self)
            for (i, p) in pixels.enumerated() where p.w > 0 {
                let v = p * 255 + 0.5
                out[i] = UInt32(v.x) | UInt32(v.y) << 8 | UInt32(v.z) << 16 | UInt32(v.w) << 24
            }
        }
        guard let data = CGDataProvider(data: bytes as CFData) else { return nil }
        let order = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        return CGImage(
            width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4 * side, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: order), provider: data, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
