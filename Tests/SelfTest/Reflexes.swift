import Foundation
@testable import DiveKit

// MARK: reflexes, on games that go on by themselves

/// A game that runs on its own clock and is seen only through its picture.
@MainActor private class Game {
    var time = 0.0, revision: UInt64 = 0, down: Set<String> = [], tapped: [String] = [], stopped: String?
    /// The picture that the stream gives: it is this late.
    private var shown: [(at: Double, pixels: Pixels)] = []
    let tick: Double
    private var nextTick: Double
    var over = false, started = true

    /// Seconds before a picture reaches the program.
    var late = 0.03

    init(tick: Double) { self.tick = tick; nextTick = tick }
    func draw() -> Scene { fatalError() }
    func step() {}
    func key(_ name: String) {}

    private var nextFrame = 0.0
    func pass(_ seconds: Double) {
        let end = time + seconds
        while time < end {
            time = min(end, time + 0.004)
            if started, !over, time >= nextTick { step(); nextTick = time + tick }
            if time >= nextFrame {
                nextFrame = time + 1.0 / 30
                let next = draw().pixels(sharp: true)
                if shown.last?.pixels != next { shown.append((time + late, next)) }
            }
            while shown.count > 1, shown[1].at <= time { shown.removeFirst(); revision += 1 }
        }
    }
    var world: ReflexRun.World {
        var world = ReflexRun.World(
            revision: { self.revision }, pixels: { self.shown.first?.pixels },
            tap: { name in
                self.tapped.append(name); self.key(name); self.pass(0.02)
            },
            hold: { name, on in if on { self.down.insert(name) } else { self.down.remove(name) } },
            stop: { self.stopped })
        world.now = { self.time }
        world.sleep = { self.pass(max(0.004, $0)) }
        return world
    }
    func play(_ args: [String: Any], shown: Pixels? = nil) async -> (said: String, run: ReflexRun?) {
        pass(0.1)
        do {
            let reflex = try Reflex(args)
            guard let eye = LocalEye(shown: shown ?? draw().pixels(), now: draw().pixels(sharp: true), names: reflex.things) else {
                return ("nothing found", nil)
            }
            let run = ReflexRun(reflex, eye: eye, world: world)
            do { return (try await run.run(), run) } catch { return ((error as? InputError)?.message ?? "\(error)", run) }
        } catch { return ((error as? InputError)?.message ?? "\(error)", nil) }
    }
    static let zone: [String: Any] = ["x1": 0, "y1": 0, "x2": 1000, "y2": 1000]
}

/// A player that glides to an exit behind a wall, open at the bottom only.
private final class MazeGame: Game {
    var at = (60.0, 90.0), arrived = false
    override func draw() -> Scene {
        let scene = Scene(400, 400, ground: 0x111827)
        scene.box(190, 0, 24, 300, 0x94A3B8)
        scene.box(330, 80, 22, 22, 0xEF4444)
        scene.box(at.0 - 14, at.1 - 14, 28, 28, 0x22C55E)
        return scene
    }
    override func step() {
        let far = 160 * tick
        func go(_ less: String, _ more: String) -> Double { (down.contains(more) ? far : 0) - (down.contains(less) ? far : 0) }
        let to = (at.0 + go("left", "right"), at.1 + go("up", "down"))
        guard (14...386).contains(to.0), (14...386).contains(to.1), !(to.0 > 176 && to.0 < 228 && to.1 < 314) else { return }
        at = to
        if hypot(at.0 - 341, at.1 - 91) < 14 { arrived = true; over = true }
    }
}

private final class PongGame: Game {
    var paddle = 200.0, target = (300.0, 120.0), speed = (-260.0, 170.0), saved = 0
    override func draw() -> Scene {
        let scene = Scene(600, 400, ground: 0)
        scene.box(12, paddle - 40, 10, 80, 0xFFFFFF)
        scene.box(578, min(320, max(0, target.1 - 40)), 10, 80, 0xFFFFFF)
        scene.disc(target.0, target.1, 6, 0xFFFFFF)
        return scene
    }
    override func step() {
        paddle = min(360, max(40, paddle + (down.contains("down") ? 7 : 0) - (down.contains("up") ? 7 : 0)))
        target = (target.0 + speed.0 * tick, target.1 + speed.1 * tick)
        if target.1 < 6 || target.1 > 394 { speed.1 = -speed.1 }
        if target.0 > 572 { speed.0 = -abs(speed.0) }
        if target.0 < 28 {
            if abs(target.1 - paddle) < 48 { speed.0 = abs(speed.0); saved += 1 } else { over = true }
        }
    }
}

private final class RunnerGame: Game {
    var height = 0.0, up = 0.0, cactuses = [560.0], passed = 0
    override func draw() -> Scene {
        let scene = Scene(600, 200, ground: 0xF7F7F7)
        scene.box(0, 170, 600, 2, 0x535353)
        scene.box(40, 130 - height, 24, 40, 0x535353)
        for x in cactuses { scene.box(x, 142, 14, 28, 0x535353) }
        return scene
    }
    override func key(_ name: String) {
        started = true
        if name == "space", height == 0 { up = 520 }
    }
    static func asked(_ code: String, seconds: Int) -> [String: Any] {
        ["zone": Game.zone, "seconds": seconds, "code": code, "things": [["name": "me", "x": 87, "y": 750], ["name": "cactus", "x": 945, "y": 780]]]
    }
    static let dodge = "return see.dodge(see.cactus, see.me, 'space');"
    override func step() {
        height = max(0, height + up * tick)
        up = height == 0 ? 0 : up - 1600 * tick
        cactuses = cactuses.map { $0 - 260 * tick }
        if cactuses[0] < -14 { cactuses.removeFirst(); passed += 1 }
        if cactuses.last! < 260 { cactuses.append(600) }
        if cactuses.contains(where: { $0 < 62 && $0 > 28 }) && height < 26 { over = true }
    }
}

@MainActor func reflexChecks() async {
    // Something to go around, wider than one cell of the mesh.
    let maze = MazeGame(tick: 1.0 / 60)
    let went = await maze.play([
        "zone": Game.zone, "seconds": 15, "code": "const way = see.route(see.me, see.exit); return way ? {hold: way[0]} : null;",
        "things": [["name": "me", "x": 150, "y": 225], ["name": "exit", "x": 852, "y": 228]],
    ])
    check(maze.arrived, "a way is found around a wall: \(maze.at), \(went.said)")

    // The game waits for a key, and is played again with what is known.
    let waits = RunnerGame(tick: 1.0 / 60)
    waits.started = false
    var asked = RunnerGame.asked(RunnerGame.dodge, seconds: 4)
    asked["start_key"] = "space"
    let begun = await waits.play(asked)
    check(waits.tapped.first == "space" && waits.passed > 0 && !waits.over, "it is started when the reflex is ready: \(begun.said)")
    if let run = begun.run {
        check((try? Reflex(["start_key": "space"], last: run.reflex))?.code == run.reflex.code, "the last reflex can be run again")
        (waits.cactuses, waits.passed, waits.height, waits.up) = ([560], 0, 0, 0)
        run.eye.forget()
        waits.pass(0.2)
        let second = ReflexRun(run.reflex, eye: run.eye, world: waits.world)
        let said = (try? await second.run()) ?? "failed"
        check(waits.passed > 0 && !waits.over, "a second game in the same place: \(waits.passed) \(said)")
    }

    let hasty = RunnerGame(tick: 1.0 / 60), look = hasty.draw().pixels()
    hasty.cactuses = [680]  // the one that Holo saw has gone by, the next one is still to come
    let careful = RunnerGame.asked("if (!see.cactus) return {wake: 'game over'};\n" + RunnerGame.dodge, seconds: 2)
    let patient = await hasty.play(careful, shown: look)
    check(!patient.said.contains("handed back"), "a thing that is not there yet does not end the program: \(patient.said)")

    let idle = RunnerGame(tick: 1.0 / 60)
    let died = await idle.play(RunnerGame.asked("return null;", seconds: 20))
    check(idle.over && died.said.contains("nothing has moved"), "the end of the game is seen: \(died.said)")

    let deaf = RunnerGame(tick: 1.0 / 60)
    deaf.started = false
    let unstarted = await deaf.play(RunnerGame.asked("return null;", seconds: 20))
    check(unstarted.said.contains("reflex_again with that start_key"), "a game that waits: Holo is told what to look for: \(unstarted.said)")

    if let run = unstarted.run {
        let tried = Reflex.Deaf(keys: [nil], words: " The screen says: “Press space”.")
        check(run.waited && tried.refuses(run.reflex)?.contains("Press space") == true, "the same start again is refused, with what the screen says")
        check((try? Reflex(["start_key": "space"], last: run.reflex)).map { tried.refuses($0) == nil } == true, "another key is not")
    }
    let lines = [("Press space for a new game.", 0.9), ("12", 0.5), ("File Edit View", 0.0)].map {
        ScreenText.Line(text: $0.0, box: CGRect(x: 400, y: $0.1 * 1000, width: 100, height: 20))
    }
    check(
        Reflex.words(lines, near: CGRect(x: 300, y: 200, width: 400, height: 650)) == ["Press space for a new game."],
        "the words near the zone are read, not those of the menu bar")

    // Pong: a key held, a target that glides.
    let pong = PongGame(tick: 1.0 / 60)
    let kept = await pong.play([
        "zone": Game.zone, "seconds": 12, "code": "return see.steer(see.me, see.target, 'vertical');",
        "things": [["name": "me", "x": 28, "y": 500], ["name": "target", "x": 500, "y": 300]],
    ])
    check(pong.saved >= 3 && !pong.over, "pong: no target is missed in 12 s: \(pong.saved): \(kept.said)")
    check(pong.down.isEmpty, "pong: no key is left down")

    // A runner: one press per obstacle.
    let runner = RunnerGame(tick: 1.0 / 60)
    let ran = await runner.play([
        "zone": Game.zone, "seconds": 10,
        "code": "return see.dodge(see.cactus, see.me, 'space');",
        "things": [["name": "me", "x": 87, "y": 750], ["name": "cactus", "x": 900, "y": 780]],
    ])
    check(runner.passed >= 4 && !runner.over, "runner: it jumps for 10 s: \(runner.passed): \(ran.said)")

    let early = RunnerGame(tick: 1.0 / 60)
    let lost = await early.play([
        "zone": Game.zone, "seconds": 20, "code": "return see.cactus && see.cactus.x < 80 ? 'space' : null;",
        "things": [["name": "me", "x": 87, "y": 750], ["name": "cactus", "x": 900, "y": 780]],
    ])
    check(early.over && lost.said.contains("do not run it again"), "a program that loses with its own limits is told of better ones: \(lost.said)")

    // What stops it
    let user = RunnerGame(tick: 1.0 / 60)
    user.stopped = "the user touched the Mac"
    let halted = await user.play(RunnerGame.asked("return 'space';", seconds: 5))
    check(user.tapped.isEmpty && halted.said.contains("the user touched the Mac"), "nothing is pressed after the user's touch: \(halted.said)")
    for (code, expected) in [
        ("const a = 1;\nreturn see.me.position.x", "(line 2 of the code)"), ("return (", "Unexpected"), ("return 'cmd+q'", "not one of the keys"),
        ("return {wake: 'look'}", "handed back: look"),
        ("while (true) {}", "without finishing"), ("return hover.click({x: 1})", "hover"),
    ] {
        let game = RunnerGame(tick: 1.0 / 60)
        let end = await game.play(RunnerGame.asked(code, seconds: 5))
        check(
            game.tapped.isEmpty && end.said.lowercased().contains(expected.lowercased()) && !end.said.isEmpty,
            "\(code): told to Holo, no key pressed: \(end.said)")
    }

    // What Holo sends
    func refused(_ change: [String: Any]) -> String {
        let sent = RunnerGame.asked(RunnerGame.dodge, seconds: 5).merging(change) { $1 }
        do { _ = try Reflex(sent); return "" } catch { return (error as? InputError)?.message ?? "" }
    }
    check(refused([:]).isEmpty, "a good call is taken: \(refused([:]))")
    check(refused(["things": [["name": "all", "x": 5, "y": 5]]]).contains("already"), "a name that see has is refused")
    check(refused(["start_key": "delete"]).contains("start_key"), "only harmless keys start")
    check(refused(["code": ""]).contains("code"), "the first time needs code")
    check((try? Reflex(["start_key": "space"])) == nil, "nothing to run again at first")
    check(Reflex.key("ArrowUp") == "up" && Reflex.key(" ") == "space", "the browser's names of keys are understood")
}
