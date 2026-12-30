import AppKit
import AVFAudio
import CoreVideo
import Foundation
@testable import DiveKit

// ClickGuard: a dialog still growing in is not clicked; the words at the target decide the judge.
@MainActor func clickGuardChecks() async {
    // Reading the words under a click never holds it up, even when macOS text recognition hangs.
    let quick = await ClickGuard.words(limit: 1) { "Settings" }
    check(quick == "Settings", "words read in time are used")
    let hang = DispatchSemaphore(value: 0)
    let clock = ProcessInfo.processInfo.systemUptime
    async let first = ClickGuard.words(limit: 0.1) {
        hang.wait(); return "Settings"
    }
    async let second = ClickGuard.words(limit: 0.1) {
        hang.wait(); return "Settings"
    }
    let late = await [first, second]
    check(late == [nil, nil] && ProcessInfo.processInfo.systemUptime - clock < 1, "a reading that hangs is dropped at its limit")
    check(ClickGuard.needsJudge(element: "Settings", textAtTarget: late[0]), "a click whose words were not read goes to the judge")
    let third = await ClickGuard.words(limit: 5) { "Settings" }
    check(third == nil, "no reading starts while two hang")
    hang.signal(); hang.signal()
    var again: String?
    for _ in 0..<50 where again == nil {
        try? await Task.sleep(nanoseconds: 20_000_000)
        again = await ClickGuard.words(limit: 1) { "Settings" }
    }
    check(again == "Settings", "reading resumes once they end")

    do {
        func render(_ draw: () -> Void) -> Frame {
            let w = 1280, h = 800
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSColor(white: 0.93, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: w, height: h).fill()
            draw()
            NSGraphicsContext.restoreGraphicsState()
            let jpeg = ScreenCapture.encodeJPEG(rep.cgImage!)!
            return Frame(jpeg: jpeg, pixelSize: CGSize(width: w, height: h), bounds: CGRect(x: 0, y: 0, width: w, height: h), displayID: 1)
        }
        // A confirmation dialog; `grow` < 1 while it animates in (smaller, lower, faint).
        func dialog(grow: CGFloat, alpha: CGFloat) -> () -> Void {
            {
                let cx: CGFloat = 640, cy: CGFloat = 400 - (1 - grow) * 120
                let w = 520 * grow, h = 220 * grow
                NSColor(white: 1, alpha: alpha).setFill()
                NSBezierPath(roundedRect: NSRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h), xRadius: 14, yRadius: 14).fill()
                let font = NSFont.systemFont(ofSize: 22 * grow, weight: .semibold)
                for (title, dx, color) in [("Cancel", -120, NSColor.darkGray), ("Start New Game", 110, NSColor.systemBlue)] as [(String, CGFloat, NSColor)] {
                    let bw = 190 * grow, bh = 52 * grow
                    let r = NSRect(x: cx + dx * grow - bw / 2, y: cy - 60 * grow - bh / 2, width: bw, height: bh)
                    color.withAlphaComponent(alpha).setFill(); NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10).fill()
                    let s = NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: NSColor.white.withAlphaComponent(alpha)])
                    let size = s.size()
                    s.draw(at: NSPoint(x: r.midX - size.width / 2, y: r.midY - size.height / 2))
                }
            }
        }
        let opening = render(dialog(grow: 0.8, alpha: 0.5))
        let open = render(dialog(grow: 1, alpha: 1))
        var progress = BackgroundProgress()
        for _ in 0..<7 {
            check(!progress.stalled(before: open, after: open, attempted: true, advanced: false), "allow background recovery")
        }
        check(!progress.stalled(before: open, after: open, attempted: false, advanced: false), "wait is not an input attempt")
        check(progress.stalled(before: open, after: open, attempted: true, advanced: false), "stop after eight ignored attempts")
        check(
            !progress.stalled(before: open, after: opening, attempted: true, advanced: false)
                && !progress.stalled(before: opening, after: opening, attempted: true, advanced: false), "a new picture resets the counter")
        check(!progress.stalled(before: open, after: open, attempted: true, advanced: true), "a verified goal resets the counter")
        var clicks = BackgroundProgress()
        check(clicks.ignoredClick() == nil && clicks.ignoredClick() == nil, "two ignored clicks pass without a note")
        if case .note(let note) = clicks.ignoredClick() {
            check(note.hasPrefix("3 of your clicks") && note.contains("Type the value"), "the third ignored click says what works")
        } else {
            check(false, "the third ignored click says what works")
        }
        for _ in 4...7 {
            if case .stop = clicks.ignoredClick() { check(false, "no stop before the eighth ignored click") }
        }
        if case .stop(let reason) = clicks.ignoredClick() {
            check(reason.contains("ignored 8 of my clicks"), "the eighth ignored click stops the task")
        } else {
            check(false, "the eighth ignored click stops the task")
        }
        check(FrameDiff.effect(open, open, focus: nil) == .unchanged, "a still frame is no change")
        check(FrameDiff.effect(opening, open, focus: (500, 500)) == .changed, "dialog changes are detected locally")
        let other = Frame(jpeg: open.jpeg, pixelSize: open.pixelSize, bounds: open.bounds, displayID: 2)
        let moved = Frame(jpeg: open.jpeg, pixelSize: open.pixelSize, bounds: open.bounds.offsetBy(dx: 10, dy: 0), displayID: 1)
        check(FrameDiff.effect(open, other, focus: nil) == nil, "a display switch is not proof of progress")
        let blank = render {}
        func mark(_ r: CGRect) -> Frame {
            render {
                NSColor.black.setFill(); NSBezierPath(rect: r).fill()
            }
        }
        let dot = mark(CGRect(x: 628, y: 390, width: 24, height: 20))
        let fine = mark(CGRect(x: 630, y: 396, width: 20, height: 8))
        let caret = mark(CGRect(x: 640, y: 390, width: 1, height: 20))
        let center = (x: 500.0, y: 500.0)
        check(FrameDiff.effect(blank, dot, focus: center) == .localized, "small local change survives downsampling")
        check(FrameDiff.effect(blank, fine, focus: center) == .localized, "fine change needs the smallest crop")
        check(FrameDiff.effect(blank, dot, focus: center, inspectLocal: false) == .unchanged, "a local change is left out unless asked for")
        check(FrameDiff.effect(blank, dot, focus: (100, 100)) == .unchanged, "ignore a distant change")
        check(FrameDiff.effect(blank, caret, focus: center) == .unchanged, "ignore isolated caret flicker")
        check(FrameDiff.effect(blank, dot, focus: nil, inspectLocal: false) == .unchanged, "without a target, a local change is left out unless asked for")
        check(FrameDiff.effect(blank, caret, focus: nil) == .unchanged, "without a target, a caret is no change")
        let clock = mark(CGRect(x: 1180, y: 784, width: 60, height: 12))
        check(FrameDiff.effect(blank, clock, focus: nil) == .unchanged, "the clock of the menu bar is no change")
        // A 2048 tile that goes from 2 to 4 (15:22, step 19): the colours are close.
        func tile(_ gray: CGFloat, _ digit: CGRect) -> Frame {
            render {
                NSColor(white: gray, alpha: 1).setFill(); NSBezierPath(rect: CGRect(x: 600, y: 360, width: 72, height: 72)).fill()
                NSColor(white: 0.4, alpha: 1).setFill(); NSBezierPath(rect: digit).fill()
            }
        }
        let two = tile(0.9, CGRect(x: 628, y: 384, width: 14, height: 24)), four = tile(0.86, CGRect(x: 622, y: 384, width: 28, height: 24))
        check(FrameDiff.effect(two, four, focus: nil) == .localized, "a small tile that merges after a key is a change")
        check(
            Agent.onlyKeys(["hotkey"]) && Agent.onlyKeys(["press_keys", "hotkey"]) && !Agent.onlyKeys(["click", "hotkey"])
                && !Agent.onlyKeys(["write"]) && !Agent.onlyKeys([]), "only a step made of keys is judged on the whole screen")
        // A “+” with its number on the left, as in a shopping cart. The pointer is in the picture, `off` pixels from where it was
        // aimed at first.
        func stepper(_ n: String, pointer off: CGFloat = 0, left: CGFloat = 70) -> Frame {
            render {
                let style: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.black]
                (n as NSString).draw(at: NSPoint(x: 640 - left, y: 392), withAttributes: style)
                ("+" as NSString).draw(at: NSPoint(x: 636, y: 392), withAttributes: style)
                // Rectangles: all that Windows paints in a picture.
                let tip = NSPoint(x: 640 + off, y: 400)
                NSColor.white.setFill(); NSRect(x: tip.x, y: tip.y - 17, width: 10, height: 17).fill()
                NSColor.black.setFill(); NSRect(x: tip.x + 1, y: tip.y - 16, width: 8, height: 15).fill()
            }
        }
        func plus(_ frame: Frame, off: CGFloat = 0) -> PointerAction {
            var click = PointerAction(name: "click", args: ["element": "Plus button", "x": Double(640 + off) / 1.28, "y": 500])!
            click.view = ViewPrint.of(frame.jpeg)
            click.picture = frame.jpeg
            return click
        }
        /// The clicks held, for the number on screen before each and where the pointer then is.
        func heldAt(_ screens: [(n: String, off: CGFloat)]) -> [Int] {
            var clicks = PointerGuard(), held: [Int] = []
            for (i, s) in screens.enumerated() {
                let click = plus(stepper(s.n, pointer: s.off), off: s.off)
                if clicks.check(click, step: i + 1, name: "click", log: { _, _, _ in }) == nil { clicks.record(click) } else { held.append(i + 1) }
            }
            return held
        }
        let three = stepper("3"), four3 = stepper("4")
        check(ViewPrint.same(ViewPrint.of(three.jpeg), ViewPrint.of(four3.jpeg)), "one digit is lost in the print of a screen")
        check(FrameDiff.effect(three, four3, focus: center) == .unchanged, "and in the effect of a click")
        let here = [(x: 500.0, y: 500.0)], aimed = [(x: 503.0, y: 500.0), (x: 500.0, y: 500.0)]
        check(FrameDiff.changedBeside(here, three.jpeg, four3.jpeg), "it is seen beside the click")
        check(FrameDiff.changedBeside(here, stepper("1").jpeg, stepper("2").jpeg), "from 1 to 2 as well")
        check(FrameDiff.changedBeside(here, stepper("3", left: 170).jpeg, stepper("4", left: 170).jpeg), "in the middle of a wide control too")
        check(!FrameDiff.changedBeside(here, three.jpeg, stepper("3").jpeg), "the same number is no change")
        check(!FrameDiff.changedBeside(aimed, stepper("3", pointer: 4).jpeg, three.jpeg), "nor is the pointer a few pixels away")
        check(!FrameDiff.changedBeside([(x: 100, y: 100)], three.jpeg, four3.jpeg), "nor a number far from the click")
        check(!FrameDiff.changedBeside(here, three.jpeg, Data()), "without a picture, nothing is said to change")
        check(heldAt(["1", "2", "3", "4", "5", "6", "7", "8"].map { ($0, 0) }) == [], "from 1 to 9 with the same “+”")
        check(heldAt([("1", 0), ("2", 4), ("3", -3), ("4", 2), ("5", 0)]) == [], "aimed a little differently each time too")
        check(heldAt([("1", 0), ("2", 0), ("3", 0), ("3", 0)]) == [4], "a “+” that stops at 3 is held")
        check(heldAt([("3", 0), ("3", 4), ("3", -3), ("3", 2)]) == [4], "one that never worked too, wherever the pointer is on it")
        check(heldAt([("0", 0), ("1", 0), ("0", 0), ("1", 0)]) == [4], "and one that goes back and forth")
        var counted = PointerGuard()
        counted.record(plus(three))
        check(!counted.counts(counted.actions.last, from: three.jpeg, to: four3.jpeg), "a first click may only show the button under the pointer")
        counted.record(plus(four3))
        check(counted.counts(counted.actions.last, from: four3.jpeg, to: stepper("5").jpeg), "a second one that changes the number did something")
        check(!counted.counts(counted.actions.last, from: four3.jpeg, to: stepper("4").jpeg), "one that leaves it did not")
        check(!counted.counts(nil, from: three.jpeg, to: four3.jpeg), "a step without a click has no number beside it")
        // A calendar whose arrow is far from the days it changes, as in the Calendar app: `first` is the column of the 1st.
        func month(_ name: String, first: Int) -> Frame {
            render {
                func write(_ s: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat) {
                    (s as NSString).draw(
                        at: NSPoint(x: x, y: y), withAttributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.black])
                }
                write(name, 60, 700, 28)
                write(">", 1100, 700, 14)
                for day in 1...30 {
                    let cell = day - 1 + first
                    write("\(day)", 80 + CGFloat(cell % 7) * 110, 420 - CGFloat(cell / 7) * 70, 20)
                }
            }
        }
        let arrow = (x: 1104 / 1.28, y: 1000 - 708 / 0.8)
        func next(_ frame: Frame) -> PointerAction {
            var click = PointerAction(name: "click", args: ["element": "Next month arrow", "x": arrow.x, "y": arrow.y])!
            click.view = ViewPrint.of(frame.jpeg)
            click.picture = frame.jpeg
            return click
        }
        let june = month("June", first: 1), july = month("July", first: 3), august = month("August", first: 6)
        check(FrameDiff.effect(june, july, focus: arrow) == .unchanged, "a new month is not seen around the arrow")
        check(!FrameDiff.changedBeside([arrow], june.jpeg, july.jpeg), "nor on its row")
        var turned = PointerGuard()
        turned.record(next(june))
        check(!turned.counts(turned.actions.last, from: june.jpeg, to: july.jpeg), "a first click is judged around it only")
        turned.record(next(july))
        check(turned.counts(turned.actions.last, from: july.jpeg, to: august.jpeg), "a second one that brings another month did something")
        check(!turned.counts(turned.actions.last, from: july.jpeg, to: july.jpeg), "one that leaves the month did not")
        check(!turned.counts(turned.actions.last, from: july.jpeg, to: Data()), "nor one after which the screen is not known")
        check(FrameDiff.effect(open, moved, focus: center) == nil, "a moved window cannot supply progress")
        let invalid = Frame(jpeg: Data(), pixelSize: open.pixelSize, bounds: open.bounds, displayID: 1)
        check(FrameDiff.effect(open, invalid, focus: center) == nil, "missing pixels give no verdict")
        do {
            var cycle = ScreenCycle()
            func visit(
                _ a: Frame, _ b: Frame, _ step: Int, pid: Int32? = 8, revision: Int = 0, attempted: Bool = true, reset: Bool = false
            ) -> ScreenCycle.Revisit? {
                cycle.record(before: a, after: b, step: step, pid: pid, revision: revision, attempted: attempted, reset: reset)
            }
            check(visit(blank, open, 1) == nil && visit(open, blank, 2) == nil, "one round trip is legitimate")
            check(visit(blank, open, 3, attempted: false) == nil, "a wait cannot create a cycle")
            let repeatPath = visit(blank, open, 4)
            check(repeatPath?.previousStep == 1 && repeatPath?.repetitions == 2, "a repeated transition survives a wait")
            check(repeatPath?.note.contains("scrolling") == false, "other cycles get a general recovery hint")
            check(visit(open, opening, 5) == nil && visit(opening, blank, 6) == nil, "a new destination is progress")
            let detour = visit(blank, open, 7)
            check(detour?.previousStep == 4 && detour?.repetitions == 3, "a three-screen loop is recognized")
            check(visit(open, blank, 8, reset: true) == nil && visit(blank, open, 9) == nil, "a verified edit starts fresh")
            check(visit(blank, open, 10, revision: 1) == nil, "new user instructions start fresh")
            check(visit(blank, open, 11, pid: 9, revision: 1) == nil, "a different app starts fresh")
            check(visit(blank, open, 12, pid: nil) == nil, "unknown app cannot trigger a warning")
            check(visit(blank, open, 13) == nil && visit(blank, open, 25) == nil, "old transitions expire")
            let elsewhere = Frame(jpeg: blank.jpeg, pixelSize: blank.pixelSize, bounds: blank.bounds, displayID: 2)
            check(visit(elsewhere, other, 26) == nil, "matching images on a different display start fresh")
            check(visit(other, open, 27) == nil && visit(elsewhere, other, 28) == nil, "switching displays clears history")
            check(visit(open, open, 29) == nil && visit(open, open, 30) == nil, "static images are handled by the existing stall guard")
            check(visit(invalid, open, 31) == nil && visit(invalid, open, 32) == nil, "bad frames cannot establish a cycle")
        }
        do {
            var cycle = ScreenCycle()
            func scroll(_ step: Int, _ direction: Command.Direction, alternate: Frame? = nil, reset: Bool = false) -> ScreenCycle.Revisit? {
                let b = alternate ?? open
                let down = step % 2 == 1
                return cycle.record(
                    before: down ? blank : b, after: down ? b : blank, step: step,
                    pid: 8, revision: 0, attempted: true, reset: reset, scroll: direction)
            }
            for step in 1...8 {
                let revisit = scroll(step, step % 2 == 1 ? .down : .up)
                if step >= 3 { check(revisit?.exploration == .down, "recovery hints keep a consistent direction across reversals") }
                check((revisit?.stop == true) == (step == 8), "stop only after four identical scroll round trips")
            }
            check(scroll(9, .down, reset: true) == nil, "verified progress clears scroll reversals")
            for step in 10...18 { check(scroll(step, .up)?.stop != true, "same-direction scrolling cannot trigger an oscillation stop") }
            let similar = Frame(jpeg: open.jpeg + Data([0]), pixelSize: open.pixelSize, bounds: open.bounds, displayID: 1)
            for step in 19...28 {
                let revisit = scroll(step, step % 2 == 1 ? .down : .up, alternate: step % 2 == 1 ? similar : open)
                check(revisit?.stop != true, "matching thumbnails alone cannot stop a scroll")
            }
        }
        do {
            for path: [(Frame, Command.Direction)] in [
                [(blank, .down), (opening, .down), (open, .up)],
                [(blank, .down), (opening, .down), (open, .up), (opening, .up)],
            ] {
                var cycle = ScreenCycle()
                for index in 0..<(path.count * 3) {
                    let (before, direction) = path[index % path.count]
                    let after = path[(index + 1) % path.count].0
                    let revisit = cycle.record(
                        before: before, after: after, step: index + 1, pid: 8, revision: 0,
                        attempted: true, reset: false, scroll: direction)
                    check(revisit?.period == (index + 1 == path.count * 3 ? path.count : nil), "only a complete repeated scroll path can stop the run")
                }
            }
        }
        // "Start New Game" in the final dialog, on the 0–1000 grid (AppKit y is up).
        let tx = (640.0 + 110) / 1280 * 1000, ty = (1 - (400.0 - 60) / 800) * 1000
        check(ClickGuard.moved(seen: opening, now: open, x: tx, y: ty), "a dialog still growing in stops the click")
        check(!ClickGuard.moved(seen: open, now: open, x: tx, y: ty), "a still screen lets the click go")
        let words = ClickGuard.text(at: tx, ty, in: open.jpeg)
        check(words?.contains("Start New Game") == true, "the words at the target are read (\(words ?? "nothing"))")
        check(!ClickGuard.needsJudge(element: "Start New Game button", textAtTarget: words), "plain words need no judge")
        check(ClickGuard.needsJudge(element: "blue button", textAtTarget: "Delete account"), "irreversible words still go to the judge")
        check(ClickGuard.needsJudge(element: "blue button", textAtTarget: nil), "an icon (no words) still goes to the judge")
        check(
            ClickGuard.needsJudge(element: "OK button", textAtTarget: "OK") && ClickGuard.needsJudge(element: "button", textAtTarget: "Continue")
                && ClickGuard.needsJudge(element: "button", textAtTarget: "Change visibility"),
            "confirmation words (OK, Continue, Change) still go to the judge")
    }

    // The same click again and again (the Discord mute toggle, 17 Dec): recognised despite a few units of aim.
    do {
        let clicks = [(130, 498), (125, 496), (127, 497)].map { PointerAction(name: "click", args: ["x": $0.0, "y": $0.1, "element": "Mute"])! }
        let next = PointerAction(name: "click", args: ["x": 126, "y": 496, "element": "Mute"])!
        check(Agent.trailingRepeats(of: next, in: clicks) == 3, "three clicks on the same spot are counted, aim jitter included")
        let elsewhere = PointerAction(name: "click", args: ["x": 170, "y": 937, "element": "Server mute"])!
        check(Agent.trailingRepeats(of: elsewhere, in: clicks) == 0, "another spot is another click")
        let added = PointerAction(name: "click", args: ["x": 126, "y": 496, "element": "Mute", "hold": "shift"])!
        check(Agent.trailingRepeats(of: added, in: clicks) == 0, "a click that holds shift is not the plain click again")
        let drag = PointerAction(name: "drag_and_drop", args: ["x1": 476, "y1": 888, "x2": 476, "y2": 591])!
        check(
            Agent.trailingRepeats(of: drag, in: [drag, drag]) == 2 && PointerAction(name: "press_keys", args: ["keys": ["up"]]) == nil,
            "drags count too; keys never do")
    }

    // The row of a bar, with a video playing above it.
    do {
        func screen(video: CGFloat, done: CGFloat) -> Frame {
            let image = NSImage(size: NSSize(width: 1120, height: 728), flipped: true) { r in
                NSColor.white.setFill(); r.fill()
                NSColor(white: video, alpha: 1).setFill(); NSRect(x: 0, y: 100, width: 800, height: 480).fill()
                NSColor.lightGray.setFill(); NSRect(x: 0, y: 650, width: 800, height: 5).fill()
                NSColor.blue.setFill(); NSRect(x: 0, y: 650, width: done, height: 5).fill()
                return true
            }
            let jpeg = ScreenCapture.encodeJPEG(image.cgImage(forProposedRect: nil, context: nil, hints: nil)!, quality: 0.72)!
            return Frame(jpeg: jpeg, pixelSize: r1120, bounds: CGRect(origin: .zero, size: r1120), displayID: 1)
        }
        let r1120 = CGSize(width: 1120, height: 728)
        let bar = PointerAction(name: "click", args: ["x": 357, "y": 896, "element": "Progress bar"])!
        let before = screen(video: 0.2, done: 80)
        check(Seek.still(before, screen(video: 0.8, done: 80), at: bar), "a video playing above does not make a useless click look effective")
        check(!Seek.still(before, screen(video: 0.2, done: 400), at: bar), "a bar that moved did react")
    }

    // The guards a task applies before each click or drag, and the note after a step.
    do {
        func at(_ x: Int, _ y: Int, _ element: String) -> PointerAction {
            PointerAction(name: "click", args: ["x": x, "y": y, "element": element])!
        }
        func held(_ v: PointerGuard.Verdict?) -> String? {
            if case .hold(let s)? = v { return s }
            return nil
        }
        func stopped(_ v: PointerGuard.Verdict?) -> String? {
            if case .stop(let s)? = v { return s }
            return nil
        }
        var events: [String] = []
        func log(_ event: String, _ metrics: TaskLog.Metrics, _ fields: [String: Any]) { events.append(event) }

        var same = PointerGuard()
        for _ in 0..<3 { same.record(at(130, 498, "Mute")) }
        check(same.repeatNote(after: same.actions.last)?.sameSpot == true, "a third click in a row on one spot asks for thought")
        check(
            held(same.check(at(126, 496, "Mute"), step: 4, name: "click", log: log))?.contains("3 times in a row") == true,
            "a fourth click on the same spot is held")
        check(
            stopped(same.check(at(126, 496, "Mute"), step: 5, name: "click", log: log))
                == "I kept going back to “Mute” without getting anywhere. Tell me what it should be.",
            "held twice, the task stops")
        check(events == ["repeatBlocked", "repeatBlocked"], "each hold is logged")

        // The same spot, with the screen before each click: the steps held, once the task is done or stopped.
        func holds(_ screens: [UInt8], on element: String = "Next button") -> [Int] {
            var row = PointerGuard(), steps: [Int] = []
            for (step, shade) in screens.enumerated() {
                var click = at(900, 940, element)
                click.view = [UInt8](repeating: shade, count: 64 * 36)
                if row.check(click, step: step + 1, name: "click", log: log) == nil { row.record(click) } else { steps.append(step + 1) }
            }
            return steps
        }
        check(holds([0, 20, 40, 60, 80, 100, 120, 140]) == [], "eight pages of an installer, with Next at the same place")
        check(holds([0, 0, 0, 0]) == [4], "a button that does nothing is held at the fourth click")
        check(holds([0, 90, 0, 90], on: "Mute") == [4], "a toggle that comes back to where it was too")
        check(holds([0, 20, 40, 60, 60, 80]) == [5], "a page that stays is held, and the next page goes on")
        var pages = PointerGuard()
        for _ in 0..<4 { pages.record(at(900, 940, "Next button")) }
        check(pages.repeatNote(after: pages.actions.last) == nil, "a fourth click that was let go gets no note about a third")

        func again(_ first: PointerAction, _ second: PointerAction) -> Bool {
            var clicks = PointerGuard()
            clicks.record(first)
            clicks.record(at(700, 700, "Next button"))
            return clicks.check(second, step: 3, name: "click", log: { _, _, _ in }) != nil
        }
        check(
            again(at(300, 400, "Notifications checkbox"), at(312, 406, "Notifications checkbox"))
                && again(at(300, 400, "Notifications checkbox"), at(302, 401, "The first checkbox")),
            "a checkbox already clicked is held, a little off under the same name or on the same spot")
        check(
            !again(at(300, 400, "Notifications checkbox"), at(300, 420, "Sounds checkbox"))
                && !again(at(123, 461, "Zoom In menu item in the View menu"), at(121, 462, "Zoom In menu item in the View menu")),
            "the next checkbox of a list and a menu command chosen twice go through")
        var loop = PointerGuard()
        for _ in 0..<2 { loop.record(at(100, 100, "Inbox")); loop.record(at(400, 100, "Archive")) }
        check(held(loop.check(at(102, 101, "Inbox"), step: 5, name: "click", log: log)) != nil, "starting a two-click loop a third time is held")
        check(
            stopped(loop.check(at(102, 101, "Inbox"), step: 6, name: "click", log: log))?.contains("going round in circles") == true,
            "the loop again stops the task")

        var form = PointerGuard()
        for _ in 0..<2 { form.record(at(100, 100, "From")); form.record(at(400, 100, "Search")) }
        form.progressed()
        check(form.check(at(102, 101, "From"), step: 5, name: "click", log: log) == nil, "the same form for the next city, once a price is noted, is no loop")

        // A text typed before each click, on result pages that look alike: the clicks held.
        func holds(typing texts: [String], then elements: [String]) -> [Int] {
            var search = PointerGuard(), held: [Int] = [], count = 0
            for text in texts {
                search.wrote(text)
                for (i, element) in elements.enumerated() {
                    count += 1
                    let click = at(160 + 260 * i, 560, element)
                    if search.check(click, step: count, name: "click", log: log) == nil { search.record(click) } else { held.append(count) }
                }
            }
            return held
        }
        check(holds(typing: ["lemons", "eggs", "sugar", "flour", "butter"], then: ["Add button"]) == [], "Add at the same place, for each product searched")
        check(holds(typing: ["taxi", "hotel", "34.50", "receipt"], then: ["Search mail", "Clear search"]) == [], "another word searched each time is no loop")
        check(holds(typing: ["taxi", "Taxi", " taxi ", "taxi"], then: ["Search button"]) == [4], "the same word again is no progress")
        check(holds(typing: ["taxi", "hotel", "taxi", "hotel", "taxi"], then: ["Search button"]) == [5], "nor are two words in turn")
        check(holds(typing: ["", "", "", ""], then: ["Save button"]) == [4], "nor is an empty text")
        var box = PointerGuard()
        box.record(at(300, 400, "Newsletter checkbox"))
        box.record(at(500, 300, "Name field"))
        box.wrote("Camille")
        check(held(box.check(at(300, 400, "Newsletter checkbox"), step: 4, name: "click", log: log)) != nil, "a checkbox ticked before a text is still held")
        var long = PointerGuard()
        for i in 0..<12 { long.record(at(50 + 70 * i, 200, "Row \(i)")) }
        long.wrote("notes")
        for _ in 0..<3 { long.record(at(500, 900, "Save button")) }
        check(held(long.check(at(500, 900, "Save button"), step: 16, name: "click", log: log)) != nil, "clicks after a text count once the oldest are dropped")

        var tiles = PointerGuard()
        tiles.record(at(200, 300, "Photo tile"))
        tiles.record(at(600, 300, "Next"))
        check(held(tiles.check(at(201, 302, "Photo tile"), step: 3, name: "click", log: log)) != nil, "a tile clicked earlier is held once")
        check(tiles.check(at(201, 302, "Photo tile"), step: 3, name: "click", log: log) == nil, "clicked again right after, it goes")

        // A player that hides its controls: the click on a guessed progress bar did nothing (YouTube, 22 Dec).
        func call(_ name: String, _ x: Int, _ y: Int) -> HoloClient.ToolCall {
            .init(id: "c", name: name, arguments: #"{"element":"Video progress bar","x":\#(x),"y":\#(y)}"#)
        }
        func clicked(_ action: PointerAction, reacted: Bool) -> PointerGuard {
            var g = PointerGuard()
            g.record(action)
            g.acted([call("click", Int(action.x1), Int(action.y1))], missed: reacted ? nil : action)
            return g
        }
        let guess = at(359, 898, "Video progress bar")
        var hidden = clicked(guess, reacted: false)
        hidden.acted([call("move_to", 359, 898)], missed: nil)
        check(
            held(hidden.check(guess, step: 2, name: "click", log: log))?.contains("move_to the middle of the video") == true,
            "a second click on a bar that did not react is held, even after a move to that same point")
        var looked = hidden
        check(stopped(hidden.check(guess, step: 3, name: "click", log: log)) != nil, "insisting stops the task")
        looked.acted([call("move_to", 358, 400)], missed: nil)
        check(looked.check(guess, step: 4, name: "click", log: log) == nil, "once the pointer moved over the video, the same point can be clicked")
        // What must go through.
        var reacted = clicked(guess, reacted: true)
        check(reacted.check(guess, step: 2, name: "click", log: log) == nil, "a click that changed the screen can be done again")
        var closer = clicked(guess, reacted: false)
        check(closer.check(at(360, 898, "Video progress bar"), step: 2, name: "click", log: log) == nil, "a click just beside sets a bar more precisely")
        var fine = PointerGuard()
        for step in 1...6 {
            check(fine.check(at(400 + step, 700, "Seek bar"), step: step, name: "click", log: log) == nil, "fine adjustment \(step) of a bar goes")
            fine.record(at(400 + step, 700, "Seek bar"))
        }
        check(held(fine.check(at(407, 700, "Seek bar"), step: 7, name: "click", log: log)) != nil, "the seventh is held")
        for name in ["Increase button", "Next arrow of the image slider", "Plus button next to the volume slider", "Scroll bar", "Card on the table"] {
            var repeated = PointerGuard()
            for step in 1...3 {
                check(repeated.check(at(500, 500, name), step: step, name: "click", log: log) == nil, "click \(step) on “\(name)” goes")
                repeated.record(at(500, 500, name))
            }
        }
        check(
            Seek.isBar("Video progress bar at 3:33") && Seek.isBar("Seek bar") && Seek.isBar("Barre de lecture") && Seek.isBar("Timeline")
                && !Seek.isBar("Search bar") && !Seek.isBar("Address bar") && !Seek.isBar("Bar chart") && !Seek.isBar("Timeline tab"),
            "the bar of a player")
        for name in ["Opacity slider", "Font size slider track", "Bathroom slider handle", "Volume slider", "Plus button to increase volume"] {
            check(!Seek.isBar(name) && !Seek.isControl(name), "a setting is not a player's control: \(name)")
            var same = PointerGuard()
            for _ in 0..<3 { same.record(at(300, 300, name)) }
            check(held(same.check(at(300, 300, name), step: 4, name: "click", log: log))?.contains("3 times in a row") == true, "it keeps the usual note")
        }
        check(Seek.isControl("Pause button") && Seek.isControl("Mute") && !Seek.isControl("Save button"), "the controls of a player")
        check(!Seek.advice("Pause button").contains("Read the time") && Seek.advice("Seek bar").contains("Read the time"), "a bar shows a time")
        let far = PointerAction(name: "click", args: ["x": 1e300, "y": -1e300, "element": "Seek bar"])!
        check(Seek.unmoved(far).contains("around 1000,0 "), "a click far outside is on the edge, as the real one was")

        var twice = PointerGuard()
        twice.record(at(300, 300, "Open"))
        check(twice.repeatNote(after: twice.actions.last) == nil, "one click needs no note")
        twice.record(at(300, 300, "Open"))
        check(twice.repeatNote(after: twice.actions.last)?.sameSpot == false, "a second click in a row gets a note")
    }
}

// Consent banners, decided on lines already read (the night bench lost YouTube and Translate to them).
@MainActor func consentChecks() async {
    do {
        func L(_ t: String, _ x: Double, _ y: Double) -> (text: String, x: Double, y: Double) { (Consent.fold(t), x, y) }
        let youtube = [
            L("Before you continue to YouTube", 500, 150), L("We use cookies and data to:", 480, 220),
            L("If you choose \"Accept all\", we will also use cookies", 480, 420),
        ]
        let yt = Consent.find(lines: youtube)
        check(yt != nil && yt?.x == nil, "a banner whose buttons are below the fold is found, to be scrolled")
        let google = [
            L("Before you continue to Google", 500, 200), L("We use cookies and data", 500, 260),
            L("Reject all", 420, 800), L("Accept all", 580, 800),
        ]
        let g = Consent.find(lines: google)
        check(g?.label == "reject all" && g?.reject == true && g?.x == 420, "with both buttons in sight, the refusal is clicked")
        check(
            Consent.find(lines: [L("Privacy", 900, 980), L("Accept invitation", 500, 500)]) == nil,
            "a footer Privacy link and an Accept button are not a banner")
        check(
            Consent.find(lines: [L("We use cookies to improve your experience", 500, 900), L("Accept all", 800, 940)])?.label == "accept all",
            "acceptance only when there is no refusal")
        check(Consent.isAbout("accept the cookies on this site") && !Consent.isAbout("open YouTube"), "a request about cookies is left to Holo")
    }
    check(
        Agent.describesAction("Click the \"Show both\" radio button.") && Agent.describesAction("I will now open the settings")
            && !Agent.describesAction("Canberra is the capital of Australia.") && !Agent.describesAction("The license is MIT."),
        "a described action is not an answer; a real answer is")

    check(
        HoloTools.translate(name: "hotkey", args: ["keys": "[\"Enter\"]"]).lines == ["press return"]
            && HoloTools.translate(name: "hotkey", args: ["keys": "['cmd', 'l']"]).lines == ["press cmd+l"],
        "a list written as text (\"[\\\"Enter\\\"]\") is read as keys")
}
