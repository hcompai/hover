import Foundation

/// What the octopus does with its arms (`glassLook`). Each is a sheet of images drawn by `scripts/octopus.py`: `Resources/Acts`, named as here.
public enum OrbAct: String, CaseIterable, Sendable {
    /// Curled up under it. The others start from here and come back to it.
    case rest
    /// Two arms hold headphones, four press keys, one is up to ask, two are up for joy, all lie flat, all are tucked in.
    case listen, type, ask, cheer, slump, sleep

    /// The images of a sheet: it comes in, goes round, and leaves. `rest` only goes round.
    public static let rate = 60.0, enters = 30, loops = 144, leaves = 24
    public var count: Int { self == .rest ? Self.loops : Self.enters + Self.loops + Self.leaves }
    /// How the images lie in the sheet, along the lines from the top.
    public static let columns = 18, side = 88
}

/// Which act the octopus plays, and where it is in it.
public struct OrbStage {
    public private(set) var act = OrbAct.rest
    /// The image to show.
    public var image: Int { min(act.count - 1, Int(place)) }
    /// Counts the jumps in the images: each needs a short fade.
    public private(set) var cuts = 0

    /// Between two images, so that an uneven display frame neither skips one nor shows it twice.
    private static let start = 0.5
    private var place = start

    public init() {}

    /// `isReady`: the images of an act can be shown. `still`: it takes the pose at once, and holds it.
    public mutating func tick(_ dt: Double, wanted: OrbAct, still: Bool = false, isReady: (OrbAct) -> Bool) {
        let ready = wanted == .rest || isReady(wanted)
        if still {
            if ready { act = wanted }
            place = act == .rest ? Self.start : Double(OrbAct.enters + OrbAct.loops / 4)
            return
        }
        guard act != .rest else {
            place += dt * OrbAct.rate
            if place >= Double(OrbAct.loops) { place -= Double(OrbAct.loops) }
            if wanted != .rest, ready { act = wanted; place = Self.start; cuts += 1 }
            return
        }
        let end = Double(OrbAct.enters + OrbAct.loops), before = place
        // Another act waits for its place.
        place += dt * OrbAct.rate * (before >= end && wanted != .rest ? 1.6 : 1)
        if before < end {
            if wanted != act, ready {
                // Barely begun: the arms are still nearly at rest.
                if before < Double(OrbAct.enters) / 4 { act = .rest } else { place = end + Self.start }
                cuts += 1
            } else if place >= end {
                place -= Double(OrbAct.loops)
            }
        } else if place >= Double(act.count) {
            // `rest` goes on from the pose where the others end.
            act = .rest; place = Double(OrbAct.leaves) + Self.start
        }
    }
}

/// How often the orb is drawn. The microphone can stay on all day.
public enum OrbPace {
    /// Frames a second. `moves`: something is on its way, or the pointer is near. `breathes`: nothing else than the octopus at rest,
    /// whose head moves by less than a tenth of a pixel from one image to the next but one.
    public static func frames(moves: Bool, breathes: Bool) -> Double { moves ? 120 : breathes ? 30 : OrbAct.rate }

    /// Whether the voice (0 to 1) changed by something the eye can see. In a quiet room it changes a little all the time.
    public static func shows(_ voice: Double, after last: Double) -> Bool { abs(voice - last) > 0.05 || voice == 0 && last > 0 }
}
