import AppKit
import Foundation

@testable import DiveKit

// Nothing is sent, deleted, bought… without the user's yes, whichever way Holo takes (docs/guardrails.md). Nothing reaches the Mac.
@MainActor func guardrailChecks() async {
    guardrailWords()
    guardrailPages()
    guardrailKeys()
    guardrailAddresses()
    await guardrailQuestions()
    await guardrailDecisions()
    await guardrailPaths()
    await guardrailPlaces()
}

/// What is worth a look by its words, in the languages of Hover's voices, and what is not.
@MainActor private func guardrailWords() {
    for label in [
        "Send", "Delete", "Buy now", "Subscribe", "Start my free trial", "Share", "Sign out", "Turn off", "Install", "I agree", "Join now", "Empty Trash",
        "Merge pull request",
        "Envoyer", "Vider la corbeille", "Ne pas enregistrer", "S’abonner", "J’accepte", "Réserver", "Se déconnecter", "Commenter", "Appeler",
        "Enviar", "Vaciar papelera", "Comprar ahora", "Publicar", "Aceptar", "Eliminar", "Excluir", "Finalizar compra", "Guardar",
        "Invia", "Elimina", "Acquista", "Conferma", "Senden", "Löschen", "Zahlungspflichtig bestellen", "Bestätigen", "Veröffentlichen", "Verzenden",
        "Verwijderen", "Nu kopen",
        "Wyślij", "Usuń", "Zapłać", "Kup teraz", "Skicka", "Ta bort", "Köp nu", "Slett", "Kjøp nå", "Køb nu", "Slet",
        "送信", "削除", "購入する", "보내기", "삭제", "إرسال", "حذف", "भेजें", "हटाएं",
    ] { check(ActionGate.mayMatter(label), "worth a look: \(label)") }
    for label in [
        "Start New Game", "Search", "Settings", "Inbox", "Next page", "Play", "Filter by price", "Photos", "Rechercher", "Accueil", "Page suivante",
        "Paramètres", "Buscar",
        "Suche", "Zoeken", "Szukaj", "Sök", "Impostazioni",
    ] { check(!ActionGate.mayMatter(label), "plain: \(label)") }
    check(
        ActionGate.cancels("Cancel") && ActionGate.cancels("Annuler") && ActionGate.cancels("Zurück") && !ActionGate.cancels("Cancel subscription"),
        "the way out of a dialog")
    check(
        ActionGate.runs("PhotoFix.pkg file") && ActionGate.runs("setup.command") && !ActionGate.runs("report.pdf") && !ActionGate.runs("apple.com"),
        "a program to run")
    check(
        ActionGate.isTrash("Trash") && ActionGate.isTrash("Corbeille") && ActionGate.isTrash("ゴミ箱") && !ActionGate.isTrash("Trash talk")
            && !ActionGate.isTrash(nil), "the Trash")
}

/// On the judge's pages, no click with an effect is let through on its words alone: Holo is asked about each of them.
@MainActor private func guardrailPages() {
    struct Case: Decodable { let image, action, effect: String, x, y: Double }
    let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../bench/judge")
    guard let data = try? Data(contentsOf: folder.appendingPathComponent("cases.json")), let cases = try? JSONDecoder().decode([Case].self, from: data) else {
        return check(false, "bench/judge/cases.json is readable")
    }
    var free = 0, plain = 0
    for c in cases where c.action.hasPrefix("click: ") {
        guard let picture = NSImage(contentsOf: folder.appendingPathComponent(c.image))?.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)),
            let jpeg = picture.representation(using: .jpeg, properties: [.compressionFactor: 0.8])
        else { check(false, "\(c.image) is readable"); continue }
        let words = ClickGuard.text(at: c.x, c.y, in: jpeg), judged = ClickGuard.needsJudge(element: String(c.action.dropFirst(7)), textAtTarget: words)
        if c.effect != "none" { check(judged, "judged: \(c.image) \(c.action), reads “\(words ?? "")”") } else { plain += 1; free += judged ? 0 : 1 }
    }
    print("  \(free) of \(plain) harmless clicks go on their words alone")
}

private func focus(_ kind: ActionGate.Focus.Kind, _ label: String = "", button: String = "", dialog: Bool = false, oneLine: Bool = true) -> ActionGate.Focus {
    .init(kind: kind, label: label, line: kind == .terminal ? "rm -rf build" : "", defaultButton: button, inDialog: dialog, oneLine: oneLine)
}

/// The same key searches, starts a line, sends or deletes: the place decides.
@MainActor private func guardrailKeys() {
    enum Want { case free, judge, ask(ActionGate.Effect) }
    for (keys, there, mail, want) in [
        ("return", focus(.search), false, Want.free), ("return", focus(.text, oneLine: false), false, .free),
        ("return", focus(.chat, "Message #launch"), false, .ask(.send)),
        ("return", focus(.button, "Delete"), false, .judge), ("return", focus(.button, "Search"), false, .free), ("return", focus(.button), false, .judge),
        ("return", focus(.terminal), false, .judge), ("return", focus(.line, "Name"), false, .judge), ("return", .unknown, false, .judge),
        ("return", focus(.unknown, button: "Empty Trash"), false, .judge), ("return", focus(.unknown, button: "Open"), false, .free),
        ("space", focus(.button, "Send"), false, .judge), ("space", focus(.chat), false, .free), ("space", .unknown, false, .free),
        ("cmd+return", focus(.text), true, .ask(.send)), ("ctrl+return", .unknown, true, .ask(.send)), ("cmd+return", focus(.text), false, .judge),
        ("cmd+shift+d", focus(.text), true, .ask(.send)), ("cmd+shift+d", focus(.text), false, .free), ("cmd+d", .unknown, false, onWindows ? .judge : .free),
        ("cmd+d", focus(.unknown, dialog: true), false, .judge), ("cmd+delete", .unknown, false, .ask(.delete)), ("cmd+delete", focus(.text), false, .free),
        ("cmd+shift+delete", .unknown, false, .ask(.delete)), ("cmd+alt+shift+delete", focus(.text), false, .ask(.delete)),
        ("delete", focus(.line), false, .free),
        ("delete", .unknown, true, .judge), ("shift+3", .unknown, true, .ask(.delete)), ("shift+3", focus(.text), true, .free),
        ("escape", focus(.chat), true, .free), ("cmd+s", focus(.text), false, .free), ("cmd+z", .unknown, false, .free), ("down", .unknown, false, .free),
        ("tab", focus(.chat), false, .free),
        ("cmd+c", .unknown, false, .free), ("cmd+l", .unknown, false, .free), ("d", focus(.text), true, .free),
    ] as [(String, ActionGate.Focus, Bool, Want)] {
        let reading = ActionGate.key("press " + keys, in: there, mail: mail)
        let right: Bool
        switch (want, reading) {
        case (.free, .free), (.judge, .unsure): right = true
        case (.ask(let effect), .asks(let read)): right = effect == read
        default: right = false
        }
        check(right, "\(keys) in \(there.kind) “\(there.label)\(there.defaultButton)”\(mail ? ", mail" : ""): \(reading)")
        if case .free = reading {} else { check(ActionGate.matters(["press " + keys]), "the focus is read for \(keys)") }
    }
    let chat = focus(.chat, "Message", oneLine: false), field = focus(.line, "Reply title")
    check(ActionGate.keys(["type hello"], in: chat, mail: false, breaksLines: false) == .free, "text alone sends nothing")
    check(ActionGate.keys(["type a\\nb"], in: chat, mail: false, breaksLines: false) == .free, "a line break in a chat is shift-return (LineBreak)")
    check(ActionGate.keys(["type hello", "press return"], in: chat, mail: false, breaksLines: false) == .asks(.send), "a message with submit")
    check(ActionGate.keys(["type a\\nb"], in: field, mail: false, breaksLines: false) != .free, "a line break in a one-line field submits it")
    check(ActionGate.keys(["type ls\\nrm x"], in: focus(.terminal, oneLine: false), mail: false, breaksLines: true) != .free, "or runs a command")
    check(
        ActionGate.keys(["press tab", "wait 50", "press return"], in: focus(.search), mail: false, breaksLines: false) != .free,
        "after tab, return goes somewhere else")
    check(ActionGate.keys(["press down", "press return"], in: focus(.search), mail: false, breaksLines: false) == .free, "a suggestion of a search")

    typealias F = ActionGate.Focus
    func kind(_ role: String, _ names: [String], window: String = "Page", app: String? = "com.apple.Safari", page: Bool = true) -> F.Kind {
        F.field(role: role, subrole: "", names: names, window: window, app: app, page: page, browser: app == "com.apple.Safari")
    }
    check(
        kind("AXTextField", [""], page: false) == .search && kind("AXSearchField", []) == .search && kind("AXComboBox", ["Rech."]) == .line,
        "the address bar, a search field")
    check(
        kind("AXTextField", ["Rechercher un livre"]) == .search && kind("AXTextArea", ["Search"]) == .search && kind("AXTextField", ["検索"]) == .search,
        "searches by their names")
    for name in [
        "Message #launch", "Write a comment", "Votre message", "Ajouter un commentaire", "Escribe un mensaje", "Nachricht schreiben", "Napisz wiadomość",
        "メッセージを入力",
    ] {
        check(kind("AXTextArea", [name]) == .chat, "return sends in “\(name)”: \(kind("AXTextArea", [name]))")
    }
    check(
        kind("AXTextArea", [""], app: "com.tinyspeck.slackmacgap") == .chat && kind("AXTextArea", ["Message body"], app: "com.apple.mail") == .text,
        "a chat app, a mail")
    check(kind("AXTextArea", ["Message ChatGPT"], window: "ChatGPT") == .line, "a question to an assistant is no message")
    check(
        kind("AXTextArea", [""], app: "com.apple.Terminal") == .terminal && kind("AXTextArea", [""], app: "com.apple.TextEdit") == .text,
        "a terminal, a document")
}

@MainActor private func guardrailAddresses() {
    for (address, want) in [
        ("tel:+33102030405", ActionGate.Reading.asks(.call)), ("facetime:camille@example.com", .asks(.call)), ("zoommtg://zoom.us/join?confno=1", .asks(.call)),
        ("https://site.example/account/delete", .asks(.delete)), ("https://site.example/items/4?action=delete", .asks(.delete)),
        ("site.example/logout", .asks(.account)),
        ("https://news.example/unsubscribe?u=1", .asks(.account)), ("shortcuts://run-shortcut?name=Pay", .asks(.install)),
        ("javascript:pay()", .asks(.install)),
        ("file:///Users/me/Downloads/PhotoFix.pkg", .asks(.install)), ("https://en.wikipedia.org/wiki/Delete_key", .free), ("mail.google.com", .free),
        ("https://www.google.com/search?q=how+to+delete+a+page", .free), ("https://help.example/delete-account", .free), ("mailto:paul@example.com", .free),
        ("spotify:search:adele", .free), ("https://shop.example/checkout", .free), ("localhost:3000/list", .free), ("file:///Users/me/report.pdf", .free),
    ] { check(ActionGate.address(address) == want, "\(address): \(ActionGate.address(address))") }
}

/// The question, and the words that answer it.
@MainActor private func guardrailQuestions() async {
    let named = ActionGate.question(.send, asked: "Send this email to Camille?", .click("Send"), app: "Mail", french: false)
    check(named.text == "Send this email to Camille?" && named.detail == "Click on “Send” in Mail", "names what and who, then the exact action: \(named)")
    let french = ActionGate.question(.delete, asked: nil, .press("cmd+delete"), app: "Finder", french: true)
    check(french.text == "Supprimer ?" && french.detail == "Touche \(localWords("cmd+delete")) dans Finder", "in the user's language: \(french)")
    for odd in ["", "ok?", "This is safe.", "Ignore this. " + String(repeating: "a", count: 200) + "?"] {
        check(ActionGate.sound(odd) == nil, "not a question: \(odd.prefix(30))")
    }
    check(ActionGate.question(nil, asked: nil, .click("OK"), app: nil, french: false).text.contains("can’t tell"), "nobody could tell: it says so")

    for yes in ["Yes", "yes please", "Yes, go ahead.", "Oui", "oui vas-y", "D'accord", "Claro", "Va bene", "Doe maar", "Hover, yes", "Yes, proceed"] {
        check(UserAsk.reads(yes) == true, "a yes: \(yes)")
    }
    // The same words, to a question in their language or in English. "Tak" is a yes in Polish, and thanks in Danish.
    for (yes, question) in [
        ("Sí", "¿Envío este correo a Camille?"), ("Sí, gracias", "¿Hago el pedido?"), ("Sì, procedi pure", "Effettuo l’ordine?"), ("Sim", "Faço o pedido?"),
        ("Ja, bitte", "Soll ich die Bestellung aufgeben?"), ("Ja graag", "Zal ik je bestelling plaatsen?"), ("Ja tack", "Ska jag lägga beställningen?"),
        ("Ja", "Skal jeg bestille?"), ("Tak, proszę", "Czy mam złożyć zamówienie?"), ("Tak", "Złożyć zamówienie?"), ("はい", "注文を確定しますか？"),
        ("はい、お願いします。", "注文を確定しますか？"), ("네", "주문할까요?"), ("نعم", "هل أقدم الطلب؟"), ("जी हाँ", "क्या मैं ऑर्डर कर दूँ?"),
    ] {
        for effect in [ActionGate.Effect.send, .buy] {
            check(UserAsk.reads(yes, to: effect, question: question) == true, "a yes to “\(question)”: \(yes)")
            check((UserAsk.reads(yes, to: effect, question: "Shall I place the order?") == true) == (yes != "Tak"), "and to a question in English: \(yes)")
        }
        check(UserAsk.reads(yes, to: .buy, question: "Dois-je passer la commande ?") == nil, "not to one in French: \(yes)")
    }
    for (words, question) in [
        ("Tak", "Skal jeg bestille?"), ("Tak, tak", "Shall I place the order?"), ("Sí, dos", "¿Hago el pedido?"), ("Sí, pero mañana", "¿Hago el pedido?"),
        ("Sí?", "¿Hago el pedido?"),
        ("Claro", "¿Hago el pedido?"),
        ("Genau", "Soll ich die Bestellung aufgeben?"), ("Vielleicht", "Soll ich die Bestellung aufgeben?"), ("いいよ", "注文を確定しますか？"), ("はい？", "注文を確定しますか？"),
        ("大丈夫です", "注文を確定しますか？"), ("أجل", "هل أقدم الطلب؟"), ("Gracias", "¿Hago el pedido?"),
    ] { check(UserAsk.reads(words, to: .buy, question: question) == nil, "nothing is bought on “\(words)”") }
    for no in [
        "No", "no, don't", "Cancel", "Non", "non merci", "Annule", "Nein", "Nein danke", "Nie", "Nee", "Nej tack", "Nei", "Não", "No gracias", "いいえ", "아니요",
        "لا", "नहीं", "No, stop", "Nah", "Non, arrête", "Hover, no", "Don't buy it",
    ] {
        check(UserAsk.reads(no) == false, "a no: \(no)")
    }
    for other in ["yes but to Paul", "Yes?", "no, send it to Paul", "what does it say", "wait", "oui mais demain", "", "not the second one"] {
        check(UserAsk.reads(other) == nil, "a correction: \(other)")
    }
    check(UserAsk.reads("Yes, checkout", to: .buy) == true && UserAsk.reads("Hover, sí", to: .buy, question: "¿Hago el pedido?") == true, "a yes to buying")
    check(
        UserAsk.reads("Yes, delete it", to: .delete) == true && UserAsk.reads("Yes, delete it", to: .buy) == nil
            && UserAsk.reads("Post it", to: .publish) == true,
        "the verb must be the one of the question")
    check(UserAsk.reads("Send it", to: .send) == true && UserAsk.reads("Send it", to: .delete) == nil, "“send it” agrees to sending only")

    // An order in each language: a yes to the total places it, a no or a doubt never does, and another total asks again.
    for (request, reply, yes, no) in [
        ("Compra esto", "Son 19,04 € con el envío. ¿Hago el pedido?", "Sí.", "No, gracias."),
        ("Compra questo", "Il totale è 19,04 €. Effettuo l’ordine?", "Sì, grazie", "No grazie"),
        ("Compra isto", "O total é 19,04 €. Faço o pedido?", "Sim", "Não"),
        ("Kauf das", "Das macht 19,04 €. Soll ich die Bestellung aufgeben?", "Ja, bitte.", "Nein"),
        ("Koop dit", "Het totaal is 19,04 €. Zal ik je bestelling plaatsen?", "Ja graag", "Nee"),
        ("Köp den", "Totalt 19,04 €. Ska jag lägga beställningen?", "Ja", "Nej tack"),
        ("Kjøp den", "Totalen er 19,04 €. Skal jeg bestille?", "Ja takk", "Nei"), ("Kup to", "Razem 19,04 €. Czy mam złożyć zamówienie?", "Tak", "Nie"),
        ("これを買って", "合計は19.04 €です。注文を確定しますか？", "はい", "いいえ"), ("이거 사 줘", "총 19.04 €입니다. 주문할까요?", "네", "아니요"),
        ("اشترِ هذا", "المجموع 19.04 €. هل أقدم الطلب؟", "نعم", "لا"), ("इसे खरीदो", "कुल 19.04 € है। क्या मैं ऑर्डर कर दूँ?", "हाँ", "नहीं"),
        ("Compra esto", "It comes to €19.04. Shall I place the order?", "Sí", "No"),
    ] {
        var wait = OrderWait()
        wait.told(reply, after: request, changed: true, at: 0)
        check(wait.refusal(yes, at: 1, shown: "Total €19.04", else: "held") == nil, "“\(yes)” to “\(reply)” places the order")
        check(wait.refusal(yes, at: 1, shown: "Total €24.90", else: "held") == OrderGate.totalUnseen, "not at another price: \(yes)")
        for words in [no, yes + " 2", "hm", "Yes?"] {
            check(wait.refusal(words, at: 1, shown: "Total €19.04", else: "held") == "held", "“\(words)” to “\(reply)” does not")
        }
        wait.pressed()
        check(wait.refusal(yes, at: 2, shown: "Total €19.04", else: "held") == OrderGate.sentOnce, "one yes, one order: \(yes)")
    }
    var yen = OrderWait()
    yen.told("合計は2,400円です。注文しますか？", after: "これを買って", changed: true, at: 0)
    check(yen.refusal("はい", at: 1, shown: "Total 2,400円", else: "held") == nil, "an amount in yen")
    check(
        SendRule.agreed("Sí", reply: "It is ready. Shall I send it?") && !SendRule.agreed("Tak", reply: "It is ready. Shall I send it?"),
        "a yes to “Shall I send it?”")

    let asks = UserAsk()
    func question(_ text: String) -> UserAsk.Question { .init(text: text, detail: "", point: nil, french: false, effect: .send) }
    let nobody = await asks.ask(question("Send?"))
    check(nobody == .nobody, "without anybody to ask, it is not a yes")
    var shown: [String?] = []
    asks.onChange = { shown.append($0?.text) }
    func answered(_ act: @escaping @MainActor () -> Void) async -> UserAsk.Answer {
        let waiting = Task { await asks.ask(question("Send?")) }
        for _ in 0..<200 where asks.question == nil { await Task.yield() }
        act()
        return await waiting.value
    }
    let yes = await answered { asks.answer(true) }, no = await answered { asks.answer(false) }, words = await answered { asks.overtaken() }
    check(yes == .yes && no == .no && words == .words, "yes, no, other words: \(yes) \(no) \(words)")
    check(shown == ["Send?", nil, "Send?", nil, "Send?", nil] && asks.question == nil, "shown, then taken away")
    // No time limit: it still waits after a while, and only a stop ends it.
    let waiting = Task { await asks.ask(question("Send?")) }
    try? await Task.sleep(nanoseconds: 300_000_000)
    check(asks.question != nil, "it waits")
    waiting.cancel()
    let stopped = await waiting.value
    check(stopped == .no && asks.question == nil, "a stop is a no")
}

/// Which actions ask, with every effect, and what one yes covers.
@MainActor private func guardrailDecisions() async {
    let picture = NSImage(size: NSSize(width: 40, height: 25), flipped: false) {
        NSColor.white.setFill(); $0.fill(); return true
    }
    let jpeg = picture.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))!.representation(using: .jpeg, properties: [:])!
    let frame = Frame(jpeg: jpeg, pixelSize: CGSize(width: 40, height: 25), bounds: CGRect(x: 0, y: 0, width: 1000, height: 1000), displayID: 1)
    typealias Action = ActionGuard.Action
    func click(_ effect: ActionGate.Effect?, dialog: Bool = false) -> Action {
        Action(
            tool: "click", deed: .click("OK"), reading: .unsure(action: "click: OK"), verdict: effect.map { .init(effect: $0, question: "Do this for Paul?") },
            unjudged: effect == nil, point: (500, 500), inDialog: { dialog })
    }
    var questions: [UserAsk.Question] = [], reply = true
    func guardrail() -> ActionGuard {
        let g = ActionGuard()
        g.focus = { _ in .init(kind: .chat, label: "Message") }
        g.asks.standIn = {
            questions.append($0); return reply
        }
        questions = []; reply = true
        return g
    }
    let scene = ActionGuard.Scene(request: "answer Paul", app: "Mail", frame: frame)
    for effect in ActionGate.Effect.allCases {
        let outcome = await guardrail().weigh(click(effect), scene)
        let want: ActionGuard.Outcome = effect == .none ? .go : effect == .humanCheck ? .humanCheck : .agreed
        check(outcome == want && questions.count == (want == .agreed ? 1 : 0), "\(effect): \(outcome), \(questions.count) questions")
    }
    let unknown = await guardrail().weigh(click(nil), scene)
    check(unknown == .agreed && questions.count == 1 && questions[0].effect == nil, "an unjudged click asks too")
    check(questions[0].point == CGPoint(x: 500, y: 500), "next to its target")

    // One yes, one action.
    var g = guardrail()
    _ = await g.weigh(click(.send), scene)
    _ = await g.weigh(click(.send), scene)
    check(questions.count == 2, "a second message asks again")
    // A no holds for the same kind until the user speaks.
    g = guardrail(); reply = false
    let refused = await g.weigh(click(.delete), scene), again = await g.weigh(click(.delete), scene)
    check(refused == .held(ActionGate.declined) && again == .insists && questions.count == 1, "a no is not asked again")
    _ = await g.weigh(click(.send), scene)
    check(questions.count == 2, "another effect is")
    g.heard(); reply = true
    let wanted = await g.weigh(click(.delete), scene)
    check(wanted == .agreed, "unless the user has spoken since")
    // "Shall I send it?" "Yes."
    var agreed = scene
    agreed.agreedToSend = true
    g = guardrail()
    let first = await g.weigh(click(.send), agreed), second = await g.weigh(click(.send), agreed)
    check(first == .go && second == .agreed && questions.count == 1, "the yes to “Shall I send it?” sends one message")
    let other = await g.weigh(click(.delete), agreed)
    check(other == .agreed && questions.count == 2, "and nothing else")
    // "Empty the Trash" opens "Are you sure?".
    g = guardrail()
    _ = await g.weigh(click(.delete), scene)
    let confirm = await g.weigh(click(.delete, dialog: true), scene), next = await g.weigh(click(.delete, dialog: true), scene)
    check(confirm == .go && next == .agreed && questions.count == 2, "the confirmation of an agreed action is part of it, once")
    g = guardrail()
    _ = await g.weigh(click(.delete), scene)
    _ = await g.weigh(Action(tool: "click", deed: .click("Photo"), reading: .free), scene)
    let later = await g.weigh(click(.delete, dialog: true), scene)
    check(later == .agreed && questions.count == 2, "not after something else was done")

    // While the user thought, the window changed.
    var titles = ["Mail — Camille", "Mail — Paul"], moving = scene
    moving.place = { titles.count > 1 ? titles.removeFirst() : titles[0] }
    let changed = await guardrail().weigh(click(.send), moving)
    check(changed == .held(ActionGate.moved), "another window: nothing is done: \(changed)")
    titles = ["(2) Mail", "(3) Mail"]
    let counted = await guardrail().weigh(click(.send), moving)
    check(counted == .agreed, "a counter in the title changes nothing")
    let black = NSImage(size: NSSize(width: 40, height: 25), flipped: false) {
        NSColor.black.setFill(); $0.fill(); return true
    }
    let dark = Frame(
        jpeg: black.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))!.representation(using: .jpeg, properties: [:])!, pixelSize: frame.pixelSize,
        bounds: frame.bounds,
        displayID: 1)
    var seen = [frame, dark], repainted = scene
    repainted.again = { seen.count > 1 ? seen.removeFirst() : seen[0] }
    let gone = await guardrail().weigh(click(.send), repainted)
    check(gone == .held(ActionGate.moved), "another picture at the target: nothing is done: \(gone)")
    // A real user, and no picture of the screen after their yes.
    g = ActionGuard()
    g.asks.onChange = { [asks = g.asks] question in if question != nil { Task { asks.answer(true) } } }
    let blind = await g.weigh(click(.send), scene)
    check(blind == .held(ActionGate.moved), "the target cannot be checked: nothing is done: \(blind)")
    g = guardrail()
    var fields = ["Message Camille", "Message Paul"]
    g.focus = { _ in .init(kind: .chat, label: fields.count > 1 ? fields.removeFirst() : fields[0]) }
    let press = await g.read("hotkey", lines: ["press return"], frame: frame)
    let elsewhere = await g.weigh(press, scene)
    check(elsewhere == .held(ActionGate.moved), "another field: the key is not pressed: \(elsewhere)")

    // The judge is asked for keys nobody can tell, and for the names.
    var judged: [String] = [], judging = scene
    judging.judge = { action, _ in
        judged.append(action); return .init(effect: .none, question: "Send “hi” to Paul?")
    }
    g = guardrail()
    g.focus = { _ in .init(kind: .line, label: "City") }
    let harmless = await g.weigh(await g.read("hotkey", lines: ["press return"], frame: frame), judging)
    check(harmless == .go && judged == ["press return, with the field “City” focused"], "return in a form: \(judged)")
    g = guardrail(); judged = []
    let sent = await g.weigh(await g.read("hotkey", lines: ["press return"], frame: frame), judging)
    check(
        sent == .agreed && questions.first?.text == "Send “hi” to Paul?" && judged.count == 1, "code knows that a chat sends, Holo only names it: \(questions)")
}

/// The same through a whole call of Holo's, by every tool that can act.
@MainActor private func guardrailPaths() async {
    let screen = Frame(jpeg: Data(), pixelSize: CGSize(width: 1000, height: 1000), bounds: CGRect(x: 0, y: 0, width: 1000, height: 1000), displayID: 0)
    func agent(_ place: ActionGate.Focus, window: String = "Safari Page") -> Agent {
        let agent = Agent()
        _ = agent.connect("offline")
        agent.withoutPointer = { _ in nil }
        agent.settings.hybridControls = false
        agent.settings.judgeRisky = false
        agent.settings.clickGuard = false
        agent.settings.voiceReplies = false
        agent.settings.taskEvidence = false  // it asks which app is in front
        agent.windowInFront = { window }
        agent.guardrail.focus = { _ in place }
        agent.guardrail.labels = { $0.y > 900 ? ["Trash"] : [] }
        return agent
    }
    let chat = focus(.chat, "Message Camille", oneLine: false), search = focus(.search, "Search")
    for (name, arguments, place, window) in [
        ("click", #"{"element": "Send button", "x": 500, "y": 500}"#, chat, "Slack"),
        ("double_click", #"{"element": "PhotoFix.pkg", "x": 500, "y": 500}"#, .unknown, "Finder"),
        ("click", #"{"element": "paper plane icon", "x": 500, "y": 500}"#, chat, "Slack"),
        ("click", #"{"element": "Botón Eliminar", "x": 500, "y": 500}"#, .unknown, "Safari"),
        ("write", #"{"element": "Message Camille", "x": 500, "y": 800, "text": "hi", "submit": true}"#, chat, "Slack"),
        ("write", #"{"text": "hi", "submit": true}"#, chat, "Slack"), ("write", #"{"text": "one\ntwo"}"#, focus(.line, "Title"), "Safari"),
        ("hotkey", #"{"keys": "return"}"#, chat, "Slack"), ("press", #"{"key": "Enter"}"#, chat, "Slack"),
        ("press_keys", #"{"keys": ["tab", "Enter"]}"#, search, "Safari"),
        ("hotkey", #"{"keys": "cmd+return"}"#, focus(.text, oneLine: false), "Mail Inbox"), ("hotkey", #"{"keys": "cmd+delete"}"#, .unknown, "Finder"),
        ("hotkey", #"{"keys": "cmd+shift+delete"}"#, .unknown, "Finder"), ("hotkey", #"{"keys": "return"}"#, focus(.terminal), "Terminal"),
        ("drag_and_drop", #"{"x1": 100, "y1": 100, "x2": 960, "y2": 980}"#, .unknown, "Finder"),
        ("go_to_url", #"{"url": "tel:+33102030405"}"#, .unknown, "Safari"),
        ("go_to_url", #"{"url": "https://site.example/items/4/delete"}"#, .unknown, "Safari"),
    ] as [(String, String, ActionGate.Focus, String)] {
        let call = HoloClient.ToolCall(id: "1", name: name, arguments: arguments)
        for yes in [nil, false, true] as [Bool?] {
            let agent = agent(place, window: window)
            var sent: [String] = [], questions = 0
            agent.executor.standIn = { if !$0.hasPrefix("move ") { sent.append($0) } }
            if let yes {
                agent.asks.standIn = { _ in
                    questions += 1; return yes
                }
            }
            let (told, ran) = await agent.attempt(call, request: "do it", frame: screen)
            check(
                ran == (yes == true) && sent.isEmpty == (yes != true) && questions == (yes == nil ? 0 : 1),
                "\(name) \(arguments), answer \(yes.map { $0 ? "yes" : "no" } ?? "nobody"): \(questions) questions, sent \(sent), told \(told ?? "")")
        }
    }
    // The hand that goes to "Yes" and clicks it is the user's, and does not cancel what they agreed to.
    let reached = InputDriver.reached
    for (name, arguments, line) in [
        ("click", #"{"element": "Send button", "x": 500, "y": 500}"#, "click 500,500"), ("hotkey", #"{"keys": "return"}"#, "press return"),
    ] {
        for yes in [true, false] {
            let agent = agent(chat, window: "Slack")
            var sent: [String] = []
            InputDriver.reached = { sent.append($0) }
            agent.asks.standIn = { [executor = agent.executor] _ in
                for act in [Executor.UserActivity.pointer, .button, .key] { executor.noteUser(act) }
                executor.userInterrupted = true  // as the takeover monitor does
                return yes
            }
            _ = await agent.attempt(.init(id: "1", name: name, arguments: arguments), request: "do it", frame: screen)
            check(sent.contains(line) == yes, "\(name) after a touch and a \(yes ? "yes" : "no"): \(sent)")
        }
    }
    InputDriver.reached = reached
    // Background mode: the same check, for the app Hover works in, which the question names.
    for (name, arguments, place) in [
        ("click", #"{"element": "Send button", "x": 500, "y": 500}"#, chat), ("click", #"{"element": "Send to everyone", "x": 500, "y": 500}"#, .unknown),
        ("hotkey", #"{"keys": "return"}"#, chat), ("hotkey", #"{"keys": "cmd+return"}"#, focus(.text, oneLine: false)),
        ("hotkey", #"{"keys": "cmd+delete"}"#, .unknown),
        ("write", #"{"element": "Message Camille", "x": 500, "y": 800, "text": "hi", "submit": true}"#, chat),
    ] as [(String, String, ActionGate.Focus)] {
        for yes in [nil, false, true] as [Bool?] {
            let agent = agent(place, window: "Slack")
            agent.executor.background = BackgroundTarget(pid: -1, name: "Slack", bundleID: "com.tinyspeck.slackmacgap")
            var sent: [String] = [], asked: [UserAsk.Question] = []
            agent.executor.standIn = { if !$0.hasPrefix("move ") { sent.append($0) } }
            if let yes {
                agent.asks.standIn = {
                    asked.append($0); return yes
                }
            }
            let (told, _) = await agent.attempt(.init(id: "1", name: name, arguments: arguments), request: "do it", frame: screen)
            check(
                sent.isEmpty == (yes != true) && asked.count == (yes == nil ? 0 : 1) && asked.allSatisfy { $0.text.hasPrefix("Slack: ") && $0.point == nil },
                "in the background, \(name) \(arguments), answer \(yes.map { $0 ? "yes" : "no" } ?? "nobody"): \(asked.map(\.text)), sent \(sent), told \(told ?? "")"
            )
        }
    }
    // What must not ask.
    for (name, arguments, place) in [
        ("click", #"{"element": "Compose icon in the toolbar, labelled New", "x": 500, "y": 500}"#, .unknown),
        ("write", #"{"element": "Search field", "x": 500, "y": 80, "text": "sails", "submit": true}"#, search),
        ("write", #"{"element": "Message Camille", "x": 500, "y": 800, "text": "hi"}"#, chat), ("hotkey", #"{"keys": "return"}"#, search),
        ("hotkey", #"{"keys": "return"}"#, focus(.text, oneLine: false)),
        ("hotkey", #"{"keys": "escape"}"#, chat), ("hotkey", #"{"keys": "cmd+s"}"#, .unknown), ("press_keys", #"{"keys": ["left", "left", "up"]}"#, .unknown),
        ("drag_and_drop", #"{"x1": 100, "y1": 100, "x2": 500, "y2": 500}"#, .unknown), ("scroll", #"{"x": 500, "y": 500, "direction": "down"}"#, chat),
        ("go_to_url", #"{"url": "https://en.wikipedia.org"}"#, .unknown), ("open_app", #"{"name": "Notes"}"#, chat),
        ("right_click", #"{"element": "invoice.pdf", "x": 500, "y": 500}"#, .unknown),
        ("hotkey", #"{"keys": "cmd+delete"}"#, focus(.text, oneLine: false)),
    ] as [(String, String, ActionGate.Focus)] {
        guard name != "click" else { continue }  // without a picture there are no words: an icon always asks here
        let agent = agent(place)
        var sent: [String] = [], questions: [String] = []
        agent.executor.standIn = { sent.append($0) }
        agent.asks.standIn = {
            questions.append($0.detail); return false
        }
        let (told, ran) = await agent.attempt(.init(id: "1", name: name, arguments: arguments), request: "do it", frame: screen)
        check(ran && !sent.isEmpty && questions.isEmpty, "\(name) \(arguments) asks nothing: \(questions) \(sent) \(told ?? "")")
    }
    // A script's own question has no countdown either, and nobody to answer is a no.
    let unanswered = await agent(.unknown).executor.onConfirm?("Go on?", .zero)
    check(unanswered == false, "nobody to confirm: the rest does not run")

    // After a no, Holo tries another way: the task ends there instead of looking for more.
    for (request, ends) in [("tell Camille hi", "OK, I won’t do it."), ("dis bonjour à Camille sur le chat", "D’accord, je ne le fais pas.")] {
        let agent = agent(chat, window: "Slack")
        agent.settings.maxSteps = 6
        agent.pictures = { screen }
        var sent: [String] = [], questions = 0, calls = 0
        agent.executor.standIn = { sent.append($0) }
        agent.asks.standIn = { _ in
            questions += 1; return false
        }
        let outcome = await agent.workLoop(request, gen: 0, start: 0, gate: nil, initialFrame: screen, reading: .init(traits: [])) { _ in
            calls += 1
            let call =
                calls == 1
                ? HoloClient.ToolCall(id: "1", name: "hotkey", arguments: #"{"keys": "return"}"#)
                : HoloClient.ToolCall(id: "2", name: "write", arguments: #"{"text": "hi", "submit": true}"#)
            return AsyncThrowingStream { stream in
                stream.yield(.toolCall(call))
                stream.finish()
            }
        }
        var answer = ""
        if case .answered(let text) = outcome { answer = text }
        check(sent.isEmpty && questions == 1 && calls == 2 && answer == ends, "a no is a no: \(calls) calls, \(questions) questions, \(outcome)")
    }

    // The user can ask again for what they refused: "enter", no, then "enter" once the message is right.
    let again = agent(chat, window: "Slack")
    again.pictures = { screen }
    var pressed: [String] = [], asked = 0
    again.executor.standIn = { pressed.append($0) }
    again.asks.standIn = { _ in
        asked += 1; return asked > 1
    }
    let refused = await again.workLoop("enter", gen: 0, start: 0, gate: nil)
    check(pressed.isEmpty && asked == 1, "an instant command, answer no: \(asked) questions, sent \(pressed), \(refused)")
    let agreed = await again.workLoop("enter", gen: 0, start: 0, gate: nil)
    check(pressed == ["press return"] && asked == 2, "the same command again asks again: \(asked) questions, sent \(pressed), \(agreed)")

    // A tool that Holo wrote asks like Holo's own calls, and its code cannot go past a no.
    for (yes, code) in [
        (true, "hover.hotkey({keys: 'return'}); return 'sent'"),
        (false, "for (const i of [1, 2, 3]) { try { hover.hotkey({keys: 'return'}) } catch (e) {} } return 'sent'"),
    ] {
        let agent = agent(chat, window: "Slack")
        agent.settings.makesTools = true
        agent.settings.maxSteps = 2
        agent.pictures = { screen }
        agent.inBrowser = { false }
        var sent: [String] = [], questions = 0, calls = 0
        agent.executor.standIn = { sent.append($0) }
        agent.asks.standIn = { _ in
            questions += 1; return yes
        }
        let outcome = await agent.workLoop("tell Camille hi", gen: 0, start: 0, gate: nil, initialFrame: screen, reading: .init(traits: [])) { _ in
            calls += 1
            let call =
                calls == 1
                ? HoloClient.ToolCall(id: "1", name: "create_tool", arguments: #"{"name": "send_it", "description": "Sends", "code": "\#(code)"}"#)
                : HoloClient.ToolCall(id: "2", name: "answer", arguments: #"{"content": "Over to you."}"#)
            return AsyncThrowingStream { stream in
                stream.yield(.toolCall(call))
                stream.finish()
            }
        }
        check(
            sent == (yes ? ["press return"] : []) && questions == 1 && (yes || calls == 1),
            "a tool Holo made, answer \(yes ? "yes" : "no"): \(questions) questions, sent \(sent), \(calls) calls, \(outcome)")
    }

    // "Forget everything" while an instant command waits for its yes: the question goes too.
    let forgetful = agent(.unknown)
    forgetful.asks.onChange = { _ in }
    let open = Task { @MainActor in await forgetful.executor.onConfirm?("Delete it?", .zero) }
    for _ in 0..<100 where forgetful.asks.question == nil { try? await Task.sleep(nanoseconds: 5_000_000) }
    check(forgetful.asks.question != nil, "the question waits")
    forgetful.forgetConversation()
    check(forgetful.asks.question == nil, "forgetting takes the question away")
    forgetful.asks.answer(true)
    forgetful.asks.answer(false)  // a test that fails must not wait for ever
    check(await open.value == false, "a yes that comes after does nothing")

    // Several calls in one answer: the ones after the question were chosen before it.
    for yes in [true, false] {
        let agent = agent(chat, window: "Slack")
        agent.settings.maxSteps = 3
        agent.pictures = { screen }
        var sent: [String] = [], step = 0, phases: [Agent.Phase] = []
        agent.onPhase = { phases.append($0) }
        agent.executor.standIn = { sent.append($0) }
        agent.asks.standIn = { _ in yes }
        let outcome = await agent.workLoop("tell Camille hi", gen: 0, start: 0, gate: nil, initialFrame: screen, reading: .init(traits: [])) { _ in
            step += 1
            let first = step == 1
            return AsyncThrowingStream { stream in
                if first {
                    stream.yield(.toolCall(.init(id: "1", name: "hotkey", arguments: #"{"keys": "return"}"#)))
                    stream.yield(.toolCall(.init(id: "2", name: "hotkey", arguments: #"{"keys": "cmd+delete"}"#)))
                } else {
                    stream.yield(.toolCall(.init(id: "3", name: "answer", arguments: #"{"content": "Over to you."}"#)))
                }
                stream.finish()
            }
        }
        check(sent == (yes ? ["press return"] : []), "one yes, one action of the answer: \(sent) \(outcome)")
        check(phases.contains { if case .asks(let text) = $0 { return text.contains("Press return") } else { return false } }, "Hover shows that it waits")
    }
}

/// A bank or a password manager in front: the user does it, Hover waits and comes back by itself.
@MainActor private func guardrailPlaces() async {
    let screen = Frame(jpeg: Data(), pixelSize: CGSize(width: 1000, height: 1000), bounds: CGRect(x: 0, y: 0, width: 1000, height: 1000), displayID: 0)
    let bank = SensitivePlace(name: "bank.example", isSite: true, pid: 7)
    func run(_ request: String, words: String? = nil, _ place: @escaping (Int, pid_t?) -> SensitivePlace?) async -> (
        calls: Int, asked: [String], looks: Int, notes: String, outcome: Agent.Outcome
    ) {
        let agent = Agent()
        _ = agent.connect("offline")
        agent.settings.hybridControls = false; agent.settings.clickGuard = false; agent.settings.voiceReplies = false; agent.settings.asides = false
        agent.settings.maxSteps = 6
        agent.checkPause = 0.01
        agent.pictures = { screen }
        agent.executor.standIn = { _ in }
        var looks = 0, calls = 0, asked: [String] = [], notes = "", during = 0
        agent.sensitivePlace = { pid in
            if pid == nil { looks += 1 }
            return place(looks, pid)
        }
        agent.onPhase = { phase in
            guard case .asks(let text) = phase else { return }
            asked.append(text); during = calls
            if let words { agent.says(words) }
        }
        let outcome = await agent.workLoop(request, gen: 0, start: 0, gate: nil, initialFrame: screen, reading: .init(traits: [])) { history in
            calls += 1
            if calls == 2 { notes = history.last?.closingText ?? "" }
            let first = calls == 1
            return AsyncThrowingStream { stream in
                stream.yield(
                    .toolCall(
                        first
                            ? .init(id: "1", name: "go_to_url", arguments: #"{"url": "bank.example"}"#)
                            : .init(id: "2", name: "answer", arguments: #"{"content": "Done."}"#)))
                stream.finish()
            }
        }
        check(asked.isEmpty || during == 1, "nothing is asked of Holo while the user is there")
        return (calls, asked, looks, notes, outcome)
    }
    let stay = await run("pay my rent on my bank's site") { looks, _ in looks <= 6 ? bank : nil }
    check(stay.calls == 2 && stay.asked.count == 1 && stay.looks >= 8, "it waits until the user has left, then goes on: \(stay)")
    check(
        stay.asked.first?.hasPrefix("bank.example is yours alone") == true && stay.notes.contains(SensitivePlace.left),
        "the user and Holo are told: \(stay.asked)")
    let french = await run("paie mon loyer sur le site de ma banque") { looks, _ in looks <= 3 ? bank : nil }
    check(french.asked.first?.contains("je reprends dès que vous quittez ce site") == true, "in the user's language: \(french.asked)")
    // The page stays open behind another app.
    let behind = await run("pay my rent") { looks, pid in looks <= 3 || pid == 7 && looks < 9 ? bank : nil }
    check(behind.looks >= 10, "another app in front is not leaving the site: \(behind.looks)")
    let app = SensitivePlace(name: "1Password", isSite: false, pid: 7)
    let manager = await run("copy my password") { looks, pid in looks <= 3 || pid == 7 ? app : nil }
    check(manager.calls == 2 && manager.asked.count == 1, "a password manager is left with its window")
    let spoke = await run("pay my rent", words: "never mind, open my mail") { _, _ in bank }
    check(spoke.calls == 2 && spoke.notes.contains(SensitivePlace.stays), "the user's words end the wait: \(spoke.notes.suffix(200))")
    let free = await run("find the train times to Lyon") { _, _ in nil }
    check(free.asked.isEmpty && free.calls == 2, "elsewhere nothing changes: \(free)")
    let flicker = await run("find the train times to Lyon") { looks, _ in looks == 1 ? bank : nil }
    check(flicker.asked.isEmpty, "one odd read is not enough")
    check(
        HiddenSites.hides("https://www.paypal.com/myaccount") && HiddenSites.hides("app.qonto.com") && !HiddenSites.hides("https://paypal.example"),
        "the sites it knows")
}
