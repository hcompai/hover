import AudioToolbox
import CoreAudio
import Foundation

/// What the `volume` command asks for: "30", "+10", "-10", "mute" or "unmute".
public enum VolumeChange: Equatable, Sendable {
    case level(Int), by(Int), muted(Bool)

    static let usage = "a level from 0 to 100, a change such as +10 or -10, mute (cuts the sound) or unmute (brings it back at the same level)"

    init?(_ text: String) {
        switch text.lowercased() {
        case "mute": self = .muted(true)
        case "unmute": self = .muted(false)
        default:
            guard let n = Int(text) else { return nil }
            if text.hasPrefix("+") || text.hasPrefix("-") {
                guard n != 0, (-100...100).contains(n) else { return nil }
                self = .by(n)
            } else {
                guard n <= 100 else { return nil }
                self = .level(n)
            }
        }
    }
}

/// Where the Mac plays its sound. The self-tests bring their own, so they never change the Mac's.
@MainActor protocol SoundOutput {
    /// 0 to 100; nil when the Mac cannot set it (many screens have only their own buttons).
    var level: Int? { get }
    /// Nil when the Mac cannot mute it.
    var muted: Bool? { get }
    func set(level: Int)
    func set(muted: Bool)
}

extension SoundOutput {
    /// Makes the change and says what the output reports after it. Throws when the output did not take it.
    func apply(_ change: VolumeChange) async throws -> String {
        let before = level
        let target: Int
        switch change {
        case .muted(let on):
            guard let was = muted else {
                throw InputError(before == nil ? Self.fixed : "This sound output has no mute. Its volume can be set to 0 instead.")
            }
            set(muted: on)
            guard await settles({ muted == on }) else { throw InputError("Not done: the sound is still \(on ? "on" : "muted").") }
            return "The sound \(was == on ? "was already" : "is now") \(on ? "muted" : "on")" + (level.map { ", with the volume at \($0)%" } ?? "")
                + Self.source
        case .level(let n): target = n
        case .by(let n): target = min(100, max(0, (before ?? 0) + n))
        }
        guard let before else { throw InputError(Self.fixed) }
        // As with the volume keys: sound that is turned up, or set to a level, is heard.
        if muted == true, target > before || change == .level(target), target > 0 { set(muted: false) }
        set(level: target)
        // Some outputs have only a few levels: moving to the nearest one counts.
        func reached() -> Bool { level.map { abs($0 - target) <= ($0 == before ? 1 : 4) } ?? false }
        guard await settles(reached), let now = level else {
            throw InputError("Not done: the sound output did not take it. Its volume is \(level.map { "\($0)%" } ?? "unknown").")
        }
        return "The volume is now \(now)% (it was \(before)%)" + (muted == true ? ", still muted" : "") + Self.source
    }

    private static var source: String { ". Read from the Mac: the screen does not show it." }
    private static var fixed: String {
        "This sound output has no volume the Mac can set (often a screen). Tell the user to use the buttons on the device, or to choose another output."
    }

    /// Wireless outputs take a moment to report a change.
    private func settles(_ done: () -> Bool) async -> Bool {
        for _ in 0..<15 where !done() { try? await Task.sleep(nanoseconds: 30_000_000) }
        return done()
    }
}

#if os(macOS)
    /// The output chosen in System Settings, through CoreAudio. It needs no permission.
    struct DefaultSoundOutput: SoundOutput {
        private let device: AudioObjectID

        /// Nil when the Mac has no sound output.
        init?() {
            let system = AudioObjectID(kAudioObjectSystemObject)
            guard let id = Self.read(kAudioHardwarePropertyDefaultOutputDevice, of: system, scope: kAudioObjectPropertyScopeGlobal, as: AudioObjectID(0)),
                id != 0
            else { return nil }
            device = id
        }

        /// The level of the menu bar's slider, whatever the channels of the device.
        private static let volume = kAudioHardwareServiceDeviceProperty_VirtualMainVolume

        var level: Int? { settable(Self.volume, as: Float32(0)).map { Int(($0 * 100).rounded()) } }
        var muted: Bool? { settable(kAudioDevicePropertyMute, as: UInt32(0)).map { $0 != 0 } }
        func set(level: Int) { write(Self.volume, Float32(level) / 100) }
        func set(muted: Bool) { write(kAudioDevicePropertyMute, UInt32(muted ? 1 : 0)) }

        private static func address(_ property: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> AudioObjectPropertyAddress {
            AudioObjectPropertyAddress(mSelector: property, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        }

        private static func read<T: BitwiseCopyable>(
            _ property: AudioObjectPropertySelector, of object: AudioObjectID, scope: AudioObjectPropertyScope, as start: T
        ) -> T? {
            var address = address(property, scope), value = start, size = UInt32(MemoryLayout<T>.size)
            return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
        }

        /// The value of a property the Mac can change; nil for one it can only read.
        private func settable<T: BitwiseCopyable>(_ property: AudioObjectPropertySelector, as start: T) -> T? {
            var address = Self.address(property, kAudioDevicePropertyScopeOutput), can = DarwinBoolean(false)
            guard AudioObjectHasProperty(device, &address), AudioObjectIsPropertySettable(device, &address, &can) == noErr, can.boolValue else { return nil }
            return Self.read(property, of: device, scope: kAudioDevicePropertyScopeOutput, as: start)
        }

        /// What it did is read back by `apply`.
        private func write<T: BitwiseCopyable>(_ property: AudioObjectPropertySelector, _ value: T) {
            var address = Self.address(property, kAudioDevicePropertyScopeOutput), value = value
            AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<T>.size), &value)
        }
    }
#endif
