import CHoverWin
import Foundation

// AppKit's views, as Hover's own windows use them. A change marks its window, which is drawn again once a frame.

@MainActor open class NSResponder {
    init() {}
    open var acceptsFirstResponder: Bool { false }
    open func mouseDown(with event: NSEvent) {}
    open func mouseDragged(with event: NSEvent) {}
    open func mouseUp(with event: NSEvent) {}
    open func rightMouseDown(with event: NSEvent) {}
    open func scrollWheel(with event: NSEvent) {}
    open func mouseMoved(with event: NSEvent) {}
    open func mouseExited() {}
    open func keyDown(with event: NSEvent) {}
    /// Text typed, a character or more.
    func insert(_ text: String) {}
    /// The keyboard came or went.
    func focused(_ on: Bool) {}

    // MARK: for those who cannot see it

    public enum AccessibilityRole: Sendable { case button, group, textField, staticText }
    public private(set) var isAccessible = false, accessibleRole = AccessibilityRole.group, accessibleLabel = ""
    public func setAccessibilityElement(_ on: Bool) { isAccessible = on }
    public func setAccessibilityRole(_ role: AccessibilityRole) { accessibleRole = role }
    public func setAccessibilityLabel(_ label: String) { accessibleLabel = label }
    open func accessibilityPerformPress() -> Bool { false }
}

public final class NSAppearance: @unchecked Sendable {
    public enum Name: Sendable { case aqua, darkAqua }
    public init?(named: Name) {}
}

/// Something a screen reader can read, or press.
@MainActor public struct Spoken {
    public enum Kind: Int32, Sendable { case text = 0, button, toggle, field, link }
    public var kind: Kind, label: String, value = "", rect: CGRect
    public var isOn = false, enabled = true, focused = false, secret = false
    public var press: (() -> Void)?, focus: (() -> Void)?
    /// `rect`: in the window, `y` going up.
    public init(_ kind: Kind, _ label: String, _ rect: CGRect) { (self.kind, self.label, self.rect) = (kind, label, rect) }
}

@MainActor open class NSView: NSResponder {
    public struct AutoresizingMask: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let width = Self(rawValue: 2), height = Self(rawValue: 16)
    }
    public enum WindowOrderingMode: Sendable { case above, below }

    public init(frame: CGRect) {
        self.frame = frame
        super.init()
    }
    public required init?(coder: NSCoder) { nil }
    public convenience override init() { self.init(frame: .zero) }

    // MARK: place

    public var frame: CGRect {
        didSet {
            guard frame != oldValue else { return }
            changed()
            guard frame.size != oldValue.size else { return }
            for view in subviews where !view.autoresizingMask.isEmpty {
                if view.autoresizingMask.contains(.width) { view.frame.size.width += frame.width - oldValue.width }
                if view.autoresizingMask.contains(.height) { view.frame.size.height += frame.height - oldValue.height }
            }
            resized()
        }
    }
    func resized() {}
    public var bounds: CGRect { CGRect(origin: .zero, size: frame.size) }
    public func setFrameOrigin(_ p: CGPoint) { frame.origin = p }
    public func setFrameSize(_ s: CGSize) { frame.size = s }
    public var autoresizingMask: AutoresizingMask = []
    /// `y` goes down in it.
    open var isFlipped: Bool { false }

    /// From its own coordinates to those of what holds it. A window's go up.
    final var toSuperview: CGAffineTransform {
        isFlipped == (superview?.isFlipped ?? false)
            ? CGAffineTransform(translationX: frame.minX, y: frame.minY) : CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: frame.minX, ty: frame.maxY)
    }
    private func toWindow(_ p: CGPoint) -> CGPoint {
        let up = p.applying(toSuperview)
        return superview?.toWindow(up) ?? up
    }
    private func fromWindow(_ p: CGPoint) -> CGPoint {
        let q = superview?.fromWindow(p) ?? p
        return isFlipped == (superview?.isFlipped ?? false)
            ? CGPoint(x: q.x - frame.minX, y: q.y - frame.minY) : CGPoint(x: q.x - frame.minX, y: frame.maxY - q.y)
    }
    /// nil: the window.
    public func convert(_ p: CGPoint, from view: NSView?) -> CGPoint { fromWindow(view?.toWindow(p) ?? p) }
    public func convert(_ p: CGPoint, to view: NSView?) -> CGPoint { view?.fromWindow(toWindow(p)) ?? toWindow(p) }
    public func convert(_ r: CGRect, from view: NSView?) -> CGRect { Self.box(r) { convert($0, from: view) } }
    public func convert(_ r: CGRect, to view: NSView?) -> CGRect { Self.box(r) { convert($0, to: view) } }
    private static func box(_ r: CGRect, _ move: (CGPoint) -> CGPoint) -> CGRect {
        let a = move(r.origin), b = move(CGPoint(x: r.maxX, y: r.maxY))
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: r.width, height: r.height)
    }

    // MARK: the tree

    public private(set) weak var superview: NSView?
    public internal(set) weak var window: NSWindow? {
        didSet {
            guard window !== oldValue else { return }
            subviews.forEach { $0.window = window }
            if window != nil { viewDidChangeBackingProperties() }
        }
    }
    public private(set) var subviews: [NSView] = []
    public func addSubview(_ view: NSView) { addSubview(view, positioned: .above, relativeTo: nil) }
    public func addSubview(_ view: NSView, positioned: WindowOrderingMode, relativeTo other: NSView?) {
        view.removeFromSuperview()
        let at = subviews.firstIndex { $0 === other }
        subviews.insert(view, at: positioned == .above ? at.map { $0 + 1 } ?? subviews.count : at ?? 0)
        view.superview = self
        view.window = window
        changed()
    }
    public func removeFromSuperview() {
        guard let holder = superview else { return }
        holder.subviews.removeAll { $0 === self }
        holder.changed()
        superview = nil
        window = nil
    }
    /// The one under a point of what holds it.
    open func hitTest(_ point: CGPoint) -> NSView? {
        guard !isHidden, frame.contains(point) else { return nil }
        let p = superview.map { convert(point, from: $0) } ?? convert(point, from: nil)
        return subviews.reversed().lazy.compactMap { $0.hitTest(p) }.first ?? self
    }

    open func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
    open func menu(for event: NSEvent) -> NSMenu? { nil }
    open override func scrollWheel(with event: NSEvent) { superview?.scrollWheel(with: event) }
    public var toolTip: String?
    /// The pointer over it.
    open var cursor: NSCursor { .arrow }

    /// What a screen reader finds in it, in the order of reading. A view that says its own name is read whole.
    open func spoken() -> [Spoken] {
        guard !isHidden, alphaValue > 0.3 else { return [] }
        let inside = subviews.flatMap { $0.spoken() }
        guard isAccessible, !accessibleLabel.isEmpty else { return inside }
        var own = Spoken(accessibleRole == .button ? .button : .text, accessibleLabel, convert(bounds, to: nil))
        own.press = { [weak self] in _ = self?.accessibilityPerformPress() }
        return [own] + inside
    }

    // MARK: looks

    public var isHidden = false { didSet { if isHidden != oldValue { changed() } } }
    public var alphaValue: CGFloat = 1 { didSet { if alphaValue != oldValue { changed() } } }
    public var clipsToBounds = false
    public var appearance: NSAppearance?
    public var wantsLayer = false {
        didSet {
            guard wantsLayer, layer == nil else { return }
            layer = CALayer()
            layer?.host = self
        }
    }
    public private(set) var layer: CALayer?
    open func viewDidChangeBackingProperties() {}
    public var needsDisplay = false { didSet { changed() } }
    final func changed() { window?.changed() }

    /// Set when the view draws nothing of its own.
    private var bare: Bool?
    private static var asked = false
    open func draw(_ dirtyRect: CGRect) { Self.asked = true }
    /// The first time, to nothing: a view that says nothing here is only a box.
    private var isBare: Bool {
        if let bare { return bare }
        Self.asked = false
        let before = NSGraphicsContext.current
        NSGraphicsContext.current = nil
        draw(bounds)
        NSGraphicsContext.current = before
        bare = Self.asked
        return Self.asked
    }

    final func render(_ context: CGContext) {
        guard !isHidden, alphaValue > 0.004, let canvas = context.canvas else { return }
        canvas.save()
        defer { canvas.restore() }
        canvas.now.place = toSuperview.concatenating(canvas.now.place)
        let clips = clipsToBounds || layer?.masksToBounds == true, mask = layer?.mask as? CAGradientLayer
        if clips, bounds.isEmpty { return }
        let radius = layer?.cornerRadius ?? 0, grouped = clips || mask != nil || alphaValue < 1
        if grouped {
            let clip =
                clips
                ? CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil) : mask.map { CGPath(rect: $0.cover, transform: nil) }
            canvas.push(clip: clip, opacity: alphaValue, fade: mask?.fade)
        }
        if let layer {
            if let color = layer.shownBackground, color.a > 0 {
                canvas.now.fill = color
                canvas.fill(CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil))
            }
            if let image = layer.contents { canvas.image(image as! CGImage, in: bounds) }
        }
        if !isBare {
            canvas.save()
            context.making { draw(bounds) }
            canvas.restore()
        }
        if let layer { canvas.now.place = layer.sublayerTransform.plane.concatenating(canvas.now.place) }
        for layer in layer?.sublayers ?? [] where !layer.isOverViews { layer.render(canvas) }
        subviews.forEach { $0.render(context) }
        for layer in layer?.sublayers ?? [] where layer.isOverViews { layer.render(canvas) }
        if grouped { canvas.pop() }
    }
    /// The box of what it draws, once placed.
    final func extent(_ outer: CGAffineTransform) -> CGRect {
        guard !isHidden, alphaValue > 0.004 else { return .null }
        let place = toSuperview.concatenating(outer), whole = bounds.applying(place)
        var box = CGRect.null
        if !isBare || layer?.backgroundColor != nil || layer?.contents != nil { box = whole }
        let inner = layer.map { $0.sublayerTransform.plane.concatenating(place) } ?? place
        for layer in layer?.sublayers ?? [] { box = box.union(layer.extent(inner)) }
        for view in subviews { box = box.union(view.extent(inner)) }
        return clipsToBounds || layer?.masksToBounds == true ? box.intersection(whole) : box
    }
}
// MARK: words

/// Words that are only shown, with the clear margin AppKit keeps on each side.
open class NSTextField: NSView {
    private static let margin: CGFloat = 2
    public convenience init(labelWithString text: String) {
        self.init(frame: .zero)
        stringValue = text
        maximumNumberOfLines = 1
        sizeToFit()
    }
    public convenience init(wrappingLabelWithString text: String) {
        self.init(frame: .zero)
        stringValue = text
    }
    open override var isFlipped: Bool { true }
    open override func hitTest(_ point: CGPoint) -> NSView? { nil }

    public var stringValue = "" { didSet { if stringValue != oldValue { changed() } } }
    public var font: NSFont? = .systemFont(ofSize: 13) { didSet { if font != oldValue { changed() } } }
    public var textColor: NSColor? = .white { didSet { changed() } }
    public var alignment = NSTextAlignment.left { didSet { changed() } }
    public var lineBreakMode = NSLineBreakMode.byWordWrapping
    public var maximumNumberOfLines = 0
    public var isSelectable = false

    public var attributedStringValue: NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        return NSAttributedString(
            string: stringValue, attributes: [.font: font ?? .systemFont(ofSize: 13), .foregroundColor: textColor ?? .white, .paragraphStyle: style])
    }
    /// The words once laid out in a width, the margins aside.
    private func layout(_ width: CGFloat) -> TextLayout? {
        // The style is another one each time: what is kept goes by the words, the font and the width.
        let key = Kept(
            text: stringValue, font: font, ink: textColor?.color.argb(), align: alignment,
            width: maximumNumberOfLines == 1 && alignment == .left ? max(1, width) : width)
        if let last, last.key == key { return last.layout }
        let made = TextLayout.of(attributedStringValue, width: key.width, lines: maximumNumberOfLines)
        last = (key, made)
        return made
    }
    private struct Kept: Equatable { let text: String, font: NSFont?, ink: UInt32?, align: NSTextAlignment, width: CGFloat }
    private var last: (key: Kept, layout: TextLayout?)?

    public func sizeToFit() {
        let size = TextLayout.of(attributedStringValue)?.size ?? .zero
        setFrameSize(CGSize(width: size.width.rounded(.up) + 2 * Self.margin, height: size.height.rounded(.up)))
    }
    public struct Cell {
        let field: NSTextField
        @MainActor public func cellSize(forBounds r: CGRect) -> CGSize {
            let size = field.layout(max(1, r.width - 2 * NSTextField.margin))?.size ?? .zero
            return CGSize(width: size.width + 2 * NSTextField.margin, height: size.height)
        }
    }
    public var cell: Cell? { Cell(field: self) }

    open override func spoken() -> [Spoken] {
        isHidden || alphaValue < 0.3 || stringValue.isEmpty ? [] : [Spoken(.text, stringValue, convert(bounds, to: nil))]
    }
    open override func draw(_ dirtyRect: CGRect) {
        guard !stringValue.isEmpty, let canvas = NSGraphicsContext.current?.context.canvas, let words = layout(max(1, bounds.width - 2 * Self.margin)) else {
            return
        }
        canvas.text(words, at: CGPoint(x: Self.margin, y: 0))
    }
}

// MARK: pictures

open class NSImageView: NSView {
    public var image: NSImage? { didSet { changed() } }
    public var contentTintColor: NSColor?
    open override var isFlipped: Bool { true }
    open override func hitTest(_ point: CGPoint) -> NSView? { nil }
    open override func draw(_ dirtyRect: CGRect) {
        guard let image, let canvas = NSGraphicsContext.current?.context.canvas else { return }
        if let glyph = image.glyph {
            let words = NSAttributedString(
                string: glyph,
                attributes: [.font: NSFont(family: symbolFont, size: image.glyphSize, weight: 400), .foregroundColor: contentTintColor ?? .white])
            guard let layout = TextLayout.of(words) else { return }
            return canvas.text(layout, at: CGPoint(x: (bounds.width - layout.size.width) / 2, y: (bounds.height - layout.size.height) / 2))
        }
        if let picture = image.cgImage(forProposedRect: nil, context: nil, hints: nil) { canvas.image(picture, in: bounds) }
    }
}
/// Windows 11's symbols, or the older ones that share their numbers.
public let symbolFont: String = {
    let file = (ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:\\Windows") + "\\Fonts\\SegoeIcons.ttf"
    return FileManager.default.fileExists(atPath: file) ? "Segoe Fluent Icons" : "Segoe MDL2 Assets"
}()
extension NSImage {
    public struct SymbolConfiguration: Sendable {
        let size: CGFloat
        public init(pointSize: CGFloat, weight: NSFont.Weight) { size = pointSize }
    }
    /// Apple's symbols that Hover shows, by the closest of Windows' own.
    public convenience init?(systemSymbolName name: String, accessibilityDescription: String?) {
        let known = [
            "hand.raised.fill": "\u{E71A}", "exclamationmark.triangle.fill": "\u{E7BA}", "mic.fill": "\u{E720}", "checkmark": "\u{E73E}", "xmark": "\u{E711}",
        ]
        guard let glyph = known[name] else { return nil }
        self.init(glyph: glyph, size: 14)
    }
    public func withSymbolConfiguration(_ c: SymbolConfiguration) -> NSImage? { glyph.map { NSImage(glyph: $0, size: c.size) } }
}

// MARK: what is larger than its place

public final class NSClipView {
    fileprivate(set) public var bounds = CGRect.zero
}
open class NSScrollView: NSView {
    public enum Elasticity: Sendable { case automatic, none, allowed }
    public enum ScrollerStyle: Sendable { case legacy, overlay }
    public var drawsBackground = true, verticalScrollElasticity = Elasticity.automatic, horizontalScrollElasticity = Elasticity.automatic
    public var hasVerticalScroller = false, scrollerStyle = ScrollerStyle.overlay
    public let contentView = NSClipView()
    open override var isFlipped: Bool { true }
    private let bar = Bar(frame: .zero)
    private final class Bar: NSView {
        override func draw(_ dirtyRect: CGRect) {
            NSColor(white: 1, alpha: 0.28).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: bounds.width / 2, yRadius: bounds.width / 2).fill()
        }
        override func hitTest(_ point: CGPoint) -> NSView? { nil }
    }

    public var documentView: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            clipsToBounds = true
            guard let documentView else { return }
            addSubview(documentView)
            addSubview(bar)
            place()
        }
    }
    /// How far down it is.
    var offset: CGFloat {
        get { contentView.bounds.minY }
        set { contentView.bounds.origin.y = newValue; place() }
    }
    func place() {
        guard let documentView else { return }
        let most = max(0, documentView.frame.height - frame.height), y = min(max(0, contentView.bounds.minY), most)
        contentView.bounds = CGRect(x: 0, y: y, width: frame.width, height: frame.height)
        if documentView.frame.origin != CGPoint(x: 0, y: -y) { documentView.frame.origin = CGPoint(x: 0, y: -y) }
        bar.isHidden = !hasVerticalScroller || most < 1
        guard !bar.isHidden, documentView.frame.height > 0 else { return }
        let long = max(24, frame.height * frame.height / documentView.frame.height)
        bar.frame = CGRect(x: frame.width - 5, y: (frame.height - long) * y / most, width: 3, height: long)
    }
    override func resized() { place() }
    open override func scrollWheel(with event: NSEvent) {
        offset -= event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 20
    }
}
