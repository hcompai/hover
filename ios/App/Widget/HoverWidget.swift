import ActivityKit
import AlarmKit
import SwiftUI
import WidgetKit

@main struct HoverWidgets: WidgetBundle {
    var body: some Widget { HoverIsland(); AlarmIsland() }
}

/// A timer that Hover started.
struct AlarmIsland: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AlarmAttributes<HoverAlarm>.self) { context in
            HStack {
                Label("Timer", systemImage: "timer"); Spacer(); Left(mode: context.state.mode).font(.title2)
            }.padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Label("Timer", systemImage: "timer").foregroundStyle(context.attributes.tintColor) }
                DynamicIslandExpandedRegion(.trailing) { Left(mode: context.state.mode).font(.title2) }
            } compactLeading: {
                Image(systemName: "timer").foregroundStyle(context.attributes.tintColor)
            } compactTrailing: {
                Left(mode: context.state.mode).frame(maxWidth: 48)
            } minimal: {
                Image(systemName: "timer").foregroundStyle(context.attributes.tintColor)
            }
        }
    }

    struct Left: View {
        let mode: AlarmPresentationState.Mode
        var body: some View {
            Group {
                switch mode {
                case .countdown(let c): Text(timerInterval: Date.now...max(.now, c.fireDate), countsDown: true)
                case .paused(let p): Text(Duration.seconds(p.totalCountdownDuration - p.previouslyElapsedDuration), format: .time(pattern: .minuteSecond))
                default: Text("0:00")
                }
            }.monospacedDigit().multilineTextAlignment(.trailing)
        }
    }
}

private func say(_ english: String, _ french: String) -> String { Locale.current.language.languageCode == .french ? french : english }

extension HoverActivity.ContentState {
    fileprivate var pose: String {
        switch phase {
        case .ready, .pairing: "home"
        case .hearing: "listen"
        case .working: "work"
        case .asking, .problem: "ask"
        case .done: "cheer"
        }
    }
    /// Short enough to stand beside the camera.
    fileprivate var label: String {
        switch phase {
        case .ready: "Hover"
        case .hearing: say("Listening", "J’écoute")
        case .working: say("Working", "En cours")
        case .asking: say("OK?", "D’accord ?")
        case .done: say("Done", "Terminé")
        case .problem: say("Your turn", "À toi")
        case .pairing: "Code"
        }
    }
    fileprivate var line: String {
        if !text.isEmpty { return text }
        return switch phase {
        case .ready: say("Tap the mic and say what you need", "Touche le micro et dis ce qu’il te faut")
        case .hearing: say("Go ahead, I’m listening", "Vas-y, je t’écoute")
        default: say("One moment", "Un instant")
        }
    }
}

struct HoverIsland: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: HoverActivity.self) { context in
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Who(state: context.state); Spacer(); Act(state: context.state)
                }
                Message(state: context.state)
            }
            .padding(16).activityBackgroundTint(.sheet).activitySystemActionForegroundColor(.paper)
        } dynamicIsland: { context in
            DynamicIsland {
                // Beside the camera: who speaks, and the one thing to tap. Below: the words, on the whole width.
                DynamicIslandExpandedRegion(.leading) { Who(state: context.state).padding(.leading, 4) }
                DynamicIslandExpandedRegion(.trailing) { Act(state: context.state).padding(.trailing, 4) }
                DynamicIslandExpandedRegion(.bottom) { Message(state: context.state).padding(.horizontal, 6).padding(.top, 8).padding(.bottom, 4) }
            } compactLeading: {
                Face(pose: context.state.pose, size: 24).accessibilityLabel("Hover")
            } compactTrailing: {
                Sign(phase: context.state.phase)
            } minimal: {
                Face(pose: context.state.pose, size: 24).accessibilityLabel(context.state.label)
            }
            .keylineTint(.iris)
        }
    }
}

private struct Sign: View {
    let phase: HoverActivity.ContentState.Phase
    var body: some View {
        Image(systemName: name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.iris).accessibilityHidden(true)
    }
    private var name: String {
        switch phase {
        case .ready: "mic"
        case .hearing: "waveform"
        case .working: "ellipsis"
        case .asking: "questionmark"
        case .done: "checkmark"
        case .problem: "exclamationmark"
        case .pairing: "number"
        }
    }
}

private struct Face: View {
    let pose: String, size: CGFloat
    var body: some View {
        Circle().fill(LinearGradient(colors: [Color(hex: 0xA5F0DC), Color(hex: 0x86D6E8)], startPoint: .top, endPoint: .bottom))
            .overlay(alignment: .bottom) { Image("big-\(pose)").resizable().scaledToFit().frame(width: size * 1.08) }
            .clipShape(Circle()).frame(width: size, height: size)
    }
}

private struct Who: View {
    let state: HoverActivity.ContentState
    var body: some View {
        HStack(spacing: 9) {
            Face(pose: state.pose, size: 38).accessibilityHidden(true)
            Text(state.label).font(.system(size: 14, weight: .medium)).foregroundStyle(Color.soft).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(height: 40)
    }
}

/// One round button, as in a call.
private struct Act: View {
    let state: HoverActivity.ContentState
    var body: some View {
        switch state.phase {
        case .hearing, .working:
            Button(intent: StopIntent()) { Round("stop.fill", size: 14, ink: .paper, fill: .raised) }.buttonStyle(.plain).accessibilityLabel(
                say("Stop", "Arrêter"))
        case .ready, .done, .problem:
            Button(intent: TalkIntent()) { Round("mic.fill", size: 17, ink: .white, fill: .iris) }.buttonStyle(.plain).accessibilityLabel(say("Talk", "Parler"))
        case .asking:
            // An incoming call: refuse, accept.
            if let id = state.question {
                HStack(spacing: 10) {
                    Button(intent: AnswerIntent(id, false)) { Round("xmark", size: 16, ink: .paper, fill: .raised) }.accessibilityLabel(state.no)
                    Button(intent: AnswerIntent(id, true)) { Round("checkmark", size: 17, ink: .white, fill: .iris) }.accessibilityLabel(state.yes)
                }
                .buttonStyle(.plain)
            }
        case .pairing: EmptyView()
        }
    }
}

private struct Round: View {
    let name: String, size: CGFloat, ink: Color, fill: Color
    init(_ name: String, size: CGFloat, ink: Color, fill: Color) { self.name = name; self.size = size; self.ink = ink; self.fill = fill }
    var body: some View {
        Image(systemName: name).font(.system(size: size, weight: .semibold)).foregroundStyle(ink).frame(width: 40, height: 40).background(fill, in: Circle())
            .contentShape(Circle())
    }
}

private struct Message: View {
    let state: HoverActivity.ContentState
    var body: some View {
        Group {
            if state.phase == .pairing {
                Text(state.line).font(.system(size: 34, weight: .semibold, design: .rounded)).monospacedDigit().kerning(4).frame(maxWidth: .infinity)
            } else {
                Text(state.line).font(.system(size: 16, weight: .medium)).lineSpacing(1).lineLimit(state.phase == .working ? 1 : 3).minimumScaleFactor(
                    state.phase == .working ? 1 : 0.8
                )
                .frame(maxWidth: .infinity, alignment: .leading).contentTransition(.opacity)
            }
        }
        .foregroundStyle(Color.paper)
    }
}
