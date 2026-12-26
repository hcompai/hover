#if os(Windows)
    import CHoverWin
    import Foundation

    extension ToolSandbox {
        /// Nothing to do here: on Windows a small program of its own runs the tools (Sources/Windows/HoverSandbox).
        public static func serveIfAsked() {}

        /// Beside Hover's own program.
        static var program: URL? {
            let url = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("HoverSandbox.exe")
            return url.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        }
    }

    /// The program that runs one tool: in an AppContainer without capabilities, alone in its job.
    final class ToolProcess: @unchecked Sendable {
        private let box: OpaquePointer
        private let using = DispatchGroup()
        private let writing = NSLock()

        init?(_ limits: ToolSandbox.Limits, _ lines: ToolSandbox.Lines) {
            guard let program = ToolSandbox.program, let box = hv_sandbox_start(Array(program.path.windowsPath.utf16) + [0], limits.memory) else { return nil }
            self.box = box
            let using = using
            using.enter()
            Thread.detachNewThread {
                var bytes = [UInt8](repeating: 0, count: 1 << 16)
                while case let n = hv_sandbox_read(box, &bytes, Int32(bytes.count)), n > 0 { lines.add(Data(bytes.prefix(Int(n)))) }
                using.leave()
            }
        }

        var isRunning: Bool { hv_sandbox_running(box) }
        /// The job holds it to `Limits.memory` itself.
        var memory: UInt64 { 0 }
        func write(_ data: Data) {
            writing.withLock { data.withUnsafeBytes { _ = hv_sandbox_write(box, $0.bindMemory(to: UInt8.self).baseAddress, Int32($0.count)) } }
        }
        func end() { hv_sandbox_kill(box) }
        deinit {
            hv_sandbox_kill(box)
            let (box, using) = (box, using)
            // Its last words may still be read.
            DispatchQueue.global().async {
                using.wait(); hv_sandbox_free(box)
            }
        }
    }
#endif
