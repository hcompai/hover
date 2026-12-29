import AppKit
import DiveKit

/// The one place that says what Hover is doing: at the top of the screen under the menu bar, until the user drags it.
/// Everything comes out of the same body:
/// - the sphere alone: idle, microphone off (graphite) or listening (Iris, with the voice);
/// - it widens for words: "Working" or "Waiting for you" (`CalmState`), or each word heard and each step with live captions;
/// - under the pointer it opens to the right, on the microphone and a sliver of the text field; a click on that opens it to type;
///   while a task runs, a button to stop it is at the end;
/// - a click on the sphere lowers it over the last requests and their answers;
/// - what Hover has to say falls from it as a drop (`Drop`): an answer, a question, why a task stopped.
/// A right click opens Hover's menu. The orb can be dragged anywhere, by a drop too; what it opens goes with it.
@MainActor final class StatusOrb {
    enum Kind { case stopped, failed }

    /// A request typed in the field.
    var onSubmit: ((String) -> Void)?
    /// The microphone, or its button: start or end listening.
    var onMic: (() -> Void)?
    /// The button that stops the task, and whether there is a task to stop.
    var onStop: (() -> Void)?
    var canStop: (() -> Bool)?
    /// A click on the sphere, before it shows the list: true when it was handled (setup missing).
    var onOrbClick: (() -> Bool)?
    /// Whether the orb has something to open. Otherwise it keeps its words, and a click goes to `onOrbClick`.
    var isReady: (() -> Bool)?
    /// "Quit" under the list.
    var onQuit: (() -> Void)?
    /// The menu a right click on the orb opens.
    var onMenu: (() -> NSMenu)?
    /// A notice with a time has gone.
    var onNoticeOver: (() -> Void)?

    static let height: CGFloat = 44, sphereSize: CGFloat = 36
    static let openWidth: CGFloat = 440, cardWidth: CGFloat = 380
    /// The shortcut under the microphone. Ctrl+Win+H has no room there: the menu and Settings say it on Windows.
    private static let showsMicKeys = localWords("⌃H").count < 4
    /// Along the first line once it is open: the middle of the microphone, the left edge of the field, and how much of it shows at first.
    private static let micX: CGFloat = 60, fieldX: CGFloat = 80, sliver: CGFloat = 40, pad: CGFloat = 8
    /// What the stop button takes from the field.
    private static let stopRoom = StopGlyph.side + 6
    /// The words of the capsule, and the room after them.
    private static let wordsX: CGFloat = 52, wordsEnd: CGFloat = 18

    private let panel = OrbPanel()
    private let root = OrbRoot()
    /// As large as the screen, y down. The window moves over it, so nothing in it has to know.
    private let world = FlippedView()
    private let skin = Skin(frame: .zero)
    /// What the body holds, from its upper left corner.
    private let body = Grab()
    private let ball = SphereView(size: StatusOrb.sphereSize)
    private let mic = MicGlyph()
    private let micKeys = NSTextField(labelWithString: localWords("⌃H"))
    private let field = RequestField()
    private let stop = StopGlyph()
    private let history = History()
    private var words = Words("")
    /// The sentences before, on their way out.
    private var fading: [(words: Words, alpha: Spring)] = []

    init() {
        panel.contentView = root
        root.addSubview(world)
        for view in [skin, body] as [NSView] { world.addSubview(view) }
        body.wantsLayer = true
        micKeys.font = .systemFont(ofSize: 10, weight: .semibold)
        micKeys.textColor = H.limestone.withAlphaComponent(0.7)
        micKeys.alignment = .center
        for view in [ball, words, history, field, micKeys, mic, stop] as [NSView] { body.addSubview(view) }
        ball.frame = NSRect(x: 0, y: 0, width: Self.height, height: Self.height)
        dress()

        root.find = { [weak self] in self?.target($0) }
        body.setAccessibilityElement(true)
        body.setAccessibilityRole(.group)
        body.setAccessibilityLabel("Hover")
        body.onClick = { [weak self] in self?.click(at: $0) }
        body.onScroll = { [weak self] in self?.history.scroll(by: $0) }
        field.onClick = { [weak self] _ in
            self?.press(); self?.type()
        }
        for grab in [body, field] as [Grab] {
            grab.onDrag = { [weak self] in self?.drag(by: $0, ended: $1) }
            grab.onMenu = { [weak self] in self?.onMenu?() }
        }
        field.onCancel = { [weak self] in self?.fold() }
        field.onChange = { [weak self] in self?.wake() }
        field.onSubmit = { [weak self] in self?.submit($0) }
        mic.action = { [weak self] in
            guard let self else { return }
            self.press()
            if self.typing { self.fold() } else { self.listed = false; self.muted = true }
            self.onMic?()
        }
        stop.action = { [weak self] in
            self?.press()
            self?.onStop?()
        }
        history.onChange = { [weak self] in self?.wake() }
        history.quit.action = { [weak self] in self?.onQuit?() }

        settle()
        panel.orderFrontRegardless()
        link = FrameLink(root) { [weak self] in self?.frame($0) }
        let center = NotificationCenter.default
        // Another resolution, a display unplugged, the Dock moved or resized: back to its place on what is left.
        center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.settle() }
        }
        center.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.panel.takesKeys = false
                if self?.typing == true, self?.field.isEmpty == true { self?.fold() }
                self?.onKeysGone?()
            }
        }
    }

    // MARK: what it says

    /// What the sphere shows, and in which ink.
    var state = Sphere.State.waiting { didSet { wake() } }
    var ink = Sphere.Ink.steel { didSet { wake() } }
    func level(_ v: Float) {
        let v = CGFloat(v).clamped(0, 1)
        guard OrbPace.shows(Double(v), after: Double(voice)) else { return }
        voice = v; wake()
    }
    /// The microphone: off (Hover cannot hear), listening, or hearing the user now.
    var micState = MicGlyph.State.off {
        didSet {
            guard micState != oldValue else { return }
            mic.describe(micState == .off ? "Microphone off" : micState == .hearing ? "Hearing you" : "Listening")
            wake()
        }
    }
    /// A task runs: a soft Iris edge.
    var running = false { didSet { wake() } }
    /// Hover asked something: the field is for the answer.
    var asking = false { didSet { wake() } }

    private var voice: CGFloat = 0
    private struct Said { var text: String, detail = "", quiet = false }
    private var said: Said?
    private var noticeTimer: DispatchWorkItem?

    /// The words in the capsule (nil: the sphere alone). `hold` clears them after that many seconds.
    func say(_ text: String?, detail more: String? = nil, quiet: Bool = false, hold: Double? = nil) {
        noticeTimer?.cancel(); noticeTimer = nil
        said = text.flatMap {
            $0.isEmpty ? nil : Said(text: localWords(Phrases.shown($0)), detail: more.map { localWords(Phrases.shown($0)) } ?? "", quiet: quiet)
        }
        wake()
        guard let hold else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.say(nil); self?.onNoticeOver?()
        }
        noticeTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + hold, execute: work)
    }

    /// Read aloud by a screen reader, where macOS does not do it by itself.
    func announce(_ text: String) {
        #if !os(macOS)
            panel.announce(text)
        #endif
    }

    /// Words that go by themselves are up: what Hover is doing waits until they are read.
    var noticing: Bool { noticeTimer != nil }
    func endNotice() {
        guard noticing else { return }
        say(nil)
        onNoticeOver?()
    }

    /// While a drop waits for a yes or a no, the orb says so whatever else goes on.
    private var shown: (state: Sphere.State, ink: Sphere.Ink, words: Said?) {
        if drops.contains(where: { $0.asks && $0.isLive }) { return (.asking, .paper, Said(text: Phrases.shown("Waiting for you"))) }
        return (state, ink, said)
    }

    // MARK: the list

    private var conversation = Conversation()
    private(set) var listed = false { didSet { if listed != oldValue { listed ? watchOutside() : stopWatchingOutside() } } }
    /// Since when the pointer rests on the open exchange.
    private var resting: CGFloat = 0
    private var outside: [Any] = []

    /// The last request and the answers before it, kept up to date.
    func update(_ c: Conversation) {
        conversation = c
        if listed { history.update(c, width: openWidth) }
        wake()
    }

    func toggleDetails() {
        guard !listed else { return fold() }
        // The list has what they say.
        for drop in drops where drop.isLive && !drop.asks { drop.onEnd?() }
        history.reset()
        history.update(conversation, width: openWidth)
        listed = true
        wake()
    }

    /// A click anywhere else, or Esc, folds the list.
    private func watchOutside() {
        let events: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .keyDown]
        let seen: (NSEvent) -> Void = { [weak self] event in
            guard !event.isAgents, event.type != .keyDown || event.keyCode == 53 else { return }
            MainActor.assumeIsolated {
                // The orb answers its own clicks and keys.
                if let self, event.window !== self.panel { self.fold() }
            }
        }
        outside = [
            NSEvent.addGlobalMonitorForEvents(matching: events, handler: seen),
            NSEvent.addLocalMonitorForEvents(matching: events) {
                seen($0); return $0
            },
        ].compactMap { $0 }
    }
    private func stopWatchingOutside() {
        outside.forEach(NSEvent.removeMonitor)
        outside = []
    }

    // MARK: the field

    private(set) var typing = false
    /// Sees whether the user went on to something else after a request, until the field opens again.
    private var elsewhere: Any?
    private var wentElsewhere = false

    /// ⌃⌘H: open to type, or give the keyboard back.
    func toggleTyping() { if typing, panel.isKeyWindow { fold() } else { type() } }

    /// Opens the field and takes the keyboard.
    func type() { type(takingKeyboard: true) }

    /// Opens the field for the answer to Hover's question. It takes the keyboard only after a request typed here, when the
    /// user has not typed or clicked in another app since: what they write there must not land here.
    func typeForReply() { type(takingKeyboard: stayedHere) }
    var stayedHere: Bool { elsewhere != nil && !wentElsewhere }

    private func type(takingKeyboard: Bool) {
        stopWatchingElsewhere()
        if !typing, !hovered { followMouseScreen() }
        typing = true
        // Only one field at a time.
        let gone = onKeysGone
        onKeysGone = nil
        gone?()
        wake()
        if takingKeyboard { takeKeys(field.responder) }
    }

    private func takeKeys(_ responder: NSView) {
        panel.takesKeys = true
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(responder)
    }

    /// The keyboard goes back at once to the app that had it.
    private func giveKeysBack() {
        panel.takesKeys = false
        panel.makeFirstResponder(nil)
        // Only a window that leaves the screen gives the keyboard back.
        if panel.isKeyWindow { panel.orderOut(nil); panel.orderFrontRegardless() }
    }

    /// While a field under an answer is open: it lost the keyboard.
    private var onKeysGone: (() -> Void)?

    /// A field under an answer opens instead of the orb's own, with the keyboard or not. `gone`: it lost the keyboard, to another
    /// app or to the orb's field.
    func lend(_ field: RequestField, takingKeyboard: Bool, gone: @escaping () -> Void) {
        stopWatchingElsewhere()
        if typing || listed { typing = false; listed = false; muted = true }
        onKeysGone = gone
        if takingKeyboard { takeKeys(field.responder) }
        wake()
    }
    func takeBack() {
        guard onKeysGone != nil else { return }
        onKeysGone = nil
        giveKeysBack()
    }
    var hasKeys: Bool { panel.isKeyWindow }

    /// A request typed here, or under an answer: the keyboard goes back to the user's app before Hover starts.
    func submit(_ request: String) {
        onKeysGone = nil
        fold()
        watchElsewhere()
        onSubmit?(request)
    }

    /// Back to the orb: the field and the list close, and the keyboard goes back.
    func fold() {
        // The pointer may still be there: it opens the orb again once it has left it.
        if typing || listed { muted = true }
        typing = false; listed = false
        giveKeysBack()
        wake()
    }

    private func watchElsewhere() {
        stopWatchingElsewhere()
        elsewhere = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard !event.isAgents else { return }
            MainActor.assumeIsolated { self?.wentElsewhere = true }
        }
    }
    private func stopWatchingElsewhere() {
        if let elsewhere { NSEvent.removeMonitor(elsewhere) }
        elsewhere = nil
        wentElsewhere = false
    }

    // MARK: drops

    /// The latest first, next to the orb.
    private var drops: [Drop] = []
    private var card: Drop?

    /// Lets a drop fall from the orb. It takes over one that is on its way back. `under`: it falls from that one instead.
    @discardableResult func hang(_ page: DropPage, under other: Drop? = nil) -> Drop {
        // Under it for the eye: past it when they hang down, before it when they hang up.
        let place = other.flatMap { other in drops.firstIndex { $0 === other } }.map { opensUp ? $0 : $0 + 1 } ?? 0
        let old = other == nil ? drops.first.flatMap { $0.isLive ? nil : $0 } : nil
        var source = source()
        if place > 0 { source.edge = drops[place - 1].far }
        let drop = Drop(page, from: source, taking: old, under: other)
        if let old { old.remove(); drops.removeFirst() }
        drop.onChange = { [weak self] in self?.wake() }
        drop.view.onDrag = { [weak self] in self?.drag(by: $0, ended: $1) }
        world.addSubview(drop.view, positioned: .below, relativeTo: body)
        if let bud = page.bud { world.addSubview(bud, positioned: .above, relativeTo: drop.view) }
        drops.insert(drop, at: place)
        wake()
        return drop
    }

    /// Show why a task stopped or failed, unless the open list already shows it.
    func result(_ kind: Kind, title: String, body: String, long: Bool) {
        if listed { return }
        card?.close()
        let drop = hang(CardPage(kind, title: Phrases.shown(title), body: localWords(Phrases.shown(body))))
        // A long task finished while the user looked elsewhere: the card waits for them.
        drop.life = long ? 60 : min(16, 6 + CGFloat(body.count) * 0.05)
        drop.onEnd = { [weak drop] in drop?.close() }
        drop.onClick = { [weak self] in self?.hideCard() }
        card = drop
    }

    func hideCard() { card?.close(); card = nil; wake() }

    /// Where the first drop hangs from.
    private func source() -> Drop.Source {
        let up = opensUp, edge = up ? s.y.x + Self.height - s.h.x : s.y.x + s.h.x, v = visible
        return Drop.Source(
            x: s.x.x + Self.height / 2, left: s.x.to, edge: edge, up: up, span: v.minX + OrbPlace.margin...v.maxX - OrbPlace.margin,
            room: (up ? edge - v.minY : v.maxY - edge) - Drop.gap - OrbPlace.margin)
    }

    // MARK: pointer

    /// While the agent works, its clicks pass through the orb to the app below. The user can still click and drag it.
    private var hovered = false
    /// The pointer opens nothing until it has left the orb.
    private var muted = false
    private var entered: CGFloat = 0, left: CGFloat = 0
    private var onField = false, onMicrophone = false
    /// There is a task to stop.
    private var stoppable = false
    private weak var hot: HotView?
    /// How much the pointer asks a bud to swell.
    private var call: CGFloat = 0
    /// The user's pointer, in the world. nil: the agent has it.
    private var pointer: CGPoint?
    /// Where the agent last put the pointer, on screen.
    private var agentPoint: NSPoint?
    /// How long the orb still stays out of the agent's way.
    private var dodge: CGFloat = 0
    private var opened: Bool { hovered || typing || listed }

    /// The agent's pointer (Quartz coordinates) comes near: the orb gets out of its way (shrinks, and lets clicks through to
    /// the app under it), and comes back once the pointer has left.
    func agentPointer(at quartz: CGPoint) {
        let p = NSScreen.point(quartz)
        agentPoint = p
        guard dragStart == nil else { return }
        if ([bodyFrame] + drops.map(\.frame)).contains(where: { $0.insetBy(dx: -60, dy: -60).contains(local(p)) }) {
            dodge = 1.6
            // At once: the click may come before the next frame.
            panel.ignoresMouseEvents = true
        }
        wake()
    }

    private var isPointed: (CGPoint) -> Bool { { [bodyFrame, drops] p in bodyFrame.contains(p) || drops.contains { $0.holds(p) } } }

    /// The window takes every click in its frame, even where it is clear. So it takes the mouse only while the pointer is on
    /// something it shows; the rest of the time it gets no mouse events, and compares positions instead.
    private func follow(_ dt: CGFloat) {
        let mouse = NSEvent.mouseLocation
        let agents = agentPoint.map { hypot($0.x - mouse.x, $0.y - mouse.y) < 3 } ?? false
        pointer = agents ? nil : local(mouse)
        dodge = max(0, dodge - dt)
        // A press or a drag stays with the window it began in.
        guard NSEvent.pressedMouseButtons == 0 else { return }
        let p = dodge > 0 ? nil : pointer
        let through = !(p.map(isPointed) ?? false)
        if panel.ignoresMouseEvents != through { panel.ignoresMouseEvents = through }

        let on = p.map { bodyFrame.insetBy(dx: hovered ? -9 : -2, dy: hovered ? -9 : -2).contains($0) } ?? false
        if on {
            left = 0; entered += dt
            // Not for a pointer that only passes on its way to the menu bar.
            if !hovered, !muted, entered > 0.05 { if isReady?() ?? true { hovered = true } else { muted = true } }
        } else {
            entered = 0; muted = false; left += dt
            if left > 0.28 { hovered = false }
        }
        let row = p.map { CGPoint(x: $0.x - s.x.x, y: $0.y - s.y.x) } ?? .zero, first = on && opened && (0..<Self.height).contains(row.y)
        onMicrophone = first && (44..<77).contains(row.x)
        onField = first && row.x >= 77 && !isOnStop(row)

        let call = drops.compactMap { $0.page.bud?.call(p) }.max() ?? 0
        if call != self.call { self.call = call; wake() }
        let over = p.flatMap(target) as? HotView
        if over !== hot {
            hot?.hot = false; over?.hot = true
            hot = over
            (over == nil ? NSCursor.arrow : .pointingHand).set()
        }
        resting = listed && p.map { history.isOnOpenExchange(historyPoint($0)) } == true ? resting + dt : 0
        if resting > 0.25, !history.whole { history.showWhole(); wake() }
    }

    /// At a point of the body.
    private func isOnStop(_ row: CGPoint) -> Bool { stoppable && s.stop.x > 0.5 && stop.frame.insetBy(dx: -3, dy: -6).contains(row) }

    private func historyPoint(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - s.x.x - history.frame.minX, y: p.y - s.y.x - history.frame.minY) }

    /// What a press lands on, at a point of the world.
    private func target(_ p: CGPoint) -> NSView? {
        guard dodge == 0 else { return nil }
        guard bodyFrame.contains(p) else { return drops.lazy.compactMap { $0.target(p) }.first }
        let row = CGPoint(x: p.x - s.x.x, y: p.y - s.y.x)
        guard opened else { return body }
        if (44..<77).contains(row.x), (0..<Self.height).contains(row.y) { return mic }
        if isOnStop(row) { return stop }
        if field.frame.insetBy(dx: -3, dy: -6).contains(row) {
            return field.target(CGPoint(x: row.x - field.frame.minX, y: row.y - field.frame.minY), typing: typing)
        }
        return listed ? history.target(historyPoint(p)) ?? body : body
    }

    private func click(at p: NSPoint) {
        press()
        if onOrbClick?() == true { return }
        // On the list, a click is for what it holds.
        if listed, !(0..<Self.height).contains(p.y) { return }
        // While an error shows, a click opens the field to try again.
        if conversation.current.failed, card?.isLive == true || listed {
            hideCard(); listed = false
            type()
        } else {
            toggleDetails()
        }
    }

    /// The body gives under a press.
    private func press() {
        s.press.v -= 1.1
        ball.sphere.kick(2.4)
        wake()
    }

    // MARK: place

    /// The orb stays on one display: the one under the mouse at launch, then wherever the user opens the field or starts to
    /// talk (it never jumps screens on its own).
    private var screenID: CGDirectDisplayID?
    private var screenFrame = NSRect.zero, visibleFrame = NSRect.zero
    private var place = Preferences.orbPlace
    private var opensUp = false
    /// The orb's centre on screen when the current drag began, and where the drag puts its corner.
    private var dragStart: NSPoint?
    private var dragged: CGPoint?

    func followMouseScreen() {
        guard screen(under: NSEvent.mouseLocation) != screenID else { return }
        screenID = screen(under: NSEvent.mouseLocation)
        settle()
    }

    private func screen(under p: NSPoint) -> CGDirectDisplayID? { NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) }.flatMap(Self.id) }
    private static func id(_ screen: NSScreen) -> CGDirectDisplayID? {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    private func findScreen() {
        if screenID == nil { screenID = screen(under: NSEvent.mouseLocation) }
        guard let screen = NSScreen.screens.first(where: { Self.id($0) == screenID }) ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let old = screenFrame
        screenFrame = screen.frame; visibleFrame = screen.visibleFrame
        guard old != .zero, old != screenFrame else { return }
        // The world changed under everything: nothing moves on the displays.
        let d = CGVector(dx: old.minX - screenFrame.minX, dy: screenFrame.maxY - old.maxY)
        s.x.shift(d.dx); s.y.shift(d.dy)
        for drop in drops { drop.shift(d) }
    }

    private func local(_ p: NSPoint) -> CGPoint { CGPoint(x: p.x - screenFrame.minX, y: screenFrame.maxY - p.y) }
    private func local(_ r: NSRect) -> CGRect { CGRect(x: r.minX - screenFrame.minX, y: screenFrame.maxY - r.maxY, width: r.width, height: r.height) }
    private var visible: CGRect { local(visibleFrame) }
    private var openWidth: CGFloat { min(Self.openWidth, visible.width - 2 * OrbPlace.margin) }

    /// `delta`: how far the pointer is from where the drag began.
    func drag(by delta: NSSize, ended: Bool) {
        // Onto another display when the pointer goes there.
        if let under = screen(under: NSEvent.mouseLocation), under != screenID { screenID = under; findScreen() }
        let half = Self.height / 2, size = NSSize(width: Self.height, height: Self.height)
        let start = dragStart ?? NSPoint(x: screenFrame.minX + s.x.x + half, y: screenFrame.maxY - s.y.x - half)
        let center = NSPoint(x: start.x + delta.width, y: start.y + delta.height)
        dragStart = ended ? nil : start
        let corner = local(center)
        dragged = ended ? nil : CGPoint(x: corner.x - half, y: corner.y - half)
        if ended {
            place = OrbPlace(center: center, size: size, in: visibleFrame)
            Preferences.orbPlace = place
        }
        wake()
    }

    // MARK: motion

    private struct Springs {
        let x = Spring(0, 0.42, 0.8), y = Spring(0, 0.42, 0.8), w = Spring(44, 0.46, 0.72), h = Spring(44, 0.44, 0.76)
        /// Where the microphone is, its size, and how much of its badge shows.
        let micX = Spring(37, 0.5, 0.7), micY = Spring(37, 0.36, 0.66), micSize = Spring(0.52, 0.44, 0.7), disc = Spring(1, 0.3, 1)
        let slash = Spring(1, 0.42, 0.86), lit = Spring(0, 0.25, 1), hearing = Spring(0, 0.25, 1), swell = Spring(0, 0.12, 0.8)
        let keys = Spring(0, 0.42, 0.74), field = Spring(0, 0.34, 1), tall = Spring(0, 0.32, 0.86), glow = Spring(0.1, 0.25, 1)
        let words = Spring(0, 0.36, 1), edge = Spring(0, 0.4, 1)
        /// How much of the stop button shows.
        let stop = Spring(0, 0.34, 0.9)
        /// Under a press, near the pointer, out of the agent's way.
        let press = Spring(1, 0.3, 0.6), near = Spring(0, 0.4, 0.7), gone = Spring(0, 0.32, 0.9)
        let all: [Spring]
        init() {
            all = [
                x, y, w, h, micX, micY, micSize, disc, slash, lit, hearing, swell, keys, field, tall, glow, words, edge, stop, press, near, gone,
            ]
        }
    }
    private let s = Springs()
    private var link: FrameLink?
    private var last: CFTimeInterval = 0
    /// Something moves, or may have to.
    private var awake = true
    /// Something is on its way, not only a drop whose time runs: it is drawn, and the window keeps its room.
    private var moves = true
    private func wake() { awake = true; moves = true }

    /// Its dots, or glass (`glassLook`).
    func dress() { ball.glass = Preferences.glassLook }

    /// The body, in the world.
    private var bodyFrame: CGRect {
        let h = max(Self.height - 2, s.h.x)
        return CGRect(x: s.x.x, y: s.y.x + (opensUp ? Self.height - h : 0), width: max(Self.height - 2, s.w.x), height: h)
    }

    private func frame(_ now: CFTimeInterval) {
        let dt = last == 0 ? 1 / 60 : min(0.05, now - last)
        last = now
        step(CGFloat(dt))
    }

    /// One display frame.
    func step(_ dt: CGFloat) {
        let before = (hovered, onField, onMicrophone)
        follow(dt)
        let task = canStop?() ?? false
        if task != stoppable { stoppable = task; wake() }
        if before != (hovered, onField, onMicrophone) || dodge > 0 { wake() }
        let nearby = pointer.map { ramp(-hypot($0.x - s.x.x - 22, $0.y - s.y.x - 22), -70, -20) } ?? 0
        if abs(nearby - s.near.to) > 0.01, !opened { wake() }
        let toward = { [s] (p: CGPoint) in SIMD2(Double(p.x - s.x.x - 22) / 18, -Double(p.y - s.y.x - 22) / 18) }
        ball.sphere.pointer = pointer.map(toward)
        ball.sphere.gaze = (pointer ?? agentPoint.map(local)).map(toward)

        if awake {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            let due = moves
            awake = move(dt, near: nearby)
            if due || moves { arrange() }
            CATransaction.commit()
        } else if typing || hovered || onKeysGone != nil {
            // Only the caret blinks.
            CATransaction.begin(); CATransaction.setDisableActions(true)
            if field.tick(dt, typing: typing, open: typing || listed) { wake() }
            field.arrange(typing: typing)
            for drop in drops { drop.page.blink(dt) }
            CATransaction.commit()
        }
        if !Motion.still || !ball.sphere.isCalm { ball.tick(dt) }
        link?.rate = OrbPace.frames(moves: moves || opened || nearby > 0, breathes: ball.breathes)
    }

    /// True while something moves.
    private func move(_ dt: CGFloat, near: CGFloat) -> Bool {
        aim(near: near)
        let from = CGPoint(x: s.x.x, y: s.y.x), speed = CGVector(dx: s.x.v, dy: s.y.v)
        var moving = Motion.step(s.all, dt)
        if Motion.step(history.springs, dt) { moving = true }
        ball.sphere.slosh(Double(s.x.v - speed.dx) / 52, -Double(s.y.v - speed.dy) / 52)
        if Motion.step(fading.map(\.alpha), dt) { moving = true }
        fading.removeAll { if $0.alpha.x < 0.02 { $0.words.removeFromSuperview(); return true } else { return false } }
        if field.tick(dt, typing: typing, open: typing || listed) { moving = true }

        let carried = CGVector(dx: s.x.x - from.x, dy: s.y.x - from.y), point = NSEvent.pressedMouseButtons == 0 ? pointer : nil
        var source = source()
        // The room is shared: each drop leaves the others what they already take.
        let taken = drops.reduce(0) { $0 + $1.takes }, all = source.room
        for drop in drops {
            source.room = max(64, all - (taken - drop.takes))
            if drop.tick(dt, from: source, carried: carried, point: dodge == 0 ? point : nil) { moving = true }
            if drop.isLive { source.edge = drop.far }
            guard drop.isGone else { continue }
            moving = true
            if drop.under?.isLive == true { continue }
            // It is back: the sphere feels it.
            ball.sphere.kick(3)
            s.press.v += 0.8
        }
        drops.removeAll(where: \.isGone)
        // The time of a drop can run out in this very frame: it still has to go.
        moves = moving || dragStart != nil || dodge > 0 || drops.contains { !$0.isLive }
        return moves || drops.contains { $0.life != nil }
    }

    private func aim(near: CGFloat) {
        let wide = typing || listed, shown = shown, says = shown.words != nil && !opened, open = openWidth
        ball.sphere.show(shown.state)
        ball.sphere.ink = shown.ink
        ball.sphere.level = Double(voice)
        ball.hearing = micState == .hearing
        if let words = shown.words, says { speak(words.text, words.detail, quiet: words.quiet, room: open - Self.wordsX - Self.wordsEnd) }
        if says { self.words.shimmer(shown.state == .thinking || shown.state == .planning) }

        let stopping = stoppable && opened, end = Self.pad + (stopping ? Self.stopRoom : 0)
        let sliver = Self.fieldX + Self.sliver + (onField ? 7 : 0) + end
        let width = says ? min(open, Self.wordsX + words.width + Self.wordsEnd) : !opened ? Self.height : wide ? open : sliver
        if abs(width - s.w.to) > 0.1 {
            let far = abs(width - s.w.x) > 150
            if width < s.w.x { s.w.tune(far ? 0.46 : 0.4, 0.88) } else { s.w.tune(far ? 0.54 : 0.46, far ? 0.8 : 0.7) }
            s.w.to = width
        }
        s.tall.to = wide ? field.extra(width: open - Self.fieldX - end) : 0
        let v = visible, room = (opensUp ? s.y.to + Self.height - v.minY : v.maxY - s.y.to) - OrbPlace.margin - Self.height - s.tall.to
        let list = history.aim(listed: listed, shown: s.h.x - Self.height - s.tall.x, room: room)
        let height = Self.height + s.tall.to + (listed ? min(room, list) : 0)
        if height < s.h.to - 1 { s.h.tune(0.36, 0.92) } else if height > s.h.to + 1 { s.h.tune(0.46, 0.76) }
        s.h.to = height

        // The microphone leaves its badge for the room beside the sphere, with its shortcut under it.
        let way = ((s.w.x - Self.height) / (sliver - Self.height)).clamped(0, 1)
        s.micX.to = opened ? Self.micX : 37; s.micY.to = !opened ? 37 : Self.showsMicKeys ? 15.5 : 22
        s.micSize.to = opened ? 0.94 + (onMicrophone ? 0.1 : 0) : 0.52
        s.disc.to = opened ? 0 : 1
        s.keys.tune(opened ? 0.42 : 0.2, opened ? 0.74 : 1).to = Self.showsMicKeys && opened && s.micX.x > 50 ? 1 : 0
        s.field.tune(opened ? 0.34 : 0.17, 1).to = opened && way > 0.4 ? 1 : 0
        s.glow.to = onField && !wide ? 0.17 : 0.1
        s.words.to = says && s.w.x > 74 && s.micX.x < 45 && s.field.x < 0.15 ? 1 : 0
        let on = micState != .off
        s.slash.to = on ? 0 : 1
        s.lit.to = on || onMicrophone ? 1 : 0
        s.hearing.to = micState == .hearing ? 1 : 0
        s.swell.to = on ? voice : 0
        s.edge.to = on ? 1 : running || asking ? 0.55 : 0
        s.stop.to = stopping ? 1 : 0
        s.near.to = opened ? 0 : near
        s.gone.to = dodge > 0 ? 1 : 0
        s.press.to = 1
        field.placeholder = asking ? "Reply to Hover" : on ? "Listening… or type" : "Ask Hover"

        let home = local(place.frame(size: NSSize(width: Self.height, height: Self.height), in: visibleFrame))
        if let dragged {
            s.x.tune(0.16, 0.8).to = dragged.x
            s.y.tune(0.16, 0.8).to = dragged.y
        } else {
            if opensUp != place.opensUpwards {
                opensUp.toggle()
                // What is under another drop stays under it on the other side of the orb.
                for i in drops.indices.dropLast() where drops[i].under === drops[i + 1] || drops[i + 1].under === drops[i] { drops.swapAt(i, i + 1) }
            }
            // It slides left when it has no room to open.
            s.x.tune(0.42, 0.8).to = home.minX.clamped(v.minX + OrbPlace.margin, v.maxX - OrbPlace.margin - s.w.to)
            s.y.tune(0.42, 0.8).to = home.minY
        }
    }

    /// Another sentence comes in as the one before leaves; more of the same words go on in place.
    private func speak(_ text: String, _ detail: String, quiet: Bool, room: CGFloat) {
        let same = !words.text.isEmpty && text.hasPrefix(words.text.hasSuffix("”") ? String(words.text.dropLast()) : words.text)
        if !same {
            if s.words.x > 0.05 {
                let alpha = Spring(s.words.x, 0.2, 1)
                alpha.to = 0
                fading.append((words, alpha))
            } else {
                words.removeFromSuperview()
            }
            words = Words(text)
            body.addSubview(words, positioned: .above, relativeTo: ball)
            s.words.jump(0)
        }
        words.set(text, detail, quiet: quiet, room: room)
    }

    /// Everything at its place at once.
    private func settle() {
        findScreen()
        let near = s.near.to
        // Some targets follow others.
        for _ in 0..<4 {
            aim(near: near)
            for spring in s.all + history.springs { spring.end() }
        }
        moves = false
        CATransaction.begin(); CATransaction.setDisableActions(true)
        arrange()
        CATransaction.commit()
        wake()
    }

    private func arrange() {
        let frame = bodyFrame, up = opensUp, at = CGPoint(x: s.x.x, y: s.y.x)
        fitWindow(frame)

        // One outline for the body, the drops and what joins them.
        let rx = Motion.pace(s.w.v), ry = Motion.pace(s.h.v), fat = s.near.x * 1.1 + s.swell.x * 1.6
        let thin = abs(rx) * 2.6 * (1 - ramp(frame.height, 46, 90)) - fat
        let lagX = Motion.pace(s.x.v, half: 1100) * 7, lagY = Motion.pace(s.y.v, half: 1100) * 5
        let gone = s.gone.x.clamped(0, 1), scale = s.press.x * (1 - 0.55 * gone)
        let left = frame.minX - rx * 1.4 - fat - max(0, lagX), right = frame.maxX + fat - min(0, lagX)
        let top = frame.minY + thin - max(0, lagY), bottom = frame.maxY - thin - min(0, lagY)
        let middle = CGPoint(x: at.x + Self.height / 2, y: at.y + Self.height / 2)
        var shrink = CGAffineTransform(translationX: middle.x, y: middle.y).scaledBy(x: scale, y: scale).translatedBy(x: -middle.x, y: -middle.y)
        let outline = Outline.body(
            CGRect(x: left, y: top, width: right - left, height: bottom - top), radius: Self.height / 2 + fat, rx: rx, ry: ry, up: up)
        let orb = outline.copy(using: &shrink) ?? outline
        var shape = orb, edge = up ? frame.minY : frame.maxY
        var last: Drop?
        for drop in drops {
            // What falls from a drop has its own thread to it.
            let isPair = last != nil && (drop.under === last || last?.under === drop)
            let skin = drop.arrange()
            let neck = Motion.still || isPair ? nil : Outline.neck(from: middle.x, edge: edge, to: drop.frame, up: up, gap: Drop.gap)
            last = drop
            if let neck { shape = shape.union(neck) }
            if neck != nil || shape.boundingBoxOfPath.intersects(drop.frame) {
                shape = shape.union(skin)
            } else {
                let both = CGMutablePath()
                both.addPath(shape); both.addPath(skin)
                shape = both
            }
            if drop.isLive { edge = drop.far }
        }
        for drop in drops {
            if let other = drop.under, !other.isGone, let web = Outline.web(other.frame, drop.frame, radius: Drop.radius) { shape = shape.union(web) }
            if let bud = drop.page.bud, bud.isOut, let web = Outline.web(drop.frame, bud.place, radius: Drop.radius) { shape = shape.union(web) }
        }
        skin.show(shape, orb: orb, lit: s.edge.x.clamped(0, 1))
        world.alphaValue = 1 - gone

        // What the body holds.
        body.frame = NSRect(x: at.x, y: at.y, width: frame.width, height: Self.height)
        body.layer?.sublayerTransform = Self.scale(scale, around: Self.height / 2)
        mic.setFrameOrigin(NSPoint(x: s.micX.x - MicGlyph.side / 2, y: s.micY.x - MicGlyph.side / 2))
        mic.shown = .init(
            scale: s.micSize.x, disc: s.disc.x, slash: s.slash.x, lit: s.lit.x, hearing: s.hearing.x, swell: s.swell.x, on: micState != .off)
        micKeys.frame = NSRect(x: s.micX.x - 22, y: 25 - (1 - s.keys.x) * 9, width: 44, height: 14)
        micKeys.alphaValue = s.keys.x.clamped(0, 1)
        let spoken = frame.width - Self.wordsX - 8
        words.place(at: NSPoint(x: Self.wordsX - (1 - s.words.x) * 10, y: 0), room: spoken)
        words.alphaValue = s.words.x.clamped(0, 1)
        for (old, alpha) in fading {
            old.place(at: NSPoint(x: Self.wordsX, y: -7 * (1 - alpha.x)), room: spoken)
            old.alphaValue = alpha.x.clamped(0, 1)
        }
        let shows = s.stop.x.clamped(0, 1)
        stop.setFrameOrigin(NSPoint(x: s.w.x - Self.pad - StopGlyph.side, y: (Self.height - StopGlyph.side) / 2))
        stop.alphaValue = shows * ramp(s.w.x, 100, 140)
        stop.isHidden = stop.alphaValue < 0.02
        let room = max(0, s.w.x - Self.pad - shows * Self.stopRoom - Self.fieldX), tall = max(0, s.tall.x)
        // It grows away from the first line, like the body.
        field.frame = NSRect(x: Self.fieldX, y: 8 - (up ? tall : 0), width: room, height: RequestField.height + tall)
        field.alphaValue = s.field.x.clamped(0, 1) * ramp(room, 4, 20)
        field.isHidden = field.alphaValue < 0.02
        field.layer?.backgroundColor = NSColor(white: 1, alpha: s.glow.x).cgColor
        if !field.isHidden { field.arrange(typing: typing) }

        let sheet = max(0, frame.height - Self.height - tall)
        history.isHidden = !listed && sheet < 3
        history.frame = NSRect(x: 0, y: up ? Self.height - frame.height : Self.height + tall, width: frame.width, height: sheet)
        history.layer?.cornerRadius = min(Self.height / 2, sheet / 2)
        if !history.isHidden { history.arrange(width: openWidth) }
    }

    /// Around the middle of the sphere, wherever AppKit anchors the layer.
    private static func scale(_ k: CGFloat, around c: CGFloat) -> CATransform3D {
        CATransform3DTranslate(CATransform3DScale(CATransform3DMakeTranslation(c, c, 0), k, k, 1), -c, -c, 0)
    }

    /// The window has room for where things are and where they go. It shrinks only once they are there, and stays still while
    /// they move: moved together, they would reach the screen on different frames.
    private func fitWindow(_ frame: CGRect) {
        let goal = CGRect(x: s.x.to, y: s.y.to + (opensUp ? Self.height - s.h.to : 0), width: s.w.to, height: s.h.to)
        let reach = drops.reduce(frame.union(goal)) { $0.union($1.reach) }.insetBy(dx: -Skin.shadow - 12, dy: -Skin.shadow - 12)
        var window = NSRect(x: screenFrame.minX + reach.minX, y: screenFrame.maxY - reach.maxY, width: reach.width, height: reach.height).integral
        if dragStart != nil { window = screenFrame }
        if moves, screenFrame.intersects(panel.frame) { window = window.union(panel.frame) }
        if panel.frame != window { panel.setFrame(window, display: false) }
        let place = NSRect(x: screenFrame.minX - window.minX, y: window.maxY - screenFrame.maxY, width: screenFrame.width, height: screenFrame.height)
        if world.frame != place { world.frame = place; skin.frame = world.bounds }
        // A question must show over the menu it is about.
        let level: NSWindow.Level = drops.contains { $0.asks && $0.isLive } ? .screenSaver : .statusBar
        if panel.level != level { panel.level = level }
    }

    /// Geometry, for checking the layout (hover://orbdebug).
    func debugInfo() -> [String: Any] {
        func r(_ v: CGRect) -> String { "\(Int(v.minX)),\(Int(v.minY)) \(Int(v.width))x\(Int(v.height))" }
        return [
            "panel": r(panel.frame), "body": r(bodyFrame), "state": state.rawValue, "opened": opened, "typing": typing, "listed": listed,
            "stop": !stop.isHidden,
            "drops": drops.map { r($0.frame) }, "moving": awake, "clickThrough": panel.ignoresMouseEvents,
        ]
    }
}

/// Over every app. It takes the keyboard only while the user types in the field, and never a click of the agent.
private final class OrbPanel: NSPanel {
    var takesKeys = false

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .statusBar
        isOpaque = false; backgroundColor = .clear; hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }
    override var canBecomeKey: Bool { takesKeys }
    override var canBecomeMain: Bool { false }
    override func sendEvent(_ event: NSEvent) {
        if event.isAgents, [.leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp].contains(event.type) { return }
        super.sendEvent(event)
    }
}

/// Asks the orb what is at a point, in its first subview: views reach past the ones that hold them.
private final class OrbRoot: NSView {
    var find: ((NSPoint) -> NSView?)?
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let world = subviews.first else { return nil }
        return find?(world.convert(convert(point, from: superview), from: self))
    }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
