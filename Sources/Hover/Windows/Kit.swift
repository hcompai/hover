#if os(Windows)
    import AppKit
    import DiveKit
    import SwiftUI

    // Pages made of rows and columns, for Hover's own windows on Windows: what SwiftUI is to the Mac's. A page is described
    // again at each change, laid out as it is drawn, and remembers where its buttons went.

    enum SetupTheme {
        struct Palette {
            let ground, panel, raised, ink, soft, faint, hairline, accent, onAccent, good, bad, mark: NSColor
        }
        static let light = Palette(
            ground: H.hex(0xE7E6E2), panel: H.hex(0xF2F1EE), raised: H.hex(0xFAFAF8), ink: H.hex(0x0A0A0A), soft: H.hex(0x55554F), faint: H.hex(0x8A8A84),
            hairline: H.hex(0xD3D2CC), accent: H.hex(0x430693), onAccent: .white, good: H.hex(0x430693), bad: H.hex(0x8A2A1F), mark: H.hex(0x7C4AE8))
        static let dark = Palette(
            ground: H.hex(0x141413), panel: H.hex(0x1F1F1E), raised: H.hex(0x2A2A28), ink: H.hex(0xF2F1EE), soft: H.hex(0xA9A8A2), faint: H.hex(0x75746F),
            hairline: H.hex(0x34342F), accent: H.hex(0x9A5BEC), onAccent: H.hex(0x0A0A0A), good: H.hex(0x9A5BEC), bad: H.hex(0xE07A6B),
            mark: H.hex(0x9A6BF7))
        static let ease = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.22)
    }

    /// A piece of a page.
    @MainActor struct Node {
        /// What it takes, at most this wide.
        var size: (CGFloat) -> CGSize
        var paint: (CGRect, Painter) -> Void
        /// It takes what the others leave.
        var stretches = false
    }

    /// What a piece takes, before how it is drawn.
    @MainActor struct Size {
        let size: (CGFloat) -> CGSize
        init(_ size: @escaping (CGFloat) -> CGSize) { self.size = size }
        func drawn(_ paint: @escaping (CGRect, Painter) -> Void) -> Node { Node(size: size, paint: paint) }
    }

    /// What can be pressed or typed in, where it was last drawn.
    struct Spot {
        enum Kind { case button, field, toggle, link, text }
        let id: String, rect: CGRect, kind: Kind, label: String
        var isOn = false, isDefault = false, isCancel = false, enabled = true
        let press: () -> Void
    }

    @MainActor final class Painter {
        let c: CGContext, p: SetupTheme.Palette, board: Board
        /// Seconds since the page came.
        let age: Double, now = ProcessInfo.processInfo.systemUptime
        var clip = CGRect(x: -1e5, y: -1e5, width: 2e5, height: 2e5)
        init(_ c: CGContext, _ p: SetupTheme.Palette, _ board: Board, age: Double) { (self.c, self.p, self.board, self.age) = (c, p, board, age) }

        func fill(_ r: CGRect, _ color: NSColor, radius: CGFloat = 0) {
            color.setFill()
            NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
        }
        /// Its edge, inside.
        func edge(_ r: CGRect, _ color: NSColor, radius: CGFloat, width: CGFloat = 1) {
            color.setStroke()
            let path = NSBezierPath(
                roundedRect: r.insetBy(dx: width / 2, dy: width / 2), xRadius: max(0, radius - width / 2), yRadius: max(0, radius - width / 2))
            path.lineWidth = width
            path.stroke()
        }
        func add(_ spot: Spot) { if spot.rect.intersects(clip) { board.spots.append(spot) } }
    }

    // MARK: words

    enum Weight: CGFloat { case regular = 400, medium = 500, semibold = 600 }

    @MainActor func styled(_ words: String, _ font: NSFont, _ ink: NSColor, _ side: NSTextAlignment = .left) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.alignment = side
        return NSAttributedString(string: words, attributes: [.font: font, .foregroundColor: ink, .paragraphStyle: style])
    }
    extension Node {
        static func words(_ text: @escaping (SetupTheme.Palette) -> NSAttributedString, side: NSTextAlignment = .left) -> Node {
            func box(_ width: CGFloat) -> CGSize {
                let s = text(SetupTheme.light).boundingRect(with: CGSize(width: width, height: 1e5), options: .usesLineFragmentOrigin).size
                return CGSize(width: min(width, s.width.rounded(.up)), height: s.height.rounded(.up))
            }
            return Size(box).drawn { r, painter in
                let words = text(painter.p)
                words.draw(with: r, options: .usesLineFragmentOrigin)
                painter.add(Spot(id: "text", rect: r, kind: .text, label: words.string, press: {}))
            }
        }
        static func text(
            _ words: String, _ size: CGFloat, _ weight: Weight = .regular, _ ink: KeyPath<SetupTheme.Palette, NSColor> = \.ink, side: NSTextAlignment = .left
        ) -> Node { .words({ styled(words, H.sans(size, weight.rawValue), $0[keyPath: ink], side) }) }
        static func icon(_ glyph: String, _ size: CGFloat, _ ink: KeyPath<SetupTheme.Palette, NSColor> = \.ink) -> Node {
            Size({ _ in CGSize(width: size, height: size) }).drawn { r, painter in
                let words = styled(glyph, NSFont(family: symbolFont, size: size, weight: 400), painter.p[keyPath: ink]), own = words.size()
                words.draw(at: CGPoint(x: r.midX - own.width / 2, y: r.midY - own.height / 2))
            }
        }

        // MARK: rows and columns

        enum Side { case start, middle, end }
        static func column(_ gap: CGFloat = 0, _ side: Side = .start, _ parts: [Node?]) -> Node {
            let parts = parts.compactMap { $0 }, gaps = gap * CGFloat(max(0, parts.count - 1))
            var node = Size({ width in
                let all = parts.map { $0.size(width) }
                return CGSize(width: all.map(\.width).max() ?? 0, height: all.reduce(0) { $0 + $1.height } + gaps)
            }
            ).drawn { r, painter in
                let all = parts.map { $0.size(r.width) }, free = parts.filter(\.stretches).count
                let spare = max(0, r.height - gaps - zip(parts, all).reduce(0) { $0 + ($1.0.stretches ? 0 : $1.1.height) })
                var y = r.minY
                for (part, own) in zip(parts, all) {
                    let height = part.stretches ? spare / CGFloat(free) : own.height, width = part.stretches ? r.width : own.width
                    let x = side == .start ? r.minX : side == .middle ? r.midX - width / 2 : r.maxX - width
                    part.paint(CGRect(x: x.rounded(), y: y.rounded(), width: width, height: height), painter)
                    y += height + gap
                }
            }
            node.stretches = false
            return node
        }
        static func row(_ gap: CGFloat = 0, _ side: Side = .middle, _ parts: [Node?]) -> Node {
            let parts = parts.compactMap { $0 }, gaps = gap * CGFloat(max(0, parts.count - 1))
            /// The words that wrap take what the others leave.
            func sizes(_ width: CGFloat) -> [CGSize] {
                var left = width - gaps, all = parts.map { _ in CGSize.zero }
                for (i, part) in parts.enumerated() where !part.stretches { all[i] = part.size(max(1, left)); left -= all[i].width }
                let free = parts.filter(\.stretches).count
                for (i, part) in parts.enumerated() where part.stretches {
                    let room = max(0, left / CGFloat(free))
                    all[i] = CGSize(width: room, height: part.size(max(1, room)).height)
                }
                return all
            }
            var node = Size({ width in
                let all = sizes(width)
                return CGSize(width: all.reduce(0) { $0 + $1.width } + gaps, height: all.map(\.height).max() ?? 0)
            }
            ).drawn { r, painter in
                var x = r.minX
                for (part, own) in zip(parts, sizes(r.width)) {
                    let y = side == .start ? r.minY : side == .middle ? r.midY - own.height / 2 : r.maxY - own.height
                    part.paint(CGRect(x: x.rounded(), y: y.rounded(), width: own.width, height: own.height), painter)
                    x += own.width + gap
                }
            }
            node.stretches = false
            return node
        }
        static func gap(_ height: CGFloat) -> Node { Size({ _ in CGSize(width: 0, height: height) }).drawn { _, _ in } }
        static let space = Node(size: { _ in .zero }, paint: { _, _ in }, stretches: true)
        /// Takes the room left, its words at the start of it.
        var filling: Node {
            let inner = self
            return Node(
                size: inner.size, paint: { r, painter in inner.paint(CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height), painter) }, stretches: true
            )
        }
        /// As wide as there is room.
        var wide: Node {
            let inner = self
            return Node(size: { CGSize(width: $0, height: inner.size($0).height) }, paint: inner.paint, stretches: stretches)
        }
        func pad(_ x: CGFloat, _ y: CGFloat) -> Node { pad(left: x, top: y, right: x, bottom: y) }
        func pad(left: CGFloat = 0, top: CGFloat = 0, right: CGFloat = 0, bottom: CGFloat = 0) -> Node {
            let inner = self
            return Node(
                size: {
                    let own = inner.size(max(1, $0 - left - right))
                    return CGSize(width: own.width + left + right, height: own.height + top + bottom)
                },
                paint: { r, painter in
                    inner.paint(CGRect(x: r.minX + left, y: r.minY + top, width: r.width - left - right, height: r.height - top - bottom), painter)
                }, stretches: stretches)
        }
        /// Exactly this large, what it holds in the middle or from the left.
        func frame(_ width: CGFloat? = nil, _ height: CGFloat? = nil, side: Side = .middle) -> Node {
            let inner = self
            return Node(
                size: { most in
                    let own = inner.size(width ?? most)
                    return CGSize(width: width ?? own.width, height: height ?? own.height)
                },
                paint: { r, painter in
                    let own = inner.size(r.width), w = inner.stretches ? r.width : min(own.width, r.width)
                    let x = side == .start ? r.minX : side == .middle ? r.midX - w / 2 : r.maxX - w
                    inner.paint(CGRect(x: x, y: r.midY - own.height / 2, width: w, height: own.height), painter)
                }, stretches: false)
        }
        /// Drawn under it.
        func over(_ back: @escaping (CGRect, Painter) -> Void) -> Node {
            let inner = self
            return Node(
                size: inner.size,
                paint: { r, painter in
                    back(r, painter)
                    inner.paint(r, painter)
                }, stretches: stretches)
        }
        func panel(_ radius: CGFloat = 12) -> Node {
            over { r, painter in
                painter.fill(r, painter.p.panel, radius: radius)
                painter.edge(r, painter.p.hairline, radius: radius)
            }
        }
        /// Comes in and rises a few points.
        func arrive(_ delay: Double = 0) -> Node {
            let inner = self
            return Node(
                size: inner.size,
                paint: { r, painter in
                    let k = Motion.still ? 1 : houseEase((painter.age - delay) / 0.22)
                    guard k < 1 else { return inner.paint(r, painter) }
                    painter.board.window?.keepsMoving()
                    painter.c.group(opacity: k) { inner.paint(r.offsetBy(dx: 0, dy: 8 * (1 - k)), painter) }
                }, stretches: stretches)
        }
        static let line = Size({ CGSize(width: $0, height: 1) }).drawn { r, painter in painter.fill(r, painter.p.hairline) }

        // MARK: what can be pressed

        enum Look { case primary, quiet, link }
        static func button(
            _ title: String, _ look: Look, id: String? = nil, icon: String? = nil, width: CGFloat? = nil, enabled: Bool = true, isDefault: Bool = false,
            isCancel: Bool = false, press: @escaping () -> Void
        ) -> Node {
            let id = id ?? "button " + title
            let font = look == .primary ? H.sans(14, 600) : H.sans(13, 500), height: CGFloat = look == .primary ? 36 : look == .quiet ? 30 : 20
            let pad: CGFloat = look == .primary ? 18 : look == .quiet ? 14 : 0
            func ink(_ p: SetupTheme.Palette) -> NSColor { look == .primary ? p.onAccent : look == .quiet ? p.ink : p.soft }
            let words = styled(title, font, .black).size().width.rounded(.up) + (icon == nil ? 0 : 20)
            return Size({ _ in CGSize(width: width ?? words + 2 * pad, height: height) }).drawn { r, painter in
                let hot = enabled && painter.board.hot == id, down = hot && painter.board.down == id, p = painter.p
                painter.c.saveGState()
                if down, look != .link {
                    painter.c.translateBy(x: r.midX, y: r.midY)
                    painter.c.scaleBy(x: 0.97, y: 0.97)
                    painter.c.translateBy(x: -r.midX, y: -r.midY)
                }
                switch look {
                case .primary: painter.fill(r, p.accent.withAlphaComponent(enabled ? hot ? 0.88 : 1 : 0.35), radius: 9)
                case .quiet:
                    painter.fill(r, hot ? p.raised.blended(withFraction: 0.5, of: p.hairline) ?? p.raised : p.raised, radius: 8)
                    painter.edge(r, p.hairline, radius: 8)
                case .link: break
                }
                let color = look == .link && hot ? p.ink : ink(p), text = styled(title, font, enabled ? color : color.withAlphaComponent(0.45)),
                    own = text.size()
                let from = r.midX - (own.width + (icon == nil ? 0 : 20)) / 2
                text.draw(at: CGPoint(x: from, y: (r.midY - own.height / 2).rounded()))
                if let icon {
                    let sign = styled(icon, NSFont(family: symbolFont, size: 11, weight: 400), color), box = sign.size()
                    sign.draw(at: CGPoint(x: from + own.width + 8, y: r.midY - box.height / 2))
                }
                painter.c.restoreGState()
                if painter.board.ring == id { painter.edge(r.insetBy(dx: -3, dy: -3), p.accent, radius: look == .primary ? 12 : 10, width: 2) }
                painter.add(
                    Spot(
                        id: id, rect: look == .link ? r.insetBy(dx: -6, dy: -4) : r, kind: .button, label: title, isDefault: isDefault, isCancel: isCancel,
                        enabled: enabled, press: press))
            }
        }
        static func toggle(_ label: String, on: Bool, enabled: Bool = true, press: @escaping () -> Void) -> Node {
            let id = "switch " + label
            return Size({ _ in CGSize(width: 38, height: 22) }).drawn { r, painter in
                let p = painter.p, k = painter.board.ease(id, to: on ? 1 : 0)
                painter.c.group(opacity: enabled ? 1 : 0.45) {
                    painter.fill(r, p.hairline.blended(withFraction: k, of: p.accent) ?? p.accent, radius: 11)
                    painter.fill(CGRect(x: r.minX + 3 + 16 * k, y: r.minY + 3, width: 16, height: 16), .white, radius: 8)
                }
                if painter.board.ring == id { painter.edge(r.insetBy(dx: -3, dy: -3), p.accent, radius: 14, width: 2) }
                painter.add(Spot(id: id, rect: r.insetBy(dx: -6, dy: -6), kind: .toggle, label: label, isOn: on, enabled: enabled, press: press))
            }
        }
        static func checkbox(_ label: String, on: Bool, press: @escaping () -> Void) -> Node {
            let id = "box " + label, words = Node.text(label, 13.5)
            return Size({
                let own = words.size($0 - 28)
                return CGSize(width: own.width + 28, height: max(18, own.height))
            }).drawn { r, painter in
                let p = painter.p, box = CGRect(x: r.minX, y: r.midY - 9, width: 18, height: 18)
                painter.fill(box, on ? p.accent : p.raised, radius: 5)
                painter.edge(box, on ? p.accent : p.faint, radius: 5)
                if on { Mark.check(in: box, p.onAccent) }
                words.paint(CGRect(x: r.minX + 28, y: r.minY, width: r.width - 28, height: r.height), painter)
                if painter.board.ring == id { painter.edge(box.insetBy(dx: -3, dy: -3), p.accent, radius: 8, width: 2) }
                painter.add(Spot(id: id, rect: r.insetBy(dx: -4, dy: -6), kind: .toggle, label: label, isOn: on, press: press))
            }
        }
        /// A place to type. What is typed goes to `change`.
        static func field(
            _ id: String, _ value: String, hint: String, label: String, secret: Bool = false, lines: Int = 1, enabled: Bool = true,
            font: NSFont = H.sans(13.5, 450),
            change: @escaping (String) -> Void, submit: @escaping () -> Void = {}
        ) -> Node {
            let height: CGFloat = lines == 1 ? 32 : 14 + CGFloat(lines) * 19
            var node = Size({ CGSize(width: $0, height: height) }).drawn { r, painter in
                let p = painter.p, focused = painter.board.focus == id
                painter.fill(r, p.raised, radius: 8)
                painter.edge(r, focused ? p.accent : p.hairline, radius: 8, width: focused ? 1.5 : 1)
                let inside = r.insetBy(dx: 10, dy: lines == 1 ? 7 : 8)
                if value.isEmpty { styled(hint, H.sans(13.5, 450), p.faint).draw(at: CGPoint(x: inside.minX, y: inside.minY)) }
                painter.board.place(
                    id, value, in: inside, secret: secret, single: lines == 1, enabled: enabled, font: font, ink: p.ink, change: change, submit: submit)
                painter.add(Spot(id: id, rect: r, kind: .field, label: label, enabled: enabled, press: {}))
            }
            node.stretches = true
            return node
        }
        /// Shows as much as there is room for; the wheel shows the rest.
        static func scroll(_ id: String, height: CGFloat? = nil, _ inner: Node) -> Node {
            var node = Size({ CGSize(width: $0, height: height.map { min($0, inner.size($0).height) } ?? 0) }).drawn { r, painter in
                let whole = inner.size(r.width).height, most = max(0, whole - r.height), y = min(most, max(0, painter.board.offsets[id] ?? 0))
                painter.board.offsets[id] = y
                painter.board.scrolls.append((id, r, most))
                let outer = painter.clip
                painter.clip = outer.intersection(r)
                painter.c.group(clip: CGPath(rect: r, transform: nil)) {
                    inner.paint(CGRect(x: r.minX, y: (r.minY - y).rounded(), width: r.width, height: whole), painter)
                    guard most > 0 else { return }
                    let long = max(32, r.height * r.height / whole)
                    painter.fill(
                        CGRect(x: r.maxX - 7, y: r.minY + 2 + (r.height - long - 4) * y / most, width: 4, height: long),
                        painter.p.faint.withAlphaComponent(0.5), radius: 2)
                }
                painter.clip = outer
            }
            node.stretches = height == nil
            return node
        }

        // MARK: signs

        enum Status { case granted, waiting, denied }
        static func status(_ kind: Status, _ side: CGFloat = 18) -> Node {
            Size({ _ in CGSize(width: side, height: side) }).drawn { r, painter in
                let p = painter.p, path = NSBezierPath()
                path.lineCapStyle = .round
                func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + side * x, y: r.minY + side * y) }
                switch kind {
                case .granted:
                    painter.fill(r, p.good, radius: side / 2)
                    Mark.check(in: r, p.onAccent)
                case .waiting:
                    painter.edge(r, p.hairline, radius: side / 2, width: 2)
                    let turn = Motion.still ? 0 : painter.now.truncatingRemainder(dividingBy: 0.9) / 0.9 * 360
                    path.appendArc(withCenter: CGPoint(x: r.midX, y: r.midY), radius: side / 2 - 1, startAngle: turn, endAngle: turn + 100)
                    path.lineWidth = 2
                    p.accent.setStroke()
                    path.stroke()
                    if !Motion.still { painter.board.window?.keepsMoving() }
                case .denied:
                    painter.edge(r, p.bad, radius: side / 2, width: 1.5)
                    path.move(to: at(0.35, 0.35)); path.line(to: at(0.65, 0.65))
                    path.move(to: at(0.65, 0.35)); path.line(to: at(0.35, 0.65))
                    path.lineWidth = 1.5
                    p.bad.setStroke()
                    path.stroke()
                }
            }
        }
        static func key(_ name: String) -> Node {
            let words = Node.text(name, 12, .medium)
            return Size({ CGSize(width: max(24, words.size($0).width + 14), height: 22) }).drawn { r, painter in
                painter.fill(r, painter.p.raised, radius: 5)
                painter.edge(r, painter.p.hairline, radius: 5)
                let own = words.size(r.width)
                words.paint(CGRect(x: r.midX - own.width / 2, y: (r.midY - own.height / 2).rounded(), width: own.width, height: own.height), painter)
            }
        }
        static func progress(_ share: Double) -> Node {
            Size({ CGSize(width: $0, height: 4) }).drawn { r, painter in
                painter.fill(r, painter.p.hairline, radius: 2)
                painter.fill(CGRect(x: r.minX, y: r.minY, width: max(4, r.width * share), height: 4), painter.p.accent, radius: 2)
            }
        }
        /// Hover's mark in the middle of a square.
        static func mark(_ side: CGFloat) -> Node {
            Size({ _ in CGSize(width: side, height: side) }).drawn { r, painter in Mark.draw(in: r, painter.p) }
        }
    }

    extension Mark {
        @MainActor static func check(in r: CGRect, _ ink: NSColor) {
            let path = NSBezierPath(), side = r.width
            path.move(to: CGPoint(x: r.minX + side * 0.28, y: r.minY + side * 0.52))
            path.line(to: CGPoint(x: r.minX + side * 0.44, y: r.minY + side * 0.67))
            path.line(to: CGPoint(x: r.minX + side * 0.73, y: r.minY + side * 0.36))
            path.lineWidth = 1.8
            path.lineCapStyle = .round
            ink.setStroke()
            path.stroke()
        }
        /// `edge`: drawn around it, where it passes over something as dark as itself.
        @MainActor static func draw(in r: CGRect, _ p: SetupTheme.Palette, edge: NSColor? = nil) {
            guard let c = NSGraphicsContext.current?.cgContext else { return }
            let mark = Mark(r.width * CursorLoop.share)
            c.saveGState()
            c.translateBy(x: r.minX + r.width * CursorLoop.tip.x, y: r.minY + r.width * CursorLoop.tip.y)
            if let edge {
                c.setStrokeColor(edge.cgColor); c.setLineWidth(r.width * 0.09); c.setLineCap(.round)
                for path in [mark.tip, mark.ball] { c.addPath(path); c.strokePath() }
            }
            c.setFillColor(p.ink.cgColor); c.addPath(mark.tip); c.fillPath()
            c.setFillColor(p.mark.cgColor); c.addPath(mark.ball); c.fillPath()
            c.restoreGState()
        }
    }

    // MARK: the view

    @MainActor final class Board: NSView, NSTextViewDelegate {
        /// The page as it is now.
        var page: () -> Node = { .gap(0) }
        /// Esc, without a button that takes it.
        var onEscape: (() -> Void)?
        static var palette: SetupTheme.Palette { NSApplication.isDark ? SetupTheme.dark : SetupTheme.light }
        /// Another page: it comes in, and nothing of the one before stays.
        var name = "" {
            didSet {
                guard name != oldValue else { return }
                came = ProcessInfo.processInfo.systemUptime
                (offsets, ring, hot, down) = ([:], nil, nil, nil)
                needsDisplay = true
                DispatchQueue.main.async { [weak self] in self?.window?.contentChanged() }
            }
        }
        private var came = ProcessInfo.processInfo.systemUptime

        fileprivate(set) var spots: [Spot] = []
        fileprivate var scrolls: [(id: String, rect: CGRect, most: CGFloat)] = []
        fileprivate var offsets: [String: CGFloat] = [:]
        /// Under the pointer, pressed, and chosen with the keyboard.
        private(set) var hot: String?, ring: String?
        fileprivate var down: String?

        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }

        override func draw(_ dirtyRect: CGRect) {
            guard let c = NSGraphicsContext.current?.cgContext else { return }
            let p = Self.palette
            (spots, scrolls) = ([], [])
            for field in fields.values { field.isPlaced = false }
            let painter = Painter(c, p, self, age: ProcessInfo.processInfo.systemUptime - came)
            painter.fill(bounds, p.ground)
            page().paint(bounds, painter)
            for (id, field) in fields where !field.isPlaced {
                if focus == id { window?.makeFirstResponder(self) }
                field.view.removeFromSuperview()
                fields[id] = nil
            }
            focusAwaited()
            window?.titleColor = p.ground
        }

        // MARK: what goes from one state to another

        private var moving: [String: (x: Double, at: Double)] = [:]
        fileprivate func ease(_ id: String, to: Double) -> Double {
            let now = ProcessInfo.processInfo.systemUptime
            guard var state = moving[id], !Motion.still else { moving[id] = (to, now); return to }
            let step = min(0.05, now - state.at)
            state.x += (to - state.x) * (1 - exp(-step * 22))
            if abs(to - state.x) < 0.01 { state.x = to }
            state.at = now
            moving[id] = state
            if state.x != to { window?.keepsMoving() }
            return state.x
        }

        // MARK: fields

        private final class Field {
            let view: NSTextView
            var isPlaced = true, change: (String) -> Void = { _ in }, submit: () -> Void = {}
            init(_ view: NSTextView) { self.view = view }
        }
        private var fields: [String: Field] = [:]
        fileprivate var focus: String? { fields.first { $0.value.view === window?.firstResponder }?.key }

        fileprivate func place(
            _ id: String, _ value: String, in r: CGRect, secret: Bool, single: Bool, enabled: Bool, font: NSFont, ink: NSColor,
            change: @escaping (String) -> Void,
            submit: @escaping () -> Void
        ) {
            let field =
                fields[id]
                ?? {
                    let view = NSTextView(usingTextLayoutManager: false)
                    view.delegate = self
                    view.isSingleLine = single
                    view.isSecret = secret
                    // What was in a secret is not kept to be brought back.
                    view.allowsUndo = !secret
                    view.clipsToBounds = true
                    let made = Field(view)
                    fields[id] = made
                    addSubview(view)
                    return made
                }()
            (field.isPlaced, field.change, field.submit) = (true, change, submit)
            let ink = enabled ? ink : ink.withAlphaComponent(0.5)
            if field.view.isEditable != enabled { field.view.isEditable = enabled }
            field.view.typingAttributes = [.font: font, .foregroundColor: ink]
            field.view.insertionPointColor = ink
            if field.view.string != value {
                field.view.textStorage?.setAttributedString(NSAttributedString(string: value, attributes: field.view.typingAttributes))
            }
            if field.view.frame != r { field.view.frame = r }
        }
        /// Gives the keyboard to a field, now or once it is drawn.
        func type(in id: String) {
            awaited = id
            needsDisplay = true
        }
        private var awaited: String?
        private func focusAwaited() {
            guard let id = awaited, let view = fields[id]?.view else { return }
            awaited = nil
            window?.makeFirstResponder(view)
        }
        private func field(_ object: Any?) -> Field? { fields.values.first { $0.view === object as? NSTextView } }
        func textDidChange(_ notification: Notification) {
            guard let field = field(notification.object) else { return }
            field.change(field.view.string)
            needsDisplay = true
        }
        func textView(_ view: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case .insertNewline:
                guard view.isSingleLine else { return false }
                field(view)?.submit()
            case .insertTab: step(1)
            case .insertBacktab: step(-1)
            case .cancelOperation: escape()
            default: return false
            }
            return true
        }

        // MARK: for screen readers

        override func spoken() -> [Spoken] {
            // The words of a button or a box are its name, already.
            let named = spots.filter { $0.kind != .text }
            return spots.filter { spot in spot.kind != .text || !named.contains { $0.kind != .link && $0.rect.contains(spot.rect) } }.map { spot in
                let kind: Spoken.Kind =
                    switch spot.kind {
                    case .button: .button
                    case .field: .field
                    case .toggle: .toggle
                    case .link: .link
                    case .text: .text
                    }
                var out = Spoken(kind, spot.label, convert(spot.rect, to: nil))
                (out.isOn, out.enabled, out.focused) = (spot.isOn, spot.enabled, spot.id == (focus ?? ring))
                if let field = fields[spot.id]?.view { (out.secret, out.value) = (field.isSecret, field.isSecret ? "" : field.string) }
                out.press = spot.press
                out.focus = { [weak self] in self?.choose(spot) }
                return out
            }
        }

        // MARK: the pointer

        private func spot(at event: NSEvent) -> Spot? {
            let p = convert(event.locationInWindow, from: nil)
            return spots.last { $0.kind != .text && $0.rect.contains(p) }
        }
        override func mouseMoved(with event: NSEvent) {
            let found = spot(at: event), id = found.flatMap { $0.enabled && $0.kind != .field ? $0.id : nil }
            (found?.kind == .field ? NSCursor.iBeam : id == nil ? .arrow : .pointingHand).set()
            if id != hot { hot = id; needsDisplay = true }
        }
        override func mouseExited() { if hot != nil { hot = nil; needsDisplay = true } }
        override func mouseDown(with event: NSEvent) {
            ring = nil
            guard let found = spot(at: event), found.enabled else { window?.makeFirstResponder(self); return }
            if found.kind == .field, let view = fields[found.id]?.view { window?.makeFirstResponder(view); return }
            (hot, down) = (found.id, found.id)
            needsDisplay = true
        }
        override func mouseDragged(with event: NSEvent) { mouseMoved(with: event) }
        override func mouseUp(with event: NSEvent) {
            let was = down
            down = nil
            needsDisplay = true
            if let was, let found = spot(at: event), found.id == was, found.enabled { found.press() }
        }
        override func scrollWheel(with event: NSEvent) {
            let p = convert(event.locationInWindow, from: nil)
            guard let area = scrolls.last(where: { $0.rect.contains(p) && $0.most > 0 }) else { return }
            let by = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 24
            offsets[area.id] = min(area.most, max(0, (offsets[area.id] ?? 0) - by))
            needsDisplay = true
        }

        // MARK: the keyboard

        private func escape() { if let cancel = spots.last(where: { $0.isCancel && $0.enabled }) { cancel.press() } else { onEscape?() } }
        private func step(_ by: Int) {
            let all = spots.filter { $0.enabled && $0.kind != .text }
            guard !all.isEmpty else { return }
            let now = all.firstIndex { $0.id == (focus ?? ring) }, next = all[((now ?? (by > 0 ? -1 : 0)) + by + all.count) % all.count]
            choose(next)
        }
        private func choose(_ next: Spot) {
            if next.kind == .field, let view = fields[next.id]?.view {
                ring = nil
                window?.makeFirstResponder(view)
                view.selectAll()
            } else {
                ring = next.id
                window?.makeFirstResponder(self)
                window?.focusMoved()
            }
            needsDisplay = true
        }
        override func keyDown(with event: NSEvent) {
            switch event.keyCode {
            case 48: step(event.modifierFlags.contains(.shift) ? -1 : 1)
            case 53: escape()
            case 49: spots.first { $0.id == ring && $0.enabled }?.press()
            case 36, 76: (spots.first { $0.id == ring && $0.enabled } ?? spots.last { $0.isDefault && $0.enabled })?.press()
            case 125, 126, 116, 121:
                guard let area = scrolls.last(where: { $0.most > 0 }) else { return }
                let by: CGFloat = [125: 48, 126: -48, 116: -area.rect.height * 0.9, 121: area.rect.height * 0.9][event.keyCode] ?? 0
                offsets[area.id] = min(area.most, max(0, (offsets[area.id] ?? 0) + by))
                needsDisplay = true
            default: break
            }
        }
    }
#endif
