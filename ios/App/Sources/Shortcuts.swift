import AppIntents

/// For the Action button, Siri and Shortcuts.
struct HoverShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: TalkIntent(), phrases: ["Talk to \(.applicationName)"], shortTitle: "Talk", systemImageName: "mic")
        AppShortcut(intent: StopIntent(), phrases: ["Stop \(.applicationName)"], shortTitle: "Stop", systemImageName: "stop")
    }
}
