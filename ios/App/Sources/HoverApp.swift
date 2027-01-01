import SwiftUI

@main struct HoverApp: App {
    @State private var session = Session.shared
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            Root().environment(session).preferredColorScheme(.light)
                .onChange(of: phase) { if phase == .active { session.refresh() } }
        }
    }
}
