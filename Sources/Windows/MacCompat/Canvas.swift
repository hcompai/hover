import CHoverWin
import Foundation

/// What Hover's own windows are drawn with, behind the names of CGContext. One frame at a time, on the main thread.
final class Canvas {
    struct Shadow { var color: CGColor, blur: Double, offset: CGSize }
    struct State {
        var place = CGAffineTransform.identity
        var alpha = 1.0, fill = CGColor(gray: 0, alpha: 1), stroke = CGColor(gray: 0, alpha: 1), width = 1.0, round = false
        var clears = false, shadow: Shadow?
    }
    var now: State
    private var saved: [State] = [], layers: [State] = []
    init(_ place: CGAffineTransform) { now = State(place: place) }

    func save() { saved.append(now) }
    func restore() { if let last = saved.popLast() { now = last } }

    private func ready() {
        let t = now.place
        hv_draw_transform([Float(t.a), Float(t.b), Float(t.c), Float(t.d), Float(t.tx), Float(t.ty)])
    }
    func fill(_ path: CGPath) {
        ready()
        if let s = now.shadow {
            // An offset is upright on the screen, as the letters are.
            path.read {
                hv_draw_shadow(
                    $0, s.color.argb(now.alpha), Float(s.blur / 2), Float(s.offset.width), Float(now.place.isUp ? -s.offset.height : s.offset.height))
            }
        }
        path.read { hv_draw_fill($0, now.fill.argb(now.alpha)) }
    }
    func stroke(_ path: CGPath) {
        ready()
        path.read { now.clears ? hv_draw_erase($0, Float(now.width)) : hv_draw_stroke($0, now.stroke.argb(now.alpha), Float(now.width), now.round) }
    }
    func shadow(_ path: CGPath, _ color: CGColor, blur: Double, offset: CGSize) {
        ready()
        path.read { hv_draw_shadow($0, color.argb(now.alpha), Float(blur), Float(offset.width), Float(now.place.isUp ? -offset.height : offset.height)) }
    }
    func image(_ image: CGImage, in r: CGRect, opacity: Double = 1) {
        save()
        defer { restore() }
        // A picture stays upright.
        if now.place.isUp { now.place = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: r.minY + r.maxY).concatenating(now.place) }
        ready()
        hv_draw_image(
            image.base, Int32(image.width), Int32(image.height), Int32(image.stride), Float(r.minX), Float(r.minY), Float(r.width), Float(r.height),
            Float(opacity * now.alpha))
    }
    /// `at`: the upper left corner of the words.
    func text(_ text: TextLayout, at p: CGPoint, opacity: Double = 1) {
        save()
        defer { restore() }
        if now.place.isUp { now.place = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 2 * p.y).concatenating(now.place) }
        if text.lean != 0 {
            now.place = CGAffineTransform(a: 1, b: 0, c: -text.lean, d: 1, tx: text.lean * (p.y + Double(text.box.baseline)), ty: 0).concatenating(now.place)
        }
        ready()
        hv_text_draw(text.handle, Float(p.x), Float(p.y), Float(opacity * now.alpha))
    }

    func push(clip: CGPath? = nil, opacity: Double = 1, fade: hv_fade? = nil) {
        ready()
        func go(_ outline: UnsafePointer<hv_path>?) {
            if var fade { hv_group_push(outline, Float(opacity), &fade) } else { hv_group_push(outline, Float(opacity), nil) }
        }
        if let clip {
            clip.read { p in withUnsafePointer(to: p) { go($0) } }
        } else {
            go(nil)
        }
    }
    func pop() { hv_group_pop() }

    func beginLayer() {
        push(opacity: now.alpha)
        layers.append(now)
        now.alpha = 1
    }
    func endLayer() {
        pop()
        if let last = layers.popLast() { now = last }
    }

    /// Draws on pixels of its own, BGRA with the top row first and `y` going down.
    static func picture(width: Int, height: Int, _ draw: (CGContext) -> Void) -> CGImage? {
        guard width > 0, height > 0, hv_picture_begin(Int32(width), Int32(height)) else { return nil }
        let store = PixelStore(width: width, height: height), context = CGContext(Canvas(.identity), width: width, height: height)
        context.making { draw(context) }
        return hv_picture_end(store.base) ? CGImage(store) : nil
    }
}
extension CGContext {
    /// Runs with this as the context the drawing code finds.
    func making(_ draw: () -> Void) {
        let before = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: self, flipped: !(canvas?.now.place.isUp ?? true))
        defer { NSGraphicsContext.current = before }
        draw()
    }
}
/// A picture drawn as Hover's windows are, over nothing: for an icon.
public func drawnPicture(width: Int, height: Int, _ draw: (CGContext) -> Void) -> CGImage? { Canvas.picture(width: width, height: height, draw) }

extension CGColor {
    func argb(_ opacity: Double = 1) -> UInt32 {
        func byte(_ v: Double) -> UInt32 { UInt32((min(1, max(0, v)) * 255).rounded()) }
        return byte(a * opacity) << 24 | byte(r) << 16 | byte(g) << 8 | byte(b)
    }
}

// MARK: words

public enum NSLineBreakMode: Sendable { case byWordWrapping, byTruncatingTail, byClipping }
public enum NSTextAlignment: Sendable { case left, center, right }
public final class NSMutableParagraphStyle {
    public var lineBreakMode = NSLineBreakMode.byWordWrapping, alignment = NSTextAlignment.left
    public var minimumLineHeight: CGFloat = 0, maximumLineHeight: CGFloat = 0, lineHeightMultiple: CGFloat = 0
    public init() {}
}
public final class NSShadow {
    public var shadowColor: NSColor? = NSColor(white: 0, alpha: 1.0 / 3), shadowBlurRadius: CGFloat = 0, shadowOffset = CGSize.zero
    public init() {}
    public func set() {
        NSGraphicsContext.current?.context.canvas?.now.shadow = shadowColor.map { .init(color: $0.color, blur: shadowBlurRadius, offset: shadowOffset) }
    }
}
public struct NSStringDrawingOptions: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let usesLineFragmentOrigin = Self(rawValue: 1), usesFontLeading = Self(rawValue: 2), truncatesLastVisibleLine = Self(rawValue: 32)
}

/// Words laid out by DirectWrite.
final class TextLayout {
    let handle: OpaquePointer, box: hv_text_box
    /// How far it leans, for a font without an italic.
    let lean: Double
    /// Its own height: that of the line where the last one is empty.
    var size: CGSize { CGSize(width: Double(box.width), height: Double(box.height)) }

    private init?(_ text: NSAttributedString, width: Double, lines: Int) {
        let whole = Array(text.string.utf16)
        var runs: [hv_run] = [], families: [[UInt16]] = [], lean = 0.0, style: NSMutableParagraphStyle?
        var from = 0
        let shown = whole.isEmpty ? NSAttributedString(string: " ") : text
        while from < shown.length {
            var range = NSRange()
            let a = shown.attributes(at: from, effectiveRange: &range), font = a[.font] as? NSFont ?? .systemFont(ofSize: 12)
            style = style ?? a[.paragraphStyle] as? NSMutableParagraphStyle
            if let slant = a[.obliqueness] as? Double, range.length == shown.length { lean = slant }
            families.append(Array(font.family.utf16) + [0])
            runs.append(
                hv_run(
                    start: Int32(range.location), count: Int32(range.length), family: nil, size: Float(font.size), weight: Float(font.weight),
                    oblique: lean == 0 && a[.obliqueness] != nil, underline: a[.underlineStyle] != nil,
                    color: ((a[.foregroundColor] as? NSColor) ?? .black).color.argb()))
            from = range.upperBound
        }
        // The names stay where they are while DirectWrite reads them.
        let names = families.map { name in
            let p = UnsafeMutablePointer<UInt16>.allocate(capacity: name.count)
            p.initialize(from: name, count: name.count)
            return p
        }
        defer { names.forEach { $0.deallocate() } }
        for i in runs.indices { runs[i].family = UnsafePointer(names[i]) }
        var line = style?.minimumLineHeight ?? 0
        if line == 0, let more = style?.lineHeightMultiple, more > 0, let font = shown.attribute(.font, at: 0, effectiveRange: nil) as? NSFont {
            line = (font.lineHeight * more).rounded()
        }
        let lines = style?.lineBreakMode == .byTruncatingTail ? 1 : lines
        let align: Int32 = style?.alignment == .center ? 1 : style?.alignment == .right ? 2 : 0
        let words = whole.isEmpty ? [32] : whole
        guard let made = hv_text_make(words, Int32(words.count), runs, Int32(runs.count), Float(width), Float(line), Int32(lines), align) else { return nil }
        (handle, box, self.lean) = (made, hv_text_measure(made), lean)
    }
    deinit { hv_text_free(handle) }

    // The same words are drawn frame after frame.
    private struct Key: Hashable { let text: String, looks: [Look], width: Double, lines: Int }
    /// What changes the way some of it is laid out or drawn.
    private struct Look: Hashable {
        let end: Int, font: NSFont?, ink: UInt32, lean: Double?, underlined: Bool, height: CGFloat, more: CGFloat, breaks: NSLineBreakMode?,
            side: NSTextAlignment?
    }
    private static func looks(_ text: NSAttributedString) -> [Look] {
        var out: [Look] = [], from = 0
        while from < text.length {
            var range = NSRange()
            let a = text.attributes(at: from, effectiveRange: &range), style = a[.paragraphStyle] as? NSMutableParagraphStyle
            out.append(
                Look(
                    end: range.upperBound, font: a[.font] as? NSFont, ink: (a[.foregroundColor] as? NSColor)?.color.argb() ?? 0,
                    lean: a[.obliqueness] as? Double, underlined: a[.underlineStyle] != nil, height: style?.minimumLineHeight ?? 0,
                    more: style?.lineHeightMultiple ?? 0, breaks: style?.lineBreakMode, side: style?.alignment))
            from = range.upperBound
        }
        return out
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var kept: [Key: (layout: TextLayout, turn: Int)] = [:]
    nonisolated(unsafe) private static var turn = 0

    /// `width` 0: as wide as it needs. `lines` 0: as many.
    static func of(_ text: NSAttributedString, width: Double = 0, lines: Int = 0) -> TextLayout? {
        lock.withLock {
            turn += 1
            let key = Key(text: text.string, looks: looks(text), width: width, lines: lines)
            if let old = kept[key]?.layout {
                kept[key]?.turn = turn
                return old
            }
            guard let made = TextLayout(text, width: width, lines: lines) else { return nil }
            if kept.count >= 240 { kept = kept.filter { turn - $0.value.turn < 120 } }
            kept[key] = (made, turn)
            return made
        }
    }
}

extension NSAttributedString.Key {
    public static let paragraphStyle = NSAttributedString.Key("NSParagraphStyle"), obliqueness = NSAttributedString.Key("NSObliqueness")
    public static let baselineOffset = NSAttributedString.Key("NSBaselineOffset"), underlineStyle = NSAttributedString.Key("NSUnderline")
    public static let link = NSAttributedString.Key("NSLink")
}
extension NSMutableAttributedString {
    public convenience init() { self.init(string: "") }
}
extension NSAttributedString {
    /// Where some of the words are, once laid out in a width.
    public func boxes(of range: NSRange, width: CGFloat) -> [CGRect] {
        guard let words = TextLayout.of(self, width: width) else { return [] }
        var all = [Float](repeating: 0, count: 4 * 16)
        let n = Int(hv_text_boxes(words.handle, Int32(range.location), Int32(range.length), &all, 16))
        return (0..<n).map { CGRect(x: Double(all[4 * $0]), y: Double(all[4 * $0 + 1]), width: Double(all[4 * $0 + 2]), height: Double(all[4 * $0 + 3])) }
    }
    public func boundingRect(with size: CGSize, options: NSStringDrawingOptions = [], context: Any? = nil) -> CGRect {
        let wide = options.contains(.usesLineFragmentOrigin) && size.width > 0 ? size.width : 0
        return CGRect(origin: .zero, size: TextLayout.of(self, width: wide)?.size ?? .zero)
    }
    /// From the baseline, or from the top of the rectangle with `usesLineFragmentOrigin`.
    public func draw(with r: CGRect, options: NSStringDrawingOptions = [], context: Any? = nil) {
        guard let canvas = NSGraphicsContext.current?.context.canvas else { return }
        let up = canvas.now.place.isUp
        guard options.contains(.usesLineFragmentOrigin) else {
            guard let words = TextLayout.of(self) else { return }
            let rise = Double(words.box.baseline)
            return canvas.text(words, at: CGPoint(x: r.minX, y: r.minY + (up ? rise : -rise)))
        }
        guard var words = TextLayout.of(self, width: r.width) else { return }
        if options.contains(.truncatesLastVisibleLine), words.box.lines > 1, words.size.height > r.height + 1 {
            let line = words.size.height / Double(words.box.lines)
            words = TextLayout.of(self, width: r.width, lines: max(1, Int((r.height + 1) / line))) ?? words
        }
        canvas.text(words, at: CGPoint(x: r.minX, y: up ? r.maxY : r.minY))
    }
}
extension NSString {
    public func boundingRect(with size: CGSize, options: NSStringDrawingOptions = [], attributes: [NSAttributedString.Key: Any]? = nil) -> CGRect {
        NSAttributedString(string: String(describing: self), attributes: attributes).boundingRect(with: size, options: options)
    }
    public func draw(with r: CGRect, options: NSStringDrawingOptions = [], attributes: [NSAttributedString.Key: Any]? = nil) {
        NSAttributedString(string: String(describing: self), attributes: attributes).draw(with: r, options: options)
    }
}

// MARK: lines, one by one

public final class CTTypesetter {
    let text: NSAttributedString
    init(_ text: NSAttributedString) { self.text = text }
}
public func CTTypesetterCreateWithAttributedString(_ text: NSAttributedString) -> CTTypesetter { CTTypesetter(text) }
/// How many characters go on a line of this width, from one of them.
public func CTTypesetterSuggestLineBreak(_ t: CTTypesetter, _ from: Int, _ width: Double) -> Int {
    let rest = t.text.attributedSubstring(from: NSRange(location: from, length: t.text.length - from))
    return TextLayout.of(rest, width: max(1, width)).map { Int(hv_text_line($0.handle, 0)) } ?? rest.length
}
public final class CTLine {
    let layout: TextLayout?
    init(_ text: NSAttributedString) { layout = TextLayout.of(text) }
}
public func CTLineCreateWithAttributedString(_ text: NSAttributedString) -> CTLine { CTLine(text) }
public func CTLineGetOffsetForStringIndex(_ line: CTLine, _ index: Int, _ secondary: UnsafeMutablePointer<CGFloat>?) -> CGFloat {
    guard let layout = line.layout else { return 0 }
    var x: Float = 0, y: Float = 0, height: Float = 0
    hv_text_caret(layout.handle, Int32(index), &x, &y, &height)
    return CGFloat(x)
}

/// Fonts that come with Hover. Before the first words.
public func registerFont(_ file: URL) {
    file.withUnsafeFileSystemRepresentation { path in
        guard let path else { return }
        String(cString: path).withCString(encodedAs: UTF16.self) { hv_fonts_add($0) }
    }
}

extension CGContext {
    /// Draws inside a shape only, and all at one opacity.
    public func group(clip: CGPath? = nil, opacity: CGFloat = 1, _ body: () -> Void) {
        guard let canvas else { return body() }
        canvas.save()
        canvas.push(clip: clip, opacity: opacity)
        body()
        canvas.pop()
        canvas.restore()
    }
    /// Fades from the middle: whole up to `inner`, gone at `outer`.
    public func group(fadingFrom middle: CGPoint, inner: CGFloat, outer: CGFloat, _ body: () -> Void) {
        guard let canvas else { return body() }
        var fade = hv_fade()
        (fade.x0, fade.y0, fade.x1, fade.radial, fade.count) = (Float(middle.x), Float(middle.y), Float(outer), true, 2)
        (fade.at.0, fade.alpha.0, fade.at.1, fade.alpha.1) = (Float(inner / outer), 1, 1, 0)
        canvas.push(fade: fade)
        body()
        canvas.pop()
    }
    public func concatenate(_ t: CGAffineTransform) { if let canvas { canvas.now.place = t.concatenating(canvas.now.place) } }
}
