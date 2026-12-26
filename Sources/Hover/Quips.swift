import DiveKit
import Foundation

/// Keep a consistent label for each state during a task.
enum Quip {
    static let thinking = [
        "Thinking…", "Pondering…", "Reasoning…", "Cooking…", "Figuring it out…", "Connecting the dots…",
        "Working on it…", "Brewing…",
    ]
    static let thinkingHard = ["Thinking harder…", "Untangling…", "Rethinking…"]
    static let waking = ["Warming up…", "Getting ready…"]
    static let stopped = ["Stopped", "Paused"]
    static let failed = ["Hit a snag", "Couldn't finish"]

    static func pick(_ list: [String], seed: Int) -> String { list[abs(seed) % list.count] }

    /// The same after a request in French. Nil: said as in English.
    private static func inFrench(_ verb: String, _ what: String) -> String? {
        switch verb {
        case "Click", "Here": return "Clic sur " + what
        case "Double-click": return "Double-clic sur " + what
        case "Right-click": return "Clic droit sur " + what
        case "Hover": return "Pointeur sur " + what
        case "Type": return "Saisie de « " + what + " »"
        case "Keys": return "Touches " + keycaps(what)
        case "Open": return "Ouverture de " + what
        case "Go to": return "Ouverture de " + address(what)
        case "Centering": return "Défilement jusqu’à " + what
        case "Looking for": return "Recherche de " + what
        case "Copying": return "Copie de " + what
        case "Watching": return "Attente de « " + what + " »"
        default: return nil
        }
    }

    /// "https://www.miro.com/app/board/?share=1" → "miro.com/app/board": an address as people read it.
    static func address(_ url: String) -> String {
        guard let parts = URLComponents(string: url), ["http", "https"].contains(parts.scheme?.lowercased()), let host = parts.host
        else { return url }
        let path = parts.path.hasSuffix("/") ? String(parts.path.dropLast()) : parts.path
        return (host.hasPrefix("www.") ? String(host.dropFirst(4)) : host) + (parts.port.map { ":\($0)" } ?? "") + path
    }

    /// "Click · Dark mode" → "Clicking Dark mode", for the bar.
    @MainActor static func doing(_ caption: String) -> String {
        let parts = caption.components(separatedBy: " · ")
        guard parts.count >= 2 else { return caption == "Wait" ? "Waiting" : Phrases.shown(caption) }
        let verb = parts[0], what = parts.dropFirst().joined(separator: " · ")
        if Phrases.french, let french = inFrench(verb, what) { return french }
        switch verb {
        case "Click", "Here": return "Clicking " + what
        case "Double-click": return "Double-clicking " + what
        case "Right-click": return "Right-clicking " + what
        case "Hover": return "Pointing at " + what
        case "Type": return "Typing “" + what + "”"
        case "Keys": return "Pressing " + keycaps(what)
        case "Open": return "Opening " + what
        case "Go to": return "Going to " + address(what)
        case "Scroll": return "Scrolling " + what
        case "Drag": return "Dragging " + what
        case "Watching": return "Waiting for “" + what + "”"
        default: return caption
        }
    }

    /// "cmd+shift+t" → "⌘⇧T", "up" → "↑", "return" → "↩": shortcuts as people see them on keycaps, or "Ctrl+Shift+T" on Windows.
    static func keycaps(_ keys: String) -> String {
        #if os(Windows)
            let between = "+"
            let symbols = [
                "cmd": "Ctrl", "command": "Ctrl", "control": "Ctrl", "option": "Alt", "win": "Win", "return": "Enter", "escape": "Esc", "delete": "Backspace",
                "up": "↑", "down": "↓", "left": "←", "right": "→", "pageup": "PgUp", "pagedown": "PgDn",
            ]
        #else
            let between = ""
            let symbols = [
                "cmd": "⌘", "command": "⌘", "shift": "⇧", "alt": "⌥", "option": "⌥", "ctrl": "⌃", "control": "⌃",
                "return": "↩", "enter": "↩", "escape": "⎋", "esc": "⎋", "tab": "⇥", "delete": "⌫", "backspace": "⌫",
                "space": "Space", "up": "↑", "down": "↓", "left": "←", "right": "→", "pageup": "⇞", "pagedown": "⇟",
            ]
        #endif
        return keys.components(separatedBy: ", ").map { combo in
            combo.split(separator: "+").map { part in
                let k = part.lowercased().trimmingCharacters(in: .whitespaces)
                return symbols[k] ?? (k.count == 1 ? k.uppercased() : k.capitalized)
            }.joined(separator: between)
        }.joined(separator: " ")
    }
}
