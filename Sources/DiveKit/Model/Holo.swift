import Foundation

/// Holo (H Company Models API, OpenAI-compatible chat completions) with streamed function calls.
///
/// Speed choices:
/// - One URLSession kept warm (`warmUp()` opens TLS before the first request, and ramps TCP up with one
///   large request the server turns down), so a request reuses a connection that is already at full speed.
/// - `stream: true`, and every tool call is handed out the moment its JSON arguments close,
///   so the first action can run while the model is still writing the next one.
public final class HoloClient: @unchecked Sendable {
    /// The OpenAI-compatible base URL: `defaults write io.holodive.agent baseURL URL`, else HOLO_BASE_URL (environment or
    /// `.env.holo`), else the H Models API. A self-hosted vLLM needs no H key and has no per-minute limit.
    /// H's Models API: the server that took the key (`HServer`).
    public static var defaultBaseURL: String { HServer.current.base }
    nonisolated(unsafe) private static var savedURL = configuredURL()
    private static func configuredURL() -> String? { Preferences.baseURL ?? Credentials.key(["HOLO_BASE_URL"], searchFrom: Bundle.main.bundleURL) }
    /// Call it when the user chose another server (`OwnServer`).
    static func reloadServer() {
        let url = configuredURL()
        serverLock.withLock { savedURL = url }
    }
    private static let serverLock = NSLock()
    private static var saved: String? { serverLock.withLock { savedURL } }
    public static var baseURL: URL { server(saved) }
    static func server(_ saved: String?) -> URL { saved.flatMap(HoloModels.url) ?? URL(string: defaultBaseURL)! }
    /// True when calls go to a self-hosted server rather than the H Models API.
    public static var isSelfHosted: Bool { saved.flatMap(HoloModels.url) != nil }
    public static var endpoint: URL { baseURL.appendingPathComponent("chat/completions") }
    static var hEndpoint: URL { URL(string: defaultBaseURL + "/chat/completions")! }
    /// While the server of one model (`endpoints`) is unreachable (a dropped tunnel), its calls go to the H Models API for a
    /// minute. Never when the user runs Hover on their own server (`isSelfHosted`).
    public static let hFallbackModel = Preferences.hFallbackModel
    /// The server of a model that has its own (an endpoint override):
    /// its calls go there even when the app talks to the H Models API, which does not serve it. Nil for H models.
    public static func modelServer(_ model: String) -> URL? {
        let profile = HoloModels.profile(model)
        return profile.selfHosted ? profile.baseURL : nil
    }
    private static let downLock = NSLock()
    nonisolated(unsafe) private static var downUntil: [String: Date] = [:]
    public static func isDown(_ url: URL) -> Bool { downLock.withLock { Date() < (downUntil[url.host ?? ""] ?? .distantPast) } }
    static func markDown(_ url: URL) { downLock.withLock { downUntil[url.host ?? ""] = Date().addingTimeInterval(60) } }
    /// The H key goes to H's own servers only; another server gets the key that is for it (`OwnServer.key`).
    static func key(for url: URL, hKey: String) -> String {
        return OwnServer.key(for: url) ?? (HServer.isH(url) ? hKey : "none")
    }
    /// Calls that went to the H Models API instead (for benches and logs).
    nonisolated(unsafe) private static var fallbacks = 0
    public static var fallbackCount: Int { downLock.withLock { fallbacks } }
    static func countFallback() { downLock.withLock { fallbacks += 1 } }
    static func unreachable(_ error: Error) -> Bool {
        if let u = error as? URLError {
            return [
                .cannotConnectToHost, .timedOut, .networkConnectionLost, .cannotFindHost, .dnsLookupFailed, .badServerResponse,
                .resourceUnavailable,
            ].contains(u.code)
        }
        if case HoloError.http(let status, _) = error { return status >= 500 || status == 404 }
        return false
    }

    /// Seconds without a byte before a call to the user's own server is given up.
    static let ownServerPatience: TimeInterval = 300

    /// How long a question asked beside a decision may take: the judge, a check of the result, the reading of the request. A model on a
    /// laptop needs as long for it as for a decision. Given up on after `seconds`, it would leave every check without a verdict, and
    /// the server would still work on it.
    static func patience(_ seconds: TimeInterval) -> TimeInterval { isSelfHosted ? ownServerPatience : seconds }

    public struct Options: Sendable {
        public var model = "holo4-35b-a3b"
        public var thinking = false
        public var temperature: Double?
        public var maxTokens = 1024
        /// Dense models only: low, medium or xhigh (how long it thinks when thinking is on).
        public var reasoningEffort: String?
        /// When the consumer stops early (a dropped speculation, a hedge that lost, a stopped task), let the
        /// HTTP response run to its end instead of cancelling it: cancelling mid-stream cost the next call
        /// about 0.5 s (measured), letting it finish 0.03-0.29 s.
        public var letFinish = false
        /// Names the call in network metrics ("step", "spec", "judge").
        public var tag = "call"
        /// The one tool this call may use, by name (a call that can only answer). nil: the server's usual choice.
        public var onlyTool: String?
        /// One conversation's id, sent to the H Models API as `x-session-id`: its gateway then serves every call
        /// of the conversation from the same replica, whose prefix cache holds the conversation so far.
        /// Without it, each call goes to any replica and usually finds nothing cached.
        public var session: String?
        public init() {}
    }

    /// Network timings of one request, from URLSession's task metrics.
    public struct NetMetrics: Sendable {
        public var tag = "", model = ""
        public var proto = "", reused = false, cancelled = false
        /// Connection set-up, if a new connection was opened.
        public var connectMs: Double?, tlsMs: Double?
        /// Request sent → first response byte (network plus the server's queue and prefill).
        public var ttfbMs: Double?
        /// Request sent → last byte.
        public var totalMs: Double?
        /// Client side, before the request goes out: building the JSON body (`buildMs`), then waiting for a
        /// free connection and the URL loading system (`queueMs`, fetch start → request start).
        public var buildMs: Double?, queueMs: Double?, uploadMs: Double?
    }
    /// Called once per request when its metrics are known (at the end of the response, or on cancel).
    nonisolated(unsafe) public static var onMetrics: (@Sendable (NetMetrics) -> Void)?

    final class MetricsDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let tag: String, model: String, buildMs: Double
        init(tag: String, model: String, buildMs: Double) { self.tag = tag; self.model = model; self.buildMs = buildMs }
        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            guard let t = metrics.transactionMetrics.last, let sink = HoloClient.onMetrics else { return }
            func ms(_ a: Date?, _ b: Date?) -> Double? { guard let a, let b else { return nil }; return b.timeIntervalSince(a) * 1000 }
            var m = NetMetrics(tag: tag, model: model)
            m.proto = t.networkProtocolName ?? "?"
            m.reused = t.isReusedConnection
            m.cancelled = (task.error as? URLError)?.code == .cancelled
            m.connectMs = ms(t.connectStartDate, t.connectEndDate)
            m.tlsMs = ms(t.secureConnectionStartDate, t.secureConnectionEndDate)
            m.ttfbMs = ms(t.requestStartDate, t.responseStartDate)
            m.totalMs = ms(t.requestStartDate, t.responseEndDate)
            m.buildMs = buildMs
            m.queueMs = ms(t.fetchStartDate, t.requestStartDate)
            m.uploadMs = ms(t.requestStartDate, t.requestEndDate)
            sink(m)
        }
    }

    public struct ToolCall: Sendable, Equatable {
        public let id: String
        public let name: String
        /// The raw JSON arguments, replayed verbatim in the history.
        public let arguments: String

        public init(id: String, name: String, arguments: String) {
            self.id = id
            self.name = name
            self.arguments = arguments
        }

        public var args: [String: Any] {
            ToolSandbox.object(arguments) ?? [:]
        }

        /// False when the response ended inside the call (its token limit): what is there is only the start of it.
        var isWhole: Bool { HoloStreamParser.isCompleteObject(arguments) }
    }

    public struct Usage: Sendable, Equatable {
        public var prompt = 0, cached = 0, completion = 0
    }

    public enum Event: Sendable {
        /// First bytes of the response body.
        case firstByte
        case reasoning(String)
        case content(String)
        /// Display-only prefix of a direct answer. Never an executable tool call.
        case answerPreview(String)
        case toolCall(ToolCall)
        case done(finish: String?, usage: Usage?)
        /// The server of this model could not be reached: this call went to the H Models API.
        case fellBack
    }

    public enum HoloError: Error, LocalizedError {
        case http(Int, String)
        /// 429: the per-model requests-per-minute limit of the key's tier.
        case rateLimited(retryAfter: Double?, String)
        case noKey
        public var errorDescription: String? {
            switch self {
            case .http(let code, let message): return "Holo \(code): \(message)"
            case .rateLimited(_, let message): return "Holo 429: \(message)"
            case .noKey: return "Open the Vault and sign in with H to continue."
            }
        }
    }

    let key: String
    let session: URLSession
    /// To a server on this Mac.
    private let localSession: URLSession
    private func session(for url: URL) -> URLSession { LocalOnly.isLoopback(url) ? localSession : session }

    /// TCP starts every connection slowly. To a far server (Europe to us-west-2, ~0.16 s per round trip) the first
    /// screenshot request (250 KB) on a fresh connection took 0.78 s and the second 0.32 s, against 0.17 s once the
    /// connection had carried half a megabyte (measured 19 Dec). So the warm-up also sends one 512 KB request that the
    /// server turns down at once (an unknown model: no GPU time, nothing billed); the connection then stays at full speed
    /// through the 20 s keep-alive (checked after 60 s idle). `defaults write io.holodive.agent warmRamp -bool NO`
    /// turns it off.
    static let rampBody: Data =
        (try? JSONSerialization.data(withJSONObject: [
            "model": "hover-warmup", "max_tokens": 1,
            "messages": [["role": "user", "content": String(repeating: "x", count: 512 * 1024)]],
        ])) ?? Data()
    static var rampOn: Bool { Preferences.warmRamp }
    private let rampLock = NSLock()
    private var lastLarge: [String: TimeInterval] = [:]  // host: uptime of the last large request sent there
    private var ramping: Set<String> = []  // hosts with a warm-up under way

    /// `protocols`: simulated answers, for the self-tests.
    public init(apiKey: String, protocols: [AnyClass] = []) {
        key = apiKey
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.httpMaximumConnectionsPerHost = 4
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        if !protocols.isEmpty { config.protocolClasses = protocols }
        session = URLSession(configuration: config)
        localSession = LocalOnly.session(config, for: URL(string: "http://127.0.0.1")!)
    }

    /// Opens TLS connections ahead of the first real request, two at once so a call that starts while another
    /// is still streaming (a speculation left to finish, a hedge) does not pay a handshake; then ramps one up (`ramp`).
    public func warmUp(connections: Int = 2) async {
        var request = URLRequest(url: Self.baseURL.appendingPathComponent("models"))
        HServer.identify(&request)
        request.setValue("Bearer \(Self.isSelfHosted ? Self.key(for: Self.baseURL, hKey: key) : key)", forHTTPHeaderField: "Authorization")
        guard LocalOnly.allows(request.url) else { return }
        let session = session(for: Self.baseURL)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<max(1, connections) { group.addTask { _ = try? await session.data(for: request) } }
        }
        if !Self.isSelfHosted { await ramp(Self.hEndpoint) }
    }

    /// Sends the 512 KB warm-up (`rampBody`) to `url` unless a large request went to its host in the last minute.
    public func ramp(_ url: URL) async {
        guard Self.rampOn, LocalOnly.allows(url) else { return }
        let host = url.host ?? ""
        let go: Bool = rampLock.withLock {
            let now = ProcessInfo.processInfo.systemUptime
            guard !ramping.contains(host), now - (lastLarge[host] ?? -1e9) > 60 else { return false }
            ramping.insert(host); lastLarge[host] = now
            return true
        }
        guard go else { return }
        var request = URLRequest(url: url)
        HServer.identify(&request)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("Bearer \(url == Self.hEndpoint ? key : Self.key(for: url, hKey: key))", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.rampBody
        _ = try? await session(for: url).data(for: request)
        rampLock.withLock { _ = ramping.remove(host) }
    }

    /// A request first waits (at most 1.5 s) for a warm-up still under way to its host: sent alongside it, the request
    /// would open a second, cold connection (the servers speak HTTP/1.1).
    func afterRamp(_ url: URL) async {
        let host = url.host ?? ""
        let deadline = ProcessInfo.processInfo.systemUptime + 1.5
        while rampLock.withLock({ ramping.contains(host) }), ProcessInfo.processInfo.systemUptime < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        rampLock.withLock { lastLarge[host] = ProcessInfo.processInfo.systemUptime }
    }

    public func body(messages: [Message], tools: [[String: Any]], options: Options) -> [String: Any] {
        let profile = HoloModels.profile(options.model)
        var body: [String: Any] = [
            "model": options.model,
            "messages": Self.takesTurns(options.model, profile) ? Self.inTurns(messages.map(\.json)) : messages.map(\.json),
            "stream": true,
            "stream_options": ["include_usage": true],
            "max_tokens": options.maxTokens,
            "temperature": options.temperature ?? (options.thinking ? 0.8 : 0.0),
            "chat_template_kwargs": ["enable_thinking": options.thinking],
        ]
        body["reasoning_effort"] = Self.effort(options, profile)
        if !tools.isEmpty {
            body["tools"] = tools
            body["tool_choice"] = options.onlyTool.map { ["type": "function", "function": ["name": $0]] as Any } ?? profile.toolChoice
        }
        return body
    }

    /// How long to think. On the user's own server it goes to any model: left out, the template of Holo 4 asks for its longest
    /// reasoning, and at the top of the prompt, so the whole prompt is read again after a step that does not reason. "none" says what
    /// `enable_thinking` says, for the servers that do not pass it on (Ollama).
    private static func effort(_ options: Options, _ profile: ModelProfile) -> String? {
        guard profile.selfHosted else { return options.thinking && HoloModels.dense.contains(options.model) ? options.reasoningEffort : nil }
        let effort = options.thinking ? options.reasoningEffort ?? "medium" : "none"
        return refusalLock.withLock { refusedEfforts.contains(refusal(effort, options.model, profile.baseURL)) } ? nil : effort
    }
    /// Some servers refuse a level that the model does not have. They are not sent it again.
    private static let refusalLock = NSLock()
    nonisolated(unsafe) private static var refusedEfforts: Set<String> = []
    private static func refusal(_ effort: String, _ model: String, _ server: URL) -> String { "\(effort) \(model) \(server)" }
    /// The same request without its effort, when `error` is about that.
    private static func withoutEffort(_ payload: [String: Any], after error: String) -> [String: Any]? {
        guard let effort = payload["reasoning_effort"] as? String, let model = payload["model"] as? String,
            let server = modelServer(model),
            error.replacingOccurrences(of: model, with: "").range(of: "reasoning|think", options: [.regularExpression, .caseInsensitive]) != nil
        else { return nil }
        refusalLock.withLock { _ = refusedEfforts.insert(refusal(effort, model, server)) }
        var plain = payload
        plain["reasoning_effort"] = nil
        return plain
    }

    /// Some templates (Mistral) refuse two messages of the user in a row, even with a call and its result between them. Holo is
    /// trained on them, so only a server that refused them gets the other form.
    nonisolated(unsafe) private static var turnTakers: Set<String> = []
    private static func takesTurns(_ model: String, _ profile: ModelProfile) -> Bool {
        profile.selfHosted && refusalLock.withLock { turnTakers.contains("\(model) \(profile.baseURL)") }
    }
    /// The same request in turns, when `error` is about that.
    private static func withTurns(_ payload: [String: Any], after error: String) -> [String: Any]? {
        guard error.range(of: "roles must alternate", options: .caseInsensitive) != nil, let model = payload["model"] as? String,
            let server = modelServer(model), let messages = payload["messages"] as? [[String: Any]]
        else { return nil }
        let turns = inTurns(messages)
        guard !(turns as NSArray).isEqual(to: messages) else { return nil }
        refusalLock.withLock { _ = turnTakers.insert("\(model) \(server)") }
        var taken = payload
        taken["messages"] = turns
        return taken
    }
    /// The user and the assistant one after the other, calls and results aside: two messages of one in a row become one, and after a
    /// result the assistant says a word before the next screen.
    static func inTurns(_ messages: [[String: Any]]) -> [[String: Any]] {
        func parts(_ content: Any?) -> [[String: Any]] {
            content as? [[String: Any]] ?? (content as? String).map { [["type": "text", "text": $0]] } ?? []
        }
        var out: [[String: Any]] = [], next = "user"
        for message in messages {
            let role = message["role"] as? String ?? ""
            guard role == "user" || (role == "assistant" && message["tool_calls"] == nil) else { out.append(message); continue }
            if role == next {
                next = role == "user" ? "assistant" : "user"
            } else if let last = out.last, last["role"] as? String == role, last["tool_calls"] == nil {
                out[out.count - 1]["content"] = parts(last["content"]) + parts(message["content"])
                continue
            } else {
                out.append(["role": next, "content": next == "user" ? "Go on." : "I look at the screen."])
            }
            out.append(message)
        }
        return out
    }

    /// Streams one completion. Cancelling the consuming task cancels the HTTP request, unless
    /// `options.letFinish`: then the response is read to its end and dropped.
    /// The conversation's id goes only to the H Models API, whose gateway pins a session to one replica.
    static func identify(_ request: inout URLRequest, session: String?, onH: Bool) {
        guard onH, let session, !session.isEmpty else { return }
        request.setValue(session, forHTTPHeaderField: "x-session-id")
    }

    public func stream(messages: [Message], tools: [[String: Any]], options: Options) -> AsyncThrowingStream<Event, Error> {
        stream(body(messages: messages, tools: tools, options: options), options: options)
    }

    /// Streams the answer to a body built before (`RecordedRequest`).
    public func stream(_ payload: [String: Any], options: Options) -> AsyncThrowingStream<Event, Error> {
        let entered = ProcessInfo.processInfo.systemUptime
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: Event.self)
        let task = Task { [key, self] in
            do {
                // The user's own server answers or the call fails: what they said never goes to H instead.
                let own = Self.isSelfHosted
                // The server of one model (`endpoints`) first (its own key, a short idle timeout); if it cannot be reached
                // before any byte came back, the same request goes to the H Models API with an H model.
                // The server other than the H Models API, if any: the model's own or the configured self-hosted one.
                let alt: URL? =
                    Self.modelServer(options.model).map { $0.appendingPathComponent("chat/completions") }
                    ?? (own ? Self.endpoint : nil)
                func open(onH: Bool) async throws -> (URLSession.AsyncBytes, URLResponse) {
                    var body = payload
                    if onH && alt != nil {
                        body["model"] = Self.hFallbackModel
                        if body["reasoning_effort"] as? String == "none" { body["reasoning_effort"] = nil }
                    }
                    let isH = onH || alt == nil
                    let url = isH ? Self.hEndpoint : alt!
                    try LocalOnly.require(url)
                    let inEurope = url.absoluteString.hasPrefix(HServer.europe.base)
                    var request = URLRequest(url: url)
                    HServer.identify(&request)
                    request.httpMethod = "POST"
                    request.setValue("Bearer \(isH ? key : Self.key(for: url, hKey: key))", forHTTPHeaderField: "Authorization")
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    Self.identify(&request, session: options.session, onH: isH)
                    // A cold server of H can take ~10 s; a large model on a laptop, minutes to load and read the screen.
                    if own { request.timeoutInterval = Self.ownServerPatience } else if !isH || inEurope { request.timeoutInterval = 15 }
                    request.httpBody = try ToolJSON.body(body)
                    await self.afterRamp(url)
                    let built = (ProcessInfo.processInfo.systemUptime - entered) * 1000
                    let answer: (URLSession.AsyncBytes, URLResponse)
                    do {
                        answer = try await self.session(for: url).bytes(
                            for: request,
                            delegate: MetricsDelegate(
                                tag: options.tag, model: body["model"] as? String ?? options.model, buildMs: built))
                    } catch  where inEurope && Self.unreachable(error) && !Task.isCancelled {
                        HServer.leaveEurope()
                        return try await open(onH: onH)
                    }
                    let (bytes, response) = answer
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    // Europe is down or refuses the account: the same request goes to the US.
                    if inEurope && (status >= 500 || [401, 403, 404].contains(status)) {
                        HServer.leaveEurope()
                        return try await open(onH: onH)
                    }
                    // The server of one model that fails before any byte: the caller moves on.
                    if !isH && !own && (status >= 500 || status == 404) { throw HoloError.http(status, "server error") }
                    return (bytes, response)
                }
                let (bytes, response): (URLSession.AsyncBytes, URLResponse)
                if own {
                    (bytes, response) = try await open(onH: false)
                } else if let alt, !Self.isDown(alt) {
                    do { (bytes, response) = try await open(onH: false) } catch  where Self.unreachable(error) && !Task.isCancelled {
                        Self.markDown(alt)
                        Self.countFallback()
                        continuation.yield(.fellBack)
                        (bytes, response) = try await open(onH: true)
                    }
                } else {
                    if alt != nil { Self.countFallback() }
                    (bytes, response) = try await open(onH: true)
                }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200 else {
                    var text = ""
                    for try await line in bytes.lines { text += line; if text.count > 600 { break } }
                    if status == 429 {
                        let after = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
                        throw HoloError.rateLimited(retryAfter: after, Self.errorMessage(text))
                    }
                    let message = Self.errorMessage(text)
                    if let accepted = Self.withoutEffort(payload, after: message) ?? Self.withTurns(payload, after: message) {
                        for try await event in self.stream(accepted, options: options) { continuation.yield(event) }
                        return continuation.finish()
                    }
                    throw HoloError.http(own && status >= 500 && OwnServer.lacksRoom(message) ? 400 : status, message)
                }
                continuation.yield(.firstByte)
                var parser = HoloStreamParser()
                let inEurope = response.url?.absoluteString.hasPrefix(HServer.europe.base) == true
                let started = ProcessInfo.processInfo.systemUptime
                var pieces = 0
                for try await line in bytes.lines {
                    pieces += 1
                    if inEurope, HServer.tooSlow(pieces: pieces, seconds: ProcessInfo.processInfo.systemUptime - started) {
                        HServer.leaveEurope()  // from the next request on: this answer has begun
                    }
                    for event in parser.feed(line) { continuation.yield(event) }
                    if let failure = parser.failure, !parser.handedOut {
                        // As if the server had answered with it. On H's servers, only a rate limit: after another error the reply is empty,
                        // and Hover asks again.
                        if own { throw failure }
                        if case .rateLimited = failure { throw failure }
                    }
                    if parser.finished { break }
                }
                // Out of memory, for instance. macOS reports no error when the connection just closes.
                if own, parser.isCut { throw URLError(.networkConnectionLost) }
                for event in parser.finish() { continuation.yield(event) }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        // Left to finish, a call keeps the connection for the next one. The user's own server would work on a stopped task for minutes,
        // and make the next request wait behind it.
        let letFinish = options.letFinish && !Self.isSelfHosted
        continuation.onTermination = { _ in if !letFinish { task.cancel() } }
        return stream
    }

    static func errorMessage(_ body: String) -> String {
        if let data = body.data(using: .utf8),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
            if let e = json["error"] as? [String: Any], let m = e["message"] as? String { return m }
            if let m = json["detail"] as? String { return m }
            if let m = json["message"] as? String { return m }
        }
        return body.hasPrefix("<") ? "" : String(body.prefix(200))  // a web page says nothing of use
    }
}

/// Server-sent chat-completion chunks → events. A tool call is emitted as soon as its
/// arguments parse as a complete JSON object, not at the end of the response.
public struct HoloStreamParser {
    /// A server that gives its calls no id gets one that no other step has.
    private struct Partial { var id = "call_" + UUID().uuidString.prefix(8), name = "", arguments = "", emitted = false }
    private var calls: [Int: Partial] = [:]
    private var usage: HoloClient.Usage?
    private var finishReason: String?
    public private(set) var finished = false
    /// The server failed after it had begun to answer (out of memory, a prompt too long): it says so in the stream.
    private(set) var failure: HoloClient.HoloError?
    /// A whole call is out: the task goes on with it, whatever happens to the rest of the response.
    var handedOut: Bool { calls.values.contains(where: \.emitted) }
    /// Nothing says that the response is over: what it holds is not the answer.
    var isCut: Bool { !finished && finishReason == nil && !handedOut }

    public init() {}

    public mutating func feed(_ line: String) -> [HoloClient.Event] {
        let line = line.trimmingCharacters(in: .whitespaces)
        guard line.hasPrefix("data:") else { return [] }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { finished = true; return [] }
        guard let data = payload.data(using: .utf8),
            let chunk = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [] }
        if let error = chunk["error"], !Self.isNothing(error) {
            failure = Self.failure(error, message: (error as? String) ?? HoloClient.errorMessage(payload))
            return []
        }
        var out: [HoloClient.Event] = []
        if let u = chunk["usage"] as? [String: Any] {
            var usage = HoloClient.Usage()
            usage.prompt = u["prompt_tokens"] as? Int ?? 0
            usage.completion = u["completion_tokens"] as? Int ?? 0
            usage.cached = (u["prompt_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int ?? 0
            self.usage = usage
        }
        for choice in chunk["choices"] as? [[String: Any]] ?? [] {
            if let f = choice["finish_reason"] as? String { finishReason = f }
            guard let delta = choice["delta"] as? [String: Any] else { continue }
            if let r = (delta["reasoning"] ?? delta["reasoning_content"]) as? String, !r.isEmpty { out.append(.reasoning(r)) }
            if let c = delta["content"] as? String, !c.isEmpty { out.append(.content(c)) }
            for call in delta["tool_calls"] as? [[String: Any]] ?? [] {
                let index = call["index"] as? Int ?? 0
                var p = calls[index] ?? Partial()
                if let id = call["id"] as? String, !id.isEmpty { p.id = id }
                if let fn = call["function"] as? [String: Any] {
                    if let n = fn["name"] as? String { p.name += n }
                    if let a = fn["arguments"] as? String { p.arguments += a }
                }
                if !p.emitted, !p.name.isEmpty, Self.isCompleteObject(p.arguments) {
                    p.emitted = true
                    out.append(.toolCall(.init(id: p.id, name: p.name, arguments: p.arguments)))
                } else if !p.emitted, index == 0, calls.count <= 1, p.name == "answer",
                    let preview = Self.answerPrefix(p.arguments)
                {
                    out.append(.answerPreview(preview))
                }
                calls[index] = p
            }
        }
        return out
    }

    /// The error an HTTP answer would have been. Without a code, or when the prompt is too long, which servers also call their own fault
    /// (500), it is about the request: asking again changes nothing, and the user reads what the server says.
    private static func failure(_ error: Any, message: String) -> HoloClient.HoloError {
        let fields = error as? [String: Any] ?? [:]
        let code = fields["code"] as? Int ?? (fields["code"] as? String).flatMap(Int.init)
        let limited = ["code", "type"].contains { (fields[$0] as? String)?.range(of: "rate.?limit", options: [.regularExpression, .caseInsensitive]) != nil }
        if code == 429 || limited { return .rateLimited(retryAfter: nil, message) }
        guard let code, (400..<600).contains(code), !(code >= 500 && OwnServer.lacksRoom(message)) else {
            return .http(400, message)
        }
        return .http(code, message)
    }

    /// `{}`, `""`, `false`: some servers send the field with nothing in it.
    private static func isNothing(_ value: Any) -> Bool {
        switch value {
        case let text as String: return text.allSatisfy(\.isWhitespace)
        case let number as NSNumber: return number.intValue == 0
        case let fields as [String: Any]: return fields.values.allSatisfy(isNothing)
        case let list as [Any]: return list.allSatisfy(isNothing)
        default: return value is NSNull
        }
    }

    /// End of stream: hand out calls whose arguments never closed cleanly, then `done`.
    public mutating func finish() -> [HoloClient.Event] {
        var out: [HoloClient.Event] = []
        for index in calls.keys.sorted() {
            guard var p = calls[index], !p.emitted, !p.name.isEmpty else { continue }
            p.emitted = true; calls[index] = p
            // A tool without arguments: some servers write nothing there, or "null".
            let none = ["", "null"].contains(p.arguments.trimmingCharacters(in: .whitespacesAndNewlines))
            out.append(.toolCall(.init(id: p.id, name: p.name, arguments: none ? "{}" : p.arguments)))
        }
        out.append(.done(finish: finishReason, usage: usage))
        return out
    }

    /// Close only the open JSON string in a copy. The decoder waits out split
    /// escapes and surrogate pairs. Never show raw JSON, other fields or reasoning.
    private static func answerPrefix(_ partial: String) -> String? {
        guard partial.utf8.count <= 16_384,
            let fields = try? JSONDecoder().decode([String: String].self, from: Data((partial + "\"}").utf8)),
            fields.count == 1, let text = fields["content"] ?? fields["text"]
        else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func isCompleteObject(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("{"), t.hasSuffix("}") else { return false }
        return (try? JSONSerialization.jsonObject(with: Data(t.utf8))) is [String: Any]
    }
}

// Separate from streaming tool generation. No provider fallback or additional
// remote inference when the caller uses a self-hosted model.
extension HoloClient {
    func selectionEvidence(
        request: String, proposal: String, options: [String],
        model: String = HoloModels.main
    ) async -> SelectionEvidence? {
        guard !Task.isCancelled, !Self.isSelfHosted else { return nil }
        var r = URLRequest(url: Self.endpoint, timeoutInterval: 2)
        HServer.identify(&r)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        do {
            r.httpBody = try SelectionEvidence.body(request: request, proposal: proposal, options: options, model: model)
            let (data, response) = try await session.data(for: r)
            guard !Task.isCancelled, (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return SelectionEvidence.parse(data)
        } catch { return nil }
    }
}
