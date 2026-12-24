import CoreGraphics
import Foundation

/// The question that holds one action until the user answers it. No countdown and no default: the action waits as long as it takes, and
/// nobody to answer is a no.
@MainActor public final class UserAsk {
    public struct Question: Equatable, Sendable {
        /// "Send this email to Camille?"
        public let text: String
        /// "Click on “Send” in Mail".
        public let detail: String
        /// Where it will happen, in desktop points. Nil: nowhere the user can see, or it is not known.
        public let point: CGPoint?
        public let french: Bool
        /// What it would do; nil when nobody could tell.
        public let effect: ActionGate.Effect?

        /// The same question, with something else to say below it.
        public func noting(_ detail: String) -> Self { .init(text: text, detail: detail, point: point, french: french, effect: effect) }
    }
    enum Answer: Equatable, Sendable {
        case yes, no
        /// The user said something else: a correction.
        case words
        /// Nothing shows the question.
        case nobody
    }

    public private(set) var question: Question?
    /// Shows the question, then takes it away (nil).
    public var onChange: ((Question?) -> Void)?
    /// Answers in place of the user. Only for the self-tests and the benches: the app never sets it.
    public var standIn: ((Question) -> Bool)?
    private var continuation: CheckedContinuation<Answer, Never>?

    func ask(_ question: Question) async -> Answer {
        settle(.no)
        if let standIn { return standIn(question) ? .yes : .no }
        guard onChange != nil, !Task.isCancelled else { return .nobody }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                guard !Task.isCancelled else { c.resume(returning: .no); return }
                continuation = c
                self.question = question
                onChange?(question)
            }
        } onCancel: {
            Task { @MainActor in if self.question == question { self.settle(.no) } }
        }
    }

    /// The buttons, and the words that answer.
    public func answer(_ yes: Bool) { settle(yes ? .yes : .no) }
    /// The user's words change the task: the action they were asked about is off.
    func overtaken() { settle(.words) }

    private func settle(_ answer: Answer) {
        guard let waiting = continuation else { return }
        continuation = nil
        question = nil
        onChange?(nil)
        waiting.resume(returning: answer)
    }

    // MARK: words

    /// True for a plain yes, false for a plain no, nil for anything else ("yes, but to Paul" is a correction). "Send it" is a yes to a
    /// question about sending only. A purchase needs a yes as plain as an order's (OrderGate).
    static func reads(_ words: String, to effect: ActionGate.Effect? = nil, question: String = "") -> Bool? {
        let words = words.replacingOccurrences(of: name, with: "", options: [.regularExpression, .caseInsensitive])
        let said = ActionGate.fold(words).trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        let line = said.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
        if no.contains(line) { return false }
        guard !PlainYes.marked(words).contains("?") else { return nil }
        if !PlainYes.languages(words).isEmpty { return PlainYes.answers(words, to: question) ? true : nil }
        if effect == .buy { return OrderGate.approves(words) ? true : nil }
        return yes.contains(line) || effect.flatMap { verbs[$0] }?.contains(line) == true || OrderGate.approves(words) ? true : nil
    }

    private static let yes: Set<String> = [
        "yes", "yes please", "yes do it", "do it", "confirm", "confirmed", "oui", "oui vas y", "je confirme",
        "claro", "adelante", "pode", "certo", "va bene", "genau", "mach das", "doe maar", "jo", "응",  // the others: PlainYes
    ].reduce(into: []) { $0.insert(ActionGate.fold($1)) }
    /// "Delete it" agrees to deleting only.
    private static let verbs: [ActionGate.Effect: Set<String>] = [
        .send: [
            "send it", "yes send it", "send", "yes send", "envoie", "oui envoie", "envoie le", "oui envoie le", "envoyez", "oui envoyez",
        ],
        .delete: [
            "delete it", "yes delete it", "delete them", "yes delete them", "yes delete", "supprime", "oui supprime", "supprime le", "oui supprime le",
            "supprime les", "oui supprime les",
        ],
        .publish: ["post it", "yes post it", "publish it", "yes publish it", "publie", "oui publie", "publie le", "oui publie le"],
    ]
    private static let no: Set<String> = [
        "no", "nope", "no thanks", "no thank you", "don t", "do not", "don t do it", "don t send it", "cancel", "cancel it", "cancel that", "no cancel",
        "not now",
        "no no", "nah", "no stop", "no cancel it", "don t buy it", "no don t buy it", "don t delete it", "no don t delete it", "no don t send it",
        "non non", "non arrete", "non pas ca",
        "never mind", "nevermind", "wait no", "no don t", "non", "non merci", "surtout pas", "annule", "annuler", "non annule", "pas maintenant",
        "laisse tomber", "ne fais pas ca",
        "n envoie pas", "ne l envoie pas", "no gracias", "cancela", "cancelar", "nao", "nao obrigado", "no grazie", "annulla", "nein", "nein danke",
        "abbrechen", "nee", "nee bedankt",
        "annuleer", "nie", "nie dziekuje", "anuluj", "nej", "nej tack", "avbryt", "nei", "nei takk", "nej tak", "annuller", "いいえ", "いや", "だめ", "やめて", "キャンセル",
        "아니요", "아니", "취소",
        "لا", "الغاء", "नही", "नहीं", "मत करो",
    ].reduce(into: []) { $0.insert(ActionGate.fold($1)) }

    private static let name = #"\b(?:hover|holo|holoprime)\b[,.!:]?\s*"#

    /// "Hover, yes": said to Hover, whoever else is in the room.
    static func names(_ words: String) -> Bool { words.range(of: name, options: [.regularExpression, .caseInsensitive]) != nil }

    /// Hands-free, whether a yes heard in the room answers `question`. A yes to a risky action needs more certainty than small talk, whatever
    /// that threshold is. No answer from any model is no yes.
    static func isMeant(
        _ words: String, question: String, app: String?, threshold: Double, client: HoloClient, pool: ModelPool
    ) async -> (yes: Bool, verdict: Decide.Verdict?) {
        if names(words) { return (true, nil) }
        let verdict = try? await Decide.yes(heard(words, question: question, app: app), client: client, pool: pool)
        return (verdict.map { $0.yes >= max(0.5, threshold) } ?? false, verdict)
    }

    /// Said when it could not be sure of a yes.
    static func unsure(french: Bool) -> String {
        french ? "Pas sûr que c’était pour moi. Dites « Hover, oui »." : "Not sure that was for me. Say “Hover, yes”."
    }

    /// Hands-free, the microphone hears the whole room: whether this yes is the answer to that question.
    static func heard(_ words: String, question: String, app: String?) -> String {
        "An assistant operates the user's Mac and has just asked the user, on the screen: “\(question)” It waits for a yes or a no before it goes on."
            + (app.map { "\nThe app in front: \($0)." } ?? "")
            + "\nThe microphone is always on in an open-plan office. It heard: “\(words)”"
            + "\nIs this the user's answer to the assistant, saying yes?"
    }
}
