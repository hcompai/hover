import AppKit
#if os(macOS)
    import Carbon.HIToolbox
#endif
import DiveKit

/// Hover itself: the agent, the orb and what each says to the other. How it opens, its menus and its shortcuts are the
/// system's: `main.swift` on a Mac, `Windows/HoverApp.swift` on Windows.
#if os(macOS)
    @objcMembers
#endif
@MainActor final class AppDelegate: NSObject {
    let agent = Agent()
    let companion = Companion()
    let orb = StatusOrb()
    lazy var answerBubble = AnswerBubble(under: orb)
    let ink = InkOverlay()
    lazy var confirm = Questions(under: orb)
    let updates = Updater()
    var keepOffer: Task<Void, Never>?
    var menuBarIcon: MenuBarIcon?
    #if os(macOS)
        var stopHotKeys: [UInt32: EventHotKeyRef] = [:]
        var voiceHotKey: EventHotKeyRef?
        var talkHotKey: EventHotKeyRef?
        var hotKey: EventHotKeyRef?
    #else
        let hotKeys = HotKeys()
    #endif

    /// Everything it does once it is open.
    func start() {
        agent.executor.input.onPointer = { [weak self] p in
            self?.orb.agentPointer(at: p); self?.companion.point(at: p)
        }
        agent.executor.input.onClick = { [weak self] p in
            self?.orb.agentPointer(at: p); self?.companion.press(at: p)
        }
        agent.onLevel = { [weak self] level in self?.orb.level(level) }
        agent.onUserPointer = { [weak self] in self?.companion.userMoved() }
        agent.onPause = { [weak self] on in self?.pause(on) }
        agent.onTurnTaken = { [weak self] in
            self?.answerBubble.wasSpoken(); self?.showExample = false; self?.question = false
            self?.orb.endNotice()
        }
        agent.onAnswerPreview = { [weak self] prefix in
            guard let self else { return }
            if !self.answerBubble.isPreviewing {
                self.orb.hideCard()
                if self.live {
                    self.orb.state = .writing
                    self.workText = nil
                    if !self.userSpeaking { self.orb.say(nil) }
                }
            }
            self.answerBubble.update(prefix, final: false)
        }
        // A question answered while the task goes on: the bubble only, the orb keeps telling the task.
        agent.onAside = { [weak self] aside in
            guard let self else { return }
            switch aside {
            case .partial(let prefix): self.answerBubble.update(prefix, final: false, aside: true)
            case .answer(let question, let answer):
                self.answerBubble.update(answer, final: true, aside: true)
                self.conversation.answered(question, answer)
                self.orb.update(self.conversation)
            case .leftAlone(let left): self.leaveAlone(left)
            case .failed: self.answerBubble.update(Phrases.shown("I couldn't answer that just now."), final: true, aside: true)
            case .dropped: if self.answerBubble.isPreviewing, self.answerBubble.aside { self.answerBubble.dismiss() }
            }
        }
        answerBubble.onWritten = { [weak self] in self?.openForReply() }
        agent.onUserSpeech = { [weak self] speaking in
            guard let self, self.agent.voiceActive else { return }
            self.userSpeech(speaking)
        }
        // Closing a question lets it go; the orb keeps it.
        answerBubble.onClose = { [weak self] in
            guard let self, self.question else { return }
            self.question = false
            self.settle()
        }
        orb.onNoticeOver = { [weak self] in
            guard let self else { return }
            if !self.live { return self.paint() }
            if let back = self.workText { self.sayWork(back) } else if self.agent.voiceActive { self.settle() }
        }
        // While no model is set, the orb opens on nothing and a click on it opens the Vault. The list it opens holds the
        // question too: the bubble can go.
        orb.isReady = { Credentials.modelKey() != nil }
        orb.onOrbClick = { [weak self] in
            if let self, self.question { self.question = false; self.answerBubble.dismiss(); self.settle() }
            guard Credentials.modelKey() == nil else { return false }
            self?.openWhatIsMissing()
            return true
        }
        orb.onMic = { [weak self] in self?.toggleVoice() }
        orb.canStop = { [weak self] in self?.agent.hasTask ?? false }
        orb.onStop = { [weak self] in self?.stopAlone("Stopped with the button") }
        orb.onQuit = { NSApplication.shared.terminate(nil) }
        orb.onMenu = { [weak self] in
            let menu = NSMenu()
            menu.items = self?.menuBarLines() ?? []
            return menu
        }
        agent.onPhase = { [weak self] phase in
            guard let self else { return }
            // Finished or failed: the task is over even if the agent has not flagged it yet.
            switch phase {
            case .completed, .finished, .failed: self.orb.running = false
            default: self.orb.running = self.agent.running
            }
            self.listenForStop()
            if phase == .connecting, self.orb.typing { self.orb.fold() }  // keyboard back to the user's app
            self.show(phase)
        }
        agent.onInk = { [weak self] event in self?.ink.handle(event) }
        agent.reviewBackground = { [weak self] description in await self?.confirm.review(description) ?? false }
        agent.reviewSite = { [weak self] question in
            await self?.confirm.review(question, title: "Read this address?", accept: "Allow") ?? false
        }
        agent.onToolMade = { [weak self] tool in self?.offerToKeep(tool) }
        agent.onSecretPaste = { [weak self] question in
            await self?.confirm.review(question, title: "Paste a secret?", accept: "Paste") ?? false
        }
        // An action that needs the user's yes: the orb asks, and a ring stays where it will happen.
        agent.asks.onChange = { [weak self] question in
            guard let self else { return }
            guard let question else {
                self.confirm.close()
                self.companion.hide()
                if self.question { self.question = false; self.answerBubble.dismiss() }
                // Answered with a button or by voice: the field was open for the reply, and would take the keys of the action.
                if self.orb.typing { self.orb.fold() }
                self.hover(is: .working)
                return
            }
            self.hover(is: .asking)
            self.answerBubble.dismiss()  // the question says it already
            self.openForReply()
            if let point = question.point { self.companion.mark(point) }
            self.confirm.ask(question) { [weak self] yes in self?.agent.asks.answer(yes) }
        }
        // While a task runs, typing steers it instead of starting over.
        orb.onSubmit = { [weak self] text in
            guard let self, self.termsAccepted() else { return }
            if Credentials.modelKey() == nil {
                self.openWhatIsMissing()
                self.orb.say("Sign in with H to start", quiet: true, hold: 3)
                return
            }
            self.answerBubble.wasTyped()
            if self.agent.running { self.agent.steer(text) } else { self.agent.start(text, replying: self.answerBubble.isTalk) }
        }
        prepare()  // open the connection to Holo now, not on the first request
        chooseServer()
        // Load the voice model now, so the first ⌃H hears at once.
        if FinalWords.available { Task { _ = await FinalWords.start() } }
        buildMenu()
        menuBarIcon = MenuBarIcon { [weak self] in self?.menuBarLines() ?? [] }
        registerHotKey()
        DispatchQueue.global(qos: .utility).async { TaskLog.eraseOldRecordings() }
        // First launch, or a key or permission missing: the setup window (Granola-style permissions, the Vault).
        let setup = SetupWindowController.shared
        setup.model.onKeysChanged = { [weak self] in self?.prepare() }
        setup.model.onKeyWorks = { [weak self] in
            guard let self, !self.agent.running else { return }
            self.orb.say("Hover is ready", detail: "⌃H to talk", quiet: true, hold: 3)
        }
        setup.model.onServerChanged = { [weak self] in self?.serverChanged() }
        setup.model.onTermsAccepted = { [weak self] in
            self?.prepare(); self?.chooseServer(); self?.updates.refresh()
        }
        setup.model.onSpeechChanged = { [weak self] in
            ScribeLink.shared.shutdown(closeActive: true)
            if self?.agent.voiceActive == true && ScribeLink.enabled { ScribeLink.shared.prepare() }
            if FinalWords.available { Task { _ = await FinalWords.start() } }
            self?.buildMenu()
        }
        setup.model.onVoiceSettled = { [weak self] in
            guard let self, self.awaitsVoice, !self.agent.voiceActive, !self.agent.running else { return }
            self.sayHowToTalk()
        }
        setup.model.onFinish = { [weak self] in
            setup.close(); self?.welcome(talk: setup.model.startsTalking)
        }
        setup.model.onRestartToUpdate = { [weak self] in self?.updates.restart() }
        setup.model.onUpdateChecksChanged = { [weak self] in self?.updates.refresh() }
        updates.onChange = { [weak self] in
            guard let self else { return }
            setup.model.updateReady = self.updates.ready
            self.buildMenu()
        }
        updates.start()
        if SetupModel.needsSetup {
            let start: SetupModel.Page = Terms.accepted || !Preferences.setupDone ? .welcome : .terms
            let resume = Terms.accepted ? Preferences.setupResumePage : nil
            setup.showOnboarding(page: resume.flatMap(SetupModel.Page.init(rawValue:)) ?? start)
        } else if !CGPreflightScreenCaptureAccess() {
            setup.showSettings(tab: .permissions)
        }
        // The widget says what is missing until it is set.
        if Credentials.modelKey() == nil {
            orb.say("Sign in with H", detail: "click to connect", hold: 8)
        }
        runDevelopmentTask()
    }

    /// `scripts/dev.sh "TASK"`: the task to start once Hover is open and set up. Not a link: a page could open one.
    private func runDevelopmentTask() {
        guard let task = ProcessInfo.processInfo.environment["HOVER_TASK"], !task.isEmpty else { return }
        unsetenv("HOVER_TASK")  // Hover can open itself again
        guard !SetupModel.needsSetup, CGPreflightScreenCaptureAccess() else { return }
        agent.start(task)
    }

    // MARK: talking first

    /// While Hover listens after the setup, an example of what to say, until the first request.
    private var showExample = false

    /// The setup is over: Hover listens if its button said so, else it says how to talk to it. The text field stays closed.
    private func welcome(talk: Bool) {
        showExample = true
        if talk { agent.startVoice() } else { sayHowToTalk() }
    }

    /// The user was told that the voice model is still on its way.
    private var awaitsVoice = false

    func sayHowToTalk() {
        awaitsVoice = false
        if SetupWindowController.shared.model.voiceComing {
            sayVoiceIsComing()
        } else if Ears.available {
            orb.say("Press ⌃H and say what you need", quiet: true, hold: 6)
        } else {
            orb.say("Press ⌃H to choose a voice", detail: "⌃⌘H to type", quiet: true, hold: 6)
        }
    }

    private func sayVoiceIsComing() {
        awaitsVoice = true
        orb.say("The voice model is not ready yet", detail: "⌃⌘H to type", quiet: true, hold: 6)
    }

    /// The microphone on the sphere says that Hover listens. Words come only after the setup, as an example.
    private func sayListening() {
        guard showExample else { return orb.say(nil) }
        orb.say("Try “open my calendar”", detail: "⌃H to stop", quiet: true)
    }

    // MARK: off, listening, working

    private var calm = CalmState()
    private var calmChange: DispatchWorkItem?
    /// The orb follows every word and step instead of the calm states (`liveCaptions`).
    var live: Bool { Preferences.liveCaptions }
    /// Hover asked something and the user has not answered: the question and "Waiting for you" stay.
    private var question = false { didSet { orb.asking = question } }

    /// What Hover is doing now; the orb shows it when it may change.
    private func hover(is state: CalmState.Shown, lasting: Double = 0) {
        guard !live, !(state == .working && (userSpeaking || paused)) else { return }
        let before = calm.shown
        calm.now(state, lasting: lasting, at: ProcessInfo.processInfo.systemUptime)
        if calm.shown != before { paint() }
        calmChange?.cancel()
        guard let due = calm.due else { return }
        let work = DispatchWorkItem { [weak self] in
            if self?.calm.change(at: ProcessInfo.processInfo.systemUptime) == true { self?.paint() }
        }
        calmChange = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, due - ProcessInfo.processInfo.systemUptime) + 0.02, execute: work)
    }

    private func paint() {
        switch calm.shown {
        case .off:
            orb.state = .waiting; orb.ink = .steel
            orb.say(nil)
        case .listening:
            orb.state = .listening; orb.ink = .iris
            if !orb.noticing { sayListening() }
        case .working:
            orb.state = .thinking; orb.ink = .iris
            if !orb.noticing { orb.say("Working") }
        case .paused:
            orb.state = .waiting; orb.ink = .paper
            orb.say("Paused", detail: Self.pausedHint)
        case .delayed(let text):
            orb.state = .thinking; orb.ink = .iris
            orb.say(text)
        case .asking:
            orb.state = .asking; orb.ink = .paper
            orb.say("Waiting for you")
        case .failed:
            orb.state = .failed; orb.ink = .red
            orb.say(nil)  // the card says why
        }
    }

    /// The user's hand paused the task (`touchPauses`). A question that is open stays: a touch does not answer it.
    private var paused = false
    private static let pausedHint = "goes on when you let go · Esc twice stops"
    private func pause(_ on: Bool) {
        paused = on
        if on { companion.userMoved() }  // a click, a key or the wheel: the pointer is theirs too
        guard agent.busy, !question, orb.state != .asking else { return }
        record { $0.now = on ? "Paused" : live ? workText ?? "Working" : "Working" }  // the list under the orb says the same
        hover(is: on ? .paused : .working)
        guard live else { return }
        orb.state = on ? .waiting : .thinking; orb.ink = on ? .paper : .iris
        if on { orb.say("Paused", detail: Self.pausedHint) } else { orb.say(workText) }
    }

    /// The user's turn to speak: the microphone's badge fills and the agent waits.
    private func userSpeech(_ speaking: Bool) {
        userSpeaking = speaking
        orb.micState = speaking ? .hearing : .listening
        guard live else {
            if agent.busy && calm.shown == .asking { return }  // the question before a click is still open
            if speaking {
                hover(is: .listening, lasting: agent.busy ? 0.4 : 0)
            } else if agent.busy {
                hover(is: .working)
            } else {
                settle()
            }
            return
        }
        if speaking {
            if !agent.busy { orb.state = .listening; orb.ink = .iris }
            orb.say("Hearing you…", detail: agent.busy ? "paused" : nil)
        } else if let back = workText {
            orb.say(back, detail: "talk to steer")  // it was not for Hover: back to the task
        } else if !agent.busy {
            settle()
        }
    }

    func toggleLiveCaptions() {
        Preferences.liveCaptions.toggle()
        buildMenu()
        calm = CalmState()
        if agent.busy { hover(is: .working) } else { settle() }
    }

    func toggleGlassLook() {
        Preferences.glassLook.toggle()
        buildMenu()
        orb.dress()
        menuBarIcon?.dress()
    }

    // MARK: presenting the agent's state

    private var seed = Int.random(in: 0...999)
    /// Hover does nothing about words it heard, and says why. A question takes the caption, unless an answer is on it.
    private func leaveAlone(_ left: LeftAlone) {
        if left.asks, answerBubble.isFree, !question {
            answerBubble.update(Phrases.leftAlone(left), final: true, aside: true, action: { [weak self] in self?.agent.takeAnyway(left.words) })
            return
        }
        if answerBubble.isFree { answerBubble.dismiss() }  // the question about the words before
        let notice = Phrases.notice(left)
        orb.say(notice.text, detail: notice.hint, quiet: true, hold: notice.hint == nil ? 2.5 : 6)
    }

    /// What the capsule said about the task before the user started speaking (to put it back).
    private var workText: String?
    private var userSpeaking = false
    /// What the list under the orb shows.
    private var conversation = Conversation()
    /// The request the agent was on when the current story began.
    private var storyRequest: String?

    private func record(_ change: (inout Activity) -> Void) {
        change(&conversation.current)
        orb.update(conversation)
    }

    private func beginStory(_ request: String?) {
        conversation.begin(request)
        orb.update(conversation)
    }

    /// The capsule while a task runs; with the microphone on, a reminder that talking steers it.
    private func sayWork(_ text: String) {
        workText = text
        record { $0.now = paused ? "Paused" : live ? text : "Working" }
        guard live, !userSpeaking, !paused, !orb.noticing else { return }
        orb.say(text, detail: agent.voiceActive ? "talk to steer" : nil)
    }
    private var thinkCount = 0
    private var stepCaption = StepCaption()
    private var taskStartedAt: Date?
    private var settleWork: DispatchWorkItem?

    /// Why a task stopped, in words, for the result card.
    static let stopReasons: [String: String] = [
        "Escape pressed twice": "You pressed Esc twice.", "Stop shortcut pressed": "You pressed ⌘⇧.",
        "Stopped from the Dock": "Stopped from the Dock.",
        "Stopped from the menu": "Stopped from the menu.", "Stopped with the button": "You pressed Stop.", "Stopped": "You said stop.",
        "Blocked or interrupted by user input.": "You took the mouse or the keyboard.",
        "Spoken input changed": "You changed the spoken language.",
        "Background mode changed": "You turned work in the background on or off.",
        "The model server changed": "You changed the model server.",
        "Background task stopped because you switched to the selected app.": "You switched to the app of the background task.",
    ]

    /// A question asked by keyboard is answered by keyboard: the field opens again, under the question itself.
    /// A conversation typed under the answers goes on there, unless the user went on to something else.
    private func openForReply() {
        guard question, !agent.voiceActive else {
            if answerBubble.isTalk, orb.stayedHere { answerBubble.openField(takingKeyboard: true, passing: true) }
            return
        }
        if !orb.typing, !answerBubble.openField(takingKeyboard: orb.stayedHere) { orb.typeForReply() }
        if !live { settle() }
    }

    /// ⌃⌘H: the field under the answer on screen, else the one of the orb.
    func toggleTyping() { if !answerBubble.toggleField() { orb.toggleTyping() } }

    /// The orb's rest state: listening (Iris, with the voice) or the microphone off (graphite).
    private func settle(after seconds: Double = 0) {
        settleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.workText = nil
            let on = self.agent.voiceActive
            self.orb.micState = !on ? .off : self.userSpeaking ? .hearing : .listening
            guard self.live else { return self.hover(is: self.question ? .asking : on ? .listening : .off) }
            self.orb.state = on ? .listening : .waiting; self.orb.ink = on ? .iris : .steel
            if !on { self.orb.say(nil) } else if !self.userSpeaking, !self.orb.noticing { self.sayListening() }
        }
        settleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// The orb's picture of an action: typing writes, going somewhere searches, scrolling reads,
    /// clicks and keys work.
    static func orbState(forCaption caption: String) -> Sphere.State {
        let verb = caption.components(separatedBy: " · ").first ?? ""
        switch verb {
        case "Type": return .writing
        case "Open", "Go to": return .searching
        case "Scroll": return .reading
        default: return .working
        }
    }

    /// `acts`: Hover's hand is on the screen.
    private func beginTask(acts: Bool = false) {
        answerBubble.taskMoved(acts: acts)
        question = false
        let asked = agent.askedRequest
        // A new order can replace the running task: that is another story.
        let replaced = asked != nil && storyRequest != nil && asked != storyRequest
        if taskStartedAt == nil || replaced {
            orb.hideCard()
            taskStartedAt = Date(); seed = Int.random(in: 0...999); thinkCount = 0; stepCaption = StepCaption()
            beginStory(asked)
            storyRequest = asked
        } else if storyRequest == nil, let asked {
            storyRequest = asked
            record { $0.request = asked }
        }
        settleWork?.cancel()
    }

    private func show(_ phase: Agent.Phase) {
        switch phase {
        case .connecting: hover(is: agent.voiceActive ? .listening : .working)
        case .thinking, .reasoning, .acting, .caption: hover(is: .working)
        default: break
        }
        switch phase {
        case .idle: break
        case .connecting:
            beginTask()
            if agent.voiceActive {
                orb.micState = .listening
                if live { orb.state = .listening; orb.ink = .iris; sayListening() }
            } else {
                if live { orb.state = .thinking; orb.ink = .iris }
                sayWork(Quip.pick(Quip.waking, seed: seed))
            }
        case .listening:
            // A successful voice reply returns to listening immediately.
            if answerBubble.isPreviewing { answerBubble.taskMoved() }
            companion.finish()
            // A shortcut, or a request taken back, ends here without an answer.
            record { $0.now = nil }
            taskStartedAt = nil
            settle()
        case .thinking where !live || Preferences.steadyCaption, .reasoning:
            beginTask()
            if live { orb.state = phase == .reasoning ? .planning : .thinking; orb.ink = .iris }
            sayWork(stepCaption.waiting(reasoning: phase == .reasoning, start: Quip.pick(Quip.thinking, seed: seed)))
        case .thinking:
            beginTask()
            if orb.state != .thinking && orb.state != .planning { thinkCount += 1 }
            // Stuck a while: the orb plans (its cloud settles into a grid) instead of just turning.
            orb.state = thinkCount > 3 ? .planning : .thinking; orb.ink = .iris
            sayWork(Quip.pick(thinkCount > 3 ? Quip.thinkingHard : Quip.thinking, seed: seed + thinkCount))
        case .acting:
            beginTask(acts: true)
            guard live else { break }
            if orb.state == .thinking || orb.state == .planning || orb.state == .waiting { orb.state = .working }
            orb.ink = .iris
        case .caption(let text):
            beginTask()
            if live { orb.state = Self.orbState(forCaption: text); orb.ink = .iris }
            stepCaption.acted(Quip.doing(text))
            sayWork(Quip.doing(text))
            companion.say(text)
        case .delayed(let text):
            beginTask()
            if !paused { hover(is: .delayed(text)) }
            if live, !paused { orb.state = .thinking; orb.ink = .iris }
            sayWork(text)
            record { $0.now = text }
        case .asks(let text):
            beginTask()
            question = true
            hover(is: .asking)
            if live { orb.state = .asking; orb.ink = .paper; orb.say("Waiting for you") }
            record { $0.now = text }
            companion.finish()
            answerBubble.update(text, final: true, stays: true)
        case .heard(let text):
            // The user's words as they come, while they speak (the agent is paused meanwhile).
            guard live, userSpeaking || !agent.busy else { break }
            orb.say("“" + text + "”", detail: agent.busy ? "paused" : nil)
        case .said: break
        case .completed:
            // No success card, bubble or synthetic "Done" in the activity list, except for what was done out of sight.
            let places = agent.takeWorkedIn(), done = places.isEmpty ? nil : Phrases.done(in: places.map(\.name))
            if let done { answerBubble.update(done, final: true, show: { places.last?.show() }) } else { answerBubble.taskMoved() }
            companion.finish()
            record {
                $0.outcome = done; $0.failed = false; $0.now = nil
            }
            workText = nil
            orb.hideCard()
            if live { orb.say(nil) }
            taskStartedAt = nil
            settle()
        case .finished(let answer):
            companion.finish()
            record {
                $0.outcome = answer; $0.failed = false; $0.answered = true; $0.now = nil
            }
            workText = nil
            orb.hideCard()
            // A question, the one before an order included, stays until the user answers it.
            question = ReplyPolicy.asksBack(answer)
            let place = agent.takeWorkedIn().last
            // The open list already shows an answer.
            if orb.listed, !question {
                answerBubble.dismiss()
            } else {
                answerBubble.update(answer, final: true, stays: question, show: place.map { place in { place.show() } })
            }
            // Closed while it was being written: no question is on screen, and nothing would ever say that it is written.
            if question, answerBubble.isFree { question = false }
            taskStartedAt = nil
            if live { orb.say(nil); orb.state = .done; orb.ink = .iris }
            // A typed request: the field opens once the question is written, and the sphere waits until then.
            if live || !question || agent.voiceActive { settle(after: live ? 1.4 : 0) }
        case .failed(let message):
            question = false
            answerBubble.dismiss()
            companion.finish()
            let clean = message.trimmingCharacters(in: .whitespacesAndNewlines)
            let stopped = Self.stopReasons[clean] ?? (clean.hasPrefix("Stopped") ? clean : nil)
            // With no task under way, this is not about the last answer: a failure gets its own story, a stop has none.
            if taskStartedAt == nil, stopped == nil {
                let asked = agent.askedRequest
                beginStory(asked == storyRequest ? nil : asked)
                storyRequest = asked
            }
            if taskStartedAt != nil || stopped == nil {
                record {
                    $0.outcome = localWords(Phrases.shown(stopped ?? clean)); $0.failed = stopped == nil; $0.now = nil
                }
            }
            let long = taskStartedAt.map { Date().timeIntervalSince($0) > 20 } ?? false
            if let stopped {
                orb.result(.stopped, title: Quip.pick(Quip.stopped, seed: seed), body: stopped, long: false)
                settle()
            } else {
                orb.state = .failed; orb.ink = .red
                workText = nil
                orb.say(nil)
                hover(is: .failed)
                orb.result(.failed, title: Quip.pick(Quip.failed, seed: seed), body: clean, long: long || !live)
                settle(after: 2)
            }
            taskStartedAt = nil
        }
    }

    // MARK: what the menus and the shortcuts do

    /// The speech-to-text engines this Mac can use: the cloud ones once connected, the default first, Parakeet on this Mac, and
    /// the GPU Whisper pod once its address is set (`whisperURL`).
    static func speechEngines() -> [(id: String, title: String)] {
        var out: [(id: String, title: String)] = []
        if CloudSpeech.hasElevenLabs, !LocalOnly.on { out.append(("elevenlabs", "ElevenLabs")) }
        if Credentials.gradiumKey() != nil, !LocalOnly.on { out.append(("gradium", "Gradium")) }
        for service in VoiceServer.services where VoiceServer.connected(service.engine) != nil && !LocalOnly.on {
            out.append((service.engine, service.item.title))
        }
        if let server = VoiceServer.connected(VoiceServer.own), LocalOnly.allows(server.base) { out.append((VoiceServer.own, server.model)) }
        out.append(("local", Parakeet.installed ? "On this Mac (Parakeet)" : "On this Mac (download…)"))
        if let url = Preferences.whisperURL, LocalOnly.allows(URL(string: url)) { out.append(("whisper-gpu", "Whisper large-v3 · GPU pod")) }
        return out
    }

    /// The engine in use: a cloud engine without its key falls back to this Mac.
    static var speechEngineInUse: String {
        let engine = CloudSpeech.engine
        if engine == "whisper-gpu" { return engine }
        return ScribeLink.enabled || VoiceServer.current != nil ? engine : "local"
    }

    /// Applies from the next thing the user says: the pre-connected cloud session is replaced by one of the new engine.
    func hear(with engine: String, called title: String) {
        // The model is not on this Mac yet: its download is in Settings.
        if engine == "local", !Parakeet.installed { return openVault() }
        Preferences.speechEngine = engine
        ScribeLink.shared.shutdown()
        if ScribeLink.enabled { ScribeLink.shared.prepare() }
        if FinalWords.available { Task { _ = await FinalWords.start() } }
        SetupWindowController.shared.model.refreshKeys()
        buildMenu()
        orb.say("Speech: \(title)", quiet: true, hold: 3)
    }

    /// `code`: a language, empty for any.
    func hear(language code: String) {
        guard code != SpokenLanguage.chosen ?? "" else { return }
        if agent.voiceActive { confirm.finish(false); agent.stop("Spoken input changed") }
        Preferences.spokenLanguage = code.isEmpty ? nil : code
        ScribeLink.shared.shutdown()
        buildMenu()
    }

    func toggleBackground() {
        if agent.running { confirm.finish(false); agent.stop("Background mode changed") }
        agent.settings.background.toggle()
        Preferences.background = agent.settings.background
        buildMenu()
        orb.say(
            agent.settings.background ? "Background: I work in your app, you keep the screen" : "Background off: I use the pointer",
            quiet: true, hold: 3)
    }

    func stopFromDock() { confirm.finish(false); agent.stop("Stopped from the Dock") }
    func clearInk() { ink.handle(.clear(id: nil)) }

    func openBar() { orb.type() }
    func forgetConversation() { agent.forgetConversation() }
    func stopTask() { confirm.finish(false); agent.stop("Stopped from the menu") }
    func stopTaskAlone() { stopAlone("Stopped from the menu") }
    /// With the microphone on, Hover goes on listening.
    private func stopAlone(_ reason: String) { confirm.finish(false); agent.stopTask(reason) }
    func stopFromShortcut() { confirm.finish(false); agent.stop("Stop shortcut pressed") }

    func prepare() { if Terms.accepted { agent.prepare() } }

    /// H, or the user's own server. On this Mac, what was open to the outside closes now.
    private func serverChanged() {
        confirm.finish(false)
        agent.serverChanged()
        ScribeLink.shared.shutdown(closeActive: true)
        if FinalWords.available { Task { _ = await FinalWords.start() } }
        prepare()
        chooseServer()
        updates.refresh()
        buildMenu()
        guard Credentials.modelKey() != nil else { return }
        orb.say(LocalOnly.on ? "Nothing leaves this Mac" : "Hover is ready", detail: "⌃H to talk", quiet: true, hold: 3)
    }

    /// Asks again at each launch which of H's servers takes the key: the access of an account can change.
    private func chooseServer() {
        guard Terms.accepted, let key = Credentials.holoKey() else { return }
        Task { if await HServer.choose(key: key) { prepare() } }
    }

    /// Before anything looks at the screen or listens: true, or the terms are shown.
    func termsAccepted() -> Bool {
        if !Terms.accepted { SetupWindowController.shared.showOnboarding(page: .terms) }
        return Terms.accepted
    }

    /// Both ⌃H and ⌃⌥V toggle listening.
    func toggleVoice() {
        if agent.voiceActive || agent.voiceOpening {
            answerBubble.dismiss()
            confirm.finish(false); agent.stop(nil); companion.finish()
            orb.state = .waiting; orb.ink = .steel
            orb.micState = .off
            userSpeaking = false; question = false
            record { $0.now = nil }
            hover(is: .off)
            orb.say("Mic off · ⌃H to talk", quiet: true, hold: 2.5)
        } else {
            guard canListen() else { return }
            if orb.typing { orb.fold() }
            orb.followMouseScreen()
            agent.startVoice()
        }
    }

    /// A key or a voice is missing: the Vault, or the setup at the page where it is while it is not over. They share one window.
    private func openWhatIsMissing() {
        let setup = SetupWindowController.shared
        if Preferences.setupDone { setup.showSettings(tab: .vault) } else { setup.showOnboarding() }
    }

    /// The terms come first, then the choice of a voice.
    private func canListen() -> Bool { termsAccepted() && voiceChosen() }

    /// Whether something can hear the user; otherwise opens Settings, where they choose what does.
    private func voiceChosen() -> Bool {
        if SetupWindowController.shared.model.voiceComing { sayVoiceIsComing(); return false }
        if Ears.available { return true }
        openWhatIsMissing()
        orb.say(
            FinalWords.knows(SpokenLanguage.chosen) ? "Choose a voice to talk to Hover" : "This language needs ElevenLabs", quiet: true, hold: 4)
        return false
    }

    func openLogs() {
        try? FileManager.default.createDirectory(at: TaskLog.root, withIntermediateDirectories: true)
        NSWorkspace.shared.open(TaskLog.root)
    }
    func openSettings() { SetupWindowController.shared.showSettings(tab: .permissions) }
    func openVault() { SetupWindowController.shared.showSettings(tab: .vault) }

    /// The menu line about updates, in a build that has them.
    var updateTitle: String { updates.ready.map { "Restart to Update to Hover \($0)" } ?? "Check for Updates…" }
    func update() { if updates.ready == nil { updates.check() } else { updates.restart() } }

    // MARK: links

    /// A `hover://` link, whoever opened it: `main.swift` lists them.
    func open(_ url: URLComponents) {
        guard ["hover", "holoprime"].contains(url.scheme) else { return }
        let value = { (name: String) in url.queryItems?.first { $0.name == name }?.value }
        let scripting = Preferences.allowURLControl
        switch url.host {
        case "preview" where !scripting, "details" where !scripting, "orbdebug" where !scripting:
            NSLog("Hover: ignored \(url.host ?? "") URL (allowURLControl is off)")
            return
        case "preview":  // visual only: the orb, the agent's pointer, the list and the result card, with made-up steps
            let q = CGEvent(source: nil)?.location ?? .zero
            let request = value("request") ?? "Find Dalia Ivers on LinkedIn and open her profile"
            let steps: [(Double, () -> Void)] = [
                (
                    0.0,
                    { [weak self] in
                        self?.show(.connecting); self?.record { $0.request = request }
                    }
                ),
                (0.8, { [weak self] in self?.show(.thinking) }),
                (1.6, { [weak self] in self?.show(.caption("Open · Google Chrome")) }),
                (
                    2.4,
                    { [weak self] in
                        self?.show(.caption("Click · Search bar")); self?.companion.press(at: q)
                    }
                ),
                (3.2, { [weak self] in self?.show(.caption("Type · Dalia Ivers")) }),
                (4.0, { [weak self] in self?.show(.caption("Keys · cmd+a, cmd+c")) }),
                (
                    4.8,
                    { [weak self] in
                        self?.show(.caption("Click · Dalia Ivers, Product Designer")); self?.companion.press(at: q)
                    }
                ),
                (5.8, { [weak self] in self?.show(Agent.isAnswerRequest(request) ? .finished(value("answer") ?? "Preview") : .completed) }),
            ]
            for (t, f) in steps { DispatchQueue.main.asyncAfter(deadline: .now() + t) { f() } }
            return
        case "details":  // visual only: open or close the list under the orb
            orb.toggleDetails()
            return
        case "orbdebug":
            if let data = try? JSONSerialization.data(withJSONObject: orb.debugInfo(), options: [.sortedKeys]) {
                try? data.write(to: TaskLog.root.appendingPathComponent("orb-debug.json"))
            }
            return
        case "permissions":  // read-only: what macOS actually grants this build
            let status: [String: Any] = [
                "accessibility": AXIsProcessTrusted(), "screenRecording": CGPreflightScreenCaptureAccess(),
                "microphone": VoiceIO.permission, "at": ISO8601DateFormatter().string(from: Date()),
            ]
            try? FileManager.default.createDirectory(at: TaskLog.root, withIntermediateDirectories: true)
            if let data = try? JSONSerialization.data(withJSONObject: status, options: [.sortedKeys]) {
                try? data.write(to: TaskLog.root.appendingPathComponent("permissions.json"))
            }
            return
        case "composer": toggleTyping(); return
        case "stop": confirm.finish(false); agent.stop("Stopped from the menu"); return
        case "run" where !scripting:
            guard let task = value("task").flatMap(LinkTask.init), NSApplication.shared.modalWindow == nil else { return }
            guard !agent.running else { orb.say("Ignored a link: a task is running", quiet: true, hold: 3); return }
            LinkReview.ask(task) { [weak self] yes in if yes, self?.agent.running == false { self?.orb.onSubmit?(task.text) } }
            return
        default:
            guard scripting else { NSLog("Hover: ignored \(url.host ?? "") URL (allowURLControl is off)"); return }
            guard termsAccepted() else { return }
        }
        switch url.host {
        case "run": if let t = value("task") { agent.start(t) }
        case "exec": if let l = value("lines") { agent.exec(l) }
        case "voice": agent.startVoice()
        case "resume": agent.resume()
        case "steer": if let t = value("text") { agent.steer(t) }
        case "snapshot":  // debug: the screen including Hover's own overlays
            Task {
                let f = try? await ScreenCapture.capture(display: ScreenCapture.displayUnderPointer(), includeOwnWindows: true)
                try? f?.jpeg.write(to: TaskLog.root.appendingPathComponent("snapshot.jpg"))
            }
        default: break
        }
    }
}
