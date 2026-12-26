import Foundation

#if os(Windows)
    import CHoverWin
#endif

/// Deletes what Hover keeps on this Mac. macOS does not tell an app that it was dragged to the Trash, so this runs from
/// Hover → Uninstall Hover….
public enum Uninstall {
    /// Everything Hover writes outside its bundle, settings aside. A preview build shares the folders named Hover and the
    /// voice model with the installed app: it leaves them.
    static func leftovers(home: URL, bundle: String) -> [URL] {
        #if os(Windows)
            // The installer removes the program itself.
            let paths = ["AppData/Local/\(bundle)"] + (bundle.hasSuffix(".preview") ? [] : ["AppData/Local/Hover"])
            return paths.map(home.appendingPathComponent)
        #else
            var paths = [
                "Library/Application Support/\(bundle)", "Library/Caches/\(bundle)", "Library/HTTPStorages/\(bundle)",
                "Library/HTTPStorages/\(bundle).binarycookies", "Library/Saved Application State/\(bundle).savedState",
            ]
            if !bundle.hasSuffix(".preview") {
                paths += ["Application Support/Hover", "Application Support/HoloPrime", "Logs/Hover", "Logs/HoloPrime"].map { "Library/" + $0 }
                paths += [".cache/parakeet", ".cache/parakeet.download"]
            }
            return paths.map(home.appendingPathComponent)
        #endif
    }

    /// Returns what could not be deleted.
    static func erase(home: URL, bundle: String) -> [URL] {
        leftovers(home: home, bundle: bundle).filter {
            do { try FileManager.default.removeItem(at: $0) } catch CocoaError.fileNoSuchFile { return false } catch { return true }
            return false
        }
    }

    /// Deletes the files, then the settings. Hover must quit right after: it would write some again.
    public static func erase(bundle: String) -> [URL] {
        guard !bundle.isEmpty else { return [] }
        let left = erase(home: .homeDirectory, bundle: bundle)
        #if os(Windows)
            hv_sandbox_forget()
        #endif
        UserDefaults.standard.removePersistentDomain(forName: bundle)
        CFPreferencesAppSynchronize(bundle as CFString)
        return left
    }
}
