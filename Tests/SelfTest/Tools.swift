import AppKit
import AVFAudio
import CoreVideo
import Foundation
@testable import DiveKit

// MARK: stream parser — a tool call is emitted the moment its arguments close
@MainActor func streamParserChecks() async {

    do {
        var p = HoloStreamParser()
        func chunk(_ delta: String, finish: String? = nil) -> String {
            let f = finish.map { "\"\($0)\"" } ?? "null"
            return "data: {\"choices\":[{\"index\":0,\"delta\":\(delta),\"finish_reason\":\(f)}]}"
        }
        var events: [HoloClient.Event] = []
        events += p.feed(chunk(#"{"reasoning":"Dark is the second thumbnail."}"#))
        events += p.feed(chunk(#"{"tool_calls":[{"index":0,"id":"c1","function":{"name":"click","arguments":"{\"element\": \"Dark"}}]}"#))
        let beforeClose = events.filter { if case .toolCall = $0 { return true } else { return false } }.count
        events += p.feed(chunk(#"{"tool_calls":[{"index":0,"function":{"arguments":" thumbnail\", \"x\": 483, \"y\": 305}"}}]}"#))
        let afterClose = events.filter { if case .toolCall = $0 { return true } else { return false } }.count
        check(beforeClose == 0 && afterClose == 1, "tool call emitted exactly when its JSON closes")
        events += p.feed(
            chunk(
                #"{"tool_calls":[{"index":1,"id":"c2","function":{"name":"answer","arguments":"{\"content\":\"Dark mode is on.\"}"}}]}"#, finish: "tool_calls"))
        events += p.feed(#"data: {"choices":[],"usage":{"prompt_tokens":3095,"completion_tokens":55,"prompt_tokens_details":{"cached_tokens":2112}}}"#)
        events += p.feed("data: [DONE]")
        check(p.finished, "[DONE] ends the stream")
        events += p.finish()
        let calls = events.compactMap { if case .toolCall(let c) = $0 { return c } else { return nil } }
        check(calls.map(\.name) == ["click", "answer"], "two calls in order")
        check(calls.first?.args["x"] as? Int == 483, "arguments parsed")
        if case .done(let finish, let usage)? = events.last {
            check(finish == "tool_calls" && usage?.cached == 2112 && usage?.prompt == 3095, "finish reason and usage")
        } else {
            check(false, "done is last")
        }
        check(events.contains { if case .reasoning = $0 { return true } else { return false } }, "reasoning surfaced")

        var q = HoloStreamParser()
        _ = q.feed(chunk(#"{"tool_calls":[{"index":0,"id":"c9","function":{"name":"click","arguments":"{\"x\": 10, \"y\""}}]}"#))
        let tail = q.finish()
        check(tail.contains { if case .toolCall(let c) = $0 { return c.name == "click" } else { return false } }, "unclosed call still handed out at the end")

        func previews(_ events: [HoloClient.Event]) -> [String] {
            events.compactMap {
                if case .answerPreview(let prefix) = $0 { return prefix }; return nil
            }
        }
        check(previews(events).isEmpty, "no previews of reasoning, clicks or a trailing action report")
        var reply = HoloStreamParser()
        func feedReply(_ name: String, _ fragment: String) -> [HoloClient.Event] {
            let payload = ["tool_calls": [["index": 0, "function": ["name": name, "arguments": fragment]]] as [[String: Any]]]
            let bytes = try! JSONSerialization.data(withJSONObject: payload)
            return reply.feed(chunk(String(decoding: bytes, as: UTF8.self)))
        }
        check(feedReply("ans", #"{"content":"It’s "#).isEmpty, "wait for the answer tool name")
        check(previews(feedReply("wer", "ready")) == ["It’s ready"], "answer available before the JSON closes")
        check(feedReply("", "\\").isEmpty, "no partial JSON escape in a caption")
        check(previews(feedReply("", #"n\"Yes\" "#)) == ["It’s ready\n\"Yes\""], "decode newlines and quotes")
        check(feedReply("", #"\ud83d"#).isEmpty, "wait for the second half of a Unicode escape")
        check(previews(feedReply("", #"\ude00"#)) == ["It’s ready\n\"Yes\" 😀"], "split surrogate pair remains intact")
        let completed = feedReply("", #""}"#) + reply.finish()
        let answers = completed.compactMap {
            if case .toolCall(let c) = $0 { return c.args["content"] as? String }; return nil
        }
        check(answers == ["It’s ready\n\"Yes\" 😀"], "one complete answer, untouched by preview decoding")
        check(Agent.isAnswerRequest("Why did you lose") && Agent.isAnswerRequest("What do you think"), "questions without punctuation")
        check(Agent.isAnswerRequest("How did that happen") && Agent.isAnswerRequest("Can you explain this?"), "English questions")
        check(
            ["Résume cette page", "Combien coûte ce vol", "Quelle heure est-il", "Dis-moi qui m'a écrit", "Ouvre le mail et résume-le", "Où est mon colis"]
                .allSatisfy(Agent.isAnswerRequest), "French questions without punctuation")
        check(
            !["Ouvre Safari", "Mets le mode sombre", "Resume the video", "Resume playback", "Comment on this post"].contains(where: Agent.isAnswerRequest),
            "French orders, and English ones that look French")
        check(!Agent.isAnswerRequest("Open Safari") && !Agent.isAnswerRequest("Can you click Save?"), "ordinary actions do not request a written answer")
    }
}

// MARK: tool translation — every line must be a valid command
@MainActor func toolTranslationChecks() async {

    let cases: [(String, [String: Any], [String])] = [
        ("click", ["element": "Dark", "x": 483, "y": 305], ["click 483,305"]),
        ("double_click", ["x": 12.6, "y": 990], ["doubleclick 13,990"]),
        ("right_click", ["x": "700", "y": "20"], ["rightclick 700,20"]),
        ("click", ["x": 1400, "y": -5], ["click 1000,0"]),
        ("click", ["x": 20, "y": 30, "hold": "shift"], ["click 20,30 shift"]),
        ("double_click", ["x": 20, "y": 30, "hold": "Command+Shift"], ["doubleclick 20,30 cmd+shift"]),
        ("click", ["x": 20, "y": 30, "hold": ""], ["click 20,30"]),
        ("write", ["text": "weather Paris", "x": 500, "y": 80, "submit": true], ["click 500,80", "type weather Paris", "press return"]),
        ("write", ["text": "line1\nC:\\tmp"], ["type line1\\nC:\\\\tmp"]),
        ("hotkey", ["keys": "Command+Shift+T"], ["press cmd+shift+t"]),
        ("hotkey", ["keys": ["ctrl", "c"]], [onWindows ? "press cmd+c" : "press ctrl+c"]),
        ("hotkey", ["keys": "Enter"], ["press return"]),
        ("hotkey", ["keys": "cmd space"], ["press cmd+space"]),
        ("scroll", ["x": 500, "y": 600, "direction": "down", "amount": 50], ["move 500,600", "scroll 800"]),
        ("scroll", ["direction": "up"], ["move 500,500", "scroll -500"]),
        ("drag_and_drop", ["x1": 10, "y1": 20, "x2": 30, "y2": 40], ["drag 10,20 30,40"]),
        ("move_to", ["x": 5, "y": 6], ["move 5,6"]),
        ("open_app", ["name": "Safari"], ["open Safari"]),
        ("go_to_url", ["url": "wikipedia.org"], ["url wikipedia.org"]),
        ("set_volume", ["volume": "30"], ["volume 30"]),
        ("wait", ["seconds": 9], ["wait 5000"]),
        ("point_at", ["x": 300, "y": 980, "note": "Ici"], ["clear pointer", "circle 300,980,28 purple id pointer", "label 300,985 purple id pointer : Ici"]),
    ]
    for (name, args, expected) in cases {
        let step = HoloTools.translate(name: name, args: args)
        check(step.lines == expected, "\(name) \(args) → \(step.lines) (expected \(expected))")
        for line in step.lines {
            switch CommandParser.parse(line) {
            case .success(let c)?: if case .ignored = c { check(false, "\(line) parsed as prose") } else { check(true, line) }
            default: check(false, "\(line) does not parse")
            }
        }
    }
    check(HoloTools.translate(name: "answer", args: ["content": "Dark mode is on."]).answer == "Dark mode is on.", "answer")
    check(HoloTools.translate(name: "click", args: ["element": "x"]).error != nil, "click without coordinates is an error")
    check(HoloTools.translate(name: "teleport", args: [:]).error != nil, "unknown tool is an error")
    check(HoloTools.translate(name: "click", args: ["element": "Dark", "x": 1, "y": 2]).caption == "Click · Dark", "caption")
    check(HoloTools.translate(name: "click", args: ["x": 1, "y": 2, "hold": "return"]).error != nil, "a click holds modifiers only")
    check(
        HoloTools.translate(name: "click", args: ["element": "Note", "x": 1, "y": 2, "hold": "shift"]).caption == "Click · Note (shift)",
        "held key in the caption")
    check(HoloTools.schemas.count == 34, "34 tools declared")
    // The order of a tool's arguments decides which ones the model can give (see ToolJSON).
    func sent(_ tool: [String: Any]) -> [String] {
        let json = String(decoding: try! ToolJSON.encode([tool]), as: UTF8.self)
        let names = ((tool["function"] as! [String: Any])["parameters"] as! [String: Any])["properties"] as! [String: Any]
        return names.keys.sorted { json.range(of: "\"\($0)\":{")!.lowerBound < json.range(of: "\"\($1)\":{")!.lowerBound }
    }
    let write = HoloTools.schemas.first { ($0["function"] as? [String: Any])?["name"] as? String == "write" }!
    check(sent(write) == ["text", "element", "x", "y", "mode", "submit"], "write can say replace, and submit")
    check(sent(OutcomeVerifier.tool) == ["evidence", "verdict"], "the verifier looks before it concludes")
    let click = HoloTools.schemas.first { ($0["function"] as? [String: Any])?["name"] as? String == "click" }!
    check(sent(click) == ["element", "x", "y", "hold"], "a click can still hold a key once it has its point")
    let drag = HoloTools.schemas.first { ($0["function"] as? [String: Any])?["name"] as? String == "drag_and_drop" }!
    check(sent(drag) == ["x1", "y1", "x2", "y2"], "a drag gives its start, then its end")
    let request: [String: Any] = ["model": "m", "messages": [["role": "user", "content": "é \"/\" 1"]], "tools": HoloTools.schemas, "tool_choice": "required"]
    let same = (try? JSONSerialization.jsonObject(with: ToolJSON.body(request, ordered: true))) as? NSDictionary
    check(same == request as NSDictionary, "the ordered request holds the same values")
    check(try! ToolJSON.encode(HoloTools.schemas) == ToolJSON.encode(HoloTools.schemas), "and is the same each time")
    check(
        HoloTools.translate(name: "press_keys", args: ["keys": ["Up", "up", "ArrowLeft"]]).lines == [
            "press up", "wait 50", "press up", "wait 50", "press left",
        ],
        "press_keys")
    check(HoloTools.translate(name: "press_keys", args: ["keys": "down, right"]).lines == ["press down", "wait 50", "press right"], "press_keys as a string")
}
