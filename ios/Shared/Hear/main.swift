import DiveKit
import AVFoundation
import Foundation
@available(macOS 26, *) struct Hear {
    static func main() async throws {
        let a = CommandLine.arguments
        let h = await Hearing()
        await MainActor.run {
            h.onTurn = { print("\($1 ? "HOVER" : "  -  ") |\($0)|\(Wake.stops($0) ? " STOP" : "")") }
            h.onFailure = { print("FAIL \($0)") }
        }
        try await h.start(locale: Locale(identifier: a[1]))
        for p in a.dropFirst(2) {
            let f = try AVAudioFile(forReading: URL(fileURLWithPath: p))
            while f.framePosition < f.length {
                let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 2048)!
                try f.read(into: b, frameCount: 2048); if b.frameLength == 0 { break }
                h.feed(b); try await Task.sleep(for: .seconds(Double(b.frameLength) / b.format.sampleRate))
            }
            for _ in 0..<90 {
                let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 512)!; b.frameLength = 512; memset(b.floatChannelData![0], 0, 2048)
                h.feed(b); try await Task.sleep(for: .seconds(512 / b.format.sampleRate))
            }
        }
        try await Task.sleep(for: .seconds(1)); await h.stop()
    }
}

if #available(macOS 26, *) { try await Hear.main() }
