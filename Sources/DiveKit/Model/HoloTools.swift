import Foundation

/// Holo's desktop tools (the names H's own desktop agent uses), and their translation into
/// Hover command lines for the Executor. Coordinates are Holo's native [0, 1000] grid over
/// the screenshot it saw, which is also the Executor's grid: no conversion.
public enum HoloTools {
    public struct Step: Equatable {
        /// Command lines for the Executor (empty for `answer`).
        public var lines: [String] = []
        /// A short human caption of the action ("Click · Dark mode thumbnail").
        public var caption: String?
        /// Set by `answer`: the reply to the user, the task is over.
        public var answer: String?
        /// The call could not be translated; this goes back to the model as the tool result.
        public var error: String?
        /// A click on something irreversible (Send, Delete, Pay…): where, and what it says.
        public var risky: (point: String, label: String)?
        /// look_at_display: which display (1-based) to show next.
        public var display: Int?
        public static func == (a: Step, b: Step) -> Bool {
            a.lines == b.lines && a.caption == b.caption && a.answer == b.answer && a.error == b.error && a.risky?.point == b.risky?.point
        }
    }

    static func tool(_ name: String, _ description: String, _ properties: [String: Any], _ required: [String]) -> [String: Any] {
        [
            "type": "function",
            "function": [
                "name": name, "description": description,
                "parameters": ["type": "object", "properties": properties, "required": required],
            ],
        ]
    }
    static let x: [String: Any] = ["type": "integer", "description": "X coordinate as integer in [0, 1000]"]
    static let y: [String: Any] = ["type": "integer", "description": "Y coordinate as integer in [0, 1000]"]
    static let tableName: [String: Any] = ["type": "string", "description": "Numbers only: the table's name, if the sheet has several"]
    static let fileNames: [String: Any] = [
        "type": "array", "items": ["type": "string"], "description": "Exact names in the folder in front, e.g. [\"a.pdf\", \"b.png\"]",
    ]
    static let element: [String: Any] = ["type": "string", "description": "Detailed description of the target UI element"]

    /// The request may copy a page's figures, as rows and columns.
    static func wantsTable(_ request: String) -> Bool {
        let t = request.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        return t.range(
            of: "\\b(tableurs?|(google |g)?sheets?|spreadsheets?|feuilles? de calcul|excel|csv|copy|copie[rz]?)\\b",
            options: .regularExpression) != nil
    }

    /// The tools a request needs: the everyday ones, plus those its words call for (each tool sent is read
    /// again by Holo at every step, so the rest stay out).
    static let pixelWords = ["piskel", "pixel", "sprite"]

    /// `app`: the app worked in, by its bundle ID, for the tools of its own (`AppEvents`), and whether it is `inFront`.
    public static func schemas(
        for request: String, displays: Int = 1, spreadsheet: Bool = false, finder: Bool = false, app: String? = nil, inFront: Bool = false
    ) -> [[String: Any]] {
        let t = " " + (request + " " + SpokenLanguage.inEnglish(request)).lowercased().folding(options: .diacriticInsensitive, locale: nil) + " "
        func has(_ words: [String]) -> Bool { words.contains { t.contains($0) } }
        var skip: Set<String> = []
        if displays < 2 { skip.insert("look_at_display") }
        if !has(["zoom", "map", "google earth", "street view", "where i am", "image", "photo", "picture"]) { skip.insert("zoom") }
        if !has(["copy", "screenshot", "capture", "snapshot", "paste", "put it in"]) { skip.formUnion(["copy_part", "copy_region"]) }
        if !wantsTable(request) { skip.insert("copy_table") }
        if !has(["end", "bottom", "top"]) { skip.insert("scroll_to_end") }
        if !has(["excalidraw", "diagram", "drawing", "schema", "sketch", "whiteboard", "draw", "reproduce", "camera", "webcam"]) {
            skip.formUnion(["read_diagram", "draw_diagram"])
        }
        if !has(pixelWords) { skip.insert("pixel_art") }
        if !SpokenLanguage.readable(request) { skip.subtract(["zoom", "copy_part", "copy_region", "copy_table", "scroll_to_end"]) }
        if !spreadsheet { skip.formUnion(Spreadsheet.tools) }
        if !finder { skip.formUnion(FinderFiles.tools) }
        #if os(Windows) || os(Linux)
            let schemas = here
        #endif
        // Last: what comes before them stays the same for Holo's cache.
        return schemas.filter { !skip.contains((($0["function"] as? [String: Any])?["name"] as? String) ?? "") }
            + AppEvents.schemas(of: app, inFront: inFront)
    }

    /// Without a window there is no folder and no spreadsheet "in front": their tools say which one.
    static func hidden(_ tools: [[String: Any]], app: String?) -> [[String: Any]] {
        let mine = AppScript.hiddenTools(of: app), sheets = app.map { Spreadsheet.apps[$0] != nil } ?? false
        let place: [String: Any] =
            sheets
            ? ["type": "string", "description": "The spreadsheet's name, when several are open"]
            : ["type": "string", "description": "The folder to work in, e.g. ~/Downloads (default: the desktop)"]
        let told = tools.map { tool -> [String: Any] in
            guard var function = tool["function"] as? [String: Any], let name = function["name"] as? String, mine.contains(name),
                sheets || FinderFiles.tools.contains(name), var parameters = function["parameters"] as? [String: Any],
                var properties = parameters["properties"] as? [String: Any]
            else { return tool }
            properties[sheets ? "document" : "folder"] = place
            parameters["properties"] = properties
            function["parameters"] = parameters
            return ["type": "function", "function": function]
        }
        guard sheets else { return told }
        return told + [
            tool(
                Spreadsheet.new, "Make a new empty spreadsheet, saved in Documents. Then fill it with write_cells.",
                ["title": ["type": "string", "description": "Its file name"]], ["title"])
        ]
    }

    #if os(Windows) || os(Linux)
        private static let here = schemas.map { WindowsWords.here(tool: $0) as? [String: Any] ?? $0 }
    #endif

    public static let schemas: [[String: Any]] = [
        tool(
            "click", "Click at (x, y) coordinates",
            [
                "element": element, "x": x, "y": y,
                "hold": [
                    "type": "string", "enum": ["shift", "cmd", "alt"],
                    "description": "Key held during the click, e.g. shift or cmd to add an item to the selection instead of replacing it",
                ],
            ], ["element", "x", "y"]),
        tool("double_click", "Double-click at (x, y) coordinates", ["element": element, "x": x, "y": y], ["element", "x", "y"]),
        tool("right_click", "Right-click at (x, y) coordinates", ["element": element, "x": x, "y": y], ["element", "x", "y"]),
        tool(
            "write",
            "Type text. With x and y, click there first to focus the field. Set mode when the field already holds text: replace puts your text in place of all of it (a one-line field is always replaced), append adds it at the end. Hover then tells you what the field holds. Set submit to press Return after typing.",
            [
                "text": ["type": "string", "description": "The text to type"], "element": element, "x": x, "y": y,
                "mode": [
                    "type": "string", "enum": ["replace", "append"],
                    "description": "replace: your text takes the place of the field's whole text; append: added at its end",
                ],
                "submit": ["type": "boolean", "description": "Press Return after typing"],
            ], ["text"]),
        tool(
            "hotkey", "Press a key or a shortcut, e.g. return, escape, tab, cmd+l, cmd+shift+t",
            ["keys": ["type": "string", "description": "Keys joined with +"]], ["keys"]),
        tool(
            "press_keys", "Press several keys or shortcuts one after another, in order, e.g. [\"up\", \"up\", \"left\"]",
            ["keys": ["type": "array", "items": ["type": "string"], "description": "Keys or shortcuts, in order (at most 12)"]], ["keys"]),
        tool(
            "scroll", "Scroll at (x, y)",
            [
                "x": x, "y": y, "direction": ["type": "string", "enum": ["up", "down", "left", "right"]],
                "amount": ["type": "integer", "description": "Wheel notches, 1-30 (default 5)"],
            ], ["x", "y", "direction"]),
        tool(
            "drag_and_drop", "Press at (x1, y1), move and release at (x2, y2)",
            ["x1": x, "y1": y, "x2": x, "y2": y], ["x1", "y1", "x2", "y2"]),
        tool("move_to", "Move the mouse to (x, y) to reveal a hover, tooltip or menu", ["element": element, "x": x, "y": y], ["x", "y"]),
        tool("open_app", "Open or switch to a Mac application by name", ["name": ["type": "string"]], ["name"]),
        tool("go_to_url", "In the frontmost browser, open a URL", ["url": ["type": "string"]], ["url"]),
        tool(
            "set_volume",
            "Set the volume of the Mac's sound directly, without opening Control Center or System Settings. For the sound of one video, call or app, use its own control instead.",
            ["volume": ["type": "string", "description": VolumeChange.usage]], ["volume"]),
        tool(
            "wait", "Wait for the screen to change (page load, animation)",
            ["seconds": ["type": "number", "description": "0.1 to 5"]], ["seconds"]),
        tool(
            "point_at", "Show the user where something is on screen, without clicking",
            ["element": element, "x": x, "y": y, "note": ["type": "string", "description": "Short label shown next to it"]], ["x", "y"]),
        tool(
            "look_at_display", "Show another display (numbered in the context) in the next screenshots",
            ["display": ["type": "integer", "description": "Display number, from 1"]], ["display"]),
        tool(
            "zoom",
            "Zoom in or out: on a map, on the place under (x, y) (better than + / - buttons, which zoom on the centre); on a page or a picture, the whole view.",
            [
                "element": element, "x": x, "y": y, "direction": ["type": "string", "enum": ["in", "out"]],
                "steps": ["type": "integer", "description": "How much, 1-10 (default 3)"],
            ], ["x", "y", "direction"]),
        tool(
            "copy_part",
            "Copy, as a picture, the part of the page or screen the user describes (a diagram, a chart, a picture, a section): it looks for it, scrolling down screen by screen if needed, centers it and copies it to the clipboard. Then paste it with cmd+v where the user wants it.",
            ["description": ["type": "string", "description": "What to copy, in the user's words, e.g. the architecture diagram"]], ["description"]),
        tool(
            "copy_table",
            "Copy a table of the web page in front as rows and columns, for a spreadsheet: all its rows, also those off the screen. Tells you the page's heading, its address and the first rows. Then paste it with cmd+v.",
            [
                "columns": [
                    "type": "array", "items": ["type": "string"],
                    "description": "Only these columns, by their names in the table's header; empty for all. The names of the rows always come too.",
                ]
            ], []),
        tool(
            "copy_region",
            "Copy a part of the screen as a picture (a diagram, a chart, an image) to the clipboard, sharp. Give its top-left and bottom-right corners. Then paste it with cmd+v where the user wants it.",
            ["element": element, "x1": x, "y1": y, "x2": x, "y2": y], ["x1", "y1", "x2", "y2"]),
        tool(
            "center",
            "Scroll so the place at (x, y) comes to the middle of the screen: to see what continues past an edge, or the rest of something cut off at the bottom.",
            ["element": element, "x": x, "y": y], ["x", "y"]),
        tool(
            "scroll_to_end", "Scroll the page under (x, y) smoothly to its end (or its top), in one call: it stops by itself when the page stops moving.",
            ["x": x, "y": y, "direction": ["type": "string", "enum": ["down", "up"]]], []),
        tool(
            "read_diagram",
            "Read a drawing or diagram (boxes, texts, arrows) sharply: from the Mac's camera (the user holds a paper up to it) or from the screen. Then call draw_diagram.",
            [
                "source": [
                    "type": "string", "enum": ["camera", "screen"], "description": "camera if the user shows it to the webcam, screen if it is displayed",
                ],
                "hint": ["type": "string", "description": "What the user said about it, if anything"],
            ], ["source"]),
        tool(
            "draw_diagram",
            "Draw the diagram read by read_diagram on the open Excalidraw page with the mouse, box by box then arrow by arrow, with its exact texts.",
            [:], []),
        tool(
            "pixel_art",
            "Draw a pixel art on the open Piskel page, or change the one you drew there: it is painted for you, part by part, in a few seconds.",
            [
                "subject": [
                    "type": "string",
                    "description": "What to draw, in the user's words, with every detail they gave; for a change, only the change, e.g. add a hat",
                ],
                "change": ["type": "boolean", "description": "true to change the drawing you made before"],
            ], ["subject"]),
        tool(
            "read_table",
            "Read the spreadsheet in front (Numbers, Excel): exact values and formulas, also those off the screen. Use it before answering about a sheet or changing it.",
            ["range": ["type": "string", "description": "e.g. A1:F40; all of it by default"], "table": tableName], []),
        tool(
            "write_cells",
            "Write values and formulas in the spreadsheet in front, without clicking, then read them back. Better than typing in cells.",
            [
                "cell": ["type": "string", "description": "The top-left cell, e.g. B2"],
                "rows": [
                    "type": "array", "items": ["type": "array", "items": ["type": ["string", "number", "null"]]],
                    "description": "Rows of values, e.g. [[\"Rent\", 900], [\"Total\", \"=SUM(B2:B3)\"]]. null leaves a cell as it is, \"\" empties it.",
                ], "table": tableName,
            ], ["cell", "rows"]),
        tool(
            "format_cells", "Change how cells of the spreadsheet in front look",
            [
                "range": ["type": "string", "description": "e.g. B2:B10"], "format": ["type": "string", "enum": Spreadsheet.formats],
                "fill": ["type": "string", "enum": Spreadsheet.colors.keys.sorted()],
                "text_color": ["type": "string", "enum": Spreadsheet.colors.keys.sorted()],
                "align": ["type": "string", "enum": ["left", "center", "right"]], "table": tableName,
            ], ["range"]),
        tool(
            "sort_table", "Sort the rows of the table in front by one column, whole rows together",
            [
                "column": ["type": "string", "description": "Its letter, e.g. B"], "order": ["type": "string", "enum": ["ascending", "descending"]],
                "has_header": ["type": "boolean", "description": "The first row is a header and stays on top (default true)"],
                "header_row": ["type": "integer", "description": "The row the table starts at, when something is above it, e.g. 4 (default 1)"],
                "table": tableName,
            ], ["column", "order"]),
        tool(
            "list_files",
            "List the files of the Finder window in front: exact names, kinds, sizes, dates and what is selected, also those off the screen. Use it before answering about a folder or changing it.",
            [
                "folder": ["type": "string", "description": "Another folder: Photos/2024 or .. from the one in front, or ~/Documents"],
                "match": ["type": "string", "description": "Only names that contain this, e.g. .pdf"],
                "sort": ["type": "string", "enum": FinderFiles.sorts, "description": "date: newest first, size: largest first (default name)"],
            ], []),
        tool(
            "move_files", "Move files or folders of the Finder window in front to an existing folder. Better than dragging. Never replaces a file.",
            ["names": fileNames, "to": ["type": "string", "description": "Photos/2024 or .. from the folder in front, or ~/Documents"]], ["names", "to"]),
        tool(
            "rename_files", "Rename files or folders of the Finder window in front, many in one call",
            [
                "renames": [
                    "type": "array",
                    "items": ["type": "object", "properties": ["from": ["type": "string"], "to": ["type": "string"]], "required": ["from", "to"]],
                    "description": "e.g. [{\"from\": \"a.pdf\", \"to\": \"Invoice.pdf\"}]",
                ]
            ], ["renames"]),
        tool("new_folder", "Make a folder in the Finder window in front", ["name": ["type": "string"]], ["name"]),
        tool(
            "trash_files", "Move files or folders of the Finder window in front to the Trash, only when the user asked to delete them",
            ["names": fileNames], ["names"]),
        tool(
            "answer", "Report the result or answer the user's question in the language of their request",
            ["content": ["type": "string", "description": "The answer content"]], ["content"]),
    ]

    public static func translate(name: String, args: [String: Any]) -> Step {
        var step = Step()
        func num(_ key: String) -> Double? {
            if let d = args[key] as? Double { return d }
            if let i = args[key] as? Int { return Double(i) }
            if let s = args[key] as? String { return Double(s.trimmingCharacters(in: .whitespaces)) }
            return nil
        }
        func xy(_ kx: String = "x", _ ky: String = "y") -> String? {
            guard let x = num(kx), let y = num(ky) else { return nil }
            return "\(Int(min(1000, max(0, x)).rounded())),\(Int(min(1000, max(0, y)).rounded()))"
        }
        let what = (args["element"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        func caption(_ verb: String) -> String { what.map { "\(verb) · \($0)" } ?? verb }

        switch name {
        case "click", "double_click", "right_click":
            guard let p = xy() else { step.error = "\(name) needs integer x and y in [0, 1000]."; return step }
            let hold = heldKeys(args)
            if let hold, !hold.split(separator: "+").allSatisfy({ KeyMap.modifier(String($0)) != nil }) {
                step.error = "hold takes shift, cmd or alt."; return step
            }
            step.lines = [(name == "click" ? "click " : name == "double_click" ? "doubleclick " : "rightclick ") + p + (hold.map { " " + $0 } ?? "")]
            let verb = name == "click" ? "Click" : name == "double_click" ? "Double-click" : "Right-click"
            step.caption = caption(verb) + (hold.map { " (\($0))" } ?? "")
            if let what, isRisky(what) { step.risky = (p, what) }
        case "write":
            guard let text = args["text"] as? String else { step.error = "write needs text."; return step }
            if let p = xy() { step.lines.append("click " + p) }
            switch (args["mode"] as? String)?.lowercased() {
            case "replace": step.lines.append("replacetext " + escape(text))
            case "append" where !text.isEmpty: step.lines.append("appendtext " + escape(text))
            default: if !text.isEmpty { step.lines.append("type " + escape(text)) }
            }
            if args["submit"] as? Bool == true { step.lines.append("press return") }
            step.caption = "Type · " + (text.count > 40 ? String(text.prefix(40)) + "…" : text)
        case "hotkey", "press", "key":
            guard let keys = keyCombo(args["keys"] ?? args["key"]) else { step.error = "hotkey needs keys, e.g. cmd+l."; return step }
            step.lines = ["press " + keys]
            step.caption = "Keys · " + keys
            if let label = destructive(keys) { step.risky = ("500,500", label) }
        case "center":
            guard let p = xy(), let y = num("y") else { step.error = "center needs x and y."; return step }
            let dy = Int((min(1000, max(0, y)) - 500).rounded())
            guard abs(dy) >= 30 else { step.error = "That place is already in the middle of the screen."; return step }
            step.lines = ["move " + p, "scroll \(dy)"]
            step.caption = "Centering" + (what.map { " · " + $0 } ?? "")
        case "zoom":
            guard let p = xy() else { step.error = "zoom needs x and y."; return step }
            let steps = Int(max(1, min(10, num("steps") ?? 3)))
            let inward = (args["direction"] as? String ?? "in").lowercased() != "out"
            step.lines = ["scroll \(p) \(inward ? "up" : "down") \(steps)"]
            step.caption = (inward ? "Zoom in" : "Zoom out") + (what.map { " · " + $0 } ?? "")
        case "press_keys":
            var raw: [Any] = []
            if let list = args["keys"] as? [Any] {
                raw = list
            } else if let text = args["keys"] as? String {
                raw = text.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init)
            }
            let combos = raw.prefix(12).compactMap { keyCombo($0) }
            guard !combos.isEmpty else { step.error = "press_keys needs keys, e.g. [\"up\", \"left\"]."; return step }
            // A short gap between moves lets the app animate each one.
            step.lines = combos.enumerated().flatMap { i, c in i == 0 ? ["press " + c] : ["wait 50", "press " + c] }
            step.caption = "Keys · " + combos.joined(separator: " ")
            if let label = combos.compactMap(destructive).first { step.risky = ("500,500", label) }
        case "scroll":
            let p = xy() ?? "500,500"
            let dir = (args["direction"] as? String)?.lowercased() ?? "down"
            guard ["up", "down", "left", "right"].contains(dir) else { step.error = "direction is up, down, left or right."; return step }
            let n = Int(min(30, max(1, num("amount") ?? 5)))
            if dir == "up" || dir == "down" {
                // At most 80% of a screen per scroll: what was at the bottom is still in view, nothing is skipped.
                let dy = min(n * 100, 800)
                step.lines = ["move " + p, "scroll \(dir == "down" ? dy : -dy)"]
            } else {
                step.lines = ["scroll \(p) \(dir) \(n)"]
            }
            step.caption = "Scroll " + dir
        case "drag_and_drop", "drag":
            guard let a = xy("x1", "y1"), let b = xy("x2", "y2") else { step.error = "drag_and_drop needs x1, y1, x2, y2."; return step }
            step.lines = ["drag \(a) \(b)"]
            step.caption = "Drag"
        case "move_to", "hover":
            guard let p = xy() else { step.error = "move_to needs x and y."; return step }
            step.lines = ["move " + p]
            step.caption = caption("Hover")
        case "open_app":
            guard let app = (args["name"] as? String)?.trimmingCharacters(in: .whitespaces), !app.isEmpty else {
                step.error = "open_app needs a name."; return step
            }
            step.lines = ["open " + app]
            step.caption = "Open · " + app
        case "go_to_url":
            guard let url = (args["url"] as? String)?.trimmingCharacters(in: .whitespaces), !url.isEmpty else {
                step.error = "go_to_url needs a url."; return step
            }
            step.lines = ["url " + url]
            step.caption = "Go to · " + url
        case "set_volume":
            let asked = args["volume"] as? String ?? (args["volume"] as? NSNumber)?.stringValue ?? ""
            let value = asked.trimmingCharacters(in: CharacterSet(charactersIn: " %"))
            guard VolumeChange(value) != nil else { step.error = "set_volume needs volume: \(VolumeChange.usage)."; return step }
            step.lines = ["volume " + value]
            step.caption = "Volume · " + value
        case "wait":
            let ms = Int(min(5, max(0.1, num("seconds") ?? 1)) * 1000)
            step.lines = ["wait \(ms)"]
            step.caption = "Wait"
        case "point_at":
            guard let x = num("x"), let y = num("y") else { step.error = "point_at needs x and y."; return step }
            let cx = Int(min(1000, max(0, x))), cy = Int(min(1000, max(0, y)))
            step.lines = ["clear pointer", "circle \(cx),\(cy),28 purple id pointer"]
            let note = (args["note"] as? String) ?? what ?? ""
            if !note.isEmpty { step.lines.append("label \(cx),\(min(985, cy + 45)) purple id pointer : \(note)") }
            step.caption = caption("Here")
        case "look_at_display":
            guard let n = num("display") ?? num("number"), (1..<100).contains(n) else { step.error = "look_at_display needs a display number."; return step }
            step.display = Int(n)
            step.caption = "Display \(Int(n))"
        case "answer":
            let text = (args["content"] as? String ?? args["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            step.answer = text.isEmpty ? "Done" : text
        default:
            step.error = "Unknown tool \(name)."
        }
        return step
    }

    /// Shortcuts that close, quit or rearrange the user's things, and what a request must ask for to allow them (nil:
    /// nothing does).
    private static let shortcuts: [(keys: Set<String>, label: String, asked: RequestReading.Trait?)] = [
        (["cmd", "q"], "Quit the app", .close), (["cmd", "alt", "q"], "Quit the app", .close),
        (["cmd", "shift", "q"], "Log out", nil), (["cmd", "alt", "shift", "q"], "Log out", nil),
        (["cmd", "w"], "Close the tab or window", .close), (["cmd", "shift", "w"], "Close the window", .close),
        (["cmd", "alt", "w"], "Close all windows", .close), (["cmd", "m"], "Minimize the window", .close),
        (["cmd", "h"], "Hide the app", .close), (["cmd", "alt", "h"], "Hide other apps", .close),
        (["ctrl", "cmd", "f"], "Toggle full screen", .fullScreen), (["cmd", "alt", "escape"], "Force quit", .close),
        (["cmd", "delete"], "Delete", nil), (["cmd", "shift", "delete"], "Empty the trash", nil),
    ]

    static func destructive(_ combo: String) -> String? {
        #if os(Windows) || os(Linux)
            if let found = WindowsKeys.destructive(combo) { return found.label }
            // Ctrl+H and Ctrl+M hide nothing there.
            if ["cmd+h", "cmd+m", "cmd+alt+h"].contains(combo) { return nil }
        #endif
        let keys = Set(combo.split(separator: "+").map(String.init))
        return shortcuts.first { $0.keys == keys }?.label
    }

    /// The shortcuts among these lines only delete: the user is asked (ActionGuard). Any other one needs to be in the request.
    static func deletes(_ lines: [String]) -> Bool {
        let labels = lines.filter { $0.hasPrefix("press ") }.compactMap { destructive(String($0.dropFirst(6))) }
        return !labels.isEmpty && labels.allSatisfy { ["Delete", "Empty the trash"].contains($0) }
    }

    /// The request asks for what the shortcut with this label does.
    static func asked(_ label: String, _ reading: RequestReading) -> Bool {
        #if os(Windows) || os(Linux)
            // The same label whichever way it is asked for.
            if label == "Minimize the window" { return reading.has(.close) }
        #endif
        return shortcuts.first { $0.label == label }?.asked.map(reading.has) ?? false
    }

    /// Words of controls whose click cannot be taken back.
    static func isRisky(_ element: String) -> Bool {
        let t =
            " "
            + element.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ") + " "
        // Third-party button labels can be localized even when the user speaks English.
        let words = [
            "envoyer", "envoie", "send", "supprimer", "supprime", "delete", "erase", "effacer", "remove", "payer", "pay", "paiement",
            "payment", "acheter", "buy", "commander", "order", "purchase", "checkout", "virement", "transfer", "publier",
            "publish", "post", "poster", "tweet", "soumettre", "submit", "place order", "confirmer la commande", "valider la commande",
            "abandonner", "abandon", "resign", "forfeit", "quitter la partie",
        ]
        return words.contains { t.contains(" \($0) ") }
    }

    /// `type` reads \n as Return, \t as a tab, \s as a space, \u{202F} as the character of that number and \\ as a backslash.
    /// A command line loses the white space around it, of any kind (`CommandParser`): that of the text (" and more", an indented
    /// line, the narrow space before a euro sign) is written that way.
    static func escape(_ text: String) -> String {
        let scalars = text.unicodeScalars
        var out = ""
        for i in scalars.indices {
            let edge = i == scalars.startIndex || scalars.index(after: i) == scalars.endIndex
            switch scalars[i] {
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            case " " where edge: out += "\\s"
            case let c where edge && CharacterSet.whitespaces.contains(c): out += "\\u{" + String(c.value, radix: 16, uppercase: true) + "}"
            case let c: out.unicodeScalars.append(c)
            }
        }
        return out
    }

    /// The keys a click holds, as one combination; nil for a plain click.
    static func heldKeys(_ args: [String: Any]) -> String? { keyCombo(args["hold"]) }

    /// "Command+Shift+T", ["cmd", "l"], "ctrl-c", "Enter" → "cmd+shift+t", "cmd+l", "ctrl+c", "return".
    static func keyCombo(_ value: Any?) -> String? {
        var parts: [String]
        // Holo sometimes writes a list as text ("[\"Enter\"]", "['cmd', 'l']"): read it as the list.
        if let s = value as? String, s.trimmingCharacters(in: .whitespaces).hasPrefix("[") {
            let inner = s.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
            return keyCombo(inner.components(separatedBy: ",").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"'")) })
        }
        if let list = value as? [String] {
            parts = list
        } else if let s = value as? String {
            let sep: Character = s.contains("+") ? "+" : (s.count > 1 && s.contains("-") && !s.hasPrefix("-") ? "-" : " ")
            parts = s.split(separator: sep).map(String.init)
        } else {
            return nil
        }
        #if os(Windows) || os(Linux)
            parts = parts.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
            guard !parts.isEmpty else { return nil }
            // With ⌘ in it, it is spelled as Hover's own code does already.
            if !parts.contains(where: ["cmd", "command", "⌘"].contains) { return WindowsKeys.shared(parts) }
        #endif
        let alias = [
            "command": "cmd", "⌘": "cmd", "meta": "cmd", "super": "cmd", "control": "ctrl", "⌃": "ctrl", "option": "alt", "opt": "alt", "⌥": "alt",
            "⇧": "shift", "enter": "return", "esc": "escape", "backspace": "delete", "arrowup": "up",
            "arrowdown": "down", "arrowleft": "left", "arrowright": "right", "spacebar": "space", "pgup": "pageup", "pgdn": "pagedown",
        ]
        parts = parts.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }.map { alias[$0] ?? $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "+")
    }
}
