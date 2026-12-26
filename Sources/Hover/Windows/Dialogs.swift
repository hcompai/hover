#if os(Windows)
    import AppKit
    import DiveKit

    /// A question in a window of its own. Hover goes on while it waits: nothing here holds the main thread.
    @MainActor final class Dialog {
        struct Choice {
            let title: String, look: Node.Look
            var isDefault = false, isCancel = false
            /// What a page behind it cannot make the user press: it waits a moment before it can be used.
            var waits = false
            static func yes(_ title: String) -> Choice { Choice(title: title, look: .primary, isDefault: true) }
            static func no(_ title: String = "Cancel") -> Choice { Choice(title: title, look: .link, isCancel: true) }
        }
        private static var open: Dialog?
        private let window: NSWindow, board = Board(frame: .zero)
        private var answer: ((Int?) -> Void)?

        /// The number of the choice, nil when the window was closed. `body`: what is under the words, described again at each change.
        /// `field`: the one to type in first.
        static func ask(_ title: String, _ text: String, width: CGFloat = 440, field: String? = nil, choices: [Choice], body: (() -> Node?)? = nil) async
            -> Int?
        {
            open?.finish(nil)
            return await withCheckedContinuation { waiting in
                let dialog = Dialog(title, text, width: width, field: field, choices: choices, body: body)
                dialog.answer = { waiting.resume(returning: $0) }
                open = dialog
                NSApp?.modalWindow = dialog.window
            }
        }
        static func tell(_ title: String, _ text: String) async {
            _ = await ask(title, text, choices: [Choice(title: "OK", look: .primary, isDefault: true, isCancel: true)])
        }

        private init(_ title: String, _ text: String, width: CGFloat, field: String?, choices: [Choice], body: (() -> Node?)?) {
            window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 200), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Hover"
            let began = ProcessInfo.processInfo.systemUptime
            func page() -> Node {
                let ready = ProcessInfo.processInfo.systemUptime - began > 1
                let buttons = choices.enumerated().map { i, choice in
                    Node.button(choice.title, choice.look, enabled: ready || !choice.waits, isDefault: choice.isDefault, isCancel: choice.isCancel) {
                        [weak self] in self?.finish(i)
                    }
                }
                return Node.column(
                    14, .start,
                    [
                        .text(title, 17, .semibold), text.isEmpty ? nil : .text(text, 13, .regular, \.soft), body?(),
                        Node.row(18, .middle, [.space] + buttons.reversed()).pad(top: 6),
                    ]
                ).pad(24, 22)
            }
            board.page = { [weak self] in
                let page = page(), height = page.size(width).height
                // It grows with what it holds.
                if let self, abs(window.frame.height - height) > 0.5 {
                    DispatchQueue.main.async { self.window.setContentSize(CGSize(width: width, height: height)) }
                }
                return page
            }
            board.onEscape = { [weak self] in self?.finish(nil) }
            window.contentView = board
            window.onClose = { [weak self] in self?.finish(nil) }
            window.setContentSize(CGSize(width: width, height: page().size(width).height))
            window.titleColor = Board.palette.ground
            window.center()
            window.makeFirstResponder(board)
            window.makeKeyAndOrderFront(nil)
            if let field { board.type(in: field) }
            if choices.contains(where: \.waits) { DispatchQueue.main.asyncAfter(deadline: .now() + 1.05) { [weak self] in self?.board.needsDisplay = true } }
        }
        private func finish(_ choice: Int?) {
            guard let answer else { return }
            self.answer = nil
            if Self.open === self { Self.open = nil; NSApp?.modalWindow = nil }
            window.close()
            answer(choice)
        }
        /// What a dialog holds changed.
        static func refresh() { open?.board.needsDisplay = true }
    }

    /// Shows the whole task a link wrote, and who wrote it. Return does nothing: running it takes a click on Run.
    @MainActor enum LinkReview {
        static func ask(_ task: LinkTask, _ answered: @escaping (Bool) -> Void) {
            Task {
                guard !task.tooLong else {
                    await Dialog.tell(
                        "A link wrote this task",
                        "It is too long to review here (\(task.text.count) characters, at most \(LinkTask.limit)), so Hover did not open it.")
                    return answered(false)
                }
                let answer = await Dialog.ask(
                    "A link wrote this task", "It comes from a web page or another app, not from you. Read all of it: Hover will do what it says.",
                    choices: [.no(), Dialog.Choice(title: "Run", look: .quiet, waits: true)],
                    body: { Node.scroll("task", height: 260, Node.text(task.text, 13.5).pad(14, 12).wide).panel(10) })
                answered(answer == 1)
            }
        }
    }

    // MARK: the tools Holo wrote

    extension AppDelegate {
        func offerToKeep(_ tool: MadeTool) {
            guard !ToolBox.tools.contains(tool) else { return }
            keepOffer?.cancel()  // one at a time: the last tool made
            keepOffer = Task { @MainActor in
                let question = "\(tool.name): \(tool.description)"
                guard await confirm.review(question, code: tool.code, title: "Keep this tool?", accept: "Keep") else { return }
                change { try ToolBox.keep(tool) }
            }
        }
        func madeToolsMenu() -> NSMenu {
            let make = NSMenuItem("Let Hover Make Tools", on: Preferences.makesTools) { [weak self] in
                Preferences.makesTools.toggle()
                self?.agent.settings.makesTools = Preferences.makesTools
                self?.buildMenu()
            }
            let tools = ToolBox.tools.map { tool in
                NSMenuItem(
                    tool.name,
                    menu: NSMenu([
                        NSMenuItem("Show Code…") {
                            Task {
                                _ = await Dialog.ask(
                                    tool.name, tool.description, width: 580, choices: [Dialog.Choice(title: "Close", look: .quiet, isCancel: true)]
                                ) {
                                    Node.scroll("code", height: 320, Node.words({ styled(tool.code, H.mono(12), $0.ink) }).pad(14, 12).wide).panel(10)
                                }
                            }
                        }, NSMenuItem("Delete") { [weak self] in self?.change { try ToolBox.remove(tool.name) } },
                    ]))
            }
            return NSMenu([make] + (tools.isEmpty ? [] : [.separator()]) + tools)
        }
        private func change(_ body: () throws -> Void) {
            do { try body() } catch {
                let why = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
                Task { await Dialog.tell("Hover could not do that", localWords(why)) }
            }
            buildMenu()
        }

        // MARK: what no screenshot shows

        /// A click makes it visible again. Of the apps, those on this PC.
        func hiddenMenu() -> NSMenu {
            let sites = HiddenSites.list.sorted().map { site in
                NSMenuItem(site, on: true) { [weak self] in
                    HiddenSites.list.removeAll { $0 == site }
                    self?.seen(site)
                }
            }
            let apps = HiddenApps.bundleIDs.compactMap { id -> NSMenuItem? in
                guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
                let name = InstalledApps.name(url)
                return NSMenuItem(name, on: true) { [weak self] in
                    HiddenApps.bundleIDs.removeAll { $0 == id }
                    self?.seen(name)
                }
            }
            return NSMenu(
                [
                    NSMenuItem("Private Browser Windows", on: Preferences.hidePrivateWindows) { [weak self] in
                        Preferences.hidePrivateWindows.toggle(); self?.buildMenu()
                    },
                    NSMenuItem("Notifications and Widgets", on: Preferences.hideNotifications) { [weak self] in
                        Preferences.hideNotifications.toggle(); self?.buildMenu()
                    },
                    NSMenuItem(
                        "Websites",
                        menu: NSMenu(sites + (sites.isEmpty ? [] : [.separator()]) + [NSMenuItem("Hide Another Website…") { [weak self] in self?.hideSite() }])),
                    .separator(),
                ] + apps + (apps.isEmpty ? [] : [.separator()]) + [NSMenuItem("Hide Another App…") { [weak self] in self?.hideApp() }])
        }
        private func seen(_ name: String) {
            buildMenu()
            orb.say("Holo can see \(name)", quiet: true, hold: 3)
        }
        private func hidden(_ name: String) {
            buildMenu()
            orb.say("Hidden from Holo: \(name)", quiet: true, hold: 3)
        }
        private func hideSite() {
            Task {
                var typed = ""
                let answer = await Dialog.ask(
                    "Hide a website from Holo", "While one of its pages is open, Holo cannot see or use that browser window.", field: "site",
                    choices: [.yes("Hide"), .no()]
                ) {
                    .field(
                        "site", typed, hint: "mybank.com", label: "Website",
                        change: {
                            typed = $0; Dialog.refresh()
                        }, submit: { Dialog.pressDefault() })
                }
                guard answer == 0 else { return }
                guard var site = HiddenSites.host(of: typed) else { return await Dialog.tell("Hover", "This is not a website address.") }
                if site.hasPrefix("www.") { site.removeFirst(4) }
                if !HiddenSites.list.contains(site) { HiddenSites.list.append(site) }
                hidden(site)
            }
        }
        /// Any program of this PC, chosen by its name: those that are open and those of the Start menu.
        private func hideApp() {
            Task {
                var search = "", chosen: String?
                let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0 != .current }
                var known: [String: String] = [:]
                for app in running { if let id = app.bundleIdentifier { known[id] = app.localizedName ?? id } }
                for (id, name) in InstalledApps.all() where known[id] == nil { known[id] = name }
                let all = known.filter { !HiddenApps.hides($0.key) }.sorted { $0.value.localizedCaseInsensitiveCompare($1.value) == .orderedAscending }
                let answer = await Dialog.ask(
                    "Hide an app from Holo", "Its windows are left out of every screenshot, and Holo cannot use them.", field: "app",
                    choices: [.yes("Hide from Holo"), .no()]
                ) {
                    let found = all.filter { search.isEmpty || $0.value.localizedCaseInsensitiveContains(search) }
                    let rows = found.map { id, name in
                        Node.pick(name, id: id, on: chosen == id) {
                            chosen = id; Dialog.refresh()
                        }
                    }
                    return .column(
                        10, .start,
                        [
                            .field(
                                "app", search, hint: "Search", label: "Search an app",
                                change: {
                                    search = $0; Dialog.refresh()
                                }),
                            Node.scroll(
                                "apps", height: 220,
                                Node.column(0, .start, rows.isEmpty ? [Node.text("No app by that name", 13, .regular, \.faint).pad(12, 10)] : rows).pad(4, 4)
                                    .wide
                            ).panel(10),
                        ])
                }
                guard answer == 0, let id = chosen, let name = known[id] else { return }
                if !HiddenApps.hides(id) { HiddenApps.bundleIDs.append(id) }
                hidden(name)
            }
        }

        // MARK: one app

        func windowControls() -> [NSMenuItem] {
            [
                NSMenuItem("Background Task…") { [weak self] in self?.backgroundDialog() },
                NSMenuItem("App Preferences…") { [weak self] in self?.preferenceDialog() },
            ]
        }
        private func pickApp(_ title: String, _ message: String) async -> NSRunningApplication? {
            let apps = NSWorkspace.shared.runningApplications.filter {
                $0.activationPolicy == .regular && $0 != .current && !$0.isTerminated && $0.bundleIdentifier != nil && !HiddenApps.hides($0.bundleIdentifier)
            }.sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
            guard !apps.isEmpty else { await Dialog.tell(title, "No app is open."); return nil }
            var chosen = 0
            let answer = await Dialog.ask(title, message, choices: [.yes("Continue"), .no()]) {
                Node.scroll(
                    "apps", height: 240,
                    Node.column(
                        0, .start,
                        apps.enumerated().map { i, app in
                            Node.pick(app.localizedName ?? "App", id: "\(app.processIdentifier)", on: chosen == i) {
                                chosen = i; Dialog.refresh()
                            }
                        }
                    ).pad(4, 4).wide
                ).panel(10)
            }
            return answer == 0 ? apps[chosen] : nil
        }
        private func preferenceDialog() {
            Task {
                guard let app = await pickApp("App preferences", "Choose a running app to edit its optional writing preferences."),
                    let bundle = app.bundleIdentifier
                else { return }
                let storage = AppPreferences()
                var note = storage.note(for: bundle) ?? ""
                let answer = await Dialog.ask(
                    app.localizedName ?? bundle,
                    "Saved on this PC and sent with model requests for this app. Use up to 500 characters. Leave out secrets and private information. Clear the field to forget this preference.",
                    width: 480, field: "note", choices: [.yes("Save"), .no()]
                ) {
                    .field(
                        "note", note, hint: "For example, use short bullet points.", label: "Preference", lines: 5,
                        change: {
                            note = $0; Dialog.refresh()
                        })
                }
                guard answer == 0 else { return }
                do { try storage.set(note, for: bundle) } catch { await Dialog.tell("Hover", localWords(String(describing: error))) }
            }
        }
        private func backgroundDialog() {
            guard termsAccepted() else { return }
            Task {
                guard !agent.running else { return await Dialog.tell("Background task", "Finish the current task before starting a background task.") }
                guard let app = await pickApp("Background task", "Choose an app with an open window. Hover will list its windows on this PC.") else { return }
                let windows = await BackgroundWindow.choices(for: app)
                guard !windows.isEmpty else {
                    return await Dialog.tell("Background task", "No window Hover can read was found. Check the app and its windows.")
                }
                var chosen = 0, request = "", auto = false
                let answer = await Dialog.ask(
                    "Work in \(app.localizedName ?? "one window")",
                    "Only the selected window’s control labels and toggle states go to the model with your request and preferences. No screenshots. Review each action before it runs. The task stops if you switch to this app.",
                    width: 500, field: "request", choices: [.yes("Start"), .no()]
                ) {
                    .column(
                        12, .start,
                        [
                            Node.scroll(
                                "windows", height: 120,
                                Node.column(
                                    0, .start,
                                    windows.enumerated().map { i, w in
                                        Node.pick(w.name.isEmpty ? "Untitled window" : w.name, id: "\(i)", on: chosen == i) {
                                            chosen = i; Dialog.refresh()
                                        }
                                    }
                                ).pad(4, 4).wide
                            ).panel(10),
                            .field(
                                "request", request, hint: "What should Hover do in this window?", label: "Request", lines: 3,
                                change: {
                                    request = $0; Dialog.refresh()
                                }),
                            .checkbox("Allow clearly named checkboxes without review", on: auto) {
                                auto.toggle(); Dialog.refresh()
                            },
                        ])
                }
                guard answer == 0, !agent.running else { return }
                agent.runInWindow(windows[chosen], request: request, autoToggle: auto)
            }
        }

        /// Off until the user asks for it: the logs otherwise hold no words and no screenshots.
        func toggleRecording() {
            guard TaskLog.level != .debug else {
                Preferences.logLevel = nil
                return buildMenu()
            }
            Task {
                let answer = await Dialog.ask(
                    "Record your tasks on this PC?",
                    "Hover will keep what you ask, what Holo answers and each screenshot it sends, to find out why a task failed. They stay in Hover's log folder on this PC and are erased after \(TaskLog.daysKept) days.",
                    choices: [.yes("Record"), .no()])
                if answer == 0 { Preferences.logLevel = TaskLog.Level.debug.rawValue }
                buildMenu()
            }
        }
    }

    extension Node {
        /// One line of a list of which one is chosen.
        static func pick(_ title: String, id: String, on: Bool, press: @escaping () -> Void) -> Node {
            let words = Node.text(title.replacingOccurrences(of: "\n", with: " "), 13.5, on ? .semibold : .regular)
            return Size({ CGSize(width: $0, height: 30) }).drawn { r, painter in
                let spot = "pick " + id
                if on || painter.board.isHot(spot) || painter.board.isRing(spot) {
                    painter.fill(r, painter.p.accent.withAlphaComponent(on ? 0.18 : 0.08), radius: 7)
                }
                if on { Mark.check(in: CGRect(x: r.minX + 8, y: r.midY - 8, width: 16, height: 16), painter.p.accent) }
                painter.c.group(clip: CGPath(rect: r, transform: nil)) {
                    let own = words.size(1e4)
                    words.paint(CGRect(x: r.minX + 32, y: r.midY - own.height / 2, width: max(own.width, r.width), height: own.height), painter)
                }
                painter.add(Spot(id: spot, rect: r, kind: .button, label: title, isOn: on, press: press))
            }
        }
    }
    extension Board {
        func isHot(_ id: String) -> Bool { hot == id }
        func isRing(_ id: String) -> Bool { ring == id }
    }
    extension Dialog {
        /// As Return does outside a field.
        static func pressDefault() { open?.board.spots.last { $0.isDefault && $0.enabled }?.press() }
    }
#endif
