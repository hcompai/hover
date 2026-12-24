import Foundation

/// An order or a payment needs the user's own yes, after they heard the total. The judge and the countdown do not
/// replace it: "order what's on this list" asks for the order, but says nothing about its price. A click on a button
/// that orders or pays, and the keys that could press one, wait until Hover has said a total and asked, the user has
/// said yes and nothing else, and the screen still shows that total, not a higher one with a fee added since. There is no
/// setting to turn it off.
enum OrderGate {
    static let clickHeld =
        "✗ Not clicked: this places an order or pays, and only the user can approve that, after they heard the total. Do not "
        + "look for another way. First compare the order with everything the user asked for, and correct what you can. If you "
        + "never saw the list they mean, call answer and ask for it: what is already in the cart is not that list. Otherwise call"
        + " answer: what is missing, replaced or different from the request, then what will be ordered with how many of each, "
        + "from which shop, the total shown on the screen with its fees, the delivery time and address if the page shows them. "
        + "End with the question whether to place the order, with a question mark."
    static let keysHeld =
        "✗ Not pressed: on this page the key could place the order. Click the field or button you need instead. If "
        + "everything is ready, call answer with the total and ask whether to place the order."

    static let totalUnseen =
        "✗ Not pressed: this page does not show the total the user said yes to. If the pointer or an open list covers it, move the pointer "
        + "to an empty place with move_to or close the list, then press again. If the total is another one, call answer: say the new "
        + "total and what changed it, and ask whether to place the order, with a question mark."
    static let unread =
        "✗ Not clicked: the words on this button could not be read, and it could place an order. Look at the new screen, then click again."
    static let sentOnce =
        "✗ Not pressed: an order button was already pressed after the user's yes, and that yes covers one order. Look at the page. If it "
        + "says that the order is placed, call answer and say so. If not, call answer: say what you pressed and what the page shows, give "
        + "the total, and ask whether to place the order, with a question mark."

    private static let orders =
        "place (?:my |the |your |this )?order|order (?:and pay|now)"
        + "|(?:confirm|complete|submit|finali[sz]e) (?:and pay|(?:my |the |your )?(?:order|purchase|payment))"
        + #"|pay (?:now|and order|\d+|eur|usd|gbp)|and pay|commander et payer|payer (?:maintenant|\d+)|et payer"#
        + "|(?:passer|confirmer|valider|finaliser|envoyer) (?:la |ma |votre )?commande"
        + "|(?:confirmer|valider|effectuer) (?:le |mon |votre )?(?:paiement|achat)"
        + "|(?:pay|buy|payer|acheter) (?:with|avec) (?:apple pay|google pay|g ?pay|paypal|shop pay)"
        + "|(?:slide|swipe|glisse[rz]?) (?:to|pour) (?:pay|payer|order|commander)"
    private static let buysNow = "buy (?:it )?now|buy with 1 click|acheter (?:maintenant|cet article|en 1 clic)"
    private static let only = "(?:the )?(?:pay|buy|payer|acheter|regler)(?: button| bouton)?|bouton (?:payer|acheter|regler)"
    private static let others =
        #"\b(?:methods?|moyens?|options?|page|details|history|historique|later|tab|onglet|radio|don t|do not|without|sans)\b"#

    /// The label of a button that places an order or pays. `buys`: also "Buy now", which many shops show on every
    /// product page.
    static func pays(_ label: String?, buys: Bool = true) -> Bool {
        let t = words(label ?? "")
        guard !t.isEmpty, !matches(t, others) else { return false }
        return matches(t, #"\b(?:"# + orders + (buys ? "|" + buysNow : "") + #")\b|^(?:"# + only + ")$")
    }

    private static let mayOrder =
        "^(?:the |bouton )?(?:order|commander|book(?: now| it)?|reserve(?: now)?|reserver|check out now)(?: button)?$"
    /// "Confirm" also closes a pop-up.
    private static let mayEnd =
        "^(?:the |bouton )?(?:confirm|confirmer|finish|complete|terminer|valider"
        + "|(?:confirm|complete|confirmer|valider) (?:my |the |la |ma )?(?:booking|reservation))(?: button)?$"
    private static let maySubscribe =
        #"\b(?:subscribe|start (?:my |your |the )?(?:free )?(?:trial|plan|subscription)|upgrade|go premium|s abonner|je m abonne"#
        + #"|commencer l essai|essai gratuit)\b"#
    /// "Buy gift card" opens a form, and pays in it.
    private static let mayBuy =
        #"^(?:the |bouton )?(?:(?:buy|purchase|acheter) \S|(?:make|send) (?:a |the |my |your )?payment|send (?:money|\d+)|donate"#
        + #"|(?:effectuer|faire) (?:un|le|mon) (?:paiement|don)\b|(?:effectuer|faire|valider|confirmer) (?:un |le |mon )?virement"#
        + #"|envoyer (?:de l argent|\d+))"#
    private static let form = #"\b(?:cancel|annuler|cvv|cvc|card (?:ending|number)|carte (?:se terminant|finissant))\b"#
    private static let payment =
        #"\b(?:card (?:ending|number)|cvv|cvc|visa|mastercard|payment|paypal|apple pay|carte (?:bancaire|se terminant|finissant)"#
        + #"|paiement|moyen de paiement)\b"#
    private static let eachMonth = #"(?:[€$£]|\beur|\busd|\bgbp)[^a-z]{0,12}(?:/|per|a|par)\s?(?:month|mo\b|year|yr|mois|an\b)"#

    /// Words that order or pay on some pages only: `pays(_:shown:)` decides with the text of the screen.
    static func mayPay(_ label: String?) -> Bool {
        let t = words(label ?? "")
        return !matches(t, others) && [mayOrder, mayEnd, maySubscribe, mayBuy].contains { matches(t, $0) }
    }

    /// The same as `pays`, and "Order" or "Book now" where the page shows a total, "Confirm" where it also shows a way to pay,
    /// "Subscribe" where it shows a price per month or year, "Buy gift card" where a form with an amount is open.
    static func pays(_ label: String?, shown: String) -> Bool {
        if pays(label) { return true }
        guard mayPay(label) else { return false }
        let t = words(label ?? ""), page = shown.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        if matches(t, maySubscribe) { return matches(page, eachMonth) }
        if matches(t, mayBuy) {
            return !totals(shown).isEmpty || matches(page, form) && (!amounts(shown).isEmpty || matches(page, #"\b(?:amount|montant)\b"#))
        }
        return !totals(shown, counted: true).isEmpty && (matches(t, mayOrder) || matches(page, payment))
    }

    private static let price: NSRegularExpression? = {
        let currency = #"(?:[€$£¥₹₩円원]|zł|\b(?:euros?|eur|dollars?|usd|pounds?|gbp|francs?|chf|kr|pln)\b)"#
        let number = #"(\d{1,3}(?:[ .,'’\u202F\u00A0]\d{3})+(?:[.,]\d{1,2})?(?!\d)|\d+(?:[.,]\d{1,2})?(?!\d))"#
        return try? NSRegularExpression(pattern: currency + #"\s?"# + number + #"|(?<![\d.,])"# + number + #"\s?"# + currency)
    }()

    /// What the page itself calls the total to pay ("Total €10.98", "Total TTC 10,98 €", "To pay: €10.98"), in cents: no
    /// subtotal, no savings. Text recognition often loses the currency sign: after the label, two decimals are enough.
    /// `counted`: also "Total (3 items) €6.08", which can be a subtotal.
    static func totals(_ shown: String, counted: Bool = false) -> Set<Int> {
        let label =
            #"\b(?:grand |order )?total(?: \(?(?:ttc|due|to pay|incl[^)€$£]{0,20}|a payer|à payer)\)?)?\b|\b(?:to pay|amount due|à payer|montant dû)\b"#
        let bare = #"(?<![\d.,])\d{1,3}(?:[ .,]\d{3})*[.,]\d{2}(?!\d|[.,]\d)"#
        guard let price, let labels = try? NSRegularExpression(pattern: label), let bare = try? NSRegularExpression(pattern: bare) else { return [] }
        let t = shown.lowercased().replacingOccurrences(of: #"\b(sub|sous)[- ]?totale?\b"#, with: "part", options: .regularExpression)
        let all = NSRange(t.startIndex..., in: t)
        return labels.matches(in: t, range: all).reduce(into: []) { found, match in
            let end = match.range.upperBound, rest = NSRange(location: end, length: all.upperBound - end)
            let amounts = [price, bare].compactMap { $0.firstMatch(in: t, range: rest) }
            guard let next = amounts.min(by: { $0.range.location < $1.range.location }), next.range.location - end < 28,
                let between = Range(NSRange(location: end, length: next.range.location - end), in: t), let amount = Range(next.range, in: t),
                !matches(String(t[between]), "sav|discount|points|econom|économ|remise|reduc|réduc" + (counted ? "" : #"|items?\b|articles?\b"#))
            else { return }
            let read = Self.amounts(String(t[amount]))
            found.formUnion(read.isEmpty ? Self.amounts("€" + t[amount]) : read)
        }
    }

    /// The prices in a text, in cents.
    static func amounts(_ text: String) -> Set<Int> {
        guard let price else { return [] }
        let t = text.lowercased()
        return Set(
            price.matches(in: t, range: NSRange(t.startIndex..., in: t)).compactMap { match in
                guard let r = Range(match.range(at: 1), in: t) ?? Range(match.range(at: 2), in: t) else { return nil }
                let parts = t[r].split(whereSeparator: { !$0.isNumber })
                guard let last = parts.last else { return nil }
                let cents = parts.count > 1 && last.count < 3
                let units = Int((cents ? parts.dropLast() : parts[...]).joined()) ?? 0
                return units * 100 + (cents ? (Int(last) ?? 0) * (last.count == 1 ? 10 : 1) : 0)
            })
    }

    /// The words a yes may be made of. Any other one could change the order ("yes, and two bananas").
    private static let plain = Set(
        """
        ok okay alright all right great perfect super yes yeah yep yup sure absolutely definitely certainly of course go ahead for it them \
        do i m am would d like want to me confirm confirmed approve approved place submit the this that my order buy book pay payment \
        purchase please now so well just and you can may let s us thanks thank is fine good correct exactly everything works sounds \
        looks proceed checkout hey holo holoprime hover oui ouais parfait accord vas y va allez allons aller on tu vous peux pouvez je j veux confirme \
        confirmez confirmer c ca est bon tres bien sur valide validez valider commande commandez commander la le ma cette tout toute passe \
        passez passer paye payez paie payer paiement achete achetez acheter reserve reservez reserver fais faites faire lance lancez lancer \
        marche moi pour exact exactement parfaitement absolument evidemment volontiers avec plaisir a fait parti et alors maintenant merci \
        il te plait
        """.split(separator: " ").map(String.init))

    /// Hesitations, and what a recognizer writes for these words.
    private static let heard = [
        (#"\b(?:u+m+|u+h+m*|h+u+m+|h+m+|e+rm?|e+u+h*|heu|a+h+|o+h+|eh|hein|ben|bah|bon(?= (?:oui|ok|d accord|vas y|alors)))\b"#, " "),
        (#"\ba head\b"#, "ahead"), (#"\bgoahead\b"#, "go ahead"), (#"\bcheck out\b"#, "checkout"), (#"\b(?:yea|yeh|yess+|yas)\b"#, "yes"),
        (#"\b(?:vasy|vazy|vasi|va si|va s y|vas i|va zy|va z y)\b"#, "vas y"), (#"\b(?:ces|cest|sait|c et|s est|ses) bon\b"#, "c est bon"),
        (#"\b(?:daccord|dacor|d accor|d accords)\b"#, "d accord"), (#"\b(that|let|it)s\b"#, "$1 s"), (#"\bi([md])\b"#, "i $1"),
        (#"\bcest\b"#, "c est"), (#"\bsil (?=te|vous)"#, "s il "), (#"\b(?:comman?des|comande[sz]?|command)\b"#, "commande"),
        (#"\bfaisle\b"#, "fais le"), (#"\bright away\b"#, "now"), (#"^((?:ok|okay|alright|all right|yes|yeah|sure) )then\b"#, "$1"),
        // "Oui, c'est bon, tu peux commander", "yes, you can place the order".
        (
            #"\b(?:que )?(?:tu peux|vous pouvez) (?:tout |la |le |l |les )?(?:commander|valider|payer|confirmer|acheter|reserver|lancer|y aller"#
                + #"|faire|passer(?: (?:la |ma )?commande)?)\b"#
                + #"|\byou (?:can|may) (?:go ahead|do it|pay|order(?: it)?|buy it|book it|confirm|place (?:it|the order|my order))\b"#, " yes "
        ),
    ]
    private static let saysYes =
        #"\b(?:yes|yeah|yep|yup|(?<!you )sure|absolutely|definitely|certainly|of course|go ahead|go for it|do it|please do|proceed"#
        + "|let s (?:go|order|buy|do it)|i approve|approved|confirm|confirmed|submit (?:it|the order|my order)"
        + "|place (?:it|the order|my order|this order|that order)|(?:order|buy|book|pay) (?:it|them|now|everything|please|all of it)|pay"
        + "|oui|ouais|vas y|allez y|allons y|on y va|c est parti|bien sur|absolument|evidemment|tout a fait|volontiers|avec plaisir"
        + "|je veux bien|fais le|faites le|confirme|confirmez|valide|validez|paye|payez|paie|achete|achetez|reserve|reservez"
        + #"|(?<!\bla )(?<!\bma )(?<!\bcette )commande|commandez|(?:passe|passez|lance|lancez)(?: la| ma)? commande)\b"#
    /// "Okay" alone is a yes. "Okay, thanks" and "C'est bon, merci" may be the end of it.
    private static let okay = #"^(?:ok|okay|alright|all right|d accord|c est bon)\b"#
    private static let ends = #"\b(?:thanks|thank you|merci|that s (?:all|it)|c est tout)\b"#
    /// "Order two" is heard as "order to", "commande sept" as "commande cette", "order ten" as "order then": after such a
    /// verb only words that cannot be a number. Or the words are cut off: "yes, and ...".
    private static let unsure =
        #"\b(?:order|buy|book|commandez?|achetez?|reservez?) (?!(?:it|them|now|everything|all|please|thanks?|and|right|yes|yeah|go|is|looks"#
        + "|hey|hover|holo|holoprime|the|this|that|my|la|le|tout|toute|maintenant|merci|s il|et|vas|c est|est|d accord|parfait|submit|place"
        + #"|confirm)\b)"#
        + #"|\b(?:to|for|on|cette|pour|c est|that s|it s|and|et|the|my|ma|i|je|tu|(?<!thank )you|can|may|want|d|is|est)$"#
    /// A question whose mark was not heard.
    private static let asks = #"^(?!do it)(?:can|may|would|do|is|am|are|you sure|est|peux|pouvez|veux)\b"#

    /// A plain yes, in one word or several, with nothing added or changed: every word is one of `plain`, and one of them
    /// says yes. In doubt it is none, and Holo asks once more.
    /// `plainly`: "okay" alone is not enough.
    static func approves(_ request: String, plainly: Bool = false) -> Bool {
        if !PlainYes.languages(request).isEmpty { return true }
        let t = meant(request).split(separator: " ")
        guard !request.contains("?"), !t.isEmpty, t.allSatisfy({ plain.contains(String($0)) }) else { return false }
        let said = t.joined(separator: " ")
        return !matches(said, asks) && !matches(said, unsure) && (matches(said, saysYes) || !plainly && matches(said, okay) && !matches(said, ends))
    }

    private static func meant(_ request: String) -> String {
        heard.reduce(words(request)) { $0.replacingOccurrences(of: $1.0, with: $1.1, options: .regularExpression) }
    }

    /// A question in French needs its yes in French: "Euh." is sometimes heard as "Yeah.", "Pas encore." as "Let's go."
    /// "Okay" is both. A yes in another language answers a question in that language, or in English.
    static func sameLanguage(_ request: String, as reply: String) -> Bool {
        guard let end = reply.lastIndex(of: "?") else { return true }
        let question = reply[...end].replacingOccurrences(of: #"^(?s:.*)[.!?\n](?!\d)(?=.)"#, with: "", options: .regularExpression)
        if !PlainYes.languages(request).isEmpty { return PlainYes.answers(request, to: question) }
        let french =
            #"\b(?:je|j|vous|voulez|veux|tu|dois|est ce|faut il|votre|la commande|commander?|payer?|paie|paiement|reserver?|acheter?)\b"#
        let yes =
            #"\b(?:oui|ouais|ok|okay|d accord|vas y|allez y|allons y|on y va|c est|bien sur|absolument|evidemment|tout a fait|volontiers"#
            + #"|avec plaisir|je|tu|vous|fais|faites|parfait|tres bien|commande[rz]?|confirme[rz]?|valide[rz]?|paye[rz]?|paie|achete[rz]?"#
            + #"|reserve[rz]?|passe[rz]?|lance[rz]?)\b"#
        return !matches(words(question), french) || matches(words(request), yes) || matches(meant(request), yes)
    }

    /// Hover said a total and asked, the user said yes, and the screen still shows that total. After a fee was added, the
    /// old total still stands on the page as the subtotal: what the page calls the total decides.
    static func approved(reply: String, request: String, shown: String) -> Bool {
        let said = amounts(reply)
        guard reply.contains("?"), let total = said.max(), approves(request) else { return false }
        let named = totals(shown, counted: true)
        if let due = named.max(), due > total { return false }
        // The largest price in the reply can be another one: "€10.98 with delivery, which is free from €60".
        if let due = totals(shown).max() { return said.contains(due) }
        let now = amounts(shown).union(named)
        return now.isEmpty || now.contains(total)
    }

    /// How a line could press a button: with the mouse, at a point or where the pointer is, or with the keys.
    enum Press: Equatable { case mouse(x: Double, y: Double), pointer, keys }

    static func press(_ line: String) -> Press? {
        guard case .success(let command)? = CommandParser.parse(line) else { return nil }
        switch command {
        case .click(let x?, let y?, _, _, _): return .mouse(x: x, y: y)
        case .drag(let x, let y, _, _): return .mouse(x: x, y: y)
        case .click, .hold("left"): return .pointer
        case .press(let keys, _): return keys.contains("return") || keys.contains("enter") || keys == ["space"] ? .keys : nil
        case .hold(let key): return ["return", "enter", "space"].contains(key) ? .keys : nil
        case .type(let text), .typeReplacing(let text), .typeAppending(let text): return text.contains("\n") ? .keys : nil
        case .url(let address): return address.lowercased().hasPrefix("javascript:") ? .keys : nil
        default: return nil
        }
    }

    private static func words(_ text: String) -> String { Agent.normalize(text).folding(options: .diacriticInsensitive, locale: nil) }
    private static func matches(_ t: String, _ pattern: String) -> Bool { t.range(of: pattern, options: .regularExpression) != nil }
}

/// The wait for the user's yes: what they were told last, and which words count as the answer to it.
struct OrderWait {
    /// What the user was told last, or the question about an order that is still open.
    var reply = ""
    private var askedAt: TimeInterval = 0
    /// A question about the order was answered since: "okay" may be for that answer.
    private var explained = false
    /// The button has been pressed. A yes covers one order: the next one needs a new question and a new yes.
    private var sent = false

    private var asks: Bool { reply.contains("?") && !OrderGate.amounts(reply).isEmpty }

    /// Hover's reply to `request`. "How much is delivery?" leaves the question about the order open, unless something was
    /// changed on the screen for it or the reply asks something itself.
    mutating func told(_ text: String, after request: String, changed: Bool, at time: TimeInterval) {
        let text = PlainYes.marked(text)
        if asks, !sent, !changed, !text.contains("?"), Agent.asksQuestion(request) { explained = true; return }
        self = OrderWait()
        reply = text
        askedAt = time
        answersUntil = time + Self.answerWindow
    }

    /// How long the words heard after a question may be the answer to it (s). Later, they are more likely talk in the room.
    static let answerWindow: TimeInterval = 60

    private var answersUntil: TimeInterval = 0

    /// Hover has finished reading its reply aloud: the user could not answer before.
    mutating func readAloud(at time: TimeInterval) { answersUntil = max(answersUntil, time + Self.answerWindow) }

    /// The question Hover asked just before the words begun at `time`, or nil. Never the one a "yes" to somebody else could
    /// answer by placing an order.
    func question(at time: TimeInterval) -> String? {
        guard time >= askedAt, time < answersUntil, ReplyPolicy.asksBack(reply) else { return nil }
        let line = reply.split(whereSeparator: \.isNewline).last { $0.contains("?") }.map(String.init) ?? ""
        if asks, !Self.asksWhich(line) { return nil }
        // In a long reply, the question can come before a list of choices.
        return reply.count > 600 ? line.suffix(200) + "\n…" + reply.suffix(400) : reply
    }

    /// The question about the total of an order, while the words begun at `time` may answer it. Only for a plain yes, with its own check
    /// (UserAsk.isMeant).
    func order(at time: TimeInterval) -> String? {
        guard asks, !sent, time >= askedAt, time < answersUntil, ReplyPolicy.asksBack(reply) else { return nil }
        let line = reply.split(whereSeparator: \.isNewline).last { $0.contains("?") }.map(String.init) ?? ""
        return Self.asksWhich(line) ? nil : String(reply.suffix(400))
    }

    /// "Which one would you like?", which a plain yes does not answer.
    private static func asksWhich(_ line: String) -> Bool {
        let last = line.range(of: #"[^.!?]*\?[^?]*$"#, options: .regularExpression).map { String(line[$0]) } ?? line
        func has(_ pattern: String) -> Bool { last.range(of: "(?i)" + pattern, options: .regularExpression) != nil }
        return has(#"^\W*(?:which|what|when|where|who|how (?:many|much)|quel(?:le)?s?|lequel|laquelle|combien|quand|où|qui)\b"#)
            && !has(#"\b(?:shall|should|can|may) i\b|\bdo you want me\b|\bje\b"#)
    }

    /// The answer to a question asked beside the task. When it asks something back, the next yes may be for that.
    mutating func aside(_ answer: String) { if PlainYes.marked(answer).contains("?") { self = OrderWait() } }

    mutating func pressed() { sent = true }

    /// Why the order must wait, or nil: `said` is a yes, begun after the question, and the screen shows the total they heard.
    func refusal(_ said: String, at time: TimeInterval, shown: String, else held: String) -> String? {
        if sent { return OrderGate.sentOnce }
        guard asks, time >= askedAt, OrderGate.approves(said, plainly: explained), OrderGate.sameLanguage(said, as: reply) else { return held }
        return OrderGate.approved(reply: reply, request: said, shown: shown) ? nil : OrderGate.totalUnseen
    }
}
