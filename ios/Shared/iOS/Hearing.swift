import AVFoundation
import Foundation
import Speech

/// Turns the microphone into requests, on the device: Apple's speech model, no key, nothing sent.
/// `feed` runs on the audio thread, the rest on the main actor.
@available(iOS 26, macOS 26, *)
public final class Hearing: @unchecked Sendable {
    public enum Failure: LocalizedError {
        case language, unavailable
        public var errorDescription: String? {
            switch self {
            case .language: "Speech recognition isn’t available in this language on your iPhone."
            case .unavailable: "Speech recognition couldn’t start. Try again."
            }
        }
    }

    /// The words of the sentence under way.
    @MainActor public var onPartial: (String) -> Void = { _ in }
    /// A sentence, once the user has stopped talking, and whether it started with Hover's name.
    @MainActor public var onTurn: (_ words: String, _ named: Bool) -> Void = { _, _ in }
    @MainActor public var onFailure: (Error) -> Void = { _ in }
    /// Silence that ends a sentence (s).
    public var pause = 0.9
    @MainActor public init() {}

    private let lock = NSLock()
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var converter: AVAudioConverter?
    private var format: AVAudioFormat?
    private var fed: Double = 0
    /// Silero hears whether someone speaks. The words come too late to tell where a sentence ends.
    private var vad: SileroVAD?
    private var pcm: AVAudioConverter?
    private static let pcm16 = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
    /// When the voice started and was last heard, in audio time.
    private var voiced: (start: Double, last: Double)?

    @MainActor private var analyzer: SpeechAnalyzer?
    @MainActor private var reading: Task<Void, Never>?
    @MainActor private var naming: Task<Void, Never>?
    /// What the English ear made of the same sentence.
    @MainActor private var english = "", englishMoving = ""
    /// Settled pieces of the sentence, then the piece still changing.
    @MainActor private var settled = "", moving = ""
    /// Audio before this time belongs to a sentence already handed over.
    @MainActor private var cut: Double = 0

    @MainActor public func start(locale: Locale) async throws {
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { throw Failure.language }
        func model(_ locale: Locale) -> SpeechTranscriber {
            SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults], attributeOptions: [])
        }
        let words = model(locale)
        // "Hover" is an English word, which the other languages miss: an English ear listens for the name alone.
        let names = locale.language.languageCode == .english ? nil : model(Locale(identifier: "en-US"))
        let modules: [any SpeechModule] = [words] + (names.map { [$0] } ?? [])
        // The first time, iOS fetches the language from Apple.
        if let install = try await AssetInventory.assetInstallationRequest(supporting: modules) { try await install.downloadAndInstall() }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules) else { throw Failure.unavailable }
        let analyzer = SpeechAnalyzer(modules: modules, options: .init(priority: .userInitiated, modelRetention: .processLifetime))
        let context = AnalysisContext()
        context.contextualStrings[.general] = ["Hover", "Hey Hover"]
        try await analyzer.setContext(context)
        let (stream, input) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(400))
        reading = Task { [weak self] in
            do {
                for try await result in words.results {
                    self?.take(String(result.text.characters), from: result.range.start.seconds, final: result.isFinal)
                }
            } catch is CancellationError {} catch { self?.onFailure(error) }
        }
        naming = names.map { names in
            Task { [weak self] in
                do {
                    for try await result in names.results {
                        self?.listenForName(String(result.text.characters), from: result.range.start.seconds, final: result.isFinal)
                    }
                } catch {}
            }
        }
        try await analyzer.start(inputSequence: stream)
        self.analyzer = analyzer
        cut = 0
        lock.withLock {
            self.format = format; self.input = input; self.fed = 0; self.converter = nil; self.pcm = nil; self.voiced = nil; self.vad = SileroVAD()
        }
    }

    @MainActor public func stop() async {
        lock.withLock {
            input?.finish(); input = nil
        }
        reading?.cancel(); naming?.cancel()
        await analyzer?.cancelAndFinishNow()
        analyzer = nil; settled = ""; moving = ""
    }

    /// Forgets the sentence under way.
    @MainActor public func reset() {
        settled = ""; moving = ""; english = ""; englishMoving = ""
        cut = lock.withLock {
            voiced = nil; return fed
        }
    }

    public func feed(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        guard let input, let format, buffer.frameLength > 0 else { return }
        if converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: format)
            pcm = AVAudioConverter(from: buffer.format, to: Self.pcm16)
        }
        guard let out = Self.convert(buffer, converter) else { return }
        fed += Double(out.frameLength) / format.sampleRate
        input.yield(AnalyzerInput(buffer: out))

        guard let small = Self.convert(buffer, pcm), let samples = small.int16ChannelData?[0] else { return }
        for (_, speech) in vad?.feed(Data(bytes: samples, count: Int(small.frameLength) * 2)) ?? [] where (speech ?? 0) > 0.5 {
            voiced = (voiced?.start ?? fed, fed)
        }
        // A click or a cough is too short to be a sentence.
        guard let said = voiced, fed - said.last >= pause else { return }
        voiced = nil
        guard said.last - said.start >= 0.12 else { return }
        let end = fed
        Task { @MainActor in await self.close(at: end) }
    }

    private static func convert(_ buffer: AVAudioPCMBuffer, _ converter: AVAudioConverter?) -> AVAudioPCMBuffer? {
        guard let converter else { return nil }
        let room = AVAudioFrameCount(Double(buffer.frameLength) * converter.outputFormat.sampleRate / buffer.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: room) else { return nil }
        var given = false
        converter.convert(to: out, error: nil) { _, status in
            status.pointee = given ? .noDataNow : .haveData
            defer { given = true }
            return given ? nil : buffer
        }
        return out.frameLength > 0 ? out : nil
    }

    /// The model still holds the last words: they are asked for, then the sentence is handed over.
    @MainActor private func close(at end: Double) async {
        try? await analyzer?.finalize(through: CMTime(seconds: end, preferredTimescale: 16_000))
        try? await Task.sleep(for: .milliseconds(60))
        guard end > cut else { return }
        let whole = (settled + moving).trimmingCharacters(in: .whitespacesAndNewlines)
        let named = Wake.request(whole) != nil || Wake.request(english + englishMoving) != nil
        settled = ""; moving = ""; english = ""; englishMoving = ""; cut = end
        if !whole.isEmpty { onTurn(Wake.request(whole) ?? whole, named) }
    }

    @MainActor private func listenForName(_ text: String, from start: Double, final: Bool) {
        guard start >= cut - 0.05 else { return }
        if final { english += text; englishMoving = "" } else { englishMoving = text }
    }

    @MainActor private func take(_ text: String, from start: Double, final: Bool) {
        guard start >= cut - 0.05 else { return }
        if final { settled += text; moving = "" } else { moving = text }
        let line = (settled + moving).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }
        onPartial(line)
    }
}
