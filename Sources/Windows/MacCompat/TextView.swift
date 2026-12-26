import CHoverWin
import Foundation
import WinSDK

// A field to type in: DirectWrite places the words, this keeps the caret, the selection and what can be undone.

/// What a key asks of a text, by AppKit's names.
public struct Selector: Hashable, Sendable {
    let name: String
    public static let insertNewline = Self(name: "insertNewline"), cancelOperation = Self(name: "cancelOperation")
    public static let moveUp = Self(name: "moveUp"), moveDown = Self(name: "moveDown"), insertTab = Self(name: "insertTab")
    public static let insertBacktab = Self(name: "insertBacktab")
}

@MainActor public protocol NSTextViewDelegate: AnyObject {
    func textDidChange(_ notification: Notification)
    func textViewDidChangeSelection(_ notification: Notification)
    /// True: it is done.
    func textView(_ view: NSTextView, doCommandBy selector: Selector) -> Bool
}
extension NSTextViewDelegate {
    public func textDidChange(_ notification: Notification) {}
    public func textViewDidChangeSelection(_ notification: Notification) {}
    public func textView(_ view: NSTextView, doCommandBy selector: Selector) -> Bool { false }
}

public final class NSTextContainer {
    public var lineFragmentPadding: CGFloat = 0, widthTracksTextView = false
}
@MainActor public final class NSLayoutManager {
    fileprivate weak var view: NSTextView?
    public func ensureLayout(for container: NSTextContainer) {}
    public func usedRect(for container: NSTextContainer) -> CGRect { CGRect(origin: .zero, size: view?.used ?? .zero) }
}
@MainActor public final class NSTextStorage {
    fileprivate weak var view: NSTextView?
    public func setAttributedString(_ text: NSAttributedString) { view?.replaceAll(text) }
}

open class NSTextView: NSView {
    public convenience init(usingTextLayoutManager: Bool) { self.init(frame: .zero) }
    public override init(frame: CGRect) {
        super.init(frame: frame)
        layoutManager?.view = self
        textStorage?.view = self
    }
    public required init?(coder: NSCoder) { nil }

    public weak var delegate: NSTextViewDelegate?
    public var typingAttributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.black]
    public var defaultParagraphStyle: NSMutableParagraphStyle?
    public var isRichText = false, importsGraphics = false, allowsUndo = false, drawsBackground = true, isEditable = true, isSelectable = true
    public var isVerticallyResizable = false, isHorizontallyResizable = false, textContainerInset = CGSize.zero
    public var isAutomaticQuoteSubstitutionEnabled = false, isAutomaticDashSubstitutionEnabled = false
    public var isAutomaticTextReplacementEnabled = false, isAutomaticSpellingCorrectionEnabled = false
    public enum FocusRingType: Sendable { case `default`, none }
    public var focusRingType = FocusRingType.default, insertionPointColor: NSColor? = .black
    public let textContainer: NSTextContainer? = NSTextContainer(), layoutManager: NSLayoutManager? = NSLayoutManager()
    public let textStorage: NSTextStorage? = NSTextStorage()
    /// One line that never wraps.
    public var isSingleLine = false
    /// A key or a password: dots are shown, and it cannot be copied.
    public var isSecret = false { didSet { layout = nil; changed() } }
    public var selectionColor = NSColor(srgbRed: 0.6, green: 0.36, blue: 0.93, alpha: 0.45)

    open override var isFlipped: Bool { true }
    open override var acceptsFirstResponder: Bool { true }
    open override var cursor: NSCursor { isSelectable ? .iBeam : .arrow }

    // MARK: the words

    private var text = NSMutableAttributedString(string: "")
    private var layout: TextLayout?
    public var string: String { text.string }
    private var count: Int { text.length }
    private var units: NSString { text.string as NSString }

    fileprivate func replaceAll(_ new: NSAttributedString) {
        text = NSMutableAttributedString(attributedString: new)
        (undone, redone) = ([], [])
        set(NSRange(location: min(selection.location, count), length: 0), tell: false)
        relaid()
    }
    /// Another colour for what is typed and for what comes next.
    public func recolor(_ ink: NSColor) {
        func parts(_ c: NSColor?) -> [Double] { c.map { [$0.color.r, $0.color.g, $0.color.b, $0.color.a] } ?? [] }
        guard parts(typingAttributes[.foregroundColor] as? NSColor) != parts(ink) || parts(insertionPointColor) != parts(ink) else { return }
        (typingAttributes[.foregroundColor], insertionPointColor) = (ink, ink)
        text.addAttribute(.foregroundColor, value: ink, range: NSRange(location: 0, length: count))
        layout = nil
        changed()
    }
    /// What is drawn: dots for a secret.
    private var shown: NSAttributedString {
        guard isSecret else { return text }
        return NSAttributedString(string: String(repeating: "•", count: count), attributes: typingAttributes)
    }
    private var laid: TextLayout? {
        if let layout { return layout }
        // An empty last line has the height of the others.
        let words = NSMutableAttributedString(attributedString: shown)
        if words.length == 0 { words.append(NSAttributedString(string: "\u{200B}", attributes: typingAttributes)) }
        layout = TextLayout.of(words, width: isSingleLine ? 0 : max(1, bounds.width - 2 * textContainerInset.width))
        return layout
    }
    fileprivate var used: CGSize { laid?.size ?? .zero }
    private func relaid() {
        layout = nil
        fitHeight()
        changed()
    }
    private func fitHeight() {
        guard isVerticallyResizable else { return }
        let least = (superview as? NSScrollView)?.frame.height ?? 0, height = max(least, used.height + 2 * textContainerInset.height)
        if frame.height != height { frame.size.height = height }
        (superview as? NSScrollView)?.place()
    }
    override func resized() {
        if laidWidth != bounds.width { laidWidth = bounds.width; layout = nil }
        fitHeight()
    }
    private var laidWidth: CGFloat = 0

    // MARK: the caret

    private var selection = NSRange(location: 0, length: 0)
    /// The end of the selection that does not move.
    private var anchor = 0
    private var head: Int { selection.location == anchor ? selection.upperBound : selection.location }
    /// Where the caret was on its line, while it goes from one to the next.
    private var column: CGFloat?

    public func selectedRange() -> NSRange { selection }
    public func setSelectedRange(_ r: NSRange) { anchor = r.location; set(r) }
    private func set(_ r: NSRange, tell: Bool = true) {
        let from = min(max(0, r.location), count), new = NSRange(location: from, length: min(r.length, count - from))
        guard new != selection else { return }
        selection = new
        changed()
        if tell { delegate?.textViewDidChangeSelection(Notification(name: Self.selected, object: self)) }
    }
    private static let selected = Notification.Name("NSTextViewDidChangeSelection"), typed = Notification.Name("NSTextDidChange")

    private func go(to index: Int, extending: Bool) {
        let to = min(max(0, index), count)
        if !extending { anchor = to }
        set(NSRange(location: min(anchor, to), length: abs(to - anchor)))
        scrollRangeToVisible(NSRange(location: to, length: 0))
    }
    /// The caret before a character, in the view.
    private func caret(_ index: Int) -> CGRect {
        guard let laid else { return .zero }
        var x: Float = 0, y: Float = 0, height: Float = 0
        hv_text_caret(laid.handle, Int32(index), &x, &y, &height)
        return CGRect(x: Double(x) + textContainerInset.width - shift, y: Double(y) + textContainerInset.height, width: 0, height: Double(height))
    }
    /// How far a single line went to the left, to show its caret.
    private var shift: CGFloat = 0
    public func scrollRangeToVisible(_ range: NSRange) {
        if isSingleLine {
            let x = caret(range.location).minX + shift, room = bounds.width - 2
            shift = min(max(shift, x - room), x)
            shift = max(0, min(shift, used.width - room))
            return changed()
        }
        guard let scroll = superview as? NSScrollView else { return }
        let line = caret(range.location)
        if line.minY < scroll.offset {
            scroll.offset = line.minY
        } else if line.maxY > scroll.offset + scroll.frame.height {
            scroll.offset = line.maxY - scroll.frame.height
        }
    }
    /// On the screen.
    public func firstRect(forCharacterRange range: NSRange, actualRange: UnsafeMutablePointer<NSRange>?) -> CGRect {
        guard let window else { return .zero }
        return window.convertToScreen(convert(caret(range.location), to: nil))
    }
    private func index(at p: CGPoint) -> Int {
        guard let laid, count > 0 else { return 0 }
        return min(count, Int(hv_text_hit(laid.handle, Float(p.x - textContainerInset.width + shift), Float(p.y - textContainerInset.height))))
    }

    // MARK: changing it

    private struct Step { let text: NSAttributedString, selection: NSRange }
    private var undone: [Step] = [], redone: [Step] = []
    private var typing = false

    private func replace(_ range: NSRange, with new: String, typed: Bool = false) {
        guard isEditable else { return }
        if allowsUndo {
            // Letters typed one after the other go together.
            if !(typed && typing) { undone.append(Step(text: NSAttributedString(attributedString: text), selection: selection)) }
            if undone.count > 100 { undone.removeFirst() }
            redone = []
        }
        typing = typed && new != " "
        text.replaceCharacters(in: range, with: NSAttributedString(string: new, attributes: typingAttributes))
        relaid()
        let to = range.location + (new as NSString).length
        anchor = to
        set(NSRange(location: to, length: 0))
        scrollRangeToVisible(selection)
        delegate?.textDidChange(Notification(name: Self.typed, object: self))
    }
    private func step(from: inout [Step], to: inout [Step]) {
        guard let last = from.popLast() else { return }
        to.append(Step(text: NSAttributedString(attributedString: text), selection: selection))
        text = NSMutableAttributedString(attributedString: last.text)
        typing = false
        relaid()
        anchor = last.selection.location
        set(last.selection)
        scrollRangeToVisible(selection)
        delegate?.textDidChange(Notification(name: Self.typed, object: self))
    }

    override func insert(_ new: String) {
        // Ctrl with a letter is a command; Ctrl+Alt is how some keyboards write "@".
        guard isEditable, GetKeyState(VK_CONTROL) >= 0 || GetKeyState(VK_MENU) < 0 else { return }
        replace(selection, with: new, typed: selection.length == 0)
    }
    public func insertPlain(_ new: String) {
        let clean = isSingleLine ? new.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces) : new
        replace(selection, with: clean.replacingOccurrences(of: "\r\n", with: "\n"))
    }
    public func copy() {
        guard selection.length > 0, !isSecret else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(units.substring(with: selection), forType: .string)
    }
    public func cut() { if !isSecret, selection.length > 0 { copy(); replace(selection, with: "") } }
    public func paste() { if let new = NSPasteboard.general.string(forType: .string) { insertPlain(new) } }
    public func selectAll() { anchor = 0; set(NSRange(location: 0, length: count)) }

    // MARK: keys

    /// The place of the word next to the caret.
    private func word(from i: Int, back: Bool) -> Int {
        // A secret does not say where its words are.
        if isSecret { return back ? 0 : count }
        let space = CharacterSet.whitespacesAndNewlines, all = Array(text.string.utf16)
        func blank(_ k: Int) -> Bool { Unicode.Scalar(all[k]).map(space.contains) ?? false }
        var k = i
        if back {
            while k > 0, blank(k - 1) { k -= 1 }
            while k > 0, !blank(k - 1) { k -= 1 }
        } else {
            while k < all.count, !blank(k) { k += 1 }
            while k < all.count, blank(k) { k += 1 }
        }
        return k
    }
    private func next(_ i: Int, back: Bool) -> Int {
        if back { return i > 0 ? units.rangeOfComposedCharacterSequence(at: i - 1).location : 0 }
        return i < count ? units.rangeOfComposedCharacterSequence(at: i).upperBound : count
    }
    private func line(_ down: Bool) -> Int {
        let now = caret(head), x = column ?? now.minX
        column = x
        let y = down ? now.maxY + now.height / 2 : now.minY - now.height / 2
        if y < 0 { return 0 }
        if y > used.height + textContainerInset.height { return count }
        return index(at: CGPoint(x: x, y: y))
    }
    private func edge(_ end: Bool) -> Int { index(at: CGPoint(x: end ? 100_000 : -1, y: caret(head).midY)) }

    open override func keyDown(with event: NSEvent) {
        let held = event.modifierFlags, shift = held.contains(.shift), control = held.contains(.control) && !held.contains(.option)
        let vertical = [125, 126].contains(event.keyCode)
        if !vertical { column = nil }
        func ask(_ s: Selector) -> Bool { delegate?.textView(self, doCommandBy: s) ?? false }
        switch event.keyCode {
        case 36, 76:
            if shift, !isSingleLine { replace(selection, with: "\n") } else if !ask(.insertNewline), !isSingleLine { replace(selection, with: "\n") }
        case 53: _ = ask(.cancelOperation)
        case 48: _ = ask(shift ? .insertBacktab : .insertTab)
        case 126: if shift || !ask(.moveUp) { go(to: line(false), extending: shift) }
        case 125: if shift || !ask(.moveDown) { go(to: line(true), extending: shift) }
        case 123, 124:
            let back = event.keyCode == 123
            if selection.length > 0, !shift, !control { return go(to: back ? selection.location : selection.upperBound, extending: false) }
            go(to: control ? word(from: head, back: back) : next(head, back: back), extending: shift)
        case 115: go(to: control ? 0 : edge(false), extending: shift)
        case 119: go(to: control ? count : edge(true), extending: shift)
        case 51, 117:
            if shift, event.keyCode == 117 { return cut() }
            let back = event.keyCode == 51
            var range = selection
            if range.length == 0 {
                let to = control ? word(from: head, back: back) : next(head, back: back)
                range = NSRange(location: min(head, to), length: abs(to - head))
            }
            if range.length > 0 { replace(range, with: "") }
        case 114: if shift { paste() } else if control { copy() }
        default: if control { command(event) }
        }
    }
    /// By the letter on the key, wherever the keyboard has it.
    private func command(_ event: NSEvent) {
        switch NSWindow.letter {
        case "A": selectAll()
        case "C": copy()
        case "X": cut()
        case "V": paste()
        case "Z": if event.modifierFlags.contains(.shift) { step(from: &redone, to: &undone) } else { step(from: &undone, to: &redone) }
        case "Y": step(from: &redone, to: &undone)
        default: break
        }
    }

    // MARK: the mouse

    open override func mouseDown(with event: NSEvent) {
        guard isSelectable else { return }
        window?.makeFirstResponder(self)
        let at = index(at: convert(event.locationInWindow, from: nil))
        column = nil
        if event.clickCount > 1 {
            let from = word(from: min(count, at + 1), back: true), to = word(from: at, back: false)
            anchor = min(from, at)
            return set(NSRange(location: min(from, at), length: max(0, to - min(from, at))))
        }
        go(to: at, extending: event.modifierFlags.contains(.shift))
    }
    open override func mouseDragged(with event: NSEvent) {
        if isSelectable { go(to: index(at: convert(event.locationInWindow, from: nil)), extending: true) }
    }
    open override func menu(for event: NSEvent) -> NSMenu? {
        guard isSelectable else { return nil }
        let picked = selection.length > 0 && !isSecret
        let cut = NSMenuItem("Cut", keys: "Ctrl+X") { [weak self] in self?.cut() }, copy = NSMenuItem("Copy", keys: "Ctrl+C") { [weak self] in self?.copy() }
        let paste = NSMenuItem("Paste", keys: "Ctrl+V") { [weak self] in self?.paste() }
        (cut.isEnabled, copy.isEnabled, paste.isEnabled) = (picked && isEditable, picked, isEditable && NSPasteboard.general.string(forType: .string) != nil)
        return NSMenu([cut, copy, paste, .separator(), NSMenuItem("Select All", keys: "Ctrl+A") { [weak self] in self?.selectAll() }])
    }

    /// The window in which an input method shows what is being composed.
    func placeComposition(_ hwnd: HWND) {
        guard let context = ImmGetContext(hwnd), let window else { return }
        defer { ImmReleaseContext(hwnd, context) }
        let at = window.client(convert(caret(head), to: nil))
        var form = COMPOSITIONFORM()
        form.dwStyle = DWORD(CFS_POINT)
        form.ptCurrentPos = POINT(x: LONG(at.x), y: LONG(at.y))
        ImmSetCompositionWindow(context, &form)
    }

    open override func spoken() -> [Spoken] {
        guard !isHidden else { return [] }
        var own = Spoken(isEditable ? .field : .text, isEditable ? accessibleLabel : string, convert(bounds, to: nil))
        own.value = isSecret ? "" : string
        (own.secret, own.focused, own.enabled) = (isSecret, window?.firstResponder === self, isEditable)
        own.focus = { [weak self] in self.map { _ = $0.window?.makeFirstResponder($0) } }
        return [own]
    }

    // MARK: drawing

    open func drawInsertionPoint(in rect: CGRect, color: NSColor, turnedOn: Bool) {
        color.setFill()
        CGRect(x: rect.minX, y: rect.minY, width: 1.5, height: rect.height).fill()
    }
    open override func draw(_ dirtyRect: CGRect) {
        guard let canvas = NSGraphicsContext.current?.context.canvas, let laid else { return }
        if selection.length > 0 {
            var boxes = [Float](repeating: 0, count: 4 * 64)
            let n = Int(hv_text_boxes(laid.handle, Int32(selection.location), Int32(selection.length), &boxes, 64))
            selectionColor.setFill()
            for i in 0..<n {
                CGRect(
                    x: Double(boxes[4 * i]) + textContainerInset.width - shift, y: Double(boxes[4 * i + 1]) + textContainerInset.height,
                    width: Double(boxes[4 * i + 2]),
                    height: Double(boxes[4 * i + 3])
                ).fill()
            }
        }
        canvas.text(laid, at: CGPoint(x: textContainerInset.width - shift, y: textContainerInset.height))
        if window?.isKeyWindow == true, window?.firstResponder === self, selection.length == 0, let ink = insertionPointColor, isEditable {
            drawInsertionPoint(in: caret(head), color: ink, turnedOn: true)
        }
    }
}
