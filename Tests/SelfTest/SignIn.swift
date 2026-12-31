import Foundation
@testable import DiveKit

/// The browser only connects to loopback. Portal and Vault operations are fakes.
@MainActor func signInChecks() async {
    // RFC 7636 Appendix B.
    check(
        HSignIn.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM",
        "desktop OAuth uses S256 without padding")
    let target = URL(string: "http://127.0.0.1:49153/callback/random")!
    func parse(_ path: String, host: String = "127.0.0.1:49153") -> Result<String, Error>? {
        SignInCallback.parse(Data("GET \(path) HTTP/1.1\r\nHost: \(host)\r\n\r\n".utf8), redirect: target)
    }
    check(parse("/callback/random?code=x", host: "other.example") == nil, "check the loopback host")
    check(parse("/callback/old?code=x") == nil && parse("/favicon.ico") == nil, "unrelated requests cannot consume a login")
    check(parse("/callback/random?code=a&code=b") == nil && parse("/callback/random?code=a&error=b") == nil, "reject ambiguous callbacks")
    check((try? parse("/callback/random?code=one%2Btwo")?.get()) == "one+two", "decode the one-time code exactly once")
    let org = UUID().uuidString.lowercased()
    let id = UUID().uuidString.lowercased()
    let keys = "api/organizations/\(org)/keys/"
    var challenges = Set<String>()
    enum Scenario: CaseIterable { case success, owned, noOrg, ambiguous, expired, refused, storage, cancel, denied, malformed, cleanup }
    for scenario in Scenario.allCases {
        var requests: [String] = []
        var challenge = "", redirect = ""
        var stored = false, returned = false
        let browser = URLSession(configuration: .ephemeral)
        defer { browser.invalidateAndCancel() }
        var attempt: Task<Void, Error>?
        attempt = Task {
            try await HSignIn.run(
                open: { url in
                    let query = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
                    func field(_ name: String) -> String? { query.first { $0.name == name }?.value }
                    check(url.scheme == "https" && url.host == "portal.api.eu.hcompany.ai" && url.path == "/api/auth/authorize", "use the H portal")
                    check(field("provider") == "google" && field("code_challenge_method") == "S256" && field("code_verifier") == nil, "send only the challenge")
                    check(field("client") == "hover", "the portal knows which app signs in")
                    challenge = field("code_challenge") ?? ""
                    check(challenge.count == 43 && challenges.insert(challenge).inserted, "new PKCE challenge on every attempt")
                    redirect = field("redirect_uri") ?? ""
                    guard let callback = URL(string: redirect), callback.host == "127.0.0.1", callback.port != nil else { return false }
                    Task {
                        let query = scenario == .denied ? URLQueryItem(name: "error", value: "refused") : URLQueryItem(name: "code", value: "one-time")
                        _ = try? await browser.data(from: callback.appending(queryItems: [query]))
                    }
                    return true
                },
                onReturn: { returned = true },
                send: { request in
                    let url = request.url!
                    let method = request.httpMethod!
                    let auth = request.value(forHTTPHeaderField: "Authorization")
                    let body = try? JSONDecoder().decode([String: String].self, from: request.httpBody ?? Data())
                    let path = String(url.absoluteString.dropFirst(HSignIn.portal.absoluteString.count + 1))
                    check(request.value(forHTTPHeaderField: "X-HCompany-Client-Name") == "hover", "every portal request names Hover")
                    requests.append(method + " " + path)
                    check(url.host == HSignIn.portal.host && url.query == nil && !request.httpShouldHandleCookies, "no credentials in query or cookies")
                    if path == "api/auth/desktop/exchange" {
                        check(method == "POST" && auth == nil && body?["code"] == "one-time" && body?["redirect_uri"] == redirect, "redeem this exact callback")
                        check(HSignIn.challenge(body?["code_verifier"] ?? "") == challenge, "exchange matches this attempt")
                        if scenario == .expired { return (Data("sensitive server error".utf8), 401) }
                        return (Data(#"{"access_token":"temporary"}"#.utf8), 200)
                    }
                    check(auth == "Bearer temporary", "only send the short-lived token to the portal")
                    switch method + " " + path {
                    case "GET api/auth/me":
                        if [.owned, .noOrg, .ambiguous].contains(scenario) { return (Data("{}".utf8), 200) }
                        return (Data(#"{"org_id":"\#(org)"}"#.utf8), 200)
                    case "GET api/organizations/owned":
                        if scenario == .ambiguous { return (Data(#"[{"id":"\#(org)"},{"id":"\#(UUID())"}]"#.utf8), 200) }
                        return (Data((scenario == .owned ? #"[{"id":"\#(org)"}]"# : "[]").utf8), 200)
                    case "POST " + keys:
                        check(body?["name"]?.hasPrefix("Hover - ") == true, "label the dedicated key")
                        if scenario == .refused { return (Data(), 403) }
                        if scenario == .cancel { attempt?.cancel() }
                        if scenario == .malformed { return (Data(#"{"id":"\#(id)"}"#.utf8), 201) }
                        return (Data(#"{"id":"\#(id)","key":"hk-test"}"#.utf8), 201)
                    case "DELETE " + keys + id:
                        check([.storage, .cancel, .cleanup, .malformed].contains(scenario), "only roll back an unclaimed key")
                        return (Data(), scenario == .cleanup ? 503 : 204)
                    default: check(false, "unexpected portal request"); return (Data(), 404)
                    }
                },
                store: { key in
                    check(key == "hk-test" && !stored, "store the issued key once")
                    stored = true
                    return scenario != .storage && scenario != .cleanup
                }, timeout: .seconds(5))
        }
        let outcome = await attempt!.result
        attempt = nil
        let created = requests.contains("POST " + keys)
        let revoked = requests.contains("DELETE " + keys + id)
        switch (scenario, outcome) {
        case (.success, .success), (.owned, .success): check(returned && stored && created && !revoked, "browser sign-in connects")
        case (.noOrg, .failure(HSignIn.Failure.organization)), (.ambiguous, .failure(HSignIn.Failure.organization)):
            check(!stored && !created, "require an unambiguous organization")
        case (.expired, .failure(HSignIn.Failure.exchange)): check(requests.count == 1 && !stored, "expired code stops before key creation")
        case (.refused, .failure(HSignIn.Failure.create)): check(!stored && !revoked, "leave existing keys untouched")
        case (.storage, .failure(HSignIn.Failure.storage)): check(stored && revoked, "roll back when the Vault refuses a write")
        case (.malformed, .failure(HSignIn.Failure.create)): check(!stored && revoked, "clean up a key missing its secret")
        case (.cleanup, .failure(HSignIn.Failure.cleanup)): check(stored && revoked, "surface a failed rollback")
        case (.cancel, .failure(is CancellationError)): check(!stored && revoked, "roll back when the window closes during creation")
        case (.denied, .failure(HSignIn.Failure.denied)): check(!returned && !stored && requests.isEmpty, "no token exchange on denial")
        default: check(false, "unexpected sign-in outcome for \(scenario)")
        }
    }
    do {
        _ = try await SignInCallback().wait(timeout: .milliseconds(50)) { _ in true }
        check(false, "browser should time out")
    } catch { check(error as? HSignIn.Failure == .timeout, "timeout closes loopback listener") }
    do {
        _ = try await SignInCallback().wait { _ in false }
        check(false, "browser open failure should stop sign-in")
    } catch { check(error as? HSignIn.Failure == .browser, "cannot open browser") }
    var pending: Task<String, Error>?
    pending = Task {
        try await SignInCallback().wait(timeout: .seconds(3)) { _ in
            pending?.cancel()
            return true
        }
    }
    if case .failure(is CancellationError) = await pending!.result {
        check(true, "closing the window cancels a pending callback")
    } else {
        check(false, "expected cancellation while waiting for the browser")
    }
}
