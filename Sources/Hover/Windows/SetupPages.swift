#if !os(macOS)
    import AppKit
    import DiveKit
    import SwiftUI

    /// What Windows lets the user refuse. It has no switch for seeing the screen or for the mouse and the keyboard.
    enum PermissionKind: String, CaseIterable {
        case accessibility, microphone, screen

        enum State: Equatable { case granted, denied, notAsked }
        var state: State {
            self != .microphone || VoiceIO.permission == "authorized" ? .granted : .denied
        }
        static let settings = URL(string: "ms-settings:privacy-microphone")!
        /// Windows has nothing to ask with: its switch is in the settings.
        @MainActor func request() { NSWorkspace.shared.open(Self.settings) }
    }

    /// The pages of the setup window: the first launch, page after page, and the same ones as tabs in Settings.
    @MainActor struct SetupPages {
        static let size = CGSize(width: 720, height: 560)
        let model: SetupModel
        let state: SetupState

        var whole: Node {
            let page: Node
            if let document = state.reading { return LegalPage(document: document, state: state).node }
            if let question = state.question { return question.page }
            if model.mode == .settings {
                page =
                    switch model.tab {
                    case .permissions: permissions(settings: true)
                    case .vault: vault(settings: true)
                    case .shortcuts: shortcuts
                    case .advanced: menu
                    }
            } else {
                page =
                    switch model.page {
                    case .welcome: welcome
                    case .terms: terms
                    case .permissions: permissions(settings: false)
                    case .vault: vault(settings: false)
                    case .speech: speech
                    case .ready: ready
                    }
            }
            var body = page
            body.stretches = true
            let foot = model.mode == .onboarding && model.page != .welcome
            return .column(0, .start, [header, body, foot ? footer : nil])
        }

        // MARK: around the pages

        private var header: Node {
            if model.mode == .settings {
                return .row(26, .middle, SetupModel.Tab.allCases.map(tab)).pad(top: 14).frame(Self.size.width, 60)
            }
            guard model.page != .welcome else { return .gap(24) }
            let steps: [(SetupModel.Page, String)] = [
                (.terms, "Privacy"), (.permissions, "Permissions"), (.vault, "Model"), (.speech, "Voice"), (.ready, "Ready"),
            ]
            return .row(22, .middle, steps.enumerated().map { step($0.offset + 1, $0.element.1, $0.element.0) }).pad(top: 12).frame(Self.size.width, 60)
        }
        private func tab(_ tab: SetupModel.Tab) -> Node {
            let current = model.tab == tab, words = Node.text(tab.rawValue, 13.5, current ? .semibold : .medium, current ? \.ink : \.soft)
            let id = "tab " + tab.rawValue, model = model
            return Size({ CGSize(width: words.size($0).width, height: 30) }).drawn { r, painter in
                words.paint(r, painter)
                let hot = painter.board.isHot(id)
                if current || hot {
                    painter.fill(CGRect(x: r.minX, y: r.maxY - 6, width: r.width, height: current ? 2 : 1), current ? painter.p.accent : painter.p.hairline)
                }
                if painter.board.isRing(id) { painter.edge(r.insetBy(dx: -8, dy: -4), painter.p.accent, radius: 8, width: 2) }
                painter.add(
                    Spot(id: id, rect: r.insetBy(dx: -8, dy: -4), kind: .button, label: tab.rawValue, isOn: current) {
                        model.leaveVault(); model.tab = tab
                    })
            }
        }
        private func step(_ number: Int, _ title: String, _ page: SetupModel.Page) -> Node {
            let current = page == model.page, done = page.rawValue < model.page.rawValue
            let ring: Node =
                done
                ? .status(.granted, 18)
                : Node.text("\(number)", 10.5, .semibold, current ? \.accent : \.faint).frame(18, 18).over { r, painter in
                    painter.edge(r, current ? painter.p.accent : painter.p.hairline, radius: 9, width: 1.5)
                }
            return .row(8, .middle, [ring, .text(title, 13, current ? .semibold : .medium, current || done ? \.ink : \.faint)])
        }
        private var footer: Node {
            let model = model
            func next(_ title: String = "Continue", enabled: Bool = true, _ press: (() -> Void)? = nil) -> Node {
                .button(title, .primary, id: "next", enabled: enabled, isDefault: true) { press?() ?? model.next() }
            }
            func later() -> Node { .button("Later", .link) { model.next() } }
            let right: [Node?] =
                switch model.page {
                case .welcome: []
                case .terms: [next(enabled: model.agrees) { model.acceptTerms() }]
                case .permissions: model.permissionsReady ? [next()] : [later(), next(enabled: false)]
                case .vault: model.hasModel ? [next()] : model.signingIn || model.sourceInUse != nil ? [] : [later()]
                case .speech: model.hasVoice ? [next()] : model.elevenWaiting || model.saving(Vault.elevenLabs.id) ? [] : [later()]
                case .ready: [next(model.startsTalking ? "Start talking" : "Open Hover") { model.finish() }]
                }
            return Node.row(
                20, .middle,
                [
                    .button("Back", .link) {
                        model.leaveVault(); model.back()
                    }, .space,
                ] + right
            ).pad(32, 0).frame(Self.size.width, 72)
        }
        private func title(_ title: String?, _ lead: String) -> Node {
            .column(6, .start, [title.map { .text($0, 24, .semibold) }, .text(lead, 14, .regular, \.soft)])
        }
        private func list(_ rows: [Node], inset: CGFloat = 0) -> Node {
            .column(0, .start, rows.enumerated().flatMap { $0.offset > 0 ? [Node.line.pad(left: inset), $0.element] : [$0.element] }).panel()
        }
        private func rowIcon(_ glyph: String) -> Node {
            Node.icon(glyph, 16).frame(34, 34).over { r, painter in
                painter.fill(r, painter.p.raised, radius: 9)
                painter.edge(r, painter.p.hairline, radius: 9)
            }
        }
        private func words(_ title: String, _ detail: String) -> Node {
            Node.column(2, .start, [.text(title, 14, .semibold), .text(detail, 12.5, .regular, \.soft)]).filling
        }

        // MARK: the first launch

        private var welcome: Node {
            let model = model, state = state
            // As on a Mac: the octopus, or the logo without the glass look.
            let glass = Preferences.glassLook, side = glass ? 132 : CursorLoop.logo
            if glass { state.greet() }
            let home = Size({ _ in CGSize(width: side, height: side) }).drawn { r, _ in state.home = r }
            let start = Node.button("Get started", .primary, isDefault: true) { model.next() }
            let placed = Size(start.size).drawn { r, painter in
                state.start = r; start.paint(r, painter)
            }
            let page = Node.column(
                16, .middle,
                [
                    home, Node.text("Hover", 34, .semibold).arrive(0.05),
                    Node.text("Talk to your PC. It listens, looks at your screen\nand does the clicking while you watch.", 15, .regular, \.soft, side: .center)
                        .arrive(0.1),
                    placed.pad(top: 14).arrive(0.15),
                    Node.text("A few minutes: your microphone, a model and your voice.", 12.5, .regular, \.faint).pad(top: 18).arrive(0.2),
                ])
            return Size({ CGSize(width: $0, height: 0) }).drawn { r, painter in
                painter.dots(r)
                page.frame(r.width, r.height).paint(r, painter)
                if glass, let greeter = state.greeter {
                    painter.welcomer(greeter, from: state.home, to: state.start)
                } else if !glass {
                    painter.cursor(from: state.home, to: state.start)
                }
            }
        }
        private var terms: Node {
            let model = model, state = state
            let facts = [
                (
                    "\u{E7F4}", "Your screen and your words",
                    "Go to H, so that Hover can understand and act. Images are deleted at once, your words after 30 days (90 outside the EEA), technical data after 6 months. Never used for training."
                ),
                (
                    "\u{E720}", "Your voice",
                    "Stays on this PC with the on-device model, or goes to ElevenLabs or Gradium if you choose them. The mic can hear people nearby."
                ),
                (
                    "\u{E7F8}", "Kept on this PC",
                    "Your keys, logs and memories (sent with each request). Words and screen are logged only with Record Tasks."
                        + (Updater.available ? " Update checks show GitHub your IP address." : "")
                ),
            ]
            return Node.column(
                20, .start,
                [
                    title("What Hover sends", "It sees and hears nothing until you accept."),
                    Node.column(
                        18, .start,
                        facts.map { icon, name, detail in
                            Node.row(
                                16, .start,
                                [rowIcon(icon), Node.column(3, .start, [.text(name, 14.5, .semibold), .text(detail, 13, .regular, \.soft)]).filling])
                        }
                    ).arrive(0.05),
                    allLocal.arrive(0.08),
                    Node.row(
                        16, .middle,
                        [
                            .checkbox("I accept the Terms of Use and have read the Privacy Policy", on: model.agrees) { model.agrees.toggle() }, .space,
                            .button("Terms", .link) { state.reading = .terms }, .button("Privacy Policy", .link) { state.reading = .privacy },
                        ]
                    ).arrive(0.12),
                ]
            ).pad(left: 48, top: 4, right: 48)
        }
        /// `LocalOnly`, before anything is chosen: a choice, not what happens by default.
        private var allLocal: Node {
            Node.row(
                12, .start,
                [
                    .icon("\u{EA18}", 15, \.accent),
                    Node.column(
                        3, .start,
                        [
                            .text("Prefer to send nothing?", 13, .semibold),
                            .text(
                                "Choose your own model server on this PC in step 3, and the on-device voice in step 4. Then only the websites and apps Hover uses for you go online.",
                                13),
                        ]
                    ).filling,
                ]
            ).pad(16, 11).panel()
        }
        private func permissions(settings: Bool) -> Node {
            let model = model
            let trailing: Node =
                model.granted(.microphone)
                ? .row(7, .middle, [.status(.granted, 16), .text("Allowed", 13, .medium)])
                : .button("Open Settings", .quiet) { model.allow(.microphone) }
            func always(_ glyph: String, _ name: String, _ detail: String) -> Node {
                Node.row(14, .middle, [rowIcon(glyph), words(name, detail), .text("Always on", 13, .medium, \.faint)]).pad(14, 0).frame(nil, 64).wide
            }
            return Node.column(
                22, .start,
                [
                    title(settings ? nil : "Let Hover see, hear and act", Self.asks),
                    list(
                        [
                            Node.row(14, .middle, [rowIcon("\u{E720}"), words("Microphone", "Hear you when you talk to it."), trailing]).pad(14, 0).frame(
                                nil, 64
                            ).wide,
                            always("\u{E7F4}", "Screen", "See your screen while it works, to know where to act."),
                            always("\u{E962}", "Mouse and keyboard", "Move the pointer, click and type for you. Your own clicks and keys interrupt it."),
                        ], inset: 62
                    ).arrive(0.08),
                    model.states[.microphone] == .denied
                        ? .text("In Settings, turn on “Microphone access”, then “Let desktop apps access your microphone”.", 13, .regular, \.soft) : nil,
                    settings ? updates.panel() : nil,
                ]
            ).pad(left: 48, top: settings ? 8 : 4, right: 48)
        }
        #if os(Linux)
            private static let asks = "Hover does nothing before you ask it to."
            private static let staysAsItIs = "Hover does not update itself on Linux yet: install the new version over this one."
        #else
            private static let asks = "Windows only asks about the microphone. Hover does nothing before you ask it to."
            private static let staysAsItIs = "This build comes from the source: it does not update itself."
        #endif
        private var updates: Node {
            let model = model
            let detail =
                !Updater.available
                ? Self.staysAsItIs
                : model.localOnly && model.updateReady == nil
                    ? "Off: nothing leaves this PC. Check for Updates… in the menu asks GitHub once."
                    : model.updateReady.map { "Hover \($0) is installed when you quit." } ?? "Hover checks GitHub daily and updates when you quit."
            return Node.row(
                14, .middle,
                [
                    rowIcon("\u{E896}"), words("Automatic updates", detail),
                    model.updateReady.map { v in .button("Restart for \(v)", .quiet) { model.onRestartToUpdate?() } },
                    .toggle(
                        "Automatic updates", on: model.checksForUpdates && !model.localOnly && Updater.available, enabled: Updater.available && !model.localOnly
                    ) {
                        model.setUpdateChecks(!model.checksForUpdates)
                    },
                ]
            ).pad(14, 0).frame(nil, 64).wide
        }

        // MARK: accounts

        private func vault(settings: Bool) -> Node {
            let model = model, state = state, item = Vault.hModels
            let advanced = state.advanced && !(settings && model.hasHoloKey)
            func back() {
                state.advanced = false
                model.replacing.remove(item.id)
                model.drafts[item.id] = nil
                if !model.hasHoloKey { model.checks[item.id] = nil }
            }
            let leave = Node.button(model.hasHoloKey ? "Back to account" : "Back to sign-in", .link, press: back)
            let account: [Node]
            if let server = model.ownServer {
                account = [
                    Node.row(
                        16, .middle,
                        [
                            Node.text("Hover runs on your own server, \(server.host ?? ""). Nothing goes to H.", 13).filling,
                            .button("Use H instead", .quiet) { model.leaveOwnServer() },
                        ]
                    ).pad(16, 16).panel()
                ]
            } else if model.hasHoloKey, !settings, !advanced {
                account = [
                    Node.column(14, .middle, [status(item), .button("Manage connection", .link) { state.advanced = true }]).pad(top: 24)
                ]
            } else if model.hasHoloKey || advanced {
                account = [card(item)] + (settings && model.hasHoloKey ? [] : [leave])
            } else if settings {
                account = [
                    Node.row(
                        16, .middle, [Node.column(5, .start, [.text("H account", 14, .semibold), signInDetail(side: .left)]).filling, signIn(wide: true)]
                    ).pad(16, 16).panel()
                ]
            } else {
                account = [Node.column(14, .middle, [signIn(wide: false), signInDetail(side: .center).frame(420)]).pad(top: 24)]
            }
            let choice = [serverChoice(compact: settings)] + (model.source == .own ? ownServer : account)
            guard settings else {
                let lead = "It reads your screen and decides each click. This choice decides where your data goes."
                return Node.column(16, .middle, [title("Where should the model run?", lead).wide.arrive(0)] + choice).pad(left: 48, top: 4, right: 48)
            }
            // Not under the form of the address, as on the Mac.
            let voices = model.source == .h || model.ownServer != nil
            let all = Node.column(
                12, .middle,
                choice + (voices ? [localVoice] : []) + (voices && !model.localOnly ? [Vault.elevenLabs, Vault.gradium].map(connection) : [])
            ).pad(left: 48, top: 8, right: 48, bottom: 24)
            return .scroll("vault", all)
        }

        /// H's servers, or a server of the user's own. Looking at a side changes nothing: only its button does.
        private func serverChoice(compact: Bool) -> Node {
            let model = model
            func card(_ source: SetupModel.Source, _ glyph: String, _ name: String, _ detail: String) -> Node {
                let selected = model.source == source, id = "server " + name
                let head = Node.row(
                    9, .middle,
                    [
                        .icon(glyph, 15, selected ? \.accent : \.soft), .text(name, 14, .semibold), .space,
                        model.sourceInUse == source ? .text("In use", 12, .medium, \.good) : nil,
                    ])
                let inner = Node.column(7, .start, [head, compact ? nil : .text(detail, 12.5, .regular, \.soft)]).pad(14, compact ? 9 : 12)
                return Size(inner.size).drawn { r, painter in
                    painter.fill(r, painter.p.panel, radius: 12)
                    painter.edge(r, selected ? painter.p.accent : painter.p.hairline, radius: 12, width: selected ? 1.5 : 1)
                    if painter.board.isRing(id) { painter.edge(r.insetBy(dx: -3, dy: -3), painter.p.accent, radius: 14, width: 2) }
                    inner.paint(r, painter)
                    painter.add(Spot(id: id, rect: r, kind: .button, label: name, isOn: selected) { model.select(source) })
                }.filling
            }
            return Node.row(
                12, .start,
                [
                    card(.h, "\u{E753}", "H’s servers", "Holo models, with your H account. Your words and screen images are sent to H."),
                    card(.own, "\u{E7F8}", "Your own server", "Any OpenAI-compatible server. If it is on this PC, nothing leaves it."),
                ])
        }
        /// The address of the user's server, then its model once it answers, with where their data goes in both cases.
        private var ownServer: [Node] {
            let form = model.ownServer.map(connected) ?? ownForm
            return [form.pad(16, 16).panel()] + ((model.ownServer ?? OwnServer.address(model.ownAddress)).map { [whereDataGoes(OwnServer.place($0))] } ?? [])
        }
        private var ownForm: Node {
            let model = model, connecting = model.ownState == .connecting
            let empty = model.ownAddress.trimmingCharacters(in: .whitespaces).isEmpty
            var note: Node?
            if case .failed(let text) = model.ownState {
                note = .text(localWords(text) + (model.hasHoloKey ? " Hover still uses H." : ""), 12.5, .regular, \.bad)
            } else if model.hasHoloKey {
                note = .text("Not connected yet: until then, Hover goes on using H.", 12.5, .regular, \.soft)
            }
            return Node.column(
                10, .start,
                [
                    .text("Run vLLM, llama.cpp, LM Studio, Ollama… with a model that reads images and calls tools.", 12.5, .regular, \.soft),
                    .row(
                        10, .middle,
                        [
                            .field(
                                "own address", model.ownAddress, hint: "http://127.0.0.1:8000/v1", label: "Address", enabled: !connecting && !model.signingIn,
                                font: H.mono(13), change: { model.ownAddress = $0 }, submit: { model.connectOwnServer() }),
                            Node.field(
                                "own key", model.ownKey, hint: "Key (optional)", label: "Key", secret: true, enabled: !connecting && !model.signingIn,
                                font: H.mono(13), change: { model.ownKey = $0 }, submit: { model.connectOwnServer() }
                            ).frame(150),
                            connecting ? .status(.waiting, 15) : nil,
                            connecting
                                ? .button("Cancel", .link, id: "cancel own", isCancel: true) { model.cancelOwnServer() }
                                : .button("Connect", .quiet, id: "connect own", enabled: !empty && !model.signingIn) { model.connectOwnServer() },
                        ]),
                    model.ownUnlisted
                        ? .field(
                            "own name", model.ownName, hint: "Name of the model", label: "Model", enabled: !connecting && !model.signingIn,
                            font: H.mono(13), change: { model.ownName = $0 }, submit: { model.connectOwnServer() }) : nil,
                    note,
                ])
        }
        private func connected(_ server: URL) -> Node {
            let model = model
            let models = NSMenu(
                model.ownModels.map { id in
                    let item = NSMenuItem(id) { model.chooseOwnModel(id) }
                    (item.isOn, item.isChoice) = (id == model.ownModel, true)
                    return item
                })
            return Node.column(
                10, .start,
                [
                    .row(
                        10, .middle,
                        [
                            .status(.granted, 16), Node.text(server.absoluteString, 13, .medium).filling,
                            .button("Disconnect", .link, id: "leave own") { model.leaveOwnServer() },
                        ]),
                    .row(
                        10, .middle,
                        [
                            .text("Model", 13, .regular, \.soft),
                            model.ownModels.count > 1
                                ? .button(model.ownModel, .quiet, id: "own model", icon: "\u{E70D}") { models.popUp() }
                                : Node.text(model.ownModel, 13, .medium).filling,
                        ]),
                ])
        }
        /// Said from the address alone, as it is typed. `LocalOnly` holds the first case: keep the two in step.
        private func whereDataGoes(_ place: OwnServer.Place) -> Node {
            let here = place == .thisMac, title: String, detail: String
            switch place {
            case .thisMac:
                title = "Nothing leaves this PC"
                detail =
                    "Your words, your voice and your screen stay here. Hover does not contact H, a voice service or GitHub. "
                    + "If your server stops, Hover tells you and sends nothing elsewhere.\n"
                    + "Websites and apps that Hover uses for you still go online, and your server must run the model itself, not pass requests on to a cloud."
            case .elsewhere(let host, let encrypted):
                title = "Your data goes to \(host)"
                detail =
                    "Your words, screen images and screen text are sent to that server, and never to H."
                    + (encrypted ? "" : " The connection is not encrypted (http): use it only on a network you trust.")
                    + " For nothing to leave this PC, run the server here and use an address that starts with http://127.0.0.1."
            }
            let words = Node.column(4, .start, [.text(title, 15, .semibold), .text(detail, 12.5, .regular, \.soft)]).filling
            return Node.row(12, .start, [.icon(here ? "\u{EA18}" : "\u{E8A7}", 20, here ? \.good : \.soft), words]).pad(14, 14).wide.over { r, painter in
                painter.fill(r, here ? painter.p.good.withAlphaComponent(0.12) : painter.p.panel, radius: 12)
                painter.edge(r, here ? painter.p.good : painter.p.hairline, radius: 12, width: here ? 1.5 : 1)
            }
        }
        private func signInDetail(side: NSTextAlignment) -> Node {
            if case .failed(let reason) = model.signIn { return .text(localWords(reason), 13, .regular, \.bad, side: side) }
            return .text("Sign in with Google in your browser. Hover creates a key for this PC and saves it there.", 12.5, .regular, \.soft, side: side)
        }
        private func signIn(wide: Bool) -> Node {
            let model = model, state = state
            if model.signingIn {
                return .column(
                    10, .middle,
                    [
                        .row(
                            8, .middle,
                            [.status(.waiting, 15), .text(model.signIn == .waiting ? "Waiting for your browser…" : "Connecting to H…", 13, .medium)]),
                        .button("Cancel", .link, isCancel: true) { model.cancelSignIn() },
                    ])
            }
            return .column(
                12, .middle,
                [
                    .button("Sign in with H", .primary, icon: "\u{E8A7}", width: wide ? 180 : nil, enabled: !model.elevenWaiting, isDefault: !wide) {
                        model.connect()
                    },
                    .button("Advanced", .link, id: "advanced h") {
                        model.cancelSignIn()
                        state.advanced = true
                        state.type?(Vault.hModels.id)
                    },
                ])
        }
        private var speech: Node {
            Node.column(
                22, .start,
                [
                    title(
                        "How should Hover hear you?",
                        model.localOnly
                            ? "Nothing leaves this PC, so cloud voices are off. Your voice is turned into text here."
                            : "Choose what turns your voice into text. You can change it later in Settings."),
                    Node.column(12, .start, [model.localOnly ? nil : connection(Vault.elevenLabs), localVoice]).arrive(0.08),
                ]
            ).pad(left: 48, top: 4, right: 48)
        }
        /// Parakeet: what it is, its download, and its removal in Settings.
        private var localVoice: Node {
            let model = model, state = state, megabytes = Int(ParakeetDownload.size / 1_000_000)
            var share: Double?
            let detail: Node
            switch model.localVoice {
            case .downloading(let done):
                share = done
                detail = .text("Downloading, \(Int(done * Double(megabytes))) of \(megabytes) MB. You can go on meanwhile.", 12.5, .regular, \.soft)
            case .preparing: detail = .text("Getting it ready for this PC. This takes a few seconds.", 12.5, .regular, \.soft)
            case .failed(let reason): detail = .text(localWords(reason), 12.5, .regular, \.bad)
            case .absent where model.localOnly:
                detail = .text(
                    "NVIDIA’s Parakeet hears ten European languages here. The download comes from Hugging Face, once; your audio never leaves this PC.", 12.5,
                    .regular, \.soft)
            case .absent, .ready:
                detail = .text(
                    "NVIDIA’s Parakeet hears English, French and eight more European languages here. Your audio never leaves this PC.", 12.5, .regular, \.soft)
            }
            let action: Node
            switch model.localVoice {
            case .absent, .failed:
                action = .button(
                    model.localVoice == .absent ? "Download \(megabytes) MB" : "Try again", model.mode == .onboarding ? .primary : .quiet, id: "voice"
                ) { model.downloadVoice() }
            case .downloading: action = .button("Cancel", .link, id: "stop voice") { model.cancelVoice() }
            case .preparing: action = .status(.waiting, 16)
            case .ready:
                let remove = Node.button("Remove", .link, id: "remove voice") {
                    state.ask("Remove the voice model?", "This frees \(megabytes) MB. You can download it again at any time.", yes: "Remove") {
                        model.removeVoice()
                    }
                }
                action = .row(14, .middle, [.row(7, .middle, [.status(.granted, 16), .text("Ready", 13, .medium)]), model.mode == .settings ? remove : nil])
            }
            let name = Node.row(8, .end, [.text("On this PC", 14, .semibold), .text("Free, no account", 12, .regular, \.faint)])
            return Node.row(16, .middle, [Node.column(5, .start, [name, detail, share.map { Node.progress($0).pad(top: 6) }]).filling, action]).pad(16, 16)
                .panel()
        }
        private func connection(_ item: Vault.Item) -> Node {
            let model = model, state = state, eleven = item == Vault.elevenLabs
            let hasKey = model.inVault[item.id] == true || model.elsewhere[item.id] == true
            if eleven && model.elevenConnected || hasKey || model.replacing.contains(item.id) { return card(item) }
            func manual() {
                model.checks[item.id] = nil
                model.replacing.insert(item.id)
                state.type?(item.id)
            }
            let note = model.mode == .settings ? "Optional" : eleven ? "Best quality" : nil
            var detail = Node.text(
                eleven
                    ? "Your voice is sent to ElevenLabs. Create a key there, then paste it here."
                    : "Gradium transcribes your audio in the cloud. Open Studio to create a key, then paste it here.", 12.5, .regular, \.soft)
            if case .refused(let text) = model.checks[item.id] { detail = .text(localWords(text), 12.5, .regular, \.bad) }
            let name = Node.row(8, .end, [.text(item.title, 14, .semibold), note.map { .text($0, 12, .regular, \.faint) }])
            let connect = Node.button("Connect \(item.title)", .quiet, icon: "\u{E8A7}", width: 180) {
                manual()
                if let link = item.link { NSWorkspace.shared.open(link) }
            }
            return Node.row(
                16, .middle,
                [
                    Node.column(5, .start, [name, detail]).filling,
                    .column(10, .middle, [connect, .button("Use API key", .link, id: "key " + item.id, press: manual)]),
                ]
            )
            .pad(16, 16).panel()
        }
        private func card(_ item: Vault.Item) -> Node {
            let model = model, state = state, signedIn = item == Vault.elevenLabs && model.elevenConnected
            let saved = signedIn || model.inVault[item.id] == true, editing = !saved && model.elsewhere[item.id] != true || model.replacing.contains(item.id)
            let head = Node.row(
                8, .end,
                [
                    .text(item.title, 14, .semibold),
                    item.required || model.mode == .settings ? .text(item.required ? "Required" : "Optional", 12, .regular, \.faint) : nil, .space,
                    signedIn ? nil : item.link.map { link in .button(item.linkTitle, .link, id: "link " + item.id) { NSWorkspace.shared.open(link) } },
                ])
            var rows: [Node?] = [head, editing || item.required ? .text(localWords(item.detail), 12.5, .regular, \.soft) : nil]
            if editing {
                let draft = model.drafts[item.id] ?? "", empty = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                rows.append(
                    .row(
                        10, .middle,
                        [
                            .field(
                                item.id, draft, hint: item.placeholder, label: "\(item.title) key", secret: true, enabled: !model.saving(item.id),
                                font: H.mono(13),
                                change: { model.drafts[item.id] = $0 }, submit: { model.save(item.id) }),
                            model.saving(item.id)
                                ? .status(.waiting, 15) : .button("Save", .quiet, id: "save " + item.id, enabled: !empty) { model.save(item.id) },
                            model.replacing.contains(item.id)
                                ? .button("Cancel", .link, id: "cancel " + item.id, isCancel: true) { model.cancelEdit(item.id) } : nil,
                        ]))
                if case .refused(let text) = model.checks[item.id] { rows.append(.text(localWords(text), 12, .regular, \.bad)) }
            } else {
                rows.append(
                    .row(
                        10, .middle,
                        [
                            status(item), .space,
                            .button("Check", .link, id: "check " + item.id, enabled: !model.checking.contains(item.id)) { model.check(item.id) },
                            signedIn
                                ? nil
                                : .button(saved ? "Replace" : "Save in Vault", .quiet, id: "replace " + item.id) {
                                    model.replacing.insert(item.id)
                                    state.type?(item.id)
                                },
                            !saved
                                ? nil
                                : .button(item.required ? "Disconnect" : "Remove", .link, id: "remove " + item.id) {
                                    guard item.required else { return model.remove(item.id) }
                                    state.ask(
                                        "Disconnect H on this PC?", "This removes your key from this PC. To revoke it on H Platform, use Manage keys.",
                                        yes: "Disconnect"
                                    ) { model.remove(item.id) }
                                },
                        ]))
            }
            if item == Vault.elevenLabs, !editing {
                rows.append(
                    .row(
                        10, .middle,
                        [
                            .toggle("Use ElevenLabs for speech recognition", on: model.useElevenLabs) { model.setElevenLabs(!model.useElevenLabs) },
                            .text("Use ElevenLabs for speech recognition", 13),
                        ]))
            }
            return Node.column(10, .start, rows).pad(16, 16).panel()
        }
        private func status(_ item: Vault.Item) -> Node {
            func line(_ mark: Node.Status, _ text: String, _ ink: KeyPath<SetupTheme.Palette, NSColor> = \.ink) -> Node {
                .row(7, .middle, [.status(mark, 14), .text(localWords(text), 13, .medium, ink)])
            }
            if model.checking.contains(item.id) { return line(.waiting, "Checking", \.soft) }
            switch model.checks[item.id] {
            case .ok(let text): return line(.granted, text)
            case .refused(let text), .unreachable(let text): return line(.denied, text, \.bad)
            case nil:
                return line(
                    .granted,
                    item == Vault.elevenLabs && model.elevenConnected
                        ? "Signed in with ElevenLabs" : model.inVault[item.id] == true ? "Saved on this PC" : "Found in your environment")
            }
        }

        // MARK: shortcuts

        private var ready: Node {
            Node.column(
                22, .start,
                [
                    title("You're set", "Say what you need, as you would to a person. Hover shows each step; your own clicks and keys interrupt it."),
                    keys.arrive(0.08),
                ]
            ).pad(left: 48, top: 4, right: 48)
        }
        private var shortcuts: Node {
            Node.column(22, .start, [title(nil, "They work from any app, while Hover is open."), keys]).pad(left: 48, top: 8, right: 48)
        }
        private var keys: Node {
            list(
                HotKeys.shown.map { names, does in
                    Node.row(4, .middle, [.text(does, 13.5), .space] + names.map(Node.key)).pad(16, 0).frame(nil, 48).wide
                })
        }

        // MARK: the menu

        /// Everything in the menu of the icon, so that both always hold the same lines.
        private var menu: Node {
            let groups = model.menu.split(whereSeparator: \.isSeparator).map { $0.filter { $0.title != "Settings…" && $0.title != "Quit Hover" } }.filter {
                !$0.isEmpty
            }
            let all = Node.column(
                22, .start,
                [title(nil, "Everything in Hover’s menu: right-click the orb, or its icon next to the clock.")] + groups.map { list($0.map(line)) })
            return .scroll("menu", all.pad(left: 48, top: 8, right: 48, bottom: 32))
        }
        private func line(_ item: NSMenuItem) -> Node {
            let action: Node
            if let submenu = item.submenu {
                action = .button(submenu.items.first { $0.isChoice && $0.isOn }?.title ?? "Show", .quiet, id: "menu " + item.title, icon: "\u{E70D}") {
                    submenu.popUp()
                }
            } else if item.isSwitch {
                action = .toggle(item.title, on: item.isOn) { item.run?() }
            } else {
                action = .button(item.title.hasSuffix("…") || item.title == "Type a Request" ? "Open" : "Run", .quiet, id: "menu " + item.title) { item.run?() }
            }
            return Node.row(14, .middle, [Node.text(item.title, 13.5).filling, action]).pad(16, 0).frame(nil, 48).wide
        }
    }

    /// What the pages keep that the model does not hold.
    @MainActor final class SetupState {
        var reading: Terms.Document? { didSet { changed() } }
        var advanced = false { didSet { changed() } }
        fileprivate(set) var question: Question? { didSet { changed() } }
        /// Where the welcome page's cursor rests, and the button it visits.
        fileprivate var home = CGRect.zero, start = CGRect.zero
        /// The octopus of the welcome page, once its images are read.
        fileprivate private(set) var greeter: Greeter?
        private var greeting = false
        fileprivate func greet() {
            guard !greeting else { return }
            greeting = true
            Task {
                let read = Greeter()
                await read.read()
                greeter = read
                changed()
            }
        }
        var changed: () -> Void = {}
        /// Gives the keyboard to a field.
        var type: ((String) -> Void)?

        struct Question { let page: Node }
        /// Over the page, until the user answers.
        func ask(_ title: String, _ text: String, yes: String, _ then: @escaping () -> Void) {
            let card = Node.column(
                14, .start,
                [
                    .text(title, 18, .semibold), .text(text, 13.5, .regular, \.soft),
                    Node.row(
                        16, .middle,
                        [
                            .space, .button("Cancel", .link, isCancel: true) { [weak self] in self?.question = nil },
                            .button(yes, .quiet) { [weak self] in
                                self?.question = nil; then()
                            },
                        ]
                    ).pad(top: 6),
                ]
            ).pad(24, 22).panel(14)
            question = Question(page: card.frame(420).frame(SetupPages.size.width, SetupPages.size.height))
        }
    }

    extension Painter {
        /// The last grid drawn, for the frames in which only the cursor moves.
        private static var grid: (size: CGSize, dots: CGPath)?
        /// A faint grid that fades towards the edges.
        func dots(_ r: CGRect) {
            c.group(fadingFrom: CGPoint(x: r.midX, y: r.midY), inner: 40, outer: 360) {
                if Self.grid?.size != r.size {
                    let dots = CGMutablePath(), gap: CGFloat = 18
                    for y in stride(from: gap / 2, to: r.height, by: gap) {
                        for x in stride(from: gap / 2, to: r.width, by: gap) { dots.addEllipse(in: CGRect(x: x, y: y, width: 1.6, height: 1.6)) }
                    }
                    Self.grid = (r.size, dots)
                }
                c.saveGState()
                defer { c.restoreGState() }
                c.translateBy(x: r.minX, y: r.minY)
                c.setFillColor(p.faint.withAlphaComponent(0.35).cgColor)
                if let dots = Self.grid?.dots { c.addPath(dots); c.fillPath() }
            }
        }
        /// Eight short strokes thrown out from a click, fading as they go.
        private func spark(_ f: CursorLoop.Frame) {
            guard f.spark > 0, f.spark < 1 else { return }
            let e = houseEase(f.spark), path = NSBezierPath()
            for i in 0..<8 {
                let a = Double(i) / 8 * 2 * .pi, r0 = 8 + 14 * e, r1 = r0 + 7 * (1 - e)
                path.move(to: CGPoint(x: f.press.x + cos(a) * r0, y: f.press.y + sin(a) * r0))
                path.line(to: CGPoint(x: f.press.x + cos(a) * r1, y: f.press.y + sin(a) * r1))
            }
            path.lineWidth = 1.6
            path.lineCapStyle = .round
            p.accent.withAlphaComponent(1 - e).setStroke()
            path.stroke()
        }
        /// The glass look, as `Welcomer` on a Mac: the octopus watches its arrow of glass go to the button and back.
        func welcomer(_ greeter: Greeter, from home: CGRect, to start: CGRect) {
            let arrow: CGFloat = 52, tip = CGPoint(x: 0.18, y: 0.16)
            // The arrow floats beside the head.
            let rest = CGRect(x: home.maxX - 6, y: home.minY + 14, width: CursorLoop.logo, height: CursorLoop.logo)
            let now = Motion.still ? 0 : age, f = CursorLoop(home: rest, target: start).frame(at: now.truncatingRemainder(dividingBy: CursorLoop.period))
            let unit = Double(home.width / 3.42), gaze = SIMD2(Double(f.tip.x + 8 - home.midX) / unit, Double(home.midY - f.tip.y - 8) / unit)
            spark(f)
            if let body = greeter.image(at: now, gaze: gaze) { picture(body, in: home) }
            if let image = greeter.arrow(at: now) {
                let size = 0.72 + 0.28 * (f.size - CursorLoop.pointer) / (CursorLoop.logo - CursorLoop.pointer)
                c.saveGState()
                c.concatenate(CGAffineTransform(translationX: f.tip.x, y: f.tip.y).scaledBy(x: size, y: size).rotated(by: f.tilt * .pi / 180))
                picture(image, in: CGRect(x: -arrow * tip.x, y: -arrow * tip.y, width: arrow, height: arrow))
                c.restoreGState()
            }
            if !Motion.still { board.window?.keepsMoving() }
        }
        /// Upright here, where y goes down.
        private func picture(_ image: CGImage, in r: CGRect) {
            c.saveGState()
            c.translateBy(x: r.minX, y: r.maxY); c.scaleBy(x: 1, y: -1)
            c.draw(image, in: CGRect(origin: .zero, size: r.size))
            c.restoreGState()
        }
        /// Hover's cursor, alive: it rests as the logo, then visits the button. It never clicks for real.
        func cursor(from home: CGRect, to start: CGRect) {
            let loop = CursorLoop(home: home, target: start), t = Motion.still ? 0 : age.truncatingRemainder(dividingBy: CursorLoop.period),
                f = loop.frame(at: t)
            spark(f)
            c.saveGState()
            c.concatenate(
                CGAffineTransform(translationX: f.tip.x, y: f.tip.y).scaledBy(x: f.size / CursorLoop.logo, y: f.size / CursorLoop.logo).rotated(
                    by: f.tilt * .pi / 180))
            Mark.draw(
                in: CGRect(x: -CursorLoop.logo * CursorLoop.tip.x, y: -CursorLoop.logo * CursorLoop.tip.y, width: CursorLoop.logo, height: CursorLoop.logo), p,
                edge: p.ground)
            c.restoreGState()
            if !Motion.still { board.window?.keepsMoving() }
        }
    }

    // MARK: the terms

    /// The Terms of Use or the Privacy Policy, over the window. The link from one to the other changes the page.
    @MainActor struct LegalPage {
        let document: Terms.Document, state: SetupState

        var node: Node {
            let blocks =
                document.text().map(LegalText.blocks) ?? [
                    .paragraph("This copy of Hover is missing this document. Install Hover again, or ask for it at privacy@hcompany.ai.")
                ]
            let state = state
            return .column(
                0, .start,
                [
                    .scroll(document.rawValue, Node.column(10, .start, blocks.map(row)).pad(48, 28)), .line,
                    Node.row(0, .middle, [.space, .button("Done", .primary, isDefault: true, isCancel: true) { state.reading = nil }]).pad(24, 0).frame(
                        SetupPages.size.width, 60),
                ])
        }
        private func row(_ block: LegalText.Block) -> Node {
            switch block {
            case .title(let text, let level): return Node.text(text, level == 1 ? 20 : level == 2 ? 15 : 13, .semibold).pad(top: level == 1 ? 0 : 8)
            case .paragraph(let text): return words(text)
            case .item(let text, let marker):
                return .row(8, .start, [Node.text(marker, 12.5, .regular, \.faint).frame(18, nil, side: .end), words(text).filling])
            case .table(let rows):
                let lines = rows.enumerated().flatMap { i, cells -> [Node] in
                    let row = Node.row(16, .start, cells.map { words(i == 0 ? "**\($0)**" : $0).filling })
                    return i == 0 ? [row] : [.line, row]
                }
                return Node.column(8, .start, lines).pad(14, 14).panel()
            }
        }
        private func words(_ markdown: String) -> Node {
            let runs = Self.runs(markdown), state = state
            func text(_ p: SetupTheme.Palette) -> NSAttributedString {
                let all = NSMutableAttributedString(string: "")
                for run in runs {
                    let part = NSMutableAttributedString(
                        attributedString: styled(run.text, H.sans(12.5, run.bold ? 600 : 400), run.link == nil ? p.soft : p.accent))
                    all.append(part)
                }
                return all
            }
            let plain = Node.words(text)
            return Size(plain.size).drawn { r, painter in
                plain.paint(r, painter)
                var at = 0
                for run in runs {
                    let range = NSRange(location: at, length: run.text.utf16.count)
                    at += range.length
                    guard let link = run.link, let url = URL(string: link) else { continue }
                    for (i, box) in text(painter.p).boxes(of: range, width: r.width).enumerated() {
                        painter.add(
                            Spot(
                                id: "\(document) \(link) \(r.minX) \(range.location) \(i)", rect: box.offsetBy(dx: r.minX, dy: r.minY), kind: .link,
                                label: run.text
                            ) {
                                if let other = Terms.Document(link: url) {
                                    state.reading = other
                                } else if ["https", "mailto"].contains(url.scheme) {
                                    NSWorkspace.shared.open(url)
                                }
                            })
                    }
                }
            }
        }

        struct Run { var text: String, bold = false, link: String? = nil }
        /// Bold words and links; the documents hold nothing else inside a line.
        static func runs(_ markdown: String) -> [Run] {
            var out: [Run] = [], rest = Substring(markdown), bold = false, plain = ""
            func flush() { if !plain.isEmpty { out.append(Run(text: plain, bold: bold)); plain = "" } }
            while let c = rest.first {
                if rest.hasPrefix("**") {
                    flush()
                    bold.toggle()
                    rest = rest.dropFirst(2)
                } else if c == "[", let middle = rest.range(of: "]("), let end = rest[middle.upperBound...].firstIndex(of: ")") {
                    flush()
                    out.append(
                        Run(text: String(rest[rest.index(after: rest.startIndex)..<middle.lowerBound]), bold: bold, link: String(rest[middle.upperBound..<end]))
                    )
                    rest = rest[rest.index(after: end)...]
                } else {
                    plain.append(c)
                    rest = rest.dropFirst()
                }
            }
            flush()
            return out
        }
    }
#endif
