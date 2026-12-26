import Foundation

/// A small file of secrets that only this macOS user can read (0600, in a 0700 folder kept out of backups). With `sealing`
/// it is encrypted, in `<name>.sealed`; earlier versions wrote plain JSON at `url`.
struct SecretFile: Sendable {
    let url: URL
    var sealing: (any Sealing)?

    var sealedURL: URL { url.deletingPathExtension().appendingPathExtension("sealed") }

    /// The secrets, after encrypting a plain file left by an earlier version. If that fails, it stays and is still read.
    func open() -> [String: String]? {
        guard let values = read() else { return nil }
        if sealing != nil, FileManager.default.fileExists(atPath: url.path) { _ = write(values) }
        return values
    }

    /// Nil when there is a file that cannot be read: it may hold keys, so nothing may be written over it.
    func read() -> [String: String]? {
        guard let plain = secrets({ try Data(contentsOf: url) }) else { return nil }
        guard let sealing else { return plain }
        guard let sealed = secrets({ try sealing.open(Data(contentsOf: sealedURL)) }) else { return nil }
        // Encrypting removes the plain file: one that is there again comes from an earlier version used since.
        return sealed.merging(plain) { _, newer in newer }
    }

    /// For a sealed file that no longer opens, as after macOS was erased on the same Mac: it is moved aside, not deleted, so that
    /// the user can sign in again. Nil when there is no such file, or when it is the plain one that cannot be read.
    func startOver() -> [String: String]? {
        guard sealing != nil, let plain = secrets({ try Data(contentsOf: url) }) else { return nil }
        let aside = url.deletingPathExtension().appendingPathExtension("unreadable")
        return rename(sealedURL.path, aside.path) == 0 ? plain : nil
    }

    private func secrets(_ data: () throws -> Data) -> [String: String]? {
        do {
            return try JSONDecoder().decode([String: String].self, from: data())
        } catch CocoaError.fileReadNoSuchFile { return [:] } catch SealError.otherMac { return [:] } catch { return nil }
    }

    /// The encrypted file must open before it replaces anything, and the plain one goes last.
    func write(_ values: [String: String]) -> Bool {
        guard let data = try? JSONEncoder().encode(values) else { return false }
        guard let sealing else { return replace(url, with: data) }
        guard let sealed = try? sealing.seal(data), (try? sealing.open(sealed)) == data, replace(sealedURL, with: sealed) else { return false }
        do { try FileManager.default.removeItem(at: url) } catch CocoaError.fileNoSuchFile {} catch { return false }
        return true
    }

    /// Replaces the file in one step, so a crash never leaves half of it. The permissions are set before it holds anything.
    private func replace(_ url: URL, with data: Data) -> Bool {
        let fm = FileManager.default
        var folder = url.deletingLastPathComponent()
        let draft = folder.appendingPathComponent(".\(UUID().uuidString)")
        defer { try? fm.removeItem(at: draft) }
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            #if os(Windows)
                // Windows ignores the permissions above. What is made in the folder gets its access list.
                guard keepPrivate(folder) else { return false }
            #endif
            var local = URLResourceValues()
            local.isExcludedFromBackup = true
            try? folder.setResourceValues(local)
            guard fm.createFile(atPath: draft.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return false }
            return rename(draft.path, url.path) == 0
        } catch { return false }
    }
}
