#if os(Windows)
    import AppKit
    import DiveKit

    /// Hover's keys, from any program.
    @MainActor final class HotKeys {
        /// As the pages and the menus show them.
        static let shown: [([String], String)] = [
            (["Ctrl", "Win", "H"], "Start or stop listening"), (["Ctrl", "Win", "J"], "Type a request instead"),
            (["Ctrl", "Shift", "."], "Stop the task (or Esc twice)"),
        ]
        private static let talk = 1, type = 2, stop = 10

        /// The keys that another program had already.
        private(set) var taken: [String] = []

        func start(for app: AppDelegate) {
            taken = []
            // Win+H is Windows' own dictation: Ctrl with it is free.
            if !GlobalKeys.set(Int32(Self.talk), [.control, .windows], key: 0x48, { [weak app] in app?.toggleVoice() }) { taken.append("Ctrl+Win+H") }
            if !GlobalKeys.set(
                Int32(Self.type), [.control, .windows], key: 0x4A,
                { [weak app] in
                    app?.prepare(); app?.orb.toggleTyping()
                })
            {
                taken.append("Ctrl+Win+J")
            }
            GlobalKeys.whenLayoutChanges = { [weak app] in app?.listenForStop() }
        }
        /// Only while there is something to stop: the rest of the time, these keys belong to the programs.
        func listenForStop(_ on: Bool, _ press: @escaping () -> Void) {
            let wanted = on ? Array(Set(StopShortcut.codes(running: true).compactMap(GlobalKeys.number))).sorted().prefix(2) : []
            for i in 0..<2 {
                if i < wanted.count {
                    GlobalKeys.set(Int32(Self.stop + i), [.control, .shift], key: wanted[i], press)
                } else {
                    GlobalKeys.remove(Int32(Self.stop + i))
                }
            }
        }
    }

    /// Hover's icon next to the clock.
    @MainActor final class MenuBarIcon {
        private let icon: TrayIcon
        init(lines: @escaping () -> [NSMenuItem]) {
            icon = TrayIcon(
                tip: "Hover",
                draw: { c, side, dark in
                    let mark = Mark(side * 0.94)
                    c.translateBy(x: (side - mark.box.width) / 2, y: (side - mark.box.height) / 2)
                    c.setFillColor((dark ? H.paper : H.ink).cgColor)
                    c.addPath(mark.tip); c.fillPath()
                    c.setFillColor(H.hex(dark ? 0xB48CF5 : 0x7C4AE8).cgColor)
                    c.addPath(mark.ball); c.fillPath()
                }, pressed: { NSMenu(lines()).popUp() })
        }
        func remove() { icon.remove() }
    }

    extension AppDelegate {
        func registerHotKey() {
            hotKeys.start(for: self)
            guard !hotKeys.taken.isEmpty else { return }
            NSLog("Hover: another program has \(hotKeys.taken.joined(separator: ", "))")
        }
        func listenForStop() { hotKeys.listenForStop(orb.running || agent.voiceActive) { [weak self] in self?.stopFromShortcut() } }

        /// The few lines needed at any time; Settings has all of them.
        func menuBarLines() -> [NSMenuItem] {
            var out = [
                NSMenuItem("Show Hover", keys: "Ctrl+Win+J") { [weak self] in self?.openBar() },
                NSMenuItem(agent.voiceActive ? "Stop Listening" : "Start Listening", keys: "Ctrl+Win+H") { [weak self] in self?.toggleVoice() },
            ]
            // With the microphone on, the shortcut ends the listening too.
            if agent.hasTask {
                let listens = agent.voiceActive
                out.append(NSMenuItem("Stop Task", keys: listens ? "" : "Ctrl+Shift+.") { [weak self] in listens ? self?.stopTaskAlone() : self?.stopTask() })
            }
            out += [
                NSMenuItem("Forget This Conversation") { [weak self] in self?.forgetConversation() }, .separator(), NSMenuItem("Speech", menu: speechMenu()),
                NSMenuItem("Hidden from Holo", menu: hiddenMenu()), NSMenuItem("Tools Hover Made", menu: madeToolsMenu()),
                NSMenuItem("Vault…") { [weak self] in self?.openVault() }, NSMenuItem("Settings…") { [weak self] in self?.openSettings() },
            ]
            if Updater.available { out.append(NSMenuItem(updateTitle) { [weak self] in self?.update() }) }
            return out + [.separator(), NSMenuItem("Quit Hover") { NSApp?.terminate(nil) }]
        }

        /// Everything, for the last page of Settings.
        func buildMenu() {
            var out: [NSMenuItem] = []
            if Updater.available { out += [NSMenuItem(updateTitle) { [weak self] in self?.update() }, .separator()] }
            out.append(NSMenuItem("Type a Request") { [weak self] in self?.openBar() })
            out += windowControls()
            out += [
                NSMenuItem("Forget This Conversation") { [weak self] in self?.forgetConversation() },
                NSMenuItem("Clear Drawings") { [weak self] in self?.clearInk() }, .separator(),
                NSMenuItem("Connection Log…") { [weak self] in self?.openLogs() },
                NSMenuItem("Record Tasks on This PC", on: TaskLog.level == .debug) { [weak self] in self?.toggleRecording() }, .separator(),
                NSMenuItem("Speech", menu: speechMenu()),
                NSMenuItem("Spoken Input", menu: languageMenu()),
                NSMenuItem("Work in the Background", on: agent.settings.background) { [weak self] in self?.toggleBackground() },
                NSMenuItem("Show Live Captions", on: live) { [weak self] in self?.toggleLiveCaptions() },
                NSMenuItem("Tools Hover Made", menu: madeToolsMenu()), NSMenuItem("Hidden from Holo", menu: hiddenMenu()), .separator(),
                NSMenuItem("Uninstall Hover…") { [weak self] in self?.uninstallHover() },
            ]
            SetupWindowController.shared.model.menu = out
        }
        private func languageMenu() -> NSMenu {
            var out: [NSMenuItem] = []
            for (code, title) in [("", "Automatic")] + SpokenLanguage.all {
                let missing = !code.isEmpty && !ScribeLink.enabled && !FinalWords.knows(code)
                out.append(
                    choice(missing ? title + " (needs ElevenLabs)" : title, on: (SpokenLanguage.chosen ?? "") == code) { [weak self] in
                        self?.hear(language: code)
                    })
                if code.isEmpty { out.append(.separator()) }
            }
            return NSMenu(out)
        }
        private func speechMenu() -> NSMenu {
            NSMenu(
                Self.speechEngines().map { engine in
                    let title = localWords(engine.title)
                    return choice(title, on: Self.speechEngineInUse == engine.id) { [weak self] in self?.hear(with: engine.id, called: title) }
                })
        }
        private func choice(_ title: String, on: Bool, run: @escaping () -> Void) -> NSMenuItem {
            let item = NSMenuItem(title, run: run)
            (item.isOn, item.isChoice) = (on, true)
            return item
        }

        /// Hover was opened while it runs. Any program can do that, so it never opens the microphone.
        func openedAgain() {
            if SetupWindowController.shared.resume() || agent.voiceActive || agent.running { return }
            sayHowToTalk()
        }
    }
#endif
