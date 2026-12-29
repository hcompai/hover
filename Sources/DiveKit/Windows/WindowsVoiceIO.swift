#if os(Windows) || os(Linux)
    import AVFoundation
    import CHoverWin
    import Foundation

    /// The Windows side of `VoiceIO.swift`: the microphone through WASAPI, or through Windows' echo canceller when the PC's own driver
    /// has none, always as 16 kHz mono; and a 24 kHz player.
    public final class VoiceIO: @unchecked Sendable {
        public enum VoiceError: Error, CustomStringConvertible {
            case microphoneDenied, echoCancellationUnavailable, engine(String)
            public var description: String {
                switch self {
                case .microphoneDenied: return "Microphone access is off"
                case .echoCancellationUnavailable: return "Echo cancellation unavailable. Check your audio devices."
                case .engine(let m): return "Couldn’t open the microphone: \(m)"
                }
            }
        }

        /// Called on an audio thread with ~100 ms of 16 kHz mono PCM16.
        public var onMicrophone: ((Data) -> Void)?
        /// Input level 0…1, for the UI.
        public var onLevel: ((Float) -> Void)?
        /// Microphone input after echo cancellation, shared by all recognizers.
        public var onBuffer: ((AVAudioPCMBuffer) -> Void)?
        /// The microphone was opened again after it went quiet (another device, sleep); any queue.
        public var onReopened: (() -> Void)?
        /// The microphone went quiet and could not be opened again; any queue. Capture has stopped.
        public var onLost: ((String) -> Void)?
        public private(set) var muted = false
        public private(set) var echoCancellationActive = false

        static func wantsEchoCancellation(_ defaults: UserDefaults = Preferences.store) -> Bool {
            defaults.object(forKey: "voiceProcessing") == nil || defaults.bool(forKey: "voiceProcessing")
        }

        static func calibrationKey(_ microphone: String, processed: Bool) -> String { processed ? microphone + ".aec" : microphone }

        private var microphone: OpaquePointer?, player: OpaquePointer?
        /// Opening, closing and checking the devices happen here, one at a time.
        private let control = DispatchQueue(label: "hover.voiceio", qos: .userInitiated)
        private var health = CaptureHealth(now: 0)
        private var openedMicrophone = ""
        private var watch: DispatchSourceTimer?
        private var lastError = "no sound from it"
        private let format = AVAudioFormat(standardFormatWithSampleRate: Double(HV_MIC_RATE), channels: 1)!
        private var pending = Data()
        private let lock = NSLock()
        private var scheduled = 0
        private var quietUntil = Date.distantPast
        /// The capture thread said that the device is gone.
        private var gone = false
        public private(set) var running = false

        public init() {}

        /// Windows asks nothing for a desktop app: the user turns the microphone off for all of them in Settings.
        public static var permission: String { hv_privacy_allows("microphone") ? "authorized" : "denied" }

        /// The microphone in use (its learned voice level is kept apart from the others).
        public static var microphoneID: String {
            var id = [UInt16](repeating: 0, count: 512)
            let count = Int(hv_mic_id(&id, Int32(id.count)))
            return count > 0 ? String(decoding: id.prefix(count), as: UTF16.self) : "default"
        }

        public static func requestAccess() async -> Bool { permission == "authorized" }

        /// Whether the model's voice is still playing.
        public var speaking: Bool { lock.withLock { scheduled > 0 } }

        public func start() async throws {
            guard !running else { return }
            guard await Self.requestAccess() else { throw VoiceError.microphoneDenied }
            try control.sync {
                lock.withLock { health = CaptureHealth(now: Self.now()) }
                try open()
                running = true
                let timer = DispatchSource.makeTimerSource(queue: control)
                timer.schedule(deadline: .now() + 1, repeating: 1)
                timer.setEventHandler { [weak self] in self?.checkHealth() }
                timer.resume()
                watch = timer
            }
        }

        private static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

        private func checkHealth() {
            guard running else { return }
            let same = Self.microphoneID == openedMicrophone
            switch lock.withLock({ health.check(now: Self.now(), intact: !gone && same) }) {
            case .fine: return
            case .reopen:
                close()
                do { try open(); onReopened?() } catch { lastError = "\(error)" }
            case .lost:
                shutDown()
                onLost?("The microphone stopped: \(lastError)")
            }
        }

        private func open() throws {
            openedMicrophone = Self.microphoneID
            lock.withLock { gone = false }
            let echo = Self.wantsEchoCancellation(), me = Unmanaged.passUnretained(Reference(self)).toOpaque()
            var status: Int32 = 0
            microphone = hv_mic_open(
                echo,
                { me, samples, count in
                    guard let io = Unmanaged<Reference>.fromOpaque(me!).takeUnretainedValue().io else { return }
                    if let samples { io.heard(samples, Int(count)) } else { io.lock.withLock { io.gone = true } }
                }, me, &status)
            switch Int(status) {
            case HV_MIC_OK: break
            case HV_MIC_DENIED: throw VoiceError.microphoneDenied
            case HV_MIC_NONE: throw VoiceError.engine("no microphone input")
            case HV_MIC_NO_ECHO: throw VoiceError.echoCancellationUnavailable
            default: throw VoiceError.engine("Windows could not start it")
            }
            echoCancellationActive = echo
            player = hv_player_open(24_000, { me in Unmanaged<Reference>.fromOpaque(me!).takeUnretainedValue().io?.played() }, me)
        }

        /// What the audio threads hold: they may answer once more while this object goes away.
        private final class Reference {
            weak var io: VoiceIO?
            init(_ io: VoiceIO) { self.io = io }
        }

        public func stop() {
            control.sync {
                guard running else { return }
                shutDown()
            }
        }

        private func shutDown() {
            watch?.cancel(); watch = nil
            running = false
            close()
        }

        private func close() {
            if let microphone { hv_mic_close(microphone) }
            if let player { hv_player_close(player) }
            microphone = nil; player = nil
            echoCancellationActive = false
            lock.withLock {
                scheduled = 0; pending.removeAll()
            }
        }

        deinit { close() }

        public func setMuted(_ on: Bool) { muted = on }

        /// Keep the gate, speech recognizer and 16 kHz conversion on the same
        /// microphone channel. Never downmix auxiliary channels into a voice turn.
        static func microphoneBuffer(_ buffer: AVAudioPCMBuffer, processed: Bool) -> AVAudioPCMBuffer? {
            guard processed, buffer.format.channelCount > 1 else { return buffer }
            guard let source = buffer.floatChannelData?[0],
                let format = AVAudioFormat(standardFormatWithSampleRate: buffer.format.sampleRate, channels: 1),
                let mono = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength), let dst = mono.floatChannelData?[0]
            else { return nil }
            mono.frameLength = buffer.frameLength
            let stride = buffer.stride
            for i in 0..<Int(buffer.frameLength) { dst[i] = source[i * stride] }
            return mono
        }

        #if DEBUG
            /// `HOVER_MIC=recording.wav` (16 kHz mono): heard instead of the microphone, two seconds after it opens, for a PC without one.
            private static let rehearsal = ProcessInfo.processInfo.environment["HOVER_MIC"].flatMap(Rehearsal.init)
            private final class Rehearsal: @unchecked Sendable {
                private let samples: [Float], lock = NSLock()
                private var at = -32_000
                init?(_ path: String) {
                    guard let file = try? Data(contentsOf: URL(fileURLWithPath: path)), let mark = file.range(of: Data("data".utf8)) else { return nil }
                    samples = Data(file[(mark.upperBound + 4)...]).withUnsafeBytes { $0.bindMemory(to: Int16.self).map { Float($0) / 32768 } }
                }
                func next(_ count: Int) -> [Float] {
                    lock.withLock {
                        defer { at += count }
                        return (at..<at + count).map { samples.indices.contains($0) ? samples[$0] : 0 }
                    }
                }
            }
        #endif

        /// On the capture thread.
        private func heard(_ samples: UnsafePointer<Float>, _ count: Int) {
            #if DEBUG
                if let played = Self.rehearsal?.next(count) { return played.withUnsafeBufferPointer { take($0.baseAddress!, count) } }
            #endif
            take(samples, count)
        }
        private func take(_ samples: UnsafePointer<Float>, _ count: Int) {
            lock.withLock { health.heard(at: Self.now()) }
            guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else { return }
            buffer.frameLength = AVAudioFrameCount(count)
            buffer.floatChannelData![0].update(from: samples, count: count)
            if !muted, !speaking { onBuffer?(buffer) }
            var peak: Float = 0
            for i in stride(from: 0, to: count, by: 8) { peak = max(peak, abs(samples[i])) }
            onLevel?(min(1, peak * 2))
            guard onMicrophone != nil else { return }
            let pcm = (0..<count).map { Int16(max(-32768, min(32767, samples[$0] * 32768))) }
            let chunk = pcm.withUnsafeBytes { Data($0) }
            lock.lock()
            // Echo gate: while the model's voice plays (and briefly after), send silence so the
            // model never hears itself through the speakers.
            let echo = scheduled > 0 || Date() < quietUntil
            pending.append(muted || echo ? Data(count: chunk.count) : chunk)
            let ready = pending.count >= 3200 ? pending : nil  // 100 ms
            if ready != nil { pending.removeAll(keepingCapacity: true) }
            lock.unlock()
            if let ready { onMicrophone?(ready) }
        }

        private func played() {
            lock.withLock {
                scheduled = max(0, scheduled - 1)
                if scheduled == 0 { quietUntil = Date().addingTimeInterval(0.4) }
            }
        }

        /// Plays model audio (24 kHz mono PCM16).
        public func play(_ pcm: Data) {
            guard running, let player, pcm.count >= 2 else { return }
            let samples = pcm.withUnsafeBytes { $0.bindMemory(to: Int16.self).map { Float(Int16(littleEndian: $0)) / 32768 } }
            lock.withLock { scheduled += 1 }
            if !hv_player_play(player, samples, Int32(samples.count)) { played() }
        }

        /// The user talked over the model: drop what is queued.
        public func flush() {
            guard running, let player else { return }
            hv_player_flush(player)
            lock.withLock {
                scheduled = 0; quietUntil = Date().addingTimeInterval(0.4)
            }
        }
    }
#endif
