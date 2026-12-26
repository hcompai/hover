import CHoverWin
import Foundation

/// The Windows clipboard, under the names of the Mac's. A board made with `withUniqueName` is Hover's own, for the self-tests.
public final class NSPasteboard: @unchecked Sendable {
    public struct PasteboardType: RawRepresentable, Hashable, Sendable {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        public init(_ raw: String) { rawValue = raw }
        public static let string = Self("public.utf8-plain-text"), html = Self("public.html"), png = Self("public.png")
        public static let tiff = Self("public.tiff"), fileURL = Self("public.file-url")
        static let concealed = Self("org.nspasteboard.ConcealedType")
    }

    nonisolated(unsafe) public static let general = NSPasteboard(system: true)
    public static func withUniqueName() -> NSPasteboard { NSPasteboard(system: false) }
    public func releaseGlobally() { lock.withLock { kept = [] } }

    private let system: Bool
    private let lock = NSLock()
    private var kept: [(PasteboardType, Data)] = []
    private var changes = 1
    private init(system: Bool) { self.system = system }

    public var changeCount: Int { system ? Int(hv_clip_count()) : lock.withLock { changes } }

    @discardableResult public func clearContents() -> Int {
        if system {
            hv_clip_clear()
        } else {
            lock.withLock {
                kept = []; changes += 1
            }
        }
        return changeCount
    }

    // MARK: names

    private static let text = "#13", files = "#15", html = "HTML Format", bitmap = "#8"
    /// How a password manager asks that its copy is not kept or read.
    private static let secret: Set<String> = [
        "ExcludeClipboardContentFromMonitorProcessing", "Clipboard Viewer Ignore", "CanIncludeInClipboardHistory", "CanUploadToCloudClipboard",
    ]
    private static func format(_ type: PasteboardType) -> String {
        switch type {
        case .string: return text
        case .html: return html
        case .png: return "PNG"
        case .tiff: return "#6"
        case .fileURL: return files
        case .concealed: return "ExcludeClipboardContentFromMonitorProcessing"
        default: return type.rawValue
        }
    }
    private static func type(_ format: String) -> PasteboardType {
        switch format {
        case text: return .string
        case html: return .html
        case "PNG": return .png
        case "#6": return .tiff
        case files: return .fileURL
        default: return .init(format)
        }
    }

    private static func read(_ format: String) -> Data? {
        var bytes: UnsafeMutablePointer<UInt8>?, count: Int32 = 0
        guard hv_clip_get(format, &bytes, &count), let bytes else { return nil }
        defer { hv_free(bytes) }
        return Data(bytes: bytes, count: Int(count))
    }
    private static func write(_ format: String, _ data: Data) -> Bool {
        data.withUnsafeBytes { hv_clip_put(format, $0.bindMemory(to: UInt8.self).baseAddress, Int32($0.count)) }
    }

    public var types: [PasteboardType]? {
        guard system else { return lock.withLock { kept.map(\.0) } }
        var names: UnsafeMutablePointer<CChar>?, count: Int32 = 0
        guard hv_clip_formats(&names, &count), let names else { return nil }
        defer { hv_free(names) }
        let formats = String(cString: names).split(separator: "\n").map(String.init)
        // "CanIncludeInClipboardHistory" is a mark only when it says no.
        let marked = formats.contains { f in
            guard Self.secret.contains(f) else { return false }
            return f.hasPrefix("Can") ? Self.read(f).map { $0.prefix(4).allSatisfy { $0 == 0 } } ?? true : true
        }
        return formats.map(Self.type) + (marked ? [.concealed] : [])
    }

    // MARK: content

    public func data(forType type: PasteboardType) -> Data? {
        guard system else { return lock.withLock { kept.first { $0.0 == type }?.1 } }
        guard let raw = Self.read(Self.format(type)) else { return nil }
        switch type {
        case .string: return Data(Self.utf16(raw).utf8)
        case .html: return Data(Self.fragment(raw).utf8)
        default: return raw
        }
    }

    @discardableResult public func setData(_ data: Data?, forType type: PasteboardType) -> Bool {
        guard let data else { return false }
        guard system else {
            lock.withLock {
                kept.removeAll { $0.0 == type }; kept.append((type, data))
            }
            return true
        }
        switch type {
        case .string:
            let units = Array(Self.lines(String(decoding: data, as: UTF8.self)).utf16) + [0]
            return Self.write(Self.text, units.withUnsafeBytes { Data($0) })
        case .html: return Self.write(Self.html, Self.wrapped(String(decoding: data, as: UTF8.self)))
        case .png:
            // Many Windows programs only paste a bitmap.
            if let dib = Self.dib(data) { _ = Self.write(Self.bitmap, dib) }
            return Self.write("PNG", data)
        case .tiff: return false
        default: return Self.write(Self.format(type), data)
        }
    }

    public func string(forType type: PasteboardType) -> String? { data(forType: type).map { String(decoding: $0, as: UTF8.self) } }
    @discardableResult public func setString(_ s: String, forType type: PasteboardType) -> Bool { setData(Data(s.utf8), forType: type) }

    public var pasteboardItems: [NSPasteboardItem]? {
        guard let types, !types.isEmpty else { return [] }
        return [NSPasteboardItem(types.filter { $0 != .concealed }.compactMap { type in bytes(type).map { (type, $0) } })]
    }

    /// As it is there, to be put back the same.
    private func bytes(_ type: PasteboardType) -> Data? { system ? Self.read(Self.format(type)) : data(forType: type) }

    @discardableResult public func writeObjects(_ items: [NSPasteboardItem]) -> Bool {
        var ok = true
        for (type, data) in items.flatMap(\.content) {
            ok = (system ? Self.write(Self.format(type), data) : setData(data, forType: type)) && ok
        }
        return ok
    }

    // MARK: Windows' shapes

    private static func utf16(_ data: Data) -> String {
        let units = data.withUnsafeBytes { raw in (0..<raw.count / 2).map { raw.loadUnaligned(fromByteOffset: $0 * 2, as: UInt16.self) } }
        return String(decoding: units.prefix { $0 != 0 }, as: UTF16.self).replacingOccurrences(of: "\r\n", with: "\n")
    }
    private static func lines(_ s: String) -> String { s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n") }

    /// The part that was copied out of "HTML Format", which begins with offsets in bytes.
    static func fragment(_ data: Data) -> String {
        let head = String(decoding: data.prefix(400), as: UTF8.self)
        func offset(_ name: String) -> Int? {
            head.range(of: name + ":").flatMap { Int(head[$0.upperBound...].prefix { $0.isNumber }) }
        }
        // The whole document says where the copy comes from ("google-sheets-html-origin" is outside the fragment).
        guard let start = offset("StartHTML").flatMap({ $0 >= 0 ? $0 : nil }) ?? offset("StartFragment"),
            let end = offset("EndHTML").flatMap({ $0 > 0 ? $0 : nil }) ?? offset("EndFragment"), start <= end, end <= data.count
        else { return String(decoding: data.prefix { $0 != 0 }, as: UTF8.self) }
        return String(decoding: data[(data.startIndex + start)..<(data.startIndex + end)], as: UTF8.self)
    }
    static func wrapped(_ html: String) -> Data {
        let before = "<html><body>\r\n<!--StartFragment-->", after = "<!--EndFragment-->\r\n</body></html>"
        func head(_ a: Int, _ b: Int, _ c: Int, _ d: Int) -> String {
            String(format: "Version:0.9\r\nStartHTML:%010d\r\nEndHTML:%010d\r\nStartFragment:%010d\r\nEndFragment:%010d\r\n", a, b, c, d)
        }
        let start = head(0, 0, 0, 0).utf8.count, from = start + before.utf8.count, to = from + html.utf8.count
        return Data((head(start, to + after.utf8.count, from, to) + before + html + after + "\0").utf8)
    }

    /// A 32-bit bitmap without its file header, bottom row first.
    private static func dib(_ png: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(png, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let w = image.width, h = image.height, row = w * 4
        var out = Data(capacity: 40 + row * h)
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
        put(UInt32(40)); put(Int32(w)); put(Int32(h)); put(UInt16(1)); put(UInt16(32)); put(UInt32(0)); put(UInt32(row * h))
        for _ in 0..<4 { put(UInt32(0)) }
        for y in stride(from: h - 1, through: 0, by: -1) { out.append(image.base + y * image.stride, count: row) }
        return out
    }
}

public final class NSPasteboardItem {
    fileprivate(set) var content: [(NSPasteboard.PasteboardType, Data)] = []
    public init() {}
    fileprivate init(_ content: [(NSPasteboard.PasteboardType, Data)]) { self.content = content }
    public var types: [NSPasteboard.PasteboardType] { content.map(\.0) }
    public func data(forType type: NSPasteboard.PasteboardType) -> Data? { content.first { $0.0 == type }?.1 }
    @discardableResult public func setData(_ data: Data, forType type: NSPasteboard.PasteboardType) -> Bool {
        content.removeAll { $0.0 == type }
        content.append((type, data))
        return true
    }
}
