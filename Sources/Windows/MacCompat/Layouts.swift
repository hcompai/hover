import Carbon.HIToolbox
import Foundation
import WinSDK

// Keyboard layouts, under the names of the Text Input Sources and of UCKeyTranslate. A layout's "data" is its Windows handle.

public final class TISInputSource: @unchecked Sendable {
    let id: String, layout: HKL
    init(_ id: String, _ layout: HKL) { (self.id, self.layout) = (id, layout) }
}

public let kTISPropertyInputSourceID = "TISPropertyInputSourceID", kTISPropertyInputSourceType = "TISPropertyInputSourceType"
public let kTISPropertyUnicodeKeyLayoutData = "TISPropertyUnicodeKeyLayoutData", kTISTypeKeyboardLayout = "TISTypeKeyboardLayout"
public let kTISNotifySelectedKeyboardInputSourceChanged = "HoverKeyboardLayoutChanged"
public func LMGetKbdType() -> UInt8 { 0 }

/// The Mac's names of the layouts the shared code or its tests ask for.
private let known: [(name: String, klid: String)] = [
    ("US", "00000409"), ("French", "0000040c"), ("German", "00000407"), ("Dvorak", "00010409"), ("Russian", "00000419"), ("Arabic", "00000401"),
    ("British", "00000809"), ("Spanish", "0000040a"), ("Italian", "00000410"), ("Portuguese", "00000816"), ("Belgian", "00000813"),
    ("SwissFrench", "0000100c"), ("Canadian-CSA", "00011009"), ("Bépo", "0002040c"), ("AZERTY-AFNOR", "0001040c"), ("Polish", "00000415"),
    ("Swedish", "0000041d"), ("Turkish", "0000041f"), ("Greek", "00000408"), ("Hebrew", "0000040d"),
]

private func load(_ klid: String) -> HKL? { klid.withCString(encodedAs: UTF16.self) { LoadKeyboardLayoutW($0, UINT(KLF_NOTELLSHELL)) } }

private func registered() -> [String] {
    var root: HKEY?
    let path = "SYSTEM\\CurrentControlSet\\Control\\Keyboard Layouts"
    guard path.withCString(encodedAs: UTF16.self, { RegOpenKeyExW(HKEY_LOCAL_MACHINE, $0, 0, 0x20019, &root) }) == ERROR_SUCCESS else { return [] }
    defer { RegCloseKey(root) }
    var out: [String] = [], name = [WCHAR](repeating: 0, count: 64), size = DWORD(64), i: DWORD = 0
    while RegEnumKeyExW(root, i, &name, &size, nil, nil, nil, nil) == ERROR_SUCCESS {
        out.append(String(decodingCString: name, as: UTF16.self))
        (size, i) = (64, i + 1)
    }
    return out
}

private func source(_ layout: HKL?) -> Unmanaged<TISInputSource>? {
    guard let layout else { return nil }
    return .passRetained(TISInputSource("hkl.\(String(UInt(bitPattern: layout), radix: 16))", layout))
}

/// The layout of the window that gets the keys.
public func TISCopyCurrentKeyboardLayoutInputSource() -> Unmanaged<TISInputSource>? { source(WindowsKey.layout) }
/// An input method (Pinyin, Japanese…) lets through the text Hover sends as characters: there is no need to leave it.
public func TISCopyCurrentKeyboardInputSource() -> Unmanaged<TISInputSource>? { source(WindowsKey.layout) }

/// The user's own layout with Latin letters. Only what is installed: loading another one would add it to the user's list.
public func TISCopyCurrentASCIICapableKeyboardLayoutInputSource() -> Unmanaged<TISInputSource>? {
    let current = WindowsKey.layout
    var list = [HKL?](repeating: nil, count: 64)
    let count = Int(GetKeyboardLayoutList(Int32(list.count), &list))
    let latin = ([current] + list.prefix(count)).first { layout in
        guard let layout else { return false }
        return character(layout, scan: 0x1E, shift: false, altGr: false).map(\.isASCII) == true
    }
    return source(latin ?? current)
}
public func TISCopyCurrentASCIICapableKeyboardInputSource() -> Unmanaged<TISInputSource>? { TISCopyCurrentASCIICapableKeyboardLayoutInputSource() }
@discardableResult public func TISSelectInputSource(_ source: TISInputSource) -> OSStatus { noErr }

public func TISCreateInputSourceList(_ filter: CFDictionary, _ all: Bool) -> Unmanaged<CFArray>? {
    let id = filter[kTISPropertyInputSourceID] as? String
    // All of them: those Windows comes with.
    if id == nil {
        let every = registered().compactMap { klid in load(klid).map { TISInputSource("com.apple.keylayout." + klid, $0) } }
        return .passRetained(every)
    }
    let found = known.filter { id == nil || id == "com.apple.keylayout." + $0.name }
    return .passRetained(found.compactMap { entry in load(entry.klid).map { TISInputSource("com.apple.keylayout." + entry.name, $0) } })
}

private let propertyLock = NSLock()
nonisolated(unsafe) private var properties: [String: UnsafeMutableRawPointer] = [:]
/// The value stays valid, as Apple's does while its source lives.
public func TISGetInputSourceProperty(_ source: TISInputSource, _ key: CFString) -> UnsafeMutableRawPointer? {
    propertyLock.lock()
    defer { propertyLock.unlock() }
    let name = source.id + "/" + key
    if let found = properties[name] { return found }
    let made: UnsafeMutableRawPointer
    switch key {
    case kTISPropertyInputSourceID: made = Unmanaged<CFString>.passRetained(source.id).toOpaque()
    case kTISPropertyInputSourceType: made = Unmanaged<CFString>.passRetained(kTISTypeKeyboardLayout).toOpaque()
    case kTISPropertyUnicodeKeyLayoutData:
        made = Unmanaged<CFData>.passRetained(withUnsafeBytes(of: UInt(bitPattern: source.layout)) { Data($0) }).toOpaque()
    default: return nil
    }
    properties[name] = made
    return made
}

public struct UCKeyboardLayout { let layout: UInt }
public let kUCKeyActionDown = 0, kUCKeyTranslateNoDeadKeysMask = 1, cmdKey = 0x100, shiftKey = 0x200, optionKey = 0x800, controlKey = 0x1000
public typealias OptionBits = UInt32

private func character(_ layout: HKL, scan: WORD, shift: Bool, altGr: Bool, dead: Bool = false) -> Character? {
    let vk = MapVirtualKeyExW(UINT(scan), UINT(MAPVK_VSC_TO_VK_EX), layout)
    guard vk != 0 else { return nil }
    var keys = [BYTE](repeating: 0, count: 256), out = [WCHAR](repeating: 0, count: 8)
    if shift { keys[Int(VK_SHIFT)] = 0x80 }
    if altGr { keys[Int(VK_CONTROL)] = 0x80; keys[Int(VK_MENU)] = 0x80 }
    // 4: the dead key the user has begun is left as it is.
    let n = ToUnicodeEx(vk, UINT(scan), keys, &out, Int32(out.count), 4, layout)
    guard n > 0 || (n < 0 && dead) else { return nil }
    let text = String(utf16CodeUnits: out, count: n < 0 ? 1 : Int(n))
    return text.count == 1 ? text.first : nil
}

/// What a key gives. With ⌘ (Ctrl here), what programs take the shortcut for: the letter or the digit of its virtual key, which
/// even a Cyrillic layout has, else the character the key types alone.
public func UCKeyTranslate(
    _ layout: UnsafePointer<UCKeyboardLayout>, _ code: UInt16, _ action: UInt16, _ modifiers: UInt32, _ keyboardType: UInt32, _ options: OptionBits,
    _ dead: UnsafeMutablePointer<UInt32>, _ capacity: Int, _ length: UnsafeMutablePointer<Int>, _ out: UnsafeMutablePointer<UniChar>
) -> OSStatus {
    length.pointee = 0
    guard let handle = HKL(bitPattern: layout.pointee.layout), let scan = WindowsKey.places[Int(code)] else { return noErr }
    let shift = modifiers & UInt32(shiftKey >> 8) != 0, altGr = modifiers & UInt32(optionKey >> 8) != 0
    var found: Character?
    if modifiers & UInt32(cmdKey >> 8) != 0 {
        guard !altGr else { return noErr }
        let vk = MapVirtualKeyExW(UINT(scan), UINT(MAPVK_VSC_TO_VK_EX), handle)
        if (0x30...0x39).contains(vk) || (0x41...0x5A).contains(vk) {
            found = Character(UnicodeScalar(UInt8(vk))).lowercased().first
        } else {
            found = character(handle, scan: scan, shift: shift, altGr: false, dead: true)
        }
    } else {
        found = character(handle, scan: scan, shift: shift, altGr: altGr, dead: options & OptionBits(kUCKeyTranslateNoDeadKeysMask) != 0)
    }
    guard let found else { return noErr }
    let units = Array(String(found).utf16)
    guard units.count <= capacity else { return noErr }
    for (i, unit) in units.enumerated() { out[i] = unit }
    length.pointee = units.count
    return noErr
}
