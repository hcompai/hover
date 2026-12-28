import AppKit
import Foundation
@testable import DiveKit

// MARK: the local eye, on drawn games

func localEyeChecks() {
    let board = Scene(400, 400, ground: 0x0F172A)
    board.disc(310, 110, 8, 0xEF4444)
    board.box(100, 200, 18, 18, 0x16A34A)
    let told = LocalEye.missed(["food"], board.pixels(side: Pixels.fine), zone: CGRect(x: 200, y: 100, width: 400, height: 800))
    // A pixel of rounding between two systems.
    let red = told.contains("red at 510,320") || told.contains("red at 510,321")
    check(red && told.contains("green at 309,518"), "what can be pointed at is listed, on the whole screen: \(told)")

    // Pong: a paddle that is held, a target that crosses.
    do {
        func draw(_ paddle: Double, _ x: Double, _ y: Double) -> Scene {
            let scene = Scene(600, 400, ground: 0x000000)
            for i in 0..<20 { scene.box(298, Double(i) * 20 + 4, 4, 12, 0x555555) }
            scene.box(12, paddle - 40, 10, 80, 0xFFFFFF)
            scene.box(578, 160, 10, 80, 0xFFFFFF)
            scene.disc(x, y, 6, 0xFFFFFF)
            return scene
        }
        let eye = LocalEye(
            shown: draw(200, 400, 150).pixels(), now: draw(200, 330, 170).pixels(sharp: true),
            names: [.init(name: "me", x: 17 / 6.0, y: 50), .init(name: "target", x: 400 / 6.0, y: 150 / 4.0)])
        check(eye?.names == ["me", "target"], "pong: both are found")
        var worst = 0.0, speed = (0.0, 0.0), lost = 0
        for i in 0..<30 {
            let t = Double(i) / 30, x = 330 - 240 * t, y = 170 + 90 * t
            guard let look = eye?.look(draw(200 + 60 * t, x, y).pixels(sharp: true), at: t) else { continue }
            guard let target = look.things["target"], let me = look.things["me"] else { lost += 1; continue }
            worst = max(worst, abs(target.x - x / 6), abs(target.y - y / 4), abs(me.y - (200 + 60 * t) / 4))
            speed = (target.vx, target.vy)
        }
        check(lost == 0 && worst < 1.5, "pong: followed through the net: lost \(lost), worst \(worst)")
        check(abs(speed.0 + 40) < 6 && abs(speed.1 - 22.5) < 6, "pong: its speed is known: \(speed)")
    }

    // A runner: the obstacles come one after the other, on a floor drawn as a line.
    do {
        func draw(_ jump: Double, _ obstacles: [Double]) -> Scene {
            let scene = Scene(600, 200, ground: 0xF7F7F7)
            scene.box(0, 170, 600, 2, 0x535353)
            scene.box(40, 130 - jump, 30, 40, 0x535353)
            for x in obstacles { scene.box(x, 140, 16, 30, 0x535353) }
            return scene
        }
        let eye = LocalEye(
            shown: draw(0, [400]).pixels(), now: draw(0, [330]).pixels(sharp: true),
            names: [.init(name: "me", x: 55 / 6.0, y: 75), .init(name: "cactus", x: 408 / 6.0, y: 77)])
        check(eye?.names == ["me", "cactus"], "runner: both are found")
        var lost = 0, nearest = 0
        for i in 0..<60 {
            let t = Double(i) / 30, jump = max(0, 60 - 60 * pow((t - 1.17) / 0.4, 2))
            let places = [330 - 240 * t, 560 - 240 * t].filter { $0 > -16 }
            guard let look = eye?.look(draw(jump, places).pixels(sharp: true), at: t) else { continue }
            if look.things["me"].map({ abs($0.y - (150 - jump) / 2) < 3 }) != true { lost += 1 }
            let seen = (look.alike["cactus"] ?? []).map(\.x)
            if places.allSatisfy({ x in x < 90 || seen.contains { abs($0 - (x + 8) / 6) < 2 } }) { nearest += 1 }
        }
        check(lost == 0, "runner: the player is kept in a jump: lost \(lost)")
        check(nearest == 60, "runner: every obstacle is seen: \(nearest) of 60")
    }
}
