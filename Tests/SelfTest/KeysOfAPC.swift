#if os(Windows)
    import AppKit
    import Carbon.HIToolbox
    import Foundation
    @testable import DiveKit

    // MARK: shortcuts on the keyboards of a PC (the layouts are only read, no key is sent)
    @MainActor func keyboardLayoutChecks() async {
        func installed(_ name: String) -> KeyLayout? {
            let filter = [kTISPropertyInputSourceID as String: "com.apple.keylayout." + name] as CFDictionary
            let found = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource]
            return found?.first.flatMap { KeyLayout(source: $0, keyboardType: 0) }
        }
        let us = installed("US")
        func layouts(_ name: String) -> KeyLayouts { KeyLayouts(current: installed(name), ascii: us) }
        func press(_ line: String, _ l: KeyLayouts) -> KeyPress? { try? KeyPress.resolve(line.split(separator: "+").map(String.init), layouts: l) }
        let ctrl = CGEventFlags.maskCommand, shift = CGEventFlags.maskShift, win = CGEventFlags.maskControl, alt = CGEventFlags.maskAlternate
        let american = layouts("US"), french = layouts("French"), german = layouts("German"), dvorak = layouts("Dvorak")
        let russian = layouts("Russian"), arabic = layouts("Arabic")
        check([american, french, german, dvorak, russian, arabic].allSatisfy { $0.current != nil }, "the layouts are there")

        check(
            KeyMap.codes.keys.filter { $0.count == 1 }.allSatisfy { k in
                press(k, american) == KeyPress(code: KeyMap.code(k)!, flags: []) && press("cmd+" + k, american) == KeyPress(code: KeyMap.code(k)!, flags: ctrl)
            }, "US: every key at its own position, with nothing added")
        check(press("cmd+a", french)?.code == 12 && press("cmd+q", french)?.code == 0 && press("cmd+w", french)?.code == 6, "French: letters where they are")
        check(press("cmd+=", french)?.code == 24, "French: zoom in")
        check(press("cmd+-", french) == KeyPress(code: 0x4E, flags: ctrl), "French: zoom out on the keypad, as Ctrl and the 6 key is another tab")
        check(press("1", french) == KeyPress(code: 18, flags: shift) && press("cmd+1", french) == KeyPress(code: 18, flags: ctrl), "French: digits")
        check(press("[", french)?.text == "[" && press("cmd+[", french) == nil, "French: AltGr is typed as text, never held in a shortcut")
        check(press("cmd+z", german)?.code == 16 && press("cmd+y", german)?.code == 6, "German: z and y are swapped")
        check(press("cmd+=", german)?.code == 30, "German: zoom in is the + key")
        check(press("cmd+c", dvorak)?.code == 34 && press("cmd+v", dvorak)?.code == 47, "Dvorak shortcuts")
        check(press("cmd+a", russian)?.code == 0 && press("cmd+q", arabic)?.code == 12, "Russian and Arabic shortcuts")
        check(press("a", russian)?.text == "a", "Russian: a Latin letter is put on the event")
        for line in ["cmd+return", "cmd+delete", "shift+tab", "cmd+home", "escape", "f5"] {
            check(press(line, french) == press(line, american), "\(line) does not depend on the layout")
        }
        for (name, l, code) in [("US", american, 47), ("French", french, 43), ("German", german, 47), ("Dvorak", dvorak, 14)] {
            check(StopShortcut.codes(on: l, running: false) == [CGKeyCode(code)], "\(name): the stop shortcut is on its “.” key")
            check(press("cmd+shift+.", l) == nil, "\(name): Holo cannot stop Hover")
        }
        check(KeyLayouts.now(keyboardType: 0).current != nil, "the layout in use can be read")

        // Every layout that Windows has: a shortcut arrives as what was asked, or is refused.
        let all = TISCreateInputSourceList([kTISPropertyInputSourceType as String: kTISTypeKeyboardLayout] as CFDictionary, true)?.takeRetainedValue()
        var wrong: [String] = [], refused = 0, sent = 0
        for case let source as TISInputSource in all ?? [] {
            guard let layout = KeyLayout(source: source, keyboardType: 0) else { continue }
            let l = KeyLayouts(current: layout, ascii: us)
            for key in KeyMap.codes.keys where key.count == 1 {
                for modifiers in ["cmd", "cmd+shift"] {
                    guard let p = press(modifiers + "+" + key, l) else { refused += 1; continue }
                    sent += 1
                    guard ![0x45, 0x4E].contains(p.code) else { continue }
                    let arrives = p.delivered(l) ?? "", asked = modifiers.replacingOccurrences(of: "cmd+shift", with: "shift+cmd") + "+" + key
                    let harm = HoloTools.destructive(arrives) != nil && HoloTools.destructive(asked) == nil
                    if harm || key.first!.isLetter && !arrives.hasSuffix("+" + key) || p.flags.contains(alt) {
                        wrong.append("\(layout.id) \(asked) → \(arrives)")
                    }
                }
            }
        }
        check(
            (all?.count ?? 0) > 100 && sent > 5000 && wrong.isEmpty, "\(all?.count ?? 0) layouts, \(sent) sent, \(refused) refused, wrong: \(wrong.prefix(12))")

        // What Holo asks for, in the spelling the guards read, then in the keys of a PC.
        for (asked, shared, here) in [
            ("ctrl+c", "cmd+c", "cmd+c"), ("Ctrl+Shift+T", "cmd+shift+t", "cmd+shift+t"), ("alt+f4", "cmd+q", "alt+f4"), ("ctrl+w", "cmd+w", "cmd+w"),
            ("alt+left", "cmd+[", "alt+left"), ("ctrl+home", "cmd+up", "cmd+home"), ("ctrl+shift+end", "cmd+shift+down", "cmd+shift+end"),
            ("ctrl+left", "alt+left", "cmd+left"), ("home", "home", "home"), ("ctrl+y", "cmd+shift+z", "cmd+y"), ("ctrl+tab", "ctrl+tab", "cmd+tab"),
            ("ctrl+shift+tab", "ctrl+shift+tab", "cmd+shift+tab"), ("alt+tab", "cmd+tab", "alt+tab"), ("f11", "ctrl+cmd+f", "f11"),
            ("backspace", "delete", "delete"), ("delete", "forwarddelete", "forwarddelete"), ("ctrl+backspace", "alt+delete", "cmd+delete"),
            ("win+e", "win+e", "ctrl+e"), ("win", "cmd+escape", "cmd+escape"), ("ctrl+enter", "cmd+return", "cmd+return"), ("alt+s", "alt+s", "alt+s"),
            ("cmd+v", "cmd+v", "cmd+v"),
        ] {
            let read = HoloTools.keyCombo(asked) ?? ""
            check(read == shared, "\(asked) is read as \(shared): \(read)")
            let sent = WindowsKeys.here(read.split(separator: "+").map(String.init), explorer: false).joined(separator: "+")
            check(sent == here, "\(asked) is sent as \(here): \(sent)")
            if case .success? = CommandParser.parse("press " + read) {} else { check(false, "\(read) does not parse") }
        }
        func label(_ keys: String) -> String? { HoloTools.translate(name: "hotkey", args: ["keys": keys]).risky?.label }
        check(
            label("alt+f4") == "Quit the app" && label("ctrl+w") != nil && label("win+l") != nil && label("win+d") != nil,
            "closing, locking and minimizing are guarded")
        check(
            label("win+r") == "Run a command" && label("win+x") != nil && label("win+u") != nil && label("shift+delete") != nil,
            "so are the Run box and deleting for good")
        check(label("ctrl+h") == nil && label("ctrl+m") == nil && label("win+e") == nil && label("ctrl+c") == nil, "nothing else is")
        let unread = RequestReading(traits: [.close])
        check(
            !HoloTools.asked("Run a command", unread) && !HoloTools.asked("Lock the PC", unread) && HoloTools.asked("Quit the app", unread), "and never allowed"
        )
        check(WindowsKeys.here(["cmd", "up"], explorer: true) == ["alt", "up"], "the folder above, in the Explorer")

        // Places and addresses that run something.
        func kind(_ app: String, _ name: String) -> ActionGate.Focus.Kind {
            ActionGate.Focus.field(role: "AXTextField", subrole: "", names: [name], window: "", app: app, page: false, browser: false)
        }
        check(kind("win.searchhost", "Search") == .line && kind("com.apple.finder", "Address bar") == .line, "the Start menu and the address bar run commands")
        check(kind("com.apple.finder", "Search Documents") == .search && kind("com.apple.Terminal", "Text Area") == .terminal, "a search is a search")
        for address in [
            #"\\evil.example\share"#, "file://evil.example/share/a.txt", "search-ms:query=a&crumb=location:%5C%5Cevil", "ms-appinstaller:?source=x",
            "C:\\x.bat", "ms-msdt:/id",
        ] {
            check(ActionGate.address(address) == .asks(.install), "\(address) is asked about")
        }
        for address in ["https://example.com", "mailto:a@example.com", "spotify:search:abc", "ms-settings:display", "example.com"] {
            check(ActionGate.address(address) == .free, "\(address) is not")
        }
        for file in ["setup.exe", "notes.txt.lnk", "a.ps1", "run.BAT", "x.scr", "disk.iso", "k.reg"] { check(ActionGate.runs(file), "\(file) runs") }
        for file in ["report.docx", "photo.jpg", "example.com", "notes"] { check(!ActionGate.runs(file), "\(file) does not") }

        check(localWords("this Mac, press cmd+v in Finder") == "this PC, press ctrl+v in File Explorer", "the words of a PC")
        let prompt = Agent.systemPrompt(),
            tools = "\(HoloTools.schemas(for: "copy the table, zoom on the map and draw", displays: 2, spreadsheet: true, finder: true))"
        for word in ["Mac", "cmd", "Finder", "Spotlight", "Dock", "System Settings"] {
            check(!prompt.contains(word) && tools.range(of: "\\b\(word)\\b", options: .regularExpression) == nil, "Holo is not told about “\(word)”")
        }
    }
#endif
