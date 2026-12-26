import AppKit
import AVFAudio
import CoreVideo
import Foundation
@testable import DiveKit

// MARK: image budget, normalization, credentials
@MainActor func imageBudgetChecks() async {

    do {
        // The request body keeps the OpenAI-compatible shape of each message.
        func wire(_ m: Message) -> String {
            String(decoding: try! JSONSerialization.data(withJSONObject: m.json, options: [.sortedKeys]), as: UTF8.self)
        }
        let call = HoloClient.ToolCall(id: "c1", name: "click", arguments: #"{"x":1}"#)
        check(
            wire(.assistant("", calls: [call]))
                == #"{"content":null,"role":"assistant","tool_calls":[{"function":{"arguments":"{\"x\":1}","name":"click"},"id":"c1","type":"function"}]}"#
                && wire(.tool("c1", "OK")) == #"{"content":"OK","role":"tool","tool_call_id":"c1"}"#
                && wire(.assistant("Done")) == #"{"content":"Done","role":"assistant"}"#
                && wire(Agent.observation(Data([1]), context: "c"))
                    == #"{"content":[{"text":"<observation>\n","type":"text"},{"image_url":{"url":"data:image\/jpeg;base64,AQ=="},"type":"image_url"},{"text":"\nc\n<\/observation>","type":"text"}],"role":"user"}"#,
            "messages keep their request JSON")
        func obs() -> Message { Agent.observation(Data([1, 2, 3]), context: "c") }
        var messages: [Message] = [.system("s")] + (0..<5).map { _ in obs() }
        Agent.trimImages(&messages, keep: 3)
        let images = messages.compactMap(\.parts).map {
            $0.filter {
                if case .image = $0 { return true }
                return false
            }.count
        }
        check(images == [0, 0, 1, 1, 1], "keeps the last 3 screenshots: \(images)")
        let evicted = messages[1].parts?.contains(.text("[screenshot evicted]")) ?? false
        check(evicted, "evicted screenshot keeps a placeholder in its wrapper")
    }
    do {
        var m: [Message] = [.system("s")]
        for i in 0..<30 {
            m.append(.user("The user says: request \(i)"))
            m.append(.assistant("", calls: []))
            m.append(.tool("c", "ok"))
        }
        Agent.compact(&m, record: false)
        check(m.count <= 61 && m[0].role == .system, "history compacted to ≤ 60 + system (\(m.count))")
        check(m[1].text?.hasPrefix("The user says:") == true, "compaction cuts at the start of a request")
    }
    do {
        // "Go to 3:33" stopped for clicking the same place again and again: the next request must not copy the clicks.
        func step(_ id: String, _ name: String, _ args: String) -> [Message] {
            [
                Agent.observation(Data([1]), context: "Pointer at 359,898."),
                .assistant("", calls: [.init(id: id, name: name, arguments: args)]), .tool(id, "✓"),
            ]
        }
        let request: [Message] = [.system("s"), .user("The user says: Go to 3:33")]
        let opened = step("a", "open_app", #"{"name":"Google Chrome"}"#)
        let clicks =
            step("b", "click", #"{"element":"Video progress bar","x":359,"y":898}"#) + step("c", "move_to", #"{"x":360,"y":897}"#)
            + step("d", "click", #"{"element":"Video progress bar","x":359,"y":898}"#)
        let play = step("e", "click", #"{"element":"Play button","x":28,"y":781}"#)
        let last = Agent.observation(Data([1]), context: "Pointer at 359,898.")
        let bar = PointerAction(name: "click", args: ["x": 359, "y": 898, "element": "Video progress bar"])!
        var m = request + opened + clicks + play + [last]
        Agent.forgetRepeats(&m, after: 1, of: [bar], correction: " in the other tab")
        check(
            Array(m.dropLast()) == request + opened + play && m.last?.role == .assistant && m.last?.toolCalls.isEmpty == true,
            "the repeated steps leave the history, the others and the request stay")
        let line = m.last?.text ?? ""
        check(
            line.contains("“Video progress bar”") && line.contains("did not work") && line.contains("in the other tab") && !line.contains("359"),
            "one line says what was tried, without where")
        let next = PointerAction(name: "click", args: ["x": 359, "y": 880, "element": "Subtitles checkbox"])!
        let beside = step("b", "click", #"{"element":"Video progress bar","x":359,"y":898}"#)
        var near = request + beside + [last]
        Agent.forgetRepeats(&near, after: 1, of: [next])
        check(Array(near.dropLast()) == request + beside, "a click on the item next to the repeated one stays")
        let slider = #"{"element":"Volume slider","x1":359,"y1":898,"x2":500,"y2":898}"#
        let drag = PointerAction(name: "drag_and_drop", args: ["x1": 359, "y1": 898, "x2": 500, "y2": 898, "element": "Volume slider"])!
        let scroll = step("s", "scroll", #"{"x":359,"y":898,"direction":"down"}"#)
        var dragged = request + step("d", "drag_and_drop", slider) + scroll + [last]
        Agent.forgetRepeats(&dragged, after: 1, of: [drag])
        check(Array(dragged.dropLast()) == request + scroll, "a repeated drag leaves the history, a scroll at the same place stays")
        var same = request + opened
        Agent.forgetRepeats(&same, after: 1, of: [])
        check(same == request + opened, "nothing repeated, nothing changed")
    }
    do {
        // A real-sized frame is shrunk once it is no longer the latest.
        let big = NSImage(size: NSSize(width: 1280, height: 800), flipped: false) { r in
            for i in 0..<400 {
                NSColor(calibratedHue: CGFloat(i % 37) / 37, saturation: 0.8, brightness: 0.9, alpha: 1).setFill()
                NSRect(x: CGFloat(i * 31 % 1280), y: CGFloat(i * 17 % 800), width: 40, height: 30).fill()
            }
            return true
        }
        let jpeg = ScreenCapture.encodeJPEG(big.cgImage(forProposedRect: nil, context: nil, hints: nil)!, quality: 0.95)!
        var m: [Message] = [Agent.observation(jpeg, context: "a")]
        Agent.demoteOlder(&m)
        let url: String = {
            if case .image(let url)? = m[0].parts?[1] { return url }
            return ""
        }()
        check(jpeg.count > 45_000 && url.count < jpeg.count, "older frames are shrunk (\(jpeg.count) → \(url.count * 3 / 4) bytes)")
    }
    check(Agent.needsThinking("Reason carefully before you start") && Agent.needsThinking("Think carefully"), "explicit reasoning")
    check(!Agent.needsThinking("play chess for me") && !Agent.needsThinking("turn on dark mode"), "the domain cannot force a model mode")
    check(Agent.addressed("Holo, open Safari") == "open Safari" && Agent.addressed("Halo open my mail") == "open my mail", "wake word")
    check(Agent.addressed("OK Holo turn on dark mode") == "turn on dark mode", "ok holo")
    check(Agent.addressed("so I'm going to grab lunch") == nil && Agent.addressed("after Camille.") == nil, "room talk is ignored")
    check(
        Agent.addressed("Hover, open Safari") == "open Safari" && Agent.addressed("hey Hover open my mail") == "open my mail",
        "the app's name wakes it")
    check(Agent.addressed("hover over the menu") == nil && Agent.addressed("Hover the first link.") == nil, "hover is also a verb")
    check(
        Agent.isNewTask("hey hover open the calendar app") && Agent.isAnswerRequest("hey hover what is on my screen"),
        "the name before a request does not hide it")
    do {
        let files = FileManager.default
        let library = files.temporaryDirectory.appendingPathComponent("hover-former-name-\(ProcessInfo.processInfo.processIdentifier)")
        defer { try? files.removeItem(at: library) }
        func file(_ path: String) -> URL { library.appendingPathComponent(path) }
        func write(_ path: String) {
            try? files.createDirectory(at: file(path).deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(path.utf8).write(to: file(path))
        }
        write("Application Support/HoloPrime/AppPreferences/a.txt"); write("Logs/HoloPrime/old"); write("Logs/Hover/new")
        FormerName.moveFiles(in: library)
        check(
            files.fileExists(atPath: file("Application Support/Hover/AppPreferences/a.txt").path)
                && !files.fileExists(atPath: file("Application Support/HoloPrime").path), "files kept under the former name move once")
        check(
            files.fileExists(atPath: file("Logs/HoloPrime/old").path) && files.fileExists(atPath: file("Logs/Hover/new").path),
            "files already under the new name are never replaced")
    }
    check(Agent.addressed("Holo") == nil, "the wake word alone is not a request")
    check(Agent.normalize("Turn on dark mode, please!") == Agent.normalize("turn on dark mode please"), "normalize ignores punctuation and case")
    check(HoloTools.keyCombo("⌘+⇧+T") == "cmd+shift+t", "symbols")
    check(Agent.intentKey("Turn on dark mode") == Agent.intentKey("Turn on dark mode please"), "politeness does not change the intent")
    check(Agent.intentKey("um open Notes please") == "open notes", "fillers dropped")
    check(Agent.intentKey("turn on dark mode") != Agent.intentKey("turn on light mode"), "different requests differ")

    do {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hover-selftest-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent(".env.holo")
        try? "# comment\nexport HOLO_API_KEY=\"hk-test\"\n".write(to: file, atomically: true, encoding: .utf8)
        check(Credentials.read(file)["HOLO_API_KEY"] == "hk-test", "reads quoted, exported values")
        try? FileManager.default.removeItem(at: dir)
    }
}

@MainActor func historyRecordChecks() async {
    do {
        // With a record, dropped requests leave one line each, merged across compactions.
        func request(_ i: Int) -> [Message] {
            [
                .user("The user says: request \(i)\n(Notes: hint)"),
                .assistant("", calls: [HoloClient.ToolCall(id: "a\(i)", name: "answer", arguments: "{\"content\":\"answer \(i)\"}")]),
                .tool("a\(i)", "answered"),
            ]
        }
        var m: [Message] = [.system("s")]
        for i in 0..<30 { m += request(i) }
        m += [.user("The user says: open Notes"), .assistant("Notes is open.")]
        Agent.compact(&m, record: true)
        let first = m[1].text ?? ""
        check(
            first.hasPrefix(HistoryRecord.requestsHeader) && first.contains("- “request 0” → answer 0") && !first.contains("Notes: hint"),
            "dropped requests leave their words and answers")
        check(m[2].text?.hasPrefix("The user says:") == true && m.count <= 62, "record sits before the kept requests")
        for i in 30..<60 { m += request(i) }
        Agent.compact(&m, record: true)
        let merged = m[1].text ?? ""
        check(
            merged.components(separatedBy: HistoryRecord.requestsHeader).count == 2 && merged.contains("“request 0”")
                && merged.contains("“request 30”"), "a second compaction extends the same record")
        var plain: [Message] = [.system("s")]
        for i in 0..<30 { plain += request(i) }
        Agent.compact(&plain, record: false)
        check(plain[1].text?.hasPrefix("The user says:") == true, "no record unless asked")
    }
    do {
        // Dropped rounds leave one line per call: its words without coordinates, and its result.
        let task = "The user says: process the inbox"
        var history: [Message] = [.system("s"), .user(task)]
        for i in 1...40 {
            history.append(Agent.observation(Data(), context: "step \(i)"))
            let args = "{\"element\":\"Reject INV-\(1000 + i)\",\"x\":\(100 + i),\"y\":512}"
            history.append(.assistant("", calls: [HoloClient.ToolCall(id: "t\(i)", name: "click", arguments: args)]))
            history.append(.tool("t\(i)", "OK\nclicked Reject"))
            WorkingMemory.boundHistory(&history, after: 1, limit: 10, record: true)
            let rounds = history.filter { $0.parts != nil }.count
            check(rounds <= 10, "rounds stay bounded with a record (\(rounds))")
        }
        let note = history[2].text ?? ""
        check(note.hasPrefix(HistoryRecord.stepsHeader) && history[2].role == .user, "record right after the request")
        check(
            note.contains("- click “Reject INV-1001” · ok") && !note.contains("512"),
            "a line per call, without coordinates: \(note.split(separator: "\n").dropFirst().first ?? "")")
        check(note.components(separatedBy: HistoryRecord.stepsHeader).count == 2, "one record, extended at each drop")
        let lines = note.split(separator: "\n").count - 1
        let kept = history.filter { $0.role == .assistant }.count
        check(lines + kept == 40, "every call is either kept or recorded (\(lines) + \(kept))")
        var long: [Message] = [.system("s"), .user(task)]
        for i in 1...400 {
            long.append(Agent.observation(Data(), context: "step \(i)"))
            long.append(
                .assistant("", calls: [HoloClient.ToolCall(id: "t\(i)", name: "write", arguments: "{\"text\":\"\(String(repeating: "x", count: 80))\"}")]))
            long.append(.tool("t\(i)", "OK"))
            WorkingMemory.boundHistory(&long, after: 1, limit: 10, record: true)
        }
        let capped = long[2].text ?? ""
        check(capped.count <= 3_000 && capped.contains(HistoryRecord.omitted), "a long record drops its oldest lines and says so")
        check(
            HistoryRecord.describe("hotkey", arguments: "{\"keys\":[\"cmd\",\"c\"]}") == "hotkey cmd, c"
                && HistoryRecord.describe("wait", arguments: "") == "wait"
                && HistoryRecord.describe("write", arguments: "{\"element\":\"Search\",\"text\":\"Dune\",\"mode\":\"replace\",\"submit\":true,\"x\":3}")
                    == "write “Search” “Dune” submit",
            "a call in a few words")
        check(
            HistoryRecord.outcome("✓ click 10 20\nclicked Save") == "ok" && HistoryRecord.outcome("OK") == "ok"
                && HistoryRecord.outcome("✗ Not clicked: the screen changed") == "✗ Not clicked: the screen changed"
                && HistoryRecord.outcome("✓ click 1 2\n✗ press return") != "ok", "ok only when nothing failed")
    }
}
