import AppKit
import DiveKit
import Foundation

// hover-run: Hover's agent on the X display of $DISPLAY, for one task, as a benchmark runs it.
//
//   HOLO_BASE_URL=http://host:8000/v1 [HOLO_BASE_KEY=...] [HOVER_AX=on] \
//   hover-run --task TEXT [--model holo4-27b-hover] [--seconds 300] [--log-dir DIR] [--log-level debug|metrics|off]
//
// Every question Hover asks is answered yes, and recorded: those before an action, and up to `maxReplies` that end its answer (an order
// to confirm), as a user would type "Yes." under it. It ends when the task is done, answered or failed, or when the time is up.
// Exit code 0: completed or answered; 1: failed, or still asking; 2: timeout. The last line of stdout is a JSON summary.

let args = Array(CommandLine.arguments.dropFirst())
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: "--" + name), i + 1 < args.count else { return nil }
    return args[i + 1]
}

guard let task = option("task"), !task.isEmpty else {
    FileHandle.standardError.write(Data("usage: hover-run --task TEXT [--model ID] [--seconds N] [--log-dir DIR] [--log-level debug|metrics|off]\n".utf8))
    exit(64)
}
let seconds = option("seconds").flatMap(Double.init) ?? 300
if let folder = option("log-dir") {
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    setenv("HOVER_LOG_ROOT", URL(fileURLWithPath: folder).path, 1)
}
UserDefaults.standard.set(option("log-level") ?? "debug", forKey: "logLevel")
// Opens the display first: MacCompat's X error handler must be in place before the C helpers install theirs.
guard CGDisplayBounds(CGMainDisplayID()).width > 0 else {
    FileHandle.standardError.write(Data("hover-run: no X display (DISPLAY=\(ProcessInfo.processInfo.environment["DISPLAY"] ?? ""))\n".utf8))
    exit(69)
}

/// What a run ends with.
enum Outcome: String { case completed, answered, failed, asked, timeout }

let maxReplies = 3

@MainActor func run() async -> (outcome: Outcome, text: String, asked: [String], log: URL?) {
    let agent = Agent()
    if let model = option("model") { agent.settings.model = model }
    agent.settings.background = false
    agent.prepare()
    var asked: [String] = [], replies = 0
    // A user who says yes to everything: the benchmark's pages are its own.
    agent.asks.standIn = {
        asked.append($0.text)
        return true
    }
    let (outcome, text): (Outcome, String) = await withCheckedContinuation { done in
        var finished = false
        func end(_ outcome: Outcome, _ text: String = "") {
            guard !finished else { return }
            finished = true
            done.resume(returning: (outcome, text))
        }
        agent.onPhase = { phase in
            switch phase {
            case .completed: end(.completed)
            case .finished(let answer) where ReplyPolicy.asksBack(answer):
                asked.append(answer)
                guard replies < maxReplies else { return end(.asked, answer) }
                replies += 1
                Task { @MainActor in agent.start("Yes.", replying: true) }
            case .finished(let answer): end(.answered, answer)
            case .failed(let why): end(.failed, why)
            default: break
            }
        }
        agent.start(task)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
            guard !finished else { return }
            agent.stop(nil)
            end(.timeout)
        }
    }
    return (outcome, text, asked, agent.log?.folder)
}

/// Lines of the task log by their type: model calls and the commands that ran.
func count(_ type: String, in log: URL?) -> Int {
    guard let log, let text = try? String(contentsOf: log.appendingPathComponent("log.jsonl"), encoding: .utf8) else { return 0 }
    return text.split(separator: "\n").filter { $0.contains("\"type\":\"\(type)\"") }.count
}

let started = ProcessInfo.processInfo.systemUptime
let result = await run()
// The log is written off the main actor: a moment for its last lines.
try? await Task.sleep(nanoseconds: 500_000_000)
let summary: [String: Any] = [
    "outcome": result.outcome.rawValue, "answer": result.text, "seconds": ((ProcessInfo.processInfo.systemUptime - started) * 10).rounded() / 10,
    "actions": count("command", in: result.log), "modelCalls": count("model", in: result.log), "asked": result.asked,
    "log": result.log?.path ?? "",
]
let line = try JSONSerialization.data(withJSONObject: summary, options: [.sortedKeys])
print(String(decoding: line, as: UTF8.self))
switch result.outcome {
case .completed, .answered: exit(0)
case .failed, .asked: exit(1)
case .timeout: exit(2)
}
