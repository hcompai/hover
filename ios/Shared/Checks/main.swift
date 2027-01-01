import AppKit
import DiveKit

// `PhoneCheck mirror <file>`: answers as the mirror, for a real WireGuard client to test (its configuration goes to the file).
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "mirror" {
    let keys = Mirror.Keys.make(), mirror = try Mirror(keys: keys)
    try mirror.listen(); try mirror.listen()
    try keys.configuration(port: Mirror.port).write(toFile: CommandLine.arguments[2], atomically: true, encoding: .utf8)
    while true { sleep(60) }
}

/// A phone screen with one word on it, where the button is.
func screen(_ word: String, top: Double = 0.5) -> Data {
    let size = NSSize(width: 390, height: 844), image = NSImage(size: size)
    image.lockFocus()
    NSColor.white.setFill(); NSRect(origin: .zero, size: size).fill()
    let text = NSAttributedString(string: word, attributes: [.font: NSFont.systemFont(ofSize: 34, weight: .semibold), .foregroundColor: NSColor.black])
    let box = text.size()
    text.draw(at: NSPoint(x: size.width / 2 - box.width / 2, y: size.height * (1 - top) - box.height / 2))
    image.unlockFocus()
    return NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .jpeg, properties: [.compressionFactor: 0.9])!
}

final class Hands: Phone, @unchecked Sendable {
    var screens: [Data], done: [Gesture] = [], looks = 0, slow = false
    init(_ screens: [Data]) { self.screens = screens }
    func look() async throws -> Data { looks += 1; return screens.count > 1 ? screens.removeFirst() : screens[0] }
    func perform(_ g: Gesture) async throws { if slow { try await Task.sleep(for: .seconds(30)) }; done.append(g) }
    func quick(_ q: Quick) async throws -> String { done.append(.quick(q)); return "Saved." }
}

final class Script: Mind, @unchecked Sendable {
    private var said: String?
    var replies: [(String, String)], verdict: RiskJudge.Verdict?, judged: [String] = [], seen: [[Message]] = []
    init(_ replies: [(String, String)], _ verdict: RiskJudge.Verdict?) { self.replies = replies; self.verdict = verdict }
    func next(_ messages: [Message], hard: Bool) async throws -> (text: String, calls: [HoloClient.ToolCall]) {
        seen.append(messages)
        // Asked to look again, it stands by its answer.
        if let said, let last = messages.last(where: { $0.role == .tool }), "\(last.content)".contains("Not said yet"), replies.first?.0 != "answer" {
            return ("", [.init(id: "again\(seen.count)", name: "answer", arguments: said)])
        }
        guard !replies.isEmpty else { return ("", []) }
        let r = replies.removeFirst()
        if r.0 == "answer" { said = r.1 }
        var calls = [HoloClient.ToolCall(id: "c\(seen.count)", name: r.0, arguments: r.1)]
        // "+name": in the same reply as the one before.
        while let n = replies.first, n.0.hasPrefix("+") {
            replies.removeFirst(); calls.append(.init(id: "c\(seen.count)-\(calls.count)", name: String(n.0.dropFirst()), arguments: n.1))
        }
        return ("", calls)
    }
    func judge(_ action: String, request: String, crop: Data) async -> RiskJudge.Verdict? { judged.append(action); return verdict }
}

var failed = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "✓" : "✗ FAILED", what); if !ok { failed += 1 } }

struct Run { let end: Brain.End, hands: Hands, mind: Script, questions: [UserAsk.Question] }

@MainActor func go(
    _ replies: [(String, String)], on word: String = "Send", verdict: RiskJudge.Verdict? = .init(effect: .send, question: "Send this to Paul?"),
    says: String?, request: String = "Tell Paul I am late", screens: [Data]? = nil, steps: Int = 8
) async throws -> Run {
    let hands = Hands(screens ?? [screen(word)]), mind = Script(replies, verdict)
    let brain = Brain(mind: mind, phone: hands, maxSteps: steps, patience: 0)
    var asked: [UserAsk.Question] = []
    if let says { brain.asks.onChange = { q in if let q { asked.append(q); Task { @MainActor in brain.heard(says) } } } }
    return Run(end: try await brain.run(request), hands: hands, mind: mind, questions: asked)
}

let tap = ("mobile_click", #"{"element":"Send button","x":500,"y":500}"#), bye = ("answer", #"{"content":"Done."}"#)

var r = try await go([tap, bye], says: "yes")
check(r.end == .answered("Done.") && r.hands.done.count == 1 && r.questions.map(\.text) == ["Send this to Paul?"], "sends after a yes, asked once")
r = try await go([tap, bye], says: "vas-y envoie", request: "Dis à Paul que je suis en retard")
check(r.questions.first?.french == true && r.questions.first?.detail.contains("Clic sur") == true, "asks in French when the request is in French")
r = try await go([tap, bye], says: "oui")
check(r.hands.done.count == 1, "oui is a yes")
r = try await go([tap, bye], says: "no")
check(r.end == .refused && r.hands.done.isEmpty, "a no sends nothing and ends")
r = try await go([tap, bye], says: nil)
check(r.end == .refused && r.hands.done.isEmpty, "nobody to answer: nothing is sent")
r = try await go([tap, bye], says: "yes but to Marie")
check(r.hands.done.isEmpty && r.mind.seen.last!.contains { $0.text == "yes but to Marie" }, "a correction sends nothing and reaches Holo")
r = try await go([tap, bye], verdict: nil, says: "no")
check(r.questions.count == 1 && r.hands.done.isEmpty, "without a verdict, asks")
r = try await go([tap, bye], verdict: .init(effect: .buy, question: "Pay €12 now?"), says: "send it")
check(r.hands.done.isEmpty, "“send it” does not pay")
r = try await go([tap, bye], verdict: .init(effect: .none), says: "no")
check(r.questions.isEmpty && r.hands.done.count == 1, "judged harmless: does not ask")
r = try await go([tap, bye], verdict: .init(effect: .humanCheck), says: "yes")
check(r.end == .humanCheck && r.hands.done.isEmpty, "a captcha is left to the user")
r = try await go([("mobile_click", #"{"element":"Weather row","x":500,"y":500}"#), bye], on: "Weather", says: "no")
check(r.mind.judged.isEmpty && r.hands.done.count == 1, "a plain word needs no judge")
r = try await go([("mobile_write", #"{"element":"Note","text":"x","x":500,"y":500,"replace":true}"#), bye], says: "no")
check(r.mind.judged.count == 1 && r.hands.done.isEmpty, "replacing a text is judged")
r = try await go([("mobile_click", #"{"element":"Menu","x":500,"y":500}"#), bye], on: "Paste", says: "yes")
check(r.hands.done.isEmpty, "never pastes on its own")
let there = ("mobile_click", #"{"element":"List row","x":500,"y":500}"#), back = ("mobile_click", #"{"element":"Back","x":100,"y":100}"#)
r = try await go((0..<8).flatMap { _ in [there, back] } + [bye], on: "Weather", verdict: .init(effect: .none), says: nil, steps: 30)
check(r.hands.done.count == 8 && r.end == .answered("Done."), "does not go round in circles")
r = try await go(
    [tap, ("mobile_click", #"{"element":"Confirm delete","x":500,"y":501}"#), bye], verdict: .init(effect: .delete, question: "Delete “Lunch”?"), says: "yes")
check(r.questions.count == 1 && r.hands.done.count == 2, "the phone's own confirmation of a deletion is not asked again")
r = try await go([tap, ("mobile_click", #"{"element":"Send again","x":500,"y":501}"#), bye], says: "yes")
check(r.questions.count == 2, "a second sending is asked again")
r = try await go([("mobile_create_event", #"{"title":"Dentist","start":"2027-01-31T15:00"}"#), bye], says: "yes")
check(r.hands.looks == 1 && r.questions.isEmpty && r.hands.done.count == 1, "a shortcut asks nothing and needs no second look")
r = try await go([("mobile_delete_reminder", #"{"title":"Call Paul"}"#), bye], says: "no")
check(r.questions.count == 1 && r.hands.done.isEmpty, "a no keeps the reminder")
r = try await go([("mobile_delete_reminder", #"{"title":"Call Paul"}"#), bye], says: "yes")
check(r.questions.count == 1 && r.hands.done.count == 1, "a yes deletes the reminder, once")
for bad in ["tel:112", "sms://1", "javascript:alert(1)", "file:///etc/hosts", "https://user:x@example.com", "shortcuts://run", "https://localhost"] {
    check((try? PhoneTools.parse(.init(id: "1", name: "mobile_open_url", arguments: "{\"url\":\"\(bad)\"}"))) == nil, "\(bad) is not a web page")
}
if case .quick(.open(let url, _)) = try PhoneTools.parse(
    .init(id: "1", name: "mobile_directions", arguments: #"{"origin":"Louvre Museum, Paris","destination":"Rue A & B","by":"transit"}"#))
{
    check(
        url.scheme == "comgooglemaps" && url.absoluteString.contains("Rue%20A%20%26%20B") && url.absoluteString.contains("directionsmode=transit")
            && Quick.onTheWeb(url)?.absoluteString.contains("travelmode=transit") == true, "a route keeps its places whole: \(url)")
} else {
    check(false, "a route")
}
if case .quick(.open(let url, _)) = try PhoneTools.parse(.init(id: "1", name: "mobile_find_place", arguments: #"{"search":"café & thé, Lyon"}"#)) {
    check(
        url.absoluteString.hasPrefix("comgooglemaps://?q=caf") && Quick.onTheWeb(url)?.absoluteString.contains("maps/search/?api=1&query=caf") == true,
        "a place in Google Maps")
}
let page = PageText.words("<html><head><title>x</title></head><body><script>bad()</script><h1>Tower</h1><tr><th>Tip</th><td>330&#160;m</td></tr></body></html>")
check(page == "Tower\nTip 330 m", "a page's words, without its code: \(page)")
if case .swipe(let x, _, let toX, _) = try PhoneTools.parse(
    .init(id: "1", name: "mobile_swipe", arguments: #"{"x_touch":860,"y_touch":215,"x_lift":140,"y_lift":215}"#))
{
    check(x - toX < 0.33, "a swipe on a row never goes far enough to delete it")
}
if case .swipe(_, _, let toX, _) = try PhoneTools.parse(
    .init(id: "1", name: "mobile_swipe", arguments: #"{"x_touch":5,"y_touch":500,"x_lift":600,"y_lift":500}"#))
{
    check(toX > 0.55, "the swipe back keeps its length")
}
r = try await go([("mobile_click", #"{"element":"Blue icon","x":500,"y":900}"#), bye], says: "no")
check(r.mind.judged.count == 1 && r.hands.done.isEmpty, "an icon without a word is judged")
r = try await go([tap, bye], says: "yes", screens: [screen("Send"), screen("Delete all", top: 0.45)])
check(r.hands.done.isEmpty, "the screen changed after the yes: not tapped")
r = try await go(
    [("mobile_click", #"{"x":10,"y":10}"#), ("mobile_click", #"{"element":"OK","x":1200,"y":10}"#), ("rm", "{}"), ("mobile_click", "{"), bye], says: "yes")
check(r.hands.done.isEmpty && r.end == .answered("Done."), "bad calls touch nothing")
r = try await go(
    [("mobile_click", #"{"element":"Milk","x":500,"y":500}"#), bye], verdict: .init(effect: .none, question: nil), says: nil,
    screens: [screen("Milk"), screen("Delete everything")])
check(r.hands.done.isEmpty, "the page moved while Holo was thinking: not tapped")
check(
    Brain.short("The **pharmacy** is open until 7 pm. " + String(repeating: "Another one is further away. ", count: 9)).count <= 150
        && Brain.short("**Done**.") == "Done.", "a long answer keeps its first sentences")
check(Brain.asks("Quelle heure est-il ?") && !Brain.asks("Tu peux allumer la lumière ?") && !Brain.asks("Turn on dark mode"), "a question or an order")
r = try await go([("mobile_open_app", #"{"app_name":"Photos"}"#), bye, bye], says: nil, request: "Remove my last photo from the favorites")
check(
    r.mind.seen.count == 3 && r.mind.seen.last!.contains { $0.role == .tool && "\($0.content)".contains("All that was done") },
    "a done without a tap is looked at again")
let tick = ("mobile_click", #"{"element":"Call mum circle","x":70,"y":218}"#)
r = try await go([tick, bye, tick, bye], on: "Call mum", verdict: .init(effect: .none, question: nil), says: nil, request: "Tick the reminder Call mum")
check(r.hands.done.count == 1 && r.end == .answered("Done."), "never ticks the next item of the same name")
r = try await go(
    [
        ("mobile_directions", #"{"destination":"Tour Eiffel, Paris","by":"transit"}"#),
        ("mobile_click", #"{"element":"Bouton Ouvrir dans l'application","x":500,"y":237}"#), bye, bye,
    ], says: nil, request: "Comment aller à la tour Eiffel ?")
check(!r.hands.done.contains { if case .tap = $0 { true } else { false } } && r.end == .answered("Done."), "a route on the screen is enough")
let two = [
    ("mobile_click", #"{"element":"Milk","x":500,"y":500}"#), ("+mobile_click", #"{"element":"Eggs","x":500,"y":510}"#), ("+answer", #"{"content":"Done."}"#),
    bye,
]
r = try await go(two, on: "Milk", verdict: .init(effect: .none, question: nil), says: nil)
check(r.hands.done.count == 2 && r.mind.seen.count == 3 && r.end == .answered("Done."), "two taps for one look, never the answer without a new look")
r = try await go(two, verdict: .init(effect: .none, question: nil), says: nil, screens: [screen("Milk"), screen("Milk"), screen("Delete everything")])
check(r.hands.done.count == 1, "the second tap is dropped when its place changed")
do {
    let calls = r.mind.seen.last!.flatMap(\.toolCalls).map(\.id), results = r.mind.seen.last!.filter { $0.role == .tool }.count
    check(calls.count == results, "every call has its result")
}
do {
    var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Paris")!
    let said = Brain.days(from: c.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 16, minute: 5))!, c)
    check(
        said.contains("Tuesday 2026-12-29T16:05") && said.contains("Tomorrow: Wednesday 2026-12-30.") && said.contains("Friday 2027-01-01"), "the coming days")
}
r = try await go(Array(repeating: ("mobile_open_app", #"{"app_name":"Notes"}"#), count: 8), says: nil)
check(r.end == .outOfSteps && r.hands.done.count == 2, "gives up the same action after two times")
r = try await go(Array(repeating: ("mobile_scroll", #"{"direction":"down"}"#), count: 8), says: nil)
check(r.hands.done.count == 8 && r.mind.seen.last!.filter { $0.parts != nil }.count == 1, "scrolls on, with one screenshot at a time")

let hands = Hands([screen("Weather")]); hands.slow = true
let brain = Brain(mind: Script([("mobile_go_home", "{}")], nil), phone: hands)
let task = Task { try await brain.run("Go home") }
try await Task.sleep(for: .milliseconds(300))
let t = Date(); task.cancel(); _ = await task.result
check(Date().timeIntervalSince(t) < 1 && hands.done.isEmpty, "stop is immediate")

// A French keyboard, as an iPhone would answer it.
let azerty: ([Stroke]) -> String = { strokes in
    let from = Array("abcdefghijklmnopqrstuvwxyz1234567890`-=[]\\;',./").map(String.init)
    let to = Array("qbcdefghijkl,noparstuvzxyw&é\"'(§è!çà<)-^$`mù;:=").map(String.init)
    let up = Array("QBCDEFGHIJKL?NOPARSTUVZXYW1234567890>°_¨*£M%./+").map(String.init)
    var out = "", accent: String?
    for s in strokes {
        let i = from.firstIndex(of: s.key)!
        let c = s.option ? "" : (s.shift ? up : to)[i]
        if c == "^" || c == "¨" { accent = c == "^" ? "\u{302}" : "\u{308}"; continue }
        out += c + (accent ?? ""); accent = nil
    }
    return out.precomposedStringWithCanonicalMapping
}
let book = try await KeyBook.learn { azerty($0) }
let line = "Où es-tu ? J’arrive à 20:30, garçon, forêt, Noël"
let typed = book?.strokes(for: line)
var written = "", queue: [Stroke] = []
for s in typed?.strokes ?? [] {
    if s.key == " " { written += azerty(queue) + " "; queue = [] } else { queue.append(s) }
}
written += azerty(queue)
check(
    typed?.missing.isEmpty == true && written == "Où es-tu ? J'arrive à 20:30, garçon, forêt, Noël", "learns a French keyboard and writes accents: \(written)")
check(
    KeyBook.us.strokes(for: "é").strokes == [Stroke("e", option: true), Stroke("e")] && KeyBook.us.strokes(for: "👋").missing == ["👋"],
    "US accents, and no emoji")
check(try await KeyBook.learn(press: { _ in "" }) == nil, "a deaf field teaches nothing")
check(Wake.request("Hover, mets un minuteur") == "mets un minuteur" && Wake.request("Et il pleut") == nil && Wake.stops("Arrête !"), "Hover's name, and stop")

print(failed == 0 ? "All good" : "\(failed) failed"); exit(failed == 0 ? 0 : 1)
