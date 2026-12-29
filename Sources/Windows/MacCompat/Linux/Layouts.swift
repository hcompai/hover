#if os(Linux)
    import Carbon.HIToolbox
    import CX11
    import Foundation

    // The keyboard layout, under the names of the Text Input Sources and of UCKeyTranslate: the one X has, whatever it is.

    public final class TISInputSource: @unchecked Sendable {
        let id: String
        init(_ id: String) { self.id = id }
    }

    public let kTISPropertyInputSourceID = "TISPropertyInputSourceID", kTISPropertyInputSourceType = "TISPropertyInputSourceType"
    public let kTISPropertyUnicodeKeyLayoutData = "TISPropertyUnicodeKeyLayoutData", kTISTypeKeyboardLayout = "TISTypeKeyboardLayout"
    public let kTISNotifySelectedKeyboardInputSourceChanged = "HoverKeyboardLayoutChanged"
    public func LMGetKbdType() -> UInt8 { 0 }

    private let current = TISInputSource("org.x.keyboard")
    public func TISCopyCurrentKeyboardLayoutInputSource() -> Unmanaged<TISInputSource>? { .passRetained(current) }
    public func TISCopyCurrentKeyboardInputSource() -> Unmanaged<TISInputSource>? { .passRetained(current) }
    public func TISCopyCurrentASCIICapableKeyboardLayoutInputSource() -> Unmanaged<TISInputSource>? { .passRetained(current) }
    public func TISCopyCurrentASCIICapableKeyboardInputSource() -> Unmanaged<TISInputSource>? { .passRetained(current) }
    @discardableResult public func TISSelectInputSource(_ source: TISInputSource) -> OSStatus { noErr }
    public func TISCreateInputSourceList(_ filter: CFDictionary, _ all: Bool) -> Unmanaged<CFArray>? { .passRetained([current]) }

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
        case kTISPropertyUnicodeKeyLayoutData: made = Unmanaged<CFData>.passRetained(Data([0])).toOpaque()
        default: return nil
        }
        properties[name] = made
        return made
    }

    public struct UCKeyboardLayout { let layout: UInt8 }
    public let kUCKeyActionDown = 0, kUCKeyTranslateNoDeadKeysMask = 1, cmdKey = 0x100, shiftKey = 0x200, optionKey = 0x800, controlKey = 0x1000
    public typealias OptionBits = UInt32

    /// What a key gives. With ⌘ (Ctrl here), what programs take the shortcut for: the key's own character, without Shift.
    public func UCKeyTranslate(
        _ layout: UnsafePointer<UCKeyboardLayout>, _ code: UInt16, _ action: UInt16, _ modifiers: UInt32, _ keyboardType: UInt32, _ options: OptionBits,
        _ dead: UnsafeMutablePointer<UInt32>, _ capacity: Int, _ length: UnsafeMutablePointer<Int>, _ out: UnsafeMutablePointer<UniChar>
    ) -> OSStatus {
        length.pointee = 0
        guard let place = LinuxKey.places[Int(code)] else { return noErr }
        let shift = modifiers & UInt32(shiftKey >> 8) != 0, altGr = modifiers & UInt32(optionKey >> 8) != 0, command = modifiers & UInt32(cmdKey >> 8) != 0
        if command && altGr { return noErr }
        let level: Int32 = command ? 0 : altGr ? 2 : shift ? 1 : 0
        guard let keysym = X11.with({ LinuxKey.keysym($0, place: place, level: level) }), let found = LinuxKey.character(keysym) else { return noErr }
        let units = Array(String(found).utf16)
        guard units.count <= capacity else { return noErr }
        for (i, unit) in units.enumerated() { out[i] = unit }
        length.pointee = units.count
        return noErr
    }
#endif
