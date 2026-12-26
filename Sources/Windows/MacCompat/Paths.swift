import CHoverWin
import Foundation

// The shapes and transforms Hover draws with. Outlines are combined, widened and measured by Direct2D.

public struct CGAffineTransform: Hashable, Sendable {
    public var a = 1.0, b = 0.0, c = 0.0, d = 1.0, tx = 0.0, ty = 0.0
    public static let identity = CGAffineTransform()
    public init() {}
    public init(a: CGFloat, b: CGFloat, c: CGFloat, d: CGFloat, tx: CGFloat, ty: CGFloat) {
        (self.a, self.b, self.c, self.d, self.tx, self.ty) = (a, b, c, d, tx, ty)
    }
    public init(translationX x: CGFloat, y: CGFloat) { (tx, ty) = (x, y) }
    public init(scaleX x: CGFloat, y: CGFloat) { (a, d) = (x, y) }
    public init(rotationAngle t: CGFloat) { (a, b, c, d) = (cos(t), sin(t), -sin(t), cos(t)) }
    /// This one first, then the other.
    public func concatenating(_ t: Self) -> Self {
        Self(
            a: a * t.a + b * t.c, b: a * t.b + b * t.d, c: c * t.a + d * t.c, d: c * t.b + d * t.d, tx: tx * t.a + ty * t.c + t.tx,
            ty: tx * t.b + ty * t.d + t.ty)
    }
    public func translatedBy(x: CGFloat, y: CGFloat) -> Self { Self(translationX: x, y: y).concatenating(self) }
    public func scaledBy(x: CGFloat, y: CGFloat) -> Self { Self(scaleX: x, y: y).concatenating(self) }
    public func rotated(by angle: CGFloat) -> Self { Self(rotationAngle: angle).concatenating(self) }
    /// How much larger things get.
    var zoom: Double { abs(a * d - b * c).squareRoot() }
    /// `y` goes up in what it draws.
    var isUp: Bool { a * d - b * c < 0 }
}
extension CGPoint {
    public func applying(_ t: CGAffineTransform) -> CGPoint { CGPoint(x: x * t.a + y * t.c + t.tx, y: x * t.b + y * t.d + t.ty) }
}
extension CGRect {
    /// The box around it once transformed.
    public func applying(_ t: CGAffineTransform) -> CGRect {
        if isNull { return self }
        let corners = [CGPoint(x: minX, y: minY), CGPoint(x: maxX, y: minY), CGPoint(x: minX, y: maxY), CGPoint(x: maxX, y: maxY)].map { $0.applying(t) }
        let x = corners.map(\.x), y = corners.map(\.y)
        return CGRect(x: x.min()!, y: y.min()!, width: x.max()! - x.min()!, height: y.max()! - y.min()!)
    }
}

/// Only what moves in the plane of the screen.
public struct CATransform3D: Hashable, Sendable {
    var plane = CGAffineTransform.identity
}
public let CATransform3DIdentity = CATransform3D()
public func CATransform3DMakeTranslation(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat) -> CATransform3D {
    CATransform3D(plane: CGAffineTransform(translationX: x, y: y))
}
public func CATransform3DTranslate(_ t: CATransform3D, _ x: CGFloat, _ y: CGFloat, _ z: CGFloat) -> CATransform3D {
    CATransform3D(plane: t.plane.translatedBy(x: x, y: y))
}
public func CATransform3DScale(_ t: CATransform3D, _ x: CGFloat, _ y: CGFloat, _ z: CGFloat) -> CATransform3D {
    CATransform3D(plane: t.plane.scaledBy(x: x, y: y))
}
/// Around the axis that comes out of the screen.
public func CATransform3DRotate(_ t: CATransform3D, _ angle: CGFloat, _ x: CGFloat, _ y: CGFloat, _ z: CGFloat) -> CATransform3D {
    CATransform3D(plane: t.plane.rotated(by: angle * z))
}

public enum CGLineCap: Int32, Sendable { case butt, round, square }
public enum CGLineJoin: Int32, Sendable { case miter, round, bevel }

public class CGPath: @unchecked Sendable {
    fileprivate(set) var verbs: [UInt8] = []
    fileprivate(set) var points: [Float] = []
    /// Where the pen is, and where the figure began.
    fileprivate var pen = CGPoint.zero, start = CGPoint.zero
    private var box: CGRect?
    /// It is only this rectangle: what is painted over a screenshot is filled without Direct2D.
    let plain: (rect: CGRect, radius: Double)?

    fileprivate init() { plain = nil }
    fileprivate init(_ other: CGPath, _ t: CGAffineTransform? = nil) {
        plain = t == nil ? other.plain : nil
        verbs = other.verbs
        points = other.points
        (pen, start) = (other.pen, other.start)
        guard let t else { return }
        points.withUnsafeMutableBufferPointer { p in
            for i in stride(from: 0, to: p.count, by: 2) {
                let q = CGPoint(x: Double(p[i]), y: Double(p[i + 1])).applying(t)
                (p[i], p[i + 1]) = (Float(q.x), Float(q.y))
            }
        }
        (pen, start) = (pen.applying(t), start.applying(t))
    }
    public init(roundedRect r: CGRect, cornerWidth: CGFloat, cornerHeight: CGFloat, transform: UnsafePointer<CGAffineTransform>?) {
        let radius = max(0, min(cornerWidth, cornerHeight, r.width / 2, r.height / 2))
        plain = transform == nil ? (r, radius) : nil
        round(r, radius)
        turn(transform)
    }
    public init(ellipseIn r: CGRect, transform: UnsafePointer<CGAffineTransform>?) {
        plain = nil
        ellipse(r)
        turn(transform)
    }
    public init(rect r: CGRect, transform: UnsafePointer<CGAffineTransform>?) {
        plain = transform == nil ? (r, 0) : nil
        round(r, 0)
        turn(transform)
    }
    private func turn(_ t: UnsafePointer<CGAffineTransform>?) {
        guard let t else { return }
        points = CGPath(self, t.pointee).points
    }

    public var isEmpty: Bool { verbs.isEmpty }
    public var boundingBoxOfPath: CGRect {
        if let box { return box }
        var r: [Float] = [0, 0, 0, 0]
        let found = read { hv_path_bounds($0, &r) }
        let made = found ? CGRect(x: Double(r[0]), y: Double(r[1]), width: Double(r[2] - r[0]), height: Double(r[3] - r[1])) : .null
        box = made
        return made
    }
    public func copy(using t: UnsafePointer<CGAffineTransform>?) -> CGPath? { CGPath(self, t?.pointee) }
    public func copy(strokingWithWidth width: CGFloat, lineCap: CGLineCap, lineJoin: CGLineJoin, miterLimit: CGFloat) -> CGPath {
        Self.made { sink, to in read { hv_path_widen($0, Float(width), lineCap == .round, sink, to) } }
    }
    public func union(_ other: CGPath) -> CGPath {
        if isEmpty { return other }
        if other.isEmpty { return self }
        return Self.made { sink, to in read { a in other.read { hv_path_union(a, $0, sink, to) } } }
    }

    func read<T>(_ body: (hv_path) -> T) -> T {
        verbs.withUnsafeBufferPointer { v in
            points.withUnsafeBufferPointer { p in body(hv_path(verbs: v.baseAddress, count: Int32(v.count), points: p.baseAddress)) }
        }
    }
    private static func made(_ write: (hv_path_sink, UnsafeMutableRawPointer) -> Void) -> CGPath {
        let out = CGPath()
        write(
            { context, verb, points in
                guard let context else { return }
                let out = Swift.Unmanaged<CGPath>.fromOpaque(context).takeUnretainedValue()
                out.verbs.append(verb)
                guard let points else { return }
                for i in 0..<(verb == 2 ? 6 : 2) { out.points.append(points[i]) }
            }, Swift.Unmanaged.passUnretained(out).toOpaque())
        return out
    }

    // MARK: writing

    fileprivate func add(_ verb: UInt8, _ to: [CGPoint]) {
        verbs.append(verb)
        for p in to { points.append(Float(p.x)); points.append(Float(p.y)) }
        if let last = to.last { pen = last }
        if verb == 0 { start = pen }
        if verb == 3 { pen = start }
        box = nil
    }
    fileprivate func append(_ other: CGPath) {
        verbs += other.verbs
        points += other.points
        (pen, start) = (other.pen, other.start)
        box = nil
    }
    fileprivate func round(_ r: CGRect, _ radius: Double) {
        guard radius > 0 else {
            add(0, [CGPoint(x: r.minX, y: r.minY)])
            add(1, [CGPoint(x: r.maxX, y: r.minY)]); add(1, [CGPoint(x: r.maxX, y: r.maxY)]); add(1, [CGPoint(x: r.minX, y: r.maxY)])
            return add(3, [])
        }
        add(0, [CGPoint(x: r.minX + radius, y: r.minY)])
        for (x, y, from) in [
            (r.maxX - radius, r.minY + radius, -0.5), (r.maxX - radius, r.maxY - radius, 0), (r.minX + radius, r.maxY - radius, 0.5),
            (r.minX + radius, r.minY + radius, 1),
        ] { arc(CGPoint(x: x, y: y), radius, from * .pi, (from + 0.5) * .pi) }
        add(3, [])
    }
    fileprivate func ellipse(_ r: CGRect) {
        let k = 0.5522847498, w = r.width / 2, h = r.height / 2, x = r.midX, y = r.midY
        func p(_ dx: Double, _ dy: Double) -> CGPoint { CGPoint(x: x + dx * w, y: y + dy * h) }
        add(0, [p(1, 0)])
        add(2, [p(1, k), p(k, 1), p(0, 1)]); add(2, [p(-k, 1), p(-1, k), p(-1, 0)])
        add(2, [p(-1, -k), p(-k, -1), p(0, -1)]); add(2, [p(k, -1), p(1, -k), p(1, 0)])
        add(3, [])
    }
    /// From one angle to the other, whichever way; a line joins it to what comes before.
    fileprivate func arc(_ c: CGPoint, _ r: Double, _ from: Double, _ to: Double) {
        func p(_ t: Double) -> CGPoint { CGPoint(x: c.x + r * cos(t), y: c.y + r * sin(t)) }
        let first = p(from)
        if verbs.isEmpty || verbs.last == 3 { add(0, [first]) } else if hypot(first.x - pen.x, first.y - pen.y) > 0.0001 { add(1, [first]) }
        let turns = max(1, Int((abs(to - from) / (.pi / 2)).rounded(.up))), step = (to - from) / Double(turns), k = 4 / 3 * tan(step / 4) * r
        for i in 0..<turns {
            let a = from + Double(i) * step, b = a + step, pa = p(a), pb = p(b)
            add(2, [CGPoint(x: pa.x - k * sin(a), y: pa.y + k * cos(a)), CGPoint(x: pb.x + k * sin(b), y: pb.y - k * cos(b)), pb])
        }
    }
}

public final class CGMutablePath: CGPath, @unchecked Sendable {
    public override init() { super.init() }
    public func move(to p: CGPoint) { add(0, [p]) }
    public func addLine(to p: CGPoint) { add(1, [p]) }
    public func addCurve(to p: CGPoint, control1: CGPoint, control2: CGPoint) { add(2, [control1, control2, p]) }
    public func closeSubpath() { add(3, []) }
    public func addPath(_ path: CGPath) { append(path) }
    public func addEllipse(in r: CGRect) { ellipse(r) }
    public func addRoundedRect(in r: CGRect, cornerWidth: CGFloat, cornerHeight: CGFloat) {
        round(r, max(0, min(cornerWidth, cornerHeight, r.width / 2, r.height / 2)))
    }
    /// `clockwise` as Quartz says it, with `y` going up: the angle gets smaller.
    public func addArc(center: CGPoint, radius: CGFloat, startAngle: CGFloat, endAngle: CGFloat, clockwise: Bool) {
        var end = endAngle
        if clockwise { while end > startAngle { end -= 2 * .pi } } else { while end < startAngle { end += 2 * .pi } }
        arc(center, radius, startAngle, end)
    }
}

public final class NSBezierPath {
    public enum LineCapStyle: Sendable { case butt, round, square }
    public enum LineJoinStyle: Sendable { case miter, round, bevel }
    public let path: CGMutablePath
    public var lineWidth: CGFloat = 1, lineCapStyle = LineCapStyle.butt, lineJoinStyle = LineJoinStyle.miter
    /// Kept whole for a picture filled without Direct2D.
    private var only: CGPath?

    public init() { path = CGMutablePath() }
    public convenience init(roundedRect rect: CGRect, xRadius: CGFloat, yRadius: CGFloat) {
        self.init()
        appendRoundedRect(rect, xRadius: xRadius, yRadius: yRadius)
        only = CGPath(roundedRect: rect, cornerWidth: xRadius, cornerHeight: yRadius, transform: nil)
    }
    public convenience init(rect: CGRect) { self.init(roundedRect: rect, xRadius: 0, yRadius: 0) }
    public convenience init(ovalIn rect: CGRect) {
        self.init()
        appendOval(in: rect)
    }
    public func move(to p: CGPoint) { only = nil; path.move(to: p) }
    public func line(to p: CGPoint) { only = nil; path.addLine(to: p) }
    public func close() { path.closeSubpath() }
    public func appendRoundedRect(_ r: CGRect, xRadius: CGFloat, yRadius: CGFloat) {
        only = nil
        path.addRoundedRect(in: r, cornerWidth: xRadius, cornerHeight: yRadius)
    }
    public func appendOval(in r: CGRect) { only = nil; path.addEllipse(in: r) }
    /// Degrees, the angle growing.
    public func appendArc(withCenter c: CGPoint, radius: CGFloat, startAngle: CGFloat, endAngle: CGFloat) {
        only = nil
        path.addArc(center: c, radius: radius, startAngle: startAngle * .pi / 180, endAngle: endAngle * .pi / 180, clockwise: false)
    }
    public func copy() -> Any {
        let out = NSBezierPath()
        out.path.addPath(path)
        (out.only, out.lineWidth, out.lineCapStyle, out.lineJoinStyle) = (only, lineWidth, lineCapStyle, lineJoinStyle)
        return out
    }
    public func fill() {
        NSGraphicsContext.current?.context.addPath(only ?? path)
        NSGraphicsContext.current?.context.fillPath()
    }
    public func stroke() {
        guard let context = NSGraphicsContext.current?.context else { return }
        context.setLineWidth(lineWidth)
        context.setLineCap(lineCapStyle == .round ? .round : .butt)
        context.addPath(path)
        context.strokePath()
    }
}
