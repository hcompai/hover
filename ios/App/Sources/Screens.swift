import SafariServices
import SwiftUI
import DiveKit

struct Root: View {
    @Environment(Session.self) private var session
    @State private var path: [Step] = []
    enum Step { case phone, keyboard }

    var body: some View {
        @Bindable var session = session
        NavigationStack(path: $path) {
            Home(path: $path)
                .navigationDestination(for: Step.self) { step in
                    switch step {
                    case .phone: PairScreen(path: $path)
                    case .keyboard: KeyboardScreen(path: $path)
                    }
                }
        }
        .tint(.iris)
        .sheet(isPresented: Binding(get: { session.sharing != nil }, set: { if !$0 { session.sharing = nil } })) {
            if let file = session.sharing { Share(file: file).presentationDetents([.medium, .large]) }
        }
        #if targetEnvironment(simulator)
            .task {
                if UserDefaults.standard.bool(forKey: "bench") { await session.bench() }
                guard let moment = UserDefaults.standard.string(forKey: "show") else { return }
                if moment == "pair" || moment == "phone" { path = [.phone] }
                if moment == "keys" { path = [.keyboard] }
                if moment == "sign" { session.signIn() }
                session.show(moment: moment)
            }
        #endif
        .fullScreenCover(isPresented: Binding(get: { session.page != nil }, set: { if !$0 { session.page = nil } })) {
            if let url = session.page { Page(url: url) { session.cancelSignIn() }.ignoresSafeArea() }
        }
    }
}

/// The octopus holding the edge of a dark sheet.
struct Perch<Content: View>: View {
    let pose: String, edge: CGFloat
    @ViewBuilder let content: Content
    var body: some View {
        GeometryReader { box in
            ZStack(alignment: .top) {
                LinearGradient(colors: [Color(hex: 0xA6F2DE), Color(hex: 0x7FD4E6)], startPoint: .top, endPoint: .bottom).frame(height: edge + 60)
                octopus("back", box)
                VStack(spacing: 0) { content }
                    .padding(.horizontal, 24).padding(.top, 52).padding(.bottom, 24 + box.safeAreaInsets.bottom)
                    .frame(maxWidth: .infinity).frame(
                        height: max(0, box.size.height + box.safeAreaInsets.top + box.safeAreaInsets.bottom - edge), alignment: .top
                    )
                    .background(Color.sheet, in: UnevenRoundedRectangle(topLeadingRadius: 30, topTrailingRadius: 30))
                    .offset(y: edge)
                octopus("front", box).mask(Arms())
            }
            .ignoresSafeArea()
        }
        .background(Color.sheet)
    }
    private func octopus(_ part: String, _ box: GeometryProxy) -> some View {
        Image("\(pose)-\(part)").resizable().frame(width: 432, height: 324).frame(width: box.size.width).offset(y: edge - 216)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// The front of the octopus, less the middle, which the sheet covers.
private struct Arms: Shape {
    func path(in r: CGRect) -> Path {
        // `r` spans the screen; the picture is 432 wide, in its middle.
        let left = r.midX - 216
        var p = Path(CGRect(x: left, y: -400, width: 432, height: 1400))
        p = p.subtracting(Path(CGRect(x: left + 432 * 0.312, y: Self.bottom, width: 432 * 0.373, height: 1400)))
        return p
    }
    static let bottom: CGFloat = 330
}

struct Home: View {
    @Environment(Session.self) private var session
    @Binding var path: [Root.Step]

    var body: some View {
        Perch(pose: "home", edge: 330) {
            if session.on { live } else { setup }
        }
        .toolbar(.hidden, for: .navigationBar)
        .task { while !Task.isCancelled { if !session.on { session.refresh() }; try? await Task.sleep(for: .seconds(1)) } }
    }

    private var setup: some View {
        Group {
            Title("Ready when you are", "Start Hover, then use your iPhone as usual. It listens in the background and works in your apps.")
            VStack(spacing: 0) {
                Row("Microphone", done: session.microphone) { Task { await session.allowMicrophone() } }
                Row("H account", done: session.account, busy: session.signingIn) { session.signIn() }
                Row("Local VPN", done: session.local) { session.shareConnection() }
                Row("Phone control", done: session.paired) { path = [.phone] }
                if session.paired { Row("Keyboard", done: session.keyboard) { path = [.keyboard] } }
            }
            .background(Color.card, in: RoundedRectangle(cornerRadius: 18)).overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.line))
            .padding(.top, 22)
            Spacer(minLength: 12)
            Problem()
            Primary(session.starting ? "Starting" : "Start Hover") { Task { await session.start() } }
                .disabled(!session.ready || session.starting).opacity(session.ready ? 1 : 0.4)
            Text("While it works, your screen is sent to Holo, H’s model").font(.hover(13.5)).foregroundStyle(Color.faint).padding(.top, 14)
        }
    }

    private var live: some View {
        Group {
            Title(
                session.state.phase == .ready ? "Hover is on" : heading,
                session.state.text.isEmpty
                    ? "Leave the app and use your iPhone. To ask for something, open the island at the top and tap Talk." : session.state.text)
            Spacer(minLength: 12)
            switch session.state.phase {
            case .asking:
                if let id = session.state.question {
                    HStack(spacing: 10) {
                        Quiet(session.state.no) { session.answer(id, false) }
                        Primary(session.state.yes) { session.answer(id, true) }
                    }
                }
            case .working, .hearing: Primary("Stop") { session.halt() }
            default: Primary("Talk") { session.talk() }
            }
            Quiet("Turn off") { Task { await session.stop() } }.padding(.top, 10)
        }
    }

    private var heading: String {
        switch session.state.phase {
        case .hearing: "Listening"
        case .working: "Working"
        case .asking: "Your yes"
        case .problem: "Needs you"
        default: "Done"
        }
    }
}

struct PairScreen: View {
    @Environment(Session.self) private var session
    @Binding var path: [Root.Step]

    var body: some View {
        Perch(pose: "pair", edge: 270) {
            if let code = session.code {
                Text(code).font(.system(size: 46, weight: .semibold, design: .monospaced)).foregroundStyle(Color.paper).textSelection(.enabled)
                    .accessibilityLabel(code.map(String.init).joined(separator: " "))
                Text("Type this code in Settings. It also stays in the island at the top.").font(.hover(16)).foregroundStyle(Color.soft).multilineTextAlignment(
                    .center
                ).padding(.top, 10)
                Steps(["Open Settings, Privacy & Security", "Tap Developer Mode, at the bottom", "Tap Pair with Hover and type the code", "Come back here"])
                    .padding(.top, 22)
            } else {
                Title("Let Hover use this iPhone", "Hover pairs with this iPhone the way Xcode does. You can remove it in Settings at any time.")
                VStack(spacing: 0) {
                    Row("Local VPN", done: session.vpn) { session.shareConnection() }
                }
                .background(Color.card, in: RoundedRectangle(cornerRadius: 18)).overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.line)).padding(.top, 22)
                if !session.vpn {
                    Text("Open the settings in the WireGuard app, connect, then come back.").font(.hover(14)).foregroundStyle(Color.faint)
                        .multilineTextAlignment(.center).padding(.top, 12)
                }
            }
            Spacer(minLength: 12)
            Problem()
            Primary(session.pairing ? (session.code == nil ? "Preparing the code" : "Waiting for the code") : "Pair") {
                Task {
                    await session.pair(); if session.paired, session.problem == nil { path = [.keyboard] }
                }
            }
            .disabled(session.pairing || !session.vpn || !session.microphone).opacity(session.pairing || !session.vpn || !session.microphone ? 0.4 : 1)
            if !session.microphone {
                Text("Allow the microphone first: it keeps Hover open while you are in Settings.").font(.hover(13.5)).foregroundStyle(Color.faint)
                    .multilineTextAlignment(.center).padding(.top, 14)
            }
        }
        .toolbarBackground(.hidden, for: .navigationBar)
        .task { while !Task.isCancelled { session.refresh(); try? await Task.sleep(for: .seconds(1)) } }
    }
}

struct KeyboardScreen: View {
    @Environment(Session.self) private var session
    @Binding var path: [Root.Step]
    @State private var field = KeyField()
    @State private var progress = 0.0
    @State private var working = false

    var body: some View {
        VStack(spacing: 0) {
            Title(
                "Teach Hover your keyboard",
                "Hover presses each key once in the box below, so that it writes with the right letters and accents. Don’t touch the screen meanwhile.")
            KeyFieldView(field: field).frame(height: 56).background(Color.card, in: RoundedRectangle(cornerRadius: 16)).padding(.top, 24)
            ProgressView(value: progress).tint(.iris).padding(.top, 20).opacity(working ? 1 : 0)
            Spacer(minLength: 12)
            Problem()
            Primary(working ? "Learning" : "Start") {
                Task {
                    working = true; UIApplication.shared.isIdleTimerDisabled = true
                    field.view.becomeFirstResponder()
                    let ok = await session.learnKeyboard(progress: { progress = $0 }) { try await field.press($0, with: $1) }
                    field.view.resignFirstResponder()
                    working = false; UIApplication.shared.isIdleTimerDisabled = false
                    if ok { path = [] }
                }
            }.disabled(working).opacity(working ? 0.4 : 1)
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.sheet)
        .navigationBarBackButtonHidden(working).toolbarColorScheme(.dark, for: .navigationBar)
    }
}

/// A plain field that shows what the pressed keys write.
@MainActor final class KeyField {
    let view = UITextView()
    init() {
        view.autocorrectionType = .no; view.autocapitalizationType = .none; view.spellCheckingType = .no
        view.smartQuotesType = .no; view.smartDashesType = .no; view.smartInsertDeleteType = .no; view.inlinePredictionType = .no
        view.backgroundColor = .clear; view.textColor = UIColor(Color.paper); view.textAlignment = .center
        view.font = .systemFont(ofSize: 24, weight: .medium); view.textContainerInset = .init(top: 13, left: 0, bottom: 0, right: 0)
    }
    func press(_ strokes: [Stroke], with hands: Hands) async throws -> String {
        view.unmarkText(); view.text = ""
        try await hands.type(strokes)
        for _ in 0..<16 {
            if view.markedTextRange == nil, !view.text.isEmpty { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        // A waiting accent is no character yet.
        return view.markedTextRange == nil ? view.text : ""
    }
}

private struct KeyFieldView: UIViewRepresentable {
    let field: KeyField
    func makeUIView(context: Context) -> UITextView { field.view }
    func updateUIView(_ view: UITextView, context: Context) {}
}

private struct Share: UIViewControllerRepresentable {
    let file: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [file], applicationActivities: nil) }
    func updateUIViewController(_ sheet: UIActivityViewController, context: Context) {}
}

private struct Page: UIViewControllerRepresentable {
    let url: URL, closed: () -> Void
    func makeCoordinator() -> Delegate { Delegate(closed) }
    func makeUIViewController(context: Context) -> SFSafariViewController {
        let page = SFSafariViewController(url: url)
        page.delegate = context.coordinator
        return page
    }
    func updateUIViewController(_ page: SFSafariViewController, context: Context) {}
    final class Delegate: NSObject, SFSafariViewControllerDelegate {
        let closed: () -> Void
        init(_ closed: @escaping () -> Void) { self.closed = closed }
        func safariViewControllerDidFinish(_ controller: SFSafariViewController) { closed() }
    }
}

// MARK: pieces

struct Title: View {
    let title: String, lead: String
    init(_ title: String, _ lead: String) { self.title = title; self.lead = lead }
    var body: some View {
        Text(title).font(.hover(29, .semibold)).tracking(-0.5).foregroundStyle(Color.paper).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
        Text(lead).font(.hover(16)).foregroundStyle(Color.soft).multilineTextAlignment(.center).padding(.top, 10).fixedSize(horizontal: false, vertical: true)
    }
}

struct Row: View {
    let name: String, done: Bool, busy: Bool, action: () -> Void
    init(_ name: String, done: Bool, busy: Bool = false, action: @escaping () -> Void) {
        self.name = name; self.done = done; self.busy = busy; self.action = action
    }
    var body: some View {
        Button(action: action) {
            HStack {
                Text(name).foregroundStyle(Color.paper)
                Spacer()
                if busy {
                    ProgressView().tint(.iris)
                } else if done {
                    Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(Color.ink, Color.iris).font(.system(size: 18))
                        .accessibilityLabel("Done")
                } else {
                    Text("Set up").foregroundStyle(Color.irisLight)
                }
            }
            .font(.hover(15)).padding(.horizontal, 16).frame(height: 46).contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

struct Steps: View {
    let steps: [String]
    init(_ steps: [String]) { self.steps = steps }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("\(i + 1)").foregroundStyle(Color.irisLight).monospacedDigit()
                    Text(step).foregroundStyle(Color.paper)
                }
            }
        }
        .font(.hover(15.5)).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct Primary: View {
    let title: String, action: () -> Void
    init(_ title: String, action: @escaping () -> Void) { self.title = title; self.action = action }
    var body: some View {
        Button(action: action) {
            Text(title).font(.hover(17, .semibold)).foregroundStyle(Color.ink).frame(maxWidth: .infinity).frame(height: 56).background(
                Color.iris, in: RoundedRectangle(cornerRadius: 17))
        }.buttonStyle(Press())
    }
}

struct Quiet: View {
    let title: String, action: () -> Void
    init(_ title: String, action: @escaping () -> Void) { self.title = title; self.action = action }
    var body: some View {
        Button(action: action) {
            Text(title).font(.hover(16, .semibold)).foregroundStyle(Color.paper).frame(maxWidth: .infinity).frame(height: 56).background(
                Color.raised, in: RoundedRectangle(cornerRadius: 17))
        }.buttonStyle(Press())
    }
}

private struct Press: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? 0.97 : 1).animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

struct Problem: View {
    @Environment(Session.self) private var session
    var body: some View {
        if let problem = session.problem {
            Text(problem).font(.hover(14.5)).foregroundStyle(Color.paper).multilineTextAlignment(.center).padding(.bottom, 14).fixedSize(
                horizontal: false, vertical: true)
        }
    }
}
