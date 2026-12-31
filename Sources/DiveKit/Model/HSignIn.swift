import AppKit
import CryptoKit
import Foundation

/// H's desktop sign-in protocol, also used by "holo login". The portal session is temporary.
/// Only the new per-installation key goes into the existing Vault.
@MainActor public enum HSignIn {
    public enum Failure: LocalizedError {
        case listener, browser, timeout, denied, offline, exchange, organization, create, storage, cleanup

        public var errorDescription: String? {
            switch self {
            case .listener: return "Couldn’t start sign-in on this Mac. Try again."
            case .browser: return "Couldn’t open your browser. Check your default browser and try again."
            case .timeout: return "Sign-in timed out. Try again."
            case .denied: return "Sign-in wasn’t completed. Try again or use an API key in Advanced."
            case .offline: return "Couldn’t reach H. Check your connection and try again."
            case .exchange: return "H couldn’t verify this sign-in. Please try again."
            case .organization: return "Select an organization on H Platform or use an API key in Advanced."
            case .create: return "H couldn’t create a key. Check your organization’s permissions or use Advanced."
            case .storage: return "Hover couldn’t save the key on this Mac. Check your free disk space and try again."
            case .cleanup: return "Check H Platform for an unused Hover key before trying again."
            }
        }
    }

    // The portal is fixed. Never send the desktop session to a configured inference server.
    static let portal = URL(string: "https://portal.api.eu.hcompany.ai")!
    typealias Transport = (URLRequest) async throws -> (Data, Int)

    public static func connect(onReturn: @escaping () -> Void) async throws {
        try LocalOnly.require(portal)
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        try await run(
            open: { NSWorkspace.shared.open($0) },
            onReturn: onReturn,
            send: { request in
                let (data, response) = try await session.data(for: request)
                return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
            },
            store: { Vault.set("HOLO_API_KEY", $0, replaceExisting: false) })
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func challenge(_ verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func run(
        open: @escaping (URL) -> Bool, onReturn: @escaping () -> Void, send: @escaping Transport,
        store: (String) -> Bool, timeout: Duration = .seconds(180)
    ) async throws {
        let verifier = SymmetricKey(size: .bits256).withUnsafeBytes { base64URL(Data($0)) }
        let callback = try SignInCallback()
        let code = try await callback.wait(timeout: timeout) { redirect in
            var url = URLComponents(url: portal.appendingPathComponent("api/auth/authorize"), resolvingAgainstBaseURL: false)!
            url.queryItems = [
                URLQueryItem(name: "provider", value: "google"),
                URLQueryItem(name: "redirect_uri", value: redirect.absoluteString),
                URLQueryItem(name: "code_challenge", value: challenge(verifier)),
                URLQueryItem(name: "code_challenge_method", value: "S256"),
                URLQueryItem(name: "client", value: "hover"),
            ]
            return open(url.url!)
        }
        try Task.checkCancellation()
        guard let redirect = callback.redirect else { throw Failure.listener }
        onReturn()

        func request(_ path: String, token: String? = nil, body: [String: String]? = nil, failure: Failure) async throws -> Data {
            try Task.checkCancellation()
            var req = URLRequest(url: portal.appendingPathComponent("api/" + path), timeoutInterval: 20)
            HServer.identify(&req)
            req.httpShouldHandleCookies = false
            if let token { req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
            if let body {
                req.httpMethod = "POST"
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = try JSONEncoder().encode(body)
            }
            // Never surface a URL, response body, token or server error description to the UI or logs.
            let (data, status): (Data, Int)
            do { (data, status) = try await send(req) } catch {
                try Task.checkCancellation()
                throw Failure.offline
            }
            guard (200..<300).contains(status) else { throw failure }
            return data
        }

        let exchange = try await request(
            "auth/desktop/exchange",
            body: ["code": code, "code_verifier": verifier, "redirect_uri": redirect.absoluteString], failure: .exchange)
        struct Session: Decodable { let access_token: String }
        struct Organization: Decodable { let id: UUID }
        struct Account: Decodable { let org_id: UUID?; let organization: Organization? }
        struct Issued: Decodable { let id: UUID; let key: String? }
        let decoder = JSONDecoder()
        guard let token = try? decoder.decode(Session.self, from: exchange).access_token, !token.isEmpty else { throw Failure.exchange }
        let me = try await request("auth/me", token: token, failure: .organization)
        guard let account = try? decoder.decode(Account.self, from: me) else { throw Failure.organization }
        let org: UUID
        if let current = account.org_id ?? account.organization?.id {
            org = current
        } else {
            let owned = try await request("organizations/owned", token: token, failure: .organization)
            guard let list = try? decoder.decode([Organization].self, from: owned), list.count == 1 else { throw Failure.organization }
            org = list[0].id
        }

        // A unique label avoids revoking an existing key on this or another Mac.
        let keys = "organizations/\(org.uuidString.lowercased())/keys/"
        let name = "Hover - " + UUID().uuidString.prefix(8)
        // Once the POST is sent, keep its response even on cancellation so we can revoke the new key.
        try Task.checkCancellation()
        let data = try await Task { try await request(keys, token: token, body: ["name": String(name)], failure: .create) }.value
        guard let issued = try? decoder.decode(Issued.self, from: data) else { throw Failure.cleanup }
        let validKey = issued.key.flatMap { value in
            value.hasPrefix("hk-") && value.count > 3 && !value.contains(where: \.isWhitespace) ? value : nil
        }
        if !Task.isCancelled, let validKey, store(validKey) { return }

        // If this attempt lost its window or the Vault could not be written, roll back only the key we just issued.
        var revoke = URLRequest(url: portal.appendingPathComponent("api/" + keys + issued.id.uuidString.lowercased()), timeoutInterval: 10)
        HServer.identify(&revoke)
        revoke.httpMethod = "DELETE"
        revoke.httpShouldHandleCookies = false
        revoke.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let status = await Task { try? await send(revoke).1 }.value
        guard let status, (200..<300).contains(status) else { throw Failure.cleanup }
        try Task.checkCancellation()
        throw validKey == nil ? Failure.create : Failure.storage
    }
}
