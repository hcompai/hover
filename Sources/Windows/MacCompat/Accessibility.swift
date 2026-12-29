import CHoverWin
#if os(Windows)
    import WinSDK
#endif

// Apple's Accessibility calls over UI Automation. Roles, attributes and errors keep Apple's names and meaning, so the shared
// code reads a Windows app as it reads a Mac one. What cannot be read is `.cannotComplete`, never "nothing there": the code that
// hides private windows depends on the difference.

public enum AXError: Int32, Sendable {
    case success = 0, failure = -25200, illegalArgument = -25201, invalidUIElement = -25202, cannotComplete = -25204
    case attributeUnsupported = -25205, actionUnsupported = -25206, notImplemented = -25208, apiDisabled = -25211, noValue = -25212

    init(_ status: HVStatus, none: AXError) {
        switch status {
        case HV_OK: self = .success
        case HV_NONE: self = none
        case HV_GONE: self = .invalidUIElement
        default: self = .cannotComplete
        }
    }
}

public enum AXValueType: Sendable { case cgPoint, cgSize, cgRect, cfRange, axError, illegal }

public final class AXValue: CFIdentity, @unchecked Sendable {
    enum Content: Equatable { case point(CGPoint), size(CGSize), rect(CGRect), range(CFRange), error(AXError) }
    let content: Content
    init(_ content: Content) { self.content = content }
    public func isSame(as other: Any) -> Bool { (other as? AXValue)?.content == content }
}

public func AXValueCreate(_ type: AXValueType, _ pointer: UnsafeRawPointer) -> AXValue? {
    switch type {
    case .cgPoint: return AXValue(.point(pointer.load(as: CGPoint.self)))
    case .cgSize: return AXValue(.size(pointer.load(as: CGSize.self)))
    case .cgRect: return AXValue(.rect(pointer.load(as: CGRect.self)))
    case .cfRange: return AXValue(.range(pointer.load(as: CFRange.self)))
    case .axError: return AXValue(.error(pointer.load(as: AXError.self)))
    case .illegal: return nil
    }
}

@discardableResult public func AXValueGetValue(_ value: AXValue, _ type: AXValueType, _ out: UnsafeMutableRawPointer) -> Bool {
    switch (value.content, type) {
    case (.point(let v), .cgPoint): out.storeBytes(of: v, as: CGPoint.self)
    case (.size(let v), .cgSize): out.storeBytes(of: v, as: CGSize.self)
    case (.rect(let v), .cgRect): out.storeBytes(of: v, as: CGRect.self)
    case (.range(let v), .cfRange): out.storeBytes(of: v, as: CFRange.self)
    case (.error(let v), .axError): out.storeBytes(of: v, as: AXError.self)
    default: return false
    }
    return true
}

public final class AXUIElement: CFIdentity, @unchecked Sendable {
    enum Kind { case system, app(pid_t), element(OpaquePointer) }
    let kind: Kind
    init(_ kind: Kind) { self.kind = kind }
    deinit { if case .element(let e) = kind { hv_ax_release(e) } }

    public func isSame(as other: Any) -> Bool {
        guard let other = other as? AXUIElement else { return false }
        if self === other { return true }
        switch (kind, other.kind) {
        case (.system, .system): return true
        case (.app(let a), .app(let b)): return a == b
        case (.element(let a), .element(let b)): return hv_ax_same(a, b)
        default: return false
        }
    }
}

public func AXUIElementCreateSystemWide() -> AXUIElement { AXUIElement(.system) }
public func AXUIElementCreateApplication(_ pid: pid_t) -> AXUIElement { AXUIElement(.app(pid)) }
/// UI Automation has one limit for the whole process, set in `hv_ax_start`.
@discardableResult public func AXUIElementSetMessagingTimeout(_ element: AXUIElement, _ seconds: Float) -> AXError { .success }

#if os(Linux)
    /// `HOVER_AX=on` reads the apps through AT-SPI. Off, the default, every app answers that it shows nothing: never that it cannot be
    /// read, which would hide its windows.
    public let accessibilityOn = ProcessInfo.processInfo.environment["HOVER_AX"] == "on"

    /// Linux asks for no permission to read or drive the user's apps.
    public func AXIsProcessTrusted() -> Bool { !accessibilityOn || hv_ax_start() }
    @discardableResult public func AXIsProcessTrustedWithOptions(_ options: CFDictionary?) -> Bool { AXIsProcessTrusted() }
#else
    /// Windows asks for no permission to read or drive the user's apps.
    public func AXIsProcessTrusted() -> Bool { hv_ax_start() }
    @discardableResult public func AXIsProcessTrustedWithOptions(_ options: CFDictionary?) -> Bool { hv_ax_start() }
#endif

public struct AXCopyMultipleAttributeOptions: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let stopOnError = Self(rawValue: 1)
}

public struct DarwinBoolean: ExpressibleByBooleanLiteral, Sendable {
    public var boolValue: Bool
    public init(_ value: Bool) { boolValue = value }
    public init(booleanLiteral value: Bool) { boolValue = value }
}

// MARK: names

public let kAXRoleAttribute = "AXRole", kAXSubroleAttribute = "AXSubrole", kAXTitleAttribute = "AXTitle", kAXDescriptionAttribute = "AXDescription"
public let kAXValueAttribute = "AXValue", kAXPlaceholderValueAttribute = "AXPlaceholderValue", kAXPositionAttribute = "AXPosition"
public let kAXSizeAttribute = "AXSize", kAXEnabledAttribute = "AXEnabled", kAXFocusedAttribute = "AXFocused", kAXParentAttribute = "AXParent"
public let kAXChildrenAttribute = "AXChildren", kAXWindowAttribute = "AXWindow", kAXTopLevelUIElementAttribute = "AXTopLevelUIElement"
public let kAXWindowsAttribute = "AXWindows", kAXFocusedWindowAttribute = "AXFocusedWindow", kAXMainWindowAttribute = "AXMainWindow"
public let kAXFocusedUIElementAttribute = "AXFocusedUIElement", kAXMinimizedAttribute = "AXMinimized", kAXModalAttribute = "AXModal"
public let kAXIdentifierAttribute = "AXIdentifier", kAXDocumentAttribute = "AXDocument", kAXURLAttribute = "AXURL", kAXRowsAttribute = "AXRows"
public let kAXSelectedTextAttribute = "AXSelectedText", kAXSelectedTextRangeAttribute = "AXSelectedTextRange", kAXMinValueAttribute = "AXMinValue"
public let kAXMaxValueAttribute = "AXMaxValue", kAXVerticalScrollBarAttribute = "AXVerticalScrollBar", kAXDefaultButtonAttribute = "AXDefaultButton"
public let kAXTitleUIElementAttribute = "AXTitleUIElement"
public let kAXPressAction = "AXPress", kAXRaiseAction = "AXRaise", kAXCancelAction = "AXCancel", kAXShowMenuAction = "AXShowMenu"
public let kAXWindowRole = "AXWindow", kAXApplicationRole = "AXApplication", kAXSheetRole = "AXSheet", kAXTextAreaRole = "AXTextArea"
public let kAXStandardWindowSubrole = "AXStandardWindow", kAXCloseButtonSubrole = "AXCloseButton"

// MARK: reading

/// One read of an element.
struct ElementInfo {
    var type: Int32, pid: pid_t, hwnd: Int64, frame: CGRect
    var enabled, focused, password, dialog: Bool
    var patterns: UInt32
    var name, help, id, className, aria, ariaProperties: String

    static func read(_ e: OpaquePointer) -> Result<ElementInfo, AXFailure> {
        var i = HVInfo()
        let status = hv_ax_info(e, &i)
        guard status == HV_OK else { return .failure(AXFailure(AXError(status, none: .invalidUIElement))) }
        defer { hv_info_free(&i) }
        func s(_ p: UnsafeMutablePointer<UInt16>?) -> String { p.map { String(decodingCString: $0, as: UTF16.self) } ?? "" }
        return .success(
            ElementInfo(
                type: i.type, pid: i.pid, hwnd: i.hwnd, frame: CGRect(x: i.x, y: i.y, width: i.width, height: i.height), enabled: i.enabled,
                focused: i.focused, password: i.password, dialog: i.dialog, patterns: i.patterns, name: s(i.name), help: s(i.help), id: s(i.automation_id),
                className: s(i.class_name), aria: s(i.aria_role).lowercased(), ariaProperties: s(i.aria_properties)))
    }

    func has(_ pattern: HVPattern) -> Bool { patterns & UInt32(pattern.rawValue) != 0 }
    var isTopWindow: Bool { type == 50032 && hwnd != 0 }
    var pressable: Bool { has(HV_INVOKE) || has(HV_TOGGLE) || has(HV_SELECT) || has(HV_EXPAND) || has(HV_LEGACY_ACTION) }

    var role: String {
        switch type {
        case 50000: return has(HV_EXPAND) ? "AXMenuButton" : "AXButton"
        case 50001: return "AXGrid"
        case 50002: return "AXCheckBox"
        case 50003: return has(HV_VALUE) && !has(HV_VALUE_READONLY) ? "AXComboBox" : "AXPopUpButton"
        case 50004: return aria == "searchbox" ? "AXSearchField" : multiline ? "AXTextArea" : "AXTextField"
        case 50005: return "AXLink"
        case 50006: return "AXImage"
        case 50007: return "AXCell"
        case 50008: return "AXList"
        case 50009: return "AXMenu"
        case 50010: return "AXMenuBar"
        case 50011: return "AXMenuItem"
        case 50012: return "AXProgressIndicator"
        case 50013: return "AXRadioButton"
        case 50014: return "AXScrollBar"
        case 50015: return "AXSlider"
        case 50016: return "AXIncrementor"
        case 50017: return "AXGroup"
        case 50018: return "AXTabGroup"
        case 50019: return "AXRadioButton"  // as on the Mac, with the AXTabButton subrole
        case 50020: return "AXStaticText"
        case 50021: return "AXToolbar"
        case 50022: return "AXGroup"
        case 50023: return "AXOutline"
        case 50024, 50029: return "AXRow"
        case 50026: return aria == "heading" ? "AXHeading" : "AXGroup"
        case 50027: return "AXHandle"
        case 50028: return "AXTable"
        case 50030: return isPage ? "AXWebArea" : has(HV_TEXT) ? "AXTextArea" : "AXGroup"
        case 50031: return has(HV_INVOKE) ? "AXButton" : "AXMenuButton"
        case 50032: return "AXWindow"
        case 50033: return aria == "dialog" ? "AXGroup" : "AXGroup"
        case 50034, 50035: return "AXColumn"
        case 50036: return "AXTable"
        case 50037: return "AXTitleBar"
        case 50038: return "AXSplitter"
        default: return "AXUnknown"
        }
    }

    /// The document of a browser or of a web view.
    var isPage: Bool { ["Chrome_RenderWidgetHostHWND", "Internet Explorer_Server"].contains(className) || id == "RootWebArea" || aria == "document" }
    private var multiline: Bool {
        ariaProperties.contains("multiline=true") || ["RichEditD2DPT", "RICHEDIT50W", "Scintilla", "RichTextBox"].contains(className)
    }

    var subrole: String {
        if password { return "AXSecureTextField" }
        switch type {
        case 50019: return "AXTabButton"
        case 50000 where aria == "switch" || className == "ToggleSwitch": return "AXSwitch"
        case 50000 where id == "Close" || className.hasSuffix("CloseButton"): return "AXCloseButton"
        case 50000 where id == "Minimize": return "AXMinimizeButton"
        case 50000 where id == "Maximize" || id == "Restore": return "AXZoomButton"
        case 50004 where aria == "searchbox": return "AXSearchField"
        case 50032: return dialog || className == "#32770" ? "AXDialog" : "AXStandardWindow"
        default: return ""
        }
    }
}

struct AXFailure: Error { let code: AXError; init(_ code: AXError) { self.code = code } }

private func wrapped(_ status: HVStatus, _ e: OpaquePointer?) throws -> AXUIElement {
    guard status == HV_OK, let e else { throw AXFailure(AXError(status, none: .noValue)) }
    return AXUIElement(.element(e))
}

private func element(of hwnd: HWND) throws -> AXUIElement {
    #if os(Linux)
        guard accessibilityOn else { throw AXFailure(.noValue) }
    #endif
    var e: OpaquePointer?
    return try wrapped(hv_ax_window(Int64(Int(bitPattern: hwnd)), &e), e)
}

private func text(_ status: HVStatus, _ raw: UnsafeMutablePointer<UInt16>?) throws -> String {
    defer { if let raw { hv_free(raw) } }
    guard status == HV_OK, let raw else { throw AXFailure(AXError(status, none: .noValue)) }
    return String(decodingCString: raw, as: UTF16.self)
}

private func focused() throws -> AXUIElement {
    #if os(Linux)
        guard accessibilityOn else { throw AXFailure(.noValue) }
    #endif
    var e: OpaquePointer?
    return try wrapped(hv_ax_focused(&e), e)
}

private func info(_ e: OpaquePointer) throws -> ElementInfo { try ElementInfo.read(e).get() }

private func appValue(_ pid: pid_t, _ name: String) throws -> Any {
    let mine = { DesktopWindow.onScreen().filter { DesktopWindow.owner($0) == pid && DesktopWindow.layer($0) == 0 } }
    switch name {
    case kAXRoleAttribute: return kAXApplicationRole
    case kAXTitleAttribute: return RunningPrograms.name(pid)
    case kAXWindowsAttribute, kAXChildrenAttribute:
        #if os(Linux)
            guard accessibilityOn else { return [AXUIElement]() }
        #endif
        return try mine().map(element(of:))
    case kAXFocusedWindowAttribute, kAXMainWindowAttribute:
        if let front = GetForegroundWindow(), DesktopWindow.owner(front) == pid { return try element(of: front) }
        guard let first = mine().first else { throw AXFailure(.noValue) }
        return try element(of: first)
    case kAXFocusedUIElementAttribute:
        // The focus is one for the whole desktop: an app that is not in front has none.
        guard NSWorkspace.frontPID() == pid else { throw AXFailure(.noValue) }
        return try focused()
    default: throw AXFailure(.attributeUnsupported)
    }
}

/// The nearest window above an element that Windows itself knows.
private func window(of element: AXUIElement) throws -> AXUIElement {
    var node = element
    for _ in 0..<64 {
        guard case .element(let e) = node.kind else { break }
        if try info(e).isTopWindow { return node }
        var up: OpaquePointer?
        let status = hv_ax_parent(e, &up)
        if status == HV_NONE { break }
        node = try wrapped(status, up)
    }
    throw AXFailure(.noValue)
}

private func value(_ element: AXUIElement, _ e: OpaquePointer, _ i: ElementInfo, _ name: String) throws -> Any {
    switch name {
    case kAXRoleAttribute: return i.role
    case kAXSubroleAttribute: return i.subrole
    case kAXTitleAttribute: return i.isTopWindow ? DesktopWindow.handle(CGWindowID(truncatingIfNeeded: i.hwnd)).map(DesktopWindow.title) ?? i.name : i.name
    case kAXDescriptionAttribute: return i.help
    case kAXPlaceholderValueAttribute:
        guard i.role.hasSuffix("Field") || i.role == kAXTextAreaRole else { throw AXFailure(.attributeUnsupported) }
        return i.help
    case kAXPositionAttribute: return AXValue(.point(i.frame.origin))
    case kAXSizeAttribute: return AXValue(.size(i.frame.size))
    case kAXEnabledAttribute: return i.enabled
    case kAXFocusedAttribute: return i.focused
    case kAXIdentifierAttribute, "AXDOMIdentifier": return i.id
    case "AXDOMClassList": return i.className.split(separator: " ").map(String.init)
    case kAXModalAttribute: return i.has(HV_MODAL)
    case kAXMinimizedAttribute:
        guard i.isTopWindow, let hwnd = DesktopWindow.handle(CGWindowID(truncatingIfNeeded: i.hwnd)) else { throw AXFailure(.attributeUnsupported) }
        return IsIconic(hwnd)
    case kAXParentAttribute:
        var up: OpaquePointer?
        return try wrapped(hv_ax_parent(e, &up), up)
    case kAXChildrenAttribute:
        var list: UnsafeMutablePointer<OpaquePointer?>?, count: Int32 = 0
        let status = hv_ax_children(e, &list, &count)
        if status == HV_NONE { return [AXUIElement]() }
        guard status == HV_OK, let list else { throw AXFailure(AXError(status, none: .noValue)) }
        defer { hv_free(list) }
        return (0..<Int(count)).compactMap { list[$0].map { AXUIElement(.element($0)) } }
    case kAXWindowAttribute, kAXTopLevelUIElementAttribute: return try window(of: element)
    case kAXDocumentAttribute, kAXURLAttribute:
        guard i.isPage else { throw AXFailure(.attributeUnsupported) }
        var raw: UnsafeMutablePointer<UInt16>?
        let address = try text(hv_ax_value(e, &raw), raw)
        guard name == kAXURLAttribute else { return address }
        guard let url = URL(string: address) else { throw AXFailure(.noValue) }
        return url
    case kAXValueAttribute:
        if i.password { throw AXFailure(.noValue) }
        if i.type == 50020 { return i.name }
        if i.has(HV_TOGGLE) || i.has(HV_SELECT) {
            var state: Int32 = 0
            let status = hv_ax_toggle_state(e, &state)
            guard status == HV_OK else { throw AXFailure(AXError(status, none: .noValue)) }
            return NSNumber(value: state)
        }
        if i.has(HV_RANGE) {
            var now = 0.0, low = 0.0, high = 0.0
            let status = hv_ax_range(e, &now, &low, &high)
            guard status == HV_OK else { throw AXFailure(AXError(status, none: .noValue)) }
            return NSNumber(value: now)
        }
        guard i.has(HV_VALUE) || i.has(HV_TEXT) else { throw AXFailure(.attributeUnsupported) }
        var raw: UnsafeMutablePointer<UInt16>?
        return try text(hv_ax_value(e, &raw), raw)
    case kAXMinValueAttribute, kAXMaxValueAttribute:
        guard i.has(HV_RANGE) else { throw AXFailure(.attributeUnsupported) }
        var now = 0.0, low = 0.0, high = 0.0
        let status = hv_ax_range(e, &now, &low, &high)
        guard status == HV_OK else { throw AXFailure(AXError(status, none: .noValue)) }
        return NSNumber(value: name == kAXMinValueAttribute ? low : high)
    case kAXSelectedTextRangeAttribute:
        var start: Int32 = 0, length: Int32 = 0
        let status = hv_ax_selection(e, &start, &length)
        guard status == HV_OK else { throw AXFailure(AXError(status, none: .attributeUnsupported)) }
        return AXValue(.range(CFRange(location: Int(start), length: Int(length))))
    case kAXSelectedTextAttribute:
        var raw: UnsafeMutablePointer<UInt16>?
        return try text(hv_ax_selected_text(e, &raw), raw)
    default: throw AXFailure(.attributeUnsupported)
    }
}

@discardableResult public func AXUIElementCopyAttributeValue(_ element: AXUIElement, _ name: CFString, _ out: UnsafeMutablePointer<CFTypeRef?>) -> AXError {
    out.pointee = nil
    do {
        switch element.kind {
        case .system:
            guard name == kAXFocusedUIElementAttribute else { return .attributeUnsupported }
            out.pointee = try focused()
        case .app(let pid): out.pointee = try appValue(pid, name)
        case .element(let e): out.pointee = try value(element, e, info(e), name)
        }
        return .success
    } catch { return (error as? AXFailure)?.code ?? .failure }
}

/// As on the Mac, an attribute that has no value holds its error in the list.
@discardableResult public func AXUIElementCopyMultipleAttributeValues(
    _ element: AXUIElement, _ names: CFArray, _ options: AXCopyMultipleAttributeOptions, _ out: UnsafeMutablePointer<CFArray?>
) -> AXError {
    out.pointee = nil
    guard let names = names as? [String] else { return .illegalArgument }
    var list: [Any] = []
    if case .element(let e) = element.kind {
        do {
            let i = try info(e)
            for name in names {
                do { list.append(try value(element, e, i, name)) } catch { list.append(AXValue(.error((error as? AXFailure)?.code ?? .failure))) }
            }
        } catch { return (error as? AXFailure)?.code ?? .failure }
    } else {
        for name in names {
            var one: CFTypeRef?
            let code = AXUIElementCopyAttributeValue(element, name, &one)
            list.append(one ?? AXValue(.error(code)))
        }
    }
    out.pointee = list
    return .success
}

@discardableResult public func AXUIElementCopyActionNames(_ element: AXUIElement, _ out: UnsafeMutablePointer<CFArray?>) -> AXError {
    out.pointee = nil
    guard case .element(let e) = element.kind else { return .actionUnsupported }
    switch ElementInfo.read(e) {
    case .failure(let why): return why.code
    case .success(let i):
        var names: [String] = []
        if i.pressable { names.append(kAXPressAction) }
        if i.isTopWindow { names.append(kAXRaiseAction) }
        if i.has(HV_SCROLL_ITEM) { names.append("AXScrollToVisible") }
        out.pointee = names
        return .success
    }
}

@discardableResult public func AXUIElementPerformAction(_ element: AXUIElement, _ action: CFString) -> AXError {
    guard case .element(let e) = element.kind else { return .actionUnsupported }
    switch action {
    case kAXPressAction: return AXError(hv_ax_press(e), none: .actionUnsupported)
    case "AXScrollToVisible": return AXError(hv_ax_scroll_to(e), none: .actionUnsupported)
    case kAXRaiseAction:
        guard case .success(let i) = ElementInfo.read(e), let hwnd = DesktopWindow.handle(CGWindowID(truncatingIfNeeded: i.hwnd)) else {
            return .invalidUIElement
        }
        return NSWorkspace.bringForward(hwnd) ? .success : .cannotComplete
    default: return .actionUnsupported
    }
}

@discardableResult public func AXUIElementIsAttributeSettable(_ element: AXUIElement, _ name: CFString, _ out: UnsafeMutablePointer<DarwinBoolean>) -> AXError {
    out.pointee = false
    guard case .element(let e) = element.kind else { return .attributeUnsupported }
    switch ElementInfo.read(e) {
    case .failure(let why): return why.code
    case .success(let i):
        if name == kAXValueAttribute { out.pointee = DarwinBoolean(i.has(HV_VALUE) && !i.has(HV_VALUE_READONLY) && !i.password && i.enabled) }
        if name == kAXSelectedTextRangeAttribute { out.pointee = DarwinBoolean(i.has(HV_TEXT) && !i.password) }
        return .success
    }
}

@discardableResult public func AXUIElementSetAttributeValue(_ element: AXUIElement, _ name: CFString, _ value: CFTypeRef) -> AXError {
    guard case .element(let e) = element.kind else { return .attributeUnsupported }
    switch name {
    case kAXFocusedAttribute: return value as? Bool == true ? AXError(hv_ax_focus(e), none: .attributeUnsupported) : .illegalArgument
    case kAXValueAttribute:
        guard let text = value as? String else { return .illegalArgument }
        return AXError(text.withCString(encodedAs: UTF16.self) { hv_ax_set_value(e, $0) }, none: .attributeUnsupported)
    case kAXSelectedTextRangeAttribute:
        guard case .range(let r)? = (value as? AXValue)?.content, r.location >= 0, r.length >= 0 else { return .illegalArgument }
        return AXError(hv_ax_select(e, Int32(clamping: r.location), Int32(clamping: r.length)), none: .attributeUnsupported)
    case kAXPositionAttribute, kAXSizeAttribute, kAXMinimizedAttribute:
        guard case .success(let i) = ElementInfo.read(e), i.isTopWindow, let hwnd = DesktopWindow.handle(CGWindowID(truncatingIfNeeded: i.hwnd)) else {
            return .attributeUnsupported
        }
        return place(hwnd, name, value) ? .success : .cannotComplete
    default: return .attributeUnsupported
    }
}

#if os(Windows)
    /// Frames are given without the invisible borders of a window; SetWindowPos counts them.
    private func place(_ hwnd: HWND, _ name: String, _ value: Any) -> Bool {
        if name == kAXMinimizedAttribute { return value as? Bool == true ? ShowWindow(hwnd, SW_MINIMIZE) : ShowWindow(hwnd, SW_RESTORE) }
        var outer = RECT()
        GetWindowRect(hwnd, &outer)
        let seen = DesktopWindow.frame(hwnd), whole = outer.cgRect
        let quiet = UINT(SWP_NOZORDER | SWP_NOACTIVATE)
        switch (value as? AXValue)?.content {
        case .point(let p):
            return SetWindowPos(hwnd, nil, Int32(p.x - (seen.minX - whole.minX)), Int32(p.y - (seen.minY - whole.minY)), 0, 0, quiet | UINT(SWP_NOSIZE))
        case .size(let s):
            let width = Int32(s.width + whole.width - seen.width), height = Int32(s.height + whole.height - seen.height)
            return SetWindowPos(hwnd, nil, 0, 0, width, height, quiet | UINT(SWP_NOMOVE))
        default: return false
        }
    }
#endif

@discardableResult public func AXUIElementGetPid(_ element: AXUIElement, _ out: UnsafeMutablePointer<pid_t>) -> AXError {
    switch element.kind {
    case .system: return .illegalArgument
    case .app(let pid): out.pointee = pid; return .success
    case .element(let e):
        // A store app's frame belongs to another process than its content: the window says whose it is.
        switch ElementInfo.read(e) {
        case .failure(let why): return why.code
        case .success(let i):
            out.pointee = i.isTopWindow ? DesktopWindow.handle(CGWindowID(truncatingIfNeeded: i.hwnd)).map(DesktopWindow.owner) ?? i.pid : i.pid
            return .success
        }
    }
}

@discardableResult public func AXUIElementCopyElementAtPosition(_ root: AXUIElement, _ x: Float, _ y: Float, _ out: UnsafeMutablePointer<AXUIElement?>)
    -> AXError
{
    out.pointee = nil
    #if os(Linux)
        guard accessibilityOn else { return .noValue }
    #endif
    var e: OpaquePointer?
    do {
        let hit = try wrapped(hv_ax_at(Double(x), Double(y), &e), e)
        guard case .app(let pid) = root.kind else { out.pointee = hit; return .success }
        var owner: pid_t = 0
        guard AXUIElementGetPid(hit, &owner) == .success else { return .cannotComplete }
        if owner == pid { out.pointee = hit; return .success }
        // Something covers the app there: its own answer comes from its tree.
        guard let below = try deepest(in: pid, at: CGPoint(x: Double(x), y: Double(y))) else { return .noValue }
        out.pointee = below
        return .success
    } catch { return (error as? AXFailure)?.code ?? .failure }
}

/// The innermost element of an app's frontmost window that holds a point.
private func deepest(in pid: pid_t, at p: CGPoint) throws -> AXUIElement? {
    guard let hwnd = DesktopWindow.onScreen().first(where: { DesktopWindow.owner($0) == pid && DesktopWindow.frame($0).contains(p) }) else { return nil }
    var node = try element(of: hwnd)
    for _ in 0..<40 {
        guard
            let children = try? { () throws -> [AXUIElement] in
                guard case .element(let e) = node.kind else { return [] }
                return try value(node, e, info(e), kAXChildrenAttribute) as? [AXUIElement] ?? []
            }()
        else { break }
        // The last one that holds the point is drawn over the others.
        guard
            let next = children.last(where: { child in
                guard case .element(let e) = child.kind, case .success(let i) = ElementInfo.read(e) else { return false }
                return i.frame.contains(p)
            })
        else { break }
        node = next
    }
    return node
}

/// The number Windows gives the window of an element; nil when it has none.
public func AXWindowID(_ element: AXUIElement) -> CGWindowID? {
    guard case .element(let e) = element.kind, case .success(let i) = ElementInfo.read(e), i.hwnd != 0 else { return nil }
    return CGWindowID(truncatingIfNeeded: i.hwnd)
}

@discardableResult public func AXUIElementGetAttributeValueCount(_ element: AXUIElement, _ name: CFString, _ out: UnsafeMutablePointer<CFIndex>) -> AXError {
    var value: CFTypeRef?
    let error = AXUIElementCopyAttributeValue(element, name, &value)
    guard error == .success else { return error }
    out.pointee = (value as? [Any])?.count ?? 0
    return .success
}

/// The keys go to a password field, or to a desktop of Windows' own (lock screen, UAC), where nothing may be typed for the user.
public func IsSecureEventInputEnabled() -> Bool {
    if CGSessionCopyCurrentDictionary()?["CGSSessionScreenIsLocked"] as? Bool ?? true { return true }
    var focused: CFTypeRef?, subrole: CFTypeRef?
    guard AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute, &focused) == .success, let field = focused as? AXUIElement
    else { return false }
    return AXUIElementCopyAttributeValue(field, kAXSubroleAttribute, &subrole) == .success && subrole as? String == "AXSecureTextField"
}
