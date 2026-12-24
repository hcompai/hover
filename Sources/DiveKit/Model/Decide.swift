import Foundation

/// Quick yes/no judgments on Holo, with a probability instead of a guess.
///
/// One token, no thinking: Holo answers "Yes" or "No" and the API returns the log-probabilities of its
/// top tokens, so P(yes) comes out of a single short call (about 0.4 s for text on holo4-27b from Paris).
/// A judgment runs beside the main call, never in front of it: the main call starts at once and only its
/// first action waits for the verdict.
public enum Decide {
    public static let model = HoloModels.main

    public struct Verdict: Sendable {
        /// P(yes), from the log-probabilities of the yes and no tokens (renormalised over the two).
        public var yes: Double
        public var ms: Int
    }

    public enum DecideError: Error { case noAnswer, http(Int) }

    /// P(yes) for a question answered with one word. `image`: an optional JPEG shown with it.
    public static func yes(
        _ question: String, image: Data? = nil, client: HoloClient, model: String = Decide.model,
        timeout: TimeInterval = 2.0
    ) async throws -> Verdict {
        let t0 = ProcessInfo.processInfo.systemUptime
        let data = try await firstToken(
            question + "\nAnswer with one word: Yes or No.", image: image, client: client,
            model: model, timeout: timeout)
        guard let p = probability(fromResponse: data) else { throw DecideError.noAnswer }
        return Verdict(yes: p, ms: Int((ProcessInfo.processInfo.systemUptime - t0) * 1000))
    }

    /// The same from the first model of the pool that answers.
    static func yes(_ question: String, client: HoloClient, pool: ModelPool) async throws -> Verdict {
        var tried: Set<String> = [], failure: Error = DecideError.noAnswer
        while let model = pool.pick(excluding: tried, preferred: Decide.model) {
            try Task.checkCancellation()
            tried.insert(model)
            pool.noteCall(model)
            do { return try await yes(question, client: client, model: model) } catch { failure = error }
        }
        throw failure
    }

    /// One choice among a few, each named by a single letter: the probability of each letter, from the same one-token
    /// call as `yes` (the API returns at most 5 top tokens, so at most 5 choices).
    public struct Choice: Sendable {
        public var p: [String: Double]
        public var ms: Int
    }

    public static func choose(
        _ question: String, among letters: [String], client: HoloClient, model: String = Decide.model,
        timeout: TimeInterval = 2.0
    ) async throws -> Choice {
        let t0 = ProcessInfo.processInfo.systemUptime
        let data = try await firstToken(
            question + "\nAnswer with one letter: " + letters.joined(separator: ", ") + ".",
            image: nil, among: letters, client: client, model: model, timeout: timeout)
        guard let p = distribution(fromResponse: data, letters: letters) else { throw DecideError.noAnswer }
        return Choice(p: p, ms: Int((ProcessInfo.processInfo.systemUptime - t0) * 1000))
    }

    /// The completion of one token, with the log-probabilities of its top candidates.
    private static func firstToken(
        _ prompt: String, image: Data?, among choices: [String]? = nil, client: HoloClient, model: String,
        timeout: TimeInterval
    ) async throws -> Data {
        var content: [[String: Any]] = []
        if let image { content.append(["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + image.base64EncodedString()]]) }
        content.append(["type": "text", "text": prompt])
        var body: [String: Any] = [
            "model": model,
            "messages": [["role": "user", "content": content]],
            "max_tokens": 1, "temperature": 0, "logprobs": true, "top_logprobs": 5,  // the API allows at most 5
            "chat_template_kwargs": ["enable_thinking": false],
        ]
        // The server only lets the choices through: no probability is lost on the start of a sentence.
        if let choices { body["structured_outputs"] = ["choice": choices] }
        guard !HoloClient.isSelfHosted else { throw DecideError.noAnswer }
        let url = HoloClient.endpoint
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("Bearer \(client.key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await client.session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw DecideError.http(status) }
        return data
    }

    /// The top candidates of the first token: (token, probability).
    static func topTokens(fromResponse data: Data) -> [(token: String, p: Double)]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let choice = (json["choices"] as? [[String: Any]])?.first,
            let first = ((choice["logprobs"] as? [String: Any])?["content"] as? [[String: Any]])?.first,
            let tops = first["top_logprobs"] as? [[String: Any]]
        else { return nil }
        return tops.compactMap { t in
            guard let token = t["token"] as? String, let lp = (t["logprob"] as? Double) ?? (t["logprob"] as? Int).map(Double.init) else { return nil }
            return (token.trimmingCharacters(in: .whitespacesAndNewlines), exp(lp))
        }
    }

    /// The probability of each letter, renormalised over the letters, only when they account for at least half the
    /// distribution (otherwise the model was not answering the question).
    public static func distribution(fromResponse data: Data, letters: [String]) -> [String: Double]? {
        guard let tops = topTokens(fromResponse: data) else { return nil }
        var p: [String: Double] = [:]
        for t in tops {
            let key = t.token.trimmingCharacters(in: .punctuationCharacters).uppercased()
            if letters.contains(key) { p[key, default: 0] += t.p }
        }
        let total = p.values.reduce(0, +)
        guard (0.5...1.001).contains(total) else { return nil }
        return p.mapValues { $0 / total }
    }

    /// P(yes) from a chat completion with `top_logprobs`: the yes-like and no-like tokens' probabilities,
    /// renormalised only when those tokens account for at least half the distribution.
    public static func probability(fromResponse data: Data) -> Double? {
        guard let tops = topTokens(fromResponse: data) else { return nil }
        var yes = 0.0, no = 0.0
        for t in tops {
            let w = t.token.lowercased()
            if ["yes", "true"].contains(w) { yes += t.p } else if ["no", "false"].contains(w) { no += t.p }
        }
        guard (0.5...1.001).contains(yes + no) else { return nil }
        return yes / (yes + no)
    }

    /// Hands-free listening hears the whole room: is this sentence a request to the assistant, or talk with
    /// someone else (a colleague, a call, thinking aloud)? `lastRequest`: what the assistant was asked last.
    public static func addressedQuestion(_ text: String, app: String?, lastRequest: String?, asked: String? = nil) -> String {
        var q =
            "A Mac's microphone is always on in an open-plan office. Most of what it hears is the user talking with colleagues, "
            + "on calls or to themselves, and is not for the computer. The user can also give spoken orders to an assistant that "
            + "operates the Mac: it opens apps and sites, clicks, types, writes and sends messages, searches, scrolls, reads the screen "
            + "and answers questions about it. Orders to it are instructions or questions about the computer and what is on screen, "
            + "or a correction of what it is doing."
        if let app { q += "\nThe app in front: \(app)." }
        if let lastRequest { q += "\nThe last order the assistant received: \u{201C}\(lastRequest)\u{201D}." }
        if let asked {
            q +=
                "\nThe assistant has just asked the user: \u{201C}\(asked)\u{201D}. Words that answer it, even a name, a number or a "
                + "single word, are for the assistant. Words that do not answer it are judged as usual."
        }
        q += "\nJust heard: \u{201C}\(text)\u{201D}"
        q +=
            "\nIs this an order or question for the assistant? Social talk, plans, opinions, questions for a person (\u{201C}where do "
            + "we eat?\u{201D}, \u{201C}can you send me the doc?\u{201D} said to a colleague) and talk on a call are not. "
            + "Small talk that would suit an AI as well (\u{201C}what are you?\u{201D}, \u{201C}do you like jazz?\u{201D}, \u{201C}tell me something funny\u{201D}) "
            + "is for the assistant; what only a person who knows the user could answer is not."
        return q
    }
}
