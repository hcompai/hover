import AppKit
import Carbon.HIToolbox
import DiveKit

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let agent = Agent()
    let companion = Companion()
    let composer = Composer()
    let orb = StatusOrb()
    let answerBubble = AnswerBubble()
    let ink = InkOverlay()
    let confirm = ConfirmPill()
    let updates = Updater()
    var keepOffer: Task<Void, Never>?
    var stopHotKeys: [UInt32: EventHotKeyRef] = [:]
    var voiceHotKey: EventHotKeyRef?
    var talkHotKey: EventHotKeyRef?
    var hotKey: EventHotKeyRef?

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleURL(_:reply:)),
            forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    func applicationWillTerminate(_ notification: Notification) { SystemCursor.hidden = false }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // One Hover at a time: a second copy opens the first again, as a click on its Dock icon does, and quits.
        if let id = Bundle.main.bundleIdentifier,
            let other = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: { $0 != NSRunningApplication.current })
        {
            other.activate()
            guard let first = other.bundleURL else { return NSApp.terminate(nil) }
            NSWorkspace.shared.openApplication(at: first, configuration: .init()) { _, _ in
                DispatchQueue.main.async { NSApp.terminate(nil) }
            }
            return
        }
        NSApp.setActivationPolicy(.regular)  // a Dock app
        // `-setupOnly YES`: only the setup window (to try it next to a running Hover).
        if Preferences.setupOnly {
            buildMenu()
            SetupWindowController.shared.model.onFinish = { NSApp.terminate(nil) }
            SetupWindowController.shared.showOnboarding(page: .welcome)
            return
        }
        agent.executor.input.onPointer = { [weak self] p in
            self?.orb.agentPointer(at: p); self?.answerBubble.agentPointer(at: p); self?.companion.point(at: p)
        }
        agent.executor.input.onClick = { [weak self] p in
            self?.orb.agentPointer(at: p); self?.answerBubble.agentPointer(at: p); self?.companion.press(at: p)
        }
        agent.onLevel = { [weak self] level in
            self?.orb.level(level); self?.composer.level(level)
        }
        agent.onUserPointer = { [weak self] in self?.companion.userMoved() }
        agent.onPause = { [weak self] on in self?.pause(on) }
        agent.onTurnTaken = { [weak self] in
            self?.answerBubble.dismiss(); self?.showExample = false; self?.question = false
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
        // A question answered while the task goes on: the caption only, the orb keeps telling the task.
        agent.onAside = { [weak self] aside in
            guard let self else { return }
            switch aside {
            case .partial(let prefix): self.answerBubble.update(prefix, final: false, aside: true)
            case .answer(let question, let answer):
                self.answerBubble.update(answer, final: true, aside: true)
                self.conversation.answered(question, answer)
                self.orb.update(self.conversation)
            case .failed: self.answerBubble.update("I couldn't answer that just now.", final: true, aside: true)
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
            guard let self, !self.live else { return }
            self.paint()
        }
        // While the H key is missing, a click on the orb opens the Vault. The list it opens holds the question too: the
        // caption can go.
        orb.onOrbClick = { [weak self] in
            if let self, self.question { self.question = false; self.answerBubble.dismiss(); self.settle() }
            guard Credentials.holoKey() == nil else { return false }
            SetupWindowController.shared.showSettings(tab: .vault)
            return true
        }
        // The widget opens the composer, or the Vault while the H key is missing.
        orb.onOpen = { [weak self] in
            if Credentials.holoKey() == nil { SetupWindowController.shared.showSettings(tab: .vault) } else { self?.composer.show() }
        }
        orb.onMic = { [weak self] in self?.toggleVoice() }
        orb.onQuit = { NSApp.terminate(nil) }
        orb.onMenu = { [weak self] in
            let menu = NSMenu()
            menu.items = self?.menuBarLines() ?? []
            return menu
        }
        composer.orbFrame = { [weak self] in self?.orb.capsule ?? .zero }
        composer.onOpenChange = { [weak self] open in
            if open { self?.orb.followMouseScreen() }
            self?.orb.setHidden(open)
        }
        agent.onPhase = { [weak self] phase in
            guard let self else { return }
            // Finished or failed: the task is over even if the agent has not flagged it yet.
            switch phase {
            case .completed, .finished, .failed: self.composer.running = false
            default: self.composer.running = self.agent.running
            }
            self.listenForStop()
            self.composer.voice = self.agent.voiceActive || phase == .listening
            if phase == .connecting { self.composer.handOff() }  // keyboard back to the user's app
            self.show(phase)
        }
        agent.onInk = { [weak self] event in self?.ink.handle(event) }
        agent.reviewBackground = { description in await WindowReview().ask(description) }
        agent.reviewSite = { question in await WindowReview().ask(question, title: "Read this address?", accept: "Allow") }
        agent.onToolMade = { [weak self] tool in self?.offerToKeep(tool) }
        agent.onSecretPaste = { question in await WindowReview().ask(question, title: "Paste a secret?", accept: "Paste") }
        // An action that needs the user's yes: the orb asks, and the pill next to the target has the question and its buttons.
        agent.asks.onChange = { [weak self] question in
            guard let self else { return }
            guard let question else {
                self.confirm.close()
                if self.question { self.question = false; self.answerBubble.dismiss() }
                self.hover(is: .working)
                return
            }
            self.hover(is: .asking)
            self.answerBubble.dismiss()  // the pill says it already
            self.openForReply()
            self.confirm.ask(question) { [weak self] yes in self?.agent.asks.answer(yes) }
        }
        agent.onUnsureYes = { [weak self] question, words in
            guard let self else { return }
            guard let question else { self.orb.say(words, quiet: true, hold: 6); return }
            self.confirm.ask(question.noting(words)) { [weak self] yes in self?.agent.asks.answer(yes) }
        }
        // While a task runs, typing in the bar steers it instead of starting over.
        // Mic: start (or end) a voice conversation. The bar folds into the orb, which shows the microphone.
        composer.onVoice = { [weak self] in
            guard let self else { return }
            if self.agent.voiceActive {
                self.confirm.finish(false); self.agent.stop("Stopped from composer")
                self.composer.release()
            } else if self.canListen() {
                self.composer.release()
                self.agent.startVoice()
            }
        }
        composer.onSubmit = { [weak self] text in
            guard let self, self.termsAccepted() else { return }
            if Credentials.holoKey() == nil {
                SetupWindowController.shared.showSettings(tab: .vault)
                self.orb.say("Sign in with H to start", quiet: true, hold: 3)
                return
            }
            if self.agent.running { self.agent.steer(text) } else { self.agent.start(text) }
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
        setup.model.onTermsAccepted = { [weak self] in
            self?.prepare(); self?.chooseServer(); self?.updates.refresh()
        }
        setup.model.onSpeechChanged = { [weak self] in
            ScribeLink.shared.shutdown(closeActive: true)
            if self?.agent.voiceActive == true && ScribeLink.enabled { ScribeLink.shared.prepare() }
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
        if Credentials.holoKey() == nil {
            orb.say("Sign in with H", detail: "click to connect", hold: 8)
        }
        NotificationCenter.default.addObserver(forName: Vault.didChange, object: nil, queue: .main) { [weak self] notification in
            guard notification.object as? String == Vault.hModels.id else { return }
            MainActor.assumeIsolated {
                guard let self, Credentials.holoKey() != nil, !self.agent.running else { return }
                self.orb.say("Hover is ready", detail: "⌃H to talk", quiet: true, hold: 3)
            }
        }
        composer.release()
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

    private func sayHowToTalk() {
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

    private func sayListening() {
        let hint = showExample ? "try “open my calendar”" : "speak anytime"
        orb.say("Listening · " + hint, detail: showExample ? "⌃H to stop" : nil, quiet: true)
    }

    // MARK: off, listening, working

    private var calm = CalmState()
    private var calmChange: DispatchWorkItem?
    /// The orb follows every word and step instead of the calm states (`liveCaptions`).
    private var live: Bool { Preferences.liveCaptions }
    /// Hover asked something and the user has not answered: the question and "Waiting for you" stay.
    private var question = false { didSet { composer.asking = question } }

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
            orb.say("Listening", detail: showExample ? "try “open my calendar”" : nil)
        case .working:
            orb.state = .thinking; orb.ink = .iris
            orb.say("Working")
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

    @objc func toggleLiveCaptions() {
        Preferences.liveCaptions.toggle()
        buildMenu()
        calm = CalmState()
        if agent.busy { hover(is: .working) } else { settle() }
    }

    // MARK: presenting the agent's state

    private var seed = Int.random(in: 0...999)
    /// What the capsule said about the task before the user started speaking (to put it back).
    private var workText: String?
    private var userSpeaking = false
    private var menuBarIcon: MenuBarIcon?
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
        guard live, !userSpeaking, !paused else { return }
        orb.say(text, detail: agent.voiceActive ? "talk to steer" : nil)
    }
    private var thinkCount = 0
    private var stepCaption = StepCaption()
    private var taskStartedAt: Date?
    private var settleWork: DispatchWorkItem?

    /// Why a task stopped, in words, for the result card.
    static let stopReasons: [String: String] = [
        "Escape pressed twice": "You pressed Esc twice.", "Stop shortcut pressed": "You pressed ⌘⇧.",
        "Stopped from the Dock": "Stopped from the Dock.", "Stopped from composer": "Stopped from the bar.",
        "Stopped from the menu": "Stopped from the menu.", "Stopped": "You said stop.",
        "Blocked or interrupted by user input.": "You took the mouse or the keyboard.",
    ]

    /// A question asked by keyboard is answered by keyboard: the field opens again.
    private func openForReply() {
        guard question, !agent.voiceActive else { return }
        if !composer.isVisible { composer.showForReply() }
        if !live { settle(after: 0.2) }  // once the orb has stepped aside
    }

    /// The orb's rest state: listening (Iris, with the voice) or the microphone off (graphite).
    private func settle(after seconds: Double = 0) {
        settleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.workText = nil
            let on = self.agent.voiceActive
            self.orb.micState = !on ? .off : self.userSpeaking ? .hearing : .listening
            self.orb.passThrough = false
            guard self.live else { return self.hover(is: self.question ? .asking : on ? .listening : .off) }
            self.orb.state = on ? .listening : .waiting; self.orb.ink = on ? .iris : .steel
            if !on { self.orb.say(nil) } else if !self.userSpeaking { self.sayListening() }
        }
        settleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// The orb's picture of an action: typing writes, going somewhere searches, scrolling reads,
    /// clicks and keys work.
    static func orbState(forCaption caption: String) -> ThinkingOrbView.State {
        let verb = caption.components(separatedBy: " · ").first ?? ""
        switch verb {
        case "Type": return .writing
        case "Open", "Go to": return .searching
        case "Scroll": return .reading
        default: return .working
        }
    }

    private func beginTask() {
        answerBubble.taskMoved()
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
        orb.passThrough = true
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
            beginTask()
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
            // No success card, bubble or synthetic "Done" in the activity list.
            answerBubble.taskMoved()
            companion.finish()
            record {
                $0.outcome = nil; $0.failed = false; $0.now = nil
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
            answerBubble.update(answer, final: true, stays: question)
            taskStartedAt = nil
            if live { orb.say(nil); orb.state = .done; orb.ink = .iris }
            // A typed request: the field opens once the question is written, and the orb waits until then.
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
                    $0.outcome = Phrases.shown(stopped ?? clean); $0.failed = stopped == nil; $0.now = nil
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

    // MARK: menu

    /// Main menu: everything. `MenuBarIcon` has the few lines needed from any app.
    func buildMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem(); main.addItem(appItem)
        let app = NSMenu()
        app.addItem(withTitle: "About Hover", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        if Updater.available { app.addItem(withTitle: updateTitle, action: #selector(update), keyEquivalent: "") }
        app.addItem(.separator())
        app.addItem(withTitle: "Type a Request", action: #selector(openBar), keyEquivalent: "n")
        addWindowControls(to: app)
        app.addItem(withTitle: "Stop Hover", action: #selector(stopTask), keyEquivalent: ".").keyEquivalentModifierMask = [.command, .shift]
        app.addItem(withTitle: "Forget This Conversation", action: #selector(forgetConversation), keyEquivalent: "")
        app.addItem(withTitle: "Clear Drawings", action: #selector(clearInk), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Connection Log…", action: #selector(openLogs), keyEquivalent: "")
        let recording = app.addItem(withTitle: "Record Tasks on This Mac", action: #selector(toggleRecording), keyEquivalent: "")
        recording.state = TaskLog.level == .debug ? .on : .off
        app.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        let sens = NSMenuItem(title: "Voice Sensitivity", action: nil, keyEquivalent: "")
        let sensMenu = NSMenu()
        for (level, title) in [
            (VoiceGate.Sensitivity.low, "Low: only a clear voice close by"),
            (.medium, "Medium"),
            (.high, "High: soft voice, quiet room"),
        ] {
            let item = NSMenuItem(title: title, action: #selector(setSensitivity(_:)), keyEquivalent: "")
            item.representedObject = level.rawValue
            item.target = self
            item.state = VoiceGate.Sensitivity.current == level ? .on : .off
            sensMenu.addItem(item)
        }
        sensMenu.addItem(.separator())
        let relearn = NSMenuItem(title: "Relearn My Voice Level", action: #selector(relearnVoice), keyEquivalent: "")
        relearn.target = self
        sensMenu.addItem(relearn)
        sens.submenu = sensMenu
        let speechItem = NSMenuItem(title: "Speech", action: nil, keyEquivalent: "")
        speechItem.submenu = speechMenu()
        app.addItem(.separator())
        app.addItem(speechItem)
        app.addItem(sens)
        let input = NSMenuItem(title: "Spoken Input", action: nil, keyEquivalent: "")
        let languages = NSMenu(title: input.title)
        for (code, title) in [("", "Automatic")] + SpokenLanguage.all {
            let missing = !code.isEmpty && !ScribeLink.enabled && !FinalWords.knows(code)
            let item = languages.addItem(withTitle: missing ? title + " (needs ElevenLabs)" : title, action: #selector(setSpokenInput(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = code
            item.state = (SpokenLanguage.chosen ?? "") == code ? .on : .off
            if code.isEmpty { languages.addItem(.separator()) }
        }
        input.submenu = languages
        app.addItem(input)
        // Background mode: Hover works in the app in front while the user keeps their screen (not in Chrome's pages).
        let background = NSMenuItem(title: "Work in the Background", action: #selector(toggleBackground), keyEquivalent: "")
        background.state = agent.settings.background ? .on : .off
        app.addItem(background)
        let captions = NSMenuItem(title: "Show Live Captions", action: #selector(toggleLiveCaptions), keyEquivalent: "")
        captions.state = live ? .on : .off
        app.addItem(captions)
        let tools = NSMenuItem(title: "Tools Hover Made", action: nil, keyEquivalent: "")
        tools.submenu = madeToolsMenu()
        app.addItem(tools)
        let hidden = NSMenuItem(title: "Hidden from Holo", action: nil, keyEquivalent: "")
        hidden.submenu = hiddenMenu()
        app.addItem(hidden)
        app.addItem(.separator())
        app.addItem(withTitle: "Uninstall Hover…", action: #selector(uninstallHover), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Hover", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit Hover", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        for i in app.items where i.action.map({ !["orderFrontStandardAboutPanel:", "hide:", "terminate:"].contains(NSStringFromSelector($0)) }) ?? false {
            i.target = self
        }
        appItem.submenu = app
        // Edit menu so ⌘V/⌘A work in the composer.
        let editItem = NSMenuItem(); main.addItem(editItem)
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        NSApp.mainMenu = main
    }

    // MARK: Dock

    /// A click on the Dock icon starts listening, as ⌃H does, and never stops anything. While the setup is not finished,
    /// it shows the setup. Any app can open Hover again, so only the Dock's own click opens the microphone.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if SetupWindowController.shared.resume() || agent.voiceActive || agent.running { return false }
        let pid = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value
        let opener = pid.flatMap { NSRunningApplication(processIdentifier: $0) }?.bundleIdentifier
        if opener == "com.apple.dock" { toggleVoice() } else { sayHowToTalk() }
        return false
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "Type a Request", action: #selector(openBar), keyEquivalent: "").target = self
        addWindowControls(to: menu)
        if agent.running { menu.addItem(withTitle: "Stop Hover", action: #selector(stopFromDock), keyEquivalent: "").target = self }
        let speech = NSMenuItem(
            title: "Speech: \(Self.speechEngines().first { $0.id == Self.speechEngineInUse }?.title ?? Self.speechEngineInUse)", action: nil, keyEquivalent: "")
        speech.submenu = speechMenu()
        menu.addItem(.separator())
        menu.addItem(speech)
        return menu
    }

    /// The speech-to-text engines this Mac can use: the cloud ones once connected, the default first, Parakeet on this Mac, and
    /// the GPU Whisper pod once its address is set (`whisperURL`).
    static func speechEngines() -> [(id: String, title: String)] {
        var out: [(id: String, title: String)] = []
        if CloudSpeech.hasElevenLabs { out.append(("elevenlabs", "ElevenLabs")) }
        if Credentials.gradiumKey() != nil { out.append(("gradium", "Gradium")) }
        out.append(("local", Parakeet.installed ? "On this Mac (Parakeet)" : "On this Mac (download…)"))
        if Preferences.whisperURL != nil { out.append(("whisper-gpu", "Whisper large-v3 · GPU pod")) }
        return out
    }

    /// The engine the menus show as in use: a cloud engine without its key falls back to this Mac.
    static var speechEngineInUse: String {
        let engine = CloudSpeech.engine
        return ["gradium", "elevenlabs"].contains(engine) && !ScribeLink.enabled ? "local" : engine
    }

    func speechMenu() -> NSMenu {
        let menu = NSMenu()
        let current = Self.speechEngineInUse
        for engine in Self.speechEngines() {
            let item = NSMenuItem(title: engine.title, action: #selector(setSpeechEngine(_:)), keyEquivalent: "")
            item.representedObject = engine.id
            item.target = self
            item.state = current == engine.id ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    /// Applies from the next thing the user says: the pre-connected cloud session is replaced by one of the new engine.
    @objc func setSpeechEngine(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        // The model is not on this Mac yet: its download is in the Vault.
        if id == "local", !Parakeet.installed { return openVault() }
        Preferences.speechEngine = id
        ScribeLink.shared.shutdown()
        if ScribeLink.enabled { ScribeLink.shared.prepare() }
        buildMenu()
        orb.say("Speech: \(sender.title)", quiet: true, hold: 3)
    }

    @objc func setSensitivity(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String else { return }
        Preferences.voiceSensitivity = raw
        agent.retuneVoice()
        buildMenu()
        orb.say("Voice sensitivity: \(raw)", quiet: true, hold: 3)
    }

    @objc func setSpokenInput(_ sender: NSMenuItem) {
        guard let code = sender.representedObject as? String, code != SpokenLanguage.chosen ?? "" else { return }
        if agent.voiceActive { confirm.finish(false); agent.stop("Spoken input changed") }
        Preferences.spokenLanguage = code.isEmpty ? nil : code
        ScribeLink.shared.shutdown()
        buildMenu()
    }

    @objc func toggleBackground() {
        if agent.running { confirm.finish(false); agent.stop("Background mode changed") }
        agent.settings.background.toggle()
        Preferences.background = agent.settings.background
        buildMenu()
        orb.say(
            agent.settings.background ? "Background: I work in your app, you keep the screen" : "Background off: I use the pointer",
            quiet: true, hold: 3)
    }

    @objc func relearnVoice() {
        Preferences.forgetVoiceLevels()
        agent.retuneVoice()
        orb.say("Holo will relearn your voice", quiet: true, hold: 3)
    }

    @objc func stopFromDock() { confirm.finish(false); agent.stop("Stopped from the Dock") }
    @objc func clearInk() { ink.handle(.clear(id: nil)) }

    @objc func openBar() { composer.show() }
    @objc func stopTask() { confirm.finish(false); agent.stop("Stopped from the menu") }
    @objc func stopFromShortcut() { confirm.finish(false); agent.stop("Stop shortcut pressed") }

    private func prepare() { if Terms.accepted { agent.prepare() } }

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
        if agent.voiceActive {
            answerBubble.dismiss()
            confirm.finish(false); agent.stop(nil); companion.finish(); composer.voice = false
            orb.state = .waiting; orb.ink = .steel
            orb.micState = .off
            userSpeaking = false; question = false
            record { $0.now = nil }
            hover(is: .off)
            orb.say("Mic off · ⌃H to talk", quiet: true, hold: 2.5)
        } else {
            guard canListen() else { return }
            if composer.isVisible { composer.handOff() }; agent.startVoice()
        }
    }

    /// The terms come first, then the choice of a voice.
    private func canListen() -> Bool { termsAccepted() && voiceChosen() }

    /// Whether something can hear the user; otherwise opens the Vault, where they choose what does.
    private func voiceChosen() -> Bool {
        if SetupWindowController.shared.model.voiceComing { sayVoiceIsComing(); return false }
        if Ears.available { return true }
        SetupWindowController.shared.showSettings(tab: .vault)
        orb.say(
            FinalWords.knows(SpokenLanguage.chosen) ? "Choose a voice to talk to Hover" : "This language needs ElevenLabs", quiet: true, hold: 4)
        return false
    }

    /// Off until the user asks for it: the logs otherwise hold no words and no screenshots.
    @objc func toggleRecording() {
        if TaskLog.level == .debug {
            Preferences.logLevel = nil
        } else {
            let dialog = NSAlert()
            dialog.messageText = "Record your tasks on this Mac?"
            dialog.informativeText =
                "Hover will keep what you ask, what Holo answers and each screenshot it sends, to find out why a task failed. "
                + "They stay in Hover's log folder on this Mac and are erased after \(TaskLog.daysKept) days."
            dialog.addButton(withTitle: "Record")
            dialog.addButton(withTitle: "Cancel")
            guard dialog.runModal() == .alertFirstButtonReturn else { return }
            Preferences.logLevel = TaskLog.Level.debug.rawValue
        }
        buildMenu()
    }

    @objc func openLogs() {
        try? FileManager.default.createDirectory(at: TaskLog.root, withIntermediateDirectories: true)
        NSWorkspace.shared.open(TaskLog.root)
    }
    @objc func openSettings() { SetupWindowController.shared.showSettings(tab: .permissions) }
    @objc func openVault() { SetupWindowController.shared.showSettings(tab: .vault) }

    /// The menu line about updates, in a build that has them.
    var updateTitle: String { updates.ready.map { "Restart to Update to Hover \($0)" } ?? "Check for Updates…" }
    @objc func update() { if updates.ready == nil { updates.check() } else { updates.restart() } }

    // MARK: Keyboard shortcuts

    private static let signature = OSType(0x4850524D)  // "HPRM"

    /// ⌘⇧ and the "." key of the layout in use: called again when the layout changes, and when a task starts or ends.
    /// The new key works before the old one is given up.
    func listenForStop() {
        let wanted = StopShortcut.codes(running: composer.running)
        for code in wanted where stopHotKeys[code] == nil {
            var key: EventHotKeyRef?
            RegisterEventHotKey(
                code, UInt32(cmdKey | shiftKey), EventHotKeyID(signature: Self.signature, id: 2), GetApplicationEventTarget(), 0, &key)
            stopHotKeys[code] = key
        }
        guard wanted.contains(where: { stopHotKeys[$0] != nil }) else { return }
        for (code, key) in stopHotKeys where !wanted.contains(code) {
            UnregisterEventHotKey(key)
            stopHotKeys[code] = nil
        }
    }

    private func registerHotKey() {
        let signature = Self.signature
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ in
                var id = EventHotKeyID()
                GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                    nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
                let which = id.id
                DispatchQueue.main.async {
                    guard let app = NSApp.delegate as? AppDelegate else { return }
                    switch which {
                    case 2: app.stopFromShortcut()
                    case 3: app.toggleVoice()
                    case 1: app.prepare(); app.composer.toggle()
                    default: break
                    }
                }
                return noErr
            }, 1, &pressed, nil, nil)
        // ⌃⌘H: type a request (macOS keeps ⌥⌘Space for a Finder search).
        RegisterEventHotKey(
            UInt32(kVK_ANSI_H), UInt32(controlKey | cmdKey),
            EventHotKeyID(signature: signature, id: 1), GetApplicationEventTarget(), 0, &hotKey)
        listenForStop()
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(layoutChanged), name: .init(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil,
            suspensionBehavior: .deliverImmediately)
        // ⌃⌥V: talk to Hover without opening the composer (⌥-only shortcuts never fire on recent macOS).
        RegisterEventHotKey(
            UInt32(kVK_ANSI_V), UInt32(controlKey | optionKey),
            EventHotKeyID(signature: signature, id: 3), GetApplicationEventTarget(), 0, &voiceHotKey)
        // ⌃H: start listening; each sentence goes when you pause; ⌃H again closes the microphone.
        RegisterEventHotKey(
            UInt32(kVK_ANSI_H), UInt32(controlKey),
            EventHotKeyID(signature: signature, id: 3), GetApplicationEventTarget(), 0, &talkHotKey)
    }

    @objc private func layoutChanged() { listenForStop() }

    // MARK: hover:// URLs
    //
    // Any web page or app can open these, so by default they can only show the composer,
    // offer a task the user reviews first (`LinkReview`) or stop a task.
    // Scripting and tests opt in with: defaults write io.holodive.agent allowURLControl -bool YES
    //   hover://run?task=…     start a task (default: show it for review first)
    //   hover://exec?lines=…   run command lines without a model
    //   hover://steer?text=…   tell the running task something
    //   hover://voice          start a voice session
    //   hover://resume         continue the last stopped task
    //   hover://snapshot       debug screenshot including Hover's overlays
    //   hover://preview        play made-up steps; hover://details, hover://orbdebug: the list under the orb
    //   hover://composer       show / hide the composer
    //   hover://permissions    write what macOS grants to a local file
    //   hover://stop
    // Links written before the app was renamed (holoprime://) work the same.

    @objc func handleURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let raw = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
            let url = URLComponents(string: raw), ["hover", "holoprime"].contains(url.scheme)
        else { return }
        let value = { (name: String) in url.queryItems?.first { $0.name == name }?.value }
        let scripting = Preferences.allowURLControl
        switch url.host {
        case "preview" where !scripting, "details" where !scripting, "orbdebug" where !scripting:
            NSLog("Hover: ignored \(url.host ?? "") URL (allowURLControl is off)")
            return
        case "preview":  // visual only: the orb, the agent's pointer, the list and the result card, with made-up steps
            let m = NSEvent.mouseLocation
            let q = CGPoint(x: m.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - m.y)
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
        case "composer": composer.toggle(); return
        case "stop": confirm.finish(false); agent.stop("Stopped from the menu"); return
        case "run" where !scripting:
            guard let task = value("task").flatMap(LinkTask.init), NSApp.modalWindow == nil else { return }
            guard !agent.running else { orb.say("Ignored a link: a task is running", quiet: true, hold: 3); return }
            if LinkReview.ask(task), !agent.running { composer.onSubmit?(task.text) }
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

// The brief second process of `PermissionKind.registerAccessibility`: one check, no app.
if CommandLine.arguments.contains(PermissionKind.registerAccessibilityFlag) {
    _ = AXIsProcessTrusted()
    exit(0)
}

ToolSandbox.serveIfAsked()  // this process may only be here to run a tool Holo made

MainActor.assumeIsolated {
    let app = NSApplication.shared
    H.registerFonts()  // before any view is built
    if let i = CommandLine.arguments.firstIndex(of: "--snapshot-setup"), i + 1 < CommandLine.arguments.count {
        SetupSnapshot.render(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
        exit(0)
    }
    if Bundle.main.bundleIdentifier?.hasSuffix(".preview") != true { FormerName.moveFiles() }
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
