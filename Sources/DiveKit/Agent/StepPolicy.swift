import Foundation

/// A weak visual signal gets one fast re-check. A tool error is stronger evidence.
enum ThinkingDecision: String {
    case forced, disabled, strategy, namedClick, failure, repeated, stalled, verifyState, recheck, routine, retry
    /// The screen does not wait: seconds of reasoning are about a screen that is gone.
    case live

    var enabled: Bool {
        switch self {
        case .forced, .strategy, .namedClick, .failure, .repeated, .stalled, .verifyState: return true
        case .disabled, .recheck, .routine, .retry, .live: return false
        }
    }

    func options(model: String) -> HoloClient.Options {
        var options = HoloClient.Options()
        options.model = model
        options.thinking = enabled
        // Reasoning counts against the output budget. Keep it short where supported.
        options.maxTokens = enabled ? 4096 : 1024
        options.reasoningEffort = enabled ? ([.forced, .namedClick].contains(self) ? "medium" : "low") : nil
        return options
    }

    /// Holo reasons all along the task: it then reads its past reasoning again, over a longer history.
    static func everyStep(_ mode: String) -> Bool { ["task", "on"].contains(mode) }

    static func choose(
        mode: String, adaptive: Bool, strategy: Bool, failed: Bool = false,
        repeated: Bool = false, stuckSteps: Int = 0,
        request: String = "", pointer: PointerAction? = nil, first: Bool = false, movesOn: Bool = false
    ) -> Self {
        if movesOn, mode != "on" { return .live }
        guard mode == "auto" || (mode == "task" && first) else { return everyStep(mode) ? .forced : .disabled }
        if strategy { return .strategy }
        // Answered at once, "click Q3" clicks something else when there is no Q3 on screen.
        if mode == "task", ReplyWords.asksClick(request) { return .namedClick }
        if failed { return .failure }
        if repeated { return .repeated }
        if stuckSteps == 0 { return .routine }
        guard adaptive && stuckSteps == 1 else { return .stalled }
        // A selection may have succeeded with a tiny visual change. Repeating it can undo it.
        // Keep reasoning on when guessing wrong might also duplicate a consequential action.
        let element = pointer?.element ?? ""
        if pointer?.name == "drag_and_drop" || Agent.selectable(element) || HoloTools.isRisky(element)
            || HoloTools.isRisky(request) || changesSetting(request)
        {
            return .verifyState
        }
        return .recheck
    }

    private static func changesSetting(_ request: String) -> Bool {
        let t = " " + Agent.normalize(request).folding(options: .diacriticInsensitive, locale: nil) + " "
        let verbs = ["select", "choose", "toggle", "enable", "disable", "turn on", "turn off", "set", "check", "uncheck"]
        return verbs.contains { t.contains(" \($0) ") }
    }
}

/// A background app can ignore process-local events. Changing the click coordinates
/// or alternating keys should not keep spending calls on the very same picture.
struct BackgroundProgress {
    private var unchanged = 0
    private var ignoredClicks = 0

    enum Verdict: Equatable {
        /// Shown with the next screenshot.
        case note(String)
        /// The task stops, with this message.
        case stop(String)
    }

    /// A click that reached no control (a list, a picker drawn by the app) and changed nothing around it. Such
    /// clicks come between scrolls and keys, so the screen keeps changing and `stalled` never fires: counted
    /// over the whole task instead. From the third a note says what works; the eighth stops the task.
    mutating func ignoredClick() -> Verdict? {
        ignoredClicks += 1
        if ignoredClicks >= 8 {
            return .stop("The background app ignored \(ignoredClicks) of my clicks. Bring it to the front, or tell me another way to do it.")
        }
        guard ignoredClicks >= 3 else { return nil }
        return .note(
            "\(ignoredClicks) of your clicks in this task reached no control and changed nothing: this part of the app ignores "
                + "clicks while it is in the background. Do not click it again. Type the value into its field (write), or use "
                + "the keyboard (arrows, return), or answer.")
    }

    mutating func stalled(before: Frame, after: Frame, attempted: Bool, advanced: Bool) -> Bool {
        guard !advanced, before.displayID == after.displayID, before.bounds == after.bounds,
            before.pixelSize == after.pixelSize, before.jpeg == after.jpeg
        else {
            unchanged = 0
            return false
        }
        // A deliberate wait does not count as another failed input.
        if attempted { unchanged += 1 }
        return unchanged >= 8
    }
}

/// The clicks and drags already made in a task, to catch the same one again and again when the screen stays as it was or
/// comes back (a toggle flipped back and forth, an illegal move tried again).
struct PointerGuard {
    enum Verdict: Equatable {
        /// Not done: the result Holo gets for the call.
        case hold(String)
        /// The task stops, with this message.
        case stop(String)
    }

    private(set) var actions: [PointerAction] = []
    private var written: Set<String> = []  // the texts typed in this task
    private var beforeText = 0  // how many of `actions` came before the last new text
    /// The ones that can be a repeat or a loop.
    private var recent: ArraySlice<PointerAction> { actions.dropFirst(beforeText) }
    private var cyclesHeld = 0  // loops of 2-4 actions held back in this task
    private var blockedRepeats = 0
    private var reclickWarned: PointerAction?  // the selectable target last held back as already clicked
    private(set) var missed: PointerAction?  // the last click, on a bar that did not react (`acted`)

    /// Before `pointer` runs (the tool `name`, at `step`): nil lets it go. `log` gets each hold as an event.
    mutating func check(_ pointer: PointerAction, step: Int, name: String, log: (String, TaskLog.Metrics, [String: Any]) -> Void) -> Verdict? {
        // Going round in a loop of 2 to 4 actions (A, B, A, B / A, B, C, A, B, C), about to start it again:
        // held once with a note; if Holo goes round again after that, the task stops and says where.
        if let k = Agent.cycle(pointer, Array(recent)) {
            let loop = actions.suffix(k).map { "“\($0.element)”" }.joined(separator: " → ")
            if cyclesHeld >= 1 {
                log("cycleStopped", .init(step: step, length: k), [:])
                return .stop("I was going round in circles (\(loop)). Tell me another way to do it.")
            }
            cyclesHeld += 1
            log("cycleHeld", .init(step: step, length: k), ["element": pointer.element])
            return .hold(
                "✗ Not done: you are going round in a loop (\(loop)) and have done it twice without getting anywhere. "
                    + "That path does not lead to the goal. Re-read the user's request and their latest words, then do "
                    + "something different (another control, a search field, typing, a shortcut), or answer.")
        }
        let bar = Seek.isBar(pointer.element)
        let again = missed.map { $0.name == pointer.name && $0.x1 == pointer.x1 && $0.y1 == pointer.y1 } == true
        if again || (bar ? Agent.trailingRepeats(of: pointer, in: recent) >= 6 : comesBack(pointer)) {
            // A fourth time on the same spot without getting anywhere (a bar gets more: clicks side by side set it
            // precisely), or a second on a bar that did not react: not done. Twice blocked: stop and say on what.
            blockedRepeats += 1
            log("repeatBlocked", .init(step: step), ["name": name, "element": pointer.element])
            if blockedRepeats >= 2, bar {
                return .stop("I clicked “\(pointer.element)” and nothing happened. Its controls may be hidden.")
            }
            if blockedRepeats >= 2 {
                return .stop("I kept going back to “\(pointer.element)” without getting anywhere. Tell me what it should be.")
            }
            if bar { return .hold("✗ Not done: you already clicked “\(pointer.element)” at this point. " + Seek.advice(pointer.element)) }
            return .hold(
                "✗ Not done: you already did this on “\(pointer.element)” 3 times in a row. A toggle, checkbox "
                    + "or switch flips at each click: read its state on the screenshot and click only if it is wrong. "
                    + "Otherwise do something else, or answer.")
        }
        // A tile, checkbox or option clicked earlier in this task (not just before: the repeat guard
        // covers that) is probably selected already, and a second click would unselect it. Said once;
        // if Holo clicks it again right after, it means it. A menu item is a command: choosing Zoom In twice is
        // two steps of zoom.
        if pointer.name == "click", Agent.selectable(pointer.element), !pointer.element.lowercased().contains("menu item"),
            actions.dropLast().contains(where: { $0.sameItem(as: pointer) }), actions.last.map({ !$0.same(as: pointer) }) ?? true,
            reclickWarned.map({ !$0.same(as: pointer) }) ?? true
        {
            reclickWarned = pointer
            log("reclickHeld", .init(step: step), ["element": pointer.element])
            return .hold(
                "✗ Not clicked: you already clicked “\(pointer.element)” earlier in this task. If it is a tile, checkbox "
                    + "or option, it is probably selected now and a second click would unselect it. Look at its state "
                    + "on the screenshot; click it again only if it really is not selected.")
        }
        return nil
    }

    /// Made 3 times in a row already, and the screen is one that an earlier click of the row started from: the clicks do
    /// nothing, or undo each other. “Next” shows another page each time, the first row of a list being emptied another
    /// item, and “+” another number beside it: these go on.
    private func comesBack(_ pointer: PointerAction) -> Bool {
        let row = recent.suffix(Agent.trailingRepeats(of: pointer, in: recent))
        return row.count >= 3
            && row.contains {
                ViewPrint.same($0.view, pointer.view) && !FrameDiff.changedBeside(Self.ends(row + [pointer]), $0.picture, pointer.picture)
            }
    }

    /// `last`, already recorded, is at least the second click in a row on its spot, and it did something: something small
    /// changed beside it, or the screen is a new one, be it far from the click (the month that a calendar's arrow brings). A
    /// first click does not say: the button may only look different under the pointer.
    func counts(_ last: PointerAction?, from before: Data, to after: Data) -> Bool {
        guard let last else { return false }
        let row = actions.suffix(Agent.trailingRepeats(of: last, in: actions))
        guard row.count >= 2 else { return false }
        return FrameDiff.changedBeside(Self.ends(row), before, after) || !ViewPrint.same(ViewPrint.of(before), ViewPrint.of(after))
    }

    /// Where the pointer was before and after each of these.
    private static func ends(_ row: ArraySlice<PointerAction>) -> [(x: Double, y: Double)] {
        row.flatMap { [($0.x2, $0.y2), ($0.x1, $0.y1)] }
    }

    /// A fact was found since: the same clicks again look for the next one (another city in the same form), they go round nothing.
    mutating func progressed() {
        actions.removeAll()
        beforeText = 0
        cyclesHeld = 0
        blockedRepeats = 0
    }

    /// After a write that typed `text`. A text not typed before in this task is progress: “Add” at the same place is for the next
    /// product searched, and clearing the search for another word is no loop. A tile clicked before it is still selected, so
    /// `actions` stays.
    mutating func wrote(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty, written.insert(text).inserted else { return }
        beforeText = actions.count
        cyclesHeld = 0
        blockedRepeats = 0
    }

    /// The actions a stop is about: the loop `pointer` starts again, or `pointer` itself.
    func loop(_ pointer: PointerAction) -> [PointerAction] {
        Agent.cycle(pointer, Array(recent)).map { Array(recent.suffix($0)) } ?? [pointer]
    }

    /// A pointer action that ran; the last 12 are kept.
    mutating func record(_ pointer: PointerAction) {
        actions.append(pointer)
        if actions.count > 12 {
            actions.removeFirst()
            beforeText = max(0, beforeText - 1)
        }
    }

    /// After a step that acted: `missed`, its click on a bar that did not react. Holding that click again lasts until
    /// something else is done; moving the pointer to the same point is not something else.
    mutating func acted(_ calls: [HoloClient.ToolCall], missed click: PointerAction?) {
        guard click == nil, let old = missed else { missed = click; return }
        let stayed = calls.allSatisfy { $0.name == "move_to" && PointerAction(name: old.name, args: $0.args).map(old.same) == true }
        if !stayed { missed = nil }
    }

    /// After a step whose pointer action was `last` (already recorded): a note when it repeats the ones before it.
    /// `sameSpot`: the third time in a row, worth thinking before a fourth.
    func repeatNote(after last: PointerAction?) -> (note: String, sameSpot: Bool)? {
        guard let last else { return nil }
        let before = Agent.trailingRepeats(of: last, in: recent.dropLast())
        if Seek.isBar(last.element) {
            // A second click close to the first sets a bar more precisely.
            return before < 2 ? nil : ("You clicked “\(last.element)” several times at about the same place. " + Seek.advice(last.element), true)
        }
        // Past the third, `check` let it go because the screen was a new one each time.
        if before > 2 { return nil }
        if before == 2 {
            return (
                "You did the same \(last.name.replacingOccurrences(of: "_", with: " ")) on “\(last.element)” 3 times in a row. "
                    + "If it is a toggle, checkbox or switch, each click flips it: look at its state now and act once only if it is "
                    + "wrong. If a click does nothing, try a right-click or a ⋯ menu. If a move is refused, try a different one.",
                true
            )
        }
        if last.name == "click", before == 1 {
            return (
                "You clicked “\(last.element)” twice in a row: the second click may have closed what the first opened. "
                    + "Look at the screenshot before clicking it again.",
                false
            )
        }
        return nil
    }
}
