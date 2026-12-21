import EventKit
import Foundation
import WERCore

/// Writes the open Day's confirmed hard stop to the calendar picked in Settings
/// (backlog 154), as `HardStopEvent.step` decides each pass. It writes nothing until a
/// calendar is picked and never asks for calendar access. Only the event's title and
/// times are written: no attendees, alerts, or notes. A failure is logged, kept for
/// Settings to show, and tried again on the next pass, never in a loop.
final class HardStopWriter {
    private lazy var store = EKEventStore()
    private var lastPass: Date?
    private var lastState = ""

    /// Called each tick; returns a line to log when the writer's state changes.
    func tick(book: DayBook, now: Date) -> String? {
        if let last = lastPass, now.timeIntervalSince(last) < HardStopEvent.intervalS { return nil }
        lastPass = now
        let settings: Settings
        do { settings = try Settings.load(book.paths) } catch { return fail(book, "hard stop event: settings unreadable: \(error)") }
        guard let selected = settings.hardStopCalendar else {
            // No calendar picked: an event the app wrote today comes off.
            return run(book: book, now: now, selected: nil)
        }
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
            return fail(book, "Calendar access is off, so hard stops are not written.")
        }
        guard store.calendar(withIdentifier: selected) != nil else {
            return fail(book, "The calendar picked for hard stops is not found.")
        }
        return run(book: book, now: now, selected: selected)
    }

    private func run(book: DayBook, now: Date, selected: String?) -> String? {
        do {
            guard let d = try book.currentDay() else { return report("hard stop event: no open Day") }
            let stored = try book.hardStopRecord(day: d.id)
            if selected == nil && stored.map({ !$0.gone }) != true { try book.setHardStopProblem(nil); return report("hard stop event: off") }
            let want = try book.hardStopWant(d, now: now)
            if selected != nil || stored.map({ !$0.gone }) == true,
               EKEventStore.authorizationStatus(for: .event) != .fullAccess {
                return fail(book, "Calendar access is off, so hard stops are not written.")
            }
            let found = find(stored: stored, calendar: stored?.calendar ?? selected, day: d)
            let action = HardStopEvent.step(selected: selected, want: want, stored: stored, found: found)
            switch action {
            case .nothing:
                break
            case .create(let calendarId, let span):
                guard let calendar = store.calendar(withIdentifier: calendarId) else {
                    return fail(book, "The calendar picked for hard stops is not found.")
                }
                let e = EKEvent(eventStore: store)
                e.calendar = calendar
                e.title = HardStopEvent.title
                e.startDate = Date(timeIntervalSince1970: span.start)
                e.endDate = Date(timeIntervalSince1970: span.end)
                e.availability = .busy
                try store.save(e, span: .thisEvent, commit: true)
                guard let id = e.eventIdentifier else { return fail(book, "The calendar gave the hard stop event no identifier.") }
                try book.saveHardStopRecord(.init(calendar: calendarId, eventId: id, start: span.start, end: span.end), day: d.id)
            case .move(let id, let span):
                guard let e = store.event(withIdentifier: id) else { break }
                e.startDate = Date(timeIntervalSince1970: span.start)
                e.endDate = Date(timeIntervalSince1970: span.end)
                try store.save(e, span: .thisEvent, commit: true)
                if var r = stored { r.start = span.start; r.end = span.end; try book.saveHardStopRecord(r, day: d.id) }
            case .delete(let id):
                if let e = store.event(withIdentifier: id) { try store.remove(e, span: .thisEvent, commit: true) }
                try book.saveHardStopRecord(nil, day: d.id)
            case .markGone:
                if var r = stored { r.gone = true; try book.saveHardStopRecord(r, day: d.id) }
            case .adopt(let f):
                try book.saveHardStopRecord(.init(calendar: stored?.calendar ?? selected ?? "", eventId: f.id,
                                                  start: f.span.start, end: f.span.end), day: d.id)
            }
            try book.setHardStopProblem(nil)
            return report("hard stop event: \(describe(action))")
        } catch {
            return fail(book, "The hard stop event could not be written: \(error.localizedDescription)")
        }
    }

    /// The app's event: by its stored identifier, else by its title on the calendar within the Day.
    private func find(stored: HardStopEvent.Record?, calendar calendarId: String?, day d: DayBook.DayRow) -> HardStopEvent.Found? {
        func found(_ e: EKEvent) -> HardStopEvent.Found? {
            guard let id = e.eventIdentifier, let s = e.startDate, let t = e.endDate else { return nil }
            return .init(id: id, span: Span(s.timeIntervalSince1970, t.timeIntervalSince1970))
        }
        if let s = stored, !s.gone, let e = store.event(withIdentifier: s.eventId), e.calendar?.calendarIdentifier == s.calendar {
            return found(e)
        }
        guard let calendarId, let calendar = store.calendar(withIdentifier: calendarId) else { return nil }
        let predicate = store.predicateForEvents(withStart: d.openedAt, end: d.releaseAt.addingTimeInterval(86_400), calendars: [calendar])
        return store.events(matching: predicate).first { $0.title == HardStopEvent.title }.flatMap(found)
    }

    private func describe(_ a: HardStopEvent.Action) -> String {
        switch a {
        case .nothing: return "in step"
        case .create(_, let s): return "written from \(Clock.iso(Date(timeIntervalSince1970: s.start)))"
        case .move(_, let s): return "moved to \(Clock.iso(Date(timeIntervalSince1970: s.start)))"
        case .delete: return "removed"
        case .markGone: return "deleted on the calendar; not written again today"
        case .adopt: return "found on the calendar"
        }
    }

    private func fail(_ book: DayBook, _ problem: String) -> String? {
        try? book.setHardStopProblem(problem)
        return report("hard stop event: \(problem)")
    }

    private func report(_ state: String) -> String? {
        guard state != lastState else { return nil }
        lastState = state
        return state
    }
}
