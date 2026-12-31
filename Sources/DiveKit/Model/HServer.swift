import Foundation

/// H's Models API runs in the US and in Europe. Every account can use the US one; Europe is closer to some users but
/// accepts only some accounts. Hover asks Europe when a key is added and at each launch. An account that Europe accepts
/// uses it, and the US for ten minutes whenever Europe fails or writes too slowly (`leaveEurope`).
public enum HServer: String, Sendable, CaseIterable {
    case us, europe

    var base: String { self == .europe ? "https://api.eu.hcompany.ai/v1" : "https://api.hcompany.ai/v1" }
    /// A set, not a loop over the cases: optimized, that loop crashes the compiler of Swift 6.4.2 on Windows.
    static let bases: Set<String> = [HServer.us.base, HServer.europe.base]

    static func isH(_ url: URL?) -> Bool { url?.host.map { $0 == "hcompany.ai" || $0.hasSuffix(".hcompany.ai") } == true }

    static func identify(_ request: inout URLRequest) {
        guard isH(request.url) else { return }
        request.setValue("hover", forHTTPHeaderField: "X-HCompany-Client-Name")
        request.setValue("desktop", forHTTPHeaderField: "X-HCompany-Client-Type")
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        request.setValue(version, forHTTPHeaderField: "X-HCompany-Client-Version")
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var awayUntil: TimeInterval = 0

    /// The US until Europe has accepted the key, and while Europe has a problem.
    static var current: HServer {
        guard Preferences.server == HServer.europe.rawValue else { return .us }
        return lock.withLock { ProcessInfo.processInfo.systemUptime < awayUntil } ? .us : .europe
    }

    static func leaveEurope(for seconds: TimeInterval = 600) {
        lock.withLock { awayUntil = ProcessInfo.processInfo.systemUptime + seconds }
    }

    /// Too slow to work with: a healthy server sends over 100 pieces of an answer a second, an overloaded one under 5
    /// (measured 23 Dec: 41 s for one step).
    static func tooSlow(pieces: Int, seconds: TimeInterval) -> Bool { seconds > 2 && Double(pieces) / seconds < 15 }

    /// Where this key belongs, or nil when Europe did not answer well in 3 s (no connection, an outage, too many
    /// requests). A short answer from the model: listing the models proves neither access nor speed. 40 tokens take
    /// 0.4 s on a healthy server, over 3 s on an overloaded one.
    static func probe(key: String, send: (URLRequest) async throws -> (Data, URLResponse)) async -> HServer? {
        var request = URLRequest(url: URL(string: HServer.europe.base + "/chat/completions")!, timeoutInterval: 3)
        identify(&request)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "model": HoloModels.hosted[0], "max_tokens": 40, "temperature": 0, "chat_template_kwargs": ["enable_thinking": false],
            "messages": [["role": "user", "content": "Count from 1 to 50."]],
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (_, response) = try? await send(request) else { return nil }
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200..<300: return .europe
        case 401, 403, 404: return .us
        default: return nil
        }
    }

    /// Asks Europe about this key and remembers its answer, unless the key was replaced meanwhile. True when the server changed.
    @discardableResult
    public static func choose(key: String) async -> Bool {
        guard !HoloClient.isSelfHosted else { return false }
        let before = current
        let found = await probe(key: key) { try await URLSession.shared.data(for: $0) }
        guard Credentials.holoKey() == key else { return false }
        if let found {
            Preferences.server = found.rawValue
            lock.withLock { awayUntil = 0 }
        } else {
            leaveEurope()
        }
        return current != before
    }
}
