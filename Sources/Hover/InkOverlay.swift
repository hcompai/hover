import AppKit
import DiveKit

/// Ink: drawings for the user only. One click-through panel per screen.
/// Hover's screenshots exclude its own windows, so the model never sees them.
@MainActor final class InkOverlay {
    private struct Item { let shape: InkEvent.Shape; let color: NSColor; let id: String? }
    private var items: [Item] = []
    private var windows: [NSPanel] = []

    func handle(_ event: InkEvent) {
        switch event {
        case .add(let shape, let color, let id):
            if let id { items.removeAll { $0.id == id } }
            items.append(Item(shape: shape, color: Self.color(color), id: id))
        case .clear(let id):
            if let id { items.removeAll { $0.id == id } } else { items.removeAll() }
        }
        redraw()
    }

    private func redraw() {
        if items.isEmpty { windows.forEach { $0.orderOut(nil) }; return }
        if windows.count != NSScreen.screens.count {
            windows.forEach { $0.close() }
            windows = NSScreen.screens.map { screen in
                let w = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                w.isOpaque = false; w.backgroundColor = .clear; w.hasShadow = false
                w.ignoresMouseEvents = true
                w.level = .screenSaver
                w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
                w.contentView = InkView()
                return w
            }
        }
        for (w, screen) in zip(windows, NSScreen.screens) {
            w.setFrame(screen.frame, display: false)
            let view = w.contentView as! InkView
            view.origin = screen.frame.origin
            view.items = items.map { ($0.shape, $0.color) }
            view.needsDisplay = true
            w.orderFrontRegardless()
        }
    }

    /// Iris for the agent's own marks; plain colours only when the model asks for them.
    static func color(_ name: String) -> NSColor {
        switch name {
        case "purple", "blue": H.iris300
        case "orange": .systemOrange;
        case "yellow": .systemYellow;
        case "green": .systemGreen
        case "pink": .systemPink;
        case "white": H.paper;
        case "black": H.ink;
        case "gray": H.steel
        default: .systemRed
        }
    }
}

private final class InkView: NSView {
    var origin: CGPoint = .zero
    var items: [(InkEvent.Shape, NSColor)] = []

    /// How many of the agent's units make a point here: Windows counts pixels.
    private var unit: CGFloat {
        #if os(Windows)
            window?.backingScaleFactor ?? 1
        #else
            1
        #endif
    }
    private func local(_ p: CGPoint) -> CGPoint {
        let g = NSScreen.point(p)
        return CGPoint(x: g.x - origin.x, y: g.y - origin.y)
    }

    override func draw(_ dirtyRect: NSRect) {
        for (shape, color) in items {
            let path = NSBezierPath()
            path.lineWidth = 3; path.lineCapStyle = .round; path.lineJoinStyle = .round
            switch shape {
            case .rect(let r):
                let a = local(CGPoint(x: r.minX, y: r.maxY)), b = local(CGPoint(x: r.maxX, y: r.minY))
                path.appendRoundedRect(CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y), xRadius: 8, yRadius: 8)
            case .circle(let c, let r):
                let p = local(c), radius = r / unit
                path.appendOval(in: CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2))
            case .line(let a, let b):
                path.move(to: local(a)); path.line(to: local(b))
            case .arrow(let a, let b):
                let p = local(a), q = local(b)
                path.move(to: p); path.line(to: q)
                let angle = atan2(q.y - p.y, q.x - p.x)
                for side in [-1.0, 1.0] {
                    path.move(to: q)
                    path.line(to: CGPoint(x: q.x - 18 * cos(angle + side * .pi / 7), y: q.y - 18 * sin(angle + side * .pi / 7)))
                }
            case .label(let at, let text):
                // A Graphite chip with a dot of the mark's colour.
                let p = local(at)
                let attrs: [NSAttributedString.Key: Any] = [.font: H.sans(14, 500), .foregroundColor: H.paper]
                let size = (text as NSString).boundingRect(with: CGSize(width: 320, height: 400), options: [.usesLineFragmentOrigin], attributes: attrs).size
                let box = CGRect(x: p.x, y: p.y - size.height - 14, width: size.width + 38, height: size.height + 14)
                NSGraphicsContext.saveGraphicsState()
                let shadow = NSShadow(); shadow.shadowColor = NSColor(white: 0, alpha: 0.4); shadow.shadowBlurRadius = 10
                shadow.shadowOffset = NSSize(width: 0, height: -3); shadow.set()
                H.graphite.setFill()
                NSBezierPath(roundedRect: box, xRadius: box.height / 2, yRadius: box.height / 2).fill()
                NSGraphicsContext.restoreGraphicsState()
                color.setFill()
                NSBezierPath(ovalIn: CGRect(x: box.minX + 13, y: box.midY - 3, width: 6, height: 6)).fill()
                (text as NSString).draw(
                    with: CGRect(x: box.minX + 27, y: box.minY + 7, width: size.width + 2, height: size.height),
                    options: [.usesLineFragmentOrigin], attributes: attrs)
                continue
            }
            // An Ink underlay keeps the stroke readable on any background (no glow).
            let under = path.copy() as! NSBezierPath
            under.lineWidth = path.lineWidth + 3
            H.ink.withAlphaComponent(0.45).setStroke(); under.stroke()
            color.setStroke(); path.stroke()
        }
    }
}
