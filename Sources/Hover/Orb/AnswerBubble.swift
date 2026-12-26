import AppKit
import DiveKit

/// The answer to the current question, in a drop under the orb. It is written word by word and folds back once there was time
/// to read it; the orb keeps it in its list. The pointer unfolds it, its cross closes it.
@MainActor final class AnswerBubble {
    /// The user closed it.
    var onClose: (() -> Void)?
    /// The last word of a final reply is on screen.
    var onWritten: (() -> Void)?

    private let orb: StatusOrb
    private var shown: (drop: Drop, page: ReplyPage)?
    private var text = ""
    private var final = false
    /// The reply being written when the user closed it: the rest of it stays closed.
    private var closed: String?
    /// What a click on it does. A bubble that offers something gives way to any other.
    private var action: (() -> Void)?
    /// It answers a question asked beside a running task: the task's own progress leaves it up.
    private(set) var aside = false

    var isPreviewing: Bool { shown != nil && !final }
    var isFree: Bool { shown == nil || action != nil }

    init(under orb: StatusOrb) { self.orb = orb }

    /// The parser supplies cumulative prefixes, so a partial escape can be skipped, and finishing never starts the same
    /// sentence a second time. `stays`: a question, until the user answers.
    func update(_ answer: String, final: Bool, aside: Bool = false, stays: Bool = false, action: (() -> Void)? = nil) {
        let reply = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reply.isEmpty else { dismiss(); return }
        if let closed {
            let same = reply.utf8.starts(with: closed.utf8)
            self.closed = same && !final ? closed : nil
            if same { return }
        }
        if self.final || self.aside != aside || !reply.utf8.starts(with: text.utf8) { dismiss() }
        text = reply
        self.final = final
        self.aside = aside
        self.action = action
        let (drop, page) = shown ?? open()
        page.write(reply, complete: final)
        if final { orb.announce(reply) }
        page.action = action == nil ? nil : { [weak self] in self?.press() }
        drop.life = final && !stays ? min(30, 4.5 + CGFloat(reply.count) / 20) : nil
        drop.refresh()
    }

    private func open() -> (drop: Drop, page: ReplyPage) {
        let page = ReplyPage { [weak self] in
            self?.close()
            self?.onClose?()
        }
        page.onWritten = { [weak self, weak page] in
            guard let self, self.shown?.page === page, !self.aside else { return }
            self.onWritten?()
        }
        let drop = orb.hang(page)
        drop.onClick = { [weak self] in self?.press() }
        drop.onEnd = { [weak self] in self?.close() }
        shown = (drop, page)
        return (drop, page)
    }

    private func press() {
        guard let action else { return }
        dismiss()
        action()
    }

    private func close() {
        let rest = final ? nil : text
        dismiss()
        closed = rest
    }

    func dismiss() {
        closed = nil
        shown?.drop.close()
        shown = nil
        text = ""
        final = false
        aside = false
        action = nil
    }

    /// The task moved on: its own answer goes, one given beside it stays for its reading time.
    func taskMoved() {
        if !aside { dismiss() }
    }
}
