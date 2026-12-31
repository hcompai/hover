import AppKit
import DiveKit
import simd

/// The glass look (`glassLook`): an octopus of gel. Its body comes from images (`Acts`), its eyes are drawn here, so that they
/// still follow the pointer and say what Hover is doing.
@MainActor final class Octopus {
    private var stage = OrbStage()
    private let acts = Acts()
    private var eyes = Eyes()
    /// Since the user was last heard.
    private var silence = Double.infinity
    /// How grey it is, and how red.
    private var grey: Float = 1, red: Float = 0
    private var voice: Float = 0

    init(onRead: @escaping () -> Void) {
        acts.onRead = onRead
        acts.read(.rest)
    }

    /// Its images cannot be read: the dots stay.
    var isMissing: Bool { acts.missing }
    /// Its arms are down, and its eyes look at the same place.
    var rests: Bool { !isMissing && stage.act == .rest && !eyes.moving }
    /// Its outline for the menu bar, eyes left clear, 16 points wide around the origin, y down. In the colour the context has.
    static func mark(_ c: CGContext) {
        let arms = CGMutablePath(), eyes = CGMutablePath()
        for side in [-1.0, 1.0] {
            // Two arms on each side, their tips curled up.
            for (root, low, tip, high) in [(3.6, 6.6, 7.4, 4.6), (1.4, 3.2, 3.9, 6.4)] {
                arms.move(to: CGPoint(x: side * root, y: 2.5))
                arms.addCurve(to: CGPoint(x: side * tip, y: high), control1: CGPoint(x: side * root, y: 8.6), control2: CGPoint(x: side * low, y: 9))
            }
        }
        c.setLineCap(.round); c.setLineWidth(2.1)
        c.addPath(arms); c.strokePath()
        c.fillEllipse(in: CGRect(x: -6, y: -8, width: 12, height: 12))
        c.setBlendMode(.clear)
        for x in [-2.05, 2.05] {
            eyes.move(to: CGPoint(x: x, y: -2.7)); eyes.addLine(to: CGPoint(x: x, y: -0.9))
        }
        c.addPath(eyes); c.strokePath()
        c.setBlendMode(.normal)
    }

    /// Counts the jumps in the images.
    var cuts: Int { stage.cuts }

    func tick(_ sphere: Sphere, hearing: Bool, _ dt: Double) {
        silence = hearing ? 0 : silence + dt
        let change = Motion.still ? 1 : Float(1 - exp(-dt / 0.16))
        grey += ((sphere.ink == .steel ? 1 : 0) - grey) * change
        red += ((sphere.ink == .red ? 1 : 0) - red) * change
        voice += (Float(sphere.state == .listening ? sphere.level : 0) - voice) * change
        let wanted: OrbAct =
            switch sphere.state {
            // The microphone can stay on all day: the headphones are for the voice.
            case .listening: silence < 2.5 ? .listen : .rest
            case .thinking, .planning, .searching, .reading, .working, .writing, .saving: .type
            case .asking: .ask
            case .done: .cheer
            case .failed: .slump
            case .waiting: sphere.ink == .paper ? .slump : sphere.ink == .steel ? .sleep : .rest
            }
        // The microphone is on: the user may speak.
        let next = sphere.state == .listening ? .listen : wanted
        if next != .rest { acts.read(next) }
        stage.tick(dt, wanted: wanted, still: Motion.still) { acts[$0] != nil }
        eyes.tick(sphere, keys: acts[stage.act]?.heads[stage.image].dropFirst(2).map(Double.init) ?? [], dt)
    }

    /// Nil until its images are read.
    func image() -> CGImage? {
        let side = OrbAct.side, number = stage.image
        guard let sheet = acts[stage.act] else { return nil }
        let corner = number / OrbAct.columns * side * sheet.columns + number % OrbAct.columns * side
        return Self.paint(
            sheet.pixels, columns: sheet.columns, corner: corner, side: side, head: sheet.heads[number], eyes: eyes, frame: .orb, grey: grey,
            red: red, light: 1 + 0.3 * voice)
    }

    /// How the images are framed, as `scripts/octopus.py` draws them: their side, the head's radius being 1, and how far the head is
    /// above their middle. In the orb, that middle is the one of the circle all the arms keep to.
    struct Frame {
        let across: Float, above: Float
        static let orb = Frame(across: 3.729, above: 0.45), welcome = Frame(across: 3.42, above: 0.36)
    }

    /// The body in a square of `side` pixels, and the eyes on it. `head`: how far up the head is, and how it leans.
    fileprivate static func paint(
        _ pixels: [UInt32], columns: Int, corner: Int, side: Int, head: [Float], eyes: Eyes, frame: Frame, grey: Float = 0, red: Float = 0,
        light: Float = 1
    ) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let unit = Float(side) / frame.across, above = frame.above * unit, middle = Float(side) / 2
        let lean = (cos: cos(head[1]), sin: sin(head[1])), plain = grey < 0.004 && red < 0.004 && light < 1.002
        let black = SIMD4<Float>(9, 2, 4, 255), white = SIMD4<Float>(repeating: 255)
        var bytes = Data(count: 4 * side * side)
        bytes.withUnsafeMutableBytes { raw in
            let out = raw.bindMemory(to: UInt32.self)
            for row in 0..<side {
                for column in 0..<side {
                    let pixel = pixels[corner + row * columns + column]
                    guard pixel != 0 else { continue }
                    // On the head: x to the right, y up.
                    let x = (Float(column) + 0.5 - middle) / unit, y = (middle - Float(row) - 0.5 - above) / unit - head[0]
                    let eye = eyes.cover(x * lean.cos - y * lean.sin, x * lean.sin + y * lean.cos, blur: 1 / unit)
                    if plain, eye.ink == 0 { out[row * side + column] = pixel; continue }
                    var c = SIMD4(Float(pixel & 255), Float(pixel >> 8 & 255), Float(pixel >> 16 & 255), Float(pixel >> 24))
                    if !plain {
                        let even = (c.x + c.y + c.z) / 3
                        c = simd_mix(c, SIMD4(even * 1.03, even, even, c.w), .init(repeating: grey))
                        // Violet turns red, white stays white.
                        c = simd_mix(c, SIMD4(c.y + 0.25 * (c.z - c.y), c.y, c.x, c.w), .init(repeating: red))
                        c = simd_min(SIMD4(c.x * light, c.y * light, c.z * light, c.w), .init(repeating: c.w))
                    }
                    c = simd_mix(c, simd_mix(black, white, .init(repeating: eye.shine)), .init(repeating: eye.ink)) + 0.5
                    out[row * side + column] = UInt32(c.x) | UInt32(c.y) << 8 | UInt32(c.z) << 16 | UInt32(c.w) << 24
                }
            }
        }
        guard let data = CGDataProvider(data: bytes as CFData) else { return nil }
        let order = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        return CGImage(
            width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4 * side, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: order), provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// The octopus at rest, larger, for the welcome page of setup. Its eyes follow what flies around it.
@MainActor final class Greeter {
    static let side = 264
    private static let columns = 9, count = 72
    private var body: Acts.Sheet?
    private var arrows: [CGImage] = []
    private var sphere = Sphere()
    private var eyes = Eyes()
    private var last: Double?

    /// Its images and the arrow of glass, read once.
    func read() async {
        guard body == nil else { return }
        let sheet = await Acts.sheet("welcome", heads: "rest", side: Self.side, columns: Self.columns, count: Self.count, every: 2)
        arrows = await Acts.images("pointer", count: 36, columns: 9, side: 120) ?? []
        body = sheet
    }

    func arrow(at time: Double) -> CGImage? { arrows.isEmpty ? nil : arrows[Int(time * 15) % arrows.count] }

    /// `gaze`: from the middle of its head, whose radius is 1, y up.
    func image(at time: Double, gaze: SIMD2<Double>) -> CGImage? {
        guard let body else { return nil }
        let dt = last.map { min(0.05, max(0, time - $0)) } ?? 1
        last = time
        sphere.ink = .iris; sphere.gaze = gaze
        sphere.tick(dt); eyes.tick(sphere, dt)
        let number = Motion.still ? 0 : Int(time * 30) % Self.count
        let corner = number / Self.columns * Self.side * body.columns + number % Self.columns * Self.side
        return Octopus.paint(body.pixels, columns: body.columns, corner: corner, side: Self.side, head: body.heads[number], eyes: eyes, frame: .welcome)
    }
}

/// The two eyes of the octopus. They glide, and close to change shape.
private struct Eyes {
    enum Shape { case round, happy, crossed, asleep }

    private var shape = Shape.round
    /// Where they look, and their size: 1 open.
    private var x: Float = 0, y: Float = 0, tall: Float = 1, wide: Float = 1
    private var closed: Float = 0
    /// They glide or blink, by something the eye can see.
    private(set) var moving = false

    /// `keys`: where the key it is about to hit is, and how much it looks there rather than where the state says. Empty when it does not type.
    mutating func tick(_ sphere: Sphere, keys: [Double] = [], _ dt: Double) {
        let still = Motion.still, t = sphere.time, age = sphere.age
        func every(_ seconds: Double, for long: Double) -> Bool { !still && t.truncatingRemainder(dividingBy: seconds) < long }
        func sweep(_ speed: Double) -> Double { still ? 0 : sin(t * speed) }
        /// Along a line, then back to its start.
        func line(_ speed: Double) -> Double { still ? 0 : min(1, (t * speed).truncatingRemainder(dividingBy: 1) * 1.25) * 2 - 1 }
        var look = SIMD2<Double>.zero, tall = 1.0, wide = 1.0, next = Shape.round, shut = false
        if let gaze = sphere.gaze {
            let far = simd_length(gaze)
            if far > 0.01 { look = gaze / far * min(1, far / 1.8) }
        }
        switch sphere.state {
        case .waiting:
            // Paused, it dozes. With the microphone off, it sleeps.
            switch sphere.ink {
            case .paper: look = [0, -0.35]; tall = 0.34; wide = 1.05
            case .steel: look = [0, -0.4]; next = .asleep
            default: shut = every(3.8, for: 0.13)
            }
        case .listening: tall = 1.12; wide = 1.08; shut = every(4.3, for: 0.13)
        case .thinking: look = [still || Int(t * 0.6) % 2 == 0 ? 0.7 : -0.7, 0.95]; tall = 0.8
        case .planning: look = [-0.7, 0.6]; tall = 0.8
        case .searching: look = [sweep(2.6), 0]; tall = 1.12; wide = 1.08
        case .reading: look = [0.8 * line(0.9), still ? 0 : 0.5 - 0.5 * Double(Int(t * 0.9) % 3)]; tall = 0.8
        case .working: tall = 0.85
        case .writing: look = [0.8 * line(1.1), -0.6]; tall = 0.8
        case .saving: look = .zero; tall = 0.12; wide = 1.15
        case .asking: look = [0, every(1.8, for: 0.25) ? 0.35 : 0]; tall = 1.15; wide = 1.1
        case .done: next = .happy; look = [0, still || age > 0.7 ? 0 : 0.6 * abs(sin(age * 9))]
        case .failed: next = .crossed; look = [still ? 0 : 0.5 * exp(-age * 5) * sin(age * 46), 0]
        }
        if keys.count == 3 {
            look = simd_mix(look, [keys[0], keys[1]], .init(repeating: keys[2]))
            tall += (0.8 - tall) * keys[2]; wide += (1 - wide) * keys[2]
        }
        let before = SIMD4(x, y, self.tall, closed)
        func near(_ now: inout Float, _ to: Double, _ time: Double) { now += (Float(to) - now) * (still ? 1 : Float(1 - exp(-dt / time))) }
        near(&x, look.x, 0.06); near(&y, look.y, 0.06); near(&self.tall, tall, 0.07); near(&self.wide, wide, 0.07)
        near(&closed, shut || next != shape ? 1 : 0, 0.028)
        if closed > 0.85, next != shape { shape = next }
        if still { closed = 0 }
        moving = simd_distance(before, SIMD4(x, y, self.tall, closed)) > 0.01
    }

    /// How much of the eyes covers this place of the ball, and how much they shine there. `blur`: the size of a pixel.
    func cover(_ px: Float, _ py: Float, blur: Float) -> (ink: Float, shine: Float) {
        guard abs(py) < 0.75 else { return (0, 0) }
        for side: Float in [-1, 1] {
            // On the ball: the eye turned away gets thinner.
            let cx = side * 0.382 + x * 0.17, cy = -0.04 + y * 0.2, flat = max(0.4, 1 - cx * cx).squareRoot()
            let u = (px - cx) / flat, v = py - cy
            guard abs(u) < 0.3, abs(v) < 0.4 else { continue }
            let far: Float
            switch shape {
            case .round:
                let a = 0.146 * wide, b = max(0.045, 0.236 * tall * (1 - closed)), k = hypot(u / a, v / b)
                // The distance to an ellipse, near enough at its edge.
                far = k < 0.001 ? -min(a, b) : k * (k - 1) / hypot(u / (a * a), v / (b * b))
            case .happy, .asleep:
                // An arc in short strokes: it flattens without getting thinner.
                let high = 0.15 * (1 - closed), p = SIMD2(abs(u), shape == .happy ? v + 0.07 : 0.07 - v)
                var near = Float.infinity, from = SIMD2<Float>(0, high)
                for step in 1...6 {
                    let a = Float(step) / 6 * .pi / 2, to = SIMD2(0.145 * sin(a), high * cos(a)), way = to - from
                    near = min(near, simd_distance(p, from + way * min(1, max(0, simd_dot(p - from, way) / simd_length_squared(way)))))
                    from = to
                }
                far = near - 0.055
            case .crossed:
                let k: Float = 0.12 * (1 - 0.8 * closed), p = SIMD2(abs(u), abs(v)), along = min(k, max(0, (p.x + p.y) / 2))
                far = simd_distance(p, SIMD2(along, along)) - 0.052
            }
            let ink = min(1, max(0, 0.5 - far / blur))
            guard ink > 0 else { continue }
            guard shape == .round, tall > 0.6, closed < 0.5 else { return (ink, 0) }
            // Two glints: a large one on their upper left, a small one across.
            func glint(_ x: Float, _ y: Float, _ size: Float) -> Float { min(1, max(0, 0.5 + (size - hypot(u - x, (v - y * tall) * 0.82)) / blur)) }
            return (ink, max(glint(-0.041, 0.104, 0.038), 0.5 * glint(0.044, -0.094, 0.018)))
        }
        return (0, 0)
    }
}
