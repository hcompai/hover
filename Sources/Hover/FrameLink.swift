#if os(macOS)
    import AppKit

    /// A call at each frame of the display a view is on, with the time of the frame.
    @MainActor final class FrameLink: NSObject {
        /// At most this many a second, 120 for all of them.
        var rate = 120.0 {
            didSet {
                guard rate != oldValue else { return }
                let most = Float(rate)
                link?.preferredFrameRateRange = rate >= 120 ? .default : CAFrameRateRange(minimum: most * 2 / 3, maximum: most, preferred: most)
            }
        }
        private var link: CADisplayLink?
        private let body: (CFTimeInterval) -> Void

        init(_ view: NSView, _ body: @escaping (CFTimeInterval) -> Void) {
            self.body = body
            super.init()
            link = view.displayLink(target: self, selector: #selector(frame))
            link?.add(to: .main, forMode: .common)
        }
        func invalidate() { link?.invalidate(); link = nil }
        @objc private func frame(_ link: CADisplayLink) { body(link.timestamp) }
    }

    /// The keys a text field asks its owner about.
    extension Selector {
        static let insertNewline = #selector(NSResponder.insertNewline(_:)), cancelOperation = #selector(NSResponder.cancelOperation(_:))
        static let moveUp = #selector(NSResponder.moveUp(_:)), moveDown = #selector(NSResponder.moveDown(_:))
    }

    extension NSScreen {
        /// From the main display's top left corner, as Quartz and Accessibility count.
        static func point(_ quartz: CGPoint) -> CGPoint { CGPoint(x: quartz.x, y: (screens.first?.frame.maxY ?? 0) - quartz.y) }
    }
#endif
