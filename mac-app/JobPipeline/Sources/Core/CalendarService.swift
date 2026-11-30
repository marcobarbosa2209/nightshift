import Foundation
import EventKit

enum CalendarError: LocalizedError {
    case denied
    var errorDescription: String? { "Calendar access is off. Allow Job Pipeline in System Settings, Privacy & Security, Calendars." }
}

enum CalendarService {
    static func add(title: String, start: Date, notes: String?, url: URL?) async throws {
        let store = EKEventStore()
        let granted = try await store.requestFullAccessToEvents()
        guard granted else { throw CalendarError.denied }
        let ev = EKEvent(eventStore: store)
        ev.title = title
        ev.startDate = start
        ev.endDate = start.addingTimeInterval(3600)
        ev.notes = notes
        ev.url = url
        ev.calendar = store.defaultCalendarForNewEvents
        ev.addAlarm(EKAlarm(relativeOffset: -900))
        try store.save(ev, span: .thisEvent)
    }
}
