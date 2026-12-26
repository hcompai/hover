#if os(Windows)
    import CryptoKit
    import Foundation
    @testable import DiveKit

    /// Hover replaces itself with nothing but a newer release of H's, signed as it is.
    func windowsReleaseChecks() {
        for (a, b, newer) in [
            ("0.2.0", "0.1.9.0", true), ("0.1.10", "0.1.9", true), ("0.1.9", "0.1.9.0", false), ("0.1.8", "0.1.9", false), ("1.0", "0.9.9.9", true),
            ("9", "0.1", false), ("0.2.0-beta", "0.1", false), ("", "0.1", false), ("0.2", "", false), ("-1.0", "-2.0", false), ("٢.٠", "0.1", false),
            ("99999999999999999999.0", "0.1", false),
        ] { check(Release.isNewer(a, than: b) == newer, "\(a) is \(newer ? "" : "not ")newer than \(b)") }

        let sum = String(repeating: "ab", count: 32), good = "https://github.com/hcompai/hover/releases/download/v0.2.0/Hover-Setup-x64.exe"
        func offer(_ url: String = good, _ sha: String = sum, _ size: Any = 50_000_000, version: Any = "0.2.0", machine: String = "x64") -> Release? {
            let feed: [String: Any] = ["version": version, "x64": ["url": url, "sha256": sha, "size": size]]
            return Release.offered(by: (try? JSONSerialization.data(withJSONObject: feed)) ?? Data(), over: "0.1.9.0", machine: machine)
        }
        check(offer()?.version == "0.2.0", "a newer release is offered")
        check(offer(machine: "arm64") == nil, "not to a PC it was not made for")
        check(offer(version: "0.1.9") == nil && offer(version: "0.1.0") == nil && offer(version: 2) == nil, "neither the same version nor an older one")
        for url in [
            "http://github.com/hcompai/hover/releases/download/v0.2.0/a.exe", "https://github.com.evil.io/hcompai/hover/releases/download/v0.2.0/a.exe",
            "https://github.com/someone/hover/releases/download/v0.2.0/a.exe", "https://github.com/hcompai/hover/releases/download/../../../someone/a.exe",
            "https://user@github.com/hcompai/hover/releases/download/v0.2.0/a.exe", "https://github.com:444/hcompai/hover/releases/download/v0.2.0/a.exe",
            "https://github.com/hcompai/hover/releases/download/v0.2.0/a.msi", "file:///C:/hcompai/hover/releases/download/a.exe", "",
        ] { check(offer(url) == nil, "never from \(url)") }
        check(offer(good, "ab") == nil && offer(good, String(repeating: "zz", count: 32)) == nil, "a checksum is 64 hexadecimal digits")
        check(offer(good, sum, 0) == nil && offer(good, sum, 5_000_000_000) == nil && offer(good, sum, "50") == nil, "a size is a reasonable number")
        for junk in ["", "[]", "{", "null", "{\"version\":\"9.0\"}"] {
            check(Release.offered(by: Data(junk.utf8), over: "0.1.9") == nil, "a feed that says \(junk) offers nothing")
        }

        // Windows' own programs are signed by Microsoft; the tests are not signed.
        let system = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:\\Windows").appendingPathComponent("System32")
        let signed = ["ntoskrnl.exe", "svchost.exe", "kernel32.dll", "crypt32.dll"].lazy.compactMap {
            Release.signer(of: system.appendingPathComponent($0), online: false)
        }.first
        check(signed?.contains("Microsoft") != false, "a signature gives the name on it: \(signed ?? "")")
        let own = Bundle.main.executableURL!
        check(Release.signer(of: own, online: false) == nil && Release.signer == nil, "a build from the source carries no signature")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hover-release-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("setup.exe")
        try? Data("not a program".utf8).write(to: file)
        var why = ""
        do { _ = try Release.checked(file, offer()!, signer: "CN=H", current: "0.1.9") } catch Release.Failure.refused(let said) { why = said } catch {}
        check(why.contains("signed"), "a file without the signature is refused: \(why)")
        check((try? Data("other".utf8).write(to: file)) != nil, "a refused file is let go")
    }
#else
    func windowsReleaseChecks() {}
#endif
