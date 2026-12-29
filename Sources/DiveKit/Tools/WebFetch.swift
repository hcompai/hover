import Darwin
import Foundation

/// fetch_url: the text of a public web page or API, without opening it. Only GET, without the user's cookies or sessions. The address
/// itself can carry something read on the screen, so a site the user did not name is asked about first.
enum WebFetch {
    static let maxBytes = 3 << 20
    static let maxText = 12_000

    struct Page: Sendable {
        let status: Int, url: String, type: String, body: String
        var isHTML: Bool { type.contains("html") }
        var text: String { isHTML ? WebFetch.text(ofHTML: body) : body }
    }

    /// The address, if it is one that can be read: http(s), a name and not a number, no user or password in it.
    static func url(_ address: String) throws -> (url: URL, host: String) {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
            let host = url.host?.lowercased(), !host.isEmpty
        else { throw InputError("fetch_url needs a full address, e.g. https://example.com/page.") }
        guard url.user == nil, url.password == nil else { throw InputError("Not read: an address with a user name or a password in it.") }
        guard url.port == nil || [80, 443].contains(url.port!) else { throw InputError("Not read: only public websites, on their usual port.") }
        return (url, site(host))
    }

    static func site(_ host: String) -> String {
        let h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }

    /// The user said the name of this site, as it is written: "example.com" names neither "example.com.evil.net" nor "notexample.com".
    static func named(_ host: String, in request: String) -> Bool {
        let name = NSRegularExpression.escapedPattern(for: site(host))
        return request.lowercased().range(of: "(?<![\\w.-])(www\\.)?" + name + "(?![\\w-]|\\.\\w)", options: .regularExpression) != nil
    }

    // MARK: public addresses only

    /// The Mac itself, the home or office network and cloud metadata are not the web.
    static func isPublic(_ ip: String) -> Bool {
        var four = in_addr(), six = in6_addr()
        if inet_pton(AF_INET, ip, &four) == 1 { return isPublic(UInt32(bigEndian: four.s_addr)) }
        guard inet_pton(AF_INET6, String(ip.split(separator: "%").first ?? ""), &six) == 1 else { return false }
        let b = withUnsafeBytes(of: &six) { Array($0) }
        if b[0..<10].allSatisfy({ $0 == 0 }), b[10] == 255, b[11] == 255 {
            return isPublic(b[12...].reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
        }
        // Global unicast only (2000::/3), without the ranges that wrap an IPv4 address (6to4, Teredo) or are documentation.
        return b[0] & 0xe0 == 0x20 && !(b[0] == 0x20 && b[1] == 0x02) && !(b[0] == 0x20 && b[1] == 0x01 && b[2] == 0 && b[3] == 0)
            && !(b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x0d && b[3] == 0xb8)
    }

    private static func isPublic(_ v: UInt32) -> Bool {
        let blocked: [(UInt32, Int)] = [
            (0x0000_0000, 8), (0x0a00_0000, 8), (0x6440_0000, 10), (0x7f00_0000, 8), (0xa9fe_0000, 16), (0xac10_0000, 12), (0xc000_0000, 24),
            (0xc000_0200, 24), (0xc0a8_0000, 16), (0xc612_0000, 15), (0xc633_6400, 24), (0xcb00_7100, 24), (0xe000_0000, 3),
        ]
        return !blocked.contains { net, bits in v >> (32 - bits) == net >> (32 - bits) }
    }

    private static func resolve(_ host: String) -> [String] {
        var hints = addrinfo(), found: UnsafeMutablePointer<addrinfo>?
        #if os(Linux)
            hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
        #else
            hints.ai_socktype = SOCK_STREAM
        #endif
        guard getaddrinfo(host, nil, &hints, &found) == 0 else { return [] }
        defer { freeaddrinfo(found) }
        var out: [String] = [], node = found
        while let n = node {
            var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(n.pointee.ai_addr, n.pointee.ai_addrlen, &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 {
                out.append(String(cString: name))
            }
            node = n.pointee.ai_next
        }
        return out
    }

    // MARK: reading

    /// Redirections are followed on the same site only, and what came from a private address is thrown away: a name can
    /// lead elsewhere between the check and the request.
    private final class Watch: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let site: String
        var body = Data(), response: HTTPURLResponse?, elsewhere: String?, remote: [String] = [], cut = false
        let done: @Sendable (Watch, Error?) -> Void
        init(site: String, done: @escaping @Sendable (Watch, Error?) -> Void) { self.site = site; self.done = done }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            guard let address = request.url?.absoluteString, let to = try? WebFetch.url(address), to.host == site else {
                elsewhere = request.url?.absoluteString ?? "another site"
                return completionHandler(nil)
            }
            completionHandler(request)
        }
        func urlSession(
            _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            self.response = response as? HTTPURLResponse
            completionHandler(.allow)
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            body.append(data)
            if body.count > WebFetch.maxBytes { cut = true; dataTask.cancel() }
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            remote = metrics.transactionMetrics.compactMap(\.remoteAddress)
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) { done(self, error) }
    }

    static func get(_ address: String) async throws -> Page {
        let (url, site) = try url(address)
        try LocalOnly.require(url)
        let host = url.host ?? ""
        let found = await Task.detached { resolve(host) }.value
        guard !found.isEmpty else { throw InputError("No website answers at \(host).") }
        guard found.allSatisfy(isPublic) else { throw InputError("Not read: \(host) is on a private network.") }
        let settings = URLSessionConfiguration.ephemeral
        settings.httpCookieStorage = nil
        settings.urlCredentialStorage = nil
        settings.httpShouldSetCookies = false
        settings.connectionProxyDictionary = [:]  // through a proxy, the address reached could not be checked
        settings.timeoutIntervalForRequest = 15
        settings.timeoutIntervalForResource = 25
        settings.httpAdditionalHeaders = ["User-Agent": "Hover", "Accept": "text/html,application/json,text/plain,*/*;q=0.5"]
        let holder = Holder()
        let watch: Watch = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                let watch = Watch(site: site) { watch, error in
                    if let error, !watch.cut {
                        c.resume(throwing: InputError("Could not read it: \(error.localizedDescription)"))
                    } else {
                        c.resume(returning: watch)
                    }
                }
                let session = URLSession(configuration: settings, delegate: watch, delegateQueue: nil)
                let task = session.dataTask(with: url)
                holder.set(task)
                task.resume()
                session.finishTasksAndInvalidate()
            }
        } onCancel: {
            holder.cancel()
        }
        if let elsewhere = watch.elsewhere {
            throw InputError("That address leads to another site: \(elsewhere.prefix(300)). Fetch it if it is the right one.")
        }
        guard !watch.remote.isEmpty, watch.remote.allSatisfy(isPublic) else { throw InputError("Not read: \(host) is on a private network.") }
        guard let response = watch.response else { throw InputError("The site gave no answer.") }
        let type = (response.mimeType ?? "").lowercased()
        guard type.hasPrefix("text/") || type.contains("json") || type.contains("xml") || type.contains("javascript") || type.isEmpty else {
            throw InputError("That is not text (\(type)).")
        }
        let encoding = response.textEncodingName.map { CFStringConvertIANACharSetNameToEncoding($0 as CFString) }
            .flatMap { $0 == kCFStringEncodingInvalidId ? nil : String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding($0)) }
        let body = encoding.flatMap { String(data: watch.body, encoding: $0) } ?? String(decoding: watch.body, as: UTF8.self)
        return Page(status: response.statusCode, url: response.url?.absoluteString ?? address, type: type, body: body)
    }

    private final class Holder: @unchecked Sendable {
        private let lock = NSLock()
        private var task: URLSessionTask?, cancelled = false
        func set(_ t: URLSessionTask) { lock.lock(); defer { lock.unlock() }; task = t; if cancelled { t.cancel() } }
        func cancel() { lock.lock(); defer { lock.unlock() }; cancelled = true; task?.cancel() }
    }

    // MARK: HTML

    /// The words of a page, a line per block. Nothing of it is run or loaded.
    static func text(ofHTML html: String) -> String {
        func swap(_ s: String, _ pattern: String, _ with: String) -> String {
            s.replacingOccurrences(of: pattern, with: with, options: [.regularExpression, .caseInsensitive])
        }
        var t = swap(html, "<!--[\\s\\S]*?-->", " ")
        t = swap(t, "<(script|style|noscript|svg|template|head)\\b[\\s\\S]*?</\\1\\s*>", " ")
        t = swap(t, "[ \\t\\r\\n]+", " ")
        t = swap(t, "</t[dh]\\s*>", "\t")
        t = swap(t, "<(br|/?(p|div|li|ul|ol|tr|table|h[1-6]|section|article|header|footer|nav|main|dt|dd|option|blockquote|pre))\\b[^>]*>", "\n")
        t = swap(t, "<[^>]+>", "")
        for (name, sign) in [
            ("nbsp", " "), ("lt", "<"), ("gt", ">"), ("quot", "\""), ("apos", "'"), ("euro", "€"), ("pound", "£"), ("hellip", "…"),
            ("ndash", "–"), ("mdash", "—"), ("rsquo", "’"), ("eacute", "é"), ("egrave", "è"), ("agrave", "à"), ("ccedil", "ç"),
        ] { t = t.replacingOccurrences(of: "&\(name);", with: sign) }
        // In one pass: a long article has thousands of them.
        let numbered = try! NSRegularExpression(pattern: "&#(x[0-9a-fA-F]{1,6}|[0-9]{1,7});"), source = t as NSString
        var plain = "", end = 0
        for match in numbered.matches(in: t, range: NSRange(location: 0, length: source.length)) {
            plain += source.substring(with: NSRange(location: end, length: match.range.location - end))
            let code = source.substring(with: match.range(at: 1))
            let n = code.hasPrefix("x") ? UInt32(code.dropFirst(), radix: 16) : UInt32(code)
            if let sign = n.flatMap(UnicodeScalar.init) { plain.unicodeScalars.append(sign) }
            end = match.range.upperBound
        }
        t = plain + source.substring(from: end)
        t = t.replacingOccurrences(of: "&amp;", with: "&")
        return t.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}
