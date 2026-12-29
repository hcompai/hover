import Foundation

#if os(Windows)
    import WinSDK
#endif

// The two parts of CryptoKit the shared code uses, over Windows' own cryptography (CNG), and in Swift on Linux.

public struct SHA256Digest: Sequence, Hashable, Sendable {
    let bytes: [UInt8]
    public static let byteCount = 32
    public func makeIterator() -> IndexingIterator<[UInt8]> { bytes.makeIterator() }
}

#if os(Windows)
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
#else
    public struct SHA256 {
        private static let k: [UInt32] = [
            0x428a_2f98, 0x7137_4491, 0xb5c0_fbcf, 0xe9b5_dba5, 0x3956_c25b, 0x59f1_11f1, 0x923f_82a4, 0xab1c_5ed5, 0xd807_aa98, 0x1283_5b01,
            0x2431_85be, 0x550c_7dc3, 0x72be_5d74, 0x80de_b1fe, 0x9bdc_06a7, 0xc19b_f174, 0xe49b_69c1, 0xefbe_4786, 0x0fc1_9dc6, 0x240c_a1cc,
            0x2de9_2c6f, 0x4a74_84aa, 0x5cb0_a9dc, 0x76f9_88da, 0x983e_5152, 0xa831_c66d, 0xb003_27c8, 0xbf59_7fc7, 0xc6e0_0bf3, 0xd5a7_9147,
            0x06ca_6351, 0x1429_2967, 0x27b7_0a85, 0x2e1b_2138, 0x4d2c_6dfc, 0x5338_0d13, 0x650a_7354, 0x766a_0abb, 0x81c2_c92e, 0x9272_2c85,
            0xa2bf_e8a1, 0xa81a_664b, 0xc24b_8b70, 0xc76c_51a3, 0xd192_e819, 0xd699_0624, 0xf40e_3585, 0x106a_a070, 0x19a4_c116, 0x1e37_6c08,
            0x2748_774c, 0x34b0_bcb5, 0x391c_0cb3, 0x4ed8_aa4a, 0x5b9c_ca4f, 0x682e_6ff3, 0x748f_82ee, 0x78a5_636f, 0x84c8_7814, 0x8cc7_0208,
            0x90be_fffa, 0xa450_6ceb, 0xbef9_a3f7, 0xc671_78f2,
        ]

        public static func hash<D: DataProtocol>(data: D) -> SHA256Digest {
            var h: [UInt32] = [0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a, 0x510e_527f, 0x9b05_688c, 0x1f83_d9ab, 0x5be0_cd19]
            var message = [UInt8](data)
            let bits = UInt64(message.count) * 8
            message.append(0x80)
            while message.count % 64 != 56 { message.append(0) }
            message += (0..<8).map { UInt8(truncatingIfNeeded: bits >> (56 - 8 * UInt64($0))) }
            func rotate(_ x: UInt32, _ n: UInt32) -> UInt32 { x >> n | x << (32 - n) }
            var w = [UInt32](repeating: 0, count: 64)
            for block in stride(from: 0, to: message.count, by: 64) {
                for i in 0..<16 { w[i] = (0..<4).reduce(0) { $0 << 8 | UInt32(message[block + i * 4 + $1]) } }
                for i in 16..<64 {
                    let s0 = rotate(w[i - 15], 7) ^ rotate(w[i - 15], 18) ^ w[i - 15] >> 3, s1 = rotate(w[i - 2], 17) ^ rotate(w[i - 2], 19) ^ w[i - 2] >> 10
                    w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
                }
                var (a, b, c, d, e, f, g, hh) = (h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7])
                for i in 0..<64 {
                    let t1 = hh &+ (rotate(e, 6) ^ rotate(e, 11) ^ rotate(e, 25)) &+ (e & f ^ ~e & g) &+ k[i] &+ w[i]
                    let t2 = (rotate(a, 2) ^ rotate(a, 13) ^ rotate(a, 22)) &+ (a & b ^ a & c ^ b & c)
                    (hh, g, f, e, d, c, b, a) = (g, f, e, d &+ t1, c, b, a, t1 &+ t2)
                }
                for (i, v) in [a, b, c, d, e, f, g, hh].enumerated() { h[i] = h[i] &+ v }
            }
            return SHA256Digest(bytes: h.flatMap { v in (0..<4).map { UInt8(truncatingIfNeeded: v >> (24 - 8 * UInt32($0))) } })
        }
    }
#endif

public struct SymmetricKeySize: Sendable {
    public let bitCount: Int
    public static let bits256 = SymmetricKeySize(bitCount: 256)
}

/// Random bytes from the system's generator.
public struct SymmetricKey: Sendable {
    private let bytes: [UInt8]
    public init(size: SymmetricKeySize) {
        #if os(Windows)
            var made = [UInt8](repeating: 0, count: size.bitCount / 8)
            let done = BCryptGenRandom(nil, &made, ULONG(made.count), ULONG(BCRYPT_USE_SYSTEM_PREFERRED_RNG))
            precondition(done == 0, "Windows gave no random bytes")
            bytes = made
        #else
            var system = SystemRandomNumberGenerator()
            bytes = (0..<size.bitCount / 8).map { _ in UInt8.random(in: .min ... .max, using: &system) }
        #endif
    }
    public func withUnsafeBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R { try bytes.withUnsafeBytes(body) }
}
