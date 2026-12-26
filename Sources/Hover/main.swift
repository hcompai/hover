import AppKit
import Carbon.HIToolbox
import DiveKit

extension AppDelegate: NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleURL(_:reply:)),
            forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    func applicationWillTerminate(_ notification: Notification) { SystemCursor.hidden = false }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // One Hover at a time: a second copy opens the first again, as a click on its Dock icon does, and quits.
        if let id = Bundle.main.bundleIdentifier,
            let other = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: { $0 != NSRunningApplication.current })
        {
            other.activate()
            guard let first = other.bundleURL else { return NSApp.terminate(nil) }
            NSWorkspace.shared.openApplication(at: first, configuration: .init()) { _, _ in
                DispatchQueue.main.async { NSApp.terminate(nil) }
            }
            return
        }
        NSApp.setActivationPolicy(.regular)  // a Dock app
        // `-setupOnly YES`: only the setup window (to try it next to a running Hover).
        if Preferences.setupOnly {
            buildMenu()
            SetupWindowController.shared.model.onFinish = { NSApp.terminate(nil) }
            SetupWindowController.shared.showOnboarding(page: .welcome)
            return
        }
        start()
    }

    // MARK: menu

    /// Main menu: everything. `MenuBarIcon` has the few lines needed from any app.
    func buildMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem(); main.addItem(appItem)
        let app = NSMenu()
        app.addItem(withTitle: "About Hover", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        if Updater.available { app.addItem(withTitle: updateTitle, action: #selector(update), keyEquivalent: "") }
        app.addItem(.separator())
        app.addItem(withTitle: "Type a Request", action: #selector(openBar), keyEquivalent: "n")
        addWindowControls(to: app)
        app.addItem(withTitle: "Stop Hover", action: #selector(stopTask), keyEquivalent: ".").keyEquivalentModifierMask = [.command, .shift]
        app.addItem(withTitle: "Forget This Conversation", action: #selector(forgetConversation), keyEquivalent: "")
        app.addItem(withTitle: "Clear Drawings", action: #selector(clearInk), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Connection Log…", action: #selector(openLogs), keyEquivalent: "")
        let recording = app.addItem(withTitle: "Record Tasks on This Mac", action: #selector(toggleRecording), keyEquivalent: "")
        recording.state = TaskLog.level == .debug ? .on : .off
        app.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        let speechItem = NSMenuItem(title: "Speech", action: nil, keyEquivalent: "")
        speechItem.submenu = speechMenu()
        app.addItem(.separator())
        app.addItem(speechItem)
        let input = NSMenuItem(title: "Spoken Input", action: nil, keyEquivalent: "")
        let languages = NSMenu(title: input.title)
        for (code, title) in [("", "Automatic")] + SpokenLanguage.all {
            let missing = !code.isEmpty && !ScribeLink.enabled && !FinalWords.knows(code)
            let item = languages.addItem(withTitle: missing ? title + " (needs ElevenLabs)" : title, action: #selector(setSpokenInput(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = code
            item.state = (SpokenLanguage.chosen ?? "") == code ? .on : .off
            if code.isEmpty { languages.addItem(.separator()) }
        }
        input.submenu = languages
        app.addItem(input)
        // Background mode: Hover works in the app in front while the user keeps their screen (not in Chrome's pages).
        let background = NSMenuItem(title: "Work in the Background", action: #selector(toggleBackground), keyEquivalent: "")
        background.state = agent.settings.background ? .on : .off
        app.addItem(background)
        let captions = NSMenuItem(title: "Show Live Captions", action: #selector(toggleLiveCaptions), keyEquivalent: "")
        captions.state = live ? .on : .off
        app.addItem(captions)
        let tools = NSMenuItem(title: "Tools Hover Made", action: nil, keyEquivalent: "")
        tools.submenu = madeToolsMenu()
        app.addItem(tools)
        let hidden = NSMenuItem(title: "Hidden from Holo", action: nil, keyEquivalent: "")
        hidden.submenu = hiddenMenu()
        app.addItem(hidden)
        app.addItem(.separator())
        app.addItem(withTitle: "Uninstall Hover…", action: #selector(uninstallHover), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Hover", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit Hover", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        for i in app.items where i.action.map({ !["orderFrontStandardAboutPanel:", "hide:", "terminate:"].contains(NSStringFromSelector($0)) }) ?? false {
            i.target = self
        }
        appItem.submenu = app
        SetupWindowController.shared.model.menu = app.items
        // Edit menu so ⌘V/⌘A work in the request field.
        let editItem = NSMenuItem(); main.addItem(editItem)
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        NSApp.mainMenu = main
    }

    // MARK: Dock

    /// A click on the Dock icon starts listening, as ⌃H does, and never stops anything. While the setup is not finished,
    /// it shows the setup. Any app can open Hover again, so only the Dock's own click opens the microphone.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if SetupWindowController.shared.resume() || agent.voiceActive || agent.running { return false }
        let pid = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value
        let opener = pid.flatMap { NSRunningApplication(processIdentifier: $0) }?.bundleIdentifier
        if opener == "com.apple.dock" { toggleVoice() } else { sayHowToTalk() }
        return false
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "Type a Request", action: #selector(openBar), keyEquivalent: "").target = self
        addWindowControls(to: menu)
        if agent.running { menu.addItem(withTitle: "Stop Hover", action: #selector(stopFromDock), keyEquivalent: "").target = self }
        let speech = NSMenuItem(
            title: "Speech: \(Self.speechEngines().first { $0.id == Self.speechEngineInUse }?.title ?? Self.speechEngineInUse)", action: nil, keyEquivalent: "")
        speech.submenu = speechMenu()
        menu.addItem(.separator())
        menu.addItem(speech)
        return menu
    }

    func speechMenu() -> NSMenu {
        let menu = NSMenu()
        let current = Self.speechEngineInUse
        for engine in Self.speechEngines() {
            let item = NSMenuItem(title: engine.title, action: #selector(setSpeechEngine(_:)), keyEquivalent: "")
            item.representedObject = engine.id
            item.target = self
            item.state = current == engine.id ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    @objc func setSpeechEngine(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { hear(with: id, called: sender.title) }
    }
    @objc func setSpokenInput(_ sender: NSMenuItem) {
        if let code = sender.representedObject as? String { hear(language: code) }
    }

    /// Off until the user asks for it: the logs otherwise hold no words and no screenshots.
    @objc func toggleRecording() {
        if TaskLog.level == .debug {
            Preferences.logLevel = nil
        } else {
            let dialog = NSAlert()
            dialog.messageText = "Record your tasks on this Mac?"
            dialog.informativeText =
                "Hover will keep what you ask, what Holo answers and each screenshot it sends, to find out why a task failed. "
                + "They stay in Hover's log folder on this Mac and are erased after \(TaskLog.daysKept) days."
            dialog.addButton(withTitle: "Record")
            dialog.addButton(withTitle: "Cancel")
            guard dialog.runModal() == .alertFirstButtonReturn else { return }
            Preferences.logLevel = TaskLog.Level.debug.rawValue
        }
        buildMenu()
    }

    // MARK: Keyboard shortcuts

    private static let signature = OSType(0x4850524D)  // "HPRM"

    /// ⌘⇧ and the "." key of the layout in use: called again when the layout changes, and when a task starts or ends.
    /// The new key works before the old one is given up.
    func listenForStop() {
        let wanted = StopShortcut.codes(running: orb.running)
        for code in wanted where stopHotKeys[code] == nil {
            var key: EventHotKeyRef?
            RegisterEventHotKey(
                code, UInt32(cmdKey | shiftKey), EventHotKeyID(signature: Self.signature, id: 2), GetApplicationEventTarget(), 0, &key)
            stopHotKeys[code] = key
        }
        guard wanted.contains(where: { stopHotKeys[$0] != nil }) else { return }
        for (code, key) in stopHotKeys where !wanted.contains(code) {
            UnregisterEventHotKey(key)
            stopHotKeys[code] = nil
        }
    }

    func registerHotKey() {
        let signature = Self.signature
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ in
                var id = EventHotKeyID()
                GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                    nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
                let which = id.id
                DispatchQueue.main.async {
                    guard let app = NSApp.delegate as? AppDelegate else { return }
                    switch which {
                    case 2: app.stopFromShortcut()
                    case 3: app.toggleVoice()
                    case 1: app.prepare(); app.orb.toggleTyping()
                    default: break
                    }
                }
                return noErr
            }, 1, &pressed, nil, nil)
        // ⌃⌘H: type a request (macOS keeps ⌥⌘Space for a Finder search).
        RegisterEventHotKey(
            UInt32(kVK_ANSI_H), UInt32(controlKey | cmdKey),
            EventHotKeyID(signature: signature, id: 1), GetApplicationEventTarget(), 0, &hotKey)
        listenForStop()
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(layoutChanged), name: .init(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil,
            suspensionBehavior: .deliverImmediately)
        // ⌃⌥V: talk to Hover without opening the field (⌥-only shortcuts never fire on recent macOS).
        RegisterEventHotKey(
            UInt32(kVK_ANSI_V), UInt32(controlKey | optionKey),
            EventHotKeyID(signature: signature, id: 3), GetApplicationEventTarget(), 0, &voiceHotKey)
        // ⌃H: start listening; each sentence goes when you pause; ⌃H again closes the microphone.
        RegisterEventHotKey(
            UInt32(kVK_ANSI_H), UInt32(controlKey),
            EventHotKeyID(signature: signature, id: 3), GetApplicationEventTarget(), 0, &talkHotKey)
    }

    @objc private func layoutChanged() { listenForStop() }

    // MARK: hover:// URLs
    //
    // Any web page or app can open these, so by default they can only open the request field,
    // offer a task the user reviews first (`LinkReview`) or stop a task.
    // Scripting and tests opt in with: defaults write io.holodive.agent allowURLControl -bool YES
    //   hover://run?task=…     start a task (default: show it for review first)
    //   hover://exec?lines=…   run command lines without a model
    //   hover://steer?text=…   tell the running task something
    //   hover://voice          start a voice session
    //   hover://resume         continue the last stopped task
    //   hover://snapshot       debug screenshot including Hover's overlays
    //   hover://preview        play made-up steps; hover://details, hover://orbdebug: the list under the orb
    //   hover://composer       open / close the request field
    //   hover://permissions    write what macOS grants to a local file
    //   hover://stop
    // Links written before the app was renamed (holoprime://) work the same.

    @objc func handleURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        if let raw = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue, let url = URLComponents(string: raw) { open(url) }
    }
}

// The brief second process of `PermissionKind.registerAccessibility`: one check, no app.
if CommandLine.arguments.contains(PermissionKind.registerAccessibilityFlag) {
    _ = AXIsProcessTrusted()
    exit(0)
}

ToolSandbox.serveIfAsked()  // this process may only be here to run a tool Holo made

MainActor.assumeIsolated {
    let app = NSApplication.shared
    H.registerFonts()  // before any view is built
    if let i = CommandLine.arguments.firstIndex(of: "--snapshot-setup"), i + 1 < CommandLine.arguments.count {
        SetupSnapshot.render(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
        exit(0)
    }
    if Bundle.main.bundleIdentifier?.hasSuffix(".preview") != true { FormerName.moveFiles() }
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
