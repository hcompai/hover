import CryptoKit
import Foundation
import MacCompat

private func code(_ body: () async throws -> Void) async -> URLError.Code? {
    do { try await body(); return nil } catch { return (error as? URLError)?.code ?? .unknown }
}

private final class Judge: NSObject, URLSessionDownloadDelegate, URLSessionWebSocketDelegate, @unchecked Sendable {
    let lock = NSLock()
    var asked: [String] = [], allow = true, metrics: URLSessionTaskTransactionMetrics?, saved: Data?, last: Int64 = 0, closed = 0
    var ended: CheckedContinuation<Error?, Never>?
    func urlSession(
        _ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest q: URLRequest,
        completionHandler done: @escaping (URLRequest?) -> Void
    ) {
        asked.append(q.url!.absoluteString)
        done(allow ? q : nil)
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didFinishCollecting m: URLSessionTaskMetrics) { metrics = m.transactionMetrics.last }
    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo u: URL) { saved = try? Data(contentsOf: u) }
    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didWriteData: Int64, totalBytesWritten t: Int64, totalBytesExpectedToWrite: Int64) {
        last = t
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) { ended?.resume(returning: e); ended = nil }
    func urlSession(_ s: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith c: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        closed = c.rawValue
    }
}

/// `base`: where server.py answers.
func networkChecks(_ base: String) async throws {
    let session = URLSession(configuration: .ephemeral)
    func get(_ path: String, _ change: (inout URLRequest) -> Void = { _ in }) async throws -> (String, HTTPURLResponse) {
        var r = URLRequest(url: URL(string: base + path)!)
        change(&r)
        let (d, a) = try await session.data(for: r)
        return (String(decoding: d, as: UTF8.self), a as! HTTPURLResponse)
    }
    let (echo, first) = try await get("/echo?q=a%20b%C3%A9") { $0.setValue("Bearer k", forHTTPHeaderField: "Authorization") }
    check(first.statusCode == 200 && echo.contains("GET /echo?q=a%20b%C3%A9\n") && echo.contains("authorization: Bearer k"), "a request arrives as written")
    check(first.mimeType == "text/plain" && first.textEncodingName == "utf-8", "the type and its encoding are read")
    check(try await get("/zip").0 == "plié — 你好", "a packed answer is unpacked")
    check(try await get("/missing").1.statusCode == 404, "a 404 is an answer, not an error")
    let big = Data((0..<8_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    let digest = SHA256.hash(data: big).map { String(format: "%02x", $0) }.joined()
    check(
        try await get("/digest") {
            $0.httpMethod = "POST"; $0.httpBody = big
        }.0 == digest, "8 MB arrive whole")
    let twenty = try await withThrowingTaskGroup(of: Bool.self) { g in
        for i in 0..<20 { g.addTask { try await get("/echo?\(i)").0.hasPrefix("GET /echo?\(i)\n") } }
        return try await g.reduce(0) { $0 + ($1 ? 1 : 0) }
    }
    check(twenty == 20, "20 at once do not mix")
    check(
        await code { _ = try await get("/echo") { $0.setValue("a\r\nX-Evil: 1", forHTTPHeaderField: "X-A") } } == .unsupportedURL, "a value cannot add a header"
    )

    // Redirections.
    let moved = try await get("/elsewhere") {
        $0.setValue("Bearer k", forHTTPHeaderField: "Authorization"); $0.setValue("s", forHTTPHeaderField: "xi-api-key")
    }.0
    check(moved.hasPrefix("GET /echo") && !moved.contains("authorization") && !moved.contains("api-key"), "a key does not follow to another host")
    check(
        try await get("/see-other") {
            $0.httpMethod = "POST"; $0.httpBody = Data("x".utf8)
        }.0.hasPrefix("GET /echo"), "a form that moves becomes a GET")
    check(try await get("/loop").1.statusCode == 302, "a loop ends")
    let judge = Judge()
    judge.allow = false
    let strict = URLSession(configuration: .ephemeral, delegate: judge, delegateQueue: nil)
    let stopped = try await strict.data(for: URLRequest(url: URL(string: base + "/elsewhere")!)).1 as! HTTPURLResponse
    check(stopped.statusCode == 302 && judge.asked.count == 1, "the delegate can refuse one: \(judge.asked)")
    check(judge.metrics?.remoteAddress != nil, "the address reached is known: \(judge.metrics?.remoteAddress ?? "")")

    // Streams.
    var lines: [String] = [], early = 0.0
    let start = Date()
    let (bytes, _) = try await session.bytes(for: URLRequest(url: URL(string: base + "/events")!))
    for try await line in bytes.lines { if lines.isEmpty { early = Date().timeIntervalSince(start) }; lines.append(line) }
    check(lines == (0..<1000).map { "data: événement \($0)" }, "1000 events, each whole: \(lines.count)")
    check(early < 0.3, "the first comes at once: \(Int(early * 1000)) ms")
    var few = 0
    for try await _ in try await session.bytes(for: URLRequest(url: URL(string: base + "/events")!)).0.lines { few += 1; if few == 3 { break } }
    check(few == 3, "a stream can be left")

    // Failures.
    let t0 = Date()
    let silent = await code { _ = try await get("/slow") { $0.timeoutInterval = 2 } }
    check(silent == .timedOut && Date().timeIntervalSince(t0) < 4, "a silent server times out: \(silent?.rawValue ?? 0), \(Date().timeIntervalSince(t0)) s")
    for path in ["/cut", "/cut-chunks"] {
        let why = await code { _ = try await get(path) }
        check(why == .networkConnectionLost || why == .badServerResponse, "half an answer is an error (\(path)): \(why?.rawValue ?? 0)")
    }
    check(await code { _ = try await session.data(from: URL(string: "http://127.0.0.1:9/")!) } == .cannotConnectToHost, "nobody there")
    check(await code { _ = try await session.data(from: URL(string: "https://nowhere.invalid/")!) } == .cannotFindHost, "no such name")
    let slow = Task { await code { _ = try await get("/slow") } }
    try await Task.sleep(nanoseconds: 300_000_000)
    let t1 = Date()
    slow.cancel()
    let gone = await slow.value
    check(gone == .cancelled && Date().timeIntervalSince(t1) < 1, "a cancelled request ends at once")

    // A download that drops goes on where it stopped.
    let loader = Judge(), downloads = URLSession(configuration: .ephemeral, delegate: loader, delegateQueue: nil)
    let address = URL(string: base + "/blob?\(UUID().uuidString)")!
    let one = await withCheckedContinuation {
        loader.ended = $0; downloads.downloadTask(with: address).resume()
    }
    let mark = (one as? URLError)?.downloadTaskResumeData
    check(one != nil && mark != nil && loader.saved == nil, "a dropped download can go on")
    if let mark {
        let two = await withCheckedContinuation {
            loader.ended = $0; downloads.downloadTask(withResumeData: mark).resume()
        }
        check(two == nil && loader.saved == Data((0..<3_000_000).map { UInt8($0 * 7 % 251) }) && loader.last == 3_000_000, "and is whole at the end")
    }

    // WebSockets.
    let socket = base.replacingOccurrences(of: "http", with: "ws")
    let ear = Judge(), sockets = URLSession(configuration: .ephemeral, delegate: ear, delegateQueue: nil)
    func receive(_ t: URLSessionWebSocketTask) async -> String? {
        await withCheckedContinuation { c in t.receive { if case .success(.string(let s)) = $0 { c.resume(returning: s) } else { c.resume(returning: nil) } } }
    }
    let ws = sockets.webSocketTask(with: URL(string: socket + "/socket")!)
    ws.resume()
    let words = (0..<50).map { "\($0) déjà 你好 " + String(repeating: "x", count: $0 * 1500) }
    for w in words { ws.send(.string(w)) { _ in } }  // before it is even open
    var back: [String?] = []
    for _ in words { back.append(await receive(ws)) }
    check(back == words, "50 messages come back whole and in order")
    ws.send(.string("close")) { _ in }
    check(await receive(ws) == nil && ear.closed == 1008, "the server's close code is heard: \(ear.closed)")
    let lost = sockets.webSocketTask(with: URL(string: socket + "/socket")!)
    lost.resume()
    lost.send(.string("vanish")) { _ in }
    check(await receive(lost) == nil, "a lost socket ends")
    let refused = sockets.webSocketTask(with: URL(string: socket + "/refused")!)
    refused.resume()
    let none = await receive(refused)
    check(none == nil && (refused.response as? HTTPURLResponse)?.statusCode == 401, "a refused socket says why")

    // The real internet.
    let real = Judge(), web = URLSession(configuration: .ephemeral, delegate: real, delegateQueue: nil)
    let page = try await web.data(for: URLRequest(url: URL(string: "https://example.com/")!))
    check((page.1 as? HTTPURLResponse)?.statusCode == 200 && real.metrics?.networkProtocolName == "h2", "https, with HTTP/2")
    for bad in ["expired", "wrong.host", "self-signed", "untrusted-root"] {
        check(
            await code { _ = try await session.data(from: URL(string: "https://\(bad).badssl.com/")!) } == .secureConnectionFailed, "\(bad) certificate refused"
        )
    }
}
