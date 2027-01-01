#if targetEnvironment(simulator)
    extension Int { fileprivate var nonZero: Int? { self == 0 ? nil : self } }
    import CellUse
    import DiveKit
    import Network
    import UIKit

    /// The simulator's hands: same gestures and pauses as on a phone, made by the bench (Bench/Bench.swift).
    @MainActor final class Hands: Phone {
        struct Failure: LocalizedError { let errorDescription: String? }
        static let tunnelIsOn = true, isLocal = true
        static func listen() {}
        static func configuration() throws -> URL { throw Failure(errorDescription: "Not in the simulator.") }
        var onPairing: (PhoneConnectionState) -> Void = { _ in }
        var keys = KeyBook.us
        private var settled = Date.distantPast

        init() throws {}
        func pair() async throws {}
        func connect() async throws {}
        func disconnect() async {}
        func type(_ strokes: [Stroke]) async throws {}

        func look() async throws -> Data {
            // Never in its own app: its buttons are for the user.
            if UIApplication.shared.applicationState == .active { try await perform(.home) }
            if Island.covers() {
                _ = try await send(["do": "touch", "x": 0.5, "y": 0.075, "toX": 0.5, "toY": 0.005, "hold": 0.02, "move": 0.12])
                settled = Date(timeIntervalSinceNow: 0.35)
            }
            let began = Date(); defer { Journal.note("screen: \(Int(Date().timeIntervalSince(began) * 1000)) ms") }
            let wait = settled.timeIntervalSinceNow
            if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
            guard let image = UIImage(data: try await send(["do": "screen"])) else { throw Failure(errorDescription: "No screen from the bench.") }
            let scale = CGFloat(UserDefaults.standard.integer(forKey: "shot").nonZero ?? 1560) / max(image.size.width, image.size.height),
                size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
            let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
            return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.85) { _ in
                image.draw(in: CGRect(origin: .zero, size: size))
            }
        }

        func perform(_ gesture: Gesture) async throws {
            Journal.note("→ \(gesture)")
            defer { settled = Date(timeIntervalSinceNow: 0.25) }
            func touch(_ x: Double, _ y: Double, _ toX: Double, _ toY: Double, hold: Double = 0.06, move: Double = 0) async throws {
                _ = try await send(["do": "touch", "x": x, "y": y, "toX": toX, "toY": toY, "hold": hold, "move": move])
            }
            switch gesture {
            case .tap(_, let x, let y): try await touch(x, y, x, y)
            case .hold(_, let x, let y, let seconds): try await touch(x, y, x, y, hold: seconds)
            case .swipe(let x, let y, let toX, let toY): try await touch(x, y, toX, toY, move: 0.31)
            case .write(_, let text, let x, let y, let replacing):
                if x >= 0 {
                    try await touch(x, y, x, y)
                    try await Task.sleep(for: .milliseconds(700))
                }
                _ = try await send(["do": "type", "text": text, "all": replacing])
            case .home: _ = try await send(["do": "home"])
            case .openApp(let name):
                if let id = Apps.identifier(name), (try? await send(Data(id.utf8), port: 8766)) != nil { return }
                _ = try await send(["do": "home"])
                try await Task.sleep(for: .milliseconds(600))
                try await touch(0.5, 0.3, 0.5, 0.77, move: 0.31)
                try await Task.sleep(for: .milliseconds(850))
                _ = try await send(["do": "type", "text": name, "all": true])
                try await Task.sleep(for: .milliseconds(650))
                _ = try await send(["do": "type", "text": "\n"])
                try await Task.sleep(for: .milliseconds(350))
            case .wait(let seconds): try await Task.sleep(for: .seconds(seconds))
            case .answer, .quick: break
            }
        }

        func quick(_ quick: Quick) async throws -> String {
            Journal.note("→ \(quick)")
            guard case .open(let url, _) = quick else {
                let said = try await Shortcut.run(quick)
                if let page = Shortcut.page(quick) { _ = try? await send(Data(page.absoluteString.utf8), port: 8766) }
                return said
            }
            return try await PageText.alongside(url) { _ = try await send(Data((Quick.onTheWeb(url) ?? url).absoluteString.utf8), port: 8766) }
        }

        private func send(_ request: [String: Any]) async throws -> Data {
            try await send(try JSONSerialization.data(withJSONObject: request), port: 8765)
        }

        private func send(_ text: Data, port: UInt16) async throws -> Data {
            let line = text + [10]
            let data = try await Task.detached { () throws -> Data in
                let s = socket(AF_INET, SOCK_STREAM, 0); defer { close(s) }
                var a = sockaddr_in(); a.sin_len = 16; a.sin_family = sa_family_t(AF_INET); a.sin_port = port.bigEndian;
                a.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
                guard withUnsafePointer(to: &a, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(s, $0, 16) } }) == 0 else {
                    throw Failure(errorDescription: "The bench is not running.")
                }
                _ = line.withUnsafeBytes { write(s, $0.baseAddress!, $0.count) }
                var out = Data(), buffer = [UInt8](repeating: 0, count: 1 << 16)
                while case let n = read(s, &buffer, buffer.count), n > 0 { out.append(contentsOf: buffer[0..<n]) }
                return out
            }.value
            if data.prefix(6) == Data("error:".utf8) { throw Failure(errorDescription: String(decoding: data, as: UTF8.self)) }
            return data
        }
    }

    /// `-bench YES`: requests come from Caches/ask.txt instead of the microphone, and the journal also says what Hover does and answers.
    /// While Hover asks for a yes, the file answers it: "yes" or "no".
    extension Session {
        func bench() async {
            let file = URL.cachesDirectory.appendingPathComponent("ask.txt")
            begin()
            Brain.kept = (UserDefaults.standard.integer(forKey: "kept").nonZero ?? 1) - 1
            Journal.note("bench ready, account \(account)")
            var last = state
            while !Task.isCancelled {
                if state != last { last = state; Journal.note("[\(state.phase.rawValue)] \(state.text)\n") }
                if let words = try? String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), !words.isEmpty {
                    try? FileManager.default.removeItem(at: file)
                    Journal.note("« \(words)")
                    if words == "stop" {
                        halt()
                    } else if let id = state.question, ["yes", "no"].contains(words) {
                        answer(id, words == "yes")
                    } else {
                        // As when it is said: the words show in the island first.
                        show(heard: words)
                        try? await Task.sleep(for: .seconds(1.6))
                        run(words)
                    }
                }
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
    }
#endif
