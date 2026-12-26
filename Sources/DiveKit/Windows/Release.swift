#if os(Windows)
    import CHoverWin
    import CryptoKit
    import Foundation

    /// What Hover may replace itself with: a newer version, from H's own releases, signed as this one is. Everything else is refused.
    public struct Release: Equatable, Sendable {
        public let version: String
        let address: URL, sha256: String, size: Int

        static let feed = URL(string: "https://github.com/hcompai/hover/releases/latest/download/windows.json")!
        /// Only files of a release of this repository.
        static let home = "/hcompai/hover/releases/download/"
        static let largest = 600_000_000

        #if arch(arm64)
            static let machine = "arm64"
        #else
            static let machine = "x64"
        #endif

        /// The one a feed offers to this PC, if it is newer than `current`. Nil for anything that is not exactly as it should be.
        static func offered(by feed: Data, over current: String, machine: String = Self.machine) -> Release? {
            guard feed.count < 20_000, let all = try? JSONSerialization.jsonObject(with: feed) as? [String: Any], let version = all["version"] as? String,
                isNewer(version, than: current), let mine = all[machine] as? [String: Any], let sha256 = (mine["sha256"] as? String)?.lowercased(),
                sha256.count == 64, sha256.allSatisfy(\.isHexDigit), let size = mine["size"] as? Int, size > 0, size < largest,
                let raw = mine["url"] as? String, let address = URL(string: raw), address.scheme == "https", address.host == "github.com",
                address.user == nil, address.port == nil, address.path.hasPrefix(home), !address.path.contains(".."), address.pathExtension == "exe"
            else { return nil }
            return Release(version: version, address: address, sha256: sha256, size: size)
        }

        /// Numbers between dots, compared one by one. Anything else is no version.
        static func isNewer(_ a: String, than b: String) -> Bool {
            guard let a = numbers(a), let b = numbers(b) else { return false }
            for i in 0..<max(a.count, b.count) {
                let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
                if x != y { return x > y }
            }
            return false
        }
        private static func numbers(_ version: String) -> [Int]? {
            let parts = version.split(separator: ".", omittingEmptySubsequences: false).map { $0.allSatisfy(\.isASCII) ? Int($0) : nil }
            return (2...4).contains(parts.count) && parts.allSatisfy { $0 != nil && $0! >= 0 } ? parts.compactMap { $0 } : nil
        }

        // MARK: this one

        /// The version Hover's own program says it is.
        public static let current: String? = Bundle.main.executableURL.flatMap(version(of:))
        /// Whose signature Hover carries. Nil for a build from the source: it never replaces itself.
        public static let signer: String? = Bundle.main.executableURL.flatMap { signer(of: $0, online: false) }

        static func version(of file: URL) -> String? { text { hv_version(wide(file), $0, $1) } }
        static func signer(of file: URL, online: Bool) -> String? { text(2000) { hv_signer(wide(file), online, $0, $1) } }
        private static func wide(_ file: URL) -> [UInt16] { Array(file.path.windowsPath.utf16) + [0] }
        private static func text(_ room: Int = 64, _ read: (UnsafeMutablePointer<UInt16>, Int32) -> Bool) -> String? {
            var out = [UInt16](repeating: 0, count: room)
            return read(&out, Int32(room)) ? String(decodingCString: out, as: UTF16.self) : nil
        }

        // MARK: the next one

        public enum Failure: Error { case unreachable, refused(String) }

        /// The newer version there is, nil when this is the latest.
        public static func look() async throws -> Release? {
            guard let current else { throw Failure.refused("this build has no version") }
            return offered(by: try await fetch(feed, most: 20_000), over: current)
        }
        private static func fetch(_ address: URL, most: Int) async throws -> Data {
            var request = URLRequest(url: address, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
            // The same for everyone: neither the version nor the languages of the user.
            request.setValue("Hover-update-check", forHTTPHeaderField: "User-Agent")
            request.setValue("en", forHTTPHeaderField: "Accept-Language")
            guard let (data, response) = try? await URLSession.shared.data(for: request) else { throw Failure.unreachable }
            guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= most else { throw Failure.unreachable }
            return data
        }

        static let folder = URL.applicationSupportDirectory.appendingPathComponent("Hover/Update", isDirectory: true)

        /// An installer that passed every check, kept from being changed until it runs.
        public final class Ready: @unchecked Sendable {
            public let release: Release
            let file: URL
            private let frozen: Int64
            fileprivate init(_ release: Release, _ file: URL, _ frozen: Int64) { (self.release, self.file, self.frozen) = (release, file, frozen) }
            deinit { hv_thaw(frozen) }

            /// Starts it: it waits for Hover to end, then opens the new one if `reopens`.
            public func install(reopens: Bool) throws {
                let setup = Process()
                setup.executableURL = file
                setup.arguments = ["/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/NOCANCEL"] + (reopens ? ["/REOPEN=1"] : [])
                try setup.run()
            }
        }

        public func download() async throws -> Ready {
            guard let signer = Self.signer, let current = Self.current else { throw Failure.refused("this build is not signed") }
            let data = try await Self.fetch(address, most: size)
            guard data.count == size, SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == sha256 else {
                throw Failure.refused("the download is not the file that was announced")
            }
            let fm = FileManager.default
            try? fm.removeItem(at: Self.folder)
            try fm.createDirectory(at: Self.folder, withIntermediateDirectories: true)
            let file = Self.folder.appendingPathComponent("Hover-Setup-\(version).exe")
            try data.write(to: file)
            return try Self.checked(file, self, signer: signer, current: current)
        }
        /// Frozen first: what is checked is what will run.
        static func checked(_ file: URL, _ release: Release, signer: String, current: String) throws -> Ready {
            let frozen = hv_freeze(wide(file))
            guard frozen != 0 else { throw Failure.refused("the download cannot be kept as it is") }
            let ready = Ready(release, file, frozen)
            guard Self.signer(of: file, online: true) == signer else { throw Failure.refused("it is not signed as this one is") }
            // A feed that lies cannot bring back an older version, with the faults that were fixed since.
            guard let found = version(of: file), isNewer(found, than: current), !isNewer(release.version, than: found) else {
                throw Failure.refused("it is not the version announced")
            }
            return ready
        }
        /// What an update left behind, once it is installed.
        public static func tidy() { try? FileManager.default.removeItem(at: folder) }
    }
#endif
