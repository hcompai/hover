import AppKit
import DiveKit

/// The sheets of the octopus (`OrbAct`), read when they are needed. `rest` stays, and the last two others.
@MainActor final class Acts {
    struct Sheet: Sendable {
        /// Blue, green, red, opacity: a byte each, already multiplied.
        let pixels: [UInt32]
        let columns: Int
        /// For each image, how far up the head is, and how it leans. While it types, also where it looks, and how much it looks there.
        let heads: [[Float]]
    }

    private var sheets: [OrbAct: Sheet] = [:]
    private var reading: Set<OrbAct> = []
    private var order: [OrbAct] = []
    /// A sheet can be shown, or cannot be read.
    var onRead: (() -> Void)?
    private(set) var missing = false

    subscript(act: OrbAct) -> Sheet? { sheets[act] }

    func read(_ act: OrbAct) {
        if let place = order.firstIndex(of: act) { order.append(order.remove(at: place)) }
        guard sheets[act] == nil, reading.insert(act).inserted else { return }
        Task {
            // An act that cannot be read stays in `reading`: it is not tried at every frame.
            guard let sheet = await Self.sheet(act) else {
                NSLog("Hover has no images for \(act.rawValue)")
                missing = missing || act == .rest
                onRead?()
                return
            }
            reading.remove(act)
            sheets[act] = sheet
            if act != .rest { order.append(act) }
            if order.count > 2 { sheets[order.removeFirst()] = nil }
            onRead?()
        }
    }

    private nonisolated static func sheet(_ act: OrbAct) async -> Sheet? {
        await sheet(act.rawValue, heads: act.rawValue, side: OrbAct.side, columns: OrbAct.columns, count: act.count)
    }

    /// `every`: the sheet has one image for so many places of the head.
    nonisolated static func sheet(_ name: String, heads table: String, side: Int, columns: Int, count: Int, every: Int = 1) async -> Sheet? {
        guard let page = page(name), let data = page.data, page.bytesPerRow % 4 == 0,
            page.width >= columns * side, page.height >= (count + columns - 1) / columns * side,
            let url = Bundle.main.url(forResource: "heads", withExtension: "json", subdirectory: "Acts"),
            let all = try? JSONDecoder().decode([String: [[Float]]].self, from: Data(contentsOf: url))[table],
            all.count == count * every, all.allSatisfy({ $0.count == 2 || $0.count == 5 })
        else { return nil }
        let heads = stride(from: 0, to: all.count, by: every).map { all[$0] }
        let row = page.bytesPerRow / 4, size = row * page.height
        let pixels = Array(UnsafeBufferPointer(start: data.bindMemory(to: UInt32.self, capacity: size), count: size))
        return Sheet(pixels: pixels, columns: row, heads: heads)
    }

    /// Away from the main thread. An image cut from a packed sheet would unpack all of it each time it is shown.
    nonisolated static func images(_ name: String, count: Int, columns: Int, side: Int) async -> [CGImage]? {
        guard let sheet = page(name)?.makeImage() else { return nil }
        var images: [CGImage] = []
        for i in 0..<count {
            let cell = CGRect(x: i % columns * side, y: i / columns * side, width: side, height: side)
            guard let image = sheet.cropping(to: cell).flatMap(unpack)?.makeImage() else { return nil }
            images.append(image)
        }
        return images
    }

    private nonisolated static func page(_ name: String) -> CGContext? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Acts"),
            let data = try? Data(contentsOf: url), let source = CGImageSourceCreateWithData(data as CFData, nil),
            let packed = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        return unpack(packed)
    }

    /// A copy in memory, in the order the display takes without converting.
    private nonisolated static func unpack(_ image: CGImage) -> CGContext? {
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let page = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info)
        else { return nil }
        page.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return page
    }
}
