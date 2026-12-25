import AppKit
import DiveKit

/// Hover's icon at the right of the menu bar: its text field, the microphone, the Vault and Settings from any app.
@MainActor final class MenuBarIcon: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    /// The lines of the menu, asked for each time it opens: they follow what Hover is doing.
    private let lines: () -> [NSMenuItem]

    init(lines: @escaping () -> [NSMenuItem]) {
        self.lines = lines
        super.init()
        item.button?.image = Self.mark()
        item.button?.toolTip = AppDelegate.branch.map { "Hover, \($0)" } ?? "Hover"
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) { menu.items = lines() }

    /// The app's mark. A template image: macOS draws it light or dark to suit the menu bar.
    static func mark() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { bounds in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let mark = Mark(15)
            context.translateBy(x: bounds.midX - mark.box.width / 2, y: bounds.midY - mark.box.height / 2)
            context.addPath(mark.tip); context.addPath(mark.ball)
            context.fillPath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Hover"
        return image
    }
}

extension AppDelegate {
    func menuBarLines() -> [NSMenuItem] {
        func line(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = []) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = self
            return item
        }
        var out = Self.branch.map { [NSMenuItem(title: $0, action: nil, keyEquivalent: ""), .separator()] } ?? []
        out += [
            line("Show Hover", #selector(openBar), "h", [.control, .command]),
            line(agent.voiceActive ? "Stop Listening" : "Start Listening", #selector(toggleVoiceFromMenuBar), "h", .control),
        ]
        // With the microphone on, the shortcut ends the listening too.
        if agent.hasTask {
            out.append(agent.voiceActive ? line("Stop Task", #selector(stopTaskAlone)) : line("Stop Task", #selector(stopTask), ".", [.command, .shift]))
        }
        let tools = NSMenuItem(title: "Tools Hover Made", action: nil, keyEquivalent: "")
        tools.submenu = madeToolsMenu()
        out += [
            line("Forget This Conversation", #selector(forgetConversation)),
            .separator(),
            tools,
            line("Vault…", #selector(openVault)),
            line("Settings…", #selector(openSettings)),
        ]
        if Updater.available { out.append(line(updateTitle, #selector(update))) }
        out.append(.separator())
        let quit = NSMenuItem(title: "Quit Hover", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        quit.target = NSApp
        return out + [quit]
    }

    /// The branch a local build comes from; nil in a package
    static var branch: String? { Bundle.main.object(forInfoDictionaryKey: "HoverBranch") as? String }

    @objc func toggleVoiceFromMenuBar() { toggleVoice() }
    @objc func forgetConversation() { agent.forgetConversation() }
}
