import AVFoundation
import CellUse
import DiveKit
import Observation
import UIKit

/// Hover on this iPhone: it hears a request, works in the user's apps, and asks before what counts.
@MainActor @Observable final class Session {
    static let shared = Session()

    private(set) var on = false
    private(set) var starting = false
    private(set) var state = HoverActivity.ContentState()
    var problem: String?

    // Setup
    private(set) var microphone = Microphone.allowed
    private(set) var account = Vault.has("HOLO_API_KEY")
    private(set) var paired = UserDefaults.standard.bool(forKey: "paired")
    private(set) var keyboard = UserDefaults.standard.data(forKey: "keys") != nil
    private(set) var vpn = Hands.tunnelIsOn
    /// The VPN stays inside this iPhone.
    private(set) var local = false
    var sharing: URL?
    private(set) var code: String?
    private(set) var pairing = false
    /// The page of the H sign-in, shown inside the app.
    var page: URL?
    private(set) var signingIn = false
    var ready: Bool { microphone && account && paired }

    @ObservationIgnored private let hands: Hands?
    @ObservationIgnored private let mic = Microphone()
    @ObservationIgnored private let hearing = Hearing()
    @ObservationIgnored private let island = Island()
    #if targetEnvironment(simulator)
        @ObservationIgnored private let quiet = AVAudioEngine()
        @ObservationIgnored private let player = AVAudioPlayerNode()
    #endif
    @ObservationIgnored private var brain: Brain?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var sign: Task<Void, Never>?
    @ObservationIgnored private var settle: Task<Void, Never>?
    @ObservationIgnored private var release: Task<Void, Never>?
    @ObservationIgnored private var disarm: Task<Void, Never>?
    /// The next sentence is for Hover without its name.
    @ObservationIgnored private var armed = false
    @ObservationIgnored private var lastPartial = Date.distantPast

    private init() {
        hands = try? Hands()
        IslandActions.talk = { [weak self] in self?.talk() ?? false }
        IslandActions.stop = { [weak self] in
            Journal.note("stop, from the island"); self?.halt()
        }
        IslandActions.answer = { [weak self] id, yes in self?.answer(id, yes) }
        Desk.open = { [weak self] url in
            self?.page = url; return self != nil
        }
        hearing.onPartial = { [weak self] in self?.partial($0) }
        hearing.onTurn = { [weak self] in self?.turn($0, named: $1) }
        hearing.onFailure = { [weak self] in self?.fail($0) }
        mic.onSilenced = { [weak self] silent in self?.silenced(silent) }
        hands?.onPairing = { [weak self] in self?.pairingChanged($0) }
    }

    #if targetEnvironment(simulator)
        func show(heard words: String) { show(.init(phase: .hearing, text: words), loud: true) }

        /// On, without the microphone. A silent sound keeps the app running behind the others, as the microphone does on a phone.
        func begin() {
            Task {
                try? await Task.sleep(for: .seconds(1)); await Shortcut.askAccess(); Journal.note("alarms: \(Shortcut.alarms)")
            }
            on = true; refresh()
            island.open()
            try? AVAudioSession.sharedInstance().setCategory(.playback, options: .mixWithOthers)
            try? AVAudioSession.sharedInstance().setActive(true)
            let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
            let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100)!; silence.frameLength = 44_100
            quiet.attach(player); quiet.connect(player, to: quiet.mainMixerNode, format: format)
            try? quiet.start()
            player.scheduleBuffer(silence, at: nil, options: .loops); player.play()
        }
        /// Shows a moment that the simulator cannot live: launch with `-show ask`, `-show pair`…
        func show(moment: String) {
            let moments: [String: HoverActivity.ContentState] = [
                "ready": .init(), "hear": .init(phase: .hearing, text: "Dis à Léa que je pars maintenant"),
                "work": .init(phase: .working, text: "J’ouvre Messages"),
                "ask": .init(
                    phase: .asking, text: "Envoyer « Je pars maintenant, je serai là dans dix minutes » à Léa Martin ?", question: UUID(), yes: "Oui", no: "Non"
                ), "done": .init(phase: .done, text: "C’est envoyé à Léa."),
                "long": .init(
                    phase: .done,
                    text: "La tour Eiffel est affichée dans Plans. C’est un monument national, actuellement ouvert, avec 7,6 k notes et 94 % d’avis positifs."),
            ]
            if moment == "pair" { code = "123456"; pairing = true; state = .init(phase: .pairing, text: "123456"); island.open(); island.show(state) }
            if let state = moments[moment] { on = true; island.open(); show(state, loud: ["ask", "done", "long"].contains(moment)) }
        }
    #endif

    func refresh() {
        microphone = Microphone.allowed
        account = Vault.has("HOLO_API_KEY")
        vpn = Hands.tunnelIsOn
        Hands.listen()
        local = vpn && Hands.isLocal
    }

    /// Opens the share sheet, which hands the settings to the WireGuard app.
    func shareConnection() {
        do { sharing = try Hands.configuration() } catch { problem = Self.words(error) }
    }

    // MARK: setup

    func allowMicrophone() async {
        if await AVAudioApplication.requestRecordPermission() {
            microphone = true
        } else if let url = URL(string: UIApplication.openSettingsURLString) {
            await UIApplication.shared.open(url)
        }
    }

    func signIn() {
        guard !signingIn else { return }
        signingIn = true; problem = nil
        sign = Task {
            defer { signingIn = false; page = nil; account = Vault.has("HOLO_API_KEY") }
            do { try await HSignIn.connect { self.page = nil } } catch {
                if !Task.isCancelled, !(error is CancellationError) { problem = Self.words(error) }
            }
        }
    }

    func cancelSignIn() { sign?.cancel() }

    /// The user reads the code here, then types it in Settings: the open microphone keeps Hover alive meanwhile, and nobody listens to it.
    func pair() async {
        guard let hands, !pairing, !on else { return }
        pairing = true; problem = nil
        defer { pairing = false; code = nil; mic.stop(); island.close() }
        do {
            try mic.start { _ in }
            try await hands.pair()
        } catch { problem = Self.words(error); Journal.note("pair ended: \(error)") }
        await hands.disconnect()
    }

    private func pairingChanged(_ state: PhoneConnectionState) {
        // Paired, whatever the connection that follows does.
        if pairing, case .connecting = state { UserDefaults.standard.set(true, forKey: "paired"); paired = true; code = nil }
        guard pairing, case .pairing(let code?) = state, code != self.code else { return }
        self.code = code
        island.open()
        island.show(.init(phase: .pairing, text: code))
    }

    /// Presses every key in a field of the app, once, to learn the layout. True when it worked.
    func learnKeyboard(progress: (Double) -> Void, press: ([Stroke], Hands) async throws -> String) async -> Bool {
        guard let hands else { return false }
        problem = nil
        do {
            try await hands.connect()
            guard let book = try await KeyBook.learn(progress: progress, press: { try await press($0, hands) }) else {
                problem = "The keys didn’t arrive. Keep Hover open on this page and try again."
                await hands.disconnect()
                return false
            }
            hands.keys = book
            UserDefaults.standard.set(try JSONEncoder().encode(book), forKey: "keys")
            keyboard = true
            await hands.disconnect()
            return true
        } catch {
            problem = Self.words(error)
            await hands.disconnect()
            return false
        }
    }

    // MARK: on and off

    func start() async {
        guard !on, !starting, ready else { return }
        starting = true; problem = nil
        defer { starting = false }
        // While the app is in front: iOS shows these once.
        await Shortcut.askAccess()
        do {
            try await hearing.start(locale: Self.locale)
            let hearing = hearing
            try mic.start { hearing.feed($0) }
            on = true
            state = .init()
            island.open()
            // Ready for the first request.
            Task { await HoloMind()?.warmUp() }
        } catch {
            mic.stop(); await hearing.stop()
            problem = Self.words(error)
        }
    }

    func stop() async {
        halt()
        settle?.cancel(); disarm?.cancel(); release?.cancel()
        on = false; armed = false; brain = nil
        mic.stop()
        await hearing.stop()
        island.close()
        state = .init()
        await hands?.disconnect()
    }

    static var locale: Locale { Locale(identifier: Locale.preferredLanguages.first ?? "en-US") }

    // MARK: hearing

    /// The Talk button: the next sentence is for Hover.
    @discardableResult func talk() -> Bool {
        guard on else { return false }
        listen(for: 12)
        if work == nil { show(.init(phase: .hearing)) }
        // Connected by the time the sentence ends.
        release?.cancel()
        Task {
            try? await hands?.connect(); if work == nil { letGo() }
        }
        return true
    }

    private func listen(for seconds: Double) {
        hearing.reset()
        armed = true
        disarm?.cancel()
        disarm = Task {
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            armed = false
            if state.phase == .hearing { show(.init()) }
        }
    }

    private func partial(_ words: String) {
        guard armed, work == nil, Date().timeIntervalSince(lastPartial) > 0.4 else { return }
        lastPartial = Date()
        show(.init(phase: .hearing, text: words))
        // They are still talking.
        disarm?.cancel()
    }

    private func turn(_ words: String, named: Bool) {
        let mine = named || armed
        if work != nil, Wake.stops(words) { halt(); return }
        if let brain, brain.asks.question != nil {
            if brain.heard(words, named: mine) { armed = false; disarm?.cancel() }
            return
        }
        guard mine else { return }
        armed = false; disarm?.cancel()
        guard words.contains(where: \.isLetter) else { talk(); return }
        run(words)
    }

    private func silenced(_ silent: Bool) {
        guard on else { return }
        if silent { halt(); show(.init(phase: .problem, text: "Another app uses the microphone")) } else { show(.init()) }
    }

    // MARK: working

    func run(_ request: String) {
        guard let hands else { return }
        let before = work
        before?.cancel(); settle?.cancel(); release?.cancel()
        guard let mind = HoloMind() else { account = false; finish("Sign in with H in the app first.", .problem); return }
        // A new request in the middle of a task goes on with the same conversation.
        let brain = brain ?? Brain(mind: TimedMind(mind: mind), phone: hands)
        self.brain = brain
        brain.onCaption = { [weak self] in self?.show(.init(phase: .working, text: $0)) }
        brain.asks.onChange = { [weak self] in self?.asked($0) }
        show(.init(phase: .working, text: request))
        let french = Brain.isFrench(request)
        work = Task {
            await before?.value
            do {
                try Task.checkCancellation()
                let end = try await brain.run(request)
                try Task.checkCancellation()
                work = nil
                switch end {
                case .answered(let words):
                    let asks = words.trimmingCharacters(in: .whitespaces).hasSuffix("?")
                    if !asks { self.brain = nil }
                    finish(words, asks ? .problem : .done)
                    // A question back: the answer needs no name.
                    if asks { listen(for: 20) }
                case .refused: self.brain = nil; finish(french ? "D’accord, je ne l’ai pas fait." : "Okay, I didn’t do it.", .done)
                case .humanCheck:
                    self.brain = nil;
                    finish(french ? "Cette page veut vérifier que tu es humain. À toi." : "This page wants to know you’re human. Over to you.", .problem)
                case .outOfSteps: self.brain = nil; finish(french ? "Je n’ai pas réussi à finir." : "I couldn’t finish this one.", .problem)
                }
                letGo()
            } catch {
                // Stopped, or followed by another request, which has its own task.
                guard !Task.isCancelled else { return }
                work = nil; self.brain = nil
                finish(Self.words(error), .problem)
                letGo()
            }
        }
    }

    /// Stops at once: no more gesture leaves.
    func halt() {
        guard let work else { if armed { armed = false; disarm?.cancel(); show(.init()) }; return }
        work.cancel()
        self.work = nil; brain = nil
        Journal.note("stopped")
        // They did it: nothing to announce.
        show(.init())
        Task {
            await work.value; if self.work == nil { letGo() }
        }
    }

    /// The screen is left alone soon after the work, but not between two requests in a row.
    private func letGo() {
        release?.cancel()
        release = Task {
            do { try await Task.sleep(for: .seconds(25)) } catch { return }
            if work == nil { await hands?.disconnect() }
        }
    }

    private func asked(_ question: UserAsk.Question?) {
        guard let question else {
            if state.phase == .asking { show(.init(phase: .working)) }
            return
        }
        show(.init(phase: .asking, text: question.text, question: UUID(), yes: question.french ? "Oui" : "Yes", no: question.french ? "Non" : "No"), loud: true)
    }

    func answer(_ id: UUID, _ yes: Bool) {
        guard state.phase == .asking, state.question == id else { return }
        brain?.asks.answer(yes)
    }

    private func finish(_ words: String, _ phase: HoverActivity.ContentState.Phase) {
        guard on else { return }
        show(.init(phase: phase, text: words), loud: true)
        settle?.cancel()
        settle = Task {
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            if work == nil, state.phase == phase { show(.init()) }
        }
    }

    private func fail(_ error: Error) {
        guard on else { return }
        let words = Self.words(error)
        Task {
            await stop(); problem = words
        }
    }

    private func show(_ next: HoverActivity.ContentState, loud: Bool = false) {
        guard on else { return }
        state = next
        island.show(next, loud: loud)
    }

    private static func words(_ error: Error) -> String {
        ((error as? LocalizedError)?.errorDescription ?? "Something went wrong. Try again.").replacingOccurrences(of: "this Mac", with: "this iPhone")
    }
}
