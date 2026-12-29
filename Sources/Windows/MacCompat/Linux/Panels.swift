#if os(Linux)
    import Foundation

    // Screens, and Hover's own windows, which never show here: a benchmark watches the display, and Hover must not be in it.

    /// The X screen, in AppKit's points with `y` going up: a point is a pixel.
    public final class NSScreen: @unchecked Sendable {
        let id: CGDirectDisplayID
        /// In pixels, from the top.
        public let pixels: CGRect
        public let frame: CGRect, visibleFrame: CGRect
        public let backingScaleFactor: CGFloat = 1
        public var deviceDescription: [NSDeviceDescriptionKey: Any] { [NSDeviceDescriptionKey("NSScreenNumber"): id] }

        private init(_ id: CGDirectDisplayID, _ pixels: CGRect) { (self.id, self.pixels, frame, visibleFrame) = (id, pixels, pixels, pixels) }

        /// The main one first.
        public static var screens: [NSScreen] {
            let bounds = CGDisplayBounds(CGMainDisplayID())
            return bounds.isEmpty ? [] : [NSScreen(CGMainDisplayID(), bounds)]
        }
        public static func forget() {}
        public static var main: NSScreen? { screens.first }

        /// Where a pixel of the desktop is.
        public static func point(_ pixel: CGPoint) -> CGPoint {
            CGPoint(x: pixel.x, y: (main?.frame.height ?? 0) - pixel.y)
        }
        /// A rectangle in pixels of the desktop, from the top.
        public func pixels(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: frame.maxY - r.maxY, width: r.width, height: r.height).integral }
    }
    public struct NSDeviceDescriptionKey: Hashable, Sendable {
        let name: String
        public init(_ name: String) { self.name = name }
    }

    @MainActor public final class NSCursor {
        public static let arrow = NSCursor(), iBeam = NSCursor(), pointingHand = NSCursor()
        public func set() {}
    }

    public final class NSApplication: Sendable {
        public static let shared = NSApplication()
        public static let didChangeScreenParametersNotification = Notification.Name("NSApplicationDidChangeScreenParametersNotification")
        public var windows: [OwnWindow] { [] }
        public static var isDark: Bool { false }
        @MainActor public func activate(ignoringOtherApps: Bool) {}
        @MainActor public func terminate(_ sender: Any?) { exit(0) }
    }
    public var NSApp: NSApplication? { .shared }
#endif
