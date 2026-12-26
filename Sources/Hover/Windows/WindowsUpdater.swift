#if os(Windows)
    import AppKit
    import DiveKit

    /// Keeps Hover up to date: it asks GitHub for the latest version, downloads it, and installs it when Hover quits, or at once from
    /// "Restart to Update". `Release` refuses an installer that is not signed by H like this one.
    @MainActor final class Updater {
        /// Only in a build H signs: one from the source never replaces itself.
        static let available = Release.signer != nil && Release.current != nil

        /// The version that is downloaded and waits for Hover to quit.
        var ready: String? { waiting?.release.version }
        var onChange: (() -> Void)?
        private var waiting: Release.Ready? { didSet { onChange?() } }
        private var next: DispatchWorkItem?, work: Task<Void, Never>?

        /// Nothing is sent on its own before the terms are accepted, or while the switch is off.
        private var allowed: Bool { Terms.accepted && Preferences.checkForUpdates }

        /// Checks now, then about once a day.
        func start() {
            Release.tidy()
            refresh()
        }
        /// Call it when the terms are accepted or the switch changes.
        func refresh() {
            next?.cancel()
            guard Self.available, allowed, waiting == nil, work == nil else { return }
            look(aloud: false)
        }
        /// "Check for Updates…": says what it finds.
        func check() { if work == nil { look(aloud: true) } }

        private func look(aloud: Bool) {
            work = Task { [weak self] in
                var wait = 86_400.0
                do {
                    if let found = try await Release.look() {
                        let ready = try await found.download()
                        self?.waiting = ready
                        if aloud {
                            await Dialog.tell(
                                "Hover \(found.version) is ready", "It is installed when you quit Hover, or now from “Restart to Update” in its menu.")
                        }
                    } else if aloud {
                        await Dialog.tell("Hover is up to date", "You have the latest version, \(Release.current ?? "").")
                    }
                } catch Release.Failure.refused(let why) {
                    NSLog("Hover: an update was refused: \(why)")
                    if aloud { await Dialog.tell("The update was refused", "Hover did not install it, because \(why).") }
                } catch {
                    // Without a connection, ask again an hour later.
                    wait = 3600
                    if aloud { await Dialog.tell("Hover could not look for updates", "Check your connection and try again.") }
                }
                guard let self else { return }
                work = nil
                guard waiting == nil else { return }
                let again = DispatchWorkItem { [weak self] in self?.refresh() }
                next = again
                DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: again)
            }
        }

        /// Installs the version that is ready and opens it.
        func restart() {
            guard waiting != nil else { return }
            reopens = true
            NSApplication.shared.terminate(nil)
        }
        private var reopens = false
        /// Hover ends, and Windows does not: the moment to install.
        func finish() {
            guard let waiting else { return }
            do { try waiting.install(reopens: reopens) } catch { NSLog("Hover: the update did not start: \(error)") }
        }
    }

    // MARK: removing it

    extension AppDelegate {
        /// The uninstaller that came with Hover. Nil for a build from the source.
        private var remover: URL? {
            let file = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("unins000.exe")
            return file.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        }
        func uninstallHover() {
            Task {
                guard let remover else {
                    return await Dialog.tell("This build was not installed", "It comes from the source: delete its folder to remove it.")
                }
                let answer = await Dialog.ask(
                    "Uninstall Hover?",
                    "This deletes your keys, settings, app preferences, logs and the voice model from this PC, and removes the app. The deleted data can’t be recovered.\n\nYour H account stays. To revoke the key Hover used, go to platform.hcompany.ai.",
                    choices: [Dialog.Choice(title: "Uninstall", look: .quiet), .no()])
                guard answer == 0 else { return }
                stopTask()
                let process = Process()
                process.executableURL = remover
                process.arguments = ["/SILENT"]
                do { try process.run() } catch { return await Dialog.tell("Hover could not remove itself", "Use “Installed apps” in the settings of Windows.") }
                // It asks this one to end, then `erase` runs.
                NSApplication.shared.terminate(nil)
            }
        }
        /// `Hover --erase`, from the uninstaller: everything Hover keeps on this PC.
        static func erase() -> Int32 {
            OneAtATime.end()
            SettingsFile.open(URL.applicationSupportDirectory.appendingPathComponent("Hover/settings.plist"))
            return Uninstall.erase(bundle: "io.holodive.agent").isEmpty ? 0 : 1
        }
    }
#endif
