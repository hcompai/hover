import Foundation
@testable import DiveKit

/// What the octopus does with its arms.
func orbStageChecks() {
    func run(_ stage: inout OrbStage, _ seconds: Double, _ wanted: OrbAct, ready: Bool = true) {
        for _ in 0..<Int(seconds * 60) { stage.tick(1 / 60, wanted: wanted) { _ in ready } }
    }
    var stage = OrbStage()
    run(&stage, 5, .type, ready: false)
    check(stage.act == .rest && stage.cuts == 0, "at rest until the images of an act are read")
    run(&stage, 30, .type)
    check(stage.act == .type && (OrbAct.enters..<OrbAct.enters + OrbAct.loops).contains(stage.image) && stage.cuts == 1, "a long task goes round")
    run(&stage, 0.1, .cheer)
    check(stage.act == .type && stage.image >= OrbAct.enters + OrbAct.loops, "the arms come back before they do something else")
    run(&stage, 0.4, .cheer)
    check(stage.act == .cheer, "the next act does not wait long")
    let cuts = stage.cuts
    run(&stage, 1, .rest)
    check(stage.act == .rest && stage.cuts == cuts + 1, "back at rest within a second, without a jump")
    run(&stage, 0.1, .ask)
    run(&stage, 0.05, .rest)
    check(stage.act == .rest, "an act barely begun is dropped")

    stage.tick(1 / 60, wanted: .ask, still: true) { _ in true }
    let held = stage.image
    stage.tick(1 / 60, wanted: .ask, still: true) { _ in true }
    check(stage.act == .ask && held >= OrbAct.enters && stage.image == held, "with Reduce Motion it holds the pose")

    // A display frame is never exactly as long as the one before.
    stage = OrbStage()
    var images: [Int] = []
    for i in 0..<240 {
        stage.tick(i % 2 == 0 ? 0.9 / 60 : 1.1 / 60, wanted: .type) { _ in true }
        images.append(stage.image)
    }
    let steps = zip(images.dropFirst(), images.dropFirst(2)).map { $1 - $0 }
    check(steps.allSatisfy { $0 == 1 || $0 == 1 - OrbAct.loops }, "at 60 frames a second, each frame shows the next image")
}
