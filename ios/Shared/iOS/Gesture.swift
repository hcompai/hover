import Foundation

/// What Holo asked for. Points are fractions of the screenshot, from the top left.
public enum Gesture: Sendable, Hashable {
    case tap(String, x: Double, y: Double)
    case hold(String, x: Double, y: Double, seconds: Double)
    /// `replacing`: what the field holds goes away first.
    case write(String, text: String, x: Double, y: Double, replacing: Bool = false)
    case swipe(x: Double, y: Double, toX: Double, toY: Double)
    case home
    case openApp(String)
    case wait(Double)
    case quick(Quick)
    case answer(String)

    /// The line shown in the Dynamic Island.
    /// The line in the island.
    public func caption(french: Bool) -> String {
        switch self {
        case .tap(let what, _, _), .hold(let what, _, _, _): what.prefix(1).uppercased() + what.dropFirst()
        case .write(_, let text, _, _, _): french ? "J’écris « \(text) »" : "Writing “\(text)”"
        case .swipe: french ? "Je fais défiler" : "Scrolling"
        case .home: french ? "Retour à l’accueil" : "Going home"
        case .openApp(let name): french ? "J’ouvre \(name)" : "Opening \(name)"
        case .wait: french ? "J’attends l’écran" : "Waiting for the screen"
        case .quick(let quick): Quick.caption(quick, french: french)
        case .answer: french ? "Terminé" : "Done"
        }
    }
}

/// Holo's mobile tools: the names and arguments it was trained on, less those iOS has no way to do.
public enum PhoneTools {
    public struct Invalid: Error, Equatable { public let message: String }

    public static func parse(_ call: HoloClient.ToolCall) throws -> Gesture {
        let gesture = try read(call)
        // A swipe across a whole row deletes or archives it at once. A short one shows the buttons, which are judged.
        // From the left edge it is the way back.
        guard case .swipe(let x, let y, let toX, let toY) = gesture, abs(toX - x) > 0.32, abs(toX - x) > abs(toY - y), x > 0.06 || toX < x else {
            return gesture
        }
        return .swipe(x: x, y: y, toX: x + (toX > x ? 0.32 : -0.32), toY: toY)
    }

    private static func read(_ call: HoloClient.ToolCall) throws -> Gesture {
        guard let a = try? JSONSerialization.jsonObject(with: Data((call.arguments.isEmpty ? "{}" : call.arguments).utf8)) as? [String: Any]
        else { throw Invalid(message: "\(call.name): the arguments are not valid JSON.") }
        func number(_ key: String) -> Double? { (a[key] as? NSNumber)?.doubleValue ?? (a[key] as? String).flatMap(Double.init) }
        func at(_ key: String) throws -> Double {
            guard let v = number(key), (0...1000).contains(v) else { throw Invalid(message: "\(call.name): \(key) must be in [0, 1000].") }
            return min(v / 1000, 0.999)
        }
        func text(_ key: String) throws -> String {
            guard let v = a[key] as? String, !v.isEmpty else { throw Invalid(message: "\(call.name) needs \(key).") }
            return v
        }
        if let quick = try Quick.parse(call.name, a) { return .quick(quick) }
        switch call.name {
        // Without its description, nobody can tell what a tap does: it is not made.
        case "mobile_click": return .tap(try text("element"), x: try at("x"), y: try at("y"))
        case "mobile_long_press":
            return .hold(try text("element"), x: try at("x"), y: try at("y"), seconds: min(max((number("duration") ?? 1000) / 1000, 0.3), 5))
        case "mobile_write":
            let replacing = (a["replace"] as? Bool) ?? false
            return .write(
                try text("element"), text: replacing && a["text"] as? String == "" ? "" : try text("text"), x: a["focused"] as? Bool == true ? -1 : try at("x"),
                y: a["focused"] as? Bool == true ? -1 : try at("y"), replacing: replacing)
        case "mobile_scroll":
            // Clear of the edges: the system takes the swipes that start there.
            let half = min(max(number("factor") ?? 0.6, 0.1), 0.7) / 2
            switch try text("direction") {
            case "down": return .swipe(x: 0.5, y: 0.5 + half, toX: 0.5, toY: 0.5 - half)
            case "up": return .swipe(x: 0.5, y: 0.5 - half, toX: 0.5, toY: 0.5 + half)
            case "right": return .swipe(x: 0.5 + half, y: 0.5, toX: 0.5 - half, toY: 0.5)
            case "left": return .swipe(x: 0.5 - half, y: 0.5, toX: 0.5 + half, toY: 0.5)
            default: throw Invalid(message: "mobile_scroll: direction is down, up, left or right.")
            }
        case "mobile_swipe": return .swipe(x: try at("x_touch"), y: try at("y_touch"), toX: try at("x_lift"), toY: try at("y_lift"))
        case "mobile_go_home": return .home
        case "mobile_open_app": return .openApp(try text("app_name"))
        case "mobile_wait": return .wait(min(max(number("seconds") ?? 1, 0.1), 10))
        case "answer": return .answer(try text("content"))
        default: throw Invalid(message: "Unknown tool \(call.name).")
        }
    }

    public static var schemas: [[String: Any]] {
        func field(_ type: String, _ about: String) -> [String: Any] { ["type": type, "description": about] }
        func tool(_ name: String, _ about: String, _ fields: [String: [String: Any]] = [:], optional: Set<String> = []) -> [String: Any] {
            let shape: [String: Any] = ["type": "object", "properties": fields, "required": fields.keys.filter { !optional.contains($0) }.sorted()]
            return ["type": "function", "function": ["name": name, "description": about, "parameters": shape] as [String: Any]]
        }
        let x = field("integer", "The x coordinate as integer in [0, 1000]"), y = field("integer", "The y coordinate as integer in [0, 1000]")
        return [
            tool(
                "mobile_click", "Click at (x, y) coordinates on a mobile device.",
                ["element": field("string", "Description of the target UI element to click on"), "x": x, "y": y]),
            tool(
                "mobile_long_press", "Long press at (x, y) coordinates on a mobile device.",
                [
                    "element": field("string", "Description of the target UI element to long press on"), "x": x, "y": y,
                    "duration": field("integer", "Duration of the long press in milliseconds"),
                ], optional: ["duration"]),
            tool(
                "mobile_write", "Tap at (x, y) coordinates to focus an input field, then type text into it.",
                [
                    "element": field("string", "Description of the target UI element to write on"), "text": field("string", "Content to write"), "x": x, "y": y,
                    "focused": field(
                        "boolean",
                        "True when this field is already being edited, with its caret or its text selected, as the name of a new folder: Hover types at once, without a tap that could close it."
                    ),
                    "replace": field(
                        "boolean",
                        "Always true for a title, a search or an address: what the field holds goes away first, even a default such as “New Reminder”. An empty text then empties it. False to add to a text. Never true for a note or a document."
                    ),
                ],
                optional: ["replace", "focused"]),
            tool(
                "mobile_scroll", "Scroll the page.",
                [
                    "direction": ["type": "string", "enum": ["down", "up", "left", "right"], "description": "The direction to scroll in"],
                    "factor": field("number", "Scroll factor as fraction of screen dimension."),
                ], optional: ["factor"]),
            tool("mobile_swipe", "Swipe action for mobile devices.", ["x_touch": x, "y_touch": y, "x_lift": x, "y_lift": y]),
            tool("mobile_go_home", "Go to home screen on a mobile device."),
            tool("mobile_open_app", "Open an installed app by its name as shown on the phone.", ["app_name": field("string", "The app's name")]),
            tool(
                "mobile_open_url", "Open a web page in Safari, at once.",
                ["url": field("string", "The full address, such as https://en.wikipedia.org/wiki/Lyon")]),
            tool(
                "mobile_find_place", "Search places in Google Maps, at once: shops, restaurants, addresses.",
                ["search": field("string", "What and where, with the city: \"bakery near the Eiffel Tower, Paris\"")]),
            tool(
                "mobile_directions", "Show a route in Google Maps, at once. Give the places by their full names, with the city.",
                [
                    "destination": field("string", "Where to"), "origin": field("string", "Where from. Leave it out for the user's position."),
                    "by": ["type": "string", "enum": ["transit", "driving", "walking", "bicycling"], "description": "How to travel"],
                ], optional: ["origin", "by"]),
            tool(
                "mobile_create_reminder", "Add a reminder, at once and without opening the app.",
                ["title": field("string", "What to remember"), "due": field("string", "When, in local time, as 2027-01-31T15:00. Only if the user gave one.")],
                optional: ["due"]),
            tool("mobile_delete_reminder", "Delete one reminder by its exact title. Hover asks the user first.", ["title": field("string", "The exact title")]),
            tool(
                "mobile_create_event", "Add an event to the calendar, at once and without opening the app.",
                [
                    "title": field("string", "The event's title"), "start": field("string", "Local time, as 2027-01-31T15:00"),
                    "end": field("string", "Local time. One hour later when left out."),
                ], optional: ["end"]),
            tool("mobile_set_timer", "Start a timer, at once.", ["seconds": field("integer", "Its length in seconds")]),
            tool("mobile_cancel_timer", "Stop the timer that Hover started."),
            tool(
                "mobile_set_alarm", "Set an alarm for the next time the clock shows this, at once.",
                ["hour": field("integer", "0 to 23"), "minute": field("integer", "0 to 59")]),
            tool("mobile_cancel_alarm", "Cancel an alarm that Hover set.", ["hour": field("integer", "0 to 23"), "minute": field("integer", "0 to 59")]),
            tool(
                "mobile_create_contact",
                "Add a new person to the contacts, at once and without opening the app. To change someone who is there, use the Contacts app.",
                [
                    "first_name": field("string", "First name"), "last_name": field("string", "Last name"),
                    "phone": field("string", "Phone number, as the user said it"), "email": field("string", "Email address"),
                ],
                optional: ["first_name", "last_name", "phone", "email"]),
            tool(
                "mobile_find_contact", "Read the phone numbers and emails of a person in the contacts, at once.", ["name": field("string", "The person's name")]
            ),
            tool(
                "mobile_show_calendar", "Show a day in the calendar and get its events, at once. Use it for any question about the user's day.",
                ["day": field("string", "The day, as 2027-01-31")]),
            tool("mobile_wait", "Wait for the screen to settle without acting.", ["seconds": field("number", "Seconds to wait, at most 10.")]),
            tool(
                "answer", "Reply to the user and end your turn: the result of the task, a question when a detail is missing, or what blocks you.",
                ["content": field("string", "The answer content")]),
        ]
    }
}

extension Gesture {
    /// Doing it again is normal: a long list, a slow page.
    var repeats: Bool {
        switch self {
        case .swipe, .wait: true
        default: false
        }
    }
}

extension Gesture {
    /// What it touches, in thousandths of the screen.
    var place: (x: Double, y: Double)? {
        switch self {
        case .tap(_, let x, let y), .hold(_, let x, let y, _), .write(_, _, let x, let y, _): x < 0 ? nil : (x * 1000, y * 1000)
        default: nil
        }
    }

    /// The height of what it touches, unless that is the keyboard itself.
    var target: Double? {
        switch self {
        case .tap(let what, _, let y), .hold(let what, _, let y, _): Keyboard.holds(what) ? nil : y
        case .write(_, _, let x, let y, _): x < 0 ? nil : y
        default: nil
        }
    }
}
