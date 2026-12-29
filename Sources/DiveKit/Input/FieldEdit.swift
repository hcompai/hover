import AppKit
import ApplicationServices

extension FieldText {
    /// Exists only for one foreground write tool, including its optional Return.
    struct Intent {
        let pid: pid_t?
        let description: String
        let point: CGPoint?
        let witness: ClickWitness?
        let submit: Bool
        /// The field Hover last clicked, when Holo calls this one by the same name.
        var clicked: AXUIElement?
    }

    @MainActor struct BoundEdit {
        let ref: AXUIElement
        let pid: pid_t
        let window: AXUIElement?
        let evidence: WriteEvidence
        let mode: WriteEvidence.Mode
        let text: String
        let alreadySet: Bool
        let lineBreak: LineBreak

        static func prepare(_ command: Command, intent: Intent) throws -> Self? {
            let text: String
            let requested: WriteEvidence.Mode
            switch command {
            case .type(let s):
                text = s
                requested = .insert
            case .typeReplacing(let s):
                text = s
                requested = .replace
            case .typeAppending(let s):
                text = s
                requested = .append
            default: return nil
            }
            guard let pid = intent.pid, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
                throw InputError("The active application changed. Inspect it before typing.")
            }
            guard let ref = FieldText.focusedField() else { throw InputError(WriteEvidence.missing) }
            AXUIElementSetMessagingTimeout(ref, 0.045)
            let role = AXRead.string(ref, kAXRoleAttribute)
            let kind = AXRead.string(ref, kAXSubroleAttribute)
            let protected =
                (role + kind).range(of: "secure|password", options: [.regularExpression, .caseInsensitive]) != nil
                || AXRead.attr(ref, kAXEnabledAttribute) as? Bool == false
                || AXRead.attr(ref, "AXEditable") as? Bool == false
            guard !protected else { throw InputError(WriteEvidence.blocked) }
            if let target = intent.witness {
                guard CFEqual(target.ref, ref), AXTarget.textRoles.contains(target.identity.role) else {
                    throw InputError(WriteEvidence.conflict)
                }
            } else if let point = intent.point {
                guard let frame = AXRead.rect(ref), frame.contains(point) else {
                    throw InputError(WriteEvidence.conflict)
                }
            }
            let pointed = intent.point != nil || intent.clicked.map { CFEqual($0, ref) } == true
            var label = ""
            if !pointed && !intent.description.isEmpty {
                for key in [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute] {
                    label = AXRead.string(ref, key)
                    if !label.isEmpty { break }
                }
            }
            if let refusal = WriteEvidence.refusal(
                editable: AXTarget.textRoles.contains(role), protected: protected,
                label: label, description: intent.description, pointed: pointed)
            {
                throw InputError(refusal)
            }
            let single = role != "AXTextArea"
            if single && text.contains(where: \.isNewline) {
                throw InputError("A line break could submit this single-line field. Choose a multiline editor.")
            }
            // Not in an app that is a page of its own (WebShell): Tab indents a list in Obsidian or Notion, and code in VS Code.
            if let refusal = WriteEvidence.leaves(text, oneLine: single, page: Browser.frontmostIsBrowser) { throw InputError(refusal) }
            let mode: WriteEvidence.Mode = single && requested == .insert ? .replace : requested
            let before = AXRead.attr(ref, kAXValueAttribute) as? String
            var selection: NSRange?
            if mode == .insert, let raw = AXRead.attr(ref, kAXSelectedTextRangeAttribute),
                CFGetTypeID(raw) == AXValueGetTypeID()
            {
                var range = CFRange()
                if AXValueGetValue(raw as! AXValue, .cfRange, &range) {
                    selection = NSRange(location: range.location, length: range.length)
                }
            }
            let evidence = WriteEvidence(before: before, text: text, mode: mode, selection: selection)
            return Self(
                ref: ref, pid: pid, window: AXRead.node(ref, kAXWindowAttribute), evidence: evidence,
                mode: mode, text: text, alreadySet: mode == .replace && before == text,
                lineBreak: text.contains(where: \.isNewline)
                    ? .kind(of: ref, app: NSWorkspace.shared.frontmostApplication?.bundleIdentifier) : .full)
        }

        func isCurrent() -> Bool {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                let focused = FieldText.focusedField(), CFEqual(ref, focused)
            else { return false }
            if let window {
                guard let now = AXRead.node(focused, kAXWindowAttribute), CFEqual(window, now) else {
                    return false
                }
            }
            return true
        }

        func readback() -> WriteEvidence.Status {
            guard isCurrent() else { return .changedTarget }
            return evidence.status(after: AXRead.attr(ref, kAXValueAttribute) as? String, sameTarget: true)
        }

        /// Allow a short accessibility update delay, without sleeping on the normal path.
        func settledStatus() async throws -> WriteEvidence.Status {
            var result = readback()
            #if os(Windows) || os(Linux)
                // The keys wait in the queue of the program, which takes them one by one.
                let waits = [15, 35, 70, 130, 250, 500]
            #else
                let waits = [15, 35, 70]
            #endif
            for ms in waits where result == .mismatch {
                try await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
                result = readback()
            }
            return result
        }
    }
}
