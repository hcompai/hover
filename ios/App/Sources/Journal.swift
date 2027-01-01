import CellUse
import DiveKit
import Foundation

/// The last steps of the connection, in Caches, to find what went wrong. Never a pairing code, a request or a screen.
@MainActor enum Journal {
    private static let file = URL.cachesDirectory.appendingPathComponent("journal.txt")
    private static var lines = (try? String(contentsOf: file, encoding: .utf8))?.split(separator: "\n").suffix(0).map(String.init) ?? []

    static func note(_ line: String) {
        lines = lines.suffix(1999) + [Date().formatted(.iso8601) + " " + line]
        try? lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
    }

    static func note(_ state: PhoneConnectionState) {
        let line =
            switch state {
            case .idle: "idle"
            case .startingTunnel: "starting"
            case .pairingRequired: "pairing required"
            case .pairing(let code): code == nil ? "pairing" : "pairing, code shown"
            case .chooseDevice(let devices): "choose among \(devices.count)"
            case .connecting: "connecting"
            case .checkingReadiness: "checking"
            case .ready: "ready"
            case .needsAction(let issue): "problem: \(issue)"
            case .stopping: "stopping"
            }
        note(line)
    }
}

/// Holo, with its answer times in the journal.
struct TimedMind: Mind {
    let mind: HoloMind
    func next(_ messages: [Message], hard: Bool) async throws -> (text: String, calls: [HoloClient.ToolCall]) {
        let began = Date()
        #if targetEnvironment(simulator)
            // What Holo sees, to understand a wrong move. Never on a phone.
            if case .image(let url)? = messages.last?.parts?.first(where: { if case .image = $0 { true } else { false } }),
                let data = Data(base64Encoded: String(url.dropFirst(23)))
            {
                let folder = URL.cachesDirectory.appendingPathComponent("seen");
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try? data.write(to: folder.appendingPathComponent("\(Int(began.timeIntervalSince1970 * 1000)).jpg"))
            }
        #endif
        defer { let ms = Int(Date().timeIntervalSince(began) * 1000); Task { @MainActor in Journal.note("Holo\(hard ? ", thinking" : ""): \(ms) ms") } }
        return try await mind.next(messages, hard: hard)
    }
    func judge(_ action: String, request: String, crop: Data) async -> RiskJudge.Verdict? {
        let began = Date()
        defer { let ms = Int(Date().timeIntervalSince(began) * 1000); Task { @MainActor in Journal.note("judge: \(ms) ms") } }
        let verdict = await mind.judge(action, request: request, crop: crop)
        await Journal.note("verdict: \(verdict?.effect.rawValue ?? "none given")")
        return verdict
    }
}
