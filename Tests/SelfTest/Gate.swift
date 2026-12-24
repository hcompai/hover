import AppKit
import AVFAudio
import CoreVideo
import Foundation
@testable import DiveKit

// MARK: gate
@MainActor func gateChecks() async {

    await MainActor.run {}
    let gateResult: (Bool, Bool) = await MainActor.run {
        let g = Gate(text: "turn on dark mode", mark: 0)
        g.resolve(true); g.resolve(false)
        return (g.open == true, g.mark == 0)
    }
    check(gateResult.0, "a gate keeps its first decision")
    let waited: Bool = await {
        let g = await MainActor.run { Gate(text: "t", mark: 0) }
        async let v = g.wait()
        try? await Task.sleep(nanoseconds: 20_000_000)
        await MainActor.run { g.resolve(true) }
        return await v
    }()
    check(waited, "a waiting call resumes when the gate opens")

    await MainActor.run {
        let gate = Gate(text: "What's open?", mark: 0)
        let early = gate.beginDecision(spoken: "Holo, what's open?")
        let latest = gate.beginDecision(spoken: "Holo, open Notes")
        check(!gate.accepts(early) && gate.accepts(latest), "only the latest transcript can pass the speech check")
        let continued = Agent.continued("and start a new note", after: gate.turnText)
        check(Agent.addressed(continued) == "open Notes and start a new note", "reopening the final transcript preserves its wake word")
        for stop in ["Stop!", "Cancel", "stop it", "stop stop"] {
            check(LocalIntent.isStop(Agent.continued(stop, after: gate.turnText)), "a stop command cancels the paused request")
        }
        check(
            Agent.continued("Stop signs", after: "Search for...") == "Search for stop signs",
            "a continuation that starts with stop is still part of the request")
        check(Agent.continued("Open Notes", after: nil) == "Open Notes", "a fresh turn has no prefix")
        gate.resolve(false)
        check(!gate.accepts(latest) && gate.open == false, "a late yes cannot reopen a cancelled turn")
        let target = BackgroundTarget(pid: -1, name: "Unavailable", bundleID: nil)
        check(!target.available, "a lost background app cannot be driven")
    }

    // Before macOS 26, a cloud engine that refuses its key must not end in silence.
    check(
        Ears.unanswered(cloud: true, local: false) && !Ears.unanswered(cloud: true, local: true) && !Ears.unanswered(cloud: false, local: false),
        "the user is told only when nothing could transcribe them")

    // "Kestrel Robotics", the answer to Hover's own question, was judged talk in the room and dropped.
    var wait = OrderWait()
    wait.told("I didn't catch the company name. Could you repeat it?", after: "write to them", changed: false, at: 100)
    let asked = wait.question(at: 126)
    check(asked != nil && wait.question(at: 161) == nil && wait.question(at: 99) == nil, "a question of Hover's is open for a short time")
    check(
        Decide.addressedQuestion("Kestrel", app: nil, lastRequest: nil, asked: asked).contains("Could you repeat it?")
            && !Decide.addressedQuestion("Kestrel", app: nil, lastRequest: nil).contains("just asked"),
        "the hands-free check knows what Hover has just asked")
    wait.readAloud(at: 150)
    check(wait.question(at: 205) != nil && wait.question(at: 211) == nil, "the time to answer starts once Hover has read the question aloud")
    let flights = (1...12).map { "- Flight \($0), leaves at \($0):00 from the first terminal, one stop, 120 euros" }.joined(separator: "\n")
    wait.told("Which flight would you like?\n" + flights, after: "find a flight", changed: false, at: 300)
    let long = wait.question(at: 310) ?? ""
    check(long.contains("Which flight would you like?") && long.contains("Flight 12") && long.count < 700, "a long list keeps its question: \(long.count)")
    wait.told("The total is €62.10. Shall I place the order?", after: "order it", changed: true, at: 400)
    check(wait.question(at: 405) == nil, "the question before an order never helps a yes through")
    wait.told("The total is €62.10. What do you think, shall I place the order?", after: "order it", changed: true, at: 400)
    check(wait.question(at: 405) == nil, "however it is worded")
    check(wait.order(at: 405) != nil && wait.order(at: 399) == nil && wait.order(at: 461) == nil, "a plain yes has a check of its own, for a minute")
    wait.pressed()
    check(wait.order(at: 405) == nil, "one yes, one order")
    wait.told("The email is ready.", after: "write to them", changed: true, at: 500)
    check(wait.order(at: 501) == nil, "nor a question about an order")
    check(wait.question(at: 501) == nil, "a report leaves no question open")

    // "Do you like pixel art?" said right after ⌃H was judged talk with a colleague and dropped.
    check(
        Agent.justOpened(100, saidAt: 104) && !Agent.justOpened(100, saidAt: 130) && !Agent.justOpened(nil, saidAt: 104),
        "what is said just after opening the microphone is for Hover")
}

// The judge: Holo names the effect, code decides to ask.
@MainActor func riskJudgeChecks() async {
    check(
        RiskJudge.verdict(["effect": "send", "question": "Send this to Paul?"]) == .init(effect: .send, question: "Send this to Paul?"),
        "a verdict and its question")
    check(
        RiskJudge.verdict(["effect": "None"]) == .init(effect: .none) && RiskJudge.verdict(["effect": "human_check"])?.effect == .humanCheck, "the other names")
    check(RiskJudge.verdict(["effect": "unsure"]) == nil && RiskJudge.verdict([:]) == nil, "anything else is no verdict")
    check(RiskJudge.asksFirst(nil), "a judge that failed: ask first")
    check(
        ActionGate.Effect.allCases.allSatisfy { RiskJudge.asksFirst(.init(effect: $0)) == ($0 != .none) }, "every effect asks, whoever wanted it; none does not"
    )
    check(RiskJudge.target(["x": 482, "y": "298", "element": "Send"])?.point == "482,298", "click target on the grid")
    let judgeImage: Data = {
        let ctx = CGContext(
            data: nil, width: 1280, height: 800, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 1280, height: 800))
        return ScreenCapture.encodeJPEG(ctx.makeImage()!)!
    }()
    check(RiskJudge.crop(judgeImage, x: 990, y: 10) != nil, "a crop near a corner stays inside the screenshot")
    check(RiskJudge.crop(judgeImage, x: nil, y: nil) != nil, "keys that go somewhere unknown: the whole screen")
}
