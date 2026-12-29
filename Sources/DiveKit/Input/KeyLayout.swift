import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// Where each character is on a keyboard layout, and what a key really sends on it.
///
/// Apps match a shortcut by the character its key gives on the user's layout, not by its position: the US "a" key
/// is "q" on a French keyboard, so ⌘A sent by position quit the app in front.
final class KeyLayout {
    /// A key, and the modifiers its character needs on this layout ("1" needs Shift on a French keyboard).
    struct Stroke: Equatable {
        let code: CGKeyCode
        var extra = CGEventFlags()
    }

    let id: String
    private var plain: [Character: Stroke] = [:]
    private var command: [Character: Stroke] = [:]
    private var commandKeys: [CGKeyCode: Character] = [:]

    /// The main keys only: the keypad has its own digits, which some apps treat differently.
    private static let keys: [CGKeyCode] = (0..<51).filter { ![36, 48, 49].contains($0) } + [93, 94]
    static let digits: [CGKeyCode: Character] = [
        18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9", 29: "0",
    ]

    init(id: String, data: Data, keyboardType: UInt32) {
        self.id = id
        func character(_ code: CGKeyCode, _ modifiers: Int, deadKeys: Bool) -> Character? {
            data.withUnsafeBytes { bytes -> Character? in
                guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return nil }
                var dead: UInt32 = 0, length = 0
                var units = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(
                    layout, code, UInt16(kUCKeyActionDown), UInt32(modifiers >> 8) & 0xFF, keyboardType,
                    deadKeys ? 0 : OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, units.count, &length, &units)
                guard status == noErr, length > 0 else { return nil }
                let text = String(utf16CodeUnits: units, count: length)
                guard text.count == 1, let c = text.first, c.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value != 0x7F }) else { return nil }
                return c
            }
        }
        // The fewest modifiers first, so "a" is never found on a key that needs Option.
        let states: [(Int, CGEventFlags)] = [
            (0, []), (shiftKey, .maskShift), (optionKey, .maskAlternate), (shiftKey | optionKey, [.maskShift, .maskAlternate]),
        ]
        for (modifiers, flags) in states {
            for code in Self.keys {
                // A dead key (^ on a French keyboard) types nothing by itself, but works in a shortcut.
                if let c = character(code, modifiers, deadKeys: true), plain[c] == nil { plain[c] = Stroke(code: code, extra: flags) }
                // Some layouts change under ⌘: "Dvorak - QWERTY ⌘", and most layouts without Latin letters.
                if let c = character(code, modifiers | cmdKey, deadKeys: false) {
                    if command[c] == nil { command[c] = Stroke(code: code, extra: flags) }
                    if modifiers == 0 { commandKeys[code] = c }
                }
            }
        }
    }

    convenience init?(source: TISInputSource, keyboardType: UInt32) {
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        self.init(id: Self.identifier(source), data: data, keyboardType: keyboardType)
    }

    static func identifier(_ source: TISInputSource) -> String {
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return "" }
        return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
    }

    /// The key for a character, typed on its own or as part of a ⌘ shortcut. Nil: this layout has none.
    func stroke(_ c: Character, command isCommand: Bool) -> Stroke? { isCommand ? command[c] ?? plain[c] : plain[c] }

    /// What an app takes a ⌘ shortcut on this key for.
    func commandCharacter(_ code: CGKeyCode) -> Character? { commandKeys[code] }
}

/// The layout keys are sent to now, and the one macOS uses for shortcuts when it has no Latin letters.
struct KeyLayouts {
    let current: KeyLayout?
    let ascii: KeyLayout?

    @MainActor private static var known: [String: KeyLayout] = [:]

    /// Read at each key press, so a layout changed while Hover runs is followed. Building a table takes about a
    /// millisecond, once per layout.
    @MainActor static func now(keyboardType: UInt32) -> KeyLayouts {
        func layout(_ source: Unmanaged<TISInputSource>?) -> KeyLayout? {
            guard let source = source?.takeRetainedValue() else { return nil }
            let key = "\(KeyLayout.identifier(source))/\(keyboardType)"
            if let found = known[key] { return found }
            let built = KeyLayout(source: source, keyboardType: keyboardType)
            known[key] = built
            return built
        }
        // The layout under an input method (Pinyin, Japanese…), not the method itself.
        return KeyLayouts(
            current: layout(TISCopyCurrentKeyboardLayoutInputSource()),
            ascii: layout(TISCopyCurrentASCIICapableKeyboardLayoutInputSource()))
    }
}

/// One key press, ready to send.
struct KeyPress: Equatable {
    let code: CGKeyCode
    /// Every modifier to hold, those asked for and those the layout needs.
    let flags: CGEventFlags
    /// The character to put on the event, when no key of the user's layout types it.
    var text: String?

    static let modifiers: [(name: String, flag: CGEventFlags, code: CGKeyCode)] = [
        ("ctrl", .maskControl, CGKeyCode(kVK_Control)), ("alt", .maskAlternate, CGKeyCode(kVK_Option)),
        ("shift", .maskShift, CGKeyCode(kVK_Shift)), ("cmd", .maskCommand, CGKeyCode(kVK_Command)),
        ("fn", .maskSecondaryFn, CGKeyCode(kVK_Function)),
    ]

    /// "cmd+shift+t": the modifiers in one order, then the key.
    static func name(_ flags: CGEventFlags, _ key: String) -> String {
        (modifiers.filter { flags.contains($0.flag) }.map(\.name) + [key]).joined(separator: "+")
    }

    /// The key press that means `keys` on the user's layout. Throws for an unknown key, and rather than send
    /// something else than what was asked: a shortcut that would quit, close or take a screenshot instead.
    static func resolve(_ keys: [String], held: CGEventFlags = [], layouts: KeyLayouts, browser: Bool = false) throws -> KeyPress {
        var asked = held
        var main: String?
        for k in keys {
            if let m = KeyMap.modifier(k) {
                asked.insert(m.flag)
            } else if KeyMap.code(k) != nil {
                main = k.lowercased()
            } else {
                throw InputError("Unknown key \(k).")
            }
        }
        guard let main, let position = KeyMap.code(main) else { throw InputError("No key to press.") }
        // Return, arrows, F-keys: the same key on every layout.
        guard main.count == 1, let c = main.first else { return KeyPress(code: position, flags: asked) }

        let isCommand = asked.contains(.maskCommand)
        var layout = layouts.current, text: String?
        var stroke = layout?.stroke(c, command: isCommand)
        // ⌘1 is the "1" key even where typing 1 needs Shift (French), as in macOS and Chrome: with Shift, ⌘3 would take
        // a screenshot.
        let isShortcut = !asked.isDisjoint(with: [.maskCommand, .maskControl, .maskAlternate])
        if isShortcut, let s = stroke, s.extra.contains(.maskShift), KeyLayout.digits[s.code] == c { stroke = .init(code: s.code) }
        if isCommand, let l = layout {
            // ⌘= is written for the US key that also has "+" (zoom in): elsewhere, the key with "+".
            if c == "=", stroke?.extra.isEmpty == false, let plus = l.stroke("+", command: true), !takesScreenshot(plus.code, asked.union(plus.extra)) {
                stroke = plus
            }
            // Back and forward need Option on French and German keyboards, which browsers do not accept.
            if browser, asked == .maskCommand, c == "[" || c == "]", stroke?.extra.contains(.maskAlternate) != false {
                return KeyPress(code: CGKeyCode(c == "[" ? kVK_LeftArrow : kVK_RightArrow), flags: asked)
            }
        }
        #if os(Windows) || os(Linux)
            if let s = stroke, isShortcut {
                // A program takes a shortcut for the letter or the digit of its key: on a French keyboard "-" is on the 6, and Ctrl+6 is
                // another tab. The keypad has its own + and -.
                let taken = layout?.commandCharacter(s.code)
                if isCommand, taken != c, !(c == "=" && taken == "+") {
                    guard let pad = [Character("="): kVK_ANSI_KeypadPlus, "-": kVK_ANSI_KeypadMinus][c] else {
                        throw InputError("\(name(asked, main)) is not on the user's keyboard layout. Use a menu or a button.")
                    }
                    return KeyPress(code: CGKeyCode(pad), flags: asked)
                }
            } else if stroke?.extra.contains(.maskAlternate) == true {
                // AltGr: typed as text, as the left Alt would open a menu.
                return KeyPress(code: position, flags: asked, text: main)
            }
        #endif
        if stroke == nil {
            // No such character here (a Cyrillic or Arabic layout): the key of the layout macOS falls back to.
            layout = layouts.ascii
            stroke = layout?.stroke(c, command: isCommand)
            if !isShortcut { text = asked.contains(.maskShift) ? main.uppercased() : main }
        }
        let press = KeyPress(code: stroke?.code ?? position, flags: asked.union(stroke?.extra ?? []), text: text)
        try press.check(asked: name(asked, main), layouts: layouts)
        // ⌘/ is ⌘⇧ and the US "." key on a French keyboard, and ⌘. is ⌘⇧ and its own "." key: both stop Hover.
        let stops = press.flags == [.maskCommand, .maskShift] && StopShortcut.codes(on: layouts, running: true).contains(press.code)
        if stops || (press.code != position || press.flags != asked) && own.contains(where: { $0.code == press.code && $0.flags == press.flags }) {
            throw InputError("\(name(asked, main)) is one of Hover's own shortcuts on the user's keyboard layout. Use a menu or a button.")
        }
        return press
    }

    /// ⌘⇧3 to ⌘⇧6, which macOS takes by position before any app sees them.
    private static func takesScreenshot(_ code: CGKeyCode, _ flags: CGEventFlags) -> Bool {
        #if os(Windows) || os(Linux)
            return false  // Ctrl+Shift+3 takes none there
        #else
            return flags.contains([.maskCommand, .maskShift]) && !flags.contains(.maskAlternate) && [20, 21, 23, 22].contains(code)
        #endif
    }

    /// What the front app will take this press for, e.g. "cmd+q"; nil when it is not a ⌘ shortcut.
    func delivered(_ layouts: KeyLayouts) -> String? {
        guard flags.contains(.maskCommand) else { return nil }
        let here = layouts.current?.commandCharacter(code)
        let c = here.flatMap { $0.isASCII ? $0 : nil } ?? layouts.ascii?.commandCharacter(code) ?? here
        guard let c else { return nil }
        return Self.name(flags, String(c).lowercased())
    }

    /// Hover's own global shortcuts that are registered by position: show, hands-free, talk.
    static let own: [KeyPress] = [
        KeyPress(code: CGKeyCode(kVK_ANSI_H), flags: [.maskControl, .maskCommand]),
        KeyPress(code: CGKeyCode(kVK_ANSI_V), flags: [.maskControl, .maskAlternate]), KeyPress(code: CGKeyCode(kVK_ANSI_H), flags: .maskControl),
    ]

    private func check(asked: String, layouts: KeyLayouts) throws {
        if let sent = delivered(layouts), sent != asked, let harm = HoloTools.destructive(sent), HoloTools.destructive(asked) == nil {
            throw InputError("\(asked) is not on the user's keyboard layout: it would be taken as \(sent) (\(harm.lowercased())). Use a menu or a button.")
        }
        if Self.takesScreenshot(code, flags), !(asked.contains("shift+") && KeyLayout.digits[code].map { asked.hasSuffix(String($0)) } == true) {
            throw InputError("\(asked) is not on the user's keyboard layout: it would take a screenshot. Use a menu or a button.")
        }
    }
}

/// The keys that stop Hover with ⌘ and ⇧ held.
public enum StopShortcut {
    /// Where "." is on a US keyboard, the only place Hover used to listen: ":" on a French one.
    static let former = CGKeyCode(kVK_ANSI_Period)

    /// The key that types "." on this layout. While a task runs, also the former one, for whoever is used to it:
    /// the rest of the time it belongs to the apps (⌘/ on a French keyboard).
    static func codes(on layouts: KeyLayouts, running: Bool) -> [CGKeyCode] {
        let found = [layouts.current, layouts.ascii].lazy.compactMap { $0?.stroke(".", command: true) }.first { !$0.extra.contains(.maskAlternate) }
        let key = found?.code ?? former
        return running && key != former ? [key, former] : [key]
    }

    /// For the layout in use now.
    @MainActor public static func codes(running: Bool) -> [UInt32] {
        codes(on: .now(keyboardType: UInt32(LMGetKbdType())), running: running).map(UInt32.init)
    }
}
