import CHoverWin
import Foundation

// The layers Hover adds to its views, drawn with them.

public typealias CFTimeInterval = Double
public enum CALayerCornerCurve: Sendable { case circular, continuous }
public enum CAShapeLayerLineJoin: Sendable { case miter, round, bevel }

/// Nothing moves by itself here: only what is given to `add`.
public enum CATransaction {
    public static func begin() {}
    public static func commit() {}
    public static func setDisableActions(_ off: Bool) {}
}

public final class CAMediaTimingFunction: @unchecked Sendable {
    private let x1, y1, x2, y2: Double
    public init(controlPoints x1: Float, _ y1: Float, _ x2: Float, _ y2: Float) {
        (self.x1, self.y1, self.x2, self.y2) = (Double(x1), Double(y1), Double(x2), Double(y2))
    }
    func callAsFunction(_ x: Double) -> Double {
        func bezier(_ a: Double, _ b: Double, _ t: Double) -> Double { 3 * a * t * (1 - t) * (1 - t) + 3 * b * t * t * (1 - t) + t * t * t }
        var low = 0.0, high = 1.0
        for _ in 0..<24 {
            let middle = (low + high) / 2
            if bezier(x1, x2, middle) < x { low = middle } else { high = middle }
        }
        return bezier(y1, y2, low)
    }
}

public final class CABasicAnimation {
    let key: String
    public var fromValue: Any?, toValue: Any?, duration: CFTimeInterval = 0.25, repeatCount: Float = 1, timingFunction: CAMediaTimingFunction?
    var began = 0.0
    public init(keyPath: String) { key = keyPath }
    /// How far it is, nil once it is over.
    var progress: Double? {
        let past = ProcessInfo.processInfo.systemUptime - began
        guard duration > 0, past < duration * Double(repeatCount) else { return nil }
        let k = (past / duration).truncatingRemainder(dividingBy: 1)
        return timingFunction?(k) ?? k * k * (3 - 2 * k)
    }
}

@MainActor open class CALayer {
    public required init() {}

    /// The view that shows it, to draw it again when it changes.
    weak var host: NSView? { didSet { mask?.host = host; sublayers?.forEach { $0.host = host } } }
    func changed() { host?.changed() }

    public var frame = CGRect.zero { didSet { if frame != oldValue { changed() } } }
    public var backgroundColor: CGColor? { didSet { if backgroundColor?.argb() != oldValue?.argb() { changed() } } }
    public var cornerRadius: CGFloat = 0 { didSet { if cornerRadius != oldValue { changed() } } }
    public var cornerCurve = CALayerCornerCurve.circular
    public var masksToBounds = false { didSet { changed() } }
    public var opacity: Float = 1 { didSet { if opacity != oldValue { changed() } } }
    public var isHidden = false { didSet { if isHidden != oldValue { changed() } } }
    public var transform = CATransform3DIdentity { didSet { if transform != oldValue { changed() } } }
    public var sublayerTransform = CATransform3DIdentity { didSet { if sublayerTransform != oldValue { changed() } } }
    /// A CGImage, over the whole layer.
    public var contents: Any? { didSet { changed() } }
    public var contentsScale: CGFloat = 1
    public var shadowColor: CGColor? = CGColor(gray: 0, alpha: 1), shadowOpacity: Float = 0, shadowRadius: CGFloat = 3,
        shadowOffset = CGSize(width: 0, height: -3)
    public var shadowPath: CGPath?
    public var mask: CALayer? { didSet { mask?.host = host; changed() } }
    public private(set) var sublayers: [CALayer]?
    /// It was added after the views of the view that shows it.
    private(set) var isOverViews = false
    public func addSublayer(_ layer: CALayer) {
        layer.host = host
        layer.isOverViews = host?.subviews.isEmpty == false
        sublayers = (sublayers ?? []) + [layer]
        changed()
    }
    public func setAffineTransform(_ t: CGAffineTransform) { transform = CATransform3D(plane: t) }

    // MARK: animations

    private var animations: [String: CABasicAnimation] = [:]
    public func add(_ animation: CABasicAnimation, forKey key: String?) {
        animation.began = ProcessInfo.processInfo.systemUptime
        animations[key ?? animation.key] = animation
        changed()
    }
    public func removeAllAnimations() { animations = [:]; changed() }
    /// The value now of what an animation changes, nil without one.
    fileprivate func moving(_ key: String) -> (from: Any?, to: Any?, k: Double)? {
        guard let (name, animation) = animations.first(where: { $0.value.key == key }) else { return nil }
        guard let k = animation.progress else {
            animations[name] = nil
            return nil
        }
        host?.window?.keepsMoving()
        return (animation.fromValue, animation.toValue, k)
    }
    var shownBackground: CGColor? {
        guard let (from, _, k) = moving("backgroundColor"), let to = backgroundColor else { return backgroundColor }
        guard let from = from as? CGColor else { return to }
        return NSColor(from).blended(withFraction: k, of: NSColor(to))?.cgColor
    }
    fileprivate var shownFrame: CGRect {
        guard let (from, to, k) = moving("position.x") else { return frame }
        func number(_ v: Any?) -> Double { v as? Double ?? (v as? Int).map(Double.init) ?? frame.midX }
        return frame.offsetBy(dx: number(from) + (number(to) - number(from)) * k - frame.midX, dy: 0)
    }
    /// As it is on the screen.
    public func presentation() -> CALayer? {
        let copy = CALayer()
        copy.backgroundColor = shownBackground
        return copy
    }

    // MARK: drawing

    /// Its own place in what holds it.
    fileprivate var place: CGAffineTransform {
        let middle = CGPoint(x: frame.width / 2, y: frame.height / 2)
        return CGAffineTransform(translationX: -middle.x, y: -middle.y).concatenating(transform.plane)
            .concatenating(CGAffineTransform(translationX: frame.minX + middle.x, y: frame.minY + middle.y))
    }
    /// What a shape draws.
    fileprivate var outline: CGPath? { nil }
    fileprivate func paint(_ canvas: Canvas) {
        let bounds = CGRect(origin: .zero, size: frame.size)
        if let color = shownBackground, color.a > 0, !bounds.isEmpty {
            canvas.now.fill = color
            canvas.fill(CGPath(roundedRect: bounds, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil))
        }
        if let image = contents { canvas.image(image as! CGImage, in: bounds) }
    }

    final func render(_ canvas: Canvas) {
        guard !isHidden, opacity > 0.004 else { return }
        canvas.save()
        defer { canvas.restore() }
        canvas.now.place = place.concatenating(canvas.now.place)
        if opacity < 1 { canvas.push(opacity: Double(opacity)) }
        if shadowOpacity > 0, let color = shadowColor, let path = shadowPath ?? outline ?? silhouette {
            canvas.shadow(
                path, CGColor(red: color.r, green: color.g, blue: color.b, alpha: color.a * Double(shadowOpacity)), blur: shadowRadius, offset: shadowOffset)
        }
        paint(canvas)
        sublayers?.forEach { $0.render(canvas) }
        if opacity < 1 { canvas.pop() }
    }

    /// The outline of all the shapes in it, for its shadow.
    private var silhouette: CGPath? {
        if let cast { return cast }
        cast = sublayers?.compactMap { layer -> CGPath? in
            var t = layer.place
            return layer.outline?.copy(using: &t)
        }.reduce(CGPath?.none) { $0?.union($1) ?? $1 }
        return cast
    }
    private var cast: CGPath?

    /// The box of what it draws, once placed.
    final func extent(_ outer: CGAffineTransform) -> CGRect {
        guard !isHidden, opacity > 0.004 else { return .null }
        let place = place.concatenating(outer)
        var box = sublayers?.reduce(CGRect.null) { $0.union($1.extent(place)) } ?? .null
        if backgroundColor != nil || contents != nil { box = box.union(CGRect(origin: .zero, size: frame.size).applying(place)) }
        if let outline { box = box.union(outline.boundingBoxOfPath.applying(place)) }
        guard shadowOpacity > 0, !box.isNull else { return box }
        let reach = (3 * shadowRadius + max(abs(shadowOffset.width), abs(shadowOffset.height))) * place.zoom
        return box.insetBy(dx: -reach, dy: -reach)
    }
}

public final class CAShapeLayer: CALayer {
    public var path: CGPath? { didSet { if path !== oldValue { wide = nil; changed() } } }
    public var fillColor: CGColor? = CGColor(gray: 0, alpha: 1) { didSet { changed() } }
    public var strokeColor: CGColor? { didSet { changed() } }
    public var lineWidth: CGFloat = 1 { didSet { if lineWidth != oldValue { wide = nil; changed() } } }
    public var lineJoin = CAShapeLayerLineJoin.miter
    private var wide: CGPath?

    override var outline: CGPath? {
        guard let path, strokeColor != nil, lineWidth > 0 else { return path }
        if let wide { return wide }
        let pen = path.copy(strokingWithWidth: lineWidth, lineCap: .round, lineJoin: .round, miterLimit: 1)
        let made = fillColor == nil ? pen : path.union(pen)
        wide = made
        return made
    }
    override func paint(_ canvas: Canvas) {
        super.paint(canvas)
        guard let path, !path.isEmpty else { return }
        if let fillColor { canvas.now.fill = fillColor; canvas.fill(path) }
        guard let strokeColor, lineWidth > 0 else { return }
        (canvas.now.stroke, canvas.now.width, canvas.now.round) = (strokeColor, lineWidth, lineJoin == .round)
        canvas.stroke(path)
    }
}

/// Used as a mask only: what it covers shows by its opacity.
open class CAGradientLayer: CALayer {
    public var colors: [Any]? { didSet { changed() } }
    public var locations: [NSNumber]? { didSet { changed() } }
    public var startPoint = CGPoint(x: 0.5, y: 0) { didSet { changed() } }
    public var endPoint = CGPoint(x: 0.5, y: 1) { didSet { changed() } }

    var fade: hv_fade? {
        guard let inks = colors?.compactMap({ $0 as? CGColor }), !inks.isEmpty else { return nil }
        let r = shownFrame
        var f = hv_fade()
        (f.x0, f.y0) = (Float(r.minX + startPoint.x * r.width), Float(r.minY + startPoint.y * r.height))
        (f.x1, f.y1) = (Float(r.minX + endPoint.x * r.width), Float(r.minY + endPoint.y * r.height))
        f.count = Int32(min(8, inks.count))
        withUnsafeMutableBytes(of: &f.at) { at in
            for i in 0..<Int(f.count) {
                at.bindMemory(to: Float.self)[i] = locations.map { i < $0.count ? $0[i].floatValue : 1 } ?? Float(i) / Float(max(1, inks.count - 1))
            }
        }
        withUnsafeMutableBytes(of: &f.alpha) { a in for i in 0..<Int(f.count) { a.bindMemory(to: Float.self)[i] = Float(inks[i].a) } }
        return f
    }
    var cover: CGRect { shownFrame }
}
