import Foundation
import WinSDK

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

@discardableResult public func CFPreferencesAppSynchronize(_ name: CFString) -> Bool { UserDefaults.standard.synchronize() }

@discardableResult public func setenv(_ name: String, _ value: String, _ overwrite: Int32) -> Int32 {
    if overwrite == 0, ProcessInfo.processInfo.environment[name] != nil { return 0 }
    return _putenv_s(name, value)
}
@discardableResult public func unsetenv(_ name: String) -> Int32 { _putenv_s(name, "") }
