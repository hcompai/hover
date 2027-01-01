import AlarmKit
import Contacts
import DiveKit
import EventKit
import SwiftUI

/// Reminders, calendar, alarms and timers, through iOS itself: they are saved while the user goes on with what they were doing.
@MainActor enum Shortcut {
    struct Failure: LocalizedError, CustomStringConvertible { let description: String; var errorDescription: String? { description } }
    private static let store = EKEventStore()

    static var alarms: String { "\(AlarmManager.shared.authorizationState)" }

    /// Asked once, with the app in front.
    static func askAccess() async {
        if EKEventStore.authorizationStatus(for: .event) == .notDetermined { _ = try? await store.requestFullAccessToEvents() }
        if EKEventStore.authorizationStatus(for: .reminder) == .notDetermined { _ = try? await store.requestFullAccessToReminders() }
        if CNContactStore.authorizationStatus(for: .contacts) == .notDetermined { _ = try? await CNContactStore().requestAccess(for: .contacts) }
        if AlarmManager.shared.authorizationState == .notDetermined {
            do { _ = try await AlarmManager.shared.requestAuthorization() } catch { Journal.note("alarms: \(error)") }
        }
    }

    /// Calendar opens on a day, at its middle.
    static func page(_ quick: Quick) -> URL? {
        guard case .day(let day) = quick else { return nil }
        return URL(string: "calshow:\(Int(Calendar.current.startOfDay(for: day).timeIntervalSinceReferenceDate) + 43_200)")
    }

    static func run(_ quick: Quick) async throws -> String {
        switch quick {
        case .open: throw Failure(description: "not here")
        case .reminder(let title, let due):
            try allowed(.reminder)
            guard let list = store.defaultCalendarForNewReminders() else { throw Failure(description: "there is no list of reminders") }
            let reminder = EKReminder(eventStore: store)
            reminder.title = title; reminder.calendar = list
            if let due {
                reminder.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: due)
                reminder.addAlarm(EKAlarm(absoluteDate: due))
            }
            try store.save(reminder, commit: true)
            return "Reminder “\(title)” saved" + (due.map { " for \($0.formatted(date: .complete, time: .shortened))" } ?? "") + "."
        case .deleteReminder(let title):
            try allowed(.reminder)
            let titles = try await open()
            let same = titles.filter { $0.title.compare(title, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
            guard same.count == 1, let reminder = store.calendarItem(withIdentifier: same[0].id) as? EKReminder else {
                throw Failure(
                    description: same.isEmpty
                        ? "no reminder has this title. There are: \(titles.prefix(20).map(\.title).joined(separator: "; "))"
                        : "\(same.count) reminders have this title: use the app on the screen")
            }
            try store.remove(reminder, commit: true)
            return "Reminder “\(same[0].title)” deleted."
        case .event(let title, let start, let end):
            try allowed(.event)
            guard let calendar = store.defaultCalendarForNewEvents else { throw Failure(description: "there is no calendar to write in") }
            let event = EKEvent(eventStore: store)
            event.title = title; event.startDate = start; event.endDate = end; event.calendar = calendar
            try store.save(event, span: .thisEvent, commit: true)
            return "Event “\(title)” saved for \(start.formatted(date: .complete, time: .shortened))."
        case .day(let day):
            try allowed(.event)
            let start = Calendar.current.startOfDay(for: day), end = Calendar.current.date(byAdding: .day, value: 1, to: start)!
            let events = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil)).sorted { $0.startDate < $1.startDate }
            let lines = events.prefix(30).map {
                ($0.isAllDay
                    ? "all day" : "\($0.startDate.formatted(date: .omitted, time: .shortened)) to \($0.endDate.formatted(date: .omitted, time: .shortened))")
                    + ": \($0.title ?? "")"
            }
            return "\(start.formatted(date: .complete, time: .omitted)): "
                + (lines.isEmpty ? "no events." : "\(events.count) event(s).\n" + lines.joined(separator: "\n"))
        case .timer(let seconds):
            let pause = AlarmButton(text: "Pause", textColor: .white, systemImageName: "pause.fill"),
                resume = AlarmButton(text: "Resume", textColor: .white, systemImageName: "play.fill")
            try await schedule(
                .timer(
                    duration: TimeInterval(seconds),
                    attributes: look("Timer", countdown: .init(title: "Timer", pauseButton: pause), paused: .init(title: "Paused", resumeButton: resume))))
            return "Timer started for \(Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide)))."
        case .alarm(let hour, let minute):
            try await schedule(.alarm(schedule: .relative(.init(time: .init(hour: hour, minute: minute))), attributes: look("Alarm")))
            return "Alarm set for \(clock(hour, minute))."
        case .contact(let first, let last, let phone, let email):
            guard CNContactStore.authorizationStatus(for: .contacts) == .authorized else {
                throw Failure(description: "Hover has no access to all contacts: use the Contacts app on the screen")
            }
            let name = "\(first) \(last)".trimmingCharacters(in: .whitespaces)
            // Never a second card for the same person.
            if let same = try people(name).first(where: {
                "\($0.givenName) \($0.familyName)".trimmingCharacters(in: .whitespaces).localizedCaseInsensitiveCompare(name) == .orderedSame
            }) {
                throw Failure(
                    description:
                        "\(describe(same)) is in the contacts already. Nothing was added: tell the user, or change the card in the Contacts app if they asked for that"
                )
            }
            let card = CNMutableContact(); card.givenName = first; card.familyName = last
            if let phone { card.phoneNumbers = [.init(label: CNLabelPhoneNumberMobile, value: .init(stringValue: phone))] }
            if let email { card.emailAddresses = [.init(label: CNLabelHome, value: email as NSString)] }
            let save = CNSaveRequest(); save.add(card, toContainerWithIdentifier: nil)
            try CNContactStore().execute(save)
            return "Contact saved: \(describe(card))."
        case .findContact(let name):
            guard CNContactStore.authorizationStatus(for: .contacts) == .authorized else {
                throw Failure(description: "Hover has no access to all contacts: use the Contacts app on the screen")
            }
            let found = try people(name)
            return found.isEmpty ? "Nobody in the contacts matches “\(name)”." : found.prefix(5).map(describe).joined(separator: "\n")
        case .cancelTimer:
            let timers = try AlarmManager.shared.alarms.filter { $0.countdownDuration != nil }
            guard !timers.isEmpty else { throw Failure(description: "Hover has no timer running. One started in the Clock app is stopped there") }
            for timer in timers { try AlarmManager.shared.cancel(id: timer.id) }
            return "Timer stopped."
        case .cancelAlarm(let hour, let minute):
            let time = Alarm.Schedule.Relative.Time(hour: hour, minute: minute)
            let alarms = try AlarmManager.shared.alarms.filter { if case .relative(let r)? = $0.schedule { r.time == time } else { false } }
            guard !alarms.isEmpty else {
                throw Failure(description: "Hover set no alarm for \(clock(hour, minute)). One set in the Clock app is changed there")
            }
            for alarm in alarms { try AlarmManager.shared.cancel(id: alarm.id) }
            return "Alarm of \(clock(hour, minute)) cancelled."
        }
    }

    private static func people(_ name: String) throws -> [CNContact] {
        let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactPhoneNumbersKey, CNContactEmailAddressesKey] as [any CNKeyDescriptor]
        return try CNContactStore().unifiedContacts(matching: CNContact.predicateForContacts(matchingName: name), keysToFetch: keys)
    }

    private static func describe(_ c: CNContact) -> String {
        ([[c.givenName, c.familyName].filter { !$0.isEmpty }.joined(separator: " ")] + c.phoneNumbers.map(\.value.stringValue)
            + c.emailAddresses.map { $0.value as String }).joined(separator: ", ")
    }

    private static func clock(_ hour: Int, _ minute: Int) -> String { String(format: "%02d:%02d", hour, minute) }

    private static func allowed(_ kind: EKEntityType) throws {
        guard EKEventStore.authorizationStatus(for: kind) == .fullAccess else {
            throw Failure(description: "Hover has no access to \(kind == .event ? "the calendar" : "reminders"): use the app on the screen")
        }
    }

    private static func open() async throws -> [(id: String, title: String)] {
        let store = store, wanted = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        return await withCheckedContinuation { done in
            store.fetchReminders(matching: wanted) { found in done.resume(returning: (found ?? []).map { ($0.calendarItemIdentifier, $0.title ?? "") }) }
        }
    }

    private static func look(_ title: LocalizedStringResource, countdown: AlarmPresentation.Countdown? = nil, paused: AlarmPresentation.Paused? = nil)
        -> AlarmAttributes<HoverAlarm>
    {
        .init(
            presentation: .init(alert: .init(title: title), countdown: countdown, paused: paused), metadata: HoverAlarm(),
            tintColor: Color(red: 0.55, green: 0.30, blue: 0.96))
    }

    private static func schedule(_ alarm: AlarmManager.AlarmConfiguration<HoverAlarm>) async throws {
        guard AlarmManager.shared.authorizationState == .authorized else {
            throw Failure(description: "Hover may not set alarms: use the Clock app on the screen")
        }
        _ = try await AlarmManager.shared.schedule(id: UUID(), configuration: alarm)
    }
}
