import AppKit

public struct LineResult: CustomStringConvertible, Sendable {
    public let line: String
    public let ok: Bool
    public let note: String?
    public var description: String { (ok ? "✓ " : "✗ ") + line + (note.map { " → " + $0 } ?? "") }
}

public struct BatchResult: Sendable {
    var fieldStatus: WriteEvidence.Status?
    public var results: [LineResult] = []
    public var finished: String?
    public var said: [String] = []
    public var touchedDesktop = false
    public var failed: Bool { results.contains { !$0.ok } }
    /// Why the first line that failed did.
    var failure: String? { results.first { !$0.ok }?.note }
    public var report: String { results.map(\.description).joined(separator: "\n") }
}

/// A drawing mapped to desktop points, for the overlay (never captured).
public enum InkEvent: Sendable {
    public enum Shape: Sendable {
        case rect(CGRect)
        case circle(center: CGPoint, radius: CGFloat)
        case line(CGPoint, CGPoint)
        case arrow(CGPoint, CGPoint)
        case label(CGPoint, String)
    }
    case add(Shape, color: String, id: String?)
    case clear(id: String?)
}

/// Runs command lines against the desktop. Semantics: lines run in order,
/// the first failure skips the rest and releases everything held, and user input
/// interrupts the batch.
@MainActor public final class Executor {
    public let input: InputDriver
    public var log: TaskLog?
    /// Status line for the HUD.
    public var onStatus: ((String) -> Void)?
    /// `say` lines, shown in the caption bubble.
    public var onSay: ((String) -> Void)?
    /// `confirm`: asks TEXT at a desktop point, and waits for the answer. False unless the user agreed.
    public var onConfirm: ((String, CGPoint) async -> Bool)?
    /// Drawings for the user only.
    public var onInk: ((InkEvent) -> Void)?
    /// Set by the takeover monitor when the user clicks or types.
    public var userInterrupted = false
    /// Grid point of the last click/drag/scroll — where keyboard input most likely lands.
    public internal(set) var focus: (x: Double, y: Double)?
    /// Background mode: the app Hover works in while the user keeps their screen (`Background.swift`).
    /// Nil: the real pointer and keyboard, in whatever app is in front.
    public var background: BackgroundTarget?
    /// Background mode: the field the last click focused (typing goes there).
    var backgroundField: AXElement?
    /// The list of choices the last background click read: the text that follows picks one. No choices: a button of the page.
    var backgroundList: (element: AXElement, choices: [String]?)?
    /// The search of a page that cmd+f opened: the words that follow are looked for in the page.
    var backgroundSearch: PageSearch?
    /// Recently executed lines, for the "Confirmed commands" context.
    public private(set) var confirmed: [String] = []

    public init(input: InputDriver? = nil) {
        let input = input ?? InputDriver()
        self.input = input
        pause = TouchPause(input: input)
    }

    /// The user's hand stops the task (`touchPauses`).
    let pause: TouchPause
    /// The user's input during a task: unless `touchPauses` is off, Hover stops now.
    func takeOver(moving: Bool) {
        let before = pause.paused
        guard pause.touched(moving: moving) else { return }
        userInterrupted = true
        if !before { log?.event("touchPause") }
    }
    /// The user said yes with their own hand: that was not a takeover.
    func agreed() {
        userInterrupted = false
        if pause.mode != .off { pause.answered() }
    }

    // MARK: quiet periods
    //  • after you move the mouse: extra time before clicks and drag starts can resume
    //  • after you click, drag, or scroll: extra time before any command can resume
    //  • after key or modifier input: extra time before keyboard commands, clicks, and drag starts

    public enum UserActivity: Sendable { case pointer, button, key }
    public struct QuietPeriods: Sendable {
        public var pointer = 0.5, button = 1.0, key = 0.8
        public init() {}
    }
    public var quiet = QuietPeriods()
    private var lastPointer = -Double.infinity, lastButton = -Double.infinity, lastKey = -Double.infinity

    /// The user clicked or dragged during the current task (their own changes must not be undone).
    public var userTouched = false
    let tabs = TabFinder()
    /// The user asked for a new tab: an open one is not used instead.
    var wantsNewTab = false

    /// The user started speaking: actions wait until their words are known. The wait is short
    /// (2.5 s) unless words keep coming (`extendVoiceHold`), and never longer than 10 s: a voice
    /// that says nothing usable does not freeze the agent.
    private var voiceHoldUntil = -Double.infinity
    private var voiceHoldStarted = 0.0
    public func holdForVoice(_ on: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        voiceHoldStarted = now
        voiceHoldUntil = on ? now + 2.5 : -Double.infinity
    }
    public func extendVoiceHold() {
        let now = ProcessInfo.processInfo.systemUptime
        guard voiceHoldUntil > now else { return }
        voiceHoldUntil = min(voiceHoldStarted + 10, now + 3)
    }
    public var heldForVoice: Bool { voiceHoldUntil > ProcessInfo.processInfo.systemUptime }

    /// The user's clicks and keys so far.
    private(set) var userActs = 0

    public func noteUser(_ activity: UserActivity) {
        if activity == .button { userTouched = true }
        if activity != .pointer { userActs &+= 1 }
        if activity != .pointer { pageClick = nil }
        if activity != .pointer { clipboard.userActed() }
        let now = ProcessInfo.processInfo.systemUptime
        switch activity {
        case .pointer: lastPointer = now
        case .button: lastButton = now
        case .key: lastKey = now
        }
    }

    private func quietUntil(_ command: Command) -> Double {
        let clicks: Bool, keys: Bool
        switch command {
        case .click, .drag: clicks = true; keys = false
        case .hold(let what): clicks = Command.Button(rawValue: what) != nil; keys = !clicks
        case .type, .typeReplacing, .typeAppending, .press, .url: clicks = false; keys = true
        default: clicks = false; keys = false
        }
        var until = max(lastButton + quiet.button, voiceHoldUntil)
        if clicks { until = max(until, lastPointer + quiet.pointer) }
        if clicks || keys { until = max(until, lastKey + quiet.key) }
        return until
    }

    static let spokenOver = "Not done: the user spoke before it. Follow their latest words."
    /// An action that waited while the user spoke is dropped when their words were for Hover: it was chosen before
    /// them ("cmd+z", sent after "just write three paragraphs", closed the document).
    nonisolated static func outdated(heldForVoice: Bool, interruptedBefore: Bool, now interrupted: Bool) -> Bool {
        heldForVoice && interrupted && !interruptedBefore
    }

    /// Waits until the user has been quiet long enough for this command (up to 20 s).
    func waitForQuiet(_ command: Command) async throws {
        // In the background the user's own clicks and keys go to their app: only those in the app worked in count (`TouchPause`).
        guard command.waitsForUser, background == nil else { return }
        let deadline = ProcessInfo.processInfo.systemUptime + 20
        let interrupted = userInterrupted
        var held = false
        while true {
            held = held || heldForVoice
            if Self.outdated(heldForVoice: held, interruptedBefore: interrupted, now: userInterrupted) { throw InputError(Self.spokenOver) }
            let now = ProcessInfo.processInfo.systemUptime
            let until = quietUntil(command)
            if until <= now { return }
            if now > deadline || Task.isCancelled { throw InputError("Blocked or interrupted by user input.") }
            try? await Task.sleep(nanoseconds: UInt64(min(0.2, until - now) * 1e9))
        }
    }

    /// Why a line of a script must not run. An agent step has its own checks.
    var refusal: ((String) async -> String?)?
    /// Where the sound plays now. A self-test sets its own.
    var soundOutput: () -> SoundOutput? = { DefaultSoundOutput() }
    /// For the self-tests: takes every line instead of the Mac.
    var standIn: ((String) -> Void)?

    public func run(_ lines: [String], on frame: Frame, step: Int) async -> BatchResult {
        await run(lines, on: frame, step: step, witness: nil)
    }

    func run(
        _ lines: [String], on frame: Frame, step: Int, witness: ClickWitness?,
        edit: FieldText.Intent? = nil
    ) async -> BatchResult {
        var batch = BatchResult()
        // Step 0 is a command in the user's own words, not chosen from a screen: a pause only delays it.
        let chosen = step == 0 ? .max : pause.count
        /// Whether the text of this write is still in its field, for the Return that follows.
        var holds: (() -> Bool)?
        var skipping = false
        func skipRest() {
            skipping = true
            if input.holdsAnything { input.releaseAll() }
        }
        for line in lines {
            if Task.isCancelled { break }
            guard let parsed = CommandParser.parse(line) else { continue }
            if skipping { batch.results.append(.init(line: line, ok: false, note: "skipped")); continue }
            switch parsed {
            case .failure(let error):
                batch.results.append(.init(line: line, ok: false, note: error.message)); skipRest()
                log?.event("command", metrics: .init(step: step, ms: 0, ok: false), debug: ["line": line, "note": error.message])
            case .success(.ignored):
                batch.results.append(.init(line: line, ok: false, note: "not a command; ignored"))
            case .success(let command):
                onStatus?(line)
                let started = Date()
                if let standIn {
                    standIn(line)
                    batch.touchedDesktop = batch.touchedDesktop || command.touchesDesktop
                    batch.results.append(.init(line: line, ok: true, note: nil))
                    continue
                }
                do {
                    try await waitForQuiet(command)
                    if command.waitsForUser { try await pause.passed(since: chosen) }
                    if let why = await refusal?(line) { throw InputError(why) }
                    try Task.checkCancellation()
                    if let reached = InputDriver.reached { reached(line); throw InputError("a self-test") }
                    let note: String?
                    if let edit,
                        let page = try await PageEdit.prepare(
                            command, intent: edit, click: pageClick, log: { [log] in log?.event("pageFocus", $0.merging(["step": step]) { a, _ in a }) })
                    {
                        try await apply(page, batch: &batch)
                        batch.fieldStatus = .unavailable
                        note = PageEdit.typed
                    } else if let edit, let date = try await DateField.prepare(command, intent: edit) {
                        let (status, held) = try await apply(date, batch: &batch)
                        batch.fieldStatus = status
                        guard status == .matched || (status == .unavailable && !edit.submit) else { throw InputError(status.rawValue + " " + held) }
                        holds = { date.readback() == .matched }
                        note = status.rawValue + " " + held
                    } else if let edit, let target = try FieldText.BoundEdit.prepare(command, intent: edit) {
                        holds = { target.readback() == .matched }
                        let status = try await apply(target, batch: &batch)
                        batch.fieldStatus = status
                        guard status == .matched || (status == .unavailable && !edit.submit) else {
                            throw InputError(status.rawValue)
                        }
                        note = status.rawValue
                    } else {
                        if let edit, edit.submit, case .press = command {
                            guard !userInterrupted, !heldForVoice, holds?() == true else {
                                batch.fieldStatus = .changedTarget
                                throw InputError("Submission withheld. Recheck the field and value.")
                            }
                        }
                        note = try await execute(command, frame: frame, batch: &batch, witness: witness)
                    }
                    batch.results.append(.init(line: line, ok: true, note: note))
                    if command.touchesDesktop { batch.touchedDesktop = true }
                    trackPage(command, witness: witness)
                    remember(line)
                } catch {
                    batch.results.append(.init(line: line, ok: false, note: "\(error)")); skipRest()
                }
                log?.event(
                    "command", metrics: .init(step: step, ms: Int(Date().timeIntervalSince(started) * 1000), ok: batch.results.last!.ok),
                    debug: ["line": line, "note": batch.results.last!.note ?? ""], command: command)
                if batch.finished != nil { return batch }
                if userInterrupted && !skipping {
                    skipRest()
                    batch.results.append(.init(line: "(remaining commands)", ok: false, note: "Blocked or interrupted by user input."))
                }
            }
        }
        if skipping, batch.results.contains(where: { $0.note == "skipped" }) {
            batch.results.append(
                .init(
                    line: "(rest of reply)", ok: false,
                    note: "The rest of the reply was skipped. All held keys, modifiers, and mouse buttons were released."))
        }
        return batch
    }

    private func apply(_ edit: FieldText.BoundEdit, batch: inout BatchResult) async throws -> WriteEvidence.Status {
        func validate() throws {
            try Task.checkCancellation()
            guard !userInterrupted, !heldForVoice, edit.isCurrent() else {
                throw InputError(WriteEvidence.Status.changedTarget.rawValue)
            }
        }
        try validate()
        if !edit.alreadySet {
            switch edit.mode {
            case .replace: await FieldText.selectAll(input: input)
            case .append: await FieldText.caretToEnd(input: input)
            case .insert: break
            }
            try validate()
            // An unconfirmed write may still have changed the document.
            batch.touchedDesktop = true
            if edit.text.isEmpty && edit.mode == .replace {
                try await input.press(["delete"])
            } else {
                try await input.type(edit.text, lineBreak: edit.lineBreak, checking: validate)
            }
        }
        return try await edit.settledStatus()
    }

    /// A date or a time in a page's own field for it (DateField): how it ended, and what the field has now.
    private func apply(_ date: DateField, batch: inout BatchResult) async throws -> (WriteEvidence.Status, String) {
        batch.touchedDesktop = true
        try await date.type(with: input) {
            try Task.checkCancellation()
            guard !userInterrupted, !heldForVoice, date.isCurrent() else { throw InputError(WriteEvidence.Status.changedTarget.rawValue) }
        }
        return try await date.settledStatus()
    }

    /// Text for a page that cannot be read back (PageEdit).
    private func apply(_ page: PageEdit, batch: inout BatchResult) async throws {
        func validate() throws {
            try Task.checkCancellation()
            guard !userInterrupted, !heldForVoice, page.isCurrent() else {
                throw InputError(WriteEvidence.Status.changedTarget.rawValue)
            }
        }
        try validate()
        if PageEdit.repeats(page.text, last: lastUnread) { lastUnread = nil; throw InputError(PageEdit.again) }
        lastUnread = page.text
        batch.touchedDesktop = true
        if page.append { try await input.press(["cmd", "down"]) }
        if page.replace { try await input.press(["cmd", "a"]) }
        // By the page's title: the element that takes the keys says nothing about the text.
        let lineBreak = LineBreak.kind(of: nil, app: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        try await input.type(page.text, lineBreak: lineBreak, checking: validate)
    }

    /// Hover's last click in a page, for text that no readable field takes. Forgotten as soon as
    /// something else can have moved the focus: an address, a shortcut, a button, the user.
    private var pageClick: PageEdit.Click? { didSet { FieldText.clicked = pageClick?.point } }
    /// The last text typed that could not be read back.
    var lastUnread: String?
    private func trackPage(_ command: Command, witness: ClickWitness?) {
        guard background == nil else { pageClick = nil; return }
        switch command {
        case .click(_, _, let button, _, let holding):
            pageClick = nil
            guard button == .left, holding.isEmpty, let app = NSWorkspace.shared.frontmostApplication, Browser.frontmostIsBrowser || WebShell.of(app) != nil,
                witness.map({ AXTarget.textRoles.contains($0.identity.role) }) ?? true
            else { return }
            let root = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(root, 0.045)
            pageClick = .init(pid: app.processIdentifier, window: AXRead.node(root, kAXFocusedWindowAttribute), point: input.pointer)
        case .press(let keys, _):
            if !PageEdit.keepsFocus(keys) { pageClick = nil }
        case .open, .url, .hold, .display:
            pageClick = nil
        default: break
        }
    }

    /// The key between the lines of `text` in the field that has the focus.
    private func lineBreak(in text: String) -> LineBreak {
        guard text.contains(where: \.isNewline) else { return .full }
        return .kind(of: FieldText.focusedField(), app: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    }

    private func remember(_ line: String) {
        confirmed.append(line)
        if confirmed.count > 12 { confirmed.removeFirst(confirmed.count - 12) }
    }

    /// A tab this task opened (addresses go there, not into the user's tab).
    public var openedTab = false

    /// A link to an app rather than a web page: a scheme that is not the web's.
    static func appLink(_ address: String) -> URL? {
        let t = address.trimmingCharacters(in: .whitespaces)
        guard let colon = t.firstIndex(of: ":") else { return nil }
        let scheme = t[..<colon].lowercased()
        guard scheme.count >= 3, scheme.allSatisfy({ $0.isLetter || $0.isNumber || "+.-".contains($0) }),
            !["http", "https", "file", "about", "chrome", "data", "javascript", "localhost"].contains(scheme),
            !t[t.index(after: colon)...].hasPrefix("//www.")
        else { return nil }
        let encoded = t.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: " "))) ?? t
        return URL(string: encoded)
    }

    /// After typing: what the focused field holds now, read back in a few ms, so Holo sees at once whether its
    /// text replaced, was added to, or missed what was there (instead of finding out a screenshot or two later).
    @MainActor static func fieldReport(_ before: String?) -> String? {
        guard let value = FieldText.focusedValue() else { return before }
        let shown = value.count > 140 ? String(value.prefix(140)) + "…" : value
        return (before.map { $0 + "; " } ?? "") + "the field now holds “\(shown.replacingOccurrences(of: "\n", with: " ⏎ "))”"
    }

    public func reset() {
        beginRequest()
        confirmed.removeAll(); background = nil
        refusal = nil
        pageClick = nil
        clipboard.reset(); mayPaste = false
        input.releaseAll()
        onInk?(.clear(id: nil))
    }

    /// Forgets what belongs to the request before. A voice session makes many without `reset`.
    func beginRequest() {
        focus = nil; userInterrupted = false; openedTab = false
        backgroundField = nil; backgroundList = nil; backgroundSearch = nil
        lastUnread = nil; confirmedPaste = nil
    }

    /// An address is never typed into a private window or over a page hidden from Holo: a new ordinary window takes it. When none comes to the
    /// front, nothing is typed and Holo tells the user. True: a new window is in front.
    static func leavesHidden(_ front: () -> String?, pause: Double = 0.1, open: () async throws -> Void) async throws -> Bool {
        guard let hidden = front() else { return false }
        try await open()
        for _ in 0..<30 {
            try await Task.sleep(nanoseconds: UInt64(pause * 1e9))
            if front() == nil { return true }
        }
        throw InputError("\(hidden) is in front, hidden from you, and no ordinary window opened. Tell the user to open one for this.")
    }

    private func execute(_ command: Command, frame: Frame, batch: inout BatchResult, witness: ClickWitness?) async throws -> String? {
        if let target = background, command.touchesDesktop {
            return try await executeBehind(command, frame: frame, target: target, witness: witness)
        }
        clipboard.settleClick()
        switch command {
        case .type, .typeReplacing, .typeAppending, .press:
            if let why = Self.outOfReach(NSWorkspace.shared.frontmostApplication) { throw InputError(why) }
        default: break
        }
        switch command {
        case .open(let name):
            focus = nil
            return try await AppLauncher.open(name)
        case .url(let address):
            // An app link (spotify:search:…, slack://…, zoommtg://…) opens in its app.
            if let url = Self.appLink(address) {
                focus = nil
                guard NSWorkspace.shared.urlForApplication(toOpen: url) != nil else { return "✗ No app on this Mac opens \(url.scheme ?? "")" + " links." }
                NSWorkspace.shared.open(url)
                return "opened in \(NSWorkspace.shared.urlForApplication(toOpen: url).map { $0.deletingPathExtension().lastPathComponent } ?? "its app")"
            }
            // Already open in a tab: go there instead of opening it a second time.
            if Preferences.reuseTabs, !wantsNewTab, let browser = Browser.running(), await tabs.go(to: address, in: browser) {
                focus = nil
                return "went to the tab that is already open for it: check what it shows"
            }
            // macOS could hand the address to the browser's private window: bring the browser to the front instead, and go on as from there.
            if !Browser.frontmostIsBrowser, let browser = Browser.running(), HiddenWindows.hidesTop(of: browser) {
                browser.activate()
                for _ in 0..<20 where !Browser.frontmostIsBrowser { try await Task.sleep(nanoseconds: 50_000_000) }
                guard Browser.frontmostIsBrowser else { throw InputError("The browser did not come to the front. Open it first.") }
            }
            if Browser.frontmostIsBrowser,
                try await Self.leavesHidden({ HiddenWindows.front }, open: { try await input.press(["cmd", "n"]) })
            {
                openedTab = true
            }
            // Not in a browser: open the address in the user's own browser rather than typing it into this app.
            if !Browser.frontmostIsBrowser, let url = Browser.url(address) {
                focus = nil
                NSWorkspace.shared.open(url)
                return "opened in \(Browser.defaultName() ?? "the default browser")"
            }
            // The user's own tab stays as it was: the first address of a task opens a new tab.
            if !openedTab, Preferences.reuseTabs, let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier {
                // Unless Holo has just opened one itself, or to turn the map in front.
                openedTab =
                    await Task.detached(priority: .userInitiated) {
                        let page = BrowserTabs.page(in: pid)
                        return page.map(BrowserTabs.isBlank) ?? false || MapView.replaces(page, with: address)
                    }.value
            }
            if !openedTab { try await input.press(["cmd", "t"]); openedTab = true; try? await Task.sleep(nanoseconds: 120_000_000) }
            let browser = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let undisturbed = {
                guard !self.userInterrupted, !self.heldForVoice, NSWorkspace.shared.frontmostApplication?.processIdentifier == browser else {
                    throw InputError("Interrupted before the address was entered.")
                }
            }
            try await input.press(["cmd", "l"])
            try? await Task.sleep(nanoseconds: 150_000_000)
            try undisturbed()
            try await input.press(["cmd", "a"])
            try await input.type(address, lineBreak: .full, checking: undisturbed)
            try undisturbed()
            try await input.press(["return"])
            return NSWorkspace.shared.frontmostApplication?.localizedName.map { "sent to \($0)" }
        case .click(let x, let y, let button, let count, let holding):
            if let x, let y {
                let p = frame.point(x, y)
                try refuseOwnWindow(at: p)
                clipboard.willClick()
                if let witness {
                    try await input.checkedClick(p, button: button, count: count, holding: holding) { actual in
                        try await witness.validate(at: actual)
                        guard !self.userInterrupted, !self.heldForVoice else { throw InputError("Interrupted during target validation.") }
                    }
                } else {
                    try await input.checkedClick(p, button: button, count: count, holding: holding) { actual in
                        guard !self.userInterrupted, !self.heldForVoice, hypot(actual.x - p.x, actual.y - p.y) <= 3 else {
                            throw InputError("The user moved the pointer or spoke before the click.")
                        }
                    }
                }
                focus = (x, y)
            } else {
                try refuseOwnWindow(at: input.pointer)
                try await input.click(button: button, count: count, holding: holding)
                focus = frame.grid(input.pointer).map { (Double($0.x), Double($0.y)) }
            }
            return NSWorkspace.shared.frontmostApplication?.localizedName.map { "frontmost: \($0)" }
        case .move(let x, let y, let speed):
            await input.move(to: frame.point(x, y), speed: speed); return nil
        case .moveBy(let dx, let dy, let speed):
            let scale = frame.bounds.width / 1000, scaleY = frame.bounds.height / 1000
            let p = input.pointer
            let target = CGPoint(
                x: min(max(p.x + dx * scale, frame.bounds.minX), frame.bounds.maxX - 1),
                y: min(max(p.y + dy * scaleY, frame.bounds.minY), frame.bounds.maxY - 1))
            await input.move(to: target, speed: speed); return nil
        case .drag(let x1, let y1, let x2, let y2):
            try await input.drag(from: frame.point(x1, y1), to: frame.point(x2, y2)); focus = (x2, y2); return nil
        case .scroll(let x, let y, let direction, let n):
            await input.scroll(at: frame.point(x, y), direction: direction, notches: n); focus = (x, y); return nil
        case .scrollBy(let dy, let dx):
            let asked = dy * frame.bounds.height / 1000
            let container = dy == 0 ? nil : ScrollArea.height(at: input.pointer, screenHeight: frame.bounds.height)
            let points = ScrollArea.capped(asked, container: container)
            await input.scroll(pixelsDown: points, right: dx * frame.bounds.width / 1000)
            return abs(points) < abs(asked) - 1 ? "scrolled \(Int(abs(points))) pt, most of the list under the pointer (a bigger scroll would skip rows)" : nil
        case .type(let text):
            // A search bar still holding an earlier query: its text is replaced, not added to.
            let replaced = await FieldText.prepareReplace(with: text, input: input)
            try await input.type(text, lineBreak: lineBreak(in: text))
            return Self.fieldReport(replaced.map { "replaced the field's previous text “\(String($0.prefix(40)))”" })
        case .typeReplacing(let text):
            await FieldText.selectAll(input: input)
            if text.isEmpty { try await input.press(["delete"]) } else { try await input.type(text, lineBreak: lineBreak(in: text)) }
            return Self.fieldReport(nil)
        case .typeAppending(let text):
            await FieldText.caretToEnd(input: input)
            try await input.type(text, lineBreak: lineBreak(in: text))
            return Self.fieldReport(nil)
        case .press(let keys, let count):
            if Clipboard.isPaste(keys, held: input.heldNames) { try await allowPaste() }
            let before = clipboard.count
            try await input.press(keys, count: count)
            if Clipboard.isCopy(keys) { await clipboard.copied(since: before) }
            return nil
        case .hold(let what):
            if Clipboard.isPaste([what], held: input.heldNames) { try await allowPaste() }
            try input.hold(what); return "held: \(input.heldDescription)"
        case .release:
            input.releaseAll(); return nil
        case .wait(let ms):
            try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000); return nil
        case .volume(let change):
            guard let output = soundOutput() else { throw InputError("This Mac has no sound output.") }
            return try await output.apply(change)
        case .display(let id):
            guard let d = ScreenCapture.displays().first(where: { $0.id == id }) else {
                throw InputError("No display \(id). Use an ID from the display list.")
            }
            await input.move(to: CGPoint(x: d.frame.midX, y: d.frame.midY))
            focus = nil
            return "the next screenshot shows display \(id)"
        case .confirm(_, let x, let y, let text):  // no time limit: the action waits for the user
            guard let onConfirm, await onConfirm(text, frame.point(x, y)) else {
                throw InputError("The user did not agree: \(text). Do not do it; ask what they want instead.")
            }
            agreed()  // their click or key was the answer
            return "the user agreed"
        case .ink(let ink):
            onInk?(.add(map(ink.shape, frame), color: ink.color, id: ink.id)); return nil
        case .inkClear(let id):
            onInk?(.clear(id: id)); return nil
        case .say(let text):
            batch.said.append(text); onSay?(text); return nil
        case .done(let summary):
            batch.finished = summary.isEmpty ? "Done" : summary; return nil
        case .ignored:
            return nil
        }
    }

    // MARK: pasting

    let clipboard = Clipboard()
    /// The user's words ask to paste what they copied themselves.
    var mayPaste = false
    /// Asks the user before a paste that may hold a password or a key. Without it, such a paste is refused.
    var onSecretPaste: ((String) async -> Bool)?

    /// The user's yes covers this content in this app.
    var confirmedPaste: (count: Int, app: pid_t?)?

    /// Throws unless the clipboard may go to the app in front: by ⌘V, or a click on a Paste control. True when the user
    /// was asked just now (their click may have closed a menu).
    @discardableResult func allowPaste() async throws -> Bool {
        clipboard.settleClick()
        let count = clipboard.count, app = NSWorkspace.shared.frontmostApplication
        let verdict = clipboard.verdict(asked: mayPaste)
        log?.event("paste", ["own": clipboard.isOwn, "asked": mayPaste, "verdict": "\(verdict)"])
        switch verdict {
        case .paste: return false
        case .refuse: throw InputError(Clipboard.refused)
        case .confirm:
            if let confirmedPaste, confirmedPaste == (count, app?.processIdentifier) { return false }
            let place = background?.name ?? app?.localizedName ?? "the app in front"
            let question = "Hover is about to paste the clipboard into \(place).\n\nIt looks like a password or a key."
            guard let onSecretPaste, await onSecretPaste(question) else { throw InputError(Clipboard.declined) }
            agreed()
            try Task.checkCancellation()
            guard clipboard.count == count, NSWorkspace.shared.frontmostApplication?.processIdentifier == app?.processIdentifier else {
                throw InputError("Not pasted: the clipboard or the app in front changed. Look at the new screen.")
            }
            confirmedPaste = (count, app?.processIdentifier)
            return true
        }
    }

    private func map(_ shape: Ink.Shape, _ frame: Frame) -> InkEvent.Shape {
        switch shape {
        case .rect(let x1, let y1, let x2, let y2):
            let a = frame.point(x1, y1), b = frame.point(x2, y2)
            return .rect(CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)))
        case .circle(let cx, let cy, let r):
            return .circle(center: frame.point(cx, cy), radius: r * frame.bounds.width / 1000)
        case .line(let x1, let y1, let x2, let y2): return .line(frame.point(x1, y1), frame.point(x2, y2))
        case .arrow(let x1, let y1, let x2, let y2): return .arrow(frame.point(x1, y1), frame.point(x2, y2))
        case .label(let x, let y, let text): return .label(frame.point(x, y), text)
        }
    }

    /// Why Hover can do nothing in an app: on Windows, what runs as administrator takes neither its clicks nor its keys, and says nothing.
    private static func outOfReach(_ app: NSRunningApplication?) -> String? {
        #if os(Windows)
            guard let app, app.outranksHover else { return nil }
            return "\(app.localizedName ?? "This app") runs as administrator, so Windows does not let you act in it. Tell the user to do this part."
        #else
            return nil
        #endif
    }

    private func refuseOwnWindow(at p: CGPoint) throws {
        if let why = unseen(at: p) { throw InputError(why) }
    }

    /// Why a point cannot be clicked: Hover's own panel would steal focus from the target app; a hidden window is not
    /// in the screenshot, so a click there would land on something Holo never saw.
    func unseen(at p: CGPoint) -> String? {
        let own = ProcessInfo.processInfo.processIdentifier
        let clickThrough = Set(NSApp?.windows.filter { $0.ignoresMouseEvents }.map { CGWindowID($0.windowNumber) } ?? [])
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for info in list {
            if let n = info[kCGWindowNumber as String] as? CGWindowID, clickThrough.contains(n) { continue }
            guard (info[kCGWindowLayer as String] as? Int ?? 0) < 1000,
                let b = info[kCGWindowBounds as String] as? [String: CGFloat],
                CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0).contains(p)
            else { continue }
            if info[kCGWindowOwnerPID as String] as? Int32 == own, (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.05 {
                return "That point is covered by Hover's own panel. Choose another point."
            }
            guard let pid = info[kCGWindowOwnerPID as String] as? Int32 else { return nil }
            // The Dock's window, or a notification's, covers the whole screen: it counts only where it shows something.
            if info[kCGWindowLayer as String] as? Int ?? 0 > 0, AXTarget.owner(at: p) != pid { continue }
            guard let app = NSRunningApplication(processIdentifier: pid) else { return nil }
            if let why = Self.outOfReach(app) { return why }
            if HiddenApps.hides(app.bundleIdentifier) {
                return
                    "That point is covered by \(app.localizedName ?? "an app") that the user keeps hidden from you. Choose another point, or open the app you need."
            }
            if let n = info[kCGWindowNumber as String] as? CGWindowID, HiddenWindows.look().hidden[n] != nil {
                return "That point is covered by a private or sensitive page, hidden from you. Choose another point, or tell the user to do this part."
            }
            return nil
        }
        return nil
    }
}
