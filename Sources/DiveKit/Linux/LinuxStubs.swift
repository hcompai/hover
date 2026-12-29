#if os(Linux)
    import AppKit
    import Foundation

    // What Hover does on a Mac or a PC and not on a Linux benchmark desktop: each says it is not there.

    /// No sound output Hover can set.
    struct DefaultSoundOutput: SoundOutput {
        init?() { return nil }
        var level: Int? { nil }
        var muted: Bool? { nil }
        func set(level: Int) {}
        func set(muted: Bool) {}
    }

    /// The file manager and the spreadsheets are worked on the screen: no app is driven through its own interface.
    enum AppScript {
        struct Target: Sendable, Equatable { let bundleID: String, name: String, pid: pid_t }

        static func inFront(_ apps: [String: String]) -> Target? { nil }

        static func run(_ source: String, _ query: [String: Any], in target: Target, slow: String, explain: (String) -> String) async throws -> [String: Any] {
            throw InputError(explain("this works on the screen only on Linux"))
        }
    }

    /// Encrypts data so that it opens again only where it was closed: nothing does on Linux, and the Vault stays empty.
    protocol Sealing: Sendable {
        func seal(_ data: Data) throws -> Data
        func open(_ data: Data) throws -> Data
    }
    enum SealError: Error { case otherMac, noAccess }
    struct MacSeal: Sealing {
        static var available: MacSeal? { nil }
        func seal(_ data: Data) throws -> Data { throw SealError.noAccess }
        func open(_ data: Data) throws -> Data { throw SealError.noAccess }
    }

    /// No camera.
    public enum Camera {
        public enum CameraError: Error, LocalizedError {
            case noCamera
            public var errorDescription: String? { "No camera found." }
        }
        public static func snapshot(maxWidth: Int = 1600, settle: TimeInterval = 0.9) async throws -> Data { throw CameraError.noCamera }
    }

    extension String {
        /// The code shared with Windows hands paths over in Windows' spelling; Linux's own is the one Foundation gives.
        var windowsPath: String { self }
    }

    extension ToolSandbox {
        public static func serveIfAsked() {}
    }

    /// The tools Holo writes do not run on Linux: there is no sandbox for them here.
    final class ToolProcess: @unchecked Sendable {
        init?(_ limits: ToolSandbox.Limits, _ lines: ToolSandbox.Lines) { return nil }
        var isRunning: Bool { false }
        var memory: UInt64 { 0 }
        func write(_ data: Data) {}
        func end() {}
    }
#endif
