import AppKit
import SwiftUI

/// Tokens for Hover's native windows (setup, settings), from the H charter: Ink and neutrals,
/// Iris as the only accent (primary action, current step, a granted mark), Plus Jakarta Sans for words,
/// Fira Code for keys. A warm mid-tone ground, panels a step lighter, borders drawn as a hairline shadow.
enum SetupTheme {
    static func rgb(_ v: UInt32) -> Color {
        Color(.sRGB, red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
    struct Palette {
        let ground, panel, raised, ink, soft, faint, hairline, accent, onAccent, good, bad, mark: Color
    }
    static let light = Palette(
        ground: rgb(0xE7E6E2), panel: rgb(0xF2F1EE), raised: rgb(0xFAFAF8), ink: rgb(0x0A0A0A),
        soft: rgb(0x55554F), faint: rgb(0x8A8A84), hairline: rgb(0xD3D2CC), accent: rgb(0x430693),
        onAccent: .white, good: rgb(0x430693), bad: rgb(0x8A2A1F), mark: rgb(0x7C4AE8))
    static let dark = Palette(
        ground: rgb(0x141413), panel: rgb(0x1F1F1E), raised: rgb(0x2A2A28), ink: rgb(0xF2F1EE),
        soft: rgb(0xA9A8A2), faint: rgb(0x75746F), hairline: rgb(0x34342F), accent: rgb(0x9A5BEC),
        onAccent: rgb(0x0A0A0A), good: rgb(0x9A5BEC), bad: rgb(0xE07A6B), mark: rgb(0x9A6BF7))

    static func sans(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        NSFont(name: "Plus Jakarta Sans", size: size) != nil ? .custom("Plus Jakarta Sans", size: size).weight(weight) : .system(size: size, weight: weight)
    }
    static func mono(_ size: CGFloat) -> Font {
        NSFont(name: "Fira Code", size: size) != nil ? .custom("Fira Code", size: size) : .system(size: size, design: .monospaced)
    }
    /// cubic-bezier(.23, 1, .32, 1), 200 ms: the house ease.
    static let ease = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.22)
}

struct PaletteKey: EnvironmentKey { static let defaultValue = SetupTheme.light }
extension EnvironmentValues {
    var palette: SetupTheme.Palette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}

/// Picks the palette from the window's appearance.
struct Themed<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    let content: Content
    init(@ViewBuilder _ content: () -> Content) { self.content = content() }
    var body: some View {
        content.environment(\.palette, scheme == .dark ? SetupTheme.dark : SetupTheme.light)
    }
}

/// A panel with its edge drawn as a hairline shadow, not a border plus a shadow.
struct Panel: ViewModifier {
    @Environment(\.palette) private var p
    var radius: CGFloat = 12
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(p.panel))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(p.hairline, lineWidth: 1))
    }
}
extension View { func panel(_ radius: CGFloat = 12) -> some View { modifier(Panel(radius: radius)) } }

/// The pointing hand over something clickable, while it is enabled.
struct ClickCursor: ViewModifier {
    @Environment(\.isEnabled) private var enabled
    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content.pointerStyle(enabled ? .link : nil)
        } else {
            // Set, not pushed: a button that leaves the screen under the pointer would never pop its cursor.
            content
                .onContinuousHover { phase in
                    if case .active = phase, enabled { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
                }
                .onDisappear { NSCursor.arrow.set() }
        }
    }
}
extension View { func clickCursor() -> some View { modifier(ClickCursor()) } }

struct PrimaryButton: ButtonStyle {
    @Environment(\.palette) private var p
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(SetupTheme.sans(14, .semibold))
            .foregroundStyle(p.onAccent)
            .padding(.horizontal, 18).frame(height: 36)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(p.accent.opacity(enabled ? 1 : 0.35)))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(SetupTheme.ease, value: configuration.isPressed)
            .clickCursor()
    }
}

struct QuietButton: ButtonStyle {
    @Environment(\.palette) private var p
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(SetupTheme.sans(13, .medium))
            .foregroundStyle(p.ink)
            .padding(.horizontal, 14).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(p.raised))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(p.hairline, lineWidth: 1))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(SetupTheme.ease, value: configuration.isPressed)
            .clickCursor()
    }
}

struct LinkButton: ButtonStyle {
    @Environment(\.palette) private var p
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(SetupTheme.sans(13, .medium))
            .foregroundStyle(p.soft)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .clickCursor()
    }
}

struct CheckBox: ToggleStyle {
    @Environment(\.palette) private var p
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 5, style: .continuous).fill(configuration.isOn ? p.accent : p.raised)
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(configuration.isOn ? p.accent : p.faint, lineWidth: 1))
                    .overlay {
                        if configuration.isOn { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(p.onAccent) }
                    }
                    .frame(width: 18, height: 18)
                configuration.label.font(SetupTheme.sans(13.5)).foregroundStyle(p.ink)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(configuration.isOn ? "checked" : "unchecked")
    }
}

/// A status drawn as a mark (check, ring, cross) next to its words.
struct StatusMark: View {
    enum Kind { case granted, waiting, denied, idle }
    @Environment(\.palette) private var p
    let kind: Kind
    var size: CGFloat = 18
    @State private var spin = false
    var body: some View {
        ZStack {
            switch kind {
            case .granted:
                Circle().fill(p.good)
                Path { path in
                    path.move(to: CGPoint(x: size * 0.28, y: size * 0.52))
                    path.addLine(to: CGPoint(x: size * 0.44, y: size * 0.67))
                    path.addLine(to: CGPoint(x: size * 0.73, y: size * 0.36))
                }.stroke(p.onAccent, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
            case .waiting:
                Circle().stroke(p.hairline, lineWidth: 2)
                Circle().trim(from: 0, to: 0.28).stroke(p.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(spin ? 360 : 0))
                    .onAppear { withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) { spin = true } }
            case .denied:
                Circle().stroke(p.bad, lineWidth: 1.5)
                Path { path in
                    path.move(to: CGPoint(x: size * 0.35, y: size * 0.35)); path.addLine(to: CGPoint(x: size * 0.65, y: size * 0.65))
                    path.move(to: CGPoint(x: size * 0.65, y: size * 0.35)); path.addLine(to: CGPoint(x: size * 0.35, y: size * 0.65))
                }.stroke(p.bad, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            case .idle:
                Circle().stroke(p.hairline, lineWidth: 1.5)
            }
        }
        .frame(width: size, height: size)
    }
}

/// Hover's mark in the middle of a square.
struct HoverMark: View {
    @Environment(\.palette) private var p
    var size: CGFloat = 44
    /// Drawn around it, where it passes over something as dark as itself.
    var edge: Color?
    private static let share = CursorLoop.share
    /// Where the corner of the tip is in the square, 0 to 1.
    static let tip = UnitPoint(x: CursorLoop.tip.x, y: CursorLoop.tip.y)
    var body: some View {
        Canvas { ctx, s in
            let mark = Mark(s.width * Self.share)
            ctx.translateBy(x: s.width * Self.tip.x, y: s.height * Self.tip.y)
            if let edge {
                for path in [mark.tip, mark.ball] {
                    ctx.stroke(Path(path), with: .color(edge), style: StrokeStyle(lineWidth: s.width * 0.09, lineJoin: .round))
                }
            }
            ctx.fill(Path(mark.tip), with: .color(p.ink))
            ctx.fill(Path(mark.ball), with: .color(p.mark))
        }
        .frame(width: size, height: size)
    }
}

/// A key cap for shortcuts.
struct KeyCap: View {
    @Environment(\.palette) private var p
    let text: String
    var body: some View {
        Text(text)
            .font(SetupTheme.sans(12, .medium))
            .foregroundStyle(p.ink)
            .padding(.horizontal, 7).frame(minWidth: 24, minHeight: 22)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(p.raised))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(p.hairline, lineWidth: 1))
    }
}
