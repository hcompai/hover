@_exported import Foundation

// The few Core Foundation names the shared code uses. Swift on Windows has no bridging, so each one is the Swift type it
// would have been bridged to.
public typealias CFString = String
public typealias CFData = Data
public typealias CFArray = [Any]
public typealias CFDictionary = [String: Any]
public typealias CFTypeRef = Any
public typealias CFIndex = Int
public typealias CFTypeID = UInt
public typealias OSStatus = Int32
public typealias UniChar = UInt16
// swift-format-ignore: TypeNamesShouldBeCapitalized
public typealias pid_t = Int32

public let kCFBooleanTrue: CFTypeRef = true
public let kCFBooleanFalse: CFTypeRef = false
public let noErr: OSStatus = 0

public struct CFRange: Equatable, Sendable {
    public var location: Int, length: Int
    public init(location: Int, length: Int) { self.location = location; self.length = length }
    public init() { (location, length) = (0, 0) }
}

/// A type the shared code compares by identity through `CFEqual`.
public protocol CFIdentity { func isSame(as other: Any) -> Bool }

public func CFEqual(_ a: CFTypeRef?, _ b: CFTypeRef?) -> Bool {
    guard let a, let b else { return a == nil && b == nil }
    if let a = a as? CFIdentity { return a.isSame(as: b) }
    if let a = a as? AnyHashable, let b = b as? AnyHashable { return a == b }
    return false
}

private enum TypeID { static let other: CFTypeID = 0, axValue: CFTypeID = 1, axElement: CFTypeID = 2, boolean: CFTypeID = 3, string: CFTypeID = 4 }

public func CFGetTypeID(_ value: CFTypeRef) -> CFTypeID {
    // `1 as? Bool` succeeds for a number, so a boolean is told by its own type and never by a cast.
    if type(of: value) == Bool.self { return TypeID.boolean }
    if let number = value as? NSNumber { return number === NSNumber(value: true) || number === NSNumber(value: false) ? TypeID.boolean : TypeID.other }
    switch value {
    case is AXValue: return TypeID.axValue
    case is AXUIElement: return TypeID.axElement
    case is String: return TypeID.string
    default: return TypeID.other
    }
}
public func AXValueGetTypeID() -> CFTypeID { TypeID.axValue }
public func AXUIElementGetTypeID() -> CFTypeID { TypeID.axElement }
public func CFBooleanGetTypeID() -> CFTypeID { TypeID.boolean }
public func CFStringGetTypeID() -> CFTypeID { TypeID.string }
