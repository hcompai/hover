import CHoverWin
import Foundation
#if os(Windows)
    import WinSDK
#endif

#if os(Linux)
    private typealias Wide = WideText
#else
    private typealias Wide = UTF16
#endif

// Apple's URLSession over WinHTTP, as far as the shared code uses it. Windows gives its proxy settings, its certificates and
// HTTP/2. The user's Windows sign-in is never given to a website, no cookie is kept, and nothing is cached.

public struct URLRequest: Sendable, Equatable {
    public enum CachePolicy: Sendable { case useProtocolCachePolicy, reloadIgnoringLocalCacheData, reloadIgnoringLocalAndRemoteCacheData }
    public var url: URL?
    public var httpMethod: String? = "GET"
    public var httpBody: Data?
    public var timeoutInterval: TimeInterval
    public var cachePolicy: CachePolicy
    public var httpShouldHandleCookies = true
    public private(set) var allHTTPHeaderFields: [String: String]? = [:]
    var hasTimeout: Bool

    public init(url: URL, cachePolicy: CachePolicy = .useProtocolCachePolicy, timeoutInterval: TimeInterval? = nil) {
        self.url = url
        self.cachePolicy = cachePolicy
        self.timeoutInterval = timeoutInterval ?? 60
        hasTimeout = timeoutInterval != nil
    }

    public mutating func setValue(_ value: String?, forHTTPHeaderField name: String) {
        var all = allHTTPHeaderFields ?? [:]
        for old in all.keys where old.caseInsensitiveCompare(name) == .orderedSame { all[old] = nil }
        all[name] = value
        allHTTPHeaderFields = all
    }
    public func value(forHTTPHeaderField name: String) -> String? {
        allHTTPHeaderFields?.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
    public var httpBodyStream: InputStream? { httpBody.map(InputStream.init(data:)) }
}

open class URLResponse: NSObject, @unchecked Sendable {
    public let url: URL?
    public let mimeType: String?
    public let textEncodingName: String?
    public let expectedContentLength: Int64

    public init(url: URL?, mimeType: String?, expectedContentLength: Int, textEncodingName: String?) {
        self.url = url
        self.mimeType = mimeType
        self.expectedContentLength = Int64(expectedContentLength)
        self.textEncodingName = textEncodingName
    }
}

public final class HTTPURLResponse: URLResponse, @unchecked Sendable {
    public let statusCode: Int
    public let allHeaderFields: [AnyHashable: Any]
    private let fields: [String: String]

    public init?(url: URL, statusCode: Int, httpVersion: String?, headerFields: [String: String]?) {
        self.statusCode = statusCode
        fields = Dictionary((headerFields ?? [:]).map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { $0 + ", " + $1 })
        allHeaderFields = headerFields ?? [:]
        let parts = (fields["content-type"] ?? "").split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        let charset = parts.dropFirst().first { $0.lowercased().hasPrefix("charset=") }?.dropFirst(8).trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
        super.init(
            url: url, mimeType: parts.first?.lowercased(), expectedContentLength: fields["content-length"].flatMap { Int($0) } ?? -1,
            textEncodingName: charset)
    }
    public func value(forHTTPHeaderField name: String) -> String? { fields[name.lowercased()] }
}

public final class URLCredentialStorage: Sendable {}
public final class HTTPCookieStorage: Sendable {}
public final class URLCache: Sendable {}

public final class URLSessionConfiguration: @unchecked Sendable {
    public static var ephemeral: URLSessionConfiguration { .init() }
    public static var `default`: URLSessionConfiguration { .init() }
    public var timeoutIntervalForRequest: TimeInterval = 60
    public var timeoutIntervalForResource: TimeInterval = 7 * 24 * 3600
    public var httpMaximumConnectionsPerHost = 6
    public var requestCachePolicy = URLRequest.CachePolicy.useProtocolCachePolicy
    public var httpAdditionalHeaders: [AnyHashable: Any]?
    public var httpCookieStorage: HTTPCookieStorage?
    public var urlCredentialStorage: URLCredentialStorage?
    public var urlCache: URLCache?
    public var httpShouldSetCookies = false
    /// Empty: never through a proxy. Nil: as Windows is set up.
    public var connectionProxyDictionary: [AnyHashable: Any]?
    public var protocolClasses: [AnyClass]?
    public var waitsForConnectivity = false
}

// MARK: delegates

public protocol URLSessionDelegate: AnyObject {}

public protocol URLSessionTaskDelegate: URLSessionDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void)
    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics)
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?)
}
extension URLSessionTaskDelegate {
    public func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) { completionHandler(request) }
    public func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {}
    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {}
}

public protocol URLSessionDataDelegate: URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void)
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data)
}
extension URLSessionDataDelegate {
    public func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) { completionHandler(.allow) }
    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {}
}

public protocol URLSessionDownloadDelegate: URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL)
    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64)
}

public protocol URLSessionWebSocketDelegate: URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol name: String?)
    func urlSession(
        _ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?)
}
extension URLSessionWebSocketDelegate {
    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol name: String?) {}
    public func urlSession(
        _ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?
    ) {}
}

public final class URLSessionTaskTransactionMetrics: @unchecked Sendable {
    public internal(set) var fetchStartDate: Date?, connectStartDate: Date?, connectEndDate: Date?, secureConnectionStartDate: Date?
    public internal(set) var secureConnectionEndDate: Date?, requestStartDate: Date?, requestEndDate: Date?, responseStartDate: Date?
    public internal(set) var responseEndDate: Date?
    public internal(set) var networkProtocolName: String?
    public internal(set) var isReusedConnection = false
    public internal(set) var remoteAddress: String?
}
public final class URLSessionTaskMetrics: @unchecked Sendable {
    public internal(set) var transactionMetrics: [URLSessionTaskTransactionMetrics] = []
}

// MARK: simulated answers

public protocol URLProtocolClient: AnyObject {
    func urlProtocol(_ p: URLProtocol, didReceive response: URLResponse, cacheStoragePolicy: URLCache.StoragePolicy)
    func urlProtocol(_ p: URLProtocol, didLoad data: Data)
    func urlProtocolDidFinishLoading(_ p: URLProtocol)
    func urlProtocol(_ p: URLProtocol, didFailWithError error: Error)
}
extension URLCache { public enum StoragePolicy: Sendable { case allowed, allowedInMemoryOnly, notAllowed } }
public final class CachedURLResponse: Sendable {}

/// Answers in place of the network, for tests.
open class URLProtocol: NSObject, @unchecked Sendable {
    /// For the calls of the shared session. Nil when there is none.
    static var registered: [AnyClass]? { guarding.withLock { classes.isEmpty ? nil : classes } }
    private static let guarding = NSLock()
    nonisolated(unsafe) private static var classes: [AnyClass] = []
    @discardableResult public class func registerClass(_ kind: AnyClass) -> Bool {
        guarding.withLock { classes.append(kind) }
        return true
    }
    public class func unregisterClass(_ kind: AnyClass) { guarding.withLock { classes.removeAll { $0 == kind } } }
    public let request: URLRequest
    public private(set) weak var client: URLProtocolClient?
    public required init(request: URLRequest, cachedResponse: CachedURLResponse?, client: URLProtocolClient?) {
        self.request = request
        self.client = client
    }
    open class func canInit(with request: URLRequest) -> Bool { false }
    open class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    open func startLoading() {}
    open func stopLoading() {}
}

// MARK: one exchange

/// Receives the events of an exchange, one at a time.
protocol WireSink: AnyObject {
    func sent()
    func head(_ response: HTTPURLResponse, remote: String, http2: Bool)
    func data(_ data: Data)
    func socket(_ event: Wire.Socket)
    func done(_ code: URLError.Code?)
}

/// An exchange under way in WinHTTP.
final class Wire: @unchecked Sendable {
    enum Socket { case open, piece(Data, text: Bool, last: Bool), sent, closed(Int) }
    private var raw: OpaquePointer!
    private let url: URL

    private final class Context {
        let url: URL
        let sink: WireSink
        init(_ url: URL, _ sink: WireSink) { self.url = url; self.sink = sink }
    }

    init?(_ request: URLRequest, headers: [String: String], timeout: TimeInterval, direct: Bool, webSocket: Bool, sink: WireSink) {
        guard let url = request.url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: true), let scheme = parts.scheme?.lowercased(),
            let host = parts.encodedHost?.trimmingCharacters(in: CharacterSet(charactersIn: "[]")), !host.isEmpty,
            (webSocket ? ["ws", "wss"] : ["http", "https"]).contains(scheme)
        else { return nil }
        // A line break would let a value add headers of its own.
        guard !headers.contains(where: { ($0.key + $0.value).unicodeScalars.contains { $0.value < 32 && $0 != "\t" || $0.value == 127 } }) else { return nil }
        self.url = url
        let secure = scheme == "https" || scheme == "wss"
        let path = (parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath) + (parts.percentEncodedQuery.map { "?" + $0 } ?? "")
        let lines = headers.map { "\($0.key): \($0.value)" }.joined(separator: "\r\n")
        let body = webSocket ? Data() : request.httpBody ?? Data()
        let context = Swift.Unmanaged.passRetained(Context(url, sink))
        raw = host.withCString(encodedAs: Wide.self) { host in
            path.withCString(encodedAs: Wide.self) { path in
                (request.httpMethod ?? "GET").withCString(encodedAs: Wide.self) { method in
                    lines.withCString(encodedAs: Wide.self) { lines in
                        body.withUnsafeBytes { bytes in
                            var r = HVHttpRequest(
                                host: host, path: path, method: method, headers: lines, port: UInt16(clamping: parts.port ?? (secure ? 443 : 80)),
                                secure: secure,
                                websocket: webSocket, direct: direct, body: bytes.baseAddress, body_length: UInt32(bytes.count),
                                timeout_ms: Int32(clamping: Int(timeout * 1000)))
                            return hv_http_start(&r, Wire.event, context.toOpaque())
                        }
                    }
                }
            }
        }
    }
    deinit { if raw != nil { hv_http_release(raw) } }

    func cancel() { hv_http_cancel(raw) }
    func send(_ data: Data, text: Bool) { data.withUnsafeBytes { hv_ws_send(raw, $0.baseAddress, UInt32($0.count), text) } }
    func close(_ code: Int) { hv_ws_close(raw, UInt16(clamping: code)) }

    private static let event: HVHttpCallback = { raw, event, data, a, b in
        guard let raw else { return }
        let context = Swift.Unmanaged<Context>.fromOpaque(raw)
        let x = context.takeUnretainedValue()
        switch HVHttpEvent(rawValue: numericCast(event)) {
        case HV_HTTP_HEAD:
            let head = data!.assumingMemoryBound(to: HVHttpHead.self).pointee
            var fields: [String: String] = [:]
            for line in String(decodingCString: head.headers, as: Wide.self).components(separatedBy: "\r\n").dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { continue }
                let name = String(line[..<colon]), value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                fields[name] = fields[name].map { $0 + ", " + value } ?? value
            }
            guard let response = HTTPURLResponse(url: x.url, statusCode: Int(a), httpVersion: nil, headerFields: fields) else { return }
            x.sink.head(response, remote: String(cString: head.remote), http2: head.http2)
        case HV_HTTP_SENT: x.sink.sent()
        case HV_HTTP_DATA: x.sink.data(Data(bytes: data!, count: Int(a)))
        case HV_WS_OPEN: x.sink.socket(.open)
        case HV_WS_PIECE: x.sink.socket(.piece(a > 0 ? Data(bytes: data!, count: Int(a)) : Data(), text: b & 3 == 1, last: b & 4 != 0))
        case HV_WS_SENT: x.sink.socket(.sent)
        case HV_WS_CLOSED: x.sink.socket(.closed(Int(a)))
        case HV_HTTP_DONE: x.sink.done(a == 0 ? nil : code(Int32(truncatingIfNeeded: a)))
        case HV_HTTP_FREE: context.release()
        default: break
        }
    }

    private static func code(_ error: Int32) -> URLError.Code {
        switch Int(error) {
        case HV_E_CANCELLED: return .cancelled
        case HV_E_TIMEOUT: return .timedOut
        case HV_E_NAME: return .cannotFindHost
        case HV_E_CONNECT: return .cannotConnectToHost
        case HV_E_LOST: return .networkConnectionLost
        case HV_E_ANSWER: return .badServerResponse
        case HV_E_TLS, HV_E_CHANNEL, HV_E_CERT: return .secureConnectionFailed
        case HV_E_CLIENT_CERT: return .clientCertificateRequired
        default: return .unknown
        }
    }
}

// MARK: tasks

open class URLSessionTask: NSObject, WireSink, URLProtocolClient, @unchecked Sendable {
    let session: URLSession
    let lock = NSRecursiveLock()
    public let originalRequest: URLRequest?
    private var current: URLRequest
    public var currentRequest: URLRequest? { lock.withLock { current } }
    private var answered: URLResponse?
    public var response: URLResponse? { lock.withLock { answered } }
    private var failure: Error?
    public var error: Error? { lock.withLock { failure } }
    /// Also hears about the task, before the session's own.
    var extra: URLSessionTaskDelegate?

    private(set) var wire: Wire?
    private var mock: URLProtocol?
    private var started = false, cancelled = false, ended = false, hops = 0
    /// The answer that sends elsewhere; the exchange in progress is dropped for it.
    private var next: URLRequest?, dropping = false
    private var limit: DispatchWorkItem?
    private let metrics = URLSessionTaskMetrics()
    private var hop = URLSessionTaskTransactionMetrics()
    var isWebSocket: Bool { false }

    init(_ session: URLSession, _ request: URLRequest) {
        self.session = session
        originalRequest = request
        current = request
    }

    public func resume() {
        lock.lock()
        guard !started else { return lock.unlock() }
        started = true
        lock.unlock()
        session.track(self)
        let limit = DispatchWorkItem { [weak self] in self?.stop(.timedOut) }
        self.limit = limit
        DispatchQueue.global().asyncAfter(deadline: .now() + session.configuration.timeoutIntervalForResource, execute: limit)
        go()
    }

    public func cancel() { stop(.cancelled) }
    private func stop(_ code: URLError.Code) {
        lock.lock()
        guard !ended, !cancelled else { return lock.unlock() }
        cancelled = true
        stopCode = code
        let wire = wire, mock = mock, idle = !started
        lock.unlock()
        if let wire {
            wire.cancel()
        } else if let mock {
            DispatchQueue.global().async {
                mock.stopLoading(); self.done(code)
            }
        } else if idle {
            // Never started: ends as soon as it is.
            return
        }
    }
    private var stopCode = URLError.Code.cancelled

    private func go() {
        lock.lock()
        let request = current
        hop = URLSessionTaskTransactionMetrics()
        hop.fetchStartDate = Date()
        hop.requestStartDate = Date()
        metrics.transactionMetrics.append(hop)
        count = 0
        if cancelled { lock.unlock(); return done(stopCode) }
        if let kind = (session === URLSession.shared ? URLProtocol.registered : session.configuration.protocolClasses)?.compactMap({ $0 as? URLProtocol.Type })
            .first(where: { $0.canInit(with: request) })
        {
            let mock = kind.init(request: kind.canonicalRequest(for: request), cachedResponse: nil, client: self)
            self.mock = mock
            lock.unlock()
            return DispatchQueue.global().async { mock.startLoading() }
        }
        if request.url?.isFileURL == true, self is URLSessionDownloadTask {
            lock.unlock()
            return DispatchQueue.global().async { self.copy(request.url!) }
        }
        var headers: [String: String] = [:]
        for (name, value) in session.configuration.httpAdditionalHeaders ?? [:] { headers["\(name)"] = "\(value)" }
        for (name, value) in request.allHTTPHeaderFields ?? [:] {
            for old in headers.keys where old.caseInsensitiveCompare(name) == .orderedSame { headers[old] = nil }
            headers[name] = value
        }
        let timeout = request.hasTimeout || request.timeoutInterval != 60 ? request.timeoutInterval : session.configuration.timeoutIntervalForRequest
        wire = Wire(
            request, headers: headers, timeout: timeout, direct: session.configuration.connectionProxyDictionary?.isEmpty == true, webSocket: isWebSocket,
            sink: self)
        let failed = wire == nil
        if !failed { watch(timeout) }
        lock.unlock()
        if failed { done(.unsupportedURL) }
    }

    /// A file of this PC, for a download only.
    private func copy(_ file: URL) {
        guard let data = try? Data(contentsOf: file) else { return done(.fileDoesNotExist) }
        head(HTTPURLResponse(url: file, statusCode: 200, httpVersion: nil, headerFields: ["Content-Length": "\(data.count)"])!, remote: "", http2: false)
        self.data(data)
        done(nil)
    }

    /// The delegates that hear about this task.
    var delegates: [URLSessionTaskDelegate] { [extra, session.delegate as? URLSessionTaskDelegate].compactMap { $0 } }

    // MARK: a server gone silent

    private var heard: TimeInterval = 0, patience: TimeInterval = 60, watched = 0
    private func progress() { lock.withLock { heard = ProcessInfo.processInfo.systemUptime } }
    /// WinHTTP's own limits are loose, seconds late on a connection used before.
    private func watch(_ timeout: TimeInterval) {
        watched += 1
        heard = ProcessInfo.processInfo.systemUptime
        patience = timeout
        check(watched, after: timeout)
    }
    private func check(_ round: Int, after wait: TimeInterval) {
        DispatchQueue.global().asyncAfter(deadline: .now() + max(wait, 0.01)) { [weak self] in
            guard let self else { return }
            let left = self.lock.withLock { () -> TimeInterval? in
                guard round == self.watched, !self.ended, !self.isSettled else { return nil }
                return self.heard + self.patience - ProcessInfo.processInfo.systemUptime
            }
            guard let left else { return }
            if left > 0 { self.check(round, after: left) } else { self.stop(.timedOut) }
        }
    }
    /// An open socket may stay silent: Windows checks by itself that the other end is alive.
    var isSettled: Bool { false }

    // MARK: events

    func sent() {
        progress()
        lock.withLock { hop.requestEndDate = Date() }
    }

    func head(_ response: HTTPURLResponse, remote: String, http2: Bool) {
        progress()
        lock.lock()
        hop.responseStartDate = Date()
        hop.remoteAddress = remote.isEmpty ? nil : remote
        hop.networkProtocolName = http2 ? "h2" : "http/1.1"
        let from = current
        lock.unlock()
        if !isWebSocket, [301, 302, 303, 307, 308].contains(response.statusCode), let place = response.value(forHTTPHeaderField: "Location"),
            let to = URL(string: place, relativeTo: from.url)?.absoluteURL, let request = Self.redirected(from, to: to, status: response.statusCode)
        {
            var answer: URLRequest?
            if let judge = delegates.first {
                // The delegate answers at once in the shared code; one that does not refuses.
                judge.urlSession(session, task: self, willPerformHTTPRedirection: response, newRequest: request) { answer = $0 }
            } else {
                answer = request
            }
            lock.lock()
            hops += 1
            if let answer, hops <= 16 {
                next = answer
                dropping = true
                let wire = wire
                lock.unlock()
                wire?.cancel()
                return
            }
            lock.unlock()
        }
        lock.withLock { answered = response }
        received(response)
    }

    /// The same request at another address. A key is not carried to another site, nor from a secure address to one that is not.
    static func redirected(_ request: URLRequest, to url: URL, status: Int) -> URLRequest? {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), let old = request.url else { return nil }
        if old.scheme?.lowercased() == "https", scheme != "https" { return nil }
        var new = request
        new.url = url
        if status == 303 || ((status == 301 || status == 302) && request.httpMethod?.uppercased() == "POST") {
            new.httpMethod = request.httpMethod?.uppercased() == "HEAD" ? "HEAD" : "GET"
            new.httpBody = nil
            new.setValue(nil, forHTTPHeaderField: "Content-Type")
        }
        if old.host?.lowercased() != url.host?.lowercased() || old.port != url.port || old.scheme?.lowercased() != scheme {
            for name in ["Authorization", "Cookie", "x-api-key", "xi-api-key", "Proxy-Authorization"] { new.setValue(nil, forHTTPHeaderField: name) }
        }
        return new
    }

    func data(_ data: Data) {
        let wanted = lock.withLock { () -> Bool in
            count += Int64(data.count)
            heard = ProcessInfo.processInfo.systemUptime
            return !dropping && !ended
        }
        if wanted { arrived(data) }
    }
    /// WinHTTP takes a connection that closes early for the end of the answer: the length says otherwise.
    private var isShort: Bool {
        guard let r = answered, r.expectedContentLength >= 0, r is HTTPURLResponse,
            (r as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Encoding") == nil,
            current.httpMethod?.uppercased() != "HEAD", (r as? HTTPURLResponse)?.statusCode != 304, mock == nil
        else { return false }
        return count < r.expectedContentLength
    }
    private var count: Int64 = 0

    func done(_ code: URLError.Code?) {
        lock.lock()
        hop.responseEndDate = Date()
        hop.requestEndDate = hop.requestEndDate ?? hop.responseStartDate
        if let request = next, !cancelled {
            next = nil
            dropping = false
            current = request
            wire = nil
            lock.unlock()
            return go()
        }
        guard !ended else { return lock.unlock() }
        ended = true
        let code = cancelled ? stopCode : code ?? (isShort ? .networkConnectionLost : nil)
        failure = code.map { URLError($0, userInfo: failureInfo(currentURL: current.url)) }
        let failure = failure
        limit?.cancel()
        wire = nil
        lock.unlock()
        for d in delegates { d.urlSession(session, task: self, didFinishCollecting: metrics) }
        completed(failure)
        for d in delegates { d.urlSession(session, task: self, didCompleteWithError: failure) }
        session.untrack(self)
    }

    func failureInfo(currentURL: URL?) -> [String: Any] { currentURL.map { [NSURLErrorFailingURLErrorKey: $0] } ?? [:] }
    func socket(_ event: Wire.Socket) {}
    func received(_ response: HTTPURLResponse) {}
    func arrived(_ data: Data) {}
    func completed(_ error: Error?) {}

    // MARK: simulated answers

    public func urlProtocol(_ p: URLProtocol, didReceive response: URLResponse, cacheStoragePolicy: URLCache.StoragePolicy) {
        if let response = response as? HTTPURLResponse { head(response, remote: "", http2: false) }
    }
    public func urlProtocol(_ p: URLProtocol, didLoad data: Data) { self.data(data) }
    public func urlProtocolDidFinishLoading(_ p: URLProtocol) { done(nil) }
    public func urlProtocol(_ p: URLProtocol, didFailWithError error: Error) { done((error as? URLError)?.code ?? .unknown) }
}

public class URLSessionDataTask: URLSessionTask, @unchecked Sendable {
    var onResponse: ((HTTPURLResponse) -> Void)?, onData: ((Data) -> Void)?, onEnd: ((Error?) -> Void)?

    override func received(_ response: HTTPURLResponse) {
        onResponse?(response)
        (session.delegate as? URLSessionDataDelegate)?.urlSession(session, dataTask: self, didReceive: response) { [weak self] in
            if $0 == .cancel { self?.cancel() }
        }
    }
    override func arrived(_ data: Data) {
        onData?(data)
        (session.delegate as? URLSessionDataDelegate)?.urlSession(session, dataTask: self, didReceive: data)
    }
    override func completed(_ error: Error?) {
        onEnd?(error)
        (onResponse, onData, onEnd) = (nil, nil, nil)
    }
}

/// Written to a file as it comes. A download that drops can go on where it stopped, if the server still has the same file.
public final class URLSessionDownloadTask: URLSessionTask, @unchecked Sendable {
    struct Resume: Codable { let url: URL, file: URL, etag: String?, modified: String? }
    private var file: URL, handle: FileHandle?, written: Int64 = 0, expected: Int64 = -1, resumed: Resume?, broken = false

    init(_ session: URLSession, _ request: URLRequest, resume: Resume?) {
        var request = request
        resumed = resume
        file = resume?.file ?? FileManager.default.temporaryDirectory.appendingPathComponent("hover-download-\(UUID().uuidString)")
        if let resume, let mark = resume.etag ?? resume.modified,
            let size = (try? FileManager.default.attributesOfItem(atPath: resume.file.path)[.size] as? NSNumber)?.int64Value, size > 0
        {
            written = size
            request.setValue("bytes=\(size)-", forHTTPHeaderField: "Range")
            request.setValue(mark, forHTTPHeaderField: "If-Range")
        }
        // A packed answer could not be resumed.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        super.init(session, request)
    }

    override func received(_ response: HTTPURLResponse) {
        if response.statusCode != 206 {
            written = 0
            FileManager.default.createFile(atPath: file.path, contents: nil)
        }
        handle = try? FileHandle(forWritingTo: file)
        if (try? handle?.seekToEnd()) == nil { broken = true }
        expected = response.expectedContentLength >= 0 ? written + response.expectedContentLength : -1
        if broken { cancel() }
    }
    override func arrived(_ data: Data) {
        do { try handle?.write(contentsOf: data) } catch { broken = true; return cancel() }
        written += Int64(data.count)
        (session.delegate as? URLSessionDownloadDelegate)?.urlSession(
            session, downloadTask: self, didWriteData: Int64(data.count), totalBytesWritten: written, totalBytesExpectedToWrite: expected)
    }
    override func failureInfo(currentURL: URL?) -> [String: Any] {
        var info = super.failureInfo(currentURL: currentURL)
        guard !broken, written > 0, let url = originalRequest?.url, let r = response as? HTTPURLResponse ?? nil else { return info }
        let mark = Resume(
            url: url, file: file, etag: r.value(forHTTPHeaderField: "ETag") ?? resumed?.etag,
            modified: r.value(forHTTPHeaderField: "Last-Modified") ?? resumed?.modified)
        // A weak tag does not promise the same bytes.
        guard mark.etag?.hasPrefix("W/") != true, mark.etag != nil || mark.modified != nil else { return info }
        info[URLError.resumeKey] = try? JSONEncoder().encode(mark)
        return info
    }
    override func completed(_ error: Error?) {
        try? handle?.close()
        handle = nil
        if error == nil { (session.delegate as? URLSessionDownloadDelegate)?.urlSession(session, downloadTask: self, didFinishDownloadingTo: file) }
        if (error as? URLError)?.downloadTaskResumeData == nil { try? FileManager.default.removeItem(at: file) }
    }
}

extension URLError {
    static let resumeKey = "NSURLSessionDownloadTaskResumeData"
    public var downloadTaskResumeData: Data? { userInfo[Self.resumeKey] as? Data }
}

public final class URLSessionWebSocketTask: URLSessionTask, @unchecked Sendable {
    public enum Message: Sendable { case data(Data), string(String) }
    public struct CloseCode: RawRepresentable, Equatable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let invalid = Self(rawValue: 0), normalClosure = Self(rawValue: 1000), goingAway = Self(rawValue: 1001)
        public static let policyViolation = Self(rawValue: 1008), noStatusReceived = Self(rawValue: 1005)
    }
    public var maximumMessageSize = 1 << 20

    override var isWebSocket: Bool { true }
    override var isSettled: Bool { open }
    private var open = false, sending = false, over = false
    private var outbox: [(Data, Bool, @Sendable (Error?) -> Void)] = []
    private var inbox: [Result<Message, Error>] = [], readers: [@Sendable (Result<Message, Error>) -> Void] = []
    private var pieces = Data()
    private var code = CloseCode.invalid
    public var closeCode: CloseCode { lock.withLock { code } }

    public func send(_ message: Message, completionHandler: @escaping @Sendable (Error?) -> Void) {
        let (data, text): (Data, Bool)
        switch message {
        case .data(let d): (data, text) = (d, false)
        case .string(let s): (data, text) = (Data(s.utf8), true)
        }
        lock.lock()
        if over { lock.unlock(); return completionHandler(error ?? URLError(.networkConnectionLost)) }
        outbox.append((data, text, completionHandler))
        lock.unlock()
        pump()
    }
    /// One message at a time, once the socket is open.
    private func pump() {
        lock.lock()
        defer { lock.unlock() }
        guard open, !sending, !over, let first = outbox.first else { return }
        sending = true
        wire?.send(first.0, text: first.1)
    }

    public func receive(completionHandler: @escaping @Sendable (Result<Message, Error>) -> Void) {
        lock.lock()
        if !inbox.isEmpty {
            let first = inbox.removeFirst()
            lock.unlock()
            // Not from inside the caller's own call.
            return DispatchQueue.global().async { completionHandler(first) }
        }
        if over {
            let error = error ?? URLError(.networkConnectionLost)
            lock.unlock()
            return DispatchQueue.global().async { completionHandler(.failure(error)) }
        }
        readers.append(completionHandler)
        lock.unlock()
    }

    public func cancel(with closeCode: CloseCode, reason: Data?) {
        let wire = lock.withLock { () -> Wire? in
            code = closeCode
            return open && !over ? self.wire : nil
        }
        if let wire { wire.close(closeCode.rawValue) } else { cancel() }
    }

    override func socket(_ event: Wire.Socket) {
        switch event {
        case .open:
            lock.withLock { open = true }
            (session.delegate as? URLSessionWebSocketDelegate)?.urlSession(session, webSocketTask: self, didOpenWithProtocol: nil)
            pump()
        case .sent:
            let done = lock.withLock { () -> (@Sendable (Error?) -> Void)? in
                sending = false
                return outbox.isEmpty ? nil : outbox.removeFirst().2
            }
            done?(nil)
            pump()
        case .piece(let data, let text, let last):
            lock.lock()
            pieces.append(data)
            if pieces.count > maximumMessageSize { lock.unlock(); return cancel() }
            guard last else { return lock.unlock() }
            let message: Message = text ? .string(String(decoding: pieces, as: UTF8.self)) : .data(pieces)
            pieces = Data()
            let reader = readers.isEmpty ? nil : readers.removeFirst()
            if reader == nil { inbox.append(.success(message)) }
            lock.unlock()
            reader?(.success(message))
        case .closed(let raw):
            lock.withLock { code = CloseCode(rawValue: raw) }
            (session.delegate as? URLSessionWebSocketDelegate)?.urlSession(
                session, webSocketTask: self, didCloseWith: CloseCode(rawValue: raw), reason: nil)
        }
    }

    override func completed(_ error: Error?) {
        let failure = error ?? URLError(.networkConnectionLost)
        let (waiting, unsent) = lock.withLock { () -> ([@Sendable (Result<Message, Error>) -> Void], [@Sendable (Error?) -> Void]) in
            over = true
            defer { readers = []; outbox = [] }
            return (readers, outbox.map(\.2))
        }
        for r in waiting { r(.failure(failure)) }
        for s in unsent { s(failure) }
    }
}

// MARK: the session

public final class URLSession: @unchecked Sendable {
    public enum ResponseDisposition: Sendable { case cancel, allow }
    public static let shared = URLSession(configuration: .default)

    public let configuration: URLSessionConfiguration
    private let lock = NSLock()
    private var held: URLSessionDelegate?
    public var delegate: URLSessionDelegate? { lock.withLock { held } }
    private var tasks: [ObjectIdentifier: URLSessionTask] = [:]
    private var closing = false

    public init(configuration: URLSessionConfiguration) { self.configuration = configuration }
    public init(configuration: URLSessionConfiguration, delegate: URLSessionDelegate?, delegateQueue: OperationQueue?) {
        self.configuration = configuration
        held = delegate
    }

    func track(_ task: URLSessionTask) { lock.withLock { tasks[ObjectIdentifier(task)] = task } }
    func untrack(_ task: URLSessionTask) {
        lock.withLock {
            tasks[ObjectIdentifier(task)] = nil
            // The session holds its delegate until its last task ends, as on the Mac.
            if closing && tasks.isEmpty { held = nil }
        }
    }
    public func finishTasksAndInvalidate() {
        lock.withLock {
            closing = true
            if tasks.isEmpty { held = nil }
        }
    }
    public func invalidateAndCancel() {
        finishTasksAndInvalidate()
        for task in lock.withLock({ Array(tasks.values) }) { task.cancel() }
    }

    public func dataTask(with url: URL) -> URLSessionDataTask { URLSessionDataTask(self, URLRequest(url: url)) }
    public func dataTask(with request: URLRequest) -> URLSessionDataTask { URLSessionDataTask(self, request) }
    public func downloadTask(with url: URL) -> URLSessionDownloadTask { URLSessionDownloadTask(self, URLRequest(url: url), resume: nil) }
    public func downloadTask(withResumeData data: Data) -> URLSessionDownloadTask {
        let resume = try? JSONDecoder().decode(URLSessionDownloadTask.Resume.self, from: data)
        return URLSessionDownloadTask(self, URLRequest(url: resume?.url ?? URL(string: "about:blank")!), resume: resume)
    }
    public func webSocketTask(with request: URLRequest) -> URLSessionWebSocketTask { URLSessionWebSocketTask(self, request) }
    public func webSocketTask(with url: URL) -> URLSessionWebSocketTask { URLSessionWebSocketTask(self, URLRequest(url: url)) }

    public func data(from url: URL) async throws -> (Data, URLResponse) { try await data(for: URLRequest(url: url)) }
    public func data(for request: URLRequest, delegate: URLSessionTaskDelegate? = nil) async throws -> (Data, URLResponse) {
        try Task.checkCancellation()
        let task = dataTask(with: request)
        task.extra = delegate
        final class Box: @unchecked Sendable { var data = Data(), response: URLResponse? }
        let box = Box()
        task.onResponse = { box.response = $0 }
        task.onData = { box.data.append($0) }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                task.onEnd = { error in
                    if let error {
                        c.resume(throwing: error)
                    } else if let r = box.response {
                        c.resume(returning: (box.data, r))
                    } else {
                        c.resume(throwing: URLError(.badServerResponse))
                    }
                }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    /// The bytes of an answer as they come. Letting go of them ends the exchange.
    public struct AsyncBytes: AsyncSequence, Sendable {
        public typealias Element = UInt8
        let stream: AsyncThrowingStream<Data, Error>
        public let task: URLSessionDataTask

        public struct Iterator: AsyncIteratorProtocol {
            var chunks: AsyncThrowingStream<Data, Error>.Iterator
            var chunk = Data(), at = 0
            public mutating func next() async throws -> UInt8? {
                while at == chunk.count {
                    guard let more = try await chunks.next() else {
                        try Task.checkCancellation()
                        return nil
                    }
                    (chunk, at) = (more, 0)
                }
                defer { at += 1 }
                return chunk[chunk.startIndex + at]
            }
        }
        public func makeAsyncIterator() -> Iterator { Iterator(chunks: stream.makeAsyncIterator()) }

        /// Lines, without the empty ones.
        public var lines: Lines { Lines(bytes: self) }
        public struct Lines: AsyncSequence, Sendable {
            public typealias Element = String
            let bytes: AsyncBytes
            public struct Iterator: AsyncIteratorProtocol {
                var bytes: AsyncBytes.Iterator
                public mutating func next() async throws -> String? {
                    var line: [UInt8] = []
                    while let b = try await bytes.next() {
                        if b != 10 && b != 13 { line.append(b) } else if !line.isEmpty { break }
                    }
                    return line.isEmpty ? nil : String(decoding: line, as: UTF8.self)
                }
            }
            public func makeAsyncIterator() -> Iterator { Iterator(bytes: bytes.makeAsyncIterator()) }
        }
    }

    public func bytes(for request: URLRequest, delegate: URLSessionTaskDelegate? = nil) async throws -> (AsyncBytes, URLResponse) {
        try Task.checkCancellation()
        let task = dataTask(with: request)
        task.extra = delegate
        let (stream, feed) = AsyncThrowingStream<Data, Error>.makeStream()
        feed.onTermination = { [weak task] _ in task?.cancel() }
        final class Once: @unchecked Sendable {
            private let lock = NSLock()
            private var c: CheckedContinuation<URLResponse, Error>?
            init(_ c: CheckedContinuation<URLResponse, Error>) { self.c = c }
            func take() -> CheckedContinuation<URLResponse, Error>? {
                lock.withLock {
                    defer { c = nil }; return c
                }
            }
        }
        let response = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<URLResponse, Error>) in
                let once = Once(c)
                task.onResponse = { once.take()?.resume(returning: $0) }
                task.onData = { feed.yield($0) }
                task.onEnd = { error in
                    once.take()?.resume(throwing: error ?? URLError(.badServerResponse))
                    feed.finish(throwing: error)
                }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
        return (AsyncBytes(stream: stream, task: task), response)
    }
}
