import Foundation
import MacCompat
import WinSDK

// What the shared code relies on, checked against the real Windows: run it in a desktop session.
SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT(bitPattern: -4))  // per monitor, version 2

setvbuf(stdout, nil, _IONBF, 0)

var failures = 0, checks = 0
func check(_ ok: Bool, _ what: String) {
    checks += 1
    if !ok { failures += 1 }
    print((ok ? "✓ " : "✗ ") + what)
}

if CommandLine.arguments.count > 2, CommandLine.arguments[1] == "network" {
    try await networkChecks(CommandLine.arguments[2])
    print("\(checks - failures)/\(checks)")
    exit(failures == 0 ? 0 : 1)
}

// What Accessibility says of the field that has the keyboard, for a look by hand.
if CommandLine.arguments.last == "field" {
    if CommandLine.arguments.count > 2, let wait = Double(CommandLine.arguments[1]) { Thread.sleep(forTimeInterval: wait) }
    var found: CFTypeRef?
    AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute as CFString, &found)
    guard let field = found as? AXUIElement else { print("no focused field"); exit(1) }
    for name in [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXSelectedTextRangeAttribute] {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(field, name as CFString, &value)
        print(name, status, (value as? String)?.debugDescription ?? value.map { "\($0)" } ?? "nothing")
    }
    exit(0)
}

languageChecks()

// Displays of several scales, side by side, above and to the left: every pixel has one place, and finds its way back.
for (name, displays) in [
    (
        "a laptop at 150 % and a screen at 100 %",
        [(CGRect(x: 0, y: 0, width: 2880, height: 1800), 1.5), (CGRect(x: 2880, y: 200, width: 1920, height: 1080), 1.0)]
    ),
    (
        "a 4K screen at 200 %, one on its left and one above",
        [
            (CGRect(x: 0, y: 0, width: 3840, height: 2160), 2.0), (CGRect(x: -2560, y: -300, width: 2560, height: 1440), 1.25),
            (CGRect(x: 400, y: -1080, width: 1920, height: 1080), 1.0),
        ]
    ),
] as [(String, [(CGRect, CGFloat)])] {
    NSScreen.pretend(displays.map { (pixels: $0.0, scale: $0.1) })
    let screens = NSScreen.screens
    check(
        zip(screens, displays).allSatisfy { $0.frame.width == $1.0.width / $1.1 && $0.pixels($0.frame) == $1.0 } && screens[0].frame.minY == 0,
        "\(name): each has its size")
    check(
        screens.indices.allSatisfy { i in screens.indices.allSatisfy { i == $0 || !screens[i].frame.insetBy(dx: 0.5, dy: 0.5).intersects(screens[$0].frame) } },
        "none covers another")
    var astray = 0
    for (screen, display) in zip(screens, displays) {
        for x in stride(from: display.0.minX, to: display.0.maxX, by: 97) {
            for y in stride(from: display.0.minY, to: display.0.maxY, by: 89) {
                let p = NSScreen.point(CGPoint(x: x, y: y)), back = screen.pixels(CGRect(x: p.x, y: p.y, width: 0.001, height: 0.001))
                if !screen.frame.insetBy(dx: -0.01, dy: -0.01).contains(p) || abs(back.minX - x) > 1 || abs(back.minY - y) > 1 { astray += 1 }
            }
        }
    }
    check(astray == 0, "every pixel finds its way back: \(astray) do not")
}
NSScreen.forget()

// A number is never taken for a boolean, nor the other way round.
let one: Any = NSNumber(value: 1), yes: Any = true
check(CFGetTypeID(yes) == CFBooleanGetTypeID() && CFGetTypeID(NSNumber(value: true)) == CFBooleanGetTypeID(), "true is a boolean")
check(CFGetTypeID(one) != CFBooleanGetTypeID() && CFGetTypeID(NSNumber(value: 0)) != CFBooleanGetTypeID(), "1 and 0 are not booleans")
let parsed = try JSONSerialization.jsonObject(with: Data(#"{"a":true,"b":1}"#.utf8)) as! [String: Any]
check(CFGetTypeID(parsed["a"]!) == CFBooleanGetTypeID() && CFGetTypeID(parsed["b"]!) != CFBooleanGetTypeID(), "nor in parsed JSON")

check(AXIsProcessTrusted(), "UI Automation answers")
let screen = CGDisplayBounds(CGMainDisplayID())
check(screen.width >= 800 && screen.height >= 600, "the main display is \(Int(screen.width))x\(Int(screen.height))")

/// Opens a program, waits for its window.
@MainActor func open(_ path: String) async throws -> NSRunningApplication {
    let app = try await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: .init())
    for _ in 0..<50 where NSWorkspace.shared.frontmostApplication != app { app.activate(); try await Task.sleep(nanoseconds: 100_000_000) }
    return app
}
func attribute(_ e: AXUIElement, _ name: String) -> Any? {
    var v: CFTypeRef?
    return AXUIElementCopyAttributeValue(e, name, &v) == .success ? v : nil
}
func find(_ e: AXUIElement, _ depth: Int = 0, where fits: (AXUIElement) -> Bool) -> AXUIElement? {
    if fits(e) { return e }
    guard depth < 14 else { return nil }
    for child in attribute(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] { if let hit = find(child, depth + 1, where: fits) { return hit } }
    return nil
}
func key(_ code: CGKeyCode, _ down: Bool) { CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)?.post(tap: .cghidEventTap) }

do {
    let app = try await open("C:\\Windows\\System32\\notepad.exe")
    check(NSWorkspace.shared.frontmostApplication == app && app.bundleIdentifier == "com.apple.TextEdit", "Notepad is in front: \(app.localizedName ?? "")")
    try await Task.sleep(nanoseconds: 1_500_000_000)
    let root = AXUIElementCreateApplication(app.processIdentifier)
    let windows = attribute(root, kAXWindowsAttribute) as? [AXUIElement] ?? []
    check(!windows.isEmpty, "its windows are listed: \(windows.compactMap { attribute($0, kAXTitleAttribute) as? String })")
    let field = windows.lazy.compactMap { find($0) { attribute($0, kAXRoleAttribute) as? String == "AXTextArea" } }.first
    check(field != nil, "its text area is found")
    if let field {
        AXUIElementSetAttributeValue(field, kAXFocusedAttribute, kCFBooleanTrue)
        // As `InputDriver.type` does, on several keyboards: what is not on the one in use is typed too.
        func write(_ words: String) async throws {
            for letter in words {
                for down in [true, false] {
                    let e = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
                    Array(letter.utf16).withUnsafeBufferPointer { e?.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress) }
                    e?.post(tap: .cghidEventTap)
                }
                try await Task.sleep(nanoseconds: letter.utf16.allSatisfy(CGEvent.isTyped) ? 3_000_000 : 16_000_000)
            }
            try await Task.sleep(nanoseconds: 600_000_000)
        }
        let front = GetForegroundWindow(), before = GetKeyboardLayout(GetWindowThreadProcessId(front, nil))
        for (name, code) in [("French", "0000040C"), ("German", "00000407"), ("Swiss", "0000100C"), ("Spanish", "0000040A"), ("American", "00000409")] {
            let layout = code.withCString(encodedAs: UTF16.self) { LoadKeyboardLayoutW($0, 0) }
            PostMessageW(front, UINT(WM_INPUTLANGCHANGEREQUEST), 0, LPARAM(Int(bitPattern: layout)))
            try await Task.sleep(nanoseconds: 400_000_000)
            check(GetKeyboardLayout(GetWindowThreadProcessId(front, nil)) == layout, "\(name) keyboard in use")
            let all = "aaa BOOK qwertz azerty 1234 @#{[|\\~^`¨ êïñß «É» ;,:!?./§ user@example.com https://a.b/c?d=e&f=100% 你好 🎉 €"
            try await write(all)
            let got = attribute(field, kAXValueAttribute) as? String ?? ""
            check(got.contains(all), "typed on a \(name) keyboard: \(got.debugDescription)")
            AXUIElementSetAttributeValue(field, kAXValueAttribute, "" as CFString)
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        PostMessageW(front, UINT(WM_INPUTLANGCHANGEREQUEST), 0, LPARAM(Int(bitPattern: before)))
        try await Task.sleep(nanoseconds: 300_000_000)
        let words = "Déjà vu — 你好 🎉 42 €"
        try await write(words)
        let read = attribute(field, kAXValueAttribute) as? String ?? ""
        check(read.contains(words), "typed text is read back whole: \(read.debugDescription)")
        key(0x37, true); key(0x00, true); key(0x00, false); key(0x37, false)  // ⌘A, which is Ctrl+A here
        try await Task.sleep(nanoseconds: 300_000_000)
        var r = CFRange(location: 0, length: 0)
        if let v = attribute(field, kAXSelectedTextRangeAttribute) as? AXValue { AXValueGetValue(v, .cfRange, &r) }
        check(r.location == 0 && r.length >= words.utf16.count, "select all selects it: \(r.location), \(r.length)")
        if let frame = attribute(field, kAXPositionAttribute) as? AXValue {
            var p = CGPoint.zero
            AXValueGetValue(frame, .cgPoint, &p)
            let target = CGPoint(x: p.x + 60, y: p.y + 40)
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: target, mouseButton: .left)?.post(tap: .cghidEventTap)
            try await Task.sleep(nanoseconds: 100_000_000)
            let now = CGEvent(source: nil)!.location
            check(abs(now.x - target.x) <= 1 && abs(now.y - target.y) <= 1, "the pointer goes where it is sent: \(now) for \(target)")
            var hit: AXUIElement?
            let code = AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(target.x), Float(target.y), &hit)
            check(code == .success && hit.map { CFEqual($0, field) } == true, "and the text area is what is there")
        }
        try await screenChecks(app, words: "42 €")
        key(0x37, true)
        key(0x00, true)
        key(0x00, false)
        key(0x37, false)
        key(0x33, true); key(0x33, false)
    }
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    let mine = list.first { $0[kCGWindowOwnerPID] as? Int32 == app.processIdentifier }
    check(mine?[kCGWindowNumber] as? CGWindowID != nil && mine?[kCGWindowLayer] as? Int == 0, "the window list has it, with a number and a layer")
}
print("\(checks - failures)/\(checks)")
exit(failures == 0 ? 0 : 1)
