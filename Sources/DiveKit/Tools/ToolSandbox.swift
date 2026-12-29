import Foundation
#if os(macOS)
    import Darwin
    import JavaScriptCore
#endif

/// Runs JavaScript that Holo wrote. It is the only place where something a model says is run as code, so it runs in a process of its
/// own that gives up every right first: no file, no network, no other program, no environment. All it can do is compute, and ask
/// Hover for a tool by its name; Hover checks that call as it checks Holo's own.
public enum ToolSandbox {
    static let flag = "--hover-tool-sandbox"
    static let ready = "ready"

    public struct Limits: Sendable {
        public init() {}
        /// Seconds of computing between two calls to Hover, before the first one and after the last one.
        var compute: Double = 10
        var calls = 300
        /// Seconds in all, the time Hover takes to answer the calls included.
        var total: Double = 600
        var memory: UInt64 = 512 << 20
        /// Bytes of one message.
        var message = 4 << 20
    }

    #if os(macOS)
        // MARK: the process that runs the code

        /// First thing in `main`: this process may have been started to run a tool. Never comes back if so.
        public static func serveIfAsked() {
            guard CommandLine.arguments.dropFirst().first == flag else { return }
            guard let context = JSContext() else { exit(70) }
            context.evaluateScript("1")  // loads what the engine needs, while it can still be read
            guard dropRights() else { exit(71) }
            write(ready)
            guard let line = readLine(), let job = object(line), let code = job["code"] as? String, let args = job["args"] as? String else { exit(72) }
            var outcome = "{\"error\":\"The code did not finish: do not wait for a promise that is not a call to hover.\"}"
            let call: @convention(block) (String, String) -> String = { name, args in
                write(json(["call": name, "args": args]))
                return readLine() ?? "{\"error\":\"Hover stopped the tool.\"}"
            }
            let done: @convention(block) (String) -> Void = { outcome = $0 }
            context.setObject(call, forKeyedSubscript: "__call" as NSString)
            context.setObject(done, forKeyedSubscript: "__done" as NSString)
            context.setObject(code, forKeyedSubscript: "__code" as NSString)
            context.setObject(args, forKeyedSubscript: "__args" as NSString)
            context.evaluateScript(shim)
            write(outcome)
            exit(0)
        }

        /// `hover.NAME({…})` gives the result or throws. Calls answer at once, so `await` before one is allowed and changes nothing.
        private static let shim = #"""
            (() => {
                const call = __call, done = __done, code = __code, args = __args;
                delete globalThis.__call; delete globalThis.__done; delete globalThis.__code; delete globalThis.__args;
                const parse = JSON.parse, text = JSON.stringify;
                globalThis.console = { log() {}, warn() {}, error() {} };
                globalThis.hover = new Proxy({}, {
                    get: (_, name) => typeof name !== 'string' ? undefined : a => {
                        const r = parse(call(name, text(a === undefined ? {} : a)));
                        if (r.error !== undefined) throw new Error(r.error);
                        return r.ok;
                    }
                });
                const fail = e => done(text({ error: String(e && e.message || e), line: e && e.line }));
                try {
                    const body = (async () => {}).constructor;
                    body('args', code)(parse(args)).then(v => done(text(v === undefined ? { nothing: true } : { ok: v })), fail);
                } catch (e) { fail(e); }
            })();
            """#

        /// No right is left after this. False when macOS refuses: nothing is run then.
        private static func dropRights() -> Bool {
            typealias Start = @convention(c) (UnsafePointer<CChar>, UInt64, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32
            guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "sandbox_init") else { return false }
            var error: UnsafeMutablePointer<CChar>?
            guard unsafeBitCast(symbol, to: Start.self)("(version 1)(deny default)", 0, &error) == 0 else { return false }
            // It must really be shut: a file everybody can read, and a socket.
            let file = open("/etc/hosts", O_RDONLY)
            if file >= 0 { close(file); return false }
            let s = socket(AF_INET, SOCK_STREAM, 0)
            guard s >= 0 else { return true }
            defer { close(s) }
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = UInt16(9).bigEndian
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            let reached = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            return reached != 0 && errno == EPERM
        }

        private static func write(_ line: String) {
            FileHandle.standardOutput.write(Data((line + "\n").utf8))
        }
    #endif

    /// An object written by Holo or by its code. "-1e400" is read as an infinite number, and writing one as JSON crashes: nil then.
    static func object(_ line: String) -> [String: Any]? {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any], JSONSerialization.isValidJSONObject(object)
        else { return nil }
        return object
    }

    static func json(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes]) else {
            return "{\"error\":\"unreadable\"}"
        }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Hover's side

    /// What Hover answers to a call: a JSON value, or why not. `stop` ends the tool: the user spoke, or stopped the task.
    public enum Reply { case value(Any), refused(String), stop(String) }

    /// The lines the process writes, read off this task.
    final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var buffer = Data(), lines: [String] = [], over = false
        let limit: Int
        init(limit: Int) { self.limit = limit }

        func add(_ data: Data) {
            lock.lock(); defer { lock.unlock() }
            buffer.append(data)
            while let end = buffer.firstIndex(of: 10) {
                lines.append(String(decoding: buffer[buffer.startIndex..<end], as: UTF8.self))
                buffer = Data(buffer[(end + 1)...])
            }
            if buffer.count > limit { over = true }
        }
        func next() -> String? { lock.lock(); defer { lock.unlock() }; return lines.isEmpty ? nil : lines.removeFirst() }
        var tooLong: Bool { lock.lock(); defer { lock.unlock() }; return over }
    }

    /// Runs `code` with `args`, and gives what it returned. Throws what Holo must know.
    @MainActor public static func run(
        _ code: String, args: [String: Any], limits: Limits = .init(), answer: @MainActor (String, [String: Any]) async -> Reply
    ) async throws -> Any {
        let lines = Lines(limit: limits.message)
        guard let process = ToolProcess(limits, lines) else { throw InputError("Tools cannot run here.") }
        defer { process.end() }
        let started = ContinuousClock.now
        func next() async throws -> String {
            let since = ContinuousClock.now
            while true {
                if let line = lines.next() { return line }
                try Task.checkCancellation()
                if lines.tooLong { throw InputError("The tool sent too much at once.") }
                if !process.isRunning {
                    try? await Task.sleep(for: .milliseconds(20))  // its last words may still be in the pipe
                    if let line = lines.next() { return line }
                    throw InputError("The tool crashed.")
                }
                if ContinuousClock.now - since > .seconds(limits.compute) {
                    throw InputError("Stopped: the code ran \(Int(limits.compute)) s without finishing. Look for a loop that does not end.")
                }
                if process.memory > limits.memory { throw InputError("Stopped: the code used too much memory.") }
                try await Task.sleep(for: .milliseconds(4))
            }
        }
        func send(_ line: String) async {
            // Off this task: a long line fills the pipe.
            await Task.detached { process.write(Data((line + "\n").utf8)) }.value
        }
        guard try await next() == ready else { throw InputError("Tools cannot run here.") }
        await send(json(["code": code, "args": json(args)]))
        var calls = 0
        while true {
            guard let message = object(try await next()) else { throw InputError("The tool gave no readable answer.") }
            if let name = message["call"] as? String {
                calls += 1
                guard calls <= limits.calls else { throw InputError("Stopped: more than \(limits.calls) calls. Do the work in several runs.") }
                guard ContinuousClock.now - started < .seconds(limits.total) else {
                    throw InputError("Stopped after \(Int(limits.total / 60)) minutes. Part of the work may be done: look at it.")
                }
                guard let sent = message["args"] as? String, let args = object(sent) else {
                    await send(json(["error": "hover.\(name.prefix(40)) takes one object, e.g. hover.\(name.prefix(40))({…})."]))
                    continue
                }
                switch await answer(name, args) {
                case .value(let value): await send(json(["ok": value]))
                case .refused(let why): await send(json(["error": why]))
                case .stop(let why): throw InputError(why)
                }
                continue
            }
            if let error = message["error"] as? String {
                let line = (message["line"] as? Int).map { " (line \(max(3, $0) - 2) of the code)" } ?? ""
                throw InputError(String(error.prefix(600)) + line)
            }
            if message["nothing"] != nil { throw InputError("The code returned nothing: end it with return.") }
            return message["ok"] ?? NSNull()
        }
    }
}

#if os(macOS)
    /// Hover itself, started again to run one tool.
    private final class ToolProcess: @unchecked Sendable {
        private let process = Process(), stdin = Pipe(), stdout = Pipe()

        init?(_ limits: ToolSandbox.Limits, _ lines: ToolSandbox.Lines) {
            guard let program = Bundle.main.executableURL else { return nil }
            process.executableURL = program
            process.arguments = [ToolSandbox.flag]
            process.environment = [:]
            process.currentDirectoryURL = URL(fileURLWithPath: "/")
            process.standardInput = stdin
            process.standardOutput = stdout
            process.standardError = FileHandle.nullDevice
            stdout.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty { handle.readabilityHandler = nil } else { lines.add(data) }
            }
            // A tool that is gone must not take Hover with it when its answer is written.
            _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            do { try process.run() } catch {
                end()
                return nil
            }
        }

        var isRunning: Bool { process.isRunning }
        func write(_ data: Data) { try? stdin.fileHandleForWriting.write(contentsOf: data) }
        func end() {
            stdout.fileHandleForReading.readabilityHandler = nil
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        var memory: UInt64 {
            var usage = rusage_info_v2()
            let read = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(process.processIdentifier, RUSAGE_INFO_V2, $0) }
            }
            return read == 0 ? usage.ri_phys_footprint : 0
        }
    }
#endif
