import AppKit
import DiveKit
import SwiftUI

/// The setup window: a first-launch walk-through (welcome, terms, permissions, vault, speech, ready), and the same
/// pages as tabs in Settings (⌘,).
struct SetupRoot: View {
    @ObservedObject var model: SetupModel
    @Environment(\.palette) private var p

    /// The window is exactly this size. The view says so itself: a hosting window otherwise takes the
    /// content's minimum height at its narrowest width (every text wrapped a word a line) as its floor.
    static let size = CGSize(width: 720, height: 560)

    var body: some View {
        VStack(spacing: 0) {
            header.frame(height: 64)
            Group {
                if model.mode == .settings {
                    switch model.tab {
                    case .permissions: PermissionsPage(model: model, compact: true)
                    case .vault: VaultPage(model: model, compact: true).padding(.vertical, 8)
                    case .shortcuts: ShortcutsPage()
                    case .advanced: MenuPage(model: model)
                    }
                } else {
                    switch model.page {
                    case .welcome: WelcomePage(start: { model.next() })
                    case .terms: TermsPage(model: model)
                    case .permissions: PermissionsPage(model: model, compact: false)
                    case .vault: VaultPage(model: model, compact: false)
                    case .speech: SpeechPage(model: model)
                    case .ready: ReadyPage()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .transition(.opacity)
            if model.mode == .onboarding && model.page != .welcome { footer.frame(height: 72) }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(p.ground)
    }

    @ViewBuilder private var header: some View {
        if model.mode == .settings {
            HStack(spacing: 26) {
                ForEach(SetupModel.Tab.allCases, id: \.self) { tab in
                    TabWord(title: tab.rawValue, current: model.tab == tab) { model.tab = tab }
                }
            }
            .padding(.top, 22)
        } else if model.page != .welcome {
            HStack(spacing: 22) {
                Step(number: 1, title: "Privacy", state: stepState(.terms))
                Step(number: 2, title: "Permissions", state: stepState(.permissions))
                Step(number: 3, title: "Model", state: stepState(.vault))
                Step(number: 4, title: "Voice", state: stepState(.speech))
                Step(number: 5, title: "Ready", state: stepState(.ready))
            }
            .padding(.top, 24)
        } else {
            Color.clear
        }
    }

    private func stepState(_ page: SetupModel.Page) -> Step.State {
        page == model.page ? .current : (page.rawValue < model.page.rawValue ? .done : .ahead)
    }

    private var footer: some View {
        HStack {
            if model.page != .welcome {
                Button("Back") { model.back() }.buttonStyle(LinkButton())
            }
            Spacer()
            switch model.page {
            case .welcome:
                Button("Get started") { model.next() }.buttonStyle(PrimaryButton()).keyboardShortcut(.defaultAction)
            case .terms:
                Button("Continue") { model.acceptTerms() }.buttonStyle(PrimaryButton()).keyboardShortcut(.defaultAction)
                    .disabled(!model.agrees)
            case .permissions:
                if !model.permissionsReady {
                    Button("Later") { model.next() }.buttonStyle(LinkButton()).padding(.trailing, 14)
                }
                Button("Continue") { model.next() }.buttonStyle(PrimaryButton()).keyboardShortcut(.defaultAction)
                    .disabled(!model.permissionsReady)
            case .vault:
                if model.hasModel {
                    Button("Continue") { model.next() }.buttonStyle(PrimaryButton()).keyboardShortcut(.defaultAction)
                } else if !model.signingIn && model.sourceInUse == nil {
                    Button("Later") { model.next() }.buttonStyle(LinkButton())
                }
            case .speech:
                if model.hasVoice {
                    Button("Continue") { model.next() }.buttonStyle(PrimaryButton()).keyboardShortcut(.defaultAction)
                } else if !model.elevenWaiting && !model.saving(Vault.elevenLabs.id) {
                    Button("Later") { model.next() }.buttonStyle(LinkButton())
                }
            case .ready:
                Button(model.startsTalking ? "Start talking" : "Open Hover") { model.finish() }.buttonStyle(PrimaryButton()).keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 32)
    }
}

/// A step of the walk-through: number in a ring (a check once done), its name.
struct Step: View {
    enum State { case done, current, ahead }
    @Environment(\.palette) private var p
    let number: Int
    let title: String
    let state: State
    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                if state == .done {
                    StatusMark(kind: .granted, size: 18)
                } else {
                    Circle().strokeBorder(state == .current ? p.accent : p.hairline, lineWidth: 1.5)
                    Text("\(number)").font(SetupTheme.sans(10.5, .semibold)).foregroundStyle(state == .current ? p.accent : p.faint)
                }
            }
            .frame(width: 18, height: 18)
            Text(title).font(SetupTheme.sans(13, state == .current ? .semibold : .medium))
                .foregroundStyle(state == .ahead ? p.faint : p.ink)
        }
    }
}

/// A tab as a plain word, the current one with a still 2 pt bar under it.
struct TabWord: View {
    @Environment(\.palette) private var p
    let title: String
    let current: Bool
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Text(title).font(SetupTheme.sans(13.5, current ? .semibold : .medium))
                    .foregroundStyle(current ? p.ink : p.soft)
                Rectangle().fill(current ? p.accent : (hover ? p.hairline : .clear)).frame(height: current ? 2 : 1)
            }
            .fixedSize()
        }
        .buttonStyle(.plain)
        .clickCursor()
        .onHover { hover = $0 }
    }
}

// MARK: pages

struct PageTitle: View {
    @Environment(\.palette) private var p
    let title: String?
    let lead: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title { Text(title).font(SetupTheme.sans(24, .semibold)).foregroundStyle(p.ink) }
            Text(lead).font(SetupTheme.sans(14)).foregroundStyle(p.soft).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct WelcomeAnchors: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] { [:] }
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

struct WelcomePage: View {
    @Environment(\.palette) private var p
    let start: () -> Void
    /// Snapshots freeze the agent's pointer at a moment of its loop.
    nonisolated(unsafe) static var cursorTime: Double?
    private let glass = Preferences.glassLook
    var body: some View {
        VStack(spacing: 16) {
            Spacer(minLength: glass ? 0 : 40)
            // The logo's place: the living cursor rests here between its visits to the button.
            Color.clear.frame(width: glass ? 132 : 56, height: glass ? 132 : 56)
                .anchorPreference(key: WelcomeAnchors.self, value: .bounds) { ["home": $0] }
            Text("Hover").font(SetupTheme.sans(34, .semibold)).foregroundStyle(p.ink).arrive(0.05)
            Text("Talk to your Mac. It listens, looks at your screen\nand does the clicking while you watch.")
                .font(SetupTheme.sans(15)).foregroundStyle(p.soft).multilineTextAlignment(.center).lineSpacing(3)
                .arrive(0.1)
            Button("Get started", action: start)
                .buttonStyle(PrimaryButton()).keyboardShortcut(.defaultAction)
                .anchorPreference(key: WelcomeAnchors.self, value: .bounds) { ["button": $0] }
                .padding(.top, 14)
                .arrive(0.15)
            Text("A few minutes: three permissions, a model and your voice.")
                .font(SetupTheme.sans(12.5)).foregroundStyle(p.faint).padding(.top, 18).arrive(0.2)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DotGrid())
        .overlayPreferenceValue(WelcomeAnchors.self) { anchors in
            GeometryReader { geo in
                if let home = anchors["home"], let button = anchors["button"] {
                    if glass {
                        Welcomer(home: geo[home], target: geo[button], fixedTime: Self.cursorTime).arrive(0)
                    } else {
                        AgentCursor(home: geo[home], target: geo[button], fixedTime: Self.cursorTime).arrive(0)
                    }
                }
            }
        }
    }
}

/// What leaves the Mac, then the user's agreement. The sentences describe what the code does and sum up the Privacy Policy:
/// keep them in step with both, and change `Terms.version` when they change.
struct TermsPage: View {
    @ObservedObject var model: SetupModel
    @State private var reading: Terms.Document?
    @Environment(\.palette) private var p
    private let facts = [
        (
            "rectangle.dashed.badge.record", "Screen and requests",
            "Your words, screen images and screen text go to H’s servers, or to your own server on another machine. H deletes images once processed, the rest after 30 days (90 outside the EEA), and does not train on your data."
        ),
        (
            "mic", "Voice",
            "ElevenLabs or Gradium: audio goes to them, under their privacy policy. On-device model: audio stays on your Mac. The mic can hear people nearby."
        ),
        (
            "laptopcomputer", "On your Mac",
            "Keys and logs stay here, and logs never include your words or screenshots. GitHub is asked for updates at launch and daily: it sees your IP. You can turn this off in Settings."
        ),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            PageTitle(title: "What Hover does with your data", lead: "Hover doesn’t look at your screen or listen before you accept.")
                .arrive(0)
            allLocal.arrive(0.05)
            Text("Otherwise, here is what is sent").font(SetupTheme.sans(13, .semibold)).foregroundStyle(p.soft)
                .padding(.bottom, -5).arrive(0.08)
            VStack(spacing: 0) {
                ForEach(Array(facts.enumerated()), id: \.offset) { i, fact in
                    if i > 0 { Rectangle().fill(p.hairline).frame(height: 1).padding(.leading, 62) }
                    HStack(spacing: 14) {
                        RowIcon(symbol: fact.0)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(fact.1).font(SetupTheme.sans(13, .semibold)).foregroundStyle(p.ink)
                            Text(fact.2).font(SetupTheme.sans(12)).foregroundStyle(p.soft).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 7)
                }
            }
            .panel()
            .arrive(0.08)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 16) {
                    Toggle("I accept the Terms of Use and have read the Privacy Policy", isOn: $model.agrees)
                    Spacer(minLength: 0)
                    Button("Terms") { reading = .terms }
                    Button("Privacy Policy") { reading = .privacy }
                }
                .buttonStyle(LinkButton())
            }
            .toggleStyle(CheckBox())
            .padding(.horizontal, 14)
            .arrive(0.12)
        }
        .padding(.horizontal, 48).padding(.top, 4)
        .sheet(item: $reading) { document in Themed { LegalPage(document) } }
    }

    /// `LocalOnly`, before anything is chosen.
    private var allLocal: some View {
        HStack(spacing: 18) {
            VStack(spacing: -2) {
                Text("0").font(SetupTheme.sans(46, .semibold))
                Text("data sent").font(SetupTheme.sans(12, .semibold))
            }
            .foregroundStyle(p.onAccent)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Image(systemName: "lock.shield.fill").font(.system(size: 15))
                    Text("Run both models on this Mac, and nothing leaves it").font(SetupTheme.sans(15.5, .semibold))
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text("**Vision (VLM)**: your own model server, on this Mac. Choose it in step 3.")
                    Text("**Speech (STT)**: the on-device model. Choose it in step 4, or only type.")
                    Text("Only the websites and apps Hover uses for you go online.")
                }
                .font(SetupTheme.sans(12.5)).opacity(0.9)
            }
            .foregroundStyle(p.onAccent)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(p.accent))
        .accessibilityElement(children: .combine)
    }
}

struct PermissionsPage: View {
    @ObservedObject var model: SetupModel
    let compact: Bool
    @Environment(\.palette) private var p
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            PageTitle(
                title: compact ? nil : "Let Hover see, hear and act",
                lead: "macOS asks you to allow each one. Granting them sends nothing anywhere."
            )
            .arrive(0)
            VStack(spacing: 0) {
                ForEach(Array(PermissionKind.allCases.enumerated()), id: \.element) { i, kind in
                    if i > 0 { Rectangle().fill(p.hairline).frame(height: 1).padding(.leading, 62) }
                    PermissionRow(model: model, kind: kind)
                }
            }
            .panel()
            .arrive(0.08)
            if model.asked.contains(.screen) && !model.granted(.screen) {
                HStack(spacing: 12) {
                    Text("Once it is on, choose Quit & Reopen when macOS asks. If it does not ask, reopen Hover here.")
                        .font(SetupTheme.sans(13)).foregroundStyle(p.soft)
                    Spacer()
                    Button("Reopen Hover") { model.relaunch() }.buttonStyle(QuietButton())
                }
                .transition(.opacity)
            }
            if model.granted(.screen) && Self.asksToBypassPicker {
                Text("If macOS asks whether Hover may access your screen and audio directly, click Allow.")
                    .font(SetupTheme.sans(13)).foregroundStyle(p.soft)
                    .transition(.opacity)
            }
            if compact { UpdateRow(model: model).panel() }
        }
        .padding(.horizontal, 48).padding(.top, compact ? 8 : 4)
        .onAppear { model.startPolling() }
    }

    /// macOS 15 and later ask again before a capture ("bypass the system private window picker"); macOS 14 does not.
    static let asksToBypassPicker = ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion: 15, minorVersion: 0, patchVersion: 0))
}

struct RowIcon: View {
    let symbol: String
    @Environment(\.palette) private var p
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous).fill(p.raised)
            RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(p.hairline, lineWidth: 1)
            Image(systemName: symbol).font(.system(size: 15, weight: .regular)).foregroundStyle(p.ink)
        }
        .frame(width: 34, height: 34)
    }
}

struct PermissionRow: View {
    @ObservedObject var model: SetupModel
    let kind: PermissionKind
    @Environment(\.palette) private var p
    var body: some View {
        HStack(spacing: 14) {
            RowIcon(symbol: kind.symbol)
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.title).font(SetupTheme.sans(14, .semibold)).foregroundStyle(p.ink)
                Text(kind.why).font(SetupTheme.sans(12.5)).foregroundStyle(p.soft)
            }
            Spacer()
            trailing
        }
        .padding(.horizontal, 14).frame(height: 64)
    }

    @ViewBuilder private var trailing: some View {
        if model.granted(kind) {
            HStack(spacing: 7) {
                StatusMark(kind: .granted, size: 16)
                Text("Allowed").font(SetupTheme.sans(13, .medium)).foregroundStyle(p.ink)
            }
        } else if model.states[kind] == .denied {
            Button("Open Settings") { NSWorkspace.shared.open(kind.settingsURL) }.buttonStyle(QuietButton())
        } else if model.asked.contains(kind) {
            HStack(spacing: 10) {
                StatusMark(kind: .waiting, size: 16)
                Button("Show me") { model.allow(kind) }.buttonStyle(QuietButton())
            }
        } else {
            Button("Allow") { model.allow(kind) }.buttonStyle(QuietButton())
        }
    }
}

/// In Settings: the switch of the automatic updates, and a button to restart when one is ready.
struct UpdateRow: View {
    @ObservedObject var model: SetupModel
    @Environment(\.palette) private var p
    private var explanation: String {
        guard Updater.available else { return "This build comes from the source: it does not update itself." }
        if model.localOnly && model.updateReady == nil { return "Off: nothing leaves this Mac. Check for Updates… in the menu asks GitHub once." }
        return model.updateReady.map { "Hover \($0) is installed when you quit." } ?? "Hover checks GitHub daily and updates when you quit."
    }
    var body: some View {
        HStack(spacing: 14) {
            RowIcon(symbol: "arrow.down.circle")
            VStack(alignment: .leading, spacing: 2) {
                Text("Automatic updates").font(SetupTheme.sans(14, .semibold)).foregroundStyle(p.ink)
                Text(explanation).font(SetupTheme.sans(12.5)).foregroundStyle(p.soft)
            }
            Spacer()
            if let version = model.updateReady {
                Button("Restart for \(version)") { model.onRestartToUpdate?() }.buttonStyle(QuietButton()).fixedSize()
                    .help("Install Hover \(version) and open it")
            }
            Toggle("Automatic updates", isOn: Binding(get: { model.checksForUpdates && !model.localOnly }, set: { model.setUpdateChecks($0) }))
                .labelsHidden().toggleStyle(.switch).controlSize(.small).tint(p.accent).disabled(!Updater.available || model.localOnly)
        }
        .padding(.horizontal, 14).frame(height: 64)
    }
}

struct VaultPage: View {
    @ObservedObject var model: SetupModel
    let compact: Bool
    @Environment(\.palette) private var p
    @State private var advanced = false

    var body: some View {
        Group {
            if compact {
                // Everything rarely fits at once with a server on another machine and cloud voices connected.
                ViewThatFits(in: .vertical) {
                    content
                    ScrollView { content.padding(.bottom, 16) }.scrollIndicators(.never)
                }
            } else {
                content
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.top, compact ? 0 : 4)
        .onChange(of: model.hasHoloKey) { _, _ in advanced = false }
        .onAppear { model.listOwnModels() }
        .onDisappear { model.leaveVault() }
    }

    private var content: some View {
        VStack(spacing: compact ? 12 : 16) {
            if !compact {
                PageTitle(title: "Where should the model run?", lead: "It reads your screen and decides each click. This choice decides where your data goes.")
                    .arrive(0)
            }
            ServerChoice(model: model, compact: compact)
            if model.source == .own { OwnServerPanel(model: model) } else { hAccount }
            // Not under the form: the page would scroll, and the field lose the keyboard, as the address is typed.
            if compact, model.source == .h || model.ownServer != nil {
                LocalVoiceCard(model: model)
                if !model.localOnly {
                    ForEach(Vault.items.filter { !$0.required }) { item in
                        SpeechConnectionCard(model: model, item: item)
                    }
                }
            }
        }
        .padding(.horizontal, 48)
    }

    @ViewBuilder private var hAccount: some View {
        Group {
            if let server = model.ownServer {
                HStack(spacing: 16) {
                    Text("Hover runs on your own server, \(server.host ?? ""). Nothing goes to H.")
                        .font(SetupTheme.sans(13)).foregroundStyle(p.ink).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Use H instead") {
                        model.leaveOwnServer()
                    }.buttonStyle(QuietButton()).help("Your requests and screen images will go to H’s servers")
                }
                .padding(16).panel()
            } else if model.hasHoloKey && !compact && !advanced {
                VStack(spacing: 14) {
                    VaultStatus(model: model, item: Vault.hModels)
                    Button("Manage connection") { advanced = true }.buttonStyle(LinkButton())
                }
                .padding(.top, 24)
            } else if model.hasHoloKey || advanced {
                VaultCard(model: model, item: Vault.hModels)
                if advanced {
                    Button(model.hasHoloKey ? "Back to account" : "Back to sign-in") {
                        advanced = false
                        model.replacing.remove(Vault.hModels.id)
                        model.drafts["HOLO_API_KEY"] = nil
                        if !model.hasHoloKey { model.checks["HOLO_API_KEY"] = nil }
                    }.buttonStyle(LinkButton())
                }
            } else if compact {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("H account").font(SetupTheme.sans(14, .semibold)).foregroundStyle(p.ink)
                        loginDetail
                    }
                    Spacer()
                    loginActions.disabled(model.elevenWaiting)
                }
                .padding(16).panel()
            } else {
                VStack(spacing: 14) {
                    loginActions
                    loginDetail.multilineTextAlignment(.center).frame(maxWidth: 420)
                }
                .padding(.top, 24)
            }
        }
    }

    @ViewBuilder private var loginDetail: some View {
        if case .failed(let reason) = model.signIn {
            Text(reason).foregroundStyle(p.bad).font(SetupTheme.sans(13)).fixedSize(horizontal: false, vertical: true)
        } else {
            Text("Sign in with Google in your browser. Hover creates a key for this Mac and saves it there.")
                .font(SetupTheme.sans(12.5)).foregroundStyle(p.soft).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var loginActions: some View {
        if model.signingIn {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    StatusMark(kind: .waiting, size: 15)
                    Text(model.signIn == .waiting ? "Waiting for your browser…" : "Connecting to H…")
                        .font(SetupTheme.sans(13, .medium)).foregroundStyle(p.ink)
                }
                Button("Cancel") { model.cancelSignIn() }.buttonStyle(LinkButton()).keyboardShortcut(.cancelAction)
            }
        } else {
            VStack(spacing: 12) {
                Button(action: model.connect) {
                    HStack(spacing: 8) {
                        Text("Sign in with H")
                        Image(systemName: "arrow.up.right").font(.system(size: 12, weight: .semibold))
                    }
                    .frame(width: compact ? 144 : nil)
                }.buttonStyle(PrimaryButton()).keyboardShortcut(compact ? nil : .defaultAction)
                Button("Advanced") {
                    model.cancelSignIn()
                    advanced = true
                }.buttonStyle(LinkButton()).help("Use an H API key")
            }
        }
    }
}

/// Setup's voice step: a model on this Mac, or ElevenLabs with the user's own account or key.
struct SpeechPage: View {
    @ObservedObject var model: SetupModel

    var body: some View {
        VStack(spacing: 22) {
            PageTitle(
                title: "How should Hover hear you?",
                lead: model.localOnly
                    ? "Nothing leaves this Mac, so cloud voices are off. Your voice is turned into text here."
                    : "Choose what turns your voice into text. You can change it later in Settings."
            )
            .arrive(0)
            VStack(spacing: 12) {
                if !model.localOnly { SpeechConnectionCard(model: model, item: Vault.elevenLabs) }
                LocalVoiceCard(model: model)
            }
            .arrive(0.08)
        }
        .padding(.horizontal, 48).padding(.top, 4)
        .onDisappear { model.leaveVault() }
    }
}

/// Parakeet: what it is, its download, and its removal in Settings.
private struct LocalVoiceCard: View {
    @ObservedObject var model: SetupModel
    @Environment(\.palette) private var p
    @State private var confirmRemoval = false
    private var megabytes: Int { Int(ParakeetDownload.size / 1_000_000) }

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("On this Mac").font(SetupTheme.sans(14, .semibold)).foregroundStyle(p.ink)
                    Text("Free, no account").font(SetupTheme.sans(12)).foregroundStyle(p.faint)
                }
                detail.font(SetupTheme.sans(12.5)).foregroundStyle(p.soft).fixedSize(horizontal: false, vertical: true)
                if case .downloading(let share) = model.localVoice {
                    Capsule().fill(p.hairline).frame(height: 4)
                        .overlay(alignment: .leading) {
                            GeometryReader { geo in Capsule().fill(p.accent).frame(width: max(4, geo.size.width * share)) }
                        }
                        .padding(.top, 6)
                        .accessibilityElement().accessibilityLabel("Voice model download").accessibilityValue("\(Int(share * 100)) percent")
                }
            }
            Spacer()
            action
        }
        .padding(16).panel()
    }

    @ViewBuilder private var detail: some View {
        switch model.localVoice {
        case .downloading(let share):
            Text("Downloading, \(Int(share * Double(megabytes))) of \(megabytes) MB. You can go on meanwhile.")
        case .preparing: Text("Getting it ready for this Mac. This takes up to a minute, once.")
        case .failed(let reason): Text(reason).foregroundStyle(p.bad)
        case .absent where model.localOnly:
            Text("NVIDIA’s Parakeet hears ten European languages here. The download comes from Hugging Face, once; your audio never leaves this Mac.")
        case .absent, .ready: Text("NVIDIA’s Parakeet hears English, French and eight more European languages here. Your audio never leaves this Mac.")
        }
    }

    @ViewBuilder private var action: some View {
        switch model.localVoice {
        case .absent, .failed:
            let title = model.localVoice == .absent ? "Download \(megabytes) MB" : "Try again"
            if model.mode == .onboarding {
                Button(title) { model.downloadVoice() }.buttonStyle(PrimaryButton())
            } else {
                Button(title) { model.downloadVoice() }.buttonStyle(QuietButton())
            }
        case .downloading: Button("Cancel") { model.cancelVoice() }.buttonStyle(LinkButton())
        case .preparing: StatusMark(kind: .waiting, size: 16)
        case .ready:
            HStack(spacing: 14) {
                HStack(spacing: 7) {
                    StatusMark(kind: .granted, size: 16)
                    Text("Ready").font(SetupTheme.sans(13, .medium)).foregroundStyle(p.ink)
                }
                if model.mode == .settings {
                    Button("Remove") { confirmRemoval = true }.buttonStyle(LinkButton())
                        .alert("Remove the voice model?", isPresented: $confirmRemoval) {
                            Button("Remove", role: .destructive) { model.removeVoice() }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("This frees \(megabytes) MB. You can download it again at any time.")
                        }
                }
            }
        }
    }
}

private struct SpeechConnectionCard: View {
    @ObservedObject var model: SetupModel
    let item: Vault.Item
    @Environment(\.palette) private var p
    private var eleven: Bool { item == Vault.elevenLabs }
    private var signedIn: Bool { eleven && model.elevenConnected }
    private var hasKey: Bool { model.inVault[item.id] == true || model.elsewhere[item.id] == true }

    var body: some View {
        if signedIn || hasKey || model.replacing.contains(item.id) {
            VaultCard(model: model, item: item)
        } else {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(item.title).font(SetupTheme.sans(14, .semibold)).foregroundStyle(p.ink)
                        if model.mode == .settings {
                            Text("Optional").font(SetupTheme.sans(12)).foregroundStyle(p.faint)
                        } else if eleven {
                            Text("Best quality").font(SetupTheme.sans(12)).foregroundStyle(p.faint)
                        }
                    }
                    if case .refused(let text) = model.checks[item.id] {
                        Text(text).font(SetupTheme.sans(12.5)).foregroundStyle(p.bad).fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(
                            eleven
                                ? "Your voice is sent to ElevenLabs. Its sign-in asks for more than dictation; a key does not."
                                : "Gradium transcribes your audio in the cloud. Open Studio to create a key, then paste it here."
                        )
                        .font(SetupTheme.sans(12.5)).foregroundStyle(p.soft).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer()
                VStack(spacing: 10) {
                    if eleven && model.elevenWaiting {
                        HStack(spacing: 7) {
                            StatusMark(kind: .waiting, size: 15)
                            Text("Waiting for your browser…").font(SetupTheme.sans(13, .medium)).foregroundStyle(p.ink)
                        }
                        Button("Cancel") { model.cancelSignIn() }.buttonStyle(LinkButton()).keyboardShortcut(.cancelAction)
                    } else {
                        if !eleven || ElevenLabsConnection.supported {
                            Button(action: connect) {
                                HStack(spacing: 7) {
                                    Text("Connect \(item.title)")
                                    Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .semibold))
                                }
                                .frame(width: 152)
                            }.buttonStyle(QuietButton()).disabled(model.signingIn || model.elevenWaiting)
                        }
                        Button(eleven && !ElevenLabsConnection.supported ? "Use API key" : "Advanced") {
                            manual()
                        }.buttonStyle(LinkButton()).help("Enter your \(item.title) API key")
                    }
                }
            }
            .padding(16).panel()
        }
    }

    private func manual() {
        model.checks[item.id] = nil
        model.replacing.insert(item.id)
    }

    private func connect() {
        if eleven {
            model.connectElevenLabs()
        } else {
            manual()
            if let link = item.link { NSWorkspace.shared.open(link) }
        }
    }
}

struct VaultCard: View {
    @ObservedObject var model: SetupModel
    let item: Vault.Item
    @Environment(\.palette) private var p

    @State private var confirmDisconnect = false
    private var signedIn: Bool { item == Vault.elevenLabs && model.elevenConnected }
    private var saved: Bool { signedIn || model.inVault[item.id] == true }
    private var elsewhere: Bool { model.elsewhere[item.id] == true }
    private var editing: Bool { (!saved && !elsewhere) || model.replacing.contains(item.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(item.title).font(SetupTheme.sans(14, .semibold)).foregroundStyle(p.ink)
                if item.required || model.mode == .settings {
                    Text(item.required ? "Required" : "Optional").font(SetupTheme.sans(12)).foregroundStyle(p.faint)
                }
                Spacer()
                if !signedIn, let link = item.link {
                    Button(item.linkTitle) { NSWorkspace.shared.open(link) }.buttonStyle(LinkButton())
                }
            }
            if editing || item.required {
                Text(item.detail).font(SetupTheme.sans(12.5)).foregroundStyle(p.soft).fixedSize(horizontal: false, vertical: true)
            }
            if editing {
                HStack(spacing: 10) {
                    SecureField(item.placeholder, text: Binding(get: { model.drafts[item.id] ?? "" }, set: { model.drafts[item.id] = $0 }))
                        .textFieldStyle(.plain)
                        .font(SetupTheme.mono(13))
                        .foregroundStyle(p.ink)
                        .padding(.horizontal, 10).frame(height: 32)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(p.raised))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(p.hairline, lineWidth: 1))
                        .disabled(model.saving(item.id))
                        .onSubmit { model.save(item.id) }
                    if model.saving(item.id) {
                        StatusMark(kind: .waiting, size: 15).accessibilityLabel("Checking connection")
                    } else {
                        Button("Save") { model.save(item.id) }.buttonStyle(QuietButton())
                            .disabled((model.drafts[item.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    if model.replacing.contains(item.id) {
                        Button("Cancel") {
                            model.cancelEdit(item.id)
                        }.buttonStyle(LinkButton())
                    }
                }
                if case .refused(let text) = model.checks[item.id] {
                    Text(text).font(SetupTheme.sans(12)).foregroundStyle(p.bad)
                }
            } else {
                HStack(spacing: 10) {
                    VaultStatus(model: model, item: item)
                    Spacer()
                    Button("Check") { model.check(item.id) }.buttonStyle(LinkButton())
                        .disabled(model.checking.contains(item.id))
                    if !signedIn {
                        Button(saved ? "Replace" : "Save in Vault") { model.replacing.insert(item.id) }.buttonStyle(QuietButton())
                    }
                    if saved && (item.required || signedIn) {
                        Button("Disconnect") { confirmDisconnect = true }.buttonStyle(LinkButton())
                            .alert(signedIn ? "Disconnect ElevenLabs?" : "Disconnect H on this Mac?", isPresented: $confirmDisconnect) {
                                Button("Disconnect", role: .destructive) { model.remove(item.id) }
                                Button("Cancel", role: .cancel) {}
                            } message: {
                                Text(
                                    signedIn
                                        ? "This removes Hover’s ElevenLabs session from this Mac. Other apps stay signed in."
                                        : "This removes your key from this Mac. To revoke it on H Platform, use Manage keys.")
                            }
                    } else if saved {
                        Button("Remove") { model.remove(item.id) }.buttonStyle(LinkButton())
                    }
                }
            }
            if item == Vault.elevenLabs && !editing {
                Toggle(isOn: Binding(get: { model.useElevenLabs }, set: { model.setElevenLabs($0) })) {
                    Text("Use ElevenLabs for speech recognition").font(SetupTheme.sans(13)).foregroundStyle(p.ink)
                }
                .toggleStyle(.switch).controlSize(.small).tint(p.accent)
            }
        }
        .padding(16)
        .panel()
    }
}

private struct VaultStatus: View {
    @ObservedObject var model: SetupModel
    let item: Vault.Item
    @Environment(\.palette) private var p

    var body: some View {
        if model.checking.contains(item.id) {
            HStack(spacing: 7) {
                StatusMark(kind: .waiting, size: 14); Text("Checking").font(SetupTheme.sans(13)).foregroundStyle(p.soft)
            }
        } else if let check = model.checks[item.id] {
            switch check {
            case .ok(let text):
                HStack(spacing: 7) {
                    StatusMark(kind: .granted, size: 14); Text(text).font(SetupTheme.sans(13, .medium)).foregroundStyle(p.ink)
                }
            case .refused(let text), .unreachable(let text):
                HStack(spacing: 7) {
                    StatusMark(kind: .denied, size: 14); Text(text).font(SetupTheme.sans(13)).foregroundStyle(p.bad)
                }
            }
        } else {
            HStack(spacing: 7) {
                StatusMark(kind: .granted, size: 14)
                Text(
                    item == Vault.elevenLabs && model.elevenConnected
                        ? "Signed in with ElevenLabs" : model.inVault[item.id] == true ? "Saved on this Mac" : "Found in your environment"
                )
                .font(SetupTheme.sans(13, .medium)).foregroundStyle(p.ink)
            }
        }
    }
}

struct ReadyPage: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            PageTitle(title: "You're set", lead: "Say what you need, as you would to a person. Hover shows each step; your own clicks and keys interrupt it.")
                .arrive(0)
            ShortcutList().arrive(0.08)
        }
        .padding(.horizontal, 48).padding(.top, 4)
    }
}

struct ShortcutsPage: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            PageTitle(title: nil, lead: "They work from any app, while Hover is open.")
            ShortcutList()
        }
        .padding(.horizontal, 48).padding(.top, 8)
    }
}

struct ShortcutList: View {
    @Environment(\.palette) private var p
    let rows: [([String], String)] = [
        (["⌃", "H"], "Start or stop listening"),
        (["⌃", "⌘", "H"], "Type a request instead"),
        (["⌘", "⇧", "."], "Stop the task (or Esc twice)"),
    ]
    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                if i > 0 { Rectangle().fill(p.hairline).frame(height: 1) }
                HStack {
                    Text(row.1).font(SetupTheme.sans(13.5)).foregroundStyle(p.ink)
                    Spacer()
                    HStack(spacing: 4) { ForEach(row.0, id: \.self) { KeyCap(text: $0) } }
                }
                .padding(.horizontal, 16).frame(height: 48)
            }
        }
        .panel()
    }
}
