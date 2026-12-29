#if os(Windows) || os(Linux)
    import Foundation

    /// Shortcuts have one spelling in Hover's own code, the Mac's ("cmd+q" quits): its guards and its commands read that one. What
    /// Holo asks for on Windows ("alt+f4") is put in it as it comes in, and it is put in keys of a PC as it goes out.
    enum WindowsKeys {
        // MARK: in

        private static let names = [
            "control": "ctrl", "⌃": "ctrl", "option": "alt", "opt": "alt", "⌥": "alt", "altgr": "alt",
            "⇧": "shift", "windows": "win", "super": "win", "meta": "win", "winkey": "win", "enter": "return", "esc": "escape", "del": "delete",
            "arrowup": "up", "arrowdown": "down", "arrowleft": "left", "arrowright": "right", "spacebar": "space", "pgup": "pageup", "pgdn": "pagedown",
            "page_up": "pageup", "page_down": "pagedown", "back_space": "backspace", "plus": "=", "minus": "-",
        ]
        private static let order = ["win", "ctrl", "cmd", "alt", "shift"]

        /// "ctrl+c" → "cmd+c", "alt+f4" → "cmd+q". `parts` as Holo wrote them, in lower case.
        static func shared(_ parts: [String]) -> String {
            let all = parts.map { names[$0] ?? $0 }
            var held = Set(all.filter { ["ctrl", "alt", "shift", "win"].contains($0) })
            guard var key = all.last(where: { !["ctrl", "alt", "shift", "win"].contains($0) }) else {
                // The Windows key alone opens the Start menu, as Ctrl+Escape does.
                return held == ["win"] ? "cmd+escape" : held.sorted().map { $0 == "ctrl" ? "cmd" : $0 }.joined(separator: "+")
            }
            // The key named Delete erases what comes after, and files in the Explorer.
            if key == "delete" { key = "forwarddelete" } else if key == "backspace" { key = "delete" }
            func said(_ mods: Set<String>, _ key: String) -> String { (order.filter(mods.contains) + [key]).joined(separator: "+") }
            if held.contains("win") { return said(held, key) }
            switch (held.subtracting(["shift"]), key) {
            case (["alt"], "f4"): return "cmd+q"
            case (["ctrl"], "f4"): return "cmd+w"
            case (["alt"], "left"): return "cmd+["
            case (["alt"], "right"): return "cmd+]"
            case (["alt"], "tab"): return said(held.subtracting(["alt"]).union(["cmd"]), key)
            case ([], "f11"): return "ctrl+cmd+f"
            case (["ctrl"], "tab"): return said(held, key)
            case (["ctrl"], "home"): (held, key) = (held.subtracting(["ctrl"]).union(["cmd"]), "up")
            case (["ctrl"], "end"): (held, key) = (held.subtracting(["ctrl"]).union(["cmd"]), "down")
            case (["ctrl"], "left"), (["ctrl"], "right"), (["ctrl"], "delete"), (["ctrl"], "forwarddelete"):
                held = held.subtracting(["ctrl"]).union(["alt"])
            case (["ctrl"], "y"): return "cmd+shift+z"
            default: if held.remove("ctrl") != nil { held.insert("cmd") }
            }
            return said(held, key)
        }

        /// The shortcuts of Windows' own that change nothing of the user's: the Start menu, search, settings, the desktops, the lists.
        private static let harmless: Set<String> = [
            "win+s", "win+q", "win+e", "win+i", "win+a", "win+n", "win+tab", "win+.", "win+;", "win+v", "win+=", "win+-", "win+escape",
            "win+shift+s", "win+ctrl+left", "win+ctrl+right",
        ]

        /// What else these would do. The Run box and the administrator's menu are ways to run a command.
        static func destructive(_ combo: String) -> (label: String, asked: RequestReading.Trait?)? {
            let keys = combo.split(separator: "+").map(String.init)
            if Set(keys) == ["shift", "forwarddelete"] { return ("Delete for good", nil) }
            guard keys.contains("win") else { return nil }
            let said = (order.filter(keys.contains) + keys.filter { !order.contains($0) }).joined(separator: "+")
            if harmless.contains(said) { return nil }
            switch said {
            case "win+l": return ("Lock the PC", nil)
            case "win+d", "win+m", "win+down", "win+home", "win+,": return ("Minimize the window", .close)
            case "win+up": return ("Toggle full screen", .fullScreen)
            case "win+r", "win+x": return ("Run a command", nil)
            default: return ("Use a shortcut of Windows", nil)
            }
        }

        // MARK: out

        /// The keys of a PC that do what `keys` do on a Mac, in the names `KeyMap` has: "cmd" is Ctrl, "ctrl" is the Windows key.
        static func here(_ keys: [String], explorer: Bool) -> [String] {
            let shift = keys.contains("shift") ? ["shift"] : [], set = Set(keys).subtracting(["shift"])
            switch set {
            case ["ctrl", "tab"], ["ctrl", "return"]: return ["cmd"] + shift + keys.suffix(1)
            case ["ctrl", "cmd", "f"]: return ["f11"]
            case ["cmd", "q"]: return shift.isEmpty ? ["alt", "f4"] : keys
            case ["cmd", "tab"]: return ["alt"] + shift + ["tab"]
            case ["cmd", "["]: return ["alt", "left"]
            case ["cmd", "]"]: return ["alt", "right"]
            case ["cmd", "up"]: return explorer ? ["alt", "up"] : ["cmd"] + shift + ["home"]
            case ["cmd", "down"]: return explorer ? ["return"] : ["cmd"] + shift + ["end"]
            case ["cmd", "left"]: return shift + ["home"]
            case ["cmd", "right"]: return shift + ["end"]
            case ["alt", "left"], ["alt", "right"], ["alt", "delete"], ["alt", "forwarddelete"]: return ["cmd"] + shift + keys.suffix(1)
            case ["cmd", "z"]: return shift.isEmpty ? keys : ["cmd", "y"]
            case ["cmd", "delete"]: return explorer ? ["forwarddelete"] : keys
            default: return keys.map { $0 == "win" ? "ctrl" : $0 }
            }
        }
    }

    /// The shared texts name the Mac and its parts; Holo and the user are on a PC, or on a Linux desktop with Chromium.
    enum WindowsWords {
        #if os(Linux)
            private static let words: [(String, String)] = [
                (" (or the green window button)", ""), ("Never cmd+w or cmd+q", "Never ctrl+w or alt+f4"), ("ctrl+cmd+f", "f11"),
                ("name Safari, or let", "let"), (" For web tasks, try Safari.", ""), (" that works there (Safari)", " that works there (Chromium)"),
                ("a Mac application", "an application"), ("user's Mac", "user's Linux computer"), ("their Mac", "their Linux computer"),
                ("the Mac's", "the computer's"), ("this Mac", "this computer"), ("The Mac", "The computer"), ("the Mac", "the computer"),
                ("another Mac", "another computer"), ("Le Mac", "L'ordinateur"), ("ce Mac", "cet ordinateur"), ("le Dock", "la barre des tâches"),
                ("the Dock", "the taskbar"), ("(Recents, AirDrop, a search, a dialog)", "(Home, a search, a dialog)"),
                ("Control Center or System Settings", "Settings"), ("System Settings", "Settings"), ("Spotlight", "the app launcher"),
                ("macOS", "Linux"), ("Finder", "the file manager"), ("⌘⇧.", "Ctrl+Shift+."), ("Stopped from the Dock", "Stopped"),
            ]
        #else
            private static let words: [(String, String)] = [
                (" (or the green window button)", ""), ("Never cmd+w or cmd+q", "Never ctrl+w or alt+f4"), ("ctrl+cmd+f", "f11"),
                ("name Safari, or let", "let"), (" For web tasks, try Safari.", ""), (" that works there (Safari)", " that works there"),
                ("a Mac application", "an application"), ("user's Mac", "user's Windows PC"), ("their Mac", "their Windows PC"),
                ("the Mac's", "the PC's"), ("this Mac", "this PC"), ("The Mac", "The PC"), ("the Mac", "the PC"), ("another Mac", "another PC"),
                ("Le Mac", "Le PC"), ("ce Mac", "ce PC"), ("le Dock", "la barre des tâches"), ("the Dock", "the taskbar"),
                ("(Recents, AirDrop, a search, a dialog)", "(Home, This PC, a search, a dialog)"),
                ("Control Center or System Settings", "Settings"), ("System Settings", "Settings"), ("Spotlight", "the Start menu"),
                ("macOS", "Windows"), ("the Trash", "the Recycle Bin"), ("Finder", "File Explorer"), ("⌘⇧.", "Ctrl+Shift+."), ("⌃⌘H", "Ctrl+Win+J"),
                ("⌃H", "Ctrl+Win+H"), ("Stopped from the Dock", "Stopped from the menu"),
            ]
        #endif
        static func here(_ text: String) -> String {
            var out = text
            for (mac, pc) in words where out.contains(mac) { out = out.replacingOccurrences(of: mac, with: pc) }
            return out.contains("cmd") ? out.replacingOccurrences(of: #"\bcmd\b"#, with: "ctrl", options: .regularExpression) : out
        }
        /// Descriptions and choices in the definition of a tool; its names stay.
        static func here(tool value: Any) -> Any {
            if let text = value as? String { return text == "cmd" ? "ctrl" : here(text) }
            if let list = value as? [Any] { return list.map(here(tool:)) }
            if let map = value as? [String: Any] {
                return map.reduce(into: [String: Any]()) { $0[$1.key] = $1.key == "name" && $1.value is String ? $1.value : here(tool: $1.value) }
            }
            return value
        }
    }
#endif

/// A text of Hover's own, in the words of the computer it runs on.
public func localWords(_ text: String) -> String {
    #if os(Windows) || os(Linux)
        return WindowsWords.here(text)
    #else
        return text
    #endif
}
