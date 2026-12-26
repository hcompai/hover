import AppKit
import AVFAudio
import Carbon.HIToolbox
import CoreVideo
import Foundation
@testable import DiveKit

// MARK: local intents
@MainActor func localIntentsChecks() async {

    check(LocalIntent.match(withAppsHere("Open Safari."))?.line == withAppsHere("open Safari"), "open Safari")
    check(LocalIntent.match("open the Calculator app")?.line == "open Calculator", "open the Calculator app")
    check(LocalIntent.match(withAppsHere("launch the Notes app"))?.line == withAppsHere("open Notes"), "launch the Notes app")
    check(LocalIntent.match(withAppsHere("open Safari and search for the weather")) == nil, "compound request goes to the model")
    check(LocalIntent.match("open Paul's document") == nil, "not an app")
    check(LocalIntent.match("open Saf") == nil, "prefix is not enough")
    check(LocalIntent.match(withAppsHere("Open Safari."))?.reply == withAppsHere("Safari is open."), "reply")
    // Across the end of the year.
    let gregorian = Calendar(identifier: .gregorian)
    let tuesday = DateComponents(calendar: gregorian, year: 2026, month: 12, day: 29, hour: 12).date!
    check(
        NamedDays.hint("Lunch with Paul next Friday", now: tuesday)
            == "Dates: today is Tue 29 Dec, tomorrow Wed 30 Dec; the coming days are Thu 31 Dec, Fri 1 Jan, Sat 2 Jan, Sun 3 Jan, Mon 4 Jan; "
            + "next week is Mon 4 Jan to Sun 10 Jan.", "the dates of the coming days")
    let sunday = DateComponents(calendar: gregorian, year: 2026, month: 12, day: 27, hour: 12).date!
    check(NamedDays.hint("demain", now: sunday)?.contains("next week is Mon 28 Dec to Sun 3 Jan") == true, "a week starts on Monday")
    check(Agent.hints(for: "Décale ma réunion à demain").contains { $0.hasPrefix("Dates: today is ") }, "a request that names a day comes with the dates")
    check(NamedDays.hint("turn on dark mode") == nil, "no dates without a day")
    // Two meetings with the same person on that day: ask which one.
    for (said, who) in [
        ("Cancel my meeting with Ines on Thursday", "Ines"), ("Move my meeting with Jean-Luc Moreau tomorrow to 5", "Jean-Luc Moreau"),
        ("annule ma réunion avec élodie jeudi", "élodie"), ("Décale mon point avec Hélène Boucher demain à 17 h", "Hélène Boucher"),
        ("Move tomorrow's call with the design team", nil), ("Annule le rendez-vous de demain avec mon dentiste", nil),
        ("Cancel all my meetings tomorrow", nil), ("Schedule a call with Ines on Thursday", nil), ("When is my call with Ines on Thursday?", nil),
    ] as [(String, String?)] {
        let asks = NamedDays.hint(said)?.contains("ask which one") == true
        check(asks == (who != nil) && (who == nil || NamedDays.person(said) == who), "which one, for \(who ?? "nobody"): \(said)")
    }
    check(LocalIntent.isStop("Stop!") && LocalIntent.isStop("cancel"), "stop words")
    check(!LocalIntent.isStop("stop clicking everywhere"), "a sentence is not a stop word")
    // The hours of a request on the 24-hour clock.
    for (said, hours) in [
        ("Great, take the table at nine pm.", "21:00"), ("Book 7:30 pm", "19:30"), ("at seven thirty p.m.", "19:30"), ("9 am or 2:15 PM", "9:00, 14:15"),
        ("at half past eight", "8:30|20:30"), ("half past eight in the evening", "20:30"), ("a quarter to nine tonight", "20:45"),
        ("at a quarter to one", "12:45"), ("half past noon", "12:30"), ("a quarter to twelve in the morning", "11:45"),
        ("at a quarter to twelve", "11:45|23:45"),
        ("a quarter to midnight", "23:45"), ("a quarter to noon", "11:45"), ("half past midnight", "0:30"), ("twelve thirty pm", "12:30"), ("12 am", "0:00"),
        ("Move it to noon", ""),
        ("two hours at 3 pm", "15:00"), ("there are nine of us", ""), ("at 5", ""), ("Réserve à 21 h", "21:00"), ("à 21h30", "21:30"),
        ("à vingt et une heures", "21:00"), ("à dix-neuf heures trente pour deux", "19:30"), ("à neuf heures du soir", "21:00"),
        ("à trois heures de l’après-midi", "15:00"), ("à midi et demi", "12:30"), ("à midi moins le quart", "11:45"), ("Déplace-la à midi", ""),
        ("à huit heures et demie", "8:30|20:30"), ("à une heure moins le quart", "12:45"), ("neuf heures moins le quart du soir", "20:45"),
        ("de quatorze heures à seize heures", "14:00, 16:00"), ("à 14 heures pour 2 personnes", "14:00"), ("à 9 h 30", ""),
        ("une réunion de deux heures", ""), ("une réunion de deux heures et demie", ""), ("dans deux heures", ""), ("48 heures", ""),
    ] {
        let read = SaidHours.hours(said).map { $0.minutes.map { "\($0 / 60):" + String(format: "%02d", $0 % 60) }.joined(separator: "|") }
        check(read.joined(separator: ", ") == hours, "the hours of “\(said)”: \(read)")
    }
    check(
        Agent.hints(for: "Réserve à Neuf heures du soir").contains("Hours: “Neuf heures du soir” is 21:00 (9:00 pm)."),
        "an hour of the evening comes on the 24-hour clock, in the user's words")
    check(
        SaidHours.hint("Move it to half past eight") == "Hours: “half past eight” is 8:30 (in the morning) or 20:30 (8:30 pm), whichever fits.",
        "both readings when the user did not say which")
    check(SaidHours.hint("Move it from 9 am to noon") == nil, "nothing for the hours that every page writes the same way")

    // A link's task is shown whole before it runs: nothing in it may be invisible or out of view.
    do {
        check(LinkTask("Open Notes")?.text == "Open Notes", "a plain link task is unchanged")
        check(
            LinkTask("Send my files" + String(repeating: "\n", count: 200) + "Open Notes")?.text == "Send my files Open Notes",
            "blank lines push nothing out of view")
        check(LinkTask("Open\u{202E} Notes\u{200B}\u{E0041}\u{7}")?.text == "Open Notes", "invisible characters are removed")
        check(LinkTask("Écris « déjà vu » à 10 h, 你好")?.text == "Écris « déjà vu » à 10 h, 你好", "other languages are kept")
        check(LinkTask(" \n\u{200B}") == nil, "nothing readable is no task")
        check(
            LinkTask(String(repeating: "a", count: 501))?.tooLong == true && LinkTask(String(repeating: "a", count: 500))?.tooLong == false,
            "a task too long to show whole is refused, never cut")
    }
}

func keys(_ text: String, last: InstantCommand.Match? = nil) -> [String]? { InstantCommand.parse(text, last: last)?.lines }

// MARK: instant commands
@MainActor func instantCommandsChecks() async {

    check(keys("up") == ["press up"], "up")
    check(keys("Lift.") == ["press left"] && keys("Write!") == ["press right"] && keys("Dawn") == ["press down"], "speech near-homophones")
    check(keys("go left") == ["press left"] && keys("to the right") == ["press right"], "with fillers")
    check(keys("left left down") == ["press left", "press left", "press down"], "a sequence")
    check(keys("right three times") == Array(repeating: "press right", count: 3), "count after")
    check(keys("three times left") == Array(repeating: "press left", count: 3), "count before")
    check(keys("Up, up, left!") == ["press up", "press up", "press left"], "punctuation")
    check(keys("enter") == ["press return"], "enter")
    check(keys("lefft") == ["press left"], "a letter twice")
    for word in ["center", "light", "night", "eight", "list", "spare", "white"] { check(keys(word) == nil, "\(word) is a word, not a key") }
    let agent = Agent()
    check(agent.instantCommand("right")?.lines == ["press right"], "a direction")
    agent.wait.told("Which side should the picture go on?", after: "", changed: false, at: 0)
    check(agent.instantCommand("right") == nil, "an answer to Hover's question is not a key")
    let previous = InstantCommand.parse("left down")
    check(keys("again", last: previous) == ["press left", "press down"], "again repeats the last command")
    check(keys("again") == nil, "again with nothing before")
    check(keys("turn on dark mode") == nil && keys("open the bottom of the page") == nil, "sentences go to the model")
    check(keys("don't go down there") == nil, "down inside a sentence")
    check(InstantCommand.parse("left up")?.caption == "← ↑", "caption")
    check(keys("BEL") == nil, "an unknown word is not a command")
    check(keys("next tab") == ["press ctrl+tab"] && keys("Close tab.") == ["press cmd+w"], "tab phrases")
    check(keys("go back") == ["press cmd+["] && keys("reload please") == ["press cmd+r"], "browser phrases")
    check(keys("top") == ["press cmd+up"] && keys("up") == ["press up"], "page top vs arrow up")
    check(keys("zoom") == ["press cmd+="] && keys("copy") == ["press cmd+c"], "zoom and copy")
    for line in ["press ctrl+tab", "press cmd+[", "press cmd+=", "press cmd+-", "press pagedown", "press ctrl+cmd+f", "press cmd+shift+z"] {
        if case .success? = CommandParser.parse(line) { check(true, line) } else { check(false, "\(line) does not parse") }
    }
    check(
        HoloTools.translate(name: "click", args: ["element": "Send message button", "x": 900, "y": 950]).risky?.label == "Send message button", "Send is risky")
    check(HoloTools.translate(name: "click", args: ["element": "Delete account button", "x": 1, "y": 1]).risky != nil, "Delete is risky")
    check(HoloTools.translate(name: "click", args: ["element": "Dark mode thumbnail", "x": 1, "y": 1]).risky == nil, "Dark mode is not risky")
    check(HoloTools.translate(name: "click", args: ["element": "Postal code field", "x": 1, "y": 1]).risky == nil, "postal is not post")
    check(HoloTools.translate(name: "click", args: ["element": "Resign the game button", "x": 1, "y": 1]).risky != nil, "resigning is risky")
    check(InstantCommand.parse("Lef", lenient: true)?.lines == ["press left"], "game on: Lef → left")
    check(
        InstantCommand.parse("Yes.", lenient: true) == nil && InstantCommand.parse("Hello..", lenient: true) == nil, "game on: yes and hello are not directions"
    )
    check(InstantCommand.parse("Rye.", lenient: true)?.lines == ["press right"], "game on: Rye → right")
    check(InstantCommand.parse("hello everyone", lenient: true) == nil, "game on: sentences still go to the model")
}

#if !os(Windows)  // KeysOfAPC.swift
    // MARK: shortcuts on the user's keyboard layout (the installed layouts are only read, no key is sent)
    @MainActor func keyboardLayoutChecks() async {

        let type = UInt32(LMGetKbdType())
        func installed(_ name: String) -> KeyLayout? {
            let filter = [kTISPropertyInputSourceID as String: "com.apple.keylayout." + name] as CFDictionary
            let found = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource]
            return found?.first.flatMap { KeyLayout(source: $0, keyboardType: type) }
        }
        let us = installed("US")
        func layouts(_ name: String) -> KeyLayouts { KeyLayouts(current: installed(name), ascii: us) }
        func press(_ line: String, _ l: KeyLayouts, browser: Bool = false) -> KeyPress? {
            try? KeyPress.resolve(line.split(separator: "+").map(String.init), layouts: l, browser: browser)
        }
        func sent(_ line: String, _ l: KeyLayouts) -> String? { press(line, l)?.delivered(l) }
        let cmd = CGEventFlags.maskCommand, shift = CGEventFlags.maskShift

        let american = layouts("US"), french = layouts("French"), german = layouts("German"), dvorak = layouts("Dvorak")
        let dvorakCommand = layouts("DVORAK-QWERTYCMD"), russian = layouts("Russian"), arabic = layouts("Arabic")
        check([american, french, german, dvorak, dvorakCommand, russian, arabic].allSatisfy { $0.current != nil }, "the layouts are installed")

        // A US keyboard sends what it always did.
        check(
            KeyMap.codes.keys.filter { $0.count == 1 }.allSatisfy { k in
                press(k, american) == KeyPress(code: KeyMap.code(k)!, flags: []) && press("cmd+" + k, american) == KeyPress(code: KeyMap.code(k)!, flags: cmd)
            }, "US: every key at its own position, with nothing added")
        check(press("cmd+shift+t", american) == KeyPress(code: 17, flags: [cmd, shift]), "US: cmd+shift+t")
        let arrow = CGEventFlags([.maskSecondaryFn, .maskNumericPad])
        check(press("ctrl+right", american).map { KeyMap.deviceFlags($0.code) } == arrow, "ctrl+right carries fn, as Mission Control expects")
        check(press("ctrl+right", american)?.flags == .maskControl, "fn is not held as a modifier")
        check(KeyMap.deviceFlags(KeyMap.code("f5")!) == .maskSecondaryFn && KeyMap.deviceFlags(KeyMap.code("a")!).isEmpty, "F-keys carry fn, letters nothing")

        // French: the shortcuts that went wrong on 22 December (select all quit Notes, zoom in zoomed out).
        check(press("cmd+a", french) == KeyPress(code: 12, flags: cmd), "French: cmd+a is on the US q key")
        check(press("cmd+q", french) == KeyPress(code: 0, flags: cmd), "French: cmd+q is on the US a key")
        check(press("cmd+z", french) == KeyPress(code: 13, flags: cmd) && press("cmd+w", french) == KeyPress(code: 6, flags: cmd), "French: undo and close")
        check(press("cmd+=", french) == KeyPress(code: 44, flags: cmd) && press("cmd+-", french) == KeyPress(code: 24, flags: cmd), "French: zoom in and out")
        check(press("a", french)?.code == 12 && press("a", french)?.text == nil, "French: a letter alone")
        check(press("1", french) == KeyPress(code: 18, flags: shift), "French: typing 1 needs Shift")
        check(press("cmd+1", french) == KeyPress(code: 18, flags: cmd), "French: cmd+1 does not")
        check(press("cmd+3", french) == KeyPress(code: 20, flags: cmd), "French: cmd+3 is not the screenshot shortcut")
        check(press("cmd+shift+3", french) == KeyPress(code: 20, flags: [cmd, shift]), "French: a screenshot when asked")
        check(press("/", french) == KeyPress(code: 47, flags: shift), "French: / needs Shift")
        check(press("cmd+[", french)?.flags == [cmd, shift, .maskAlternate], "French: [ needs Shift and Option")
        check(press("cmd+[", french, browser: true) == KeyPress(code: 123, flags: cmd), "French: back in a browser is cmd+left")
        check(press("cmd+[", american, browser: true) == KeyPress(code: 33, flags: cmd), "US: back stays cmd+[")
        for line in ["cmd+return", "cmd+delete", "shift+tab", "cmd+left", "escape", "f5"] {
            check(press(line, french) == press(line, american), "\(line) does not depend on the layout")
        }

        // German, Dvorak, and Dvorak with QWERTY shortcuts.
        check(press("cmd+z", german)?.code == 16 && press("cmd+y", german)?.code == 6, "German: z and y are swapped")
        check(press("cmd+=", german) == KeyPress(code: 30, flags: cmd), "German: zoom in is the + key")
        check(press("cmd+a", dvorak)?.code == 0 && press("cmd+c", dvorak)?.code == 34 && press("cmd+v", dvorak)?.code == 47, "Dvorak shortcuts")
        check(press("cmd+c", dvorakCommand)?.code == 8 && press("c", dvorakCommand)?.code == 34, "Dvorak - QWERTY ⌘: only shortcuts are QWERTY")

        // No Latin letters: shortcuts still work, and a letter alone is typed as asked.
        check(
            press("cmd+a", russian) == KeyPress(code: 0, flags: cmd) && press("cmd+q", arabic) == KeyPress(code: 12, flags: cmd), "Russian and Arabic shortcuts"
        )
        check(press("a", russian) == KeyPress(code: 0, flags: [], text: "a"), "Russian: a Latin letter is put on the event")
        check(press("ctrl+c", russian) == KeyPress(code: 8, flags: .maskControl), "Russian: ctrl+c")

        // Hover's own shortcuts are registered by position: a layout must not turn another one into "stop".
        check(press("cmd+/", french) == nil && press("cmd+/", american) != nil, "French: cmd+/ would stop Hover")
        check(press("ctrl+d", dvorak) == nil && press("ctrl+d", american) != nil, "Dvorak: ctrl+d is Hover's ctrl+h")
        check(press("ctrl+cmd+d", dvorak) == nil && press("ctrl+cmd+d", american) != nil, "Dvorak: ctrl+cmd+d is Hover's ctrl+cmd+h")

        // Stopping is on the "." key of the layout. While a task runs, the US position works too.
        for (name, l, code) in [("US", american, 47), ("French", french, 43), ("German", german, 47), ("Dvorak", dvorak, 14), ("Russian", russian, 47)] {
            let key = CGKeyCode(code)
            check(StopShortcut.codes(on: l, running: false) == [key], "\(name): ⌘⇧. is one key")
            check(StopShortcut.codes(on: l, running: true) == (code == 47 ? [47] : [key, 47]), "\(name): and the former one during a task")
            check(l.current?.stroke(".", command: true)?.code == key, "\(name): the one that types it")
            check(press("cmd+shift+.", l) == nil, "\(name): Holo cannot stop Hover")
        }
        check(press("cmd+.", french) == nil && press("cmd+.", american) == KeyPress(code: 47, flags: cmd), "French: cmd+. is the same press")
        check(StopShortcut.codes(on: KeyLayouts(current: nil, ascii: nil), running: true) == [47], "no layout to read: the US key")

        // A shortcut held while the user spoke is not sent after their words.
        check(Executor.outdated(heldForVoice: true, interruptedBefore: false, now: true), "held, then words for Hover: dropped")
        check(!Executor.outdated(heldForVoice: true, interruptedBefore: false, now: false), "held for a noise: sent")
        check(!Executor.outdated(heldForVoice: false, interruptedBefore: false, now: true), "a click of the user's keeps today's rule")

        // The layout is read at each press.
        check(KeyLayouts.now(keyboardType: type).current != nil, "the layout in use can be read")

        // The guard judges the key that would be sent, not its name.
        let lost = KeyLayouts(current: nil, ascii: french.current)
        check(press("cmd+a", lost)?.code == 12, "without a readable layout, the one macOS falls back to")
        check(HoloTools.translate(name: "hotkey", args: ["keys": "Meta+Q"]).risky?.label == "Quit the app", "meta is cmd")
        check(HoloTools.translate(name: "hotkey", args: ["keys": "cmd+shift+q"]).risky?.label == "Log out", "logging out is risky")

        // Every installed layout: a letter's shortcut arrives as that letter, or is refused; nothing asked for without
        // quitting, closing or a screenshot turns into one.
        let all =
            TISCreateInputSourceList([kTISPropertyInputSourceType as String: kTISTypeKeyboardLayout as String] as CFDictionary, true)?
            .takeRetainedValue() as? [TISInputSource] ?? []
        var wrong: [String] = [], refused = 0, noStop: [String] = []
        for source in all {
            guard let layout = KeyLayout(source: source, keyboardType: type) else { continue }
            let l = KeyLayouts(current: layout, ascii: us)
            let stop = StopShortcut.codes(on: l, running: false)
            if stop.count != 1 || layout.stroke(".", command: true)?.code != stop[0] { noStop.append(layout.id) }
            for key in KeyMap.codes.keys where key.count == 1 {
                for modifiers in ["cmd", "cmd+shift", "cmd+alt", "ctrl+cmd"] {
                    let line = modifiers + "+" + key
                    guard let p = press(line, l) else { refused += 1; continue }
                    let arrives = p.delivered(l) ?? ""
                    let harmless = HoloTools.destructive(arrives) == nil || HoloTools.destructive(line) != nil
                    let screenshot = p.flags.contains([cmd, shift]) && !p.flags.contains(.maskAlternate) && [20, 21, 22, 23].contains(p.code)
                    let letter = key.first!.isLetter && !arrives.hasSuffix("+" + key)
                    if !harmless || letter || (screenshot && !line.contains("shift")) { wrong.append("\(layout.id) \(line) → \(arrives)") }
                }
            }
        }
        check(all.count > 100 && wrong.isEmpty, "\(all.count) layouts, \(refused) refused, wrong: \(wrong.prefix(12))")
        check(noStop.isEmpty, "⌘⇧. is on the \".\" key of every layout, not of \(noStop)")
    }
#endif
