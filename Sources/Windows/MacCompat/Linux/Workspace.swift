#if os(Linux)
    import CX11
    import Foundation

    /// Programs that run, by process, from /proc.
    enum RunningPrograms {
        static func path(_ pid: pid_t) -> String? {
            guard pid > 0 else { return nil }
            return try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/\(pid)/exe")
        }

        /// When it started, in clock ticks since boot: with the pid, it names a process for good.
        static func started(_ pid: pid_t) -> UInt64? {
            guard pid > 0, let stat = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8),
                let end = stat.lastIndex(of: ")")
            else { return nil }
            // After the name, in parentheses: the state is field 3, the start time field 22.
            let fields = stat[stat.index(after: end)...].split(separator: " ")
            guard fields.count > 19, fields[0] != "Z" else { return nil }
            return UInt64(fields[19])
        }

        static func name(_ pid: pid_t) -> String {
            guard let path = path(pid) else { return "pid \(pid)" }
            return ProgramIdentity.of(path).name
        }
    }

    /// What the shared code calls a bundle: an app's identifier and the name people give it. Apps that also exist on the Mac keep
    /// their identifier there, so that every list of the shared code (browsers, terminals, chats) holds here. Chromium counts as
    /// Chrome, so that what Hover knows of Chrome applies.
    struct ProgramIdentity: Equatable {
        let id: String
        let name: String

        private static let known: [String: (String, String)] = [
            "chrome": ("com.google.Chrome", "Google Chrome"), "google-chrome": ("com.google.Chrome", "Google Chrome"),
            "chromium": ("com.google.Chrome", "Google Chrome"), "chromium-browser": ("com.google.Chrome", "Google Chrome"),
            "headless_shell": ("com.google.Chrome", "Google Chrome"), "msedge": ("com.microsoft.edgemac", "Microsoft Edge"),
            "firefox": ("org.mozilla.firefox", "Firefox"), "brave": ("com.brave.Browser", "Brave Browser"),
            "gnome-terminal-server": ("com.apple.Terminal", "Terminal"), "xterm": ("com.apple.Terminal", "Terminal"),
            "konsole": ("com.apple.Terminal", "Terminal"), "nautilus": ("com.apple.finder", "Files"), "code": ("com.microsoft.VSCode", "Visual Studio Code"),
            "gedit": ("com.apple.TextEdit", "Text Editor"), "soffice.bin": ("org.libreoffice.script", "LibreOffice"),
            "thunderbird": ("org.mozilla.thunderbird", "Thunderbird"), "slack": ("com.tinyspeck.slackmacgap", "Slack"),
        ]

        private static let lock = NSLock()
        nonisolated(unsafe) private static var seen: [String: ProgramIdentity] = [:]

        static func of(_ path: String) -> ProgramIdentity {
            if let found = lock.withLock({ seen[path] }) { return found }
            let file = path.split(separator: "/").last.map(String.init) ?? path
            let made = known[file.lowercased()].map { ProgramIdentity(id: $0.0, name: $0.1) } ?? ProgramIdentity(id: "linux." + file.lowercased(), name: file)
            lock.withLock { seen[path] = made }
            return made
        }

        static func files(of id: String) -> [String] {
            if id.hasPrefix("linux.") { return [String(id.dropFirst(6))] }
            return known.filter { $0.value.0.caseInsensitiveCompare(id) == .orderedSame }.map(\.key).sorted()
        }
    }

    public struct NSApplicationActivationOptions: OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }
        public static let activateAllWindows = Self(rawValue: 1)
    }

    public final class NSRunningApplication: Equatable, @unchecked Sendable {
        public let processIdentifier: pid_t
        private let started: UInt64
        private let path: String?
        private let identity: ProgramIdentity?

        public init?(processIdentifier pid: pid_t) {
            guard pid > 0, let started = RunningPrograms.started(pid) else { return nil }
            processIdentifier = pid
            self.started = started
            path = RunningPrograms.path(pid)
            identity = path.map(ProgramIdentity.of)
        }

        public static let current = NSRunningApplication(processIdentifier: getpid())!
        public static func == (a: NSRunningApplication, b: NSRunningApplication) -> Bool {
            a.processIdentifier == b.processIdentifier && a.started == b.started
        }

        public var bundleIdentifier: String? { identity?.id }
        public var localizedName: String? { identity?.name }
        public var executableURL: URL? { path.map { URL(fileURLWithPath: $0) } }
        public var bundleURL: URL? { executableURL }
        public var isTerminated: Bool { RunningPrograms.started(processIdentifier) != started }
        public var isActive: Bool { NSWorkspace.frontPID() == processIdentifier }
        /// Every window minimized or none at all.
        public var isHidden: Bool { windows.isEmpty }
        private var windows: [HWND] { DesktopWindow.onScreen().filter { DesktopWindow.owner($0) == processIdentifier && DesktopWindow.layer($0) == 0 } }

        /// Brings its frontmost window forward, a minimized one if it has no other.
        @discardableResult public func activate(options: NSApplicationActivationOptions = []) -> Bool {
            let target = windows.first ?? DesktopWindow.all().first { DesktopWindow.owner($0) == processIdentifier && DesktopWindow.layer($0) == 0 }
            guard let target else { return false }
            return NSWorkspace.bringForward(target)
        }

        public static func runningApplications(withBundleIdentifier id: String) -> [NSRunningApplication] {
            NSWorkspace.shared.runningApplications.filter { $0.bundleIdentifier?.caseInsensitiveCompare(id) == .orderedSame }
        }

        public enum ActivationPolicy: Sendable { case regular, accessory }
        /// Regular: it has an ordinary window.
        public var activationPolicy: ActivationPolicy {
            DesktopWindow.all().contains { DesktopWindow.owner($0) == processIdentifier && DesktopWindow.layer($0) == 0 } ? .regular : .accessory
        }

        /// The user's own programs all have Hover's rights.
        public var outranksHover: Bool { false }
    }

    public final class NSWorkspace: @unchecked Sendable {
        public static let shared = NSWorkspace()
        public static let didActivateApplicationNotification = Notification.Name("NSWorkspaceDidActivateApplicationNotification")
        public static let applicationUserInfoKey = "NSWorkspaceApplicationKey"
        public let notificationCenter = NotificationCenter()

        public final class OpenConfiguration: @unchecked Sendable {
            public var activates = true
            public var arguments: [String] = []
            public init() {}
        }

        static func frontPID() -> pid_t? {
            guard let front = GetForegroundWindow() else { return nil }
            let pid = DesktopWindow.owner(front)
            return pid > 0 ? pid : nil
        }

        public var frontmostApplication: NSRunningApplication? { Self.frontPID().flatMap(NSRunningApplication.init(processIdentifier:)) }

        /// The apps that have a window; services and helpers are not apps.
        public var runningApplications: [NSRunningApplication] {
            var seen = Set<pid_t>()
            return DesktopWindow.all().map(DesktopWindow.owner).filter { $0 > 0 && seen.insert($0).inserted }
                .compactMap(NSRunningApplication.init(processIdentifier:))
        }

        @discardableResult static func bringForward(_ hwnd: HWND) -> Bool { DesktopWindow.activate(hwnd) }

        /// The app in front is told by `NSWorkspace.frontmostApplication` when asked: nothing is followed.
        public func followFront() {}

        // MARK: opening

        /// The program that opens this address: the browser for a web page.
        public func urlForApplication(toOpen url: URL) -> URL? {
            guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return nil }
            return InstalledPrograms.browser
        }

        public func urlForApplication(withBundleIdentifier id: String) -> URL? { InstalledPrograms.url(id: id) }

        /// Only for an address the caller has already judged.
        @discardableResult public func open(_ url: URL) -> Bool {
            Self.execute("/usr/bin/xdg-open", [url.isFileURL ? url.path : url.absoluteString]) != nil
        }

        @discardableResult public func open(_ urls: [URL], withApplicationAt app: URL, configuration: OpenConfiguration) async throws -> NSRunningApplication {
            configuration.arguments = urls.map { $0.isFileURL ? $0.path : $0.absoluteString }
            return try await openApplication(at: app, configuration: configuration)
        }

        public struct OpenError: Error, LocalizedError { public var errorDescription: String? { "The app could not be opened." } }

        public static func identifier(ofProgram path: String) -> String { ProgramIdentity.of(path).id }
        public static func name(ofProgram path: String) -> String { ProgramIdentity.of(path).name }

        @discardableResult public func openApplication(at url: URL, configuration: OpenConfiguration) async throws -> NSRunningApplication {
            let id = ProgramIdentity.of(url.path).id
            if configuration.arguments.isEmpty, let open = NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
                if configuration.activates { open.activate() }
                return open
            }
            guard let pid = Self.execute(url.path, configuration.arguments) else { throw OpenError() }
            for _ in 0..<50 {
                if let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first ?? NSRunningApplication(processIdentifier: pid),
                    !app.isHidden
                {
                    return app
                }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            if let front = frontmostApplication, front != .current { return front }
            throw OpenError()
        }

        /// Its process, or nil when it did not start.
        fileprivate static func execute(_ program: String, _ arguments: [String]) -> pid_t? {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: program)
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return nil }
            return process.processIdentifier
        }

        public var accessibilityDisplayShouldReduceMotion: Bool { true }
    }

    /// What is installed, from the PATH.
    enum InstalledPrograms {
        static func url(id: String) -> URL? {
            let folders = (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin").split(separator: ":").map(String.init)
            for file in ProgramIdentity.files(of: id) {
                for folder in folders where FileManager.default.isExecutableFile(atPath: folder + "/" + file) {
                    return URL(fileURLWithPath: folder + "/" + file)
                }
            }
            return nil
        }

        /// `HOVER_BROWSER`, else a Chrome or Chromium of the PATH.
        static var browser: URL? {
            if let set = ProcessInfo.processInfo.environment["HOVER_BROWSER"], !set.isEmpty { return URL(fileURLWithPath: set) }
            return url(id: "com.google.Chrome")
        }
    }

    /// The app a window says it belongs to: none here.
    public func appOfWindow(_ id: CGWindowID) -> String? { nil }
#endif
