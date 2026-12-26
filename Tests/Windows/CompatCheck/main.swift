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
        let words = "Déjà vu — 你好 🎉 42 €"
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
            Array(words.utf16).withUnsafeBufferPointer { e?.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress) }
            e?.post(tap: .cghidEventTap)
        }
        try await Task.sleep(nanoseconds: 600_000_000)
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
