import CHoverWin
import Foundation

#if os(Linux)
    private typealias Wide = WideText
#else
    private typealias Wide = UTF16
#endif

// CoreGraphics and ImageIO as the shared code uses them: pictures in memory, always BGRA with the top row first.

/// The pixels of a picture, shared between those that show it.
final class PixelStore: @unchecked Sendable {
    let base: UnsafeMutablePointer<UInt8>
    let width: Int, height: Int
    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        base = .allocate(capacity: max(4, width * height * 4))
        base.initialize(repeating: 0, count: max(4, width * height * 4))
    }
    deinit { base.deallocate() }
    var stride: Int { width * 4 }
}

public final class CGImage: @unchecked Sendable {
    let store: PixelStore
    let part: (x: Int, y: Int)
    public let width: Int, height: Int
    init(_ store: PixelStore) { (self.store, part, width, height) = (store, (0, 0), store.width, store.height) }
    private init(_ store: PixelStore, _ x: Int, _ y: Int, _ width: Int, _ height: Int) {
        (self.store, part, self.width, self.height) = (store, (x, y), width, height)
    }
    var base: UnsafeMutablePointer<UInt8> { store.base + (part.y * store.width + part.x) * 4 }
    var stride: Int { store.stride }

    /// Nil when nothing of it is inside.
    public func cropping(to rect: CGRect) -> CGImage? {
        let r = rect.integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !r.isNull, r.width >= 1, r.height >= 1 else { return nil }
        return CGImage(store, part.x + Int(r.minX), part.y + Int(r.minY), Int(r.width), Int(r.height))
    }

    /// Its own pixels, row after row.
    func copied(width: Int? = nil, height: Int? = nil) -> PixelStore {
        let out = PixelStore(width: width ?? self.width, height: height ?? self.height)
        hv_image_scale(base, Int32(self.width), Int32(self.height), Int32(stride), out.base, Int32(out.width), Int32(out.height), Int32(out.stride))
        return out
    }

    static func decode(_ data: Data, side: Int = 0) -> CGImage? {
        var pixels: UnsafeMutablePointer<UInt8>?, w: Int32 = 0, h: Int32 = 0
        let done = data.withUnsafeBytes { hv_image_decode($0.bindMemory(to: UInt8.self).baseAddress, Int32(clamping: $0.count), Int32(side), &pixels, &w, &h) }
        guard done, let pixels else { return nil }
        defer { hv_image_free(pixels) }
        let store = PixelStore(width: Int(w), height: Int(h))
        store.base.update(from: pixels, count: store.stride * store.height)
        return CGImage(store)
    }

    /// From pixels given back by Windows, copied.
    public static func bgra(_ pixels: UnsafePointer<UInt8>, width: Int, height: Int) -> CGImage {
        let store = PixelStore(width: width, height: height)
        store.base.update(from: pixels, count: store.stride * height)
        return CGImage(store)
    }
    public func scaled(toWidth width: Int) -> CGImage { CGImage(copied(width: width, height: max(1, height * width / self.width))) }

    enum Format: Int32 { case jpeg, png, tiff }
    func encode(_ format: Format, quality: Double = 0.8) -> Data? {
        let whole = width == store.width && height == store.height ? store : copied()
        var out: UnsafeMutablePointer<UInt8>?, size: Int32 = 0
        guard hv_image_encode(whole.base, Int32(width), Int32(height), format.rawValue, Float(quality), &out, &size), let out else { return nil }
        defer { hv_image_free(out) }
        return Data(bytes: out, count: Int(size))
    }
}

/// The bytes of a picture.
public final class CGDataProvider {
    let data: Data
    public init?(data: CFData) { self.data = data }
}
public enum CGColorRenderingIntent: Sendable { case defaultIntent }
extension CGImage {
    /// BGRA only, already multiplied by the opacity.
    public convenience init?(
        width: Int, height: Int, bitsPerComponent: Int, bitsPerPixel: Int, bytesPerRow: Int, space: CGColorSpace, bitmapInfo: CGBitmapInfo,
        provider: CGDataProvider, decode: UnsafePointer<CGFloat>?, shouldInterpolate: Bool, intent: CGColorRenderingIntent
    ) {
        guard bitmapInfo.rawValue == CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue, width > 0, height > 0,
            bytesPerRow == width * 4, provider.data.count >= bytesPerRow * height
        else { return nil }
        let store = PixelStore(width: width, height: height)
        provider.data.copyBytes(to: store.base, count: bytesPerRow * height)
        self.init(store)
    }
}

// MARK: colours

public final class CGColorSpace: @unchecked Sendable {
    public static let sRGB = "sRGB" as CFString
    let gray: Bool
    init(gray: Bool) { self.gray = gray }
    public init?(name: CFString) { gray = false }
}
public func CGColorSpaceCreateDeviceGray() -> CGColorSpace { CGColorSpace(gray: true) }
public func CGColorSpaceCreateDeviceRGB() -> CGColorSpace { CGColorSpace(gray: false) }

public enum CGImageAlphaInfo: UInt32, Sendable { case none, premultipliedLast, premultipliedFirst, last, first, noneSkipLast, noneSkipFirst, alphaOnly }
public struct CGBitmapInfo: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let byteOrder32Little = Self(rawValue: 8192), byteOrder32Big = Self(rawValue: 16384)
}
public enum CGBlendMode: Sendable { case normal, clear }
public enum CGInterpolationQuality: Sendable { case `default`, none, low, medium, high }

public final class CGColor: @unchecked Sendable {
    let r, g, b, a: Double
    public init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) { (r, g, b, a) = (red, green, blue, alpha) }
    public convenience init(gray: CGFloat, alpha: CGFloat) { self.init(red: gray, green: gray, blue: gray, alpha: alpha) }
    public convenience init(srgbRed r: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) { self.init(red: r, green: green, blue: blue, alpha: alpha) }
}

// MARK: drawing

/// Its origin is at the bottom left, as on the Mac. A colour context holds BGRA, a grey one a byte a pixel.
public final class CGContext {
    public let width: Int, height: Int, bytesPerRow: Int
    private let gray: Bool, store: PixelStore?
    private let own: UnsafeMutablePointer<UInt8>?, target: UnsafeMutablePointer<UInt8>
    public var interpolationQuality = CGInterpolationQuality.default
    private var fillAlpha = 1.0
    private var fillColor = (r: 0.0, g: 0.0, b: 0.0), strokeColor = (r: 0.0, g: 0.0, b: 0.0), lineWidth = 1.0
    private var zoom = 1.0
    /// The same on both axes, for what is filled and written from then on.
    public func scaleBy(x: CGFloat, y: CGFloat) {
        if let canvas {
            canvas.now.place = canvas.now.place.scaledBy(x: x, y: y)
            return
        }
        (zoom, down) = (zoom * x, y < 0)
    }
    /// With a negative scale, `y` goes down from the top: the one move the shared code makes is to that corner.
    private var down = false
    public func translateBy(x: CGFloat, y: CGFloat) {
        if let canvas {
            canvas.now.place = canvas.now.place.translatedBy(x: x, y: y)
            return
        }
        precondition(x == 0 && y == CGFloat(height), "only to the top left corner")
    }
    private var path: CGMutablePath?, whole: CGPath?
    public func addPath(_ path: CGPath) {
        whole = self.path == nil && whole == nil ? path : nil
        building.addPath(path)
    }
    /// Each pixel takes the colour by how much of it the shape covers.
    public func fillPath() {
        guard let path = whole ?? path else { return }
        (self.path, whole) = (nil, nil)
        if let canvas { return canvas.fill(path) }
        // Pictures are only ever painted over with rectangles.
        guard let (r, round) = path.plain else { return assertionFailure("only a rectangle is filled in a picture") }
        let radius = min(round, r.width / 2, r.height / 2)
        func byte(_ v: Double) -> UInt32 { UInt32((min(1, max(0, v)) * 255).rounded()) }
        let solid = 0xFF00_0000 | byte(fillColor.r) << 16 | byte(fillColor.g) << 8 | byte(fillColor.b)
        func covers(_ x: Double, _ y: Double) -> Bool {
            guard x >= r.minX, x < r.maxX, y >= r.minY, y < r.maxY else { return false }
            let dx = max(r.minX + radius - x, x - (r.maxX - radius), 0), dy = max(r.minY + radius - y, y - (r.maxY - radius), 0)
            return dx * dx + dy * dy <= radius * radius || dx == 0 || dy == 0
        }
        func span(_ from: Double, _ to: Double, _ size: Int) -> Range<Int> {
            let low = min(size, max(0, Int(from.rounded(.down))))
            return low..<max(low, min(size, Int(to.rounded(.up))))
        }
        for row in span(r.minY, r.maxY, height) {
            for x in span(r.minX, r.maxX, width) {
                // Away from the edges and corners, a pixel is wholly in.
                let within =
                    Double(x) >= r.minX && Double(x) + 1 <= r.maxX && Double(row) >= r.minY && Double(row) + 1 <= r.maxY
                    && (Double(x) >= r.minX + radius && Double(x) + 1 <= r.maxX - radius
                        || Double(row) >= r.minY + radius && Double(row) + 1 <= r.maxY - radius)
                if within, fillAlpha == 1 {
                    let y = down ? row : height - 1 - row
                    (target + y * bytesPerRow + x * 4).withMemoryRebound(to: UInt32.self, capacity: 1) { $0.pointee = solid }
                    continue
                }
                var inside = within ? 16 : 0
                if !within { for i in 0..<16 where covers(Double(x) + (Double(i % 4) + 0.5) / 4, Double(row) + (Double(i / 4) + 0.5) / 4) { inside += 1 } }
                guard inside > 0 else { continue }
                let y = down ? row : height - 1 - row, at = target + y * bytesPerRow + x * 4, part = Double(inside) / 16 * fillAlpha
                func mix(_ i: Int, _ to: Double) { at[i] = UInt8((Double(at[i]) * (1 - part) + to * 255 * part).rounded()) }
                mix(0, fillColor.b); mix(1, fillColor.g); mix(2, fillColor.r)
            }
        }
    }

    // MARK: on a window

    let canvas: Canvas?
    init(_ canvas: Canvas, width: Int, height: Int) {
        self.canvas = canvas
        (self.width, self.height, bytesPerRow, gray, store, own) = (width, height, 0, false, nil, nil)
        target = Self.nothing
    }
    nonisolated(unsafe) private static let nothing = UnsafeMutablePointer<UInt8>.allocate(capacity: 4)
    private var building: CGMutablePath {
        if let path { return path }
        let made = CGMutablePath()
        path = made
        return made
    }
    public func saveGState() { canvas?.save() }
    public func restoreGState() { canvas?.restore() }
    /// For what is filled.
    public func setShouldAntialias(_ on: Bool) { canvas?.now.sharp = !on }
    public func setAlpha(_ alpha: CGFloat) { canvas?.now.alpha = alpha }
    public func setLineCap(_ cap: CGLineCap) { canvas?.now.round = cap == .round }
    public func setBlendMode(_ mode: CGBlendMode) { canvas?.now.clears = mode == .clear }
    public func move(to p: CGPoint) { whole = nil; building.move(to: p) }
    public func addLine(to p: CGPoint) { whole = nil; building.addLine(to: p) }
    public func addArc(center: CGPoint, radius: CGFloat, startAngle: CGFloat, endAngle: CGFloat, clockwise: Bool) {
        whole = nil
        building.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: clockwise)
    }
    public func strokePath() {
        guard let path = whole ?? path else { return }
        (self.path, whole) = (nil, nil)
        canvas?.stroke(path)
    }
    public func fillEllipse(in r: CGRect) { canvas?.fill(CGPath(ellipseIn: r, transform: nil)) }
    public func beginTransparencyLayer(auxiliaryInfo: CFDictionary?) { canvas?.beginLayer() }
    public func endTransparencyLayer() { canvas?.endLayer() }

    // MARK: on a picture

    public init?(data: UnsafeMutableRawPointer?, width: Int, height: Int, bitsPerComponent: Int, bytesPerRow: Int, space: CGColorSpace, bitmapInfo: UInt32) {
        guard width > 0, height > 0, width <= 32000, height <= 32000, bitsPerComponent == 8 else { return nil }
        canvas = nil
        self.width = width
        self.height = height
        gray = space.gray
        let row = gray ? width : width * 4
        self.bytesPerRow = bytesPerRow == 0 ? row : bytesPerRow
        guard self.bytesPerRow >= row else { return nil }
        if let data {
            // The caller reads these bytes: only the orders the shared code uses.
            guard gray || bitmapInfo == CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue else { return nil }
            (target, own, store) = (data.assumingMemoryBound(to: UInt8.self), nil, nil)
        } else if gray {
            let made = UnsafeMutablePointer<UInt8>.allocate(capacity: self.bytesPerRow * height)
            made.initialize(repeating: 0, count: self.bytesPerRow * height)
            (target, own, store) = (made, made, nil)
        } else {
            guard self.bytesPerRow == row else { return nil }
            let made = PixelStore(width: width, height: height)
            for i in 0..<width * height { made.base[i * 4 + 3] = 255 }
            (target, own, store) = (made.base, nil, made)
        }
    }
    deinit { own?.deallocate() }

    public var data: UnsafeMutableRawPointer? { UnsafeMutableRawPointer(target) }

    public func draw(_ image: CGImage, in rect: CGRect) {
        if let canvas { return canvas.image(image, in: rect) }
        let r = rect.integral, w = Int(r.width), h = Int(r.height), x0 = Int(r.minX), y0 = height - Int(r.maxY)
        guard w > 0, h > 0, w <= 32000, h <= 32000 else { return }
        let scaled = image.copied(width: w, height: h)
        if gray {
            let flat = UnsafeMutablePointer<UInt8>.allocate(capacity: w * h)
            defer { flat.deallocate() }
            hv_image_gray(scaled.base, Int32(w), Int32(h), Int32(scaled.stride), flat, Int32(w))
            copy(flat, 1, w, h, x0, y0)
        } else {
            copy(scaled.base, 4, w, h, x0, y0)
        }
    }
    private func copy(_ from: UnsafeMutablePointer<UInt8>, _ bytes: Int, _ w: Int, _ h: Int, _ x0: Int, _ y0: Int) {
        let left = max(0, -x0), wide = min(w, width - x0) - left
        guard wide > 0 else { return }
        for y in max(0, -y0)..<max(max(0, -y0), min(h, height - y0)) {
            (target + (y + y0) * bytesPerRow + (left + x0) * bytes).update(from: from + (y * w + left) * bytes, count: wide * bytes)
        }
    }

    public func setFillColor(gray: CGFloat, alpha: CGFloat) { setFillColor(CGColor(gray: gray, alpha: alpha)) }
    public func setFillColor(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
        setFillColor(CGColor(red: red, green: green, blue: blue, alpha: alpha))
    }
    public func setStrokeColor(_ color: CGColor) { strokeColor = (color.r, color.g, color.b); canvas?.now.stroke = color }
    public func setLineWidth(_ width: CGFloat) { lineWidth = width; canvas?.now.width = width }

    private func set(_ x: Int, _ y: Int, _ c: (r: Double, g: Double, b: Double), _ share: Double = 1) {
        guard x >= 0, y >= 0, x < width, y < height else { return }
        if gray {
            let p = target + y * bytesPerRow + x
            p.pointee = UInt8(clamping: Int(Double(p.pointee) * (1 - share) + (c.r * 0.2126 + c.g * 0.7152 + c.b * 0.0722) * 255 * share))
            return
        }
        let p = target + y * bytesPerRow + x * 4
        for (i, v) in [c.b, c.g, c.r].enumerated() { p[i] = UInt8(clamping: Int(Double(p[i]) * (1 - share) + v * 255 * share + 0.5)) }
        p[3] = 255
    }
    public func setFillColor(_ color: CGColor) { (fillColor, fillAlpha) = ((color.r, color.g, color.b), color.a); canvas?.now.fill = color }
    public func fill(_ rect: CGRect) {
        if let canvas { return canvas.fill(CGPath(rect: rect, transform: nil)) }
        if !gray, zoom == 1, !down {
            addPath(CGPath(rect: rect.integral, transform: nil))
            return fillPath()
        }
        let rect = CGRect(x: rect.minX * zoom, y: rect.minY * zoom, width: rect.width * zoom, height: rect.height * zoom)
        let r = rect.integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !r.isNull else { return }
        for y in Int(r.minY)..<Int(r.maxY) { for x in Int(r.minX)..<Int(r.maxX) { set(x, height - 1 - y, fillColor, fillAlpha) } }
    }
    public func strokeEllipse(in rect: CGRect) {
        if let canvas { return canvas.stroke(CGPath(ellipseIn: rect, transform: nil)) }
        let cx = rect.midX, cy = Double(height) - rect.midY, rx = rect.width / 2, ry = rect.height / 2
        guard rx > 0, ry > 0 else { return }
        let reach = max(rx, ry) + lineWidth
        for y in Int(cy - reach)...Int(cy + reach) {
            for x in Int(cx - reach)...Int(cx + reach) {
                let dx = Double(x) + 0.5 - cx, dy = Double(y) + 0.5 - cy
                let far = abs(hypot(dx / rx, dy / ry) - 1) * min(rx, ry)
                let share = min(1, max(0, lineWidth / 2 + 0.5 - far))
                if share > 0 { set(x, y, strokeColor, share) }
            }
        }
    }
    func text(_ words: String, x: Double, y: Double, font: NSFont, color: CGColor) {
        guard !gray, bytesPerRow == width * 4 else { return }
        let rgb = UInt32(color.r * 255) << 16 | UInt32(color.g * 255) << 8 | UInt32(color.b * 255)
        let before = color.a < 1 ? Array(UnsafeBufferPointer(start: target, count: bytesPerRow * height)) : []
        defer { for (i, old) in before.enumerated() where old != target[i] { target[i] = UInt8(Double(old) * (1 - color.a) + Double(target[i]) * color.a) } }
        let top = Double(height) - y * zoom - font.lineHeight * zoom
        words.withCString(encodedAs: Wide.self) {
            _ = hv_image_text(
                target, Int32(width), Int32(height), $0, Int32(x * zoom), Int32(top), Int32((font.size * zoom).rounded()), font.bold, rgb)
        }
    }

    public func makeImage() -> CGImage? {
        let out = PixelStore(width: width, height: height)
        for y in 0..<height {
            let from = target + y * bytesPerRow, to = out.base + y * out.stride
            if gray {
                for x in 0..<width { (to[x * 4], to[x * 4 + 1], to[x * 4 + 2], to[x * 4 + 3]) = (from[x], from[x], from[x], 255) }
            } else {
                to.update(from: from, count: width * 4)
            }
        }
        return CGImage(out)
    }
}

// MARK: files

public let kCGImageSourceCreateThumbnailFromImageAlways = "ThumbnailAlways", kCGImageSourceThumbnailMaxPixelSize = "ThumbnailSide"
public let kCGImageSourceCreateThumbnailWithTransform = "ThumbnailTransform"
public let kCGImageDestinationLossyCompressionQuality = "Quality"

public final class CGImageSource {
    let data: Data
    init(_ data: Data) { self.data = data }
}
public func CGImageSourceCreateWithData(_ data: CFData, _ options: CFDictionary?) -> CGImageSource? { data.isEmpty ? nil : CGImageSource(data) }
public func CGImageSourceCreateImageAtIndex(_ source: CGImageSource, _ index: Int, _ options: CFDictionary?) -> CGImage? {
    index == 0 ? CGImage.decode(source.data) : nil
}
public func CGImageSourceCreateThumbnailAtIndex(_ source: CGImageSource, _ index: Int, _ options: CFDictionary?) -> CGImage? {
    index == 0 ? CGImage.decode(source.data, side: options?[kCGImageSourceThumbnailMaxPixelSize] as? Int ?? 0) : nil
}

public final class CGImageDestination {
    let out: NSMutableData, format: CGImage.Format
    var image: CGImage?, quality = 0.8
    init(_ out: NSMutableData, _ format: CGImage.Format) { (self.out, self.format) = (out, format) }
}
public func CGImageDestinationCreateWithData(_ data: NSMutableData, _ type: CFString, _ count: Int, _ options: CFDictionary?) -> CGImageDestination? {
    switch type {
    case UTType.jpeg.identifier: return CGImageDestination(data, .jpeg)
    case UTType.png.identifier: return CGImageDestination(data, .png)
    default: return nil
    }
}
public func CGImageDestinationAddImage(_ destination: CGImageDestination, _ image: CGImage, _ options: CFDictionary?) {
    destination.image = image
    if let quality = options?[kCGImageDestinationLossyCompressionQuality] as? Double { destination.quality = quality }
}
public func CGImageDestinationFinalize(_ destination: CGImageDestination) -> Bool {
    guard let data = destination.image?.encode(destination.format, quality: destination.quality) else { return false }
    destination.out.append(data)
    return true
}

public struct UTType: Sendable, Equatable {
    public let identifier: String
    public static let jpeg = UTType(identifier: "public.jpeg"), png = UTType(identifier: "public.png"), tiff = UTType(identifier: "public.tiff")
}

public final class NSBitmapImageRep {
    public enum FileType: Sendable { case jpeg, png, tiff }
    public enum PropertyKey: Hashable, Sendable { case compressionFactor }
    private let image: CGImage?
    fileprivate let context: CGContext?
    public var cgImage: CGImage? { image ?? context?.makeImage() }
    public init(cgImage: CGImage) { (image, context) = (cgImage, nil) }
    public struct ColorSpaceName: Sendable { public static let deviceRGB = ColorSpaceName() }
    /// Something to draw on.
    public init?(
        bitmapDataPlanes: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?, pixelsWide: Int, pixelsHigh: Int, bitsPerSample: Int, samplesPerPixel: Int,
        hasAlpha: Bool, isPlanar: Bool, colorSpaceName: ColorSpaceName, bytesPerRow: Int, bitsPerPixel: Int
    ) {
        guard bitmapDataPlanes == nil, bitsPerSample == 8,
            let context = CGContext(
                data: nil, width: pixelsWide, height: pixelsHigh, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        (image, self.context) = (nil, context)
    }
    public convenience init?(data: Data) {
        guard let source = CGImageSourceCreateWithData(data, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        self.init(cgImage: image)
    }
    public func representation(using type: FileType, properties: [PropertyKey: Any]) -> Data? {
        cgImage?.encode(type == .png ? .png : type == .jpeg ? .jpeg : .tiff, quality: properties[.compressionFactor] as? Double ?? 0.8)
    }
    public var tiffRepresentation: Data? { cgImage?.encode(.tiff) }
}

// MARK: live pictures

public final class CVPixelBuffer: @unchecked Sendable {
    let store: PixelStore
    init(_ store: PixelStore) { self.store = store }
}
public typealias CVReturn = Int32
public let kCVReturnSuccess: CVReturn = 0
public let kCVPixelFormatType_32BGRA: UInt32 = 0x4247_5241
public let kCVPixelBufferPixelFormatTypeKey = "PixelFormatType", kCVPixelBufferIOSurfacePropertiesKey = "IOSurfaceProperties"
public struct CVPixelBufferLockFlags: OptionSet, Sendable {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
    public static let readOnly = Self(rawValue: 1)
}
@discardableResult public func CVPixelBufferCreate(
    _ allocator: Any?, _ width: Int, _ height: Int, _ format: UInt32, _ attributes: CFDictionary?, _ out: UnsafeMutablePointer<CVPixelBuffer?>
) -> CVReturn {
    guard format == kCVPixelFormatType_32BGRA, width > 0, height > 0 else { return -6680 }
    out.pointee = CVPixelBuffer(PixelStore(width: width, height: height))
    return kCVReturnSuccess
}
@discardableResult public func CVPixelBufferLockBaseAddress(_ b: CVPixelBuffer, _ flags: CVPixelBufferLockFlags) -> CVReturn { kCVReturnSuccess }
@discardableResult public func CVPixelBufferUnlockBaseAddress(_ b: CVPixelBuffer, _ flags: CVPixelBufferLockFlags) -> CVReturn { kCVReturnSuccess }
public func CVPixelBufferGetBaseAddress(_ b: CVPixelBuffer) -> UnsafeMutableRawPointer? { UnsafeMutableRawPointer(b.store.base) }
public func CVPixelBufferGetBytesPerRow(_ b: CVPixelBuffer) -> Int { b.store.stride }
public func CVPixelBufferGetWidth(_ b: CVPixelBuffer) -> Int { b.store.width }
public func CVPixelBufferGetHeight(_ b: CVPixelBuffer) -> Int { b.store.height }
public func CVPixelBufferGetPixelFormatType(_ b: CVPixelBuffer) -> UInt32 { kCVPixelFormatType_32BGRA }
@discardableResult public func VTCreateCGImageFromCVPixelBuffer(_ b: CVPixelBuffer, options: CFDictionary?, imageOut: UnsafeMutablePointer<CGImage?>)
    -> OSStatus
{
    // A live picture is written once: its image can share it.
    imageOut.pointee = CGImage(b.store)
    return 0
}

// MARK: text on a picture

public final class NSColor: @unchecked Sendable {
    let color: CGColor
    public var cgColor: CGColor { color }
    init(_ color: CGColor) { self.color = color }
    public convenience init(white: CGFloat, alpha: CGFloat) { self.init(CGColor(red: white, green: white, blue: white, alpha: alpha)) }
    public convenience init(calibratedHue h: CGFloat, saturation s: CGFloat, brightness b: CGFloat, alpha: CGFloat) {
        func part(_ n: CGFloat) -> CGFloat {
            let k = (n + h * 6).truncatingRemainder(dividingBy: 6)
            return b - b * s * max(0, min(k, 4 - k, 1))
        }
        self.init(CGColor(red: part(5), green: part(3), blue: part(1), alpha: alpha))
    }
    public convenience init(srgbRed r: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
        self.init(CGColor(red: r, green: green, blue: blue, alpha: alpha))
    }
    public convenience init?(cgColor: CGColor) { self.init(cgColor) }
    public var alphaComponent: CGFloat { color.a }
    public struct Space: Sendable { public static let sRGB = Space() }
    public func usingColorSpace(_ space: Space) -> NSColor? { self }
    public func blended(withFraction k: CGFloat, of other: NSColor) -> NSColor? {
        let a = color, b = other.color
        func part(_ x: Double, _ y: Double) -> Double { x + (y - x) * k }
        return NSColor(CGColor(red: part(a.r, b.r), green: part(a.g, b.g), blue: part(a.b, b.b), alpha: part(a.a, b.a)))
    }
    private static func hex(_ v: UInt32) -> NSColor {
        NSColor(CGColor(red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255, alpha: 1))
    }
    public static let clear = NSColor(white: 0, alpha: 0), systemRed = hex(0xFF383C), systemOrange = hex(0xFF8D28)
    public static let systemYellow = hex(0xFFCC00), systemPink = hex(0xFF2D55)
    public func setStroke() { NSGraphicsContext.current?.context.setStrokeColor(color) }
    public func set() { setFill(); setStroke() }
    public func setFill() { NSGraphicsContext.current?.context.setFillColor(color) }
    public static let black = NSColor(white: 0, alpha: 1), lightGray = NSColor(white: 2.0 / 3, alpha: 1)
    public static let systemGreen = NSColor(CGColor(red: 0.2, green: 0.78, blue: 0.35, alpha: 1))
    public static let darkGray = NSColor(white: 1.0 / 3, alpha: 1), systemBlue = NSColor(CGColor(red: 0, green: 0.48, blue: 1, alpha: 1))
    public func withAlphaComponent(_ alpha: CGFloat) -> NSColor { NSColor(CGColor(red: color.r, green: color.g, blue: color.b, alpha: alpha)) }
    public static let blue = NSColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
    public static let white = NSColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
}
public final class NSFont: @unchecked Sendable, Hashable {
    let size: Double, weight: Double, family: String
    var bold: Bool { weight >= 600 }
    /// The system's one, drawn without Direct2D in a picture.
    var isPlain: Bool { family == Self.system }
    static let system = "Segoe UI"
    public init(family: String, size: Double, weight: Double) { (self.family, self.size, self.weight) = (family, size, weight) }
    public static func == (a: NSFont, b: NSFont) -> Bool { a.size == b.size && a.weight == b.weight && a.family == b.family }
    public func hash(into h: inout Hasher) { h.combine(size); h.combine(weight); h.combine(family) }

    public struct Weight: Hashable, Sendable {
        let value: Double
        public static let regular = Self(value: 400), medium = Self(value: 500), semibold = Self(value: 600), bold = Self(value: 700)
    }
    public static func boldSystemFont(ofSize size: CGFloat) -> NSFont { systemFont(ofSize: size, weight: .bold) }
    public static func systemFont(ofSize size: CGFloat, weight: Weight = .regular) -> NSFont { NSFont(family: system, size: size, weight: weight.value) }
    public static func monospacedDigitSystemFont(ofSize size: CGFloat, weight: Weight) -> NSFont { systemFont(ofSize: size, weight: weight) }

    private struct Measure { let ascent: Double, height: Double }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var measures: [String: Measure] = [:]
    /// For a size of 1.
    private var measure: Measure {
        if let known = Self.lock.withLock({ Self.measures[family] }) { return known }
        let box = TextLayout.of(NSAttributedString(string: "X", attributes: [.font: NSFont(family: family, size: 100, weight: 400)]))?.box
        let made = Measure(ascent: Double(box?.baseline ?? 107) / 100, height: Double(box?.height ?? 133) / 100)
        Self.lock.withLock { Self.measures[family] = made }
        return made
    }
    public var ascender: CGFloat { measure.ascent * size }
    /// Below the baseline, so negative.
    public var descender: CGFloat { (measure.ascent - measure.height) * size }
    var lineHeight: Double { isPlain ? size * 1.33 : measure.height * size }
}
public final class NSGraphicsContext: @unchecked Sendable {
    let context: CGContext, flipped: Bool
    public var cgContext: CGContext { context }
    public init(cgContext: CGContext, flipped: Bool) { (context, self.flipped) = (cgContext, flipped) }
    public convenience init?(bitmapImageRep rep: NSBitmapImageRep) {
        guard let context = rep.context else { return nil }
        self.init(cgContext: context, flipped: false)
    }
    private static let key = "hover.graphics", saved = "hover.graphics.saved"
    public static var current: NSGraphicsContext? {
        get { Thread.current.threadDictionary[key] as? NSGraphicsContext }
        set { Thread.current.threadDictionary[key] = newValue }
    }
    public static func saveGraphicsState() {
        let before = Thread.current.threadDictionary[saved] as? [NSGraphicsContext?] ?? []
        Thread.current.threadDictionary[saved] = before + [current]
        current?.context.saveGState()
    }
    public static func restoreGraphicsState() {
        guard var before = Thread.current.threadDictionary[saved] as? [NSGraphicsContext?], !before.isEmpty else { return }
        current = before.removeLast()
        Thread.current.threadDictionary[saved] = before
        current?.context.restoreGState()
    }
}
extension NSAttributedString.Key {
    public static let font = NSAttributedString.Key("NSFont"), foregroundColor = NSAttributedString.Key("NSColor")
}
extension NSString {
    public func size(withAttributes a: [NSAttributedString.Key: Any]?) -> CGSize { NSAttributedString(string: String(describing: self), attributes: a).size() }
    public func draw(at p: CGPoint, withAttributes a: [NSAttributedString.Key: Any]?) {
        guard let context = NSGraphicsContext.current?.context else { return }
        if context.canvas != nil { return NSAttributedString(string: String(describing: self), attributes: a).draw(at: p) }
        context.text(
            String(describing: self), x: p.x, y: p.y, font: a?[.font] as? NSFont ?? .systemFont(ofSize: 12),
            color: (a?[.foregroundColor] as? NSColor ?? .black).color)
    }
}
extension NSAttributedString {
    public func size() -> CGSize {
        let font = length > 0 ? attribute(.font, at: 0, effectiveRange: nil) as? NSFont ?? .systemFont(ofSize: 12) : .systemFont(ofSize: 12)
        if !font.isPlain || NSGraphicsContext.current?.context.canvas != nil { return TextLayout.of(self)?.size ?? .zero }
        let wide = string.withCString(encodedAs: Wide.self) { hv_image_text(nil, 1, 1, $0, 0, 0, Int32(font.size.rounded()), font.bold, 0) }
        return CGSize(width: Double(wide), height: font.lineHeight)
    }
    /// The corner where the words begin: the upper left one where `y` goes down, else the lower left one.
    public func draw(at p: CGPoint) {
        if let canvas = NSGraphicsContext.current?.context.canvas {
            guard let words = TextLayout.of(self) else { return }
            return canvas.text(words, at: canvas.now.place.isUp ? CGPoint(x: p.x, y: p.y + words.size.height) : p)
        }
        (string as NSString).draw(at: p, withAttributes: length > 0 ? attributes(at: 0, effectiveRange: nil) : nil)
    }
}
extension CGRect {
    public func fill() {
        guard let now = NSGraphicsContext.current else { return }
        if now.context.canvas != nil { return now.context.fill(self) }
        now.context.fill(now.flipped ? CGRect(x: minX, y: CGFloat(now.context.height) - maxY, width: width, height: height) : self)
    }
}

/// A picture made by drawing, or read from a file.
public final class NSImage {
    private let image: CGImage?
    /// A symbol of Windows' own, instead of pixels.
    let glyph: String?, glyphSize: CGFloat
    init(glyph: String, size: CGFloat) { (image, self.glyph, glyphSize) = (nil, glyph, size) }
    public init(size: CGSize, flipped: Bool, drawingHandler: (CGRect) -> Bool) {
        let context = CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: flipped)
        _ = drawingHandler(CGRect(origin: .zero, size: size))
        (image, glyph, glyphSize) = (context.makeImage(), nil, 0)
    }
    public init?(contentsOf url: URL) {
        guard let data = try? Data(contentsOf: url), let source = CGImageSourceCreateWithData(data, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        (self.image, glyph, glyphSize) = (image, nil, 0)
    }
    public func cgImage(forProposedRect: UnsafeMutablePointer<CGRect>?, context: NSGraphicsContext?, hints: [String: Any]?) -> CGImage? { image }
    public var tiffRepresentation: Data? { image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .tiff, properties: [:]) } }
}
