import AppKit
import DiveKit

/// Where the user types. A sliver with a blinking caret while the pointer is on the orb; a click opens it.
/// Return submits the request, Esc closes the field, and ↑/↓ walk the history.
final class RequestField: Grab, NSTextViewDelegate {
    /// Its own caret: the one of the system neither glides nor shows in a window without the keyboard.
    private final class Text: NSTextView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {}
    }

    var onSubmit: ((String) -> Void)?
    var onCancel: (() -> Void)?
    /// The text changed: its height may have too.
    var onChange: (() -> Void)?

    static let line: CGFloat = 20
    /// A long request wraps and the field grows to this many lines, then the text scrolls.
    static let maxLines = 6
    static let height: CGFloat = 28
    private static let left: CGFloat = 12, top: CGFloat = 4

    private let scroll = NSScrollView()
    private let text = Text(usingTextLayoutManager: false)
    private let fade = Fade()
    private let hint = NSTextField(labelWithString: "")
    private let keys = NSTextField(labelWithString: localWords("⌃⌘H"))
    private let caret = CALayer()
    private var history = Preferences.launcherHistory
    private var historyIndex: Int?

    private let caretX = Spring(0, 0.16, 0.86), caretY = Spring(0, 0.16, 0.86), hinted = Spring(0, 0.4, 1)
    /// Since the caret last moved: it does not blink while it does.
    private var blink: CGFloat = 0

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Self.height / 2; layer?.cornerCurve = .continuous; layer?.masksToBounds = true
        let line = NSMutableParagraphStyle()
        line.minimumLineHeight = Self.line; line.maximumLineHeight = Self.line
        let font = H.sans(14, 500)
        text.typingAttributes = [
            .font: font, .foregroundColor: H.paper, .paragraphStyle: line,
            .baselineOffset: ((Self.line - font.ascender + font.descender) / 2).rounded(.down),
        ]
        text.defaultParagraphStyle = line
        text.isRichText = false; text.importsGraphics = false; text.allowsUndo = true
        text.drawsBackground = false; text.insertionPointColor = .clear; text.focusRingType = .none
        text.textContainerInset = .zero; text.textContainer?.lineFragmentPadding = 0
        text.isVerticallyResizable = true; text.isHorizontallyResizable = false
        text.textContainer?.widthTracksTextView = true
        text.isAutomaticQuoteSubstitutionEnabled = false; text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false; text.isAutomaticSpellingCorrectionEnabled = false
        text.appearance = NSAppearance(named: .darkAqua)
        text.setAccessibilityLabel("Ask Hover")
        text.delegate = self
        scroll.drawsBackground = false; scroll.documentView = text
        scroll.verticalScrollElasticity = .none; scroll.horizontalScrollElasticity = .none
        scroll.wantsLayer = true
        scroll.layer?.mask = fade
        hint.font = H.sans(14, 500); hint.textColor = H.steel
        keys.font = .systemFont(ofSize: 11, weight: .medium); keys.textColor = H.steel
        for view in [hint, keys, scroll] as [NSView] { addSubview(view) }
        caret.backgroundColor = H.Pointer.edge.cgColor; caret.cornerRadius = 1
        layer?.addSublayer(caret)
        // The system draws typed text with its own attributes until it knows better.
        write("")
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: text

    var isEmpty: Bool { text.string.isEmpty }
    var responder: NSView { text }
    var placeholder = "" { didSet { if placeholder != oldValue { hint.stringValue = Phrases.shown(placeholder) } } }

    /// Where a press lands: on the words to place the caret, else on the field, which opens or moves with the orb.
    func target(_ p: NSPoint, typing: Bool) -> NSView { typing && !isEmpty && window?.isKeyWindow == true ? text : self }

    func clear() { write(""); historyIndex = nil }

    private func write(_ words: String) {
        text.textStorage?.setAttributedString(NSAttributedString(string: words, attributes: text.typingAttributes))
        text.setSelectedRange(NSRange(location: (words as NSString).length, length: 0))
        text.scrollRangeToVisible(text.selectedRange())
        blink = 0
        onChange?()
    }

    func textDidChange(_ notification: Notification) { blink = 0; onChange?() }
    func textViewDidChangeSelection(_ notification: Notification) { blink = 0 }

    /// Height the text needs beyond its first line, wrapped at the width of the open field.
    func extra(width: CGFloat) -> CGFloat {
        let inner = width - 2 * Self.left
        if text.frame.width != inner {
            text.setFrameSize(NSSize(width: inner, height: text.frame.height))
            scroll.setFrameSize(NSSize(width: inner, height: scroll.frame.height))
        }
        return CGFloat(min(Self.maxLines, max(1, lines)) - 1) * Self.line
    }

    private var lines: Int {
        guard let layout = text.layoutManager, let container = text.textContainer else { return 1 }
        layout.ensureLayout(for: container)
        return Int((layout.usedRect(for: container).height / Self.line).rounded())
    }

    func textView(_ view: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case .insertNewline:
            let request = view.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !request.isEmpty else { return true }
            history.removeAll { $0 == request }
            history.append(request)
            if history.count > 50 { history.removeFirst(history.count - 50) }
            Preferences.launcherHistory = history
            clear()
            onSubmit?(request)
        case .cancelOperation:
            clear()
            onCancel?()
        // The history starts where the text ends: inside a long request, ↑/↓ move between its lines.
        case .moveUp:
            guard !history.isEmpty, caretIsOnEdgeLine(top: true) else { return false }
            let i = max(0, (historyIndex ?? history.count) - 1)
            historyIndex = i; write(history[i])
        case .moveDown:
            guard let i = historyIndex, caretIsOnEdgeLine(top: false) else { return false }
            historyIndex = i + 1 < history.count ? i + 1 : nil
            write(historyIndex.map { history[$0] } ?? "")
        default: return false
        }
        return true
    }

    private func caretIsOnEdgeLine(top: Bool) -> Bool {
        let edge = NSRange(location: top ? 0 : (text.string as NSString).length, length: 0)
        return abs(place(text.selectedRange()).midY - place(edge).midY) < 2
    }

    /// Where a caret goes, in the field.
    private func place(_ range: NSRange) -> NSRect {
        guard let window else { return .zero }
        let at = NSRange(location: range.location, length: 0)
        return convert(window.convertFromScreen(text.firstRect(forCharacterRange: at, actualRange: nil)), from: nil)
    }

    // MARK: motion

    /// True while something in it still moves on its own.
    func tick(_ dt: CGFloat, typing: Bool, open: Bool) -> Bool {
        hinted.to = open && isEmpty && frame.width > 120 ? 1 : 0
        if !isEmpty { hinted.jump(0) }
        let spot = typing && !isEmpty ? place(text.selectedRange()) : NSRect(x: Self.left, y: Self.top, width: 0, height: Self.line)
        for (spring, to) in [(caretX, spot.minX - Self.left), (caretY, spot.minY - Self.top)] where abs(spring.to - to) > 0.1 {
            spring.to = to; blink = 0
        }
        blink += dt
        return Motion.step([caretX, caretY, hinted], dt)
    }

    /// Lays out what is inside, at the size the orb gave it.
    func arrange(typing: Bool) {
        let narrow = 1 - ramp(bounds.width, 30, 80)
        scroll.frame = NSRect(x: Self.left, y: Self.top, width: scroll.frame.width, height: max(Self.line, bounds.height - 2 * Self.top))
        scroll.alphaValue = ramp(bounds.width, 60, 140)
        let shown = scroll.contentView.bounds
        fade.cut(scroll.bounds.size, above: shown.minY, below: text.frame.height - shown.maxY, clear: 0, whole: 5)
        let k = hinted.x.clamped(0, 1)
        hint.sizeToFit(); keys.sizeToFit()
        hint.setFrameOrigin(NSPoint(x: Self.left + 2 - (1 - k) * 8, y: ((Self.height - hint.frame.height) / 2).rounded()))
        hint.alphaValue = k
        keys.setFrameOrigin(NSPoint(x: bounds.width - 12 - keys.frame.width, y: ((Self.height - keys.frame.height) / 2).rounded()))
        keys.alphaValue = k * 0.8 * ramp(bounds.width, 230, 300)

        // On for half a second, then a soft blink.
        let beat = blink.truncatingRemainder(dividingBy: 1.1)
        let on = beat < 0.55 ? 1 : beat < 0.7 ? 1 - (beat - 0.55) / 0.15 : beat < 0.95 ? 0 : (beat - 0.95) / 0.15
        let wide = 2 * (1 + min(1.2, abs(caretX.v) / 500))
        caret.frame = CGRect(x: Self.left - 1 + caretX.x + 2 * narrow, y: Self.top + 2 + caretY.x, width: wide, height: 16)
        // Without the keyboard, an open field shows that a click gives it.
        let selects = text.selectedRange().length > 0
        caret.opacity = selects ? 0 : typing && window?.isKeyWindow != true ? 0.35 : Float(on)
    }
}
