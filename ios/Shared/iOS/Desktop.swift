import Foundation

// Names of the desktop that the shared files read, with what they mean on an iPhone.
public typealias NSPoint = CGPoint
public typealias NSRect = CGRect
public typealias NSSize = CGSize
public typealias CGDirectDisplayID = UInt32

/// The control under the finger. iOS tells nobody, so no control is known.
struct ControlIdentity {
    var closesWindow = false
}

func localWords(_ text: String) -> String { text }

public struct InputError: Error, CustomStringConvertible, Sendable {
    public let description: String
    public init(_ description: String) { self.description = description }
}

/// An iPhone has no such identifier. The seal still opens only here: its key never leaves the Secure Enclave.
func gethostuuid(_ id: UnsafeMutablePointer<UInt8>, _ wait: UnsafePointer<timespec>) -> Int32 { -1 }

@MainActor public enum Desk {
    /// Opens a page of the sign-in. The app sets it: the page must stay inside it, or iOS suspends the app that waits for the answer.
    public static var open: (URL) -> Bool = { _ in false }
}

/// The desktop signs in to ElevenLabs with a program it carries, which iOS does not allow. A key works.
public enum ElevenLabsConnection {
    static let connected = false, supported = false
    struct Unavailable: Error {}
    static func token() async throws -> String { throw Unavailable() }
    static func decodeToken(_ data: Data) -> String? { nil }
}

/// The desktop's keyboard. The commands that press its keys are read by the shared rules, never run here.
enum KeyMap {
    static func code(_ name: String) -> UInt16? { nil }
    static func modifier(_ name: String) -> UInt16? { nil }
}
