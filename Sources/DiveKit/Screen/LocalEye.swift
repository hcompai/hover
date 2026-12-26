import CoreGraphics
import CoreVideo
import Foundation
import ImageIO

/// Follows on this Mac, many times a second, the things Holo pointed at and named on one screenshot.
///
/// Holo finds a small thing on a screenshot without fail, but takes a second to look. So it looks once and names; from then on
/// this eye turns pixels into places and speeds, and no model is asked. It knows colours and shapes, not what they are.
final class LocalEye {
    struct Name: Equatable {
        let name: String
        /// Where Holo pointed, from 0 to 100 across and down the zone.
        let x: Double, y: Double
    }

    /// One thing now. Places and sizes from 0 to 100 of the zone, speeds per second.
    struct Thing: Equatable {
        var x, y, w, h: Double
        var vx = 0.0, vy = 0.0
    }

    struct Look {
        var time: TimeInterval
        var things: [String: Thing] = [:]
        /// All that looks like it, itself included, the nearest first.
        var alike: [String: [Thing]] = [:]
        var columns = 0, rows = 0
        /// `rows` strings of `columns` characters: “.” is empty.
        var taken: [String] = []
    }

    private var followed: [Followed]
    private var colours = Colours()
    private var empty: Set<UInt8> = []

    fileprivate struct Followed {
        let name: String
        var colour: UInt8
        /// Its size when Holo saw it.
        var w: Double, h: Double
        var at: (x: Double, y: Double)
        /// Where Holo pointed.
        let start: (x: Double, y: Double)
        var history: [(t: TimeInterval, x: Double, y: Double)] = []
        var seen: TimeInterval = -.infinity
    }

    /// `shown`: the zone on the screenshot Holo pointed at. `now`: the zone at this moment.
    init?(shown: Pixels, now: Pixels, names: [Name]) {
        followed = []
        colours.learn(now)
        // A JPEG washes out the colour of small things: they are brought back to those of the live picture.
        let seen = colours.index(shown, near: 120)
        var share: [UInt8: Int] = [:]
        for c in seen { share[c, default: 0] += 1 }
        guard let main = share.max(by: { $0.value < $1.value })?.key else { return nil }
        // A checked or striped ground has several colours. One that Holo named is a thing, however large.
        empty = [main]
        let total = seen.count
        let raw = Self.shapes(seen, shown.width, shown.height, empty: empty)
        var named: [(Name, Shape)] = []
        for name in names {
            guard let shape = Self.pointed(name, seen, raw, shown.width, shown.height) else { continue }
            named.append((name, shape))
        }
        for (colour, count) in share where Double(count) > 0.15 * Double(total) && !named.contains(where: { $0.1.colour == colour }) { empty.insert(colour) }
        guard !named.isEmpty else { return nil }
        for (name, shape) in named {
            let one = Followed(
                name: name.name, colour: shape.colour, w: shape.w / Double(shown.width) * 100, h: shape.h / Double(shown.height) * 100, at: (name.x, name.y),
                start: (name.x, name.y))
            followed.append(one)
        }
    }

    var names: [String] { followed.map(\.name) }

    /// For Holo, when nothing is where it pointed: told only that, it pointed at the same place thirty times. `zone`: where
    /// `shown` is on the screen, from 0 to 1000.
    static func missed(_ names: [String], _ shown: Pixels, zone: CGRect) -> String {
        var colours = Colours()
        colours.learn(shown)
        let cells = colours.index(shown), total = Double(cells.count)
        var share: [UInt8: Int] = [:]
        for c in cells { share[c, default: 0] += 1 }
        let empty = Set(share.filter { Double($0.value) > 0.15 * total }.map(\.key))
        var seen: [String: Int] = [:]
        let found = shapes(cells, shown.width, shown.height, empty: empty).filter { Double($0.area) > 0.0002 * total && Double($0.area) < 0.15 * total }
            .sorted { $0.area > $1.area }.compactMap { shape -> String? in
                let colour = colours.name(shape.colour)
                seen[colour, default: 0] += 1
                guard seen[colour]! <= 3 else { return nil }  // many parts of one thing
                let x = zone.minX + shape.x / Double(shown.width) * zone.width, y = zone.minY + shape.y / Double(shown.height) * zone.height
                return "\(colour) at \(Int(x)),\(Int(y))"
            }.prefix(9)
        return "Nothing stands out where you pointed for \(names.joined(separator: ", "))."
            + (found.isEmpty
                ? " Point at its middle."
                : " What stands out in the zone, x,y from 0 to 1000 of the screen: \(found.joined(separator: "; ")). Point at these places.")
    }

    /// To start over in the same place: where the things are is to be found again.
    func forget() {
        for i in followed.indices {
            followed[i].history = []
            followed[i].seen = -.infinity
            followed[i].at = followed[i].start
        }
    }

    func look(_ pixels: Pixels, at time: TimeInterval) -> Look {
        let cells = colours.index(pixels), w = pixels.width, h = pixels.height
        var look = Look(time: time)
        let shapes = Self.shapes(cells, w, h, empty: empty)
        // A fine mesh tells the empty places.
        (look.columns, look.rows) = (Self.mesh, Self.mesh)
        look.taken = (0..<Self.mesh).map { r in
            String(
                (0..<Self.mesh).map { c -> Character in
                    let x = (c * 2 + 1) * w / (Self.mesh * 2), y = (r * 2 + 1) * h / (Self.mesh * 2)
                    return empty.contains(cells[y * w + x]) ? "." : "x"
                })
        }
        follow(shapes, w, h, time, &look)
        return look
    }
    static let mesh = 40

    // MARK: following

    /// A thing is lost from sight for a moment when another one touches it.
    private static let patience = 0.15

    private func follow(_ shapes: [Shape], _ w: Int, _ h: Int, _ time: TimeInterval, _ look: inout Look) {
        let all = shapes.map {
            (
                colour: $0.colour,
                thing: Thing(x: $0.x / Double(w) * 100, y: $0.y / Double(h) * 100, w: $0.w / Double(w) * 100, h: $0.h / Double(h) * 100)
            )
        }
        // The closest pairs first: one shape is one thing, so the one that is steered is not taken for the obstacle of its colour beside it.
        var pairs: [(name: Int, shape: Int, far: Double)] = []
        for (n, one) in followed.enumerated() {
            let expected = one.expected(at: time)
            for (i, shape) in all.enumerated() where shape.colour == one.colour {
                let size = one.size(of: shape.thing)
                guard size > 0.3, size < 3.2 else { continue }
                pairs.append((n, i, hypot(shape.thing.x - expected.x, shape.thing.y - expected.y) + 12 * abs(log(size))))
            }
        }
        var found: [Int: Int] = [:], taken: Set<Int> = []
        for pair in pairs.sorted(by: { $0.far < $1.far }) where found[pair.name] == nil && !taken.contains(pair.shape) {
            found[pair.name] = pair.shape
            taken.insert(pair.shape)
        }
        for n in followed.indices {
            let speed = followed[n].speed
            guard let shape = found[n] else {
                // Lost for a moment when another thing touches it.
                if time - followed[n].seen < Self.patience, let last = followed[n].history.last {
                    look.things[followed[n].name] = Thing(x: last.x, y: last.y, w: followed[n].w, h: followed[n].h, vx: speed.x, vy: speed.y)
                }
                continue
            }
            var thing = all[shape].thing
            let expected = followed[n].expected(at: time), gone = time - followed[n].seen
            // Far from where it was: another one of its kind, whose speed is not known yet.
            if hypot(thing.x - expected.x, thing.y - expected.y) > max(15, hypot(speed.x, speed.y) * min(1, max(gone, 0.05)) * 2) {
                followed[n].history.removeAll()
            }
            followed[n].saw(thing, time)
            (thing.vx, thing.vy) = followed[n].speed
            look.things[followed[n].name] = thing
            let one = followed[n]
            let others = all.indices.filter { all[$0].colour == one.colour && !taken.contains($0) && (0.2...8).contains(one.size(of: all[$0].thing)) }
            func far(_ other: Thing) -> Double { hypot(other.x - thing.x, other.y - thing.y) }
            let near: [Thing] = others.map { all[$0].thing }.sorted { far($0) < far($1) }
            var alike: [Thing] = [thing]
            for var other in near {
                // Those of one kind mostly go together.
                (other.vx, other.vy) = (thing.vx, thing.vy)
                alike.append(other)
            }
            look.alike[one.name] = alike
        }
    }

}

extension LocalEye.Followed {
    fileprivate mutating func saw(_ thing: LocalEye.Thing, _ time: TimeInterval) {
        at = (thing.x, thing.y)
        seen = time
        history.append((time, thing.x, thing.y))
        history.removeAll { time - $0.t > 0.2 }
    }
    fileprivate func expected(at time: TimeInterval) -> (x: Double, y: Double) {
        let gone = history.last.map { min(0.3, time - $0.t) } ?? 0, speed = speed
        return (at.x + speed.x * gone, at.y + speed.y * gone)
    }
    fileprivate func size(of thing: LocalEye.Thing) -> Double { (thing.w * thing.h) / max(0.01, w * h) }
    /// Over the last fifth of a second: one picture to the next is too short for a slow thing on small pixels.
    fileprivate var speed: (x: Double, y: Double) {
        guard let first = history.first, let last = history.last, last.t - first.t > 0.02 else { return (0, 0) }
        return ((last.x - first.x) / (last.t - first.t), (last.y - first.y) / (last.t - first.t))
    }
}

// MARK: colours

/// The few colours of a drawn scene, with the shades of a compressed or smoothed picture brought back to them.
private struct Colours {
    private var known: [(r: Int, g: Int, b: Int)] = []
    /// For each colour on 5 bits a channel, its place in `known`, or 255.
    private var place = [UInt8](repeating: 255, count: 1 << 15)

    private static func bin(_ p: UInt32) -> Int {
        let r: UInt32 = (p >> 9) & 0x7C00, g: UInt32 = (p >> 6) & 0x3E0, b: UInt32 = (p >> 3) & 0x1F
        return Int(r | g | b)
    }

    /// The colours that fill the most come first, so that an edge between two of them joins one of the two.
    mutating func learn(_ pixels: Pixels) {
        var count = [Int32](repeating: 0, count: 1 << 15)
        for p in pixels.rgb { count[Self.bin(p)] += 1 }
        for bin in count.indices.filter({ count[$0] > 0 }).sorted(by: { count[$0] > count[$1] }) { _ = index(bin, near: count[bin] > 12 ? 40 : 100) }
    }

    private mutating func index(_ bin: Int, near: Int) -> UInt8 {
        if place[bin] != 255 { return place[bin] }
        let r = (bin >> 10) * 8 + 4, g = (bin >> 5 & 31) * 8 + 4, b = (bin & 31) * 8 + 4
        var best = 0, distance = Int.max
        for (i, c) in known.enumerated() {
            let d = (c.r - r) * (c.r - r) + (c.g - g) * (c.g - g) + (c.b - b) * (c.b - b)
            if d < distance { (best, distance) = (i, d) }
        }
        if distance > near * near, known.count < 40 {
            known.append((r, g, b))
            best = known.count - 1
        }
        place[bin] = UInt8(best)
        return UInt8(best)
    }

    /// Its common name.
    func name(_ colour: UInt8) -> String {
        let c = known[Int(colour)], high = max(c.r, c.g, c.b), low = min(c.r, c.g, c.b), spread = Double(high - low)
        if spread < 0.18 * Double(max(high, 60)) { return high < 60 ? "black" : high > 215 ? "white" : "grey" }
        let hue: Double =
            high == c.r
            ? 60 * Double(c.g - c.b) / spread : high == c.g ? 120 + 60 * Double(c.b - c.r) / spread : 240 + 60 * Double(c.r - c.g) / spread
        switch hue < 0 ? hue + 360 : hue {
        case ..<18, 340...: return "red"
        case ..<43: return high < 150 ? "brown" : "orange"
        case ..<68: return "yellow"
        case ..<165: return "green"
        case ..<195: return "cyan"
        case ..<255: return "blue"
        case ..<290: return "purple"
        default: return "pink"
        }
    }

    mutating func index(_ pixels: Pixels, near: Int = 60) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: pixels.rgb.count), last: UInt32 = .max, same: UInt8 = 0
        pixels.rgb.withUnsafeBufferPointer { rgb in
            out.withUnsafeMutableBufferPointer { out in
                var i = 0
                while i < rgb.count {
                    let p = rgb[i]
                    if p != last {  // most pixels are as the one before
                        let bin = Self.bin(p), at = place[bin]
                        (last, same) = (p, at != 255 ? at : index(bin, near: near))
                    }
                    out[i] = same
                    i &+= 1
                }
            }
        }
        return out
    }
}

// MARK: shapes

/// Pixels of one colour that touch, in pixels of the zone. x and y are the middle.
struct Shape: Equatable {
    var colour: UInt8
    var x, y, w, h: Double
    var area: Int
}

extension LocalEye {
    /// Every shape that is not the ground, lines aside: a border or a floor would join all that stands on it.
    fileprivate static func shapes(_ cells: [UInt8], _ w: Int, _ h: Int, empty: Set<UInt8>) -> [Shape] {
        var ground = [Bool](repeating: false, count: 256)
        for c in empty { ground[Int(c)] = true }
        var free = cells.map { ground[Int($0)] }
        clearLines(cells, w, h, &free)
        var found: [Shape] = [], stack: [Int] = []
        for start in 0..<(w * h) where !free[start] {
            let colour = cells[start]
            var left = w, right = 0, top = h, bottom = 0, area = 0
            free[start] = true
            stack.append(start)
            while let i = stack.popLast() {
                let x = i % w, y = i / w
                left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y); area += 1
                if x > 0, !free[i - 1], cells[i - 1] == colour { free[i - 1] = true; stack.append(i - 1) }
                if x < w - 1, !free[i + 1], cells[i + 1] == colour { free[i + 1] = true; stack.append(i + 1) }
                if y > 0, !free[i - w], cells[i - w] == colour { free[i - w] = true; stack.append(i - w) }
                if y < h - 1, !free[i + w], cells[i + w] == colour { free[i + w] = true; stack.append(i + w) }
            }
            guard area >= 4 else { continue }
            found.append(
                Shape(
                    colour: colour, x: Double(left + right + 1) / 2, y: Double(top + bottom + 1) / 2, w: Double(right - left + 1),
                    h: Double(bottom - top + 1), area: area))
        }
        return found
    }

    /// A line: longer than 40% of the zone, at most 4 pixels thick.
    private static func clearLines(_ cells: [UInt8], _ w: Int, _ h: Int, _ free: inout [Bool]) {
        func clear(_ along: Int, _ across: Int, _ at: (Int, Int) -> Int) {
            var long = [Bool](repeating: false, count: cells.count)
            for j in 0..<across {
                var from = 0
                while from < along {
                    var to = from + 1
                    while to < along, cells[at(to, j)] == cells[at(from, j)] { to += 1 }
                    if to - from > along * 2 / 5, !free[at(from, j)] { for i in from..<to { long[at(i, j)] = true } }
                    from = to
                }
            }
            for i in 0..<along {
                var from = 0
                while from < across {
                    guard long[at(i, from)] else { from += 1; continue }
                    var to = from + 1
                    while to < across, long[at(i, to)] { to += 1 }
                    if to - from <= 4 { for j in from..<to { free[at(i, j)] = true } }
                    from = to
                }
            }
        }
        clear(w, h) { $1 * w + $0 }
        clear(h, w) { $0 * w + $1 }
    }

    /// The shape under the point, else the nearest one within 6% of the zone. Around it, the colour that fills the most wins: an eye on
    /// a head, or the smoothed edge of a small square, is under the point too.
    fileprivate static func pointed(_ name: Name, _ cells: [UInt8], _ shapes: [Shape], _ w: Int, _ h: Int) -> Shape? {
        let x = name.x / 100 * Double(w), y = name.y / 100 * Double(h)
        func far(_ s: Shape) -> Double { hypot(max(0, abs(s.x - x) - s.w / 2), max(0, abs(s.y - y) - s.h / 2)) }
        let near = shapes.filter { far($0) <= Double(max(w, h)) * 0.06 && $0.area >= 6 }
        let colours = Set(near.map(\.colour))
        var count: [UInt8: Int] = [:]
        for radius in [3, 6, 14] {
            for j in max(0, Int(y) - radius)..<max(0, min(h, Int(y) + radius + 1)) {
                for i in max(0, Int(x) - radius)..<max(0, min(w, Int(x) + radius + 1)) where colours.contains(cells[j * w + i]) {
                    count[cells[j * w + i], default: 0] += 1
                }
            }
            if !count.isEmpty { break }
        }
        let colour = count.max { $0.value < $1.value }?.key
        return near.filter { $0.colour == colour }.min { a, b in far(a) == far(b) ? a.area > b.area : far(a) < far(b) }
    }
}
