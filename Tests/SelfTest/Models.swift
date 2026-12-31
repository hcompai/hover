import AppKit
import AVFAudio
import CoreVideo
import Foundation
@testable import DiveKit

@MainActor func modelPoolChecks() async {
    do {
        // The conversation's id pins it to one replica of the H Models API, and goes nowhere else.
        var h = URLRequest(url: HoloClient.hEndpoint)
        HoloClient.identify(&h, session: "c-1", onH: true)
        var other = URLRequest(url: URL(string: "https://example.invalid/v1/chat/completions")!)
        HoloClient.identify(&other, session: "c-1", onH: false)
        var none = URLRequest(url: HoloClient.hEndpoint)
        HoloClient.identify(&none, session: nil, onH: true)
        check(
            h.value(forHTTPHeaderField: "x-session-id") == "c-1" && other.value(forHTTPHeaderField: "x-session-id") == nil
                && none.value(forHTTPHeaderField: "x-session-id") == nil, "session id only to the H Models API")
        HServer.identify(&h)
        HServer.identify(&other)
        var lookalike = URLRequest(url: URL(string: "https://nothcompany.ai/v1/models")!)
        HServer.identify(&lookalike)
        check(
            h.value(forHTTPHeaderField: "X-HCompany-Client-Name") == "hover" && h.value(forHTTPHeaderField: "X-HCompany-Client-Type") == "desktop",
            "H's servers know the call comes from Hover")
        check(
            [other, lookalike].allSatisfy { $0.value(forHTTPHeaderField: "X-HCompany-Client-Name") == nil }, "no other server is told")
    }
    do {
        let main = "holo4-27b-hover", spare = "holo4-27b", fast = "holo4-35b-a3b"
        let pool = ModelPool([main, fast], limit: 1)
        check(HoloModels.hosted == [main, spare, fast], "Holo 4 only")
        check(pool.pick() == main && pool.pick(preferred: fast) == fast, "judge retains original priority")
        check(pool.pick(excluding: [fast], preferred: fast) == main, "respect exclusions on retry")
        pool.noteCall(fast)
        check(pool.pick(preferred: fast) == main, "budget fallback")
        pool.noteCall(main)
        check(pool.pick(preferred: fast) == nil, "both models exhausted")
        for id in [main, fast] { pool.markLimited(id, retryAfter: 5, message: "Rate limit reached, allowed RPM: 0") }
        check((4.0...61).contains(pool.wait()), "a key with no request left waits too")
        check(
            ModelPool.standard(primary: main, fallback: spare).status().map(\.id) == [main, spare, fast],
            "the shared 27B takes over before the 3B-active model")
        var thinking = HoloClient.Options(); thinking.thinking = true; thinking.reasoningEffort = "low"
        let efforts = [main, spare, fast].map { model -> String? in
            thinking.model = model
            return HoloClient(apiKey: "k").body(messages: [], tools: [], options: thinking)["reasoning_effort"] as? String
        }
        check(efforts == ["low", "low", nil], "the reasoning budget goes to every 27B")
    }

    do {
        let pool = ModelPool.answering(primary: HoloModels.main)
        check(pool.status().map(\.id) == ["holo4-27b-hover", "holo4-27b"], "a side answer never comes from a 3B-active model")
        check(ModelPool.answering(primary: "holo4-35b-a3b").pick() == "holo4-35b-a3b", "the model the user selected still answers first")
    }

    // Routing and migration from earlier builds.
    do {
        let old = ["holo3-1-35b-a3b", "a-model-hover-dropped"].filter { HoloModels.overrides[$0] == nil }
        check(old.allSatisfy { Preferences.configuredModel($0, ownServer: false) == nil }, "a saved model that Hover no longer offers is ignored")
        check(Preferences.configuredModel("my-model", ownServer: true) == "my-model", "any model name works on the user's own server")
        check(HoloModels.hosted.allSatisfy { Preferences.configuredModel($0, ownServer: false) == $0 }, "Holo 4 models can be saved")
        let h = HoloModels.profile(HoloModels.main)
        check(!["127.0.0.1", "localhost"].contains(h.baseURL.host ?? ""), "H models never go to a local server")
    }

    // The TCP warm-up: half a megabyte for a model no server has, so it is turned down without GPU time.
    let ramp = (try? JSONSerialization.jsonObject(with: HoloClient.rampBody)) as? [String: Any]
    check(
        HoloClient.rampBody.count >= 512 * 1024 && ramp?["model"] as? String == "hover-warmup" && ramp?["max_tokens"] as? Int == 1,
        "the warm-up is 512 KB for an unknown model, one token")
}
