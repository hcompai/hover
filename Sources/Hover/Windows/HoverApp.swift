#if os(Windows)
    import AppKit
    import DiveKit

    @main enum HoverApp {
        /// `Hover --link hover://…`: how Windows opens a link. Nothing else is read from what Hover is started with.
        private static var link: String? {
            let words = CommandLine.arguments
            return words.count == 3 && words[1] == "--link" ? words[2] : nil
        }
        @MainActor private static var delegate: AppDelegate?

        static func main() {
            NSApplication.useRealPixels()
            NSApplication.name("HCompany.Hover")
            MainActor.assumeIsolated {
                if CommandLine.arguments.dropFirst() == ["--erase"] { exit(AppDelegate.erase()) }
                guard OneAtATime.begin(with: link ?? "", heard: heard) else { exit(0) }
                SettingsFile.open(URL.applicationSupportDirectory.appendingPathComponent("Hover/settings.plist"))
                H.registerFonts()  // before any view is built
                let app = AppDelegate()
                delegate = app
                NSApplication.willTerminate = {
                    SystemCursor.hidden = false
                    app.menuBarIcon?.remove()
                    SettingsFile.current?.synchronize()
                    if !NSApplication.isWindowsClosing { app.updates.finish() }
                }
                // From inside the loop, as everything that follows.
                DispatchQueue.main.async {
                    app.start()
                    // The Start menu takes a second or two to read: before the first request, not during it.
                    DispatchQueue.global(qos: .utility).async { _ = InstalledApps.all() }
                    if let link { heard(link) }
                }
                exit(NSApplication.shared.run())
            }
        }
        /// What another copy was opened with: a link, or nothing.
        @MainActor private static func heard(_ words: String) {
            if words.isEmpty { delegate?.openedAgain() } else if let url = URLComponents(string: words) { delegate?.open(url) }
        }
    }
#endif
