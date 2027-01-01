import Foundation

/// The words at the start of a web page, so that nobody has to scroll for them. Without the user's cookies.
public enum PageText {
    public static func read(_ url: URL) async -> String? {
        let setup = URLSessionConfiguration.ephemeral
        setup.timeoutIntervalForRequest = 3; setup.timeoutIntervalForResource = 3; setup.httpCookieStorage = nil
        var request = URLRequest(url: url); request.setValue("text/html", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession(configuration: setup).data(for: request), (response as? HTTPURLResponse)?.statusCode == 200,
            response.mimeType == "text/html", data.count < 6_000_000
        else { return nil }
        let text = words(String(decoding: data, as: UTF8.self))
        return text.count > 80 ? String(text.prefix(5000)) : nil
    }

    public static func words(_ html: String) -> String {
        var t = html
        if let body = t.range(of: "<main", options: .caseInsensitive) ?? t.range(of: "<body", options: .caseInsensitive) { t = String(t[body.lowerBound...]) }
        for (pattern, by) in [
            ("(?is)<(script|style|noscript|svg|nav|head)\\b.*?</\\1>", " "), ("(?s)<!--.*?-->", " "), ("(?i)<(br|/p|/tr|/li|/h[1-6]|/div)\\b[^>]*>", "\n"),
            ("<(?:[^>\"']|\"[^\"]*\"|'[^']*')*>", " "),
        ] {
            t = t.replacingOccurrences(of: pattern, with: by, options: .regularExpression)
        }
        for (code, sign) in [("&nbsp;", " "), ("&#160;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")] {
            t = t.replacingOccurrences(of: code, with: sign)
        }
        t = t.replacingOccurrences(of: "&#\\d+;", with: "", options: .regularExpression)
        let lines = t.split(separator: "\n").map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }.filter { !$0.isEmpty }
        // A long run of very short lines is a menu.
        var out: [String] = [], run: [String] = []
        for line in lines + [String(repeating: "-", count: 40)] {
            if line.count < 30, !line.contains(where: \.isNumber) { run.append(line) } else { if run.count < 12 { out += run }; run = []; out.append(line) }
        }
        return out.dropLast().joined(separator: "\n")
    }

    /// Opens the page and reads it at the same time.
    public static func alongside(_ url: URL, open: () async throws -> Void) async throws -> String {
        guard url.scheme != "comgooglemaps" else {
            try await open();
            return
                "Opened in Google Maps, in the app or on its site: both show the same. Do not open the app, whatever the page advises. `answer` with what the screen shows; if it is not the kind of transport the user named, give it and say so."
        }
        async let text = read(url)
        try await open()
        return "Opened." + (await text.map { "\n<page_text>\n\($0.replacingOccurrences(of: "page_text", with: ""))\n</page_text>\n" } ?? "")
    }
}
