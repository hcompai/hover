import Foundation

/// Hover keeps API keys and the isolated ElevenLabs session in an encrypted file (`MacSeal`) only this macOS user can read.
/// Not in the Keychain: macOS asked for the login password again whenever the app's signature changed.
/// Each API key stands for the environment name the rest of the code already asks
/// `Credentials` for, so a key in the Vault wins over the environment and `.env.holo`.
///
/// Only the app reads the Vault: a command-line tool (the bench) keeps using the environment and `.env.holo`.
public enum Vault {
    public struct Item: Sendable, Identifiable, Equatable {
        /// The environment name it stands for (HOLO_API_KEY…).
        public let id: String
        public let title: String
        public let detail: String
        public let required: Bool
        public let link: URL?
        public let linkTitle: String
        public let placeholder: String
    }

    public static let hModels = Item(
        id: "HOLO_API_KEY", title: "H Models API",
        detail: "Holo reads your screen and decides each click and keystroke.",
        required: true, link: URL(string: "https://platform.hcompany.ai/settings/api-keys"), linkTitle: "Manage keys",
        placeholder: "hk-…")

    public static let gradium = Item(
        id: "GRADIUM_API_KEY", title: "Gradium",
        detail: "Create a key in Gradium Studio, then paste it here. Gradium transcribes your audio in the cloud.",
        required: false, link: URL(string: "https://studio.gradium.ai/"), linkTitle: "Open Studio",
        placeholder: "Gradium API key")
    public static let elevenLabs = Item(
        id: "ELEVENLABS_API_KEY", title: "ElevenLabs",
        detail: "Use a key with speech-to-text access. Scribe transcribes your audio in the cloud.",
        required: false, link: URL(string: "https://elevenlabs.io/app/settings/api-keys"), linkTitle: "Manage keys",
        placeholder: "ElevenLabs API key")
    public static let mistral = Item(
        id: "MISTRAL_API_KEY", title: "Mistral", detail: "Voxtral transcribes your audio in the cloud.",
        required: false, link: URL(string: "https://console.mistral.ai/api-keys"), linkTitle: "Get a key", placeholder: "Mistral API key")
    public static let openAI = Item(
        id: "OPENAI_API_KEY", title: "OpenAI", detail: "OpenAI transcribes your audio in the cloud.",
        required: false, link: URL(string: "https://platform.openai.com/api-keys"), linkTitle: "Get a key", placeholder: "OpenAI API key")
    public static let groq = Item(
        id: "GROQ_API_KEY", title: "Groq", detail: "Whisper transcribes your audio in Groq’s cloud.",
        required: false, link: URL(string: "https://console.groq.com/keys"), linkTitle: "Get a key", placeholder: "Groq API key")
    /// The key of the user's own speech server (`VoiceServer.own`), if it asks for one.
    public static let ownVoice = Item(
        id: "VOICE_API_KEY", title: "Other", detail: "Any server with OpenAI’s transcription API, on this Mac or elsewhere.",
        required: false, link: nil, linkTitle: "", placeholder: "Optional")
    public static let items = [hModels, elevenLabs, gradium, mistral, openAI, groq, ownVoice]

    /// One file per bundle id, so a preview build never touches the installed app's keys.
    static let file = SecretFile(
        url: URL.applicationSupportDirectory.appendingPathComponent(Bundle.main.bundleIdentifier ?? "io.holodive.agent", isDirectory: true)
            .appendingPathComponent("vault.json"),
        sealing: MacSeal.available)
    /// The Vault is read inside the app bundle only.
    static var enabled: Bool {
        #if !os(macOS)
            return Bundle.main.executableURL?.lastPathComponent.lowercased().replacingOccurrences(of: ".exe", with: "") == "hover"
        #else
            return Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
        #endif
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: String]?

    /// The secret for an environment name, or nil.
    public static func get(_ name: String) -> String? {
        guard enabled else { return nil }
        return lock.withLock {
            guard let values = cache ?? file.open() else { return nil }
            cache = values
            return values[name]
        }
    }

    public static func has(_ name: String) -> Bool { get(name) != nil }

    /// Stores a secret; nil or blank removes it. Returns false when the file could not be read or written.
    @discardableResult
    public static func set(_ name: String, _ value: String?, replaceExisting: Bool = true) -> Bool {
        guard enabled else { return false }
        let ok = lock.withLock {
            // Keys read since Hover opened: the file is fine, and this failure will pass.
            guard let stored = file.read() ?? (cache == nil ? file.startOver() : nil),
                let values = updated(stored, name, value, replaceExisting: replaceExisting), file.write(values)
            else { return false }
            cache = values
            return true
        }
        if ok, name == hModels.id { Preferences.server = nil }  // another key can belong to the other server
        return ok
    }

    /// The secrets after a change, or nil when it is not allowed:
    /// browser sign-in must never replace a key that appeared while the user was away.
    static func updated(_ values: [String: String], _ name: String, _ value: String?, replaceExisting: Bool) -> [String: String]? {
        guard replaceExisting || values[name] == nil else { return nil }
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard replaceExisting || !trimmed.isEmpty else { return nil }
        var out = values
        out[name] = trimmed.isEmpty ? nil : trimmed
        return out
    }

    // MARK: checking a key

    public enum Check: Equatable, Sendable {
        case ok(String)
        case refused(String)
        case unreachable(String)
    }

    /// Asks the service whether the key works, without sending anything but the key.
    public static func check(_ name: String, value: String) async -> Check {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return .refused("Empty") }
        guard !LocalOnly.on else { return .unreachable("Not checked: everything stays on this Mac") }
        var request: URLRequest
        switch name {
        case "HOLO_API_KEY":
            await HServer.choose(key: key)
            return await checkH(key: key) { try await URLSession.shared.data(for: $0) }
        case "GRADIUM_API_KEY":
            return await GradiumSession.check(key: key)
        case "ELEVENLABS_API_KEY":
            // Restricted speech keys need not have permission to read the user's profile.
            request = URLRequest(url: URL(string: "https://api.elevenlabs.io/v1/single-use-token/realtime_scribe")!)
            request.httpMethod = "POST"
            request.setValue(key, forHTTPHeaderField: "xi-api-key")
        default:
            guard let service = VoiceServer.services.first(where: { $0.item.id == name }) else { return .ok("Saved") }
            return await VoiceServer.check(service.base, key: key, model: service.model)
        }
        request.timeoutInterval = 10
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            switch code {
            case 200..<300:
                if name == elevenLabs.id {
                    guard ElevenLabsConnection.decodeToken(data) != nil else {
                        return .unreachable("Couldn’t verify Scribe access")
                    }
                    return .ok("Scribe is available")
                }
                return .ok("Connected")
            case 401, 403: return .refused("The service refused this key")
            default: return .unreachable("The service answered \(code)")
            }
        } catch {
            return .unreachable("No answer: check your connection")
        }
    }

    static func checkH(key: String, send: (URLRequest) async throws -> (Data, URLResponse)) async -> Check {
        var request = URLRequest(url: URL(string: HoloClient.defaultBaseURL + "/models")!, timeoutInterval: 10)
        HServer.identify(&request)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await send(request) else { return .unreachable("Can’t reach H’s server: check your connection") }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch code {
        case 200..<300:
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            guard let models = json?["data"] as? [[String: Any]] else { return .ok("Connected") }
            return .ok("Connected, \(models.count) model\(models.count == 1 ? "" : "s")")
        case 401: return .refused("H refused this key")
        case 403: return .refused("This H account doesn’t have access to H Models")
        default: return .unreachable("H’s server is unavailable right now (\(code))")
        }
    }
}
