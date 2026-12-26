import CHoverWin
import Foundation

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
public enum CGInterpolationQuality: Sendable { case `default`, none, low, medium, high }

public final class CGColor: @unchecked Sendable {
    let r, g, b: Double
    public init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) { (r, g, b) = (red, green, blue) }
}

// MARK: drawing

/// Its origin is at the bottom left, as on the Mac. A colour context holds BGRA, a grey one a byte a pixel.
public final class CGContext {
    public let width: Int, height: Int, bytesPerRow: Int
    private let gray: Bool, store: PixelStore?
    private let own: UnsafeMutablePointer<UInt8>?, target: UnsafeMutablePointer<UInt8>
    public var interpolationQuality = CGInterpolationQuality.default
    private var fillColor = (r: 0.0, g: 0.0, b: 0.0), strokeColor = (r: 0.0, g: 0.0, b: 0.0), lineWidth = 1.0

    public init?(data: UnsafeMutableRawPointer?, width: Int, height: Int, bitsPerComponent: Int, bytesPerRow: Int, space: CGColorSpace, bitmapInfo: UInt32) {
        guard width > 0, height > 0, width <= 32000, height <= 32000, bitsPerComponent == 8 else { return nil }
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

    public func setFillColor(gray: CGFloat, alpha: CGFloat) { fillColor = (gray, gray, gray) }
    public func setFillColor(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) { fillColor = (red, green, blue) }
    public func setStrokeColor(_ color: CGColor) { strokeColor = (color.r, color.g, color.b) }
    public func setLineWidth(_ width: CGFloat) { lineWidth = width }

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
    public func fill(_ rect: CGRect) {
        let r = rect.integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !r.isNull else { return }
        for y in Int(r.minY)..<Int(r.maxY) { for x in Int(r.minX)..<Int(r.maxX) { set(x, height - 1 - y, fillColor) } }
    }
    public func strokeEllipse(in rect: CGRect) {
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
    func text(_ words: String, x: Double, y: Double, size: Double, color: CGColor) {
        guard !gray, bytesPerRow == width * 4 else { return }
        let rgb = UInt32(color.r * 255) << 16 | UInt32(color.g * 255) << 8 | UInt32(color.b * 255)
        words.withCString(encodedAs: UTF16.self) {
            hv_image_text(target, Int32(width), Int32(height), $0, Int32(x), Int32(Double(height) - y - size * 1.33), Int32(size), rgb)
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
    private let image: CGImage
    public init(cgImage: CGImage) { image = cgImage }
    public func representation(using type: FileType, properties: [PropertyKey: Any]) -> Data? {
        image.encode(type == .png ? .png : type == .jpeg ? .jpeg : .tiff, quality: properties[.compressionFactor] as? Double ?? 0.8)
    }
    public var tiffRepresentation: Data? { image.encode(.tiff) }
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
    init(_ color: CGColor) { self.color = color }
    public static let white = NSColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
}
public final class NSFont: @unchecked Sendable {
    let size: Double
    init(_ size: Double) { self.size = size }
    public static func boldSystemFont(ofSize size: CGFloat) -> NSFont { NSFont(size) }
}
public final class NSGraphicsContext: @unchecked Sendable {
    let context: CGContext
    public init(cgContext: CGContext, flipped: Bool) { context = cgContext }
    private static let key = "hover.graphics", saved = "hover.graphics.saved"
    public static var current: NSGraphicsContext? {
        get { Thread.current.threadDictionary[key] as? NSGraphicsContext }
        set { Thread.current.threadDictionary[key] = newValue }
    }
    public static func saveGraphicsState() { Thread.current.threadDictionary[saved] = current }
    public static func restoreGraphicsState() { current = Thread.current.threadDictionary[saved] as? NSGraphicsContext }
}
extension NSAttributedString.Key {
    public static let font = NSAttributedString.Key("NSFont"), foregroundColor = NSAttributedString.Key("NSColor")
}
extension NSString {
    public func draw(at p: CGPoint, withAttributes a: [NSAttributedString.Key: Any]?) {
        NSGraphicsContext.current?.context.text(
            String(describing: self), x: p.x, y: p.y, size: (a?[.font] as? NSFont)?.size ?? 12, color: (a?[.foregroundColor] as? NSColor ?? .white).color)
    }
}
