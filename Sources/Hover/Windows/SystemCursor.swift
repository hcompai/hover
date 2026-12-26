#if os(Windows)
    import AppKit

    /// Hides the system arrow while the agent drives, so only the agent's pointer shows. Windows shows it again if Hover ends.
    @MainActor enum SystemCursor {
        static var hidden: Bool {
            get { DesktopCursor.isHidden }
            set { DesktopCursor.isHidden = newValue }
        }
    }
#endif
