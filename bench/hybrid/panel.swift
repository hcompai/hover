import AppKit
@testable import DiveKit

// The orb alone, with the reviews and questions it shows. No agent can be created here.
let app = NSApplication.shared
app.setActivationPolicy(.accessory)

@MainActor func views<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] {
    (view?.subviews ?? []).flatMap { [$0 as? T].compactMap { $0 } + views(type, in: $0) }
}
func fail(_ why: String) -> Never { print("FAIL", why); exit(1) }

/// A press and a release in the middle of a button. The agent's own events carry its tag.
@MainActor func click(_ button: NSView, agent: Bool) {
    guard let panel = button.window else { fail("the button is in no window") }
    let at = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil), screen = panel.convertPoint(toScreen: at)
    let top = NSScreen.screens[0].frame.maxY
    for (type, own) in [(CGEventType.leftMouseDown, NSEvent.EventType.leftMouseDown), (.leftMouseUp, .leftMouseUp)] {
        let event: NSEvent?
        if agent {
            let sent = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: screen.x, y: top - screen.y), mouseButton: .left)
            sent?.setIntegerValueField(.eventSourceUserData, value: InputDriver.tag)
            event = sent.flatMap(NSEvent.init(cgEvent:))
        } else {
            event = NSEvent.mouseEvent(
                with: own, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        guard let event, event.isAgents == agent else { fail("the click could not be made") }
        panel.sendEvent(event)
    }
}

Task { @MainActor in
    let orb = StatusOrb(), questions = Questions(under: orb)
    func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
    /// The orb, over everything while something waits for an answer.
    @MainActor func waiting() -> NSWindow? { app.windows.first { window in window.isVisible && window.level == .screenSaver } }

    // macOS may make this tool the active app when it starts: wait for it, then see that a question never does.
    await pause(1)
    for action in ["Cancel", "Run once", "Cancel task"] {
        let prompt = "Hover · Local test with no real actions"
        var answer: Bool?
        let active = app.isActive
        let pending = Task { @MainActor in answer = await questions.review(prompt) }
        await pause(1)
        guard let shown = waiting(), views(NSTextView.self, in: shown.contentView).contains(where: { $0.string == prompt }),
            !shown.isKeyWindow, active || !app.isActive
        else { fail("focus or review content") }
        if action == "Cancel task" {
            pending.cancel()
        } else if let button = views(ChipButton.self, in: shown.contentView).first(where: { $0.title == Phrases.shown(action) }) {
            click(button, agent: true)
            await pause(0.2)
            guard answer == nil else { fail("the agent answered its own review") }
            click(button, agent: false)
        } else {
            fail("missing button \(action)")
        }
        await pending.value
        await pause(1)
        guard answer == (action == "Run once"), waiting() == nil else { fail("\(action): \(String(describing: answer))") }
        print("ok", action)
    }

    for yes in [true, false] {
        var answer: Bool?
        questions.ask(.init(text: "Send this email?", detail: "Click on “Send” in Mail", point: nil, french: false, effect: .send)) { answer = $0 }
        await pause(1)
        guard let button = views(ChipButton.self, in: waiting()?.contentView).first(where: { $0.title == (yes ? "Yes" : "Cancel") })
        else { fail("the question and its buttons") }
        click(button, agent: true)
        await pause(0.2)
        guard answer == nil else { fail("the agent answered its own question") }
        click(button, agent: false)
        guard answer == yes else { fail("the question, \(yes)") }
        await pause(1)
        print("ok question", yes)
    }

    // The button that stops the task: only under the pointer, only while there is a task.
    guard let stop = views(StopGlyph.self, in: app.windows.first?.contentView).first else { fail("the stop button") }
    var task = true, stops = 0
    orb.canStop = { task }
    orb.onStop = {
        stops += 1; task = false
    }
    await pause(1)
    // The user's pointer may be on the orb.
    guard stop.isHidden != (orb.debugInfo()["opened"] as? Bool) else { fail("the stop button shows with the orb closed: \(orb.debugInfo())") }
    orb.toggleDetails()
    await pause(1.5)
    guard !stop.isHidden else { fail("the stop button does not show on the open orb") }
    click(stop, agent: true)
    guard stops == 0 else { fail("the agent stopped its own task") }
    click(stop, agent: false)
    guard stops == 1 else { fail("the stop button") }
    await pause(1.5)
    guard stop.isHidden else { fail("the stop button stays after the task") }
    print("ok stop")
    exit(0)
}
app.run()
