#if os(Windows)
    import AppKit
    import DiveKit
    import SwiftUI

    /// Owns the setup and settings window (one window, two modes).
    @MainActor final class SetupWindowController {
        static let shared = SetupWindowController()
        let model = SetupModel()
        private let state = SetupState()
        private var window: NSWindow?
        private let board = Board(frame: .zero)

        private init() {
            Watchers.watch(model) { [weak self] in self?.redraw() }
            state.changed = { [weak self] in self?.redraw() }
            state.type = { [weak self] in self?.board.type(in: $0) }
            board.page = { [model, state] in SetupPages(model: model, state: state).whole }
            board.onEscape = { [weak self] in if self?.model.mode == .settings { self?.dismiss() } }
        }
        private func redraw() {
            board.name = "\(model.mode) \(model.page) \(model.tab) \(state.reading?.rawValue ?? "")"
            let connected = model.hasHoloKey && !had
            had = model.hasHoloKey
            // Asks to be drawn again.
            if connected, state.advanced { state.advanced = false }
            board.needsDisplay = true
        }
        private var had = false

        func showOnboarding(page: SetupModel.Page? = nil) {
            model.mode = .onboarding
            if let page { model.page = page }
            present()
        }
        func showSettings(tab: SetupModel.Tab = .permissions) {
            model.mode = .settings
            model.tab = tab
            present()
        }
        func close() { if window?.isVisible == true { dismiss() } }
        private func dismiss() {
            window?.close()
            closed()
        }
        private func closed() {
            model.leaveVault()
            model.stopPolling()
            state.reading = nil
        }

        /// Hover was opened while it runs: the setup comes back where it was left. False when nothing is missing.
        func resume() -> Bool {
            guard SetupModel.needsSetup else { return false }
            if window?.isVisible == true { present() } else { showOnboarding() }
            return true
        }

        private func present() {
            model.refreshPermissions()
            model.refreshKeys()
            model.startPolling()
            let window =
                self.window
                ?? {
                    let made = NSWindow(
                        contentRect: CGRect(origin: .zero, size: SetupPages.size), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered,
                        defer: false)
                    made.contentView = board
                    made.onClose = { [weak self] in self?.closed() }
                    self.window = made
                    return made
                }()
            window.title = model.mode == .settings ? "Hover Settings" : "Welcome to Hover"
            window.titleColor = Board.palette.ground
            if !window.isVisible { window.center() }
            window.makeFirstResponder(board)
            window.makeKeyAndOrderFront(nil)
        }
    }
#endif
