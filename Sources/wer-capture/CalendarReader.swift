import EventKit
import Foundation
import WERCore

/// Calendar meetings for the open Day, from EventKit. Dormant by default: it reads only
/// when settings enable it (`"calendar": {"enabled": true}`) and the Calendars
/// permission has already been granted. It never asks for the permission; granting it
/// is Tim's call. From each event it keeps the id, title and times, and whether it has
/// attendees or a conference link; attendee lists, notes and locations are read for
/// that test and never stored. What it decides each tick is `CalendarPlan`; every
/// failure is logged, and a configured calendar that is not found stops the read.
final class CalendarReader {
    private lazy var store = EKEventStore()
    private var lastState = ""
    private var lastRead: Date?

    /// Called each tick; returns a line to log when the reader's state changes.
    func tick(book: DayBook, now: Date) -> String? {
        let settings: Settings
        do { settings = try Settings.load(book.paths) } catch { return report("calendar: settings unreadable: \(error)") }
        let status = EKEventStore.authorizationStatus(for: .event)
        let authorized = settings.calendarEnabled && status == .fullAccess
        // EventKit's calendars are listed only once enabled and authorized.
        let available = authorized ? store.calendars(for: .event).map(\.calendarIdentifier) : []
        let step = CalendarPlan.step(enabled: settings.calendarEnabled, authorized: status == .fullAccess,
                                     authorization: "status \(status.rawValue)", lastRead: lastRead, now: now,
                                     day: Result { try book.currentDay() }, configured: settings.calendars,
                                     available: available)
        switch step {
        case .wait: return nil
        case .report(let line): return report(line)
        case .read(let dayId, let ids):
            lastRead = now
            let day: DayBook.DayRow
            do {
                guard let d = try book.day(id: dayId) else { return report("calendar: Day \(dayId) not found") }
                day = d
            } catch {
                return report("calendar: cannot read Day \(dayId): \(error)")
            }
            let calendars = store.calendars(for: .event).filter { ids.contains($0.calendarIdentifier) }
            let predicate = store.predicateForEvents(withStart: day.openedAt.addingTimeInterval(-86_400), end: day.releaseAt,
                                                     calendars: calendars)
            // The app's own hard stop events are not meetings (backlog 154).
            let own = (try? book.hardStopEventIds()) ?? []
            let events = store.events(matching: predicate).compactMap { e -> CalendarEvent? in
                guard e.title != HardStopEvent.title, !own.contains(e.eventIdentifier ?? ""), !e.isAllDay, let id = e.eventIdentifier, let start = e.startDate, let end = e.endDate else { return nil }
                return CalendarEvent(id: "\(id)@\(Int(start.timeIntervalSince1970))", title: e.title ?? "Meeting",
                                     start: start.timeIntervalSince1970, end: end.timeIntervalSince1970,
                                     hasAttendees: !(e.attendees ?? []).isEmpty,
                                     hasConferenceLink: CalendarEvent.hasConferenceLink([e.url?.absoluteString, e.location, e.notes]))
            }
            do { try book.ingestEvents(events, source: "eventkit", now: now) } catch { return report("calendar: \(error)") }
            return report("calendar: reading \(calendars.count) calendar(s)")
        }
    }

    private func report(_ state: String) -> String? {
        guard state != lastState else { return nil }
        lastState = state
        return state
    }
}
