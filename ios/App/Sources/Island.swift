import ActivityKit
import Foundation

/// One Live Activity while Hover is on.
@MainActor final class Island {
    private var activity: Activity<HoverActivity>?
    private(set) var state = HoverActivity.ContentState()
    private var sending: Task<Void, Never>?
    /// When it last opened by itself: it then covers the buttons at the top of the screen.
    static var opened = Date.distantPast

    /// True once for each time it opened.
    static func covers() -> Bool { defer { opened = .distantPast }; return Date().timeIntervalSince(opened) < 8 }

    func open() {
        guard activity == nil, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        // What a crash left behind.
        for old in Activity<HoverActivity>.activities { Task { await old.end(nil, dismissalPolicy: .immediate) } }
        activity = try? Activity.request(attributes: HoverActivity(), content: .init(state: state, staleDate: nil))
    }

    /// `loud` opens the island for a moment: a question, an answer.
    func show(_ next: HoverActivity.ContentState, loud: Bool = false) {
        guard next != state else { return }
        state = next
        guard let activity else { return }
        let before = sending
        sending = Task {
            await before?.value
            let alert = loud ? AlertConfiguration(title: "Hover", body: "\(next.text)", sound: .default) : nil
            await activity.update(.init(state: next, staleDate: nil), alertConfiguration: alert)
            if loud { Self.opened = Date() }
        }
    }

    func close() {
        guard let activity else { return }
        self.activity = nil; state = .init()
        let before = sending
        Task {
            await before?.value; await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}
