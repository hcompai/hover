import Foundation

/// Every setting Hover reads (`defaults write io.holodive.agent …`, listed in the README) and the state it keeps
/// there, typed, in one place. Each property reads the store when it is accessed. A property is optional when no
/// default is set here: callers use different defaults, or ask whether the user set it.
public enum Preferences {
    static var store: UserDefaults {
        #if !os(macOS)
            SettingsFile.current ?? .standard
        #else
            .standard
        #endif
    }

    // MARK: Holo models and routing

    /// Holo model
    public static var model: String? {
        get { configuredModel(store.string(forKey: "model")) }
        set { store.set(newValue, forKey: "model") }
    }

    /// A saved choice counts only if it can be served: a Holo 4 model, or any name on the user's own server.
    /// Older installations may have saved a model that Hover no longer offers.
    static func configuredModel(_ id: String?, ownServer: Bool = HoloClient.isSelfHosted) -> String? {
        guard let id else { return nil }
        return HoloModels.hosted.contains(id) || ownServer || HoloModels.overrides[id] != nil ? id : nil
    }

    /// Used while `model` is rate limited
    public static var fallbackModel: String { configuredModel(store.string(forKey: "fallbackModel")) ?? "holo4-27b" }

    public static var hedge: Bool { store.object(forKey: "hedge") as? Bool ?? true }

    public static var credentialsFile: String? { store.string(forKey: "agent.credentialsFile") }

    /// OpenAI-compatible server (or `HOLO_BASE_URL=` in `.env.holo`), as chosen in the Vault (`OwnServer`): one model, no
    /// per-minute limit, no race, and no call to H
    public static var baseURL: String? {
        get { store.string(forKey: "baseURL") }
        set { store.set(newValue, forKey: "baseURL") }
    }

    /// H's server that took the key (`HServer`)
    static var server: String? {
        get { store.string(forKey: "server") }
        set { store.set(newValue, forKey: "server") }
    }

    public static var hFallbackModel: String { configuredModel(store.string(forKey: "hFallbackModel")) ?? HoloModels.main }

    /// Before a task, ramp the connection up with one 512 KB request the server turns down (first request of a
    /// task ~0.45 s faster from Europe)
    public static var warmRamp: Bool { store.object(forKey: "warmRamp") == nil || store.bool(forKey: "warmRamp") }

    public static var rpm: Int { store.object(forKey: "rpm") as? Int ?? 30 }

    /// A model's server, e.g. `my-model http://127.0.0.1:8000/v1` (or `HOLO_ENDPOINTS=id=url,…` in
    /// `.env.holo`); a self-hosted one gets one model, no per-minute limit, no race
    public static var endpoints: [String: Any] { store.dictionary(forKey: "endpoints") ?? [:] }

    /// Override the tool choice
    public static var toolChoice: String? { store.string(forKey: "toolChoice") }

    /// Send tool arguments in a fixed order (off: a random one at each launch, with which some arguments cannot be given)
    public static var orderedArguments: Bool { store.object(forKey: "orderedArguments") as? Bool ?? true }

    // MARK: Steps and verification

    /// Max wait for the screen to settle after actions
    public static var settle: Double { store.object(forKey: "settle") as? Double ?? 1.0 }

    /// While waiting for the screen to be still, ignore only what keeps moving (a video, an ad), not everything
    /// that changed just before the action: a dialog fading out is waited for
    public static var settleSustained: Bool { store.object(forKey: "settleSustained") as? Bool ?? true }

    /// Reasoning before a step. By default every step but the first, so the first action stays fast, unless the request is a click
    public static var thinking: String { store.string(forKey: "thinking") ?? "task" }

    /// Bind foreground clicks to native controls and validate them again before dispatch
    public static var hybridControls: Bool { store.object(forKey: "hybridControls") as? Bool ?? true }

    /// Task reminders, enhanced tool guidance and local foreground edit and outcome checks
    public static var taskEvidence: Bool { store.object(forKey: "taskEvidence") as? Bool ?? true }

    public static var adaptiveThinking: Bool { store.object(forKey: "adaptiveThinking") as? Bool ?? true }

    /// Largest width of the screenshots sent to Holo. A smaller screen is sent at one pixel per point. At 1120 a step is
    /// 0.1–0.2 s faster, but Holo misses more small text and small targets on a large screen
    public static var maxWidth: Int { store.object(forKey: "maxWidth") as? Int ?? 1920 }

    public static var stream: Bool { store.object(forKey: "stream") as? Bool ?? true }

    /// Points of trackpad movement in half a second that count as taking over; 0: any movement does
    public static var touchTolerance: Double { store.object(forKey: "touchTolerance") as? Double ?? 30 }

    /// Holo says what a click or keys would do before they happen (send, delete, buy…); off, Hover asks the user each time it would have asked Holo
    public static var judgeRisky: Bool { store.object(forKey: "judgeRisky") as? Bool ?? true }

    /// Do not click if the target changed since Holo's screenshot
    public static var clickGuard: Bool { store.object(forKey: "clickGuard") as? Bool ?? true }

    /// Taking the trackpad, the mouse or the keys pauses the task until you let go, unless this is `off`: then it only
    /// delays the next action. `touch`: a still finger pauses it too
    public static var touchPauses: String? { store.string(forKey: "touchPauses") }

    /// Seconds without your input before a paused task goes on
    public static var touchResume: Double { store.object(forKey: "touchResume") == nil ? 2 : max(0.5, store.double(forKey: "touchResume")) }

    /// Show each word heard and each step in the orb's capsule, instead of “Working”
    public static var liveCaptions: Bool {
        get { store.bool(forKey: "liveCaptions") }
        set { store.set(newValue, forKey: "liveCaptions") }
    }

    /// With live captions, between two actions, keep saying what was done last; "Thinking harder…" only while the model reasons
    public static var steadyCaption: Bool { store.object(forKey: "steadyCaption") as? Bool ?? true }

    /// Hands-free: start the model call at a pause, before the end of your turn. Off: most of these calls are dropped, and
    /// they count against the per-minute limit
    public static var speculate: Bool { store.bool(forKey: "speculate") }

    /// How a Chromium browser is asked to show its pages to Accessibility: `role` (its basic mode), `enhanced` (screen
    /// reader mode, about 2 s later, with known side effects on window managers) or `off`
    public static var chromePages: String { store.string(forKey: "chromePages") ?? "role" }

    /// Allow corrections to a unique, nearby control with the requested label
    public static var accessibility: Bool { store.object(forKey: "accessibility") as? Bool ?? true }

    /// Go to a tab that is already open for an address instead of opening it again
    public static var reuseTabs: Bool { store.object(forKey: "reuseTabs") as? Bool ?? true }

    /// Work in the app in front without your pointer or screen (also in the Hover menu). On the Mac only
    public static var background: Bool {
        get { BackgroundRequest.isAvailable && store.bool(forKey: "background") }
        set { store.set(newValue, forKey: "background") }
    }

    public static var webcamApp: String? { store.string(forKey: "webcamApp") }

    public static var clickGuardThreshold: Double { store.object(forKey: "clickGuardThreshold") as? Double ?? 7 }

    /// One line per step or request that context compaction drops, in their place (HistoryRecord)
    public static var historyRecord: Bool { store.object(forKey: "historyRecord") as? Bool ?? true }

    // MARK: Voice

    /// The voice level learned for one microphone (`Ears.microphone`).
    public static func voiceLevel(_ microphone: String) -> Double? { store.object(forKey: "voiceLevel." + microphone) as? Double }

    public static func setVoiceLevel(_ level: Double, for microphone: String) { store.set(level, forKey: "voiceLevel." + microphone) }

    /// Forgets the level learned for one microphone, which relearns it.
    public static func forgetVoiceLevel(_ microphone: String) { store.removeObject(forKey: "voiceLevel." + microphone) }

    /// Speak answers aloud (the mic is muted meanwhile)
    public static var voiceReplies: Bool { store.bool(forKey: "voiceReplies") }

    public static var wakeWord: Bool { store.object(forKey: "wakeWord") as? Bool ?? false }

    /// A spoken request acts no sooner than this after your turn ends; if you go on meanwhile, the whole
    /// sentence becomes one request
    public static var turnSettleMs: Double? { store.object(forKey: "turnSettleMs") as? Double }

    /// Hands-free: act only on sentences Holo judges said to Hover
    public static var addressedCheck: Bool { store.object(forKey: "addressedCheck") as? Bool ?? true }

    /// Below this probability a sentence is left alone
    public static var addressedThreshold: Double { store.object(forKey: "addressedThreshold") as? Double ?? 0.4 }

    /// During a task, answer questions beside it; off, word rules decide and every sentence steers
    public static var asides: Bool { store.object(forKey: "asides") as? Bool ?? true }

    /// How sure Holo must be that words are a question (or another task) before they leave the running task
    public static var asideThreshold: Double { store.object(forKey: "asideThreshold") as? Double ?? 0.6 }

    /// Base silence in milliseconds after a sentence. Short commands use a separate threshold.
    public static var silenceMs: Double? { store.object(forKey: "silenceMs") as? Double }

    /// The only language to expect in speech, by its code (`fr`); not set, Hover recognises the language of each sentence.
    /// The former `speechInputLanguage` (English unless French was chosen) is no longer read: everyone starts on automatic
    public static var spokenLanguage: String? {
        get { store.string(forKey: "spokenLanguage") }
        set { store.set(newValue, forKey: "spokenLanguage") }
    }

    public static var pauseMs: Double? { store.object(forKey: "pauseMs") as? Double }

    public static var handsFree: Bool? { store.object(forKey: "handsFree") as? Bool }

    /// The regional voice that reads English replies
    public static var speechLocale: String { store.string(forKey: "speechLocale") ?? "en-US" }

    /// Speech to text: ElevenLabs Scribe (when an ElevenLabs account or key is connected); Gradium (when a Gradium key
    /// is in the Vault); Parakeet on the Mac (`local`, once downloaded);
    /// `mistral`, `openai`, `groq` or `other` (`VoiceServer`); or
    /// Whisper large-v3 on a GPU pod (see below). Not set, the best connected one (`CloudSpeech.engine`)
    public static var speechEngine: String? {
        get { store.string(forKey: "speechEngine") }
        set { store.set(newValue, forKey: "speechEngine") }
    }

    public static var gradiumDelayFrames: Int { store.object(forKey: "gradiumDelayFrames") as? Int ?? 10 }

    public static var gradiumModel: String { store.string(forKey: "gradiumModel") ?? "default" }

    public static var scribeModel: String { store.string(forKey: "scribeModel") ?? "scribe_v3_live" }

    /// Silero tells speech from other sounds
    public static var sileroVAD: Bool { store.object(forKey: "sileroVAD") as? Bool ?? true }

    /// Use the optional Smart Turn model to time the end of your turn without ElevenLabs
    public static var smartTurn: Bool { store.bool(forKey: "smartTurn") }

    public static var vocabulary: String { store.string(forKey: "vocabulary") ?? "" }

    /// The user's own speech server (`speechEngine other`), as typed in Settings
    public static var voiceURL: String? {
        get { store.string(forKey: "voiceURL") }
        set { store.set(newValue, forKey: "voiceURL") }
    }

    public static var voiceModel: String? {
        get { store.string(forKey: "voiceModel") }
        set { store.set(newValue, forKey: "voiceModel") }
    }

    /// The GPU Whisper endpoint (OpenAI-compatible `/audio/transcriptions`)
    public static var whisperURL: String? { store.string(forKey: "whisperURL") }

    public static var whisperGPUModel: String { store.string(forKey: "whisperGPUModel") ?? "whisper-large-v3" }

    // MARK: App

    /// Task logs in `~/Library/Logs/Hover/`
    public static var logLevel: String? {
        get { store.string(forKey: "logLevel") }
        set { store.set(newValue, forKey: "logLevel") }
    }

    public static var agentPointer: String { store.string(forKey: "agentPointer") ?? "halo" }

    /// Draw the orb and the menu bar icon as an octopus of glass, and point with an arrow of glass (also in the Hover menu)
    public static var glassLook: Bool {
        get { store.object(forKey: "glassLook") as? Bool ?? true }
        set { store.set(newValue, forKey: "glassLook") }
    }

    /// Where the orb sits on the screen (set by dragging it), at the top centre until then
    public static var orbPlace: OrbPlace {
        get { OrbPlace(x: store.object(forKey: "orbPosition") as? Double ?? 0.5, y: store.object(forKey: "orbVertical") as? Double ?? 0) }
        set { store.set(newValue.x, forKey: "orbPosition"); store.set(newValue.y, forKey: "orbVertical") }
    }

    public static var launcherHistory: [String] {
        get { store.stringArray(forKey: "launcherHistory") ?? [] }
        set { store.set(newValue, forKey: "launcherHistory") }
    }

    public static var setupDone: Bool {
        get { store.bool(forKey: "setup.done") }
        set { store.set(newValue, forKey: "setup.done") }
    }

    /// The accepted terms: `version` and `date` (see `Terms`)
    static var terms: [String: Any]? {
        get { store.dictionary(forKey: "terms") }
        set { store.set(newValue, forKey: "terms") }
    }

    /// Ask GitHub about once a day whether a newer Hover is published (also in Settings); nothing is installed
    public static var checkForUpdates: Bool {
        get { store.object(forKey: "checkForUpdates") as? Bool ?? true }
        set { store.set(newValue, forKey: "checkForUpdates") }
    }

    public static var setupOnly: Bool { store.bool(forKey: "setupOnly") }

    public static var setupResumePage: Int? {
        get { store.object(forKey: "setup.resumePage") as? Int }
        set { store.set(newValue, forKey: "setup.resumePage") }
    }

    /// Bundle IDs of apps left out of every screenshot (nil: the password managers of `HiddenApps`)
    public static var hiddenApps: [String]? {
        get { store.stringArray(forKey: "hiddenApps") }
        set { store.set(newValue, forKey: "hiddenApps") }
    }

    /// Websites left out of every screenshot (nil: the short list of `HiddenSites`)
    public static var hiddenSites: [String]? {
        get { store.stringArray(forKey: "hiddenSites") }
        set { store.set(newValue, forKey: "hiddenSites") }
    }

    /// Leave private browser windows out of every screenshot
    public static var hidePrivateWindows: Bool {
        get { store.object(forKey: "hidePrivateWindows") as? Bool ?? true }
        set { store.set(newValue, forKey: "hidePrivateWindows") }
    }

    /// Leave notifications, and the desktop widgets macOS draws with them, out of every screenshot
    public static var hideNotifications: Bool {
        get { store.object(forKey: "hideNotifications") as? Bool ?? true }
        set { store.set(newValue, forKey: "hideNotifications") }
    }

    /// Let Holo write its own tools, run in a sandbox, and read pages and addresses directly
    public static var makesTools: Bool {
        get { store.bool(forKey: "makesTools") }
        set { store.set(newValue, forKey: "makesTools") }
    }

    public static var allowURLControl: Bool { store.bool(forKey: "allowURLControl") }
}
