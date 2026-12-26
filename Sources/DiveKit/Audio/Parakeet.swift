import Foundation

/// Parakeet TDT 0.6b v3 (NVIDIA, CC BY 4.0): speech to text on this Mac, with no account. It gives the live words of an
/// utterance (`Ears.hearLocally`) and its final ones, with punctuation and capitals, in about 40 ms for a
/// sentence. The model hears 25 European languages and picks one by itself; only word pieces the
/// speech language is written with are taken, so a lone word is not heard as Russian or Greek.
///
/// `ParakeetDownload` installs FluidInference's Core ML conversion under
/// `~/.cache/parakeet`: the mel spectrogram, the encoder, the prediction network and the joint
/// network that ranks the tokens and says how many frames to skip. Voice never leaves the Mac.
public final class Parakeet: @unchecked Sendable {
    public static let shared = Parakeet()

    public static var installed: Bool { home() != nil }

    /// The models take 15 s at 16 kHz.
    static let window = 240_000
    /// Tokens the joint network may emit on one frame before the decoder moves on (NeMo's limit).
    static let tokensPerFrame = 10

    private let lock = NSLock()
    private var network: Network?
    private var starting: Task<Bool, Never>?
    /// One reading at a time: the live words and the final ones share the models.
    private let reading = NSLock()

    /// Loaded, and the models answer.
    public var ready: Bool { lock.withLock { network != nil } }

    /// Deletes the models from this Mac.
    public func remove() throws {
        lock.withLock {
            network = nil; starting = nil
        }
        guard FileManager.default.fileExists(atPath: Self.directory.path) else { return }
        try FileManager.default.removeItem(at: Self.directory)
    }

    /// Loads the models (once). Returns whether they answer.
    public func start() async -> Bool {
        let task: Task<Bool, Never> = lock.withLock {
            if let starting { return starting }
            let task = Task<Bool, Never> { [weak self] in
                guard let self, let network = Self.load(), self.transcribe(pcm: Data(count: 32_000), with: network) != nil else { return false }
                self.lock.withLock { self.network = network }
                return true
            }
            starting = task
            return task
        }
        let ok = await task.value
        if !ok { lock.withLock { starting = nil } }
        return ok
    }

    /// 16 kHz mono 16-bit PCM → text; nil when the models are not loaded or do not answer.
    public func transcribe(pcm: Data) -> String? {
        guard let network = lock.withLock({ network }) else { return nil }
        return transcribe(pcm: pcm, with: network)
    }

    private func transcribe(pcm: Data, with network: Network) -> String? {
        reading.lock()
        defer { reading.unlock() }
        let samples: [Float] = pcm.withUnsafeBytes { $0.bindMemory(to: Int16.self).map { Float($0) / 32_768 } }
        let alphabet = allowed(network.pieces)
        var tokens: [Int] = []
        for part in Self.windows(samples) {
            guard let heard = try? Self.tokens(samples[part], network, alphabet) else { return nil }
            tokens += heard
        }
        return Self.text(tokens, network.pieces)
    }

    /// The pieces the model may write, for the language expected now (one reading at a time).
    private var writable: (language: String?, pieces: [Bool])?
    private func allowed(_ pieces: [String]) -> [Bool] {
        let language = SpokenLanguage.chosen
        if let writable, writable.language == language, writable.pieces.count == pieces.count { return writable.pieces }
        let letters = SpokenLanguage.alphabet(for: language)
        let made = pieces.map { Self.written($0, letters) }
        writable = (language, made)
        return made
    }

    static func written(_ piece: String, _ letters: CharacterSet) -> Bool {
        piece.precomposedStringWithCanonicalMapping.unicodeScalars.allSatisfy { $0.isASCII || letters.contains($0) }
    }

    /// Audio longer than the models' window, cut where it is quietest in the last 3 s of each window
    /// (between two words rather than through one).
    static func windows(_ samples: [Float]) -> [Range<Int>] {
        var out: [Range<Int>] = [], start = 0
        let frame = 1600
        while samples.count - start > window {
            var cut = start + window, quietest = Float.infinity
            for at in stride(from: start + window - 48_000, through: start + window - frame, by: frame / 2) {
                let energy = samples[at..<at + frame].reduce(0) { $0 + $1 * $1 }
                if energy < quietest { quietest = energy; cut = at + frame / 2 }
            }
            out.append(start..<cut)
            start = cut
        }
        out.append(start..<samples.count)
        return out
    }

    /// Word pieces joined (a space starts a word); markers such as `<unk>` are not words.
    static func text(_ tokens: [Int], _ pieces: [String]) -> String {
        tokens.compactMap { token -> String? in
            guard pieces.indices.contains(token) else { return nil }
            let piece = pieces[token]
            return piece.hasPrefix("<") && piece.hasSuffix(">") && piece.count > 2 ? nil : piece
        }.joined().trimmingCharacters(in: .whitespaces)
    }
}
