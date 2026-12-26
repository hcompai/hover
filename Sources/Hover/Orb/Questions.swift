import AppKit
import DiveKit

/// What waits for the user's yes or no, in a drop under the orb. The keyboard stays with their app, and the agent's own
/// clicks never reach the buttons.
@MainActor final class Questions {
    private let orb: StatusOrb
    private var asked: (drop: Drop, answered: (Bool) -> Void)?
    private var escape: [Any] = []

    init(under orb: StatusOrb) { self.orb = orb }

    /// The question before an action. It stays until the user answers: nothing goes by itself.
    func ask(_ question: UserAsk.Question, answered: @escaping (Bool) -> Void) {
        close()
        orb.announce(question.text)
        asked = (hang(QuestionPage(question) { [weak self] in self?.finish($0) }), answered)
        // Esc cancels, whichever app has the keyboard.
        let pressed: (NSEvent) -> Void = { [weak self] event in
            if event.keyCode == 53 { MainActor.assumeIsolated { self?.finish(false) } }
        }
        escape = [
            NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: pressed),
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) {
                pressed($0); return $0
            },
        ].compactMap { $0 }
    }

    /// The answer given here.
    func finish(_ yes: Bool) {
        let answered = asked?.answered
        close()
        answered?(yes)
    }

    /// Answered elsewhere: by voice, in the text field, or the task is over.
    func close() {
        escape.forEach(NSEvent.removeMonitor)
        escape = []
        asked?.drop.close()
        asked = nil
    }

    /// Shows exactly what is proposed. No answer in two minutes, or the end of the task, is a no.
    func review(
        _ message: String, code: String? = nil, title: String = "Review background action", accept: String = "Run once"
    ) async -> Bool {
        guard !Task.isCancelled else { return false }
        let (answers, answer) = AsyncStream.makeStream(of: Bool.self)
        let drop = hang(ReviewPage(Phrases.shown(title), message: message, code: code, accept: accept) { answer.yield($0) })
        let timeout = DispatchWorkItem { answer.yield(false) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 120, execute: timeout)
        defer { timeout.cancel(); drop.close() }
        for await yes in answers { return yes && !Task.isCancelled }
        return false
    }

    private func hang(_ page: DropPage) -> Drop {
        let drop = orb.hang(page)
        drop.asks = true
        return drop
    }
}
