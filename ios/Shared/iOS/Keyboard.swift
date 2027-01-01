import Foundation
import ImageIO
import Vision

/// The iPhone's keyboard on a picture of the screen: what it covers cannot be touched.
enum Keyboard {
    /// Where it starts, its bar of suggestions included, as a fraction of the screen. Nil: no keyboard.
    static func top(_ jpeg: Data) -> Double? {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let from = 0.55, w = image.width, h = Double(image.height)
        guard let low = image.cropping(to: CGRect(x: 0, y: Int(h * from), width: w, height: Int(h * (1 - from)))) else { return nil }
        // Lone letters are read well only when they are large.
        let wide = 1380, tall = low.height * wide / max(1, low.width)
        guard
            let c = CGContext(
                data: nil, width: wide, height: tall, bitsPerComponent: 8, bytesPerRow: wide, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
        else { return nil }
        c.interpolationQuality = .high
        c.draw(low, in: CGRect(x: 0, y: 0, width: wide, height: tall))
        guard let large = c.makeImage() else { return nil }
        let request = VNRecognizeTextRequest(); request.recognitionLevel = .accurate; request.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: large).perform([request])
        // One row of keys is read whole or key by key.
        let seen = (request.results ?? []).compactMap { o -> (x: Double, y: Double, text: String)? in
            guard let t = o.topCandidates(1).first?.string.lowercased().filter({ $0.isLetter }), !t.isEmpty else { return nil }
            return (o.boundingBox.minX, from + (1 - o.boundingBox.midY) * (1 - from), t)
        }
        return top(seen)
    }

    static func top(_ seen: [(x: Double, y: Double, text: String)]) -> Double? {
        for piece in seen.sorted(by: { $0.y < $1.y }) {
            let row = seen.filter { abs($0.y - piece.y) < 0.018 && ($0.text.count == 1 || $0.text.count > 5) }.sorted { $0.x < $1.x }.map(\.text).joined()
            // The same letters stand in the first row of QWERTY, AZERTY and QWERTZ, and in the second. One may be misread.
            if row.count <= 14, holds("ertuio", row) { return piece.y - 0.075 }
            if row.count <= 14, holds("dfghjk", row) { return piece.y - 0.135 }
        }
        return nil
    }

    /// The letters side by side and in this order, but for one: "perturbations" has those of the first row too.
    private static func holds(_ keys: String, _ row: String) -> Bool {
        let places = keys.compactMap { row.firstIndex(of: $0) }
        guard let first = places.first, let last = places.last, first < last, row.distance(from: first, to: last) <= keys.count else { return false }
        return places.count >= keys.count - 1 && zip(places, places.dropFirst()).allSatisfy { $0 < $1 }
    }

    /// Words for something that belongs to the keyboard.
    static func holds(_ element: String) -> Bool {
        let t = element.lowercased()
        return [
            "key", "touche", "clavier", "suggestion", "return", "retour à la ligne", "space", "espace", "emoji", "dictation", "dictée", "checkmark",
            "search button", "go button",
        ].contains { t.contains($0) }
    }
}
