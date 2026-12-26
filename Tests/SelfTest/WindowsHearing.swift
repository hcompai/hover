#if os(Windows)
    import AppKit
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

    /// `SelfTest --look`: which windows on the desktop are hidden from Holo now.
    func lookAround() -> Int32 {
        let started = Date(), look = HiddenWindows.look()
        print("looked in \(Int(Date().timeIntervalSince(started) * 1000)) ms, \(look.browsers.count) windows of browsers")
        for app in NSWorkspace.shared.runningApplications {
            print("  \(app.processIdentifier) \(app.bundleIdentifier ?? "?") \(HiddenWindows.engine(app).map { "\($0)" } ?? "-")")
        }
        for info in CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [] {
            guard let id = info[kCGWindowNumber as String] as? CGWindowID else { print("no number"); continue }
            print(look.hidden[id] == nil ? "  seen  " : "  HIDDEN", info[kCGWindowOwnerPID as String] ?? "", info[kCGWindowName as String] ?? "")
        }
        return 0
    }

    /// `SelfTest --update INSTALLER VERSION`: what Hover would do with this installer if it were VERSION, signed by the same as the
    /// Hover installed here. Installs it when it passes.
    func update(_ file: URL, over version: String) -> Int32 {
        let installed = URL.applicationSupportDirectory.appendingPathComponent("Programs/Hover/Hover.exe")
        guard let signer = Release.signer(of: installed, online: false) else { print("the Hover installed here is not signed"); return 1 }
        let release = Release(version: Release.version(of: file) ?? "0.0", address: file, sha256: "", size: 1)
        do {
            try Release.checked(file, release, signer: signer, current: version).install(reopens: true)
            print("installing \(release.version) by \(signer)")
            return 0
        } catch Release.Failure.refused(let why) { print("refused: \(why)") } catch { print("\(error)") }
        return 1
    }
#endif
