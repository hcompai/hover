import Foundation

/// What iOS lets an app do from code, without tapping through screens. Nothing here sends, buys or calls.
public enum Quick: Sendable, Hashable {
    /// `app`: the bundle identifier that opens it.
    case open(URL, app: String)
    case reminder(String, due: Date?)
    /// Asked first. The title must be the one of a single reminder.
    case deleteReminder(String)
    case event(String, start: Date, end: Date)
    /// The calendar on that day, with its events.
    case day(Date)
    case contact(first: String, last: String, phone: String?, email: String?)
    /// The numbers and addresses of the people whose name matches.
    case findContact(String)
    case timer(seconds: Int)
    case alarm(hour: Int, minute: Int)
    case cancelTimer
    case cancelAlarm(hour: Int, minute: Int)

    /// The same route on Google's site, for a phone without the app. Nil: not a route.
    public static func onTheWeb(_ url: URL) -> URL? {
        guard url.scheme == "comgooglemaps", let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        if let search = items.first(where: { $0.name == "q" })?.value {
            var parts = URLComponents(string: "https://www.google.com/maps/search/")!
            parts.queryItems = [.init(name: "api", value: "1"), .init(name: "query", value: search)]
            return parts.url
        }
        let names = ["daddr": "destination", "saddr": "origin", "directionsmode": "travelmode"]
        var parts = URLComponents(string: "https://www.google.com/maps/dir/")!
        parts.queryItems = [.init(name: "api", value: "1")] + items.compactMap { item in names[item.name].map { .init(name: $0, value: item.value) } }
        return parts.url
    }

    /// It changes what the screen shows.
    var shows: Bool {
        switch self {
        case .open, .day: true;
        default: false
        }
    }

    static func caption(_ quick: Quick, french: Bool) -> String {
        switch quick {
        case .open(let url, _):
            url.scheme == "comgooglemaps"
                ? (url.query()?.hasPrefix("q=") == true
                    ? (french ? "Je cherche dans Maps" : "Searching Maps") : french ? "Je cherche l’itinéraire" : "Finding the way")
                : (french ? "J’ouvre " : "Opening ") + (url.host() ?? "")
        case .reminder(let title, _): french ? "J’ajoute « \(title) »" : "Adding “\(title)”"
        case .deleteReminder(let title): french ? "Je supprime « \(title) »" : "Deleting “\(title)”"
        case .event(let title, _, _): french ? "J’ajoute « \(title) »" : "Adding “\(title)”"
        case .day: french ? "Je regarde l’agenda" : "Checking the calendar"
        case .contact(let first, let last, _, _): french ? "J’ajoute \(first) \(last)" : "Adding \(first) \(last)"
        case .findContact(let name): french ? "Je cherche \(name)" : "Looking up \(name)"
        case .timer: french ? "Je lance le minuteur" : "Starting the timer"
        case .alarm: french ? "Je règle l’alarme" : "Setting the alarm"
        case .cancelTimer: french ? "J’arrête le minuteur" : "Stopping the timer"
        case .cancelAlarm: french ? "J’annule l’alarme" : "Cancelling the alarm"
        }
    }

    /// Nil: not one of these tools.
    static func parse(_ name: String, _ a: [String: Any]) throws -> Quick? {
        func text(_ key: String) -> String? { (a[key] as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 } }
        func need(_ key: String) throws -> String { if let v = text(key) { return v }; throw PhoneTools.Invalid(message: "\(name) needs \(key).") }
        func number(_ key: String, _ range: ClosedRange<Int>) throws -> Int {
            guard let v = (a[key] as? NSNumber)?.intValue ?? text(key).flatMap(Int.init), range.contains(v) else {
                throw PhoneTools.Invalid(message: "\(name): \(key) must be in [\(range.lowerBound), \(range.upperBound)].")
            }
            return v
        }
        func date(_ key: String) throws -> Date? {
            guard let v = text(key) else { return nil }
            let reader = DateFormatter(); reader.locale = Locale(identifier: "en_US_POSIX"); reader.isLenient = false
            for format in ["yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd'T'HH:mm:ss"] { reader.dateFormat = format; if let d = reader.date(from: v) { return d } }
            throw PhoneTools.Invalid(message: "\(name): \(key) must look like 2027-01-31T15:00.")
        }
        switch name {
        case "mobile_open_url":
            let raw = try need("url")
            // Web pages only: no scheme that reaches into another app, and no room to carry much away.
            guard raw.count <= 300, let url = URL(string: raw.contains("://") ? raw : "https://" + raw), ["http", "https"].contains(url.scheme?.lowercased()),
                url.host()?.contains(".") == true, url.user() == nil
            else { throw PhoneTools.Invalid(message: "Only a short web address (http or https) can be opened.") }
            return .open(url, app: "com.apple.mobilesafari")
        case "mobile_find_place":
            var parts = URLComponents(); parts.scheme = "comgooglemaps"; parts.host = ""; parts.queryItems = [.init(name: "q", value: try need("search"))]
            guard let url = parts.url else { throw PhoneTools.Invalid(message: "mobile_find_place: this search cannot be written in an address.") }
            return .open(url, app: "com.google.Maps")
        case "mobile_directions":
            let ways: Set = ["transit", "driving", "walking", "bicycling"]
            var parts = URLComponents(); parts.scheme = "comgooglemaps"; parts.host = ""
            parts.queryItems =
                [.init(name: "daddr", value: try need("destination"))] + (text("origin").map { [.init(name: "saddr", value: $0)] } ?? [])
                + (text("by").flatMap { ways.contains($0) ? [.init(name: "directionsmode", value: $0)] : nil } ?? [])
            guard let url = parts.url else { throw PhoneTools.Invalid(message: "mobile_directions: these places cannot be written in an address.") }
            return .open(url, app: "com.google.Maps")
        case "mobile_create_reminder": return .reminder(try need("title"), due: try date("due"))
        case "mobile_delete_reminder": return .deleteReminder(try need("title"))
        case "mobile_create_event":
            guard let start = try date("start") else { throw PhoneTools.Invalid(message: "mobile_create_event needs start.") }
            let end = try date("end") ?? start.addingTimeInterval(3600)
            guard end > start else { throw PhoneTools.Invalid(message: "mobile_create_event: end must be after start.") }
            return .event(try need("title"), start: start, end: end)
        case "mobile_show_calendar":
            let raw = try need("day"), reader = DateFormatter(); reader.locale = Locale(identifier: "en_US_POSIX"); reader.dateFormat = "yyyy-MM-dd"
            guard let day = reader.date(from: String(raw.prefix(10))) else {
                throw PhoneTools.Invalid(message: "mobile_show_calendar: day must look like 2027-01-31.")
            }
            return .day(day)
        case "mobile_create_contact":
            let first = text("first_name") ?? "", last = text("last_name") ?? ""
            guard !(first + last).isEmpty else { throw PhoneTools.Invalid(message: "mobile_create_contact needs a name.") }
            return .contact(first: first, last: last, phone: text("phone"), email: text("email"))
        case "mobile_find_contact": return .findContact(try need("name"))
        case "mobile_set_timer": return .timer(seconds: try number("seconds", 1...86_400))
        case "mobile_set_alarm": return .alarm(hour: try number("hour", 0...23), minute: try number("minute", 0...59))
        case "mobile_cancel_timer": return .cancelTimer
        case "mobile_cancel_alarm": return .cancelAlarm(hour: try number("hour", 0...23), minute: try number("minute", 0...59))
        default: return nil
        }
    }
}
