#if !targetEnvironment(simulator)
    import CellUse
    import CellUseRuntime
    import CellUseTunnel
    import DeviceHubClient
    import DeviceHubCore
    import DeviceHubLive
    import DiveKit
    import PhoneProbeCore
    import PhoneProbeRouting
    import UIKit

    /// The screen and the touches of this iPhone, through Apple's developer services. Connected only while Hover works.
    @MainActor final class Hands: Phone {
        enum Failure: LocalizedError {
            case notPaired, noKeys, setup(PhoneSetupIssue), noScreen, sideways
            var errorDescription: String? {
                switch self {
                case .noKeys: "Hover couldn’t save its settings. Check the free space on this iPhone."
                case .notPaired: "Pair Hover with this iPhone first."
                case .setup(let issue): issue == .unreachable ? "Turn on the local VPN and Wi-Fi, then try again." : issue.message
                case .noScreen: "Hover can’t see the screen. Keep the iPhone unlocked."
                case .sideways: "Hold the iPhone upright, then try again."
                }
            }
        }

        static let tunnel = TunnelConfiguration.standard
        /// The VPN app is on: it carries the connection from the iPhone to itself.
        static var tunnelIsOn: Bool {
            guard let route = try? ConnectionRoute(mode: .localVPN, peer: tunnel.deviceAddress) else { return false }
            return VPNRouteCheck.status(for: route) == .tunnel
        }

        /// Hover's end of the local VPN, so that nothing goes through another machine.
        private static var made: Mirror?
        private static var mirror: Mirror? {
            if made == nil { made = localKeys(make: false).flatMap { try? Mirror(keys: $0) } }
            return made
        }
        static var isLocal: Bool { mirror?.inUse ?? false }

        private static func localKeys(make: Bool) -> Mirror.Keys? {
            if let kept = Vault.get("MIRROR_KEYS").flatMap({ Data(base64Encoded: $0) }), let keys = try? JSONDecoder().decode(Mirror.Keys.self, from: kept) {
                return keys
            }
            guard make, let data = try? JSONEncoder().encode(Mirror.Keys.make()), Vault.set("MIRROR_KEYS", data.base64EncodedString()) else { return nil }
            return try? JSONDecoder().decode(Mirror.Keys.self, from: data)
        }

        /// The file that the WireGuard app imports.
        static func configuration() throws -> URL {
            guard let keys = localKeys(make: true) else { throw Failure.noKeys }
            let file = URL.temporaryDirectory.appendingPathComponent("Hover.conf")
            try Data(keys.configuration(port: Mirror.port).utf8).write(to: file, options: [.atomic, .completeFileProtection])
            return file
        }

        /// Answers WireGuard, and knocks once so that it introduces itself.
        static func listen() {
            do { try mirror?.listen() } catch { Journal.note("mirror: \(error)") }
            guard tunnelIsOn, !isLocal else { return }
            let s = socket(AF_INET, SOCK_DGRAM, 0)
            guard s >= 0 else { return }
            defer { close(s) }
            var to = sockaddr_in()
            to.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); to.sin_family = sa_family_t(AF_INET); to.sin_port = UInt16(9).bigEndian
            inet_pton(AF_INET, tunnel.deviceAddress, &to.sin_addr)
            _ = withUnsafePointer(to: &to) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(s, "hover", 5, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
        }

        private let link: CellUseConnection
        private var frame: RemoteDisplayFrame?
        /// A screenshot received before this shows the screen as it was.
        private var settled = Date.distantPast
        var onPairing: (PhoneConnectionState) -> Void = { _ in }
        var keys: KeyBook

        init() throws {
            let id = Bundle.main.bundleIdentifier ?? "hover"
            var configuration = CellUseConnection.Configuration(
                appName: "Hover", providerBundleIdentifier: id + ".tunnel", pairingService: id + ".pairing", tunnel: Self.tunnel)
            configuration.externalTunnel = true
            link = try CellUseConnection(configuration: configuration, nativeSessions: .deviceHubLive(probeScreenshots: true))
            keys = UserDefaults.standard.data(forKey: "keys").flatMap { try? JSONDecoder().decode(KeyBook.self, from: $0) } ?? .us
            link.onFrame = { [weak self] in self?.frame = $0 }
            link.onStateChange = { [weak self] in
                Journal.note($0); self?.onPairing($0)
            }
        }

        func pair() async throws {
            Self.listen()
            await link.disconnect()
            link.pair()
            try await ready(within: 150)
        }

        private var connecting: Task<Void, Error>?

        /// Everyone who asks meanwhile waits for the same connection.
        func connect() async throws {
            if link.state.isReady { return }
            if let connecting { return try await connecting.value }
            let task = Task { try await open() }
            connecting = task
            defer { connecting = nil }
            try await task.value
        }

        private func open() async throws {
            Self.listen()
            let began = Date()
            defer { Journal.note("connection, \(Self.isLocal ? "local" : "remote"): \(Int(Date().timeIntervalSince(began) * 1000)) ms") }
            await link.disconnect()
            frame = nil
            link.connect()
            try await ready(within: 35)
        }

        func disconnect() async { await link.disconnect(); frame = nil }

        private func ready(within seconds: Double) async throws {
            let end = Date(timeIntervalSinceNow: seconds)
            // The state still says "idle" until the connection has begun.
            try await Task.sleep(for: .milliseconds(50))
            while Date() < end {
                switch link.state {
                case .ready: return
                case .pairingRequired: throw Failure.notPaired
                case .needsAction(let issue): throw Failure.setup(issue)
                // Each new pairing leaves the older ones behind: the last is this one.
                case .chooseDevice(let devices): link.connect(deviceID: devices.last?.id)
                default: break
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            await link.disconnect()
            throw Failure.setup(.unreachable)
        }

        // MARK: Phone

        func look() async throws -> Data {
            // Never in its own app: its buttons are for the user.
            if UIApplication.shared.applicationState == .active { try await perform(.home) }
            if Island.covers() { try await connect(); try await swipe(0.5, 0.075, 0.5, 0.005); settled = Date(timeIntervalSinceNow: 0.35) }
            let began = Date()
            defer { Journal.note("screen: \(Int(Date().timeIntervalSince(began) * 1000)) ms") }
            for _ in 0..<2 {
                // The engine closes each connection after two minutes.
                try await connect()
                let end = Date(timeIntervalSinceNow: 12)
                while Date() < end, link.state.isReady {
                    if let frame, frame.metadata.receivedAt > settled {
                        guard frame.metadata.orientation == .portrait else { throw Failure.sideways }
                        guard let jpeg = Self.jpeg(frame.image) else { throw Failure.noScreen }
                        return jpeg
                    }
                    try await Task.sleep(for: .milliseconds(60))
                }
            }
            throw Failure.noScreen
        }

        func perform(_ gesture: Gesture) async throws {
            try await connect()
            let began = Date()
            defer { Journal.note("gesture: \(Int(Date().timeIntervalSince(began) * 1000)) ms") }
            defer { settled = Date(timeIntervalSinceNow: 0.25) }
            switch gesture {
            case .tap(_, let x, let y): try await link.command(.tap(point(x, y)))
            case .hold(_, let x, let y, let seconds):
                try await touch(x, y, .began)
                do { try await Task.sleep(for: .seconds(seconds)) } catch { try? await link.command(.releaseAllInput); throw error }
                try await touch(x, y, .ended)
            case .swipe(let x, let y, let toX, let toY): try await swipe(x, y, toX, toY)
            case .write(_, let text, let x, let y, let replacing):
                // Everything is checked before the first key.
                let strokes = try strokes(text)
                if x >= 0 {
                    try await link.command(.tap(point(x, y)))
                    try await Task.sleep(for: .milliseconds(700))
                }
                if replacing {
                    try await selectAll()
                    if strokes.isEmpty { try await link.command(.keyTap(.delete, modifiers: [])) }
                }
                try await type(strokes)
            case .home: try await link.command(.buttonTap(.home))
            case .openApp(let name):
                if let id = Apps.identifier(name), try await launch(id) { return }
                let strokes = try strokes(name), go = try self.strokes("\n")
                try await link.command(.buttonTap(.home))
                try await Task.sleep(for: .milliseconds(600))
                try await swipe(0.5, 0.3, 0.5, 0.77)
                try await Task.sleep(for: .milliseconds(850))
                // The search may still hold the last one: what is typed replaces it.
                try await selectAll()
                try await type(strokes)
                // Return opens the best result, once there is one.
                try await Task.sleep(for: .milliseconds(650))
                try await type(go)
                try await Task.sleep(for: .milliseconds(350))
            case .wait(let seconds): try await Task.sleep(for: .seconds(seconds))
            case .answer, .quick: break
            }
        }

        func quick(_ quick: Quick) async throws -> String {
            Journal.note("→ shortcut")
            guard case .open(let url, let app) = quick else {
                let said = try await Shortcut.run(quick)
                // The answer is there already: the page is for the eyes.
                if let page = Shortcut.page(quick), (try? await connect()) != nil { _ = try? await launch("com.apple.mobilecal", url: page) }
                return said
            }
            try await connect()
            return try await PageText.alongside(url) {
                if try await launch(app, url: url) { return }
                // No Google Maps app: its site.
                guard let page = Quick.onTheWeb(url), try await launch("com.apple.mobilesafari", url: page) else {
                    throw InputError("this address could not be opened directly: use the app on the screen.")
                }
            }
        }

        // MARK: input

        private func point(_ x: Double, _ y: Double) throws -> TargetPixelPoint {
            guard let image = frame?.image else { throw Failure.noScreen }
            return TargetPixelPoint(x: x * Double(image.width - 1), y: y * Double(image.height - 1))
        }

        private func touch(_ x: Double, _ y: Double, _ phase: TouchPhase) async throws {
            try await link.command(.touch(TouchCommand(contactID: 0, point: point(x, y), phase: phase)))
        }

        private func swipe(_ x: Double, _ y: Double, _ toX: Double, _ toY: Double) async throws {
            do {
                try await touch(x, y, .began)
                for i in 1...12 {
                    try await Task.sleep(for: .milliseconds(26))
                    let t = Double(i) / 12, eased = t * (2 - t)
                    try await touch(x + (toX - x) * eased, y + (toY - y) * eased, .moved)
                }
                // A still finger at the end: the page stops where it was put.
                try await Task.sleep(for: .milliseconds(120))
                try await touch(toX, toY, .ended)
            } catch { try? await link.command(.releaseAllInput); throw error }
        }

        /// Straight to the app, through the same service as Xcode. False when it is not installed or the service does not answer.
        private func launch(_ identifier: String, url: URL? = nil) async throws -> Bool {
            let request = identifier.withCString { id in url.map { $0.absoluteString.withCString { beginOpening(id, $0) } } ?? beginLaunch(id) }
            guard request != 0 else { return false }
            defer { _ = pollLaunch(request, true) }
            for _ in 0..<200 {
                try Task.checkCancellation()
                let status = pollLaunch(request, false)
                if status != 0 { Journal.note("launch: \(status)"); return status == 1 }
                try await Task.sleep(for: .milliseconds(20))
            }
            return false
        }

        private func selectAll() async throws {
            guard let a = keys.direct["a"]?.key.first else { return }
            try await link.command(.keyTap(.character(a), modifiers: .command))
            try await Task.sleep(for: .milliseconds(60))
        }

        private func strokes(_ text: String) throws -> [Stroke] {
            let (strokes, missing) = keys.strokes(for: text)
            guard missing.isEmpty else {
                throw InputError(
                    "nothing was typed: this keyboard cannot write \(missing.map(String.init).sorted().joined(separator: " ")). Write it another way.")
            }
            return strokes
        }

        func type(_ strokes: [Stroke]) async throws {
            for stroke in strokes {
                try Task.checkCancellation()
                let key: DeviceKey =
                    switch stroke.key {
                    case "\n": .return
                    case " ": .space
                    default: .character(Character(stroke.key))
                    }
                var held: KeyModifiers = []
                if stroke.shift { held.insert(.shift) }
                if stroke.option { held.insert(.option) }
                try await link.command(.keyTap(key, modifiers: held))
                try await Task.sleep(for: .milliseconds(45))
            }
        }

        private static func jpeg(_ image: CGImage) -> Data? {
            let scale = min(1, 1560 / CGFloat(max(image.width, image.height)))
            let size = CGSize(width: (CGFloat(image.width) * scale).rounded(), height: (CGFloat(image.height) * scale).rounded())
            let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
            return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.85) { _ in
                UIImage(cgImage: image).draw(in: CGRect(origin: .zero, size: size))
            }
        }
    }

    // In the engine: Engine/Patches/quick-launch.rs.
    @_silgen_name("hover_launch_begin") private func beginLaunch(_ bundle: UnsafePointer<CChar>) -> UInt64
    @_silgen_name("hover_open_begin") private func beginOpening(_ bundle: UnsafePointer<CChar>, _ url: UnsafePointer<CChar>) -> UInt64
    @_silgen_name("skydive_launch_poll") private func pollLaunch(_ request: UInt64, _ clear: Bool) -> Int32
#endif
