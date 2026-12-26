#if os(Windows)
    import Foundation
    @testable import DiveKit

    /// `SelfTest --hear FOLDER`: what the voice detector and the voice model of this PC make of each recording in it (16 kHz mono).
    func hear(_ folder: URL) async -> Int32 {
        let began = Date()
        guard await Parakeet.shared.start() else { print("the voice model did not start"); return 1 }
        print("model ready in \(Int(Date().timeIntervalSince(began) * 1000)) ms")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files.sorted(by: { $0.path < $1.path }) where file.pathExtension == "wav" {
            guard let data = try? Data(contentsOf: file), let mark = data.range(of: Data("data".utf8)) else { continue }
            let pcm = Data(data[(mark.upperBound + 4)...]), start = Date()
            let words = Parakeet.shared.transcribe(pcm: pcm) ?? "nothing"
            let took = Int(Date().timeIntervalSince(start) * 1000)
            let heard = SileroVAD()?.feed(pcm + Data(count: 32_000)).compactMap(\.probability) ?? []
            let speech = heard.count { $0 > SileroVAD.speech }
            print(
                "\(file.lastPathComponent): \(pcm.count / 32) ms of sound in \(took) ms, \(speech) of \(heard.count) windows are speech, \(heard.last ?? 1) at the end: \(words)"
            )
        }
        return 0
    }
#endif
