import Foundation

/// Where a model is served and what its requests need.
///
/// H's models run on the H Models API. Any model can use its own endpoint via the endpoints setting or HOLO_ENDPOINTS.
public struct ModelProfile: Sendable, Equatable {
    public let id: String
    public let title: String
    public let baseURL: URL
    /// "required" on the H API. "auto" on a self-hosted vLLM: its qwen3_coder parser reads the model's own
    /// `<tool_call>` format, where "required" would force JSON-schema decoding the models were not trained on.
    public let toolChoice: String

    public var selfHosted: Bool { !HServer.bases.contains(baseURL.absoluteString) }
}

public enum HoloModels {
    /// The model Hover uses: Holo4 27B on Hover's own endpoint of the H Models API (US only).
    public static let main = "holo4-27b-hover"
    /// Holo 4 on the H Models API: the model Hover uses, then those that take over at the rate limit.
    /// `main` stays first: Europe is asked for that one (`HServer.probe`), and refuses it until it serves it.
    public static let hosted = [main, "holo4-27b", "holo4-35b-a3b"]
    static let titles = [main: "Holo4 27B Hover", "holo4-27b": "Holo4 27B", "holo4-35b-a3b": "Holo4 35B-A3B"]
    /// The dense ones. They read a screen better than the 35B-A3B (3B active parameters), which is there for the
    /// actions: a misread there shows on the next screen, a wrong answer to the user does not.
    static let dense = [main, "holo4-27b"]

    /// Per-model endpoints: `defaults write io.holodive.agent endpoints -dict my-model http://127.0.0.1:8000/v1 …`,
    /// else `HOLO_ENDPOINTS=my-model=http://…/v1,other=http://…/v1` (environment or `.env.holo`). Read once.
    static let overrides: [String: String] = {
        var out: [String: String] = [:]
        if let raw = Credentials.key(["HOLO_ENDPOINTS"], searchFrom: Bundle.main.bundleURL) {
            for pair in raw.split(separator: ",") {
                let kv = pair.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if kv.count == 2, !kv[0].isEmpty, !kv[1].isEmpty { out[kv[0]] = kv[1] }
            }
        }
        for (k, v) in Preferences.endpoints { if let s = v as? String, !s.isEmpty { out[k] = s } }
        return out.filter { url($0.value) != nil }
    }()

    /// A server from the settings. H's own are ignored: the key decides between them (`HServer`).
    static func url(_ text: String) -> URL? {
        let url = URL(string: text.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")))
        return ["api.hcompany.ai", "api.eu.hcompany.ai"].contains(url?.host?.lowercased() ?? "") ? nil : url
    }

    /// The profile of a model id: on its own server (`endpoints`), else on the one Hover uses (`HoloClient.baseURL`).
    public static func profile(_ id: String) -> ModelProfile {
        let base = overrides[id].flatMap(url).flatMap { LocalOnly.allows($0) ? $0 : nil } ?? HoloClient.baseURL
        // "auto" on a bare server (vLLM's qwen3_coder parser reads the model's own format); H's servers take "required".
        let toolChoice = Preferences.toolChoice ?? (HServer.isH(base) ? "required" : "auto")
        return ModelProfile(id: id, title: titles[id] ?? id, baseURL: base, toolChoice: toolChoice)
    }
}
