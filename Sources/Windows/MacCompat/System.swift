import Foundation

#if os(Windows)
    import WinSDK
#endif

/// As the standard one, for the values that are Swift structures here and Core Foundation objects on a Mac.
public struct Unmanaged<Instance> {
    private final class Box { let value: Instance; init(_ value: Instance) { self.value = value } }
    private let value: Instance
    public static func passRetained(_ value: Instance) -> Self { Self(value: value) }
    public static func passUnretained(_ value: Instance) -> Self { Self(value: value) }
    public func takeRetainedValue() -> Instance { value }
    public func takeUnretainedValue() -> Instance { value }
    /// Never freed: for values made once.
    public func toOpaque() -> UnsafeMutableRawPointer { Swift.Unmanaged.passRetained(Box(value)).toOpaque() }
    public static func fromOpaque(_ p: UnsafeRawPointer) -> Self { Self(value: Swift.Unmanaged<Box>.fromOpaque(p).takeUnretainedValue().value) }
}

#if os(Windows)
    public final class OSAllocatedUnfairLock<State>: @unchecked Sendable {
        private var state: State
        private let place: UnsafeMutablePointer<SRWLOCK>
        public init(initialState: State) {
            state = initialState
            place = .allocate(capacity: 1)
            place.initialize(to: SRWLOCK())
        }
        deinit { place.deallocate() }
        public func withLock<R>(_ body: (inout State) throws -> R) rethrows -> R {
            AcquireSRWLockExclusive(place)
            defer { ReleaseSRWLockExclusive(place) }
            return try body(&state)
        }
    }
#else
    public final class OSAllocatedUnfairLock<State>: @unchecked Sendable {
        private var state: State
        private let lock = NSLock()
        public init(initialState: State) { state = initialState }
        public func withLock<R>(_ body: (inout State) throws -> R) rethrows -> R {
            lock.lock()
            defer { lock.unlock() }
            return try body(&state)
        }
    }
#endif

// MARK: text encodings

public typealias CFStringEncoding = UInt32
public let kCFStringEncodingInvalidId: CFStringEncoding = 0xFFFF_FFFF
/// Here an encoding is told by its Windows code page.
public func CFStringConvertIANACharSetNameToEncoding(_ name: CFString) -> CFStringEncoding {
    let pages: [String: CFStringEncoding] = [
        "utf-8": 65001, "utf8": 65001, "us-ascii": 20127, "ascii": 20127, "iso-8859-1": 1252, "latin1": 1252, "windows-1252": 1252, "cp1252": 1252,
        "iso-8859-2": 28592, "windows-1250": 1250, "windows-1251": 1251, "windows-1253": 1253, "windows-1254": 1254, "utf-16": 1200, "utf-16le": 1200,
        "utf-16be": 1201, "shift_jis": 932, "shift-jis": 932, "euc-jp": 51932, "iso-2022-jp": 50220, "iso-8859-15": 28605, "macintosh": 10000,
    ]
    return pages[name.lowercased()] ?? kCFStringEncodingInvalidId
}
public func CFStringConvertEncodingToNSStringEncoding(_ encoding: CFStringEncoding) -> UInt {
    let known: [CFStringEncoding: String.Encoding] = [
        65001: .utf8, 20127: .ascii, 1252: .windowsCP1252, 28592: .isoLatin2, 1250: .windowsCP1250, 1251: .windowsCP1251, 1253: .windowsCP1253,
        1254: .windowsCP1254, 1200: .utf16LittleEndian, 1201: .utf16BigEndian, 932: .shiftJIS, 51932: .japaneseEUC, 50220: .iso2022JP, 28605: .windowsCP1252,
        10000: .macOSRoman,
    ]
    return (known[encoding] ?? .utf8).rawValue
}

// MARK: places

public struct CGVector: Hashable, Sendable {
    public var dx: CGFloat, dy: CGFloat
    public init(dx: CGFloat, dy: CGFloat) { (self.dx, self.dy) = (dx, dy) }
    public static let zero = CGVector(dx: 0, dy: 0)
}

#if os(Windows)
    private func folder(_ id: KNOWNFOLDERID, _ fallback: String) -> URL {
        var id = id, path: PWSTR?
        defer { CoTaskMemFree(path) }
        guard SHGetKnownFolderPath(&id, 0, nil, &path) >= 0, let path else {
            return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(fallback)
        }
        return URL(fileURLWithPath: String(decodingCString: path, as: UTF16.self), isDirectory: true)
    }
    extension URL {
        /// The user's own data on this PC (AppData\Local): it does not follow them to another one, as keys and recordings must not.
        public static var applicationSupportDirectory: URL { folder(FOLDERID_LocalAppData, "AppData/Local") }
        public static var libraryDirectory: URL { applicationSupportDirectory }
        public static var downloadsDirectory: URL { folder(FOLDERID_Downloads, "Downloads") }
        public static var documentsDirectory: URL { folder(FOLDERID_Documents, "Documents") }
        public static var desktopDirectory: URL { folder(FOLDERID_Desktop, "Desktop") }
    }

    /// Whether the user's desktop gets the input: it does not behind the lock screen or a question of Windows' own (UAC).
    public func CGSessionCopyCurrentDictionary() -> CFDictionary? {
        guard let desk = OpenInputDesktop(0, false, ACCESS_MASK(DESKTOP_READOBJECTS)) else { return ["CGSSessionScreenIsLocked": true] }
        defer { CloseDesktop(desk) }
        var name = [WCHAR](repeating: 0, count: 64), size: DWORD = 0
        let told = GetUserObjectInformationW(desk, UOI_NAME, &name, DWORD(name.count * 2), &size)
        return ["CGSSessionScreenIsLocked": !told || String(decodingCString: name, as: UTF16.self).lowercased() != "default"]
    }

    public func usleep(_ microseconds: UInt32) { Sleep((microseconds + 999) / 1000) }

    /// Replaces `new` in one step, as POSIX does and Windows' own `rename` does not; and any letter is allowed in the paths.
    public func rename(_ old: String, _ new: String) -> Int32 {
        let flags = DWORD(MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)
        func native(_ p: String) -> String {
            (p.hasPrefix("/") && p.dropFirst(2).hasPrefix(":") ? String(p.dropFirst()) : p).replacingOccurrences(of: "/", with: "\\")
        }
        return native(old).withCString(encodedAs: UTF16.self) { from in
            native(new).withCString(encodedAs: UTF16.self) { to in MoveFileExW(from, to, flags) ? 0 : -1 }
        }
    }
    public func getpid() -> pid_t { pid_t(GetCurrentProcessId()) }
#else
    extension URL {
        /// XDG's folders, as a Linux desktop has them.
        public static var applicationSupportDirectory: URL { xdg("XDG_DATA_HOME", ".local/share") }
        public static var libraryDirectory: URL { applicationSupportDirectory }
        public static var downloadsDirectory: URL { home("Downloads") }
        public static var documentsDirectory: URL { home("Documents") }
        public static var desktopDirectory: URL { home("Desktop") }

        private static func home(_ name: String) -> URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(name, isDirectory: true) }
        private static func xdg(_ variable: String, _ fallback: String) -> URL {
            guard let set = ProcessInfo.processInfo.environment[variable], set.hasPrefix("/") else { return home(fallback) }
            return URL(fileURLWithPath: set, isDirectory: true)
        }
    }

    /// An X session has no lock screen of its own that Hover could see.
    public func CGSessionCopyCurrentDictionary() -> CFDictionary? { ["CGSSessionScreenIsLocked": false] }
#endif

@discardableResult public func CFPreferencesAppSynchronize(_ name: CFString) -> Bool {
    SettingsFile.current?.synchronize() ?? UserDefaults.standard.synchronize()
}

#if os(Windows)
    @discardableResult public func setenv(_ name: String, _ value: String, _ overwrite: Int32) -> Int32 {
        if overwrite == 0, ProcessInfo.processInfo.environment[name] != nil { return 0 }
        return _putenv_s(name, value)
    }
    @discardableResult public func unsetenv(_ name: String) -> Int32 { _putenv_s(name, "") }
#endif

/// The settings, in a file of Hover's own: Foundation keeps them in memory on Windows and never writes them. Each change is
/// written soon after, whole and in one step, so that what is on the disk is always a complete set.
public final class SettingsFile: UserDefaults, @unchecked Sendable {
    /// Nil until the app opens it: the tests keep nothing.
    nonisolated(unsafe) public private(set) static var current: SettingsFile?
    public static func open(_ file: URL) { current = SettingsFile(file) }

    private let file: URL
    private let lock = NSLock(), writing = DispatchQueue(label: "hover.settings")
    private var values: [String: Any] = [:], waiting = false, erased = false

    public init(_ file: URL) {
        self.file = file
        super.init(suiteName: nil)!
        guard let data = try? Data(contentsOf: file) else { return }
        if let found = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] {
            values = found
        } else {
            // Not ours to throw away: kept beside, and the settings start again.
            let aside = file.appendingPathExtension("bad")
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.moveItem(at: file, to: aside)
        }
    }

    public override func object(forKey key: String) -> Any? { lock.withLock { values[key] } }
    public override func set(_ value: Any?, forKey key: String) {
        guard let value else { return removeObject(forKey: key) }
        change { $0[key] = value }
    }
    public override func set(_ value: Bool, forKey key: String) { set(value as Any?, forKey: key) }
    public override func set(_ value: Int, forKey key: String) { set(value as Any?, forKey: key) }
    public override func set(_ value: Double, forKey key: String) { set(value as Any?, forKey: key) }
    public override func removeObject(forKey key: String) { change { $0[key] = nil } }
    public override func dictionaryRepresentation() -> [String: Any] { lock.withLock { values } }
    public override func bool(forKey key: String) -> Bool { object(forKey: key) as? Bool ?? (object(forKey: key) as? NSNumber)?.boolValue ?? false }
    public override func integer(forKey key: String) -> Int { object(forKey: key) as? Int ?? (object(forKey: key) as? NSNumber)?.intValue ?? 0 }
    public override func double(forKey key: String) -> Double { object(forKey: key) as? Double ?? (object(forKey: key) as? NSNumber)?.doubleValue ?? 0 }
    public override func string(forKey key: String) -> String? { object(forKey: key) as? String }
    public override func array(forKey key: String) -> [Any]? { object(forKey: key) as? [Any] }
    public override func stringArray(forKey key: String) -> [String]? { object(forKey: key) as? [String] }
    public override func dictionary(forKey key: String) -> [String: Any]? { object(forKey: key) as? [String: Any] }
    public override func data(forKey key: String) -> Data? { object(forKey: key) as? Data }

    private func change(_ body: (inout [String: Any]) -> Void) {
        let write = lock.withLock {
            body(&values)
            defer { waiting = true }
            return !waiting
        }
        if write { writing.asyncAfter(deadline: .now() + 0.1) { [self] in save() } }
    }
    @discardableResult private func save() -> Bool {
        let (now, gone) = lock.withLock {
            waiting = false; return (values, erased)
        }
        if gone { return true }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: now, format: .xml, options: 0).write(to: file, options: .atomic)
            return true
        } catch {
            NSLog("Hover: the settings could not be written: \(error)")
            return false
        }
    }
    /// Written now, before the program ends.
    @discardableResult public override func synchronize() -> Bool { writing.sync { save() } }
    /// Nothing is written any more: Hover is being removed.
    public override func removePersistentDomain(forName name: String) {
        lock.withLock { (values, erased) = ([:], true) }
        try? FileManager.default.removeItem(at: file)
    }
}
