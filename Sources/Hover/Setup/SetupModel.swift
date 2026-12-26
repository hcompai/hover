import AppKit
import DiveKit
import SwiftUI

/// State behind the setup and settings window: permissions (polled while the window is open),
/// the Vault's keys and the speech engine.
@MainActor final class SetupModel: ObservableObject {
    enum Page: Int, CaseIterable { case welcome, terms, permissions, vault, speech, ready }
    enum Mode { case onboarding, settings }
    enum Tab: String, CaseIterable { case permissions = "Permissions", vault = "Vault", shortcuts = "Shortcuts", advanced = "Advanced" }

    @Published var mode: Mode = .onboarding
    @Published var page: Page = .welcome
    @Published var tab: Tab = .permissions
    /// The lines of the Hover menu, given each time it is built.
    @Published var menu: [NSMenuItem] = []
    @Published var agrees = Terms.accepted
    @Published var states: [PermissionKind: PermissionKind.State] = [:]
    /// Permissions the user went to allow: shown as waiting until macOS says yes.
    @Published var asked: Set<PermissionKind> = []
    @Published var drafts: [String: String] = [:]
    @Published var inVault: [String: Bool] = [:]
    /// A key found outside the Vault (environment, .env.holo).
    @Published var elsewhere: [String: Bool] = [:]
    @Published var checks: [String: Vault.Check] = [:]
    @Published var checking: Set<String> = []
    @Published var replacing: Set<String> = []
    @Published private var speechSaves: [String: Task<Void, Never>] = [:]
    @Published var useElevenLabs: Bool = CloudSpeech.engine == "elevenlabs"
    @Published private(set) var checksForUpdates = Preferences.checkForUpdates
    /// The version that is downloaded and waits for a restart.
    @Published var updateReady: String?
    enum SignInState: Equatable { case idle, waiting, finishing, failed(String) }
    @Published private(set) var signIn: SignInState = .idle
    @Published private(set) var elevenConnected = false
    @Published private(set) var elevenWaiting = false
    /// The voice model on this Mac (Parakeet). `preparing`: macOS compiles it once, which takes a while.
    enum LocalVoice: Equatable { case absent, downloading(Double), preparing, ready, failed(String) }
    @Published var localVoice: LocalVoice = Parakeet.installed ? .ready : .absent
    private var voiceTask: Task<Void, Never>?
    private var loginTask: Task<Void, Never>?
    var signingIn: Bool { signIn == .waiting || signIn == .finishing }

    var onFinish: (() -> Void)?
    var onTermsAccepted: (() -> Void)?
    var onKeysChanged: (() -> Void)?
    var onSpeechChanged: (() -> Void)?
    /// The voice model is ready, or will not be: the download failed or was cancelled.
    var onVoiceSettled: (() -> Void)?
    var onUpdateChecksChanged: (() -> Void)?
    var onRestartToUpdate: (() -> Void)?
    private var timer: Timer?

    init() {
        refreshPermissions()
        refreshKeys()
    }

    // MARK: permissions

    func startPolling() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshPermissions() }
        }
    }
    func stopPolling() { timer?.invalidate(); timer = nil }

    func refreshPermissions() {
        var next: [PermissionKind: PermissionKind.State] = [:]
        for k in PermissionKind.allCases { next[k] = k.state }
        if next != states { withAnimation(SetupTheme.ease) { states = next } }
        for k in asked where next[k] == .granted { asked.remove(k) }
        if next[.screen] == .granted { primeScreenCapture() }
    }

    /// The first real capture after Screen Recording is granted makes macOS ask once more ("requesting to bypass the
    /// system private window picker"; it asks again about once a month). One tiny screenshot, once per launch, as soon as
    /// setup sees the permission, puts that question here rather than in the user's first task.
    private static var primed = false
    func primeScreenCapture() {
        guard !Self.primed, Terms.accepted else { return }
        Self.primed = true
        Task { _ = try? await ScreenCapture.capture(display: CGMainDisplayID(), maxWidth: 64) }
    }

    func allow(_ kind: PermissionKind) {
        asked.insert(kind)
        kind.request()
    }

    func granted(_ kind: PermissionKind) -> Bool { states[kind] == .granted }
    /// The last page's button opens the microphone.
    var startsTalking: Bool { page == .ready && granted(.microphone) && hasHoloKey && Ears.available && !voiceComing }
    /// Screen Recording counts once the user went to allow it: macOS applies it when Hover reopens.
    var permissionsReady: Bool { granted(.accessibility) && granted(.microphone) && (granted(.screen) || asked.contains(.screen)) }

    /// Reopens Hover (Screen Recording only applies to a fresh process). Setup comes back to the page it was on.
    func relaunch() {
        #if os(macOS)
            let path = Bundle.main.bundleURL.path
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/bin/sh")
            task.arguments = ["-c", "sleep 0.6; /usr/bin/open \"\(path)\""]
            try? task.run()
            NSApp.terminate(nil)
        #endif
    }

    // MARK: H account

    func connect() {
        guard loginTask == nil, !hasHoloKey else { return }
        let id = "HOLO_API_KEY"
        checks[id] = nil
        drafts[id] = nil
        signIn = .waiting
        loginTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await HSignIn.connect { [weak self] in
                    self?.signIn = .finishing
                    NSApplication.shared.activate(ignoringOtherApps: true)
                }
                guard !Task.isCancelled else { return }
                signIn = .idle
                refreshKeys()
                onKeysChanged?()
                check(id)
            } catch {
                guard !Task.isCancelled else { return }
                if error as? HSignIn.Failure == .denied { NSApplication.shared.activate(ignoringOtherApps: true) }
                signIn = .failed((error as? HSignIn.Failure)?.errorDescription ?? "Sign-in failed. Please try again.")
            }
            loginTask = nil
        }
    }

    func cancelSignIn() {
        loginTask?.cancel()
        loginTask = nil
        signIn = .idle
        elevenWaiting = false
    }

    func leaveVault() {
        cancelSignIn()
        for id in replacing { cancelEdit(id) }
        drafts.removeAll()
    }

    func connectElevenLabs() {
        let id = Vault.elevenLabs.id
        guard loginTask == nil, !elevenConnected, currentKey(id) == nil else { return }
        checks[id] = nil
        elevenWaiting = true
        loginTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await ElevenLabsConnection.connect()
                guard !Task.isCancelled else { return }
                refreshKeys()
                checks[id] = .ok("Scribe is available")
                speechConnected(id)
            } catch {
                guard !Task.isCancelled else { return }
                checks[id] = .refused((error as? ElevenLabsConnection.Failure)?.errorDescription ?? "Sign-in failed. Try again or use Advanced.")
            }
            elevenWaiting = false
            loginTask = nil
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
    }

    // MARK: voice on this Mac

    /// Goes on when the user moves to another page or closes the window.
    func downloadVoice() {
        guard Terms.accepted else { return SetupWindowController.shared.showOnboarding(page: .terms) }
        guard voiceTask == nil, localVoice != .ready else { return }
        localVoice = .downloading(0)
        voiceTask = Task { [weak self] in
            defer { self?.onVoiceSettled?() }
            do {
                // Installed but it did not start last time: only try again to start it.
                if !Parakeet.installed {
                    try await ParakeetDownload.install { share in
                        Task { @MainActor in self?.showDownload(share) }
                    }
                }
                guard let self else { return }
                localVoice = .preparing
                let ok = await Parakeet.shared.start()
                voiceTask = nil
                guard ok else { localVoice = .failed("The voice model did not start on this Mac. Try again."); return }
                localVoice = .ready
                // A connected service stays the user's choice.
                if !ScribeLink.enabled { Preferences.speechEngine = "local" }
                onSpeechChanged?()
            } catch {
                guard let self else { return }
                voiceTask = nil
                localVoice = Task.isCancelled ? .absent : .failed((error as? LocalizedError)?.errorDescription ?? "The download failed. Try again.")
            }
        }
    }

    /// Progress arrives from another thread, sometimes after the download ended.
    private func showDownload(_ share: Double) {
        if case .downloading(let shown) = localVoice, share > shown { localVoice = .downloading(share) }
    }

    func cancelVoice() { voiceTask?.cancel() }

    func removeVoice() {
        guard voiceTask == nil else { return }
        do {
            try Parakeet.shared.remove()
            localVoice = .absent
        } catch { localVoice = .failed("Hover couldn’t remove the voice model from this Mac.") }
        onSpeechChanged?()
    }

    /// The voice model is on its way, and nothing else hears the user meanwhile.
    var voiceComing: Bool {
        guard !ScribeLink.enabled, !FinalWords.ready else { return false }
        if case .downloading = localVoice { return true }
        return localVoice == .preparing
    }

    /// Something can hear the user, or is about to: setup may go on.
    var hasVoice: Bool {
        switch localVoice {
        case .ready, .downloading, .preparing: return true
        case .absent, .failed: return hasElevenLabs
        }
    }

    // MARK: keys

    private func currentKey(_ id: String) -> String? {
        if id == Vault.hModels.id { return Credentials.holoKey() }
        if id == Vault.elevenLabs.id { return Credentials.elevenLabsKey() }
        return Credentials.value(id)
    }

    func refreshKeys() {
        elevenConnected = ElevenLabsConnection.connected
        for item in Vault.items {
            inVault[item.id] = Vault.has(item.id)
            elsewhere[item.id] = inVault[item.id] != true && currentKey(item.id) != nil
        }
        useElevenLabs = CloudSpeech.engine == "elevenlabs"
    }

    var hasHoloKey: Bool { inVault["HOLO_API_KEY"] == true || elsewhere["HOLO_API_KEY"] == true }

    var hasElevenLabs: Bool {
        let id = Vault.elevenLabs.id
        return (elevenConnected && ElevenLabsConnection.supported) || inVault[id] == true || elsewhere[id] == true
    }

    func saving(_ id: String) -> Bool { speechSaves[id] != nil }

    func cancelEdit(_ id: String) {
        speechSaves.removeValue(forKey: id)?.cancel()
        drafts[id] = nil
        replacing.remove(id)
        checks[id] = nil
    }

    func save(_ id: String) {
        guard let value = drafts[id]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty, !saving(id) else { return }
        if id == Vault.hModels.id {
            if signingIn { cancelSignIn() }
            store(id, value: value)
            return
        }
        // A bad replacement must leave the working speech key intact.
        checks[id] = nil
        speechSaves[id] = Task {
            let result = await Vault.check(id, value: value)
            guard !Task.isCancelled else { return }
            speechSaves[id] = nil
            switch result {
            case .ok: store(id, value: value, verified: result)
            case .refused(let text), .unreachable(let text): checks[id] = .refused(text)
            }
        }
    }

    private func store(_ id: String, value: String, verified: Vault.Check? = nil) {
        let ok = Vault.set(id, value)
        guard ok else {
            checks[id] = .refused("Hover couldn’t save it on this Mac")
            return
        }
        drafts[id] = ""
        replacing.remove(id)
        checking.remove(id)
        refreshKeys()
        checks[id] = verified
        if id == Vault.hModels.id {
            onKeysChanged?()
            check(id)
        } else {
            speechConnected(id)
        }
    }

    /// Connecting ElevenLabs during setup also selects it. In Settings, the speech choice stays as it is.
    private func speechConnected(_ id: String) {
        if mode == .onboarding && id == Vault.elevenLabs.id { setElevenLabs(true) } else { onSpeechChanged?() }
    }

    func check(_ id: String) {
        if id == Vault.elevenLabs.id && elevenConnected {
            checking.insert(id)
            Task {
                let result = await ElevenLabsConnection.check()
                checking.remove(id)
                if elevenConnected { checks[id] = result }
            }
            return
        }
        guard let key = currentKey(id) else { return }
        checking.insert(id)
        Task {
            let result = await Vault.check(id, value: key)
            guard key == currentKey(id) else { return }
            checking.remove(id)
            withAnimation(SetupTheme.ease) { checks[id] = result }
        }
    }

    func remove(_ id: String) {
        let disconnect = id == Vault.elevenLabs.id && elevenConnected
        let removed = disconnect ? ElevenLabsConnection.disconnect() : Vault.set(id, nil)
        guard removed else {
            checks[id] = .refused("Hover couldn’t remove it from this Mac")
            return
        }
        checking.remove(id)
        checks[id] = nil
        Preferences.speechEngine = CloudSpeech.setting(afterRemoving: id, current: Preferences.speechEngine)
        refreshKeys()
        if id == Vault.hModels.id { onKeysChanged?() } else { onSpeechChanged?() }
    }

    func setElevenLabs(_ on: Bool) {
        Preferences.speechEngine = CloudSpeech.setting(elevenLabs: on, hasGradiumKey: Credentials.gradiumKey() != nil)
        useElevenLabs = on
        onSpeechChanged?()
    }

    func setUpdateChecks(_ on: Bool) {
        Preferences.checkForUpdates = on
        checksForUpdates = on
        onUpdateChecksChanged?()
    }

    // MARK: flow

    func acceptTerms() {
        guard agrees else { return }
        if !Terms.accepted {
            Terms.accept()
            onTermsAccepted?()
            // Someone who finished setup before there were terms to accept is done here.
            if !Self.needsSetup { finish(); return }
        }
        next()
    }

    func next() {
        guard let i = Page.allCases.firstIndex(of: page), i + 1 < Page.allCases.count else { finish(); return }
        show(Page.allCases[i + 1])
    }
    func back() {
        guard let i = Page.allCases.firstIndex(of: page), i > 0 else { return }
        show(Page.allCases[i - 1])
    }
    /// Remembers the page right away: macOS quits and reopens Hover by itself when Screen Recording is
    /// switched on, and setup has to come back here rather than to the welcome page.
    private func show(_ next: Page) {
        withAnimation(SetupTheme.ease) { page = next }
        Preferences.setupResumePage = next.rawValue
    }
    func finish() {
        Preferences.setupDone = true
        Preferences.setupResumePage = nil
        onFinish?()
        // If a key or a permission goes missing later, setup starts over instead of saying that all is set.
        page = .welcome
    }

    /// The first launch, or a required piece missing.
    static var needsSetup: Bool {
        !Preferences.setupDone
            || !Terms.accepted
            || Credentials.holoKey() == nil
            || !AXIsProcessTrusted()
    }
}
