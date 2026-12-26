import CHoverWin
import Foundation
import WinSDK

/// A menu of Windows' own, made again each time it opens.
@MainActor public final class NSMenu {
    public var items: [NSMenuItem]
    public init(_ items: [NSMenuItem] = []) { self.items = items }

    /// At the pointer. Comes back once it is closed, what was chosen being done after that.
    public func popUp() {
        var p = POINT()
        GetCursorPos(&p)
        var lines: [NSMenuItem] = []
        guard let menu = build(&lines), let owner = Heart.shared.window else { return }
        defer { DestroyMenu(menu) }
        let before = GetForegroundWindow()
        // Windows closes a menu on a click elsewhere only when its owner is in front.
        Foreground.give(to: owner)
        let right = GetSystemMetrics(SM_MENUDROPALIGNMENT) != 0 ? TPM_RIGHTALIGN : TPM_LEFTALIGN
        let chosen = hv_menu_pick(menu, UINT(right | TPM_NONOTIFY | TPM_RIGHTBUTTON), p.x, p.y, owner, NSApplication.isDark)
        PostMessageW(owner, UINT(WM_NULL), 0, 0)
        if let before, IsWindow(before), GetForegroundWindow() == owner || GetForegroundWindow() == nil { Foreground.give(to: before) }
        guard chosen > 0, lines.indices.contains(Int(chosen) - 1) else { return }
        let line = lines[Int(chosen) - 1]
        DispatchQueue.main.async { line.run?() }
    }
    private func build(_ lines: inout [NSMenuItem]) -> HMENU? {
        guard let menu = CreatePopupMenu() else { return nil }
        for item in items {
            if item.isSeparator { AppendMenuW(menu, UINT(MF_SEPARATOR), 0, nil); continue }
            // An "&" would underline the letter after it.
            let title = item.title.replacingOccurrences(of: "&", with: "&&") + (item.keys.isEmpty ? "" : "\t" + item.keys)
            var flags = item.isEnabled && (item.run != nil || item.submenu != nil) ? MF_STRING : MF_STRING | MF_GRAYED, id = UInt64(0)
            if item.isOn { flags |= MF_CHECKED }
            if let sub = item.submenu?.build(&lines) {
                flags |= MF_POPUP
                id = UInt64(UInt(bitPattern: sub))
            } else {
                lines.append(item)
                id = UInt64(lines.count)
            }
            title.withCString(encodedAs: UTF16.self) { _ = AppendMenuW(menu, UINT(flags), id, $0) }
        }
        return menu
    }
}
@MainActor public final class NSMenuItem {
    public let title: String, keys: String
    public var isEnabled = true, isOn = false, submenu: NSMenu?
    /// It goes on and off, or it is one of several of which one is on.
    public var isSwitch = false, isChoice = false
    public let run: (() -> Void)?, isSeparator: Bool
    /// Something that goes on and off.
    public convenience init(_ title: String, on: Bool, run: @escaping () -> Void) {
        self.init(title, run: run)
        (isOn, isSwitch) = (on, true)
    }
    /// Lines of its own.
    public convenience init(_ title: String, menu: NSMenu) {
        self.init(title)
        submenu = menu
    }
    /// `keys`: its shortcut, as it is shown.
    public init(_ title: String, keys: String = "", run: (() -> Void)? = nil) { (self.title, self.keys, self.run, isSeparator) = (title, keys, run, false) }
    private init() { (title, keys, run, isSeparator) = ("", "", nil, true) }
    public static func separator() -> NSMenuItem { NSMenuItem() }
}
