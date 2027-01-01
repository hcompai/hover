import ActivityKit
import AppIntents
import Foundation

/// What the Dynamic Island shows.
struct HoverActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Phase: String, Codable, Hashable { case ready, hearing, working, asking, done, problem, pairing }
        var phase = Phase.ready
        var text = ""
        /// The question the buttons answer. An older island cannot answer a newer question.
        var question: UUID?
        var yes = "Yes", no = "No"
    }
}

/// The buttons of the island run inside the app, which sets what they do.
@MainActor enum IslandActions {
    static var talk: () -> Bool = { false }
    static var stop: () -> Void = {}
    static var answer: (UUID, Bool) -> Void = { _, _ in }
}

struct TalkIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Talk to Hover"
    static let description = IntentDescription("Hover listens to your next sentence.")
    struct NotOn: Error, CustomLocalizedStringResourceConvertible { var localizedStringResource: LocalizedStringResource { "Open Hover and tap Start first." } }
    func perform() async throws -> some IntentResult {
        guard await IslandActions.talk() else { throw NotOn() }
        return .result()
    }
}

struct StopIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop Hover"
    func perform() async throws -> some IntentResult { await IslandActions.stop(); return .result() }
}

struct AnswerIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Answer Hover"
    static let isDiscoverable = false
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresAuthentication
    @Parameter(title: "Question") var question: String
    @Parameter(title: "Yes") var yes: Bool
    init() {}
    init(_ question: UUID, _ yes: Bool) { self.question = question.uuidString; self.yes = yes }
    func perform() async throws -> some IntentResult {
        if let id = UUID(uuidString: question) { await IslandActions.answer(id, yes) }
        return .result()
    }
}
