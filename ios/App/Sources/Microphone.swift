import AVFoundation

/// The microphone, open while Hover is on. It is also what lets iOS keep Hover running behind other apps.
@MainActor final class Microphone {
    struct Failure: LocalizedError { var errorDescription: String? { "The microphone couldn’t start. Close the app that uses it, then try again." } }

    var onSilenced: (Bool) -> Void = { _ in }
    private var engine = AVAudioEngine()
    private var feed: (@Sendable (AVAudioPCMBuffer) -> Void)?
    private var watching: [NSObjectProtocol] = []

    static var allowed: Bool { AVAudioApplication.shared.recordPermission == .granted }

    func start(_ feed: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        self.feed = feed
        try open()
        guard watching.isEmpty else { return }
        let center = NotificationCenter.default
        watching = [
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                let began = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue
                MainActor.assumeIsolated { self?.interrupted(began) }
            },
            center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reopen() }
            },
            center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reopen() }
            },
        ]
    }

    func stop() {
        feed = nil
        watching.forEach(NotificationCenter.default.removeObserver); watching = []
        close()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func open() throws {
        guard let feed else { return }
        let session = AVAudioSession.sharedInstance()
        // Music keeps playing.
        try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP])
        try session.setActive(true)
        engine = AVAudioEngine()
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Failure() }
        engine.inputNode.installTap(onBus: 0, bufferSize: 2048, format: format) { @Sendable buffer, _ in feed(buffer) }
        engine.prepare()
        try engine.start()
    }

    private func close() { engine.inputNode.removeTap(onBus: 0); engine.stop() }

    private func reopen() {
        guard feed != nil else { return }
        close()
        do { try open(); onSilenced(false) } catch { onSilenced(true) }
    }

    /// A call or Siri takes the microphone for a while.
    private func interrupted(_ began: Bool) {
        if began { onSilenced(true) } else { reopen() }
    }
}
