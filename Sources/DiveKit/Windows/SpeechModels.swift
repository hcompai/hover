#if os(Windows) || os(Linux)
    import CHoverWin
    import Foundation

    /// Beside Hover's program, where the installer puts them.
    enum ProgramFolder {
        static func file(_ name: String) -> URL? {
            guard let folder = Bundle.main.executableURL?.deletingLastPathComponent() else { return nil }
            let url = folder.appendingPathComponent(name)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
    }

    /// How likely the microphone holds speech, for each 32 ms of audio: the same network and weights as on a Mac
    /// (`Audio/SileroVAD.swift`), computed by Hover itself. Voice never leaves the PC.
    public final class SileroVAD: @unchecked Sendable {
        public static var enabled: Bool { Preferences.sileroVAD }
        public static func model() -> URL? { ProgramFolder.file("SileroVAD.mlmodelc/weights/weight.bin") }
        public static var available: Bool { enabled && model() != nil }

        static let speech: Float = 0.6
        static let lingering: Float = 0.45
        /// The model hears 512 new samples at 16 kHz after the last 64 of the window before.
        static let window = 512, context = 64, hidden = 128

        private let network: OpaquePointer
        private var memory = [Float](repeating: 0, count: 2 * SileroVAD.hidden)
        private var samples = [Float](repeating: 0, count: SileroVAD.context)

        /// Loads the model; nil when it is not installed or does not answer.
        public init?() {
            guard let url = Self.model(), let data = try? Data(contentsOf: url),
                let network = data.withUnsafeBytes({ hv_vad_open($0.bindMemory(to: UInt8.self).baseAddress, Int64($0.count)) })
            else { return nil }
            self.network = network
            samples.reserveCapacity(Self.context + Self.window)
            var silence = [Float](repeating: 0, count: Self.context + Self.window), state = memory
            guard hv_vad_hear(network, &silence, &state).isFinite else { hv_vad_close(network); return nil }
        }
        deinit { hv_vad_close(network) }

        private func clear() { memory = [Float](repeating: 0, count: memory.count) }

        /// Takes 16 kHz mono PCM16 as it comes (one caller at a time). Returns the speech probability
        /// of each window these samples complete, with the share of them it took to complete it.
        /// A failed window returns nil so the gate falls back to energy instead of repeating an old verdict.
        public func feed(_ pcm: Data) -> [(after: Double, probability: Float?)] {
            var heard: [(after: Double, probability: Float?)] = []
            pcm.withUnsafeBytes { raw in
                let input = raw.bindMemory(to: Int16.self)
                var taken = 0
                while taken < input.count {
                    let take = min(input.count - taken, Self.context + Self.window - samples.count)
                    for i in taken..<(taken + take) { samples.append(Float(input[i]) / 32768) }
                    taken += take
                    guard samples.count == Self.context + Self.window else { break }
                    let value = hv_vad_hear(network, samples, &memory)
                    let probability = (0...1).contains(value) ? value : nil
                    if probability == nil { clear() }
                    heard.append((Double(taken) / Double(input.count), probability))
                    samples.removeFirst(Self.window)
                }
            }
            return heard
        }
    }

    /// Smart Turn has no Windows model: a request that sounds unfinished is told by its words alone.
    public final class SmartTurn: @unchecked Sendable {
        public static let shared = SmartTurn()
        public static var enabled: Bool { Preferences.smartTurn }
        public static func model() -> URL? { nil }
        public static var available: Bool { false }
        static let threshold: Float = 0.5
        static let window = 128_000
        public func start() async -> Bool { false }
        public func finished(pcm: Data) -> Float? { nil }
    }

    /// How Parakeet runs on Windows: through ONNX Runtime, on the processor.
    extension Parakeet {
        static let parts = ["nemo128", "encoder-model.int8", "decoder_joint-model.int8"]
        static let vocabulary = "vocab.txt"
        static let directory = URL.applicationSupportDirectory.appendingPathComponent("Hover/Parakeet", isDirectory: true)

        static func home() -> URL? {
            let files = parts.map { $0 + ".onnx" } + [vocabulary]
            return files.allSatisfy { FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path) } ? directory : nil
        }

        final class Network: @unchecked Sendable {
            let model: OpaquePointer
            /// Word pieces by token; the token after the last one is the blank.
            let pieces: [String]
            init(_ model: OpaquePointer, _ pieces: [String]) { (self.model, self.pieces) = (model, pieces) }
            deinit { hv_asr_close(model) }
        }

        static func load() -> Network? {
            guard let home = home(), let library = ProgramFolder.file("onnxruntime.dll"),
                let text = try? String(contentsOf: home.appendingPathComponent(vocabulary), encoding: .utf8)
            else { return nil }
            let pieces = pieces(text)
            var error = [CChar](repeating: 0, count: 400)
            guard !pieces.isEmpty,
                let model = hv_asr_open(Array(library.path.windowsPath.utf16) + [0], Array(home.path.windowsPath.utf16) + [0], &error, Int32(error.count))
            else { return nil }
            return Network(model, pieces)
        }

        /// "▁the 42" on each line, by number; the blank is the last one.
        static func pieces(_ text: String) -> [String] {
            var table: [Int: String] = [:]
            for line in text.split(whereSeparator: \.isNewline) {
                guard let space = line.lastIndex(of: " "), let id = Int(line[line.index(after: space)...]) else { return [] }
                table[id] = String(line[..<space]).replacingOccurrences(of: "\u{2581}", with: " ")
            }
            guard table[table.count - 1] == "<blk>" else { return [] }
            let all = (0..<(table.count - 1)).compactMap { table[$0] }
            return all.count == table.count - 1 ? all : []
        }

        static func tokens(_ samples: ArraySlice<Float>, _ network: Network, _ alphabet: [Bool]) throws -> [Int] {
            let allowed = alphabet.map { $0 ? UInt8(1) : 0 }
            var found = [Int32](repeating: 0, count: 2000)
            let count = hv_asr_read(network.model, Array(samples), Int32(samples.count), allowed, Int32(allowed.count), &found, Int32(found.count))
            guard count >= 0 else { throw InputError("The voice model did not answer.") }
            return found.prefix(Int(count)).map(Int.init)
        }
    }

    extension ParakeetDownload {
        static let source = URL(
            string: "https://huggingface.co/istupakov/parakeet-tdt-0.6b-v3-onnx/resolve/14bad591109f9512ad41f964d38c55b3c5d4a67e/")!

        static let files: [File] = [
            .init(path: "nemo128.onnx", size: 138_778, sha256: "52a876971ab68a567d3654ae5790234601146ca2808381204e00fdc5b99a3c07"),
            .init(path: "encoder-model.int8.onnx", size: 636_386_400, sha256: "9aae7296cc0207f48dab8f983a8a359ec21cf7bdc224d0e70af1a817681cc441"),
            .init(path: "decoder_joint-model.int8.onnx", size: 23_543_873, sha256: "4a4a463225c6fb65618ce2d26b4a38e825a372a170b7dcbc1cd23a3e6d6dc5b0"),
            .init(path: "vocab.txt", size: 93_939, sha256: "d58544679ea4bc6ac563d1f545eb7d474bd6cfa467f0a6e2c1dc1c7d37e3c35d"),
        ]
    }

    /// Windows shows no finger that lands on a touchpad to a program that listens: `touchPauses` "touch" pauses on movements, as usual.
    @MainActor final class FingerTap {
        init?(landed: @escaping () -> Void) { return nil }
        static func lands(_ touches: [(phase: NSTouch.Phase, resting: Bool)]) -> Bool { touches.contains { $0.phase == .began && !$0.resting } }
        func stop() {}
    }
#endif
