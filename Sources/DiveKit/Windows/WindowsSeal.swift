#if os(Windows)
    import CHoverWin
    import Foundation

    /// Encrypts data so that it opens again only where it was closed.
    protocol Sealing: Sendable {
        func seal(_ data: Data) throws -> Data
        /// Throws `SealError.otherMac` for data that this PC can never open.
        func open(_ data: Data) throws -> Data
    }

    enum SealError: Error { case otherMac, noAccess }

    /// Windows' own encryption for a user's secrets (DPAPI). A copy of the file is useless to another user or on another PC. Another
    /// program running as the same user could still ask Windows to open the file.
    struct MacSeal: Sealing {
        static var available: MacSeal? { MacSeal() }

        func seal(_ data: Data) throws -> Data {
            var out: UnsafeMutablePointer<UInt8>?, size: Int32 = 0
            guard data.withUnsafeBytes({ hv_seal($0.bindMemory(to: UInt8.self).baseAddress, Int32($0.count), &out, &size) }), let out else {
                throw SealError.noAccess
            }
            defer { hv_free(out) }
            return Data(bytes: out, count: Int(size))
        }

        func open(_ data: Data) throws -> Data {
            var out: UnsafeMutablePointer<UInt8>?, size: Int32 = 0
            let status = data.withUnsafeBytes { hv_unseal($0.bindMemory(to: UInt8.self).baseAddress, Int32($0.count), &out, &size) }
            guard status == 1, let out else { throw status == 0 ? SealError.otherMac : SealError.noAccess }
            defer { memset(out, 0, Int(size)); hv_free(out) }
            return Data(bytes: out, count: Int(size))
        }
    }

    /// Only this user may read it: what 0600 and 0700 say on a Mac.
    func keepPrivate(_ url: URL) -> Bool { hv_keep_private(Array(url.path.windowsPath.utf16) + [0]) }

    extension String {
        /// "/C:/Users/x" or "C:/Users/x" → "C:\Users\x".
        var windowsPath: String {
            let p = hasPrefix("/") && dropFirst(2).hasPrefix(":") ? String(dropFirst()) : self
            return p.replacingOccurrences(of: "/", with: "\\")
        }
    }
#endif
