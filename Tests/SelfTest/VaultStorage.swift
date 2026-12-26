import CryptoKit
import Foundation
@testable import DiveKit

/// Keys live in a private file, and only the H server in use checks H's. No real key or network.
func vaultStorageChecks() async {
    let fm = FileManager.default
    let folder = fm.temporaryDirectory.appendingPathComponent("hover-vault-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: folder) }
    let file = SecretFile(url: folder.appendingPathComponent("vault.json"))
    func mode(_ url: URL) -> Int? { (try? fm.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int }
    check(file.read() == [:], "no file, no keys")
    check(file.write(["A": "1"]) && file.write(["A": "2", "B": "é"]) && file.read() == ["A": "2", "B": "é"], "keys survive a rewrite")
    check(mode(file.url) == 0o600 && mode(folder) == 0o700, "only this user can read the keys")
    check((try? fm.contentsOfDirectory(atPath: folder.path)) == ["vault.json"], "no draft with keys is left behind")
    let damaged = SecretFile(url: folder.appendingPathComponent("damaged.json"))
    try? Data("{".utf8).write(to: damaged.url)
    check(damaged.read() == nil, "a file that cannot be read is not an empty one")
    let blocked = SecretFile(url: file.url.appendingPathComponent("vault.json"))
    check(!blocked.write(["A": "1"]), "a failed write is reported")
    sealedStorageChecks(in: folder.appendingPathComponent("sealed"))
    uninstallChecks(in: folder.appendingPathComponent("home"))

    check(Vault.updated(["A": "1"], "A", " 2\n", replaceExisting: true) == ["A": "2"], "replace and trim a key")
    check(Vault.updated(["A": "1"], "A", nil, replaceExisting: true) == [:], "remove a key")
    check(Vault.updated(["A": "1"], "A", "2", replaceExisting: false) == nil, "browser sign-in never replaces a key")
    check(Vault.updated([:], "A", "2", replaceExisting: false) == ["A": "2"], "browser sign-in stores a new key")

    func connect(_ code: Int?) async -> (Vault.Check, asked: [String]) {
        var asked: [String] = []
        let result = await Vault.checkH(key: "hk-test") { request in
            asked.append(request.url!.host!)
            check(request.value(forHTTPHeaderField: "Authorization") == "Bearer hk-test", "the key goes in a header")
            guard let code else { throw URLError(.cannotConnectToHost) }
            return (Data(#"{"data":[{"id":"holo4-27b"}]}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
        }
        return (result, asked)
    }
    for (code, expected) in [
        (200, .ok("Connected, 1 model")), (401, .refused("H refused this key")),
        (403, .refused("This H account doesn’t have access to H Models")), (503, .unreachable("H’s server is unavailable right now (503)")),
        (nil, .unreachable("Can’t reach H’s server: check your connection")),
    ] as [(Int?, Vault.Check)] {
        let (result, asked) = await connect(code)
        check(result == expected && asked == ["api.hcompany.ai"], "the US server alone checks a key: \(result) from \(asked)")
    }
}

/// Stands in for the Secure Enclave, which a virtual machine does not have.
private struct TestSeal: Sealing {
    var key = SymmetricKey(size: .bits256)
    var failure: SealError?
    func seal(_ data: Data) throws -> Data { try ChaChaPoly.seal(data, using: key).combined }
    func open(_ data: Data) throws -> Data {
        if let failure { throw failure }
        return try ChaChaPoly.open(.init(combined: data), using: key)
    }
}

/// The keys are encrypted, and none is lost on the way from the plain file.
private func sealedStorageChecks(in folder: URL) {
    let fm = FileManager.default
    let plain = SecretFile(url: folder.appendingPathComponent("vault.json"))
    let seal = TestSeal()
    var file = SecretFile(url: plain.url, sealing: seal)
    func names() -> [String] { (try? fm.contentsOfDirectory(atPath: folder.path))?.sorted() ?? [] }

    check(plain.write(["A": "secret-1"]), "an earlier version wrote a plain file")
    file.sealing = TestSeal(failure: .noAccess)
    check(file.read() == ["A": "secret-1"] && file.open() == ["A": "secret-1"] && names() == ["vault.json"], "it stays while it cannot be encrypted")
    file.sealing = seal
    check(file.open() == ["A": "secret-1"] && names() == ["vault.sealed"], "it is encrypted at the first read: \(names())")
    check((try? Data(contentsOf: file.sealedURL))?.range(of: Data("secret-1".utf8)) == nil, "the key is not in the file")
    check((try? fm.attributesOfItem(atPath: file.sealedURL.path))?[.posixPermissions] as? Int == 0o600, "only this user can read it")
    check(file.write(["A": "2", "B": "é"]) && file.read() == ["A": "2", "B": "é"], "encrypted keys survive a rewrite")
    check(plain.write(["A": "3"]) && file.open() == ["A": "3", "B": "é"] && names() == ["vault.sealed"], "a key saved since by an earlier version wins")

    file.sealing = TestSeal()
    check(file.read() == nil, "a file that does not open is not an empty one")
    check(file.startOver() == [:] && names() == ["vault.unreadable"], "it is moved aside for a new sign-in: \(names())")
    check(file.write(["A": "5"]) && file.read() == ["A": "5"], "and keys are saved again")
    check(file.sealing != nil && SecretFile(url: plain.url).startOver() == nil, "a plain file is never moved aside")
    file.sealing = TestSeal(failure: .otherMac)
    check(file.read() == [:], "keys encrypted on another Mac are gone: sign in again")

    guard let mac = MacSeal.available else { return print("· no Secure Enclave here: MacSeal is not checked") }
    file.sealing = mac
    check(file.write(["A": "4"]) && file.read() == ["A": "4"], "the Secure Enclave opens what it closed")
}

/// Uninstalling deletes Hover's own files, and nothing else.
private func uninstallChecks(in home: URL) {
    let fm = FileManager.default
    func make(_ paths: [String]) {
        for path in paths {
            let url = home.appendingPathComponent(path)
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            check(fm.createFile(atPath: url.path, contents: Data()), "made \(path)")
        }
    }
    func there(_ path: String) -> Bool { fm.fileExists(atPath: home.appendingPathComponent(path).path) }
    #if os(Windows)
        let shared = ["AppData/Local/Hover/Logs/1/log.jsonl", "AppData/Local/Hover/AppPreferences/a.txt", "AppData/Local/Hover/Parakeet/vocab.txt"]
        let own = ["AppData/Local/io.holodive.agent/vault.sealed"], preview = "AppData/Local/io.holodive.agent.preview/vault.sealed"
        let others = ["AppData/Local/Other/a", "AppData/Roaming/Hover/a", "Documents/Hover/a"]
    #else
        let shared = ["Library/Logs/Hover/1/log.jsonl", "Library/Application Support/Hover/AppPreferences/a.txt", ".cache/parakeet/parakeet_vocab.json"]
        let own = ["Library/Application Support/io.holodive.agent/vault.sealed", "Library/Caches/io.holodive.agent/a"]
        let preview = "Library/Application Support/io.holodive.agent.preview/vault.sealed"
        let others = ["Library/Application Support/Other/a", "Library/Logs/other.log", ".cache/other/a"]
    #endif
    make(shared + own + [preview] + others)
    check(Uninstall.erase(home: home, bundle: "io.holodive.agent.preview").isEmpty && !there(preview), "a preview build deletes its own keys")
    check((shared + own).allSatisfy(there), "and leaves the installed app's files")
    check(Uninstall.erase(home: home, bundle: "io.holodive.agent").isEmpty && !(shared + own).contains(where: there), "Hover deletes all of its files")
    check(others.allSatisfy(there), "and nobody else's")
}
