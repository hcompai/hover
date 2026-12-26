import CHoverWin
import WinSDK

/// Programs that run, by process.
enum RunningPrograms {
    static func path(_ pid: pid_t) -> String? {
        guard let process = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, DWORD(bitPattern: pid)) else { return nil }
        defer { CloseHandle(process) }
        var text = [WCHAR](repeating: 0, count: 32768), size = DWORD(32768)
        guard QueryFullProcessImageNameW(process, 0, &text, &size) else { return nil }
        return String(decoding: text.prefix(Int(size)), as: UTF16.self)
    }

    /// When it started: with the pid, it names a process for good, since Windows gives a pid again.
    static func started(_ pid: pid_t) -> UInt64? {
        guard let process = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, DWORD(bitPattern: pid)) else { return nil }
        defer { CloseHandle(process) }
        var code: DWORD = 0
        guard GetExitCodeProcess(process, &code), code == 259 else { return nil }  // STILL_ACTIVE
        var made = FILETIME(), ended = FILETIME(), kernel = FILETIME(), user = FILETIME()
        guard GetProcessTimes(process, &made, &ended, &kernel, &user) else { return nil }
        return UInt64(made.dwHighDateTime) << 32 | UInt64(made.dwLowDateTime)
    }

    static func name(_ pid: pid_t) -> String {
        guard let path = path(pid) else { return "pid \(pid)" }
        return ProgramIdentity.of(path).name
    }
}

/// What the shared code calls a bundle: an app's identifier and the name people give it. Apps that also exist on the Mac keep
/// their identifier there, so that every list of the shared code (browsers, password managers, terminals, chats) holds here.
struct ProgramIdentity: Equatable {
    let id: String
    let name: String

    private static let known: [String: (String, String)] = [
        "chrome.exe": ("com.google.Chrome", "Google Chrome"), "msedge.exe": ("com.microsoft.edgemac", "Microsoft Edge"),
        "firefox.exe": ("org.mozilla.firefox", "Firefox"), "brave.exe": ("com.brave.Browser", "Brave Browser"),
        "opera.exe": ("com.operasoftware.Opera", "Opera"), "vivaldi.exe": ("com.vivaldi.Vivaldi", "Vivaldi"),
        "arc.exe": ("company.thebrowser.Browser", "Arc"), "chromium.exe": ("org.chromium.Chromium", "Chromium"),
        "zen.exe": ("app.zen-browser.zen", "Zen"),
        "1password.exe": ("com.1password.1password", "1Password"), "bitwarden.exe": ("com.bitwarden.desktop", "Bitwarden"),
        "lastpass.exe": ("com.lastpass.LastPass", "LastPass"), "keepassxc.exe": ("org.keepassxc.keepassxc", "KeePassXC"),
        "keepass.exe": ("org.keepassxc.keepassxc", "KeePass"), "keeperpasswordmanager.exe": ("com.keepersecurity.passwordmanager", "Keeper"),
        "protonpass.exe": ("me.proton.pass.electron", "Proton Pass"), "enpass.exe": ("in.sinew.Enpass-Desktop", "Enpass"),
        "nordpass.exe": ("com.nordsec.nordpass", "NordPass"), "dashlane.exe": ("com.dashlane.dashlane", "Dashlane"),
        "credentialuibroker.exe": ("com.apple.Passwords", "Windows Security"), "credwiz.exe": ("com.apple.keychainaccess", "Credential Manager"),
        "windowsterminal.exe": ("com.apple.Terminal", "Terminal"), "cmd.exe": ("com.apple.Terminal", "Command Prompt"),
        "powershell.exe": ("com.apple.Terminal", "PowerShell"), "pwsh.exe": ("com.apple.Terminal", "PowerShell"),
        "conhost.exe": ("com.apple.Terminal", "Console"), "openconsole.exe": ("com.apple.Terminal", "Console"),
        "powershell_ise.exe": ("com.apple.Terminal", "PowerShell ISE"), "wsl.exe": ("com.apple.Terminal", "WSL"),
        "mintty.exe": ("com.apple.Terminal", "Git Bash"), "putty.exe": ("com.apple.Terminal", "PuTTY"),
        "alacritty.exe": ("org.alacritty", "Alacritty"), "wezterm-gui.exe": ("com.github.wez.wezterm", "WezTerm"), "hyper.exe": ("co.zeit.hyper", "Hyper"),
        "warp.exe": ("dev.warp.Warp", "Warp"),
        "shellexperiencehost.exe": ("com.apple.notificationcenterui", "Notifications"), "shellhost.exe": ("com.apple.notificationcenterui", "Notifications"),
        "explorer.exe": ("com.apple.finder", "File Explorer"), "systemsettings.exe": ("com.apple.systempreferences", "Settings"),
        "outlook.exe": ("com.microsoft.Outlook", "Outlook"), "olk.exe": ("com.microsoft.Outlook", "Outlook"),
        "hxoutlook.exe": ("com.apple.mail", "Mail"), "thunderbird.exe": ("org.mozilla.thunderbird", "Thunderbird"),
        "winword.exe": ("com.microsoft.Word", "Word"), "excel.exe": ("com.microsoft.Excel", "Excel"),
        "powerpnt.exe": ("com.microsoft.Powerpoint", "PowerPoint"),
        "onenote.exe": ("com.microsoft.onenote.mac", "OneNote"), "ms-teams.exe": ("com.microsoft.teams2", "Microsoft Teams"),
        "teams.exe": ("com.microsoft.teams", "Microsoft Teams"), "slack.exe": ("com.tinyspeck.slackmacgap", "Slack"),
        "discord.exe": ("com.hnc.Discord", "Discord"), "whatsapp.exe": ("net.whatsapp.WhatsApp", "WhatsApp"),
        "whatsapp.root.exe": ("net.whatsapp.WhatsApp", "WhatsApp"), "telegram.exe": ("org.telegram.desktop", "Telegram"),
        "signal.exe": ("org.whispersystems.signal-desktop", "Signal"), "code.exe": ("com.microsoft.VSCode", "Visual Studio Code"),
        "notepad.exe": ("com.apple.TextEdit", "Notepad"), "obsidian.exe": ("md.obsidian", "Obsidian"),
        "soffice.bin": ("org.libreoffice.script", "LibreOffice"),
    ]

    private static let lock = NSLock()
    nonisolated(unsafe) private static var seen: [String: ProgramIdentity] = [:]

    static func of(_ path: String) -> ProgramIdentity {
        if let found = lock.withLock({ seen[path] }) { return found }
        let file = path.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? path
        let made: ProgramIdentity
        if let (id, name) = known[file.lowercased()] {
            made = .init(id: id, name: name)
        } else {
            let stem = file.lowercased().hasSuffix(".exe") ? String(file.dropLast(4)) : file
            made = .init(id: "win." + stem.lowercased(), name: described(path) ?? stem)
        }
        lock.withLock { seen[path] = made }
        return made
    }

    /// The program's own description of itself, as Task Manager shows it.
    private static func described(_ path: String) -> String? {
        path.withCString(encodedAs: UTF16.self) { file -> String? in
            let size = GetFileVersionInfoSizeW(file, nil)
            guard size > 0 else { return nil }
            var data = [UInt8](repeating: 0, count: Int(size))
            guard GetFileVersionInfoW(file, 0, size, &data) else { return nil }
            func query(_ key: String) -> (UnsafeMutableRawPointer, Int)? {
                var value: UnsafeMutableRawPointer?, length: UINT = 0
                let found = key.withCString(encodedAs: UTF16.self) { VerQueryValueW(&data, $0, &value, &length) }
                guard found, let value, length > 0 else { return nil }
                return (value, Int(length))
            }
            guard let (table, bytes) = query("\\VarFileInfo\\Translation"), bytes >= 4 else { return nil }
            let words = table.assumingMemoryBound(to: UInt16.self)
            let code = String(format: "%04x%04x", Int(words[0]), Int(words[1]))
            guard let (text, _) = query("\\StringFileInfo\\\(code)\\FileDescription") else { return nil }
            let name = String(decodingCString: text.assumingMemoryBound(to: UInt16.self), as: UTF16.self).trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? nil : name
        }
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

    public static let current = NSRunningApplication(processIdentifier: pid_t(bitPattern: GetCurrentProcessId()))!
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

    /// Brings its frontmost window forward. False when Windows refuses.
    @discardableResult public func activate(options: NSApplicationActivationOptions = []) -> Bool {
        final class Search { var pid: pid_t = 0, found: HWND? }
        var target = windows.first
        if target == nil {
            let search = Search()
            search.pid = processIdentifier
            EnumWindows(
                { hwnd, context in
                    guard let hwnd, let raw = UnsafeRawPointer(bitPattern: Int(context)) else { return true }
                    let search = Unmanaged<Search>.fromOpaque(raw).takeUnretainedValue()
                    guard IsWindowVisible(hwnd), IsIconic(hwnd), DesktopWindow.owner(hwnd) == search.pid else { return true }
                    search.found = hwnd
                    return false
                }, LPARAM(Int(bitPattern: Unmanaged.passUnretained(search).toOpaque())))
            target = withExtendedLifetime(search) { search.found }
        }
        guard let target else { return false }
        return NSWorkspace.bringForward(target)
    }

    public static func runningApplications(withBundleIdentifier id: String) -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { $0.bundleIdentifier?.caseInsensitiveCompare(id) == .orderedSame }
    }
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
        final class Found { var all: [HWND] = [] }
        let found = Found()
        EnumWindows(
            { hwnd, context in
                guard let hwnd, let raw = UnsafeRawPointer(bitPattern: Int(context)) else { return true }
                if IsWindowVisible(hwnd) { Unmanaged<Found>.fromOpaque(raw).takeUnretainedValue().all.append(hwnd) }
                return true
            }, LPARAM(Int(bitPattern: Unmanaged.passUnretained(found).toOpaque())))
        return withExtendedLifetime(found) { found.all }.map(DesktopWindow.owner).filter { seen.insert($0).inserted }
            .compactMap(NSRunningApplication.init(processIdentifier:))
    }

    /// Windows lets a program take the front only when the user is not busy elsewhere. Start and Search never give it up: Escape
    /// closes them, as a person would. Over another app, Windows allows it while Alt is down; the unassigned key in between keeps
    /// that Alt from opening a menu. These keys carry Hover's tag: they are not the user's hand.
    @discardableResult static func bringForward(_ hwnd: HWND) -> Bool {
        if IsIconic(hwnd) { ShowWindowAsync(hwnd, SW_RESTORE) }
        func inFront() -> Bool { GetForegroundWindow() == hwnd }
        func settles() -> Bool {
            for _ in 0..<15 { if inFront() { return true }; Sleep(10) }
            return false
        }
        if inFront() { return true }
        if let front = GetForegroundWindow(), let path = RunningPrograms.path(DesktopWindow.owner(front))?.lowercased(),
            ["\\searchhost.exe", "\\startmenuexperiencehost.exe"].contains(where: path.hasSuffix)
        {
            tap([(WORD(VK_ESCAPE), true), (WORD(VK_ESCAPE), false)])
            for _ in 0..<30 where GetForegroundWindow() == front { Sleep(10) }
        }
        SetForegroundWindow(hwnd)
        if settles() { return true }
        tap([(WORD(VK_LMENU), true)])
        SetForegroundWindow(hwnd)
        tap([(0xE8, true), (0xE8, false), (WORD(VK_LMENU), false)])
        return settles()
    }
    private static func tap(_ keys: [(WORD, Bool)]) {
        var inputs = keys.map { vk, down -> INPUT in
            var i = INPUT()
            i.type = DWORD(INPUT_KEYBOARD)
            i.ki = KEYBDINPUT(wVk: vk, wScan: 0, dwFlags: down ? 0 : DWORD(KEYEVENTF_KEYUP), time: 0, dwExtraInfo: inputTag)
            return i
        }
        SendInput(UINT(inputs.count), &inputs, Int32(MemoryLayout<INPUT>.size))
    }
    /// `InputDriver.tag`.
    static let inputTag = ULONG_PTR(0x4850_5249_4D45_3031)

    // MARK: following the app in front

    nonisolated(unsafe) private var hook: HWINEVENTHOOK?
    /// Call it once, on a thread that runs a message loop.
    public func followFront() {
        guard hook == nil else { return }
        hook = SetWinEventHook(
            DWORD(EVENT_SYSTEM_FOREGROUND), DWORD(EVENT_SYSTEM_FOREGROUND), nil,
            { _, _, hwnd, _, _, _, _ in
                guard let hwnd, let app = NSRunningApplication(processIdentifier: DesktopWindow.owner(hwnd)) else { return }
                NSWorkspace.shared.notificationCenter.post(
                    name: NSWorkspace.didActivateApplicationNotification, object: NSWorkspace.shared, userInfo: [NSWorkspace.applicationUserInfoKey: app])
            }, 0, 0, DWORD(WINEVENT_OUTOFCONTEXT))
    }

    // MARK: opening

    /// The program that opens this address, or nil when none does.
    public func urlForApplication(toOpen url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased() else { return nil }
        let what = url.isFileURL ? "." + url.pathExtension : scheme
        return associated(what, ASSOCSTR_EXECUTABLE, isScheme: !url.isFileURL)
    }

    private func associated(_ what: String, _ kind: ASSOCSTR, isScheme: Bool) -> URL? {
        var text = [WCHAR](repeating: 0, count: 2048), size = DWORD(2048)
        let flags = ASSOCF(isScheme ? ASSOCF_IS_PROTOCOL : ASSOCF_NONE)
        let hr = what.withCString(encodedAs: UTF16.self) { w in
            "open".withCString(encodedAs: UTF16.self) { AssocQueryStringW(flags, kind, w, $0, &text, &size) }
        }
        guard hr == S_OK, size > 1 else { return nil }
        let path = String(decodingCString: text, as: UTF16.self)
        // Windows answers "no program" with the box that offers to choose one.
        guard !path.isEmpty, !path.lowercased().hasSuffix("openwith.exe") else { return nil }
        return URL(fileURLWithPath: path)
    }

    /// An installed program by the identifier the shared code knows it by.
    public func urlForApplication(withBundleIdentifier id: String) -> URL? { InstalledPrograms.url(id: id) }

    /// Only for an address the caller has already judged: Windows runs what a scheme or a file type says.
    @discardableResult public func open(_ url: URL) -> Bool {
        let target = url.isFileURL ? url.path : url.absoluteString
        return Self.execute(target, nil)
    }

    @discardableResult public func open(_ urls: [URL], withApplicationAt app: URL, configuration: OpenConfiguration) async throws -> NSRunningApplication {
        let list = urls.map { $0.isFileURL ? $0.path : $0.absoluteString }
        configuration.arguments = list
        return try await openApplication(at: app, configuration: configuration)
    }

    public struct OpenError: Error, LocalizedError { public var errorDescription: String? { "Windows could not open the app." } }

    /// What the shared code knows a program by, from its path.
    public static func identifier(ofProgram path: String) -> String { ProgramIdentity.of(path).id }
    public static func name(ofProgram path: String) -> String { ProgramIdentity.of(path).name }

    @discardableResult public func openApplication(at url: URL, configuration: OpenConfiguration) async throws -> NSRunningApplication {
        let target = url.isFileURL ? url.path : url.absoluteString
        let id = ProgramIdentity.of(target).id
        if configuration.arguments.isEmpty, let open = NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
            if configuration.activates { open.activate() }
            return open
        }
        guard Self.execute(target, configuration.arguments.isEmpty ? nil : configuration.arguments.map(Self.quoted).joined(separator: " ")) else {
            throw OpenError()
        }
        // A store app or a launcher hands over to another process: the one that comes to the front is the app.
        for _ in 0..<50 {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first { return app }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        if let front = frontmostApplication, front != .current { return front }
        throw OpenError()
    }

    fileprivate static func execute(_ target: String, _ arguments: String?) -> Bool {
        target.withCString(encodedAs: UTF16.self) { file in
            func run(_ parameters: UnsafePointer<WCHAR>?) -> Bool {
                var info = SHELLEXECUTEINFOW()
                info.cbSize = DWORD(MemoryLayout<SHELLEXECUTEINFOW>.size)
                info.fMask = ULONG(SEE_MASK_FLAG_NO_UI | SEE_MASK_NOASYNC)
                info.lpFile = file
                info.lpParameters = parameters
                info.nShow = SW_SHOWNORMAL
                return ShellExecuteExW(&info)
            }
            guard let arguments else { return run(nil) }
            return arguments.withCString(encodedAs: UTF16.self) { run($0) }
        }
    }

    /// As CommandLineToArgvW reads it back.
    static func quoted(_ argument: String) -> String {
        if !argument.isEmpty, !argument.contains(where: { $0 == " " || $0 == "\t" || $0 == "\"" }) { return argument }
        var out = "\"", slashes = 0
        for c in argument {
            if c == "\\" { slashes += 1; continue }
            out += String(repeating: "\\", count: c == "\"" ? slashes * 2 + 1 : slashes)
            slashes = 0
            out.append(c)
        }
        return out + String(repeating: "\\", count: slashes * 2) + "\""
    }
}

/// What is installed, from the Start menu's own registrations.
enum InstalledPrograms {
    static func url(id: String) -> URL? {
        let files = ProgramIdentity.files(of: id)
        for file in files {
            for root in [HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE] {
                if let path = string(root, "SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\App Paths\\" + file), FileManager.default.fileExists(atPath: path) {
                    return URL(fileURLWithPath: path)
                }
            }
            for folder in ["C:\\Windows", "C:\\Windows\\System32"] where FileManager.default.fileExists(atPath: folder + "\\" + file) {
                return URL(fileURLWithPath: folder + "\\" + file)
            }
        }
        return nil
    }

    private static func string(_ root: HKEY?, _ key: String) -> String? {
        var text = [WCHAR](repeating: 0, count: 2048), size = DWORD(4096)
        let read = key.withCString(encodedAs: UTF16.self) { RegGetValueW(root, $0, nil, DWORD(RRF_RT_REG_SZ | RRF_RT_REG_EXPAND_SZ), nil, &text, &size) }
        guard read == ERROR_SUCCESS else { return nil }
        return String(decodingCString: text, as: UTF16.self).trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
    }
}

extension ProgramIdentity {
    static func files(of id: String) -> [String] {
        if id.hasPrefix("win.") { return [String(id.dropFirst(4)) + ".exe"] }
        return known.filter { $0.value.0.caseInsensitiveCompare(id) == .orderedSame }.map(\.key).sorted()
    }
}

extension NSRunningApplication {
    public enum ActivationPolicy: Sendable { case regular, accessory }
    /// Regular: it has a window that Alt+Tab shows.
    public var activationPolicy: ActivationPolicy {
        DesktopWindow.all().contains { hwnd in
            DesktopWindow.owner(hwnd) == processIdentifier && GetWindow(hwnd, UINT(GW_OWNER)) == nil
                && GetWindowLongW(hwnd, GWL_EXSTYLE) & LONG(WS_EX_TOOLWINDOW) == 0 && !DesktopWindow.title(hwnd).isEmpty && !DesktopWindow.isDesktop(hwnd)
        } ? .regular : .accessory
    }
}

extension NSRunningApplication {
    /// The program of an app of the Start menu that has a window now, by the name Windows gives that app.
    public static func running(app id: String) -> NSRunningApplication? {
        let name = Array(id.utf16) + [0]
        return DesktopWindow.all().first { hwnd in
            DesktopWindow.layer(hwnd) == 0 && !DesktopWindow.title(hwnd).isEmpty
                && hv_app_is(UInt32(bitPattern: DesktopWindow.owner(hwnd)), Int64(Int(bitPattern: hwnd)), name)
        }.flatMap { NSRunningApplication(processIdentifier: DesktopWindow.owner($0)) }
    }
}

/// The app a window says it belongs to, as the taskbar groups it.
public func appOfWindow(_ id: CGWindowID) -> String? {
    var name = [UInt16](repeating: 0, count: 512)
    return hv_window_app(Int64(id), &name, Int32(name.count)) ? String(decodingCString: name, as: UTF16.self) : nil
}

extension NSRunningApplication {
    /// It runs with more rights than Hover, as administrator: Windows drops what Hover sends it, without a word.
    public var outranksHover: Bool {
        guard let theirs = Self.rank(DWORD(bitPattern: processIdentifier)), let ours = Self.own else { return true }
        return theirs > ours
    }
    private static let own = rank(GetCurrentProcessId())
    /// The integrity level of a program. Nil when Windows does not say: it says it for every program of the user's own rank.
    private static func rank(_ pid: DWORD) -> DWORD? {
        guard let process = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, pid) else { return nil }
        defer { CloseHandle(process) }
        var token: HANDLE?
        guard OpenProcessToken(process, DWORD(TOKEN_QUERY), &token), let token else { return nil }
        defer { CloseHandle(token) }
        var room = [UInt64](repeating: 0, count: 64), size: DWORD = 0
        return room.withUnsafeMutableBytes { raw -> DWORD? in
            guard GetTokenInformation(token, TokenIntegrityLevel, raw.baseAddress, DWORD(raw.count), &size) else { return nil }
            let sid = raw.bindMemory(to: TOKEN_MANDATORY_LABEL.self)[0].Label.Sid
            guard let count = GetSidSubAuthorityCount(sid)?.pointee, count > 0 else { return nil }
            return GetSidSubAuthority(sid, DWORD(count) - 1)?.pointee
        }
    }
}

extension NSWorkspace {
    public static let explorer = (ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:\\Windows") + "\\explorer.exe"
    private static func isFolder(_ hwnd: HWND) -> Bool { DesktopWindow.className(hwnd) == "CabinetWClass" }
    /// A window of File Explorer is in front, and not the taskbar or the desktop.
    public var showsFolder: Bool { GetForegroundWindow().map(Self.isFolder) ?? false }
    /// What File Explorer shows in front: a window, by its number, or the desktop, as 0. Nil for anything else, the taskbar included.
    public var folderInFront: UInt64? {
        guard let front = GetForegroundWindow() else { return nil }
        if Self.isFolder(front) { return UInt64(UInt(bitPattern: front)) }
        return DesktopWindow.isDesktop(front) ? 0 : nil
    }
    /// Brings the last one used forward, or opens one.
    public func showFolder() {
        if let open = DesktopWindow.all().first(where: Self.isFolder) { Self.bringForward(open) } else { _ = Self.execute(Self.explorer, nil) }
    }
}
