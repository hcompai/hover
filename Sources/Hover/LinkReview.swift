import AppKit
import DiveKit

/// Shows the whole task a link wrote, and who wrote it. Return does nothing: running it takes a click on Run.
@MainActor enum LinkReview {
    static func ask(_ task: LinkTask, _ answered: (Bool) -> Void) { answered(ask(task)) }
    private static func ask(_ task: LinkTask) -> Bool {
        let alert = NSAlert()
        alert.messageText = "A link wrote this task"
        guard !task.tooLong else {
            alert.informativeText = "It is too long to review here (\(task.text.count) characters, at most \(LinkTask.limit)), so Hover did not open it."
            alert.runModal()
            return false
        }
        alert.informativeText = "It comes from a web page or another app, not from you. Read all of it: Hover will do what it says."
        alert.accessoryView = text(task.text)
        let cancel = alert.addButton(withTitle: "Cancel"), run = alert.addButton(withTitle: "Run")
        cancel.keyEquivalent = "\u{1b}"
        run.keyEquivalent = ""
        alert.window.initialFirstResponder = cancel
        // A page can time its link so that a click meant for it lands on Run.
        run.isEnabled = false
        let timer = Timer(timeInterval: 1, repeats: false) { _ in MainActor.assumeIsolated { run.isEnabled = true } }
        RunLoop.main.add(timer, forMode: .common)
        defer { timer.invalidate() }
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn
    }

    static func text(_ task: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: task)
        label.font = .systemFont(ofSize: 13)
        label.isSelectable = true
        let width: CGFloat = 400
        label.preferredMaxLayoutWidth = width
        label.frame = NSRect(
            origin: .zero, size: NSSize(width: width, height: label.sizeThatFits(NSSize(width: width, height: .greatestFiniteMagnitude)).height))
        return label
    }
}
