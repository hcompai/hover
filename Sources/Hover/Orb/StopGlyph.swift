import AppKit
import DiveKit

/// Stops the task: a white square on a disc, at the end of the orb's first line while a task runs.
final class StopGlyph: HotView {
    static let side: CGFloat = 28

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        wantsLayer = true
        describe(Phrases.shown("Stop the task"))
        toolTip = Phrases.shown("Stop the task")
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 1, alpha: pressed ? 0.34 : hot ? 0.26 : 0.14).setFill()
        NSBezierPath(ovalIn: bounds).fill()
        H.paper.withAlphaComponent(hot ? 1 : 0.85).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 9.5, dy: 9.5), xRadius: 2, yRadius: 2).fill()
    }
}
