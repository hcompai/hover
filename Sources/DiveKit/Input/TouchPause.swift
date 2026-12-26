import AppKit

/// "When I touch the pad, it pauses": unless `touchPauses` is off, taking the trackpad, the mouse or the keys stops Hover at once.
/// It goes on by itself once they have been left alone for `quiet` seconds, from a new look at the screen: what Holo had
/// chosen before is not done. A pause answers nothing: a question or a countdown still needs its own yes.
///
/// Off, the user's input delays the next action and skips the rest of the one under way (`Executor.waitForQuiet`).
@MainActor final class TouchPause {
    enum Mode: Equatable {
        case off
        /// What `TouchFilter` counts: a movement, a scroll, a pinch, a click, a key.
        case movement
        /// Also a finger that lands on the trackpad and stays still (`FingerTap`).
        case contact

        /// On unless the user turned it off.
        init(_ setting: String?) {
            switch setting?.lowercased() {
            case "touch": self = .contact
            case "0", "no", "false", "off": self = .off
            default: self = .movement
            }
        }
    }

    var mode: Mode
    var quiet: TimeInterval
    /// The pause began (true), or it is over (false).
    var onChange: ((Bool) -> Void)?
    /// The user holds a button: they have not let go, even if nothing moves. A self-test sets its own.
    var holdsButton: () -> Bool = { NSEvent.pressedMouseButtons != 0 }
    /// A password field has the focus. macOS hides its keys from Hover: the user types, and seems to have let go. A self-test sets its own.
    var typesPassword: () -> Bool = { FieldText.awaitsPassword() }
    /// How long a password field makes a pause last, at most: one left open does not block the task.
    var passwordTime: TimeInterval = 60

    private weak var input: InputDriver?
    private(set) var paused = false {
        didSet {
            guard paused != oldValue else { return }
            input?.halted = paused
            onChange?(paused)
        }
    }
    /// Every input that counted so far: an action chosen at another count was chosen before the user's hand.
    private(set) var count = 0
    private var excused = 0
    private var until: TimeInterval = 0
    private var touchedAt: TimeInterval = 0
    private var answeredAt = -Double.infinity

    init(input: InputDriver, mode: Mode = .init(Preferences.touchPauses), quiet: TimeInterval = Preferences.touchResume) {
        self.input = input
        self.mode = mode
        self.quiet = quiet
    }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// The user's input, already found to be meant. True: it pauses the task.
    @discardableResult func touched(moving: Bool = false) -> Bool {
        // Just after a yes: the pointer leaves the button, and the click or the key that said it may still be on its way here.
        guard mode != .off, now - answeredAt > (moving ? 1 : 0.15) else { return false }
        count &+= 1
        touchedAt = now
        until = now + quiet
        guard !paused else { return true }
        paused = true
        Task { [weak self] in
            while let self, self.paused {
                var left = self.until - self.now
                if left <= 0, self.now - self.touchedAt < self.passwordTime, self.typesPassword() {
                    left = min(self.quiet, 0.5)
                    self.until = self.now + left  // once the field is closed, a moment more
                }
                if left <= 0, !self.holdsButton() { self.paused = false; return }
                try? await Task.sleep(nanoseconds: UInt64(max(0.05, left) * 1e9))
            }
        }
        return true
    }

    /// Waits until the user has let go, or the task is stopped.
    func over() async {
        while paused, !Task.isCancelled { try? await Task.sleep(nanoseconds: 40_000_000) }
    }

    /// Before an action chosen when `count` was `chosen`: it waits, and is dropped if the user has acted since.
    func passed(since chosen: Int) async throws {
        await over()
        try Task.checkCancellation()
        if acted(since: chosen) { throw InputError(InputDriver.interrupted) }
    }

    /// Whether the user has taken over since `count` was `chosen`.
    func acted(since chosen: Int) -> Bool { count > max(chosen, excused) }

    /// The user has just said yes with that hand: what brought the pointer to the button, and takes it away, is not a takeover.
    func answered() {
        excused = count
        answeredAt = now
        paused = false
    }

    static let note = "The user used the mouse or keyboard; re-check the screen."
    static let notDone = "Not done: the user took the mouse or keyboard. Look at the new screen before acting again."
}

#if !os(Windows)
    /// Fingers that land on the trackpad, moving or not. macOS sends a gesture event for touches, and `NSEvent.allTouches` reads them
    /// on an event tap that only listens: public API, with the Accessibility access Hover already has.
    @MainActor final class FingerTap {
        private let landed: () -> Void
        private var tap: CFMachPort?
        private var source: CFRunLoopSource?

        /// Nil when macOS refuses the tap.
        init?(landed: @escaping () -> Void) {
            self.landed = landed
            let tap = CGEvent.tapCreate(
                tap: .cghidEventTap, place: .headInsertEventTap, options: .listenOnly,
                eventsOfInterest: NSEvent.EventTypeMask.gesture.rawValue,
                callback: { _, type, event, me in
                    if let me { MainActor.assumeIsolated { Unmanaged<FingerTap>.fromOpaque(me).takeUnretainedValue().received(type, event) } }
                    return Unmanaged.passUnretained(event)
                }, userInfo: Unmanaged.passUnretained(self).toOpaque())
            guard let tap else { return nil }
            self.tap = tap
            source = CFMachPortCreateRunLoopSource(nil, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }

        private func received(_ type: CGEventType, _ event: CGEvent) {
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            } else if let touches = NSEvent(cgEvent: event)?.allTouches(), Self.lands(touches.map { ($0.phase, $0.isResting) }) {
                landed()
            }
        }

        /// A finger that has just come down. One that macOS takes for a thumb or a palm at rest is not, nor one that was there before.
        static func lands(_ touches: [(phase: NSTouch.Phase, resting: Bool)]) -> Bool {
            touches.contains { $0.phase == .began && !$0.resting }
        }

        /// To call before letting it go: the tap keeps no reference to it.
        func stop() {
            if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
            if let tap { CFMachPortInvalidate(tap) }
            source = nil; tap = nil
        }
    }
#endif
