#if os(Windows)
    import CryptoKit
    import Foundation
    import WinSDK

    /// What the vault's stand-in uses of CryptoKit, over Windows' own cryptography. Hover itself seals with DPAPI.
    enum ChaChaPoly {
        struct Refused: Error {}
        struct SealedBox { let combined: Data }

        static func seal(_ data: Data, using key: SymmetricKey) throws -> SealedBox {
            var nonce = [UInt8](repeating: 0, count: 12), tag = [UInt8](repeating: 0, count: 16)
            guard BCryptGenRandom(nil, &nonce, 12, ULONG(BCRYPT_USE_SYSTEM_PREFERRED_RNG)) == 0 else { throw Refused() }
            let out = try run([UInt8](data), key, &nonce, &tag, closing: true)
            return SealedBox(combined: Data(nonce + out + tag))
        }

        static func open(_ box: SealedBox, using key: SymmetricKey) throws -> Data {
            guard box.combined.count >= 28 else { throw Refused() }
            let all = [UInt8](box.combined)
            var nonce = Array(all.prefix(12)), tag = Array(all.suffix(16))
            return Data(try run(Array(all[12..<all.count - 16]), key, &nonce, &tag, closing: false))
        }

        private static func run(_ input: [UInt8], _ key: SymmetricKey, _ nonce: inout [UInt8], _ tag: inout [UInt8], closing: Bool) throws -> [UInt8] {
            var algorithm: BCRYPT_ALG_HANDLE?, handle: BCRYPT_KEY_HANDLE?
            guard "CHACHA20_POLY1305".withCString(encodedAs: UTF16.self, { BCryptOpenAlgorithmProvider(&algorithm, $0, nil, 0) }) == 0 else { throw Refused() }
            defer { BCryptCloseAlgorithmProvider(algorithm, 0) }
            var secret = key.withUnsafeBytes { [UInt8]($0) }
            guard BCryptGenerateSymmetricKey(algorithm, &handle, nil, 0, &secret, ULONG(secret.count), 0) == 0 else { throw Refused() }
            defer { BCryptDestroyKey(handle) }
            var input = input, out = [UInt8](repeating: 0, count: input.count), written: ULONG = 0
            let size = ULONG(input.count)
            let status = nonce.withUnsafeMutableBufferPointer { n in
                tag.withUnsafeMutableBufferPointer { t in
                    var info = BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO()
                    info.cbSize = ULONG(MemoryLayout<BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO>.size)
                    info.dwInfoVersion = 1
                    (info.pbNonce, info.cbNonce) = (n.baseAddress, 12)
                    (info.pbTag, info.cbTag) = (t.baseAddress, 16)
                    return closing
                        ? BCryptEncrypt(handle, &input, size, &info, nil, 0, &out, size, &written, 0)
                        : BCryptDecrypt(handle, &input, size, &info, nil, 0, &out, size, &written, 0)
                }
            }
            guard status == 0 else { throw Refused() }
            return out
        }
    }
#endif
