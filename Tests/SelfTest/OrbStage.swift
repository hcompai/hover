import AppKit
@testable import DiveKit

/// What is clear in a picture adds nothing to what is under it: the octopus would have a coloured square around it.
private func clearPixelChecks() {
    // Two pixels of a palette: a green one, all clear, and an orange one, half clear.
    let png = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAMAAADD/I+4AAAABlBMVEVHcEzIZCg0skXwAAAAAnRSTlMA"
            + "gJsrThgAAAALSURBVHicY2BgBAAABAACv3o/SgAAAABJRU5ErkJggg==")!
    guard let source = CGImageSourceCreateWithData(png as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
        let space = CGColorSpace(name: CGColorSpace.sRGB),
        let page = CGContext(
            data: nil, width: 2, height: 1, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
    else { return check(false, "a small picture is read") }
    page.draw(image, in: CGRect(x: 0, y: 0, width: 2, height: 1))
    let p = page.data!.assumingMemoryBound(to: UInt8.self), bytes = (0..<8).map { Int(p[$0]) }
    check(bytes[0..<4].allSatisfy { $0 == 0 }, "a clear pixel has no colour left: \(bytes)")
    check(zip(bytes[4...], [20, 50, 100, 128]).allSatisfy { abs($0 - $1) <= 2 }, "a half clear one has half of its own: \(bytes)")
}

/// What the octopus does with its arms.
func orbStageChecks() {
    clearPixelChecks()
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
