#if os(Windows)
    import AppKit
    import DiveKit

    @MainActor final class Updater {
        static let available = false
        private(set) var ready: String?
        var onChange: (() -> Void)?
        func start() {}
        func refresh() {}
        func check() {}
        func restart() {}
    }
    extension AppDelegate {
        func uninstallHover() {}
    }
#endif
