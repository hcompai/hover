import CryptoKit
import Foundation
@testable import DiveKit

/// The voice model's download, from local files instead of the network.
func voiceDownloadChecks() async {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("hover-voice-test-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: root) }
    let source = root.appendingPathComponent("source", isDirectory: true), home = root.appendingPathComponent("home/parakeet")
    let draft = root.appendingPathComponent("home/parakeet.download")
    func put(_ path: String, _ text: String) -> ParakeetDownload.File {
        let url = source.appendingPathComponent(path), data = Data(text.utf8)
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url)
        return .init(path: path, size: Int64(data.count), sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
    }
    func install(_ files: [ParakeetDownload.File]) async -> ParakeetDownload.Failure? {
        do { try await ParakeetDownload.install(files, from: source, to: home) { _ in }; return nil } catch { return error as? ParakeetDownload.Failure }
    }
    func text(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    let good = put("Encoder.mlmodelc/weights/weight.bin", "weights"), other = put("vocab.json", "words")
    // The same size with other contents: only the checksum tells.
    try? Data("w0rds".utf8).write(to: source.appendingPathComponent("vocab.json"))
    let damaged = await install([good, other])
    check(damaged == .damaged && !fm.fileExists(atPath: home.path), "a file that is not the expected one is never installed")
    check(text(draft.appendingPathComponent(good.path)) == "weights", "files already checked stay for the next try")

    _ = put("vocab.json", "words")
    try? fm.removeItem(at: source.appendingPathComponent(good.path))
    let retried = await install([good, other])
    check(
        retried == nil && text(home.appendingPathComponent(good.path)) == "weights" && text(home.appendingPathComponent("vocab.json")) == "words"
            && !fm.fileExists(atPath: draft.path), "the next try downloads only what is missing, then installs everything")

    check(
        ParakeetDownload.source.scheme == "https" && ParakeetDownload.files.allSatisfy { $0.sha256.count == 64 && $0.size > 0 }
            && (Parakeet.parts.map { $0 + (onWindows ? ".onnx" : ".mlmodelc") } + [Parakeet.vocabulary]).allSatisfy { part in
                ParakeetDownload.files.contains { $0.path == part || $0.path.hasPrefix(part + "/") }
            }, "every part of the model is downloaded over HTTPS with a checksum")
}
