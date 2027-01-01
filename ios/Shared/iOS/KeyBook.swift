import Foundation

/// One key of a US keyboard, as the phone receives it, with the modifiers held.
public struct Stroke: Codable, Hashable, Sendable {
    public var key: String
    public var shift = false, option = false
    public init(_ key: String, shift: Bool = false, option: Bool = false) { self.key = key; self.shift = shift; self.option = option }
}

/// Which keys write which character. The phone reads keys by position, and a French layout writes "q" where a US one writes "a":
/// the app learns the layout once, by pressing every key in a field of its own.
public struct KeyBook: Codable, Equatable, Sendable {
    public private(set) var direct: [String: Stroke] = [:]
    /// Combining accent → the key that waits for a letter.
    public private(set) var accents: [String: Stroke] = [:]

    static let plain = Array("abcdefghijklmnopqrstuvwxyz1234567890`-=[]\\;',./").map(String.init)

    /// The US layout, until the phone's own is known.
    public static let us: KeyBook = {
        var book = KeyBook()
        for key in plain { book.direct[key] = Stroke(key) }
        for (key, shifted) in zip(plain, Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ!@#$%^&*()~_+{}|:\"<>?")) { book.direct[String(shifted)] = Stroke(key, shift: true) }
        book.accents = [
            "\u{301}": Stroke("e", option: true), "\u{300}": Stroke("`", option: true), "\u{302}": Stroke("i", option: true),
            "\u{308}": Stroke("u", option: true), "\u{303}": Stroke("n", option: true),
        ]
        book.direct["ç"] = Stroke("c", option: true)
        return book
    }()

    /// `press` types strokes in an empty field and returns what it then holds.
    @MainActor public static func learn(progress: (Double) -> Void = { _ in }, press: ([Stroke]) async throws -> String) async throws -> KeyBook? {
        var book = KeyBook(), silent: [Stroke] = []
        let strokes = [(false, false), (true, false), (false, true)].flatMap { mods in plain.map { Stroke($0, shift: mods.0, option: mods.1) } }
        for (i, stroke) in strokes.enumerated() {
            let text = try await press([stroke])
            if text.count == 1, book.direct[text] == nil { book.direct[text] = stroke }
            // An accent may show while it waits for its letter.
            if text.isEmpty || accentSigns.contains(text) { silent.append(stroke) }
            // Nothing arrives at all: the field does not hear the keys.
            if i == 25, book.direct.count < 20 { return nil }
            progress(Double(i + 1) / Double(strokes.count))
        }
        guard let e = book.direct["e"] else { return nil }
        for stroke in silent {
            let parts = Array(try await press([stroke, e]).decomposedStringWithCanonicalMapping.unicodeScalars)
            if parts.count == 2, parts[0] == "e", book.accents[String(parts[1])] == nil { book.accents[String(parts[1])] = stroke }
        }
        return book
    }

    private static let accentSigns: Set<String> = ["^", "´", "`", "¨", "˜", "~", "ˆ"]

    /// The keys for a text, or the characters this keyboard cannot write.
    public func strokes(for text: String) -> (strokes: [Stroke], missing: Set<Character>) {
        var out: [Stroke] = [], missing: Set<Character> = []
        for c in Self.simple(text) {
            if c == "\n" { out.append(Stroke("\n")); continue }
            if c == " " { out.append(Stroke(" ")); continue }
            if let stroke = direct[String(c)] { out.append(stroke); continue }
            let parts = String(c).decomposedStringWithCanonicalMapping.unicodeScalars.map(String.init)
            if parts.count == 2, let accent = accents[parts[1]], let letter = direct[parts[0]] { out += [accent, letter] } else { missing.insert(c) }
        }
        return (out, missing)
    }

    /// Typographic signs that no keyboard key writes.
    static func simple(_ text: String) -> String {
        var t = text
        for (a, b) in [
            "’": "'", "‘": "'", "“": "\"", "”": "\"", "…": "...", "–": "-", "—": "-", "\u{a0}": " ", "\u{202f}": " ", "œ": "oe", "Œ": "Oe", "\r\n": "\n",
        ] {
            t = t.replacingOccurrences(of: a, with: b)
        }
        return t
    }
}
