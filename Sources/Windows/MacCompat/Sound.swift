import CHoverWin
import Foundation

// Just enough of AVFoundation for the shared code: buffers of samples, their conversion, and the spoken replies.

public typealias AVAudioFrameCount = UInt32
public enum AVAudioCommonFormat: UInt, Sendable { case pcmFormatFloat32 = 1, pcmFormatInt16 = 3 }

public final class AVAudioFormat: Equatable, @unchecked Sendable {
    public let commonFormat: AVAudioCommonFormat, sampleRate: Double, channelCount: UInt32, isInterleaved: Bool
    public init?(commonFormat: AVAudioCommonFormat, sampleRate: Double, channels: UInt32, interleaved: Bool) {
        guard sampleRate > 0, channels > 0 else { return nil }
        (self.commonFormat, self.sampleRate, channelCount, isInterleaved) = (commonFormat, sampleRate, channels, interleaved)
    }
    public convenience init?(standardFormatWithSampleRate rate: Double, channels: UInt32) {
        self.init(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: false)
    }
    public static func == (a: AVAudioFormat, b: AVAudioFormat) -> Bool {
        a.commonFormat == b.commonFormat && a.sampleRate == b.sampleRate && a.channelCount == b.channelCount && a.isInterleaved == b.isInterleaved
    }
}

public final class AVAudioPCMBuffer: @unchecked Sendable {
    public let format: AVAudioFormat, frameCapacity: AVAudioFrameCount
    public var frameLength: AVAudioFrameCount = 0
    public var stride: Int { format.isInterleaved ? Int(format.channelCount) : 1 }
    private var floats: [UnsafeMutablePointer<Float>] = [], shorts: [UnsafeMutablePointer<Int16>] = []
    private let floatTable: UnsafeMutablePointer<UnsafeMutablePointer<Float>>?, shortTable: UnsafeMutablePointer<UnsafeMutablePointer<Int16>>?

    public init?(pcmFormat: AVAudioFormat, frameCapacity: AVAudioFrameCount) {
        (format, self.frameCapacity) = (pcmFormat, frameCapacity)
        let channels = Int(pcmFormat.channelCount), planes = pcmFormat.isInterleaved ? 1 : channels
        let count = max(1, Int(frameCapacity) * (pcmFormat.isInterleaved ? channels : 1))
        if pcmFormat.commonFormat == .pcmFormatFloat32 {
            for _ in 0..<planes { let p = UnsafeMutablePointer<Float>.allocate(capacity: count); p.initialize(repeating: 0, count: count); floats.append(p) }
            floatTable = .allocate(capacity: channels); shortTable = nil
            for c in 0..<channels { (floatTable! + c).initialize(to: pcmFormat.isInterleaved ? floats[0] + c : floats[c]) }
        } else {
            for _ in 0..<planes { let p = UnsafeMutablePointer<Int16>.allocate(capacity: count); p.initialize(repeating: 0, count: count); shorts.append(p) }
            shortTable = .allocate(capacity: channels); floatTable = nil
            for c in 0..<channels { (shortTable! + c).initialize(to: pcmFormat.isInterleaved ? shorts[0] + c : shorts[c]) }
        }
    }
    deinit {
        floats.forEach { $0.deallocate() }; shorts.forEach { $0.deallocate() }
        floatTable?.deallocate(); shortTable?.deallocate()
    }
    public var floatChannelData: UnsafePointer<UnsafeMutablePointer<Float>>? { floatTable.map { UnsafePointer($0) } }
    public var int16ChannelData: UnsafePointer<UnsafeMutablePointer<Int16>>? { shortTable.map { UnsafePointer($0) } }

    func sample(_ frame: Int, channel: Int = 0) -> Float {
        if let floatTable { return floatTable[channel][frame * stride] }
        return Float(shortTable![channel][frame * stride]) / 32768
    }
}

public enum AVAudioConverterInputStatus: Int, Sendable { case haveData = 0, noDataNow, endOfStream }
public enum AVAudioConverterOutputStatus: Int, Sendable { case haveData = 0, inputRanDry, endOfStream, error }

/// The first channel at another rate. The microphone comes at the rate that is asked for, so this only changes the kind of number; for
/// other sounds each sample is the mean of what it covers, or a line between two when there are fewer.
public final class AVAudioConverter: @unchecked Sendable {
    public let inputFormat: AVAudioFormat, outputFormat: AVAudioFormat
    /// The end of what came before, and where the next sample is in it.
    private var rest: [Float] = [], at = 0.0

    public init?(from: AVAudioFormat, to: AVAudioFormat) {
        guard to.channelCount == 1 else { return nil }
        (inputFormat, outputFormat) = (from, to)
    }

    @discardableResult public func convert(
        to out: AVAudioPCMBuffer, error: UnsafeMutablePointer<NSError?>?,
        withInputFrom block: (AVAudioFrameCount, UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioPCMBuffer?
    ) -> AVAudioConverterOutputStatus {
        var written = 0
        let capacity = Int(out.frameCapacity)
        func write(_ v: Float) {
            if let f = out.floatChannelData?[0] {
                f[written] = v
            } else {
                out.int16ChannelData![0][written] = Int16(max(-32768, min(32767, (v * 32768).rounded())))
            }
            written += 1
        }
        defer { out.frameLength = AVAudioFrameCount(written) }
        let step = inputFormat.sampleRate / outputFormat.sampleRate
        while true {
            while written < capacity {
                if step == 1 {
                    guard Int(at) < rest.count else { break }
                    write(rest[Int(at)])
                } else if step > 1 {
                    let end = at + step
                    guard Int(end) < rest.count else { break }
                    var sum: Float = 0, weight: Float = 0, i = Int(at)
                    while Double(i) < end {
                        let part = Float(min(end, Double(i + 1)) - max(at, Double(i)))
                        sum += rest[i] * part; weight += part; i += 1
                    }
                    write(sum / weight)
                } else {
                    let i = Int(at), t = Float(at - Double(i))
                    guard i + 1 < rest.count else { break }
                    write(rest[i] * (1 - t) + rest[i + 1] * t)
                }
                at += step
            }
            let used = min(rest.count, Int(at))
            rest.removeFirst(used); at -= Double(used)
            if written == capacity { return .haveData }
            var status = AVAudioConverterInputStatus.haveData
            guard let more = block(out.frameCapacity, &status), status == .haveData, more.frameLength > 0 else {
                return written > 0 ? .haveData : status == .endOfStream ? .endOfStream : .inputRanDry
            }
            for i in 0..<Int(more.frameLength) { rest.append(more.sample(i)) }
        }
    }
}

// MARK: spoken replies

public let AVSpeechUtteranceDefaultSpeechRate: Float = 0.5
public enum AVSpeechBoundary: Sendable { case immediate, word }
public struct AVSpeechSynthesisVoice: Sendable {
    public let language: String
    public init?(language: String?) { guard let language, !language.isEmpty else { return nil }; self.language = language }
}
public final class AVSpeechUtterance: @unchecked Sendable {
    public let speechString: String
    public var voice: AVSpeechSynthesisVoice?, rate = AVSpeechUtteranceDefaultSpeechRate
    public init(string: String) { speechString = string }
}
public protocol AVSpeechSynthesizerDelegate: AnyObject {
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance)
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance)
}
public final class AVSpeechSynthesizer: @unchecked Sendable {
    public weak var delegate: AVSpeechSynthesizerDelegate?
    private let lock = NSLock()
    private var voice: OpaquePointer?, waiting: [UInt32: AVSpeechUtterance] = [:], last: UInt32 = 0
    public init() {}
    deinit { if let voice { hv_voice_close(voice) } }

    public func speak(_ u: AVSpeechUtterance) {
        let (id, voice): (UInt32, OpaquePointer?) = lock.withLock {
            if self.voice == nil {
                self.voice = hv_voice_open(
                    { me, id, finished in Swift.Unmanaged<AVSpeechSynthesizer>.fromOpaque(me!).takeUnretainedValue().ended(id, finished) },
                    Swift.Unmanaged.passUnretained(self).toOpaque())
            }
            last &+= 1
            waiting[last] = u
            return (last, self.voice)
        }
        var text = Array(u.speechString.utf16) + [0]
        // 0.5 is the usual pace, and 1 about three times faster, which is Windows' 10.
        hv_voice_say(voice, id, &text, u.voice?.language, Int32(((u.rate - 0.5) * 20).rounded()))
    }
    @discardableResult public func stopSpeaking(at boundary: AVSpeechBoundary) -> Bool {
        guard let voice = lock.withLock({ self.voice }) else { return false }
        hv_voice_stop(voice)
        return true
    }
    private func ended(_ id: UInt32, _ finished: Bool) {
        guard let u = lock.withLock({ waiting.removeValue(forKey: id) }) else { return }
        if finished { delegate?.speechSynthesizer(self, didFinish: u) } else { delegate?.speechSynthesizer(self, didCancel: u) }
    }
}
