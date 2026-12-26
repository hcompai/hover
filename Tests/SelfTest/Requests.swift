import AppKit
import AVFAudio
import CoreVideo
import Foundation
@testable import DiveKit

// Copy and paste (Granola → Notes, 18 Dec): paste requests are recognised; closing is asked for or not.
@MainActor func copyPasteChecks() async {
    // A list on paper: Holo ordered other items instead of saying that it cannot see it.
    func mayBeUnseen(_ request: String) -> Bool { Agent.hints(for: request).joined().contains("only they can see") }
    for request in [
        "Order what's on this list.", "Put this in my cart please, and tell me how much it comes to.", "Do they have this one, and how much is it?",
        "Put everything on this paper in my cart", "Voilà ma liste. Prends tout sauf le shampooing.", "Commande-moi ce qu'il y a là-dessus.",
        "Tu peux me mettre tout ça dans le panier, s'il te plaît ?", "Buy all of this", "Order me one of these", "What is the book I'm holding?",
    ] { check(mayBeUnseen(request), "what they point at may not be on the screen: \(request)") }
    for request in [
        "Order two baguettes and a box of eggs", "Order the same groceries as last week", "Empty my cart", "Order that pizza from yesterday",
        "Commande deux baguettes pour ce soir", "Open my shopping list", "Reply to this email", "Close this ticket", "Summarize this paper",
        "Reproduce the diagram I'm holding on Excalidraw",
    ] { check(!mayBeUnseen(request), "nothing to look for off the screen: \(request)") }
    // "Order this" on the cart page means the cart. A list on paper never does.
    let cart = Agent.hints(for: "Order this for me, please").joined(), list = Agent.hints(for: "Order what's on this list").joined()
    check(cart.contains("the cart page with items in it") && !cart.contains("is not that list"), "the open cart can be what they mean")
    check(!list.contains("the cart page with items in it") && list.contains("is not that list"), "but not when they name a list")

    do {
        // A clipboard of our own: the user's is never touched by a test.
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        let before = pb.changeCount
        check(Agent.clipboardNote(changedSince: before, on: pb).hasPrefix("Clipboard unchanged"), "no copy: Holo is told nothing was copied")
        pb.clearContents(); pb.setString("Happy Families Questions — Summary\nDecisions: ship the video", forType: .string)
        let note = Agent.clipboardNote(changedSince: before, on: pb)
        check(note.hasPrefix("Copied 60 characters, starting “Happy Families"), "a copy: Holo is told what it copied (\(note))")
    }
    do {
        // The user's clipboard is not pasted unless they ask.
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        func put(_ text: String, concealed: Bool = false) {
            pb.clearContents()
            pb.setString(text, forType: .string)
            if concealed { pb.setString("", forType: .init("org.nspasteboard.ConcealedType")) }
        }
        put("copied by the user")
        let before = pb.changeCount - 1, clipboard = Clipboard(pb)
        check(clipboard.verdict(asked: false) == .refuse, "what the user copied is not pasted")
        check(clipboard.verdict(asked: true) == .paste, "unless they ask")
        var count = pb.changeCount
        put("copied by Hover")
        await clipboard.copied(since: count)
        check(clipboard.verdict(asked: false) == .paste, "Hover's own copy is")
        count = pb.changeCount
        await clipboard.copied(since: count)
        check(clipboard.isOwn, "a copy that did nothing leaves the last one")
        put("copied by the user since")
        check(clipboard.verdict(asked: false) == .refuse, "a newer copy of the user's is theirs")
        await clipboard.copied(since: pb.changeCount)
        check(clipboard.verdict(asked: false) == .refuse, "and stays theirs when Hover's next copy fails")
        clipboard.willClick(); clipboard.settleClick(); put("a Copy button"); clipboard.settleClick()
        check(clipboard.isOwn, "a click on a Copy button is Hover's copy")
        clipboard.willClick(); clipboard.userActed(); put("the user again"); clipboard.settleClick()
        check(!clipboard.isOwn, "not when the user did something in between")
        clipboard.filled(); clipboard.reset()
        check(!clipboard.isOwn, "a new session starts over")

        // Passwords and keys (made up here): only after the user confirms, and never shown to the model.
        let fake = ["sk", "TestOnly0000NotARealKey1234"].joined(separator: "-")
        put(fake); clipboard.filled()
        check(clipboard.verdict(asked: false) == .confirm && clipboard.verdict(asked: true) == .confirm, "a key waits for a yes, whoever copied it")
        let hidden = Agent.clipboardNote(changedSince: before, on: pb)
        check(!hidden.contains("TestOnly") && hidden.contains("not shown"), "a key is not shown to the model")
        put("correct horse", concealed: true); clipboard.filled()
        check(
            clipboard.verdict(asked: true) == .confirm && !Agent.clipboardNote(changedSince: before, on: pb).contains("horse"),
            "nor what a password manager marks")
        check(Clipboard.verdict(own: false, asked: false, sensitive: true) == .refuse, "and it is refused outright when nobody asked")
    }
    for secret in [
        "-----BEGIN OPENSSH PRIVATE KEY-----\nabc", "export API_KEY=abcd1234efgh", "ghp_" + String(repeating: "a1B2", count: 9), "AKIA" + "ABCDEFGHIJKLMNOP",
        "eyJhbGciOiJI.eyJzdWIiOiIx.c2ln", "Xk29vLmQ82pTzR4wNc7", String(repeating: "0a9f", count: 10), "mot de passe : tournesol42",
    ] { check(Clipboard.looksSecret(secret), "looks secret: \(secret.prefix(12))") }
    for plain in [
        "Happy Families Questions", "https://docs.google.com/document/d/1AbCdEfGhIjKlMnOpQrStUv/edit", "someone@example.com",
        "/Users/me/Documents/Report2026.pdf",
        "MyFinalReport2026Version2.pdf", "123e4567-e89b-12d3-a456-426614174000", "Antidisestablishmentarianism", "+33 6 12 34 56 78", "",
    ] { check(!Clipboard.looksSecret(plain), "not a secret: \(plain)") }

    for keys in ["cmd+v", "cmd+shift+v", "cmd+alt+shift+v", "command+v"] { check(Clipboard.isPaste(line: "press " + keys), "\(keys) pastes") }
    check(Clipboard.isPaste(["v"], held: ["cmd"]), "so does v with cmd held")
    check(!["press v", "press ctrl+v", "press cmd+c", "type cmd+v"].contains { Clipboard.isPaste(line: $0) }, "other keys do not")
    for name in [
        "Paste", "Coller", "Paste and Match Style", "Paste without formatting ⌘⇧V", "Paste option in the context menu", "“Paste” menu item",
        "Edit menu Paste item", "Coller sans mise en forme",
    ] {
        check(Clipboard.isPasteControl(name), "a Paste control: \(name)")
    }
    for name in ["Paste your link here", "Paste a URL field", "Copy", "Pasteur Institute", "Cut Copy Paste", "Collection", "Toothpaste"] {
        check(!Clipboard.isPasteControl(name), "not a Paste control: \(name)")
    }

    for request in [
        "Paste it here", "paste what I copied into the doc", "use what I just copied as the title", "what's on my clipboard?", "colle ça ici",
        "Colle ce que j'ai copié",
        "Peux-tu coller le lien ?", "Utilise mon presse-papiers", "colle le texte copié",
    ] { check(Clipboard.asksForUsersClipboard(request), "the user wants their clipboard: \(request)") }
    for request in [
        "Open a new Google document and write three paragraphs", "Don't paste anything, write it", "ne colle pas, écris", "écris sans coller",
        "Copy the summary and paste it in my notes", "copie le résumé et colle-le dans mes notes", "copy this to my clipboard", "Ouvre la collection",
    ] { check(!Clipboard.asksForUsersClipboard(request), "they did not ask for it: \(request)") }
    check(!Clipboard.asksForUsersClipboard("paste it here", later: "no, don't paste"), "the latest words win")
    check(Clipboard.asksForUsersClipboard("write a title", later: "just paste what I copied"), "in both directions")
    check(Agent.asksToPaste("copie le résumé et colle-le dans mes notes") && !Agent.asksToPaste("do not paste"), "paste requests in French, and refusals")

    // The hint that suggested ⌘V for any Google Doc.
    let doc = Agent.hints(for: "open a new Google doc and write three paragraphs").joined()
    check(doc.contains("docs.new") && doc.contains("write") && !doc.contains(localWords("cmd+v")), "a Google Doc alone does not bring up pasting")
    check(Agent.hints(for: "copy the summary and paste it in a Google Doc").joined().contains(localWords("cmd+v")), "a request to paste does")
    check(!Agent.hints(for: "find the table and tell me the total").joined().contains("cmd+v"), "nor does looking for something")
}

// Diagrams: a transcription becomes Excalidraw elements with bound texts and arrows (checked on excalidraw.com).
@MainActor func diagramsChecks() async {
    do {
        let d = Diagram.parse([
            "title": "Hover architecture",
            "nodes": [
                ["id": "n1", "text": "Hover (Mac app)", "shape": "rectangle", "x": 80, "y": 120, "w": 250, "h": 150],
                ["id": "n2", "text": "Holo API", "shape": "rectangle", "x": 570, "y": 160, "w": 250, "h": 150],
                ["id": "n3", "text": "Scribe STT", "shape": "rectangle", "x": 70, "y": 540, "w": 250, "h": 150],
            ],
            "edges": [["from": "n1", "to": "n2", "text": "screenshots"], ["from": "n3", "to": "n1", "text": "words"], ["from": "n1", "to": "nX"]],
        ])!
        check(d.nodes.count == 3 && d.edges.count == 2, "an arrow to an unknown box is dropped")
        let tidy = Diagram.tidy(d.nodes)
        check(
            tidy[0].y + tidy[0].h / 2 == tidy[1].y + tidy[1].h / 2 && tidy[0].x + tidy[0].w / 2 == tidy[2].x + tidy[2].w / 2, "boxes almost aligned are aligned"
        )
        let json = try! JSONSerialization.jsonObject(with: Data(d.excalidrawClipboard().utf8)) as! [String: Any]
        let els = json["elements"] as! [[String: Any]]
        let ids = Set(els.compactMap { $0["id"] as? String })
        let arrows = els.filter { ($0["type"] as? String) == "arrow" }
        check(
            json["type"] as? String == "excalidraw/clipboard" && arrows.count == 2
                && arrows.allSatisfy { a in ids.contains((a["startBinding"] as! [String: Any])["elementId"] as! String) }
                && els.filter { ($0["type"] as? String) == "text" }.compactMap { $0["containerId"] as? String }.allSatisfy { ids.contains($0) },
            "Excalidraw clipboard: every binding points to an element")
    }
}

// Pixel art: shapes become a clean sprite, and Piskel's own clipboard format (checked on piskelapp.com).
@MainActor func pixelArtChecks() {
    let cat = ["head #f28c38 oval 2 2 10 7", "body #f28c38 rect 3 8 8 5", "eyes #1c1c28 rect 4 4 1 2 mirror", "not a shape", "speck #ff0000 rect 0 0 1 1"]
    let art = PixelArt.parse(["shapes": cat])!
    check(art.inks.map(\.part) == ["outline", "head", "body", "eyes"], "a line that is no shape and a lone pixel are dropped")
    check(art.rows.allSatisfy { $0 == $0.reversed() } && art.rows.count == PixelArt.side, "a mirrored part has its twin")
    check(PixelArt.parse(["shapes": ["dot #ffffff rect 6 6 2 2"]]) == nil, "a drawing with almost nothing on it is no draft")
    func pixels(_ json: String) -> [[String: Any]] {
        ((try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any])?["pixels"] as? [[String: Any]] ?? []
    }
    let pastes = art.piskelPastes()
    check(
        pastes.map(\.part) == ["outline", "head", "body", "eyes"] && pixels(pastes.last!.json).count == art.cells().count * 4
            && pixels(pastes.last!.json).allSatisfy { (0..<32).contains($0["col"] as! Int) && (0..<32).contains($0["row"] as! Int) },
        "painted part by part, the last paste holds it all, inside a new Piskel")
    let blind = PixelArt.parse(["shapes": Array(cat.prefix(1))])!
    let erased = pixels(blind.piskelPastes(replacing: art).last!.json).filter { $0["color"] as? Int == 0 }
    check(!erased.isEmpty && erased.count % 4 == 0, "a change clears what is gone")
    func offers(_ r: String) -> Bool { HoloTools.schemas(for: r).contains { ($0["function"] as? [String: Any])?["name"] as? String == "pixel_art" } }
    check(offers("Open Piskel and draw a cat") && !offers("Draw a cat on Excalidraw"), "pixel art is offered for Piskel only")
    check(Agent.hints(for: "Open Piskel and draw a cat").allSatisfy { !$0.contains("Excalidraw") }, "drawing on Piskel gets no Excalidraw rule")
}

@MainActor func requestRoutingChecks() async {
    do {
        let d = Diagram.parse([
            "nodes": [
                ["id": "a", "text": "Holo API", "shape": "rectangle", "x": 100, "y": 100, "w": 250, "h": 150],
                ["id": "b", "text": "Excalidraw", "shape": "ellipse", "x": 600, "y": 500, "w": 250, "h": 150],
                ["id": "t", "text": "Title", "shape": "text", "x": 300, "y": 0, "w": 200, "h": 40],
            ],
            "edges": [["from": "a", "to": "b", "text": "draw"]],
        ])!
        let region = CGRect(x: 400, y: 250, width: 1000, height: 600)
        let plan = d.handPlan(in: region)
        var tools: [String] = [], inside = true, labels = 0
        for part in plan {
            for s in part.strokes {
                switch s {
                case .tool(let k): tools.append(k)
                case .drag(let a, let b): inside = inside && region.insetBy(dx: -1, dy: -1).contains(a) && region.insetBy(dx: -1, dy: -1).contains(b)
                case .label, .arrowLabel, .text: labels += 1
                }
            }
        }
        check(tools == ["t", "r", "o", "a"] && labels == 4 && inside, "a diagram is drawn by hand in reading order, inside the canvas, then its arrows")
    }
    check(
        HoloTools.translate(name: "center", args: ["x": 400, "y": 900]).lines == ["move 400,900", "scroll 400"]
            && HoloTools.translate(name: "center", args: ["x": 400, "y": 510]).error != nil, "center brings a place to the middle")
    check(
        Agent.asksContent("What's the content of the pilot review meeting?") && Agent.asksContent("What does Karim ask me in his last email?")
            && Agent.asksContent("summarize this email") && !Agent.asksContent("Play 2048") && !Agent.asksContent("forward the last email to Max"),
        "content questions")
    if LocalIntent.webcamApp() == "HoloCam" {
        check(
            LocalIntent.match("Open the webcam, please.")?.line == "open HoloCam" && LocalIntent.match("can you open the webcam?")?.line == "open HoloCam"
                && LocalIntent.match("open the camera")?.line == "open HoloCam", "open the webcam → HoloCam")
    }
    check(
        abs(RegionCopy.iou(CGRect(x: 0, y: 0, width: 100, height: 100), CGRect(x: 50, y: 0, width: 100, height: 100)) - 1.0 / 3) < 0.001
            && RegionCopy.iou(CGRect(x: 0, y: 0, width: 10, height: 10), CGRect(x: 20, y: 20, width: 5, height: 5)) == 0, "box overlap")
    check(
        Agent.asksQuestion("Using Wikipedia, tell me the capital of Australia.") && !Agent.asksQuestion("Open Slack")
            && Agent.reportsNavigation("Successfully navigated to the Australia Wikipedia page. The page displays the full article.")
            && !Agent.reportsNavigation("Canberra is the capital of Australia."), "a navigation report is not an answer to a question")
    check(
        Locate.tidyBefore("Open https://www.ayautomate.com/blog/openai-skydive and scroll down to the architecture diagram")
            == "Open https://www.ayautomate.com/blog/openai-skydive"
            && Locate.tidyBefore("Scroll down to the diagram") == "" && Locate.tidyAfter("Copy it as a picture") == ""
            && Locate.tidyAfter("Paste it into a new Google Doc") == "Paste it into a new Google Doc"
            && Locate.mayAskForPicture("Take a screenshot of the pricing table") && !Locate.mayAskForPicture("Play 2048"), "picture requests split")
    do {
        func names(_ r: String) -> Set<String> { Set(HoloTools.schemas(for: r).compactMap { (($0["function"] as? [String: Any])?["name"] as? String) }) }
        let plain = names("Play 2048")
        check(
            !plain.contains("copy_part") && !plain.contains("read_diagram") && !plain.contains("zoom") && plain.contains("click") && plain.contains("answer"),
            "an everyday request gets the everyday tools only")
        check(
            names("Read the system I'm showing you and reproduce it on Excalidraw").isSuperset(of: ["read_diagram", "draw_diagram"])
                && names("Copy the architecture diagram").contains("copy_part") && names("Go on Maps and zoom on where I am").contains("zoom"),
            "tools follow the words of the request")
        check(
            Agent.hints(for: "Play 2048").isEmpty && !Agent.hints(for: "play Highway to Hell on Spotify").isEmpty
                && !Agent.systemPrompt().contains("Spotify") && !Agent.systemPrompt().contains("Excalidraw"), "situational rules travel with their request")
    }
    for request in [
        "Go to 3:33", "Go to three minute thirty-three", "Okay, go to 2 minute 30", "Pause the video and go to two minute 30", "Skip to 2:30",
        "Jump to 1:05:20 in this video.", "go back to the 2 minute mark", "fast forward to 2m30s", "start the video at 2:30", "Avance à 2 min 30",
        "Va à 1 h 05", "Mets la vidéo à 3:33", "Reviens à la minute 12",
    ] {
        check(Agent.hints(for: request).contains(Seek.hint), "a time to go to in a video: \(request)")
    }
    for request in [
        "Go to 3:30 pm", "Go to 3:30 on my calendar", "Go to the 3:30 meeting", "Move the meeting to 3:30", "Set an alarm for 7:30",
        "Set a timer for 2 minutes 30", "Remind me at 5:15", "Create an event from 3:30 to 4:30 and invite Tom", "Go to Tuesday at 9:30",
        "Go to 10 minute mail", "Go to page 3", "Skip the intro", "Mets une alarme à 7:30", "Va à 14h30 dans mon agenda", "Play 2048",
    ] {
        check(!Agent.hints(for: request).contains(Seek.hint), "not a time in a video: \(request)")
    }
    check(
        ScrollArea.capped(800, container: 200) == 140 && ScrollArea.capped(-800, container: 200) == -140
            && ScrollArea.capped(300, container: nil) == 300 && ScrollArea.capped(10, container: 30) == 10, "a scroll stays within the list under the pointer")
    check(
        Agent.selectable("Top-left tile showing a crosswalk") && Agent.selectable("The Notifications checkbox")
            && !Agent.selectable("Next button at the bottom") && !Agent.selectable("Search results link"),
        "tiles and checkboxes are selectable, buttons are not")
    check(Agent.isMap("Google Maps") && Agent.isMap("Paris – OpenStreetMap") && !Agent.isMap("Introducing Skydive | OpenAI"), "maps zoom with the wheel")
    do {
        func pa(_ x: Int, _ y: Int, _ e: String) -> PointerAction { PointerAction(name: "click", args: ["x": x, "y": y, "element": e])! }
        let create = pa(47, 204, "Create button"), event = pa(30, 258, "Event option")
        check(
            Agent.alternating(create, [create, event, create, event]) && !Agent.alternating(create, [event, create, event])
                && !Agent.alternating(create, [create, create, create, create]), "back and forth between two targets")
        check(Agent.dockApp("Google Chrome icon in the Dock") == "Google Chrome" && Agent.dockApp("Search bar") == nil, "a Dock icon is its app")
        let plus = pa(108, 789, "Plus button next to Other calendars"), imp = pa(121, 782 + 60, "Import option"), back = pa(21, 142, "Back arrow")
        check(
            Agent.cycle(plus, [plus, imp, back, plus, imp, back]) == 3 && Agent.cycle(plus, [imp, back, plus, imp, back]) == nil,
            "a loop of three actions")
        var inboxA = plus, inboxB = plus; inboxA.view = [UInt8](repeating: 40, count: 2304); inboxB.view = [UInt8](repeating: 90, count: 2304)
        var tabs = [plus, imp, back, plus, imp, back]; tabs[0].view = inboxA.view
        check(Agent.cycle(inboxB, tabs) == nil && Agent.cycle(inboxA, tabs) == 3, "going round tabs while the work moves on is not a loop")
        check(
            Agent.asksAll("Read the approval policy, then process all 30 invoices") && Agent.asksAll("approve all invoices")
                && Agent.asksAll("approve the 30 invoices") && Agent.asksAll("Sort every invoice") && !Agent.asksAll("open the invoice")
                && !Agent.asksAll("call Karim"), "requests about all of a list")
        check(
            Agent.isNewTask("Okay. Uh, can you check the schedule of Karim") && Agent.isNewTask("Can you show me maybe the agenda of next week")
                && !Agent.isNewTask("No, just the other one") && !Agent.asksContent("Go on my agenda on Google, please"), "a new request after a polite opening"
        )
    }
    check(
        Vocabulary.fixSpoken("Write Age company in the box") == "Write H Company in the box"
            && Vocabulary.fixSpoken("the age of the company") == "the age of the company",
        "H Company as speech recognition mishears it")
    check(
        HoloTools.translate(name: "write", args: ["text": "H Company", "x": 500, "y": 375, "mode": "replace"]).lines == [
            "click 500,375", "replacetext H Company",
        ]
            && HoloTools.translate(name: "write", args: ["text": " — thanks", "mode": "append"]).lines == ["appendtext  — thanks"]
            && CommandParser.parse("replacetext H Company").map { (try? $0.get()) == .typeReplacing("H Company") } == true,
        "write can replace or append to text already there")
    check(
        HoloTools.translate(name: "zoom", args: ["x": 770, "y": 200, "direction": "in", "steps": 3]).lines == ["scroll 770,200 up 3"],
        "zoom is a wheel at the place")
    check(
        Executor.appLink("spotify:search:highway to hell by AC/DC")?.absoluteString == "spotify:search:highway%20to%20hell%20by%20AC/DC"
            && Executor.appLink("https://excalidraw.com") == nil && Executor.appLink("excalidraw.com") == nil && Executor.appLink("localhost:3000") == nil,
        "app links open in their app, web addresses in the browser")
    check(Agent.aboutWindows("put the browser in full view"), "full view is about windows (no restore after)")
    check(
        Agent.asksScrollToEnd("now go on the skydive blog and keep scrolling until the end") && Agent.asksScrollToEnd("scroll to the bottom")
            && !Agent.asksScrollToEnd("scroll down a bit") && !Agent.asksScrollToEnd("read the end of the article"), "scroll-to-end requests")
    check(
        Agent.splitScrollToEnd("Now go on the skydive blog and keep scrolling until the end.") == "Now go on the skydive blog"
            && Agent.splitScrollToEnd("keep scrolling until the end") == "" && Agent.splitScrollToEnd("Now, keep scrolling to the bottom") == ""
            && Agent.splitScrollToEnd("Open the blog and scroll to the bottom") == "Open the blog" && Agent.splitScrollToEnd("open the blog") == nil,
        "the page is Holo's, the scrolling Hover's")
    for request in [
        "Open the terms page, scroll to the bottom and click Accept", "Scroll to the bottom and subscribe to the newsletter",
        "Scroll to the events before the end of the week", "Scroll until the end of the month",
    ] { check(Agent.splitScrollToEnd(request) == nil, "nothing is dropped from: \(request)") }
    check(
        Agent.splitScrollToEnd("Open the blog and scroll down to the very end of the page, please.") == "Open the blog"
            && Agent.splitScrollToEnd("scroll until you\u{2019}re at the bottom") == "", "other ways to say it")
    let after = "Open Mail\n(Before this, the user had asked: \"close the window and scroll to the bottom\". Use it only to understand what they refer to.)"
    check(Agent.splitScrollToEnd(after) == nil && !Agent.aboutWindows(after), "the earlier request asks for nothing now")
    check(!Agent.aboutWindows("Play chess\n\nI stopped you partway through this task. Look at the current screen."), "nor does the note of a resumed one")
    check(
        ["Put Safari on the left half", "Mets Safari à gauche", "Agrandis la fenêtre"].allSatisfy(Agent.aboutWindows), "windows, in other words and in French")

    // A key replaced in the Vault is used from the next call, without reopening Hover.
    do {
        let agent = Agent()
        let first = agent.connect("first-test-key")
        check(agent.connect("first-test-key") === first, "the same key keeps its warm connection")
        let second = agent.connect("second-test-key")
        check(second !== first && second.key == "second-test-key", "a replaced key gets a new client")
        check(agent.connect("second-test-key") === second, "the new client is kept")
    }
}
