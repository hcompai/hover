import Foundation
import WinSDK

// The two parts of CryptoKit the shared code uses, over Windows' own cryptography (CNG).

public struct SHA256Digest: Sequence, Hashable, Sendable {
    let bytes: [UInt8]
    public static let byteCount = 32
    public func makeIterator() -> IndexingIterator<[UInt8]> { bytes.makeIterator() }
}

public struct SHA256 {
    public static func hash<D: DataProtocol>(data: D) -> SHA256Digest {
        var out = [UInt8](repeating: 0, count: SHA256Digest.byteCount)
        let input = [UInt8](data)
        var algorithm: BCRYPT_ALG_HANDLE?
        let opened = "SHA256".withCString(encodedAs: UTF16.self) { BCryptOpenAlgorithmProvider(&algorithm, $0, nil, 0) }
        precondition(opened == 0, "Windows has no SHA-256")
        defer { BCryptCloseAlgorithmProvider(algorithm, 0) }
        let done = input.withUnsafeBufferPointer {
            BCryptHash(algorithm, nil, 0, UnsafeMutablePointer(mutating: $0.baseAddress), ULONG($0.count), &out, ULONG(out.count))
        }
        // A wrong digest would pass for a right one: stop instead.
        precondition(done == 0, "SHA-256 failed")
        return SHA256Digest(bytes: out)
    }
}

public struct SymmetricKeySize: Sendable {
    public let bitCount: Int
    public static let bits256 = SymmetricKeySize(bitCount: 256)
}

/// Random bytes from the system's generator.
public struct SymmetricKey: Sendable {
    private let bytes: [UInt8]
    public init(size: SymmetricKeySize) {
        var made = [UInt8](repeating: 0, count: size.bitCount / 8)
        let done = BCryptGenRandom(nil, &made, ULONG(made.count), ULONG(BCRYPT_USE_SYSTEM_PREFERRED_RNG))
        precondition(done == 0, "Windows gave no random bytes")
        bytes = made
    }
    public func withUnsafeBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R { try bytes.withUnsafeBytes(body) }
}
