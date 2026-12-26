import Foundation
@testable import DiveKit

/// A recorded task can be asked again: its requests are whole, its pictures are written once, and it is erased in time.
func recordingChecks() async {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent("hover-recordings-\(ProcessInfo.processInfo.processIdentifier)")
    setenv("HOVER_LOG_ROOT", root.path, 1)
    defer { try? files.removeItem(at: root); unsetenv("HOVER_LOG_ROOT") }
    let now = Data("screen now".utf8), before = Data("screen before".utf8)
    let messages: [Message] = [.system("prompt, this Mac"), Agent.observation(before, context: ""), Agent.observation(now, context: "Safari")]
    let body = HoloClient(apiKey: "secret").body(messages: messages, tools: HoloTools.schemas, options: .init())

    let quiet = TaskLog(task: "a", level: .metrics), log = TaskLog(task: "b", level: .debug)
    for each in [quiet, log] {
        each.frame(1, now)
        each.request(1, body, asked: "open the page", prompt: 6)
        each.request(2, body, asked: "open the page", prompt: 6)
    }
    let last = log.folder.appendingPathComponent("request-2.json")
    for _ in 0..<100 where !files.fileExists(atPath: last.path) { try? await Task.sleep(nanoseconds: 20_000_000) }

    let names = { (log: TaskLog) in Set((try? files.contentsOfDirectory(atPath: log.folder.path)) ?? []) }
    check(names(quiet) == ["log.jsonl"], "the default log holds no request and no picture: \(names(quiet))")
    check(
        names(log) == ["log.jsonl", "step-1.jpg", "picture-2.jpg", "request-1.json", "request-2.json"], "each picture is written once: \(names(log))")
    let text = (try? String(contentsOf: last, encoding: .utf8)) ?? ""
    check(!text.contains("secret") && !text.contains("base64"), "no key and no picture in the request")
    func same(_ a: [String: Any], _ b: [String: Any]) -> Bool {
        let (a, b) = (
            try? JSONSerialization.data(withJSONObject: a, options: .sortedKeys), try? JSONSerialization.data(withJSONObject: b, options: .sortedKeys)
        )
        return a != nil && a == b
    }
    let recorded = try? RecordedRequest(last)
    check(
        recorded.map { same($0.body, body) } == true && recorded?.asked == "open the page",
        "the request is read back as it was sent")
    let current = recorded?.current(prompt: "new prompt").body["messages"] as? [[String: Any]]
    check(
        current?.first?["content"] as? String == localWords("new prompt, this Mac"), "today's prompt replaces the recorded one and keeps what is about this Mac"
    )

    TaskLog.eraseOldRecordings(in: root, now: Date().addingTimeInterval(2 * 86_400))
    check(!names(log).isEmpty, "a recording is kept for 3 days")
    TaskLog.eraseOldRecordings(in: root, now: Date().addingTimeInterval(4 * 86_400))
    check(names(log).isEmpty && !names(quiet).isEmpty, "then it is erased, and the default log stays")
}
