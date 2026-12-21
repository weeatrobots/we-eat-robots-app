import Foundation
import Testing
@testable import WERCore

// A confirmed hard stop as a calendar event (backlog 154).

private let bangkok = TimeZone(identifier: "Asia/Bangkok")!
/// UTC; Bangkok is seven hours ahead, so a Day releases at 23:00 UTC.
private func at(_ s: String, day: String = "2026-10-03") -> Date { Clock.parse("\(day)T\(s).000Z")! }
private func secs(_ s: String, day: String = "2026-10-03") -> Double { at(s, day: day).timeIntervalSince1970 }
private let early = Clock.parse("2026-10-01T00:00:00Z")!

private func book(_ env: TestEnv, settings: [String: Any]? = nil) throws -> DayBook {
    if let settings { try JSONSerialization.data(withJSONObject: settings).write(to: env.paths.settings) }
    let b = try DayBook(store: env.store, paths: env.paths, now: early)
    b.timeZone = { bangkok }
    return b
}

private func typing(_ b: DayBook, _ a: String, _ e: String) throws {
    var t = at(a)
    while t <= at(e) {
        try b.recordSample(now: t, idleAny: 0, idleKey: 0, locked: false, displayAsleep: false)
        t = t.addingTimeInterval(30)
    }
}

struct HardStopEventPlan {
    private let span = Span(100, 200)
    private func record(_ id: String = "e1", calendar: String = "planning", gone: Bool = false) -> HardStopEvent.Record {
        .init(calendar: calendar, eventId: id, start: 100, end: 200, gone: gone)
    }

    @Test func aConfirmedHardStopIsWrittenOnceAndThenLeftAlone() {
        #expect(HardStopEvent.step(selected: "planning", want: .span(span), stored: nil, found: nil) == .create(calendar: "planning", span: span))
        #expect(HardStopEvent.step(selected: "planning", want: .span(span), stored: record(), found: .init(id: "e1", span: span)) == .nothing)
    }

    @Test func anEarlierStopMovesTheSameEvent() {
        let earlier = Span(80, 200)
        #expect(HardStopEvent.step(selected: "planning", want: .span(earlier), stored: record(), found: .init(id: "e1", span: span))
            == .move(id: "e1", span: earlier))
    }

    @Test func undoAndNoCalendarTakeTheEventOff() {
        #expect(HardStopEvent.step(selected: "planning", want: .none, stored: record(), found: .init(id: "e1", span: span)) == .delete(id: "e1"))
        #expect(HardStopEvent.step(selected: nil, want: .span(span), stored: record(), found: nil) == .delete(id: "e1"))
        #expect(HardStopEvent.step(selected: "planning", want: .none, stored: nil, found: nil) == .nothing)
        #expect(HardStopEvent.step(selected: nil, want: .none, stored: nil, found: nil) == .nothing)
    }

    @Test func whileUndoRunsNothingIsWritten() {
        #expect(HardStopEvent.step(selected: "planning", want: .hold, stored: nil, found: nil) == .nothing)
        #expect(HardStopEvent.step(selected: "planning", want: .hold, stored: record(), found: nil) == .nothing)
    }

    @Test func anEventDeletedByHandStaysDeletedThatDay() {
        #expect(HardStopEvent.step(selected: "planning", want: .span(span), stored: record(), found: nil) == .markGone)
        #expect(HardStopEvent.step(selected: "planning", want: .span(Span(80, 200)), stored: record(gone: true), found: nil) == .nothing)
    }

    @Test func aRestartFindsTheEventInsteadOfWritingASecond() {
        let f = HardStopEvent.Found(id: "e2", span: span)
        #expect(HardStopEvent.step(selected: "planning", want: .span(span), stored: nil, found: f) == .adopt(f))
        #expect(HardStopEvent.step(selected: "planning", want: .span(span), stored: record(), found: f) == .adopt(f))
    }

    @Test func anotherCalendarTakesTheEventOffTheFirst() {
        #expect(HardStopEvent.step(selected: "home", want: .span(span), stored: record(), found: .init(id: "e1", span: span)) == .delete(id: "e1"))
        #expect(HardStopEvent.step(selected: "home", want: .span(span), stored: nil, found: nil) == .create(calendar: "home", span: span))
    }
}

struct HardStopEventDay {
    /// The event runs from the hard stop to the next day's start, waits out Undo, and follows the stop earlier.
    @Test func theDayAsksForTheHardStopToTheDaysStart() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:05:00")
        let d = { try #require(try b.currentDay()) }
        #expect(try b.hardStopWant(d(), now: at("03:05:00")) == .none)                         // the usual soft stop
        _ = try b.setStop(mode: .hard, finish: "18:00", at: at("03:06:00"))
        #expect(try b.hardStopWant(d(), now: at("03:06:05")) == .hold)                          // Undo can still take it back
        #expect(try b.hardStopWant(d(), now: at("03:06:30")) == .span(Span(secs("11:00:00"), secs("23:00:00"))))
        _ = try b.setStop(mode: nil, finish: "17:00", at: at("03:08:00"))
        #expect(try b.hardStopWant(d(), now: at("03:08:30")) == .span(Span(secs("10:00:00"), secs("23:00:00"))))
        _ = try b.setStop(mode: nil, finish: "16:00", at: at("03:09:00"))
        _ = try b.undoStop(at: at("03:09:05"))
        #expect(try b.hardStopWant(d(), now: at("03:09:30")) == .span(Span(secs("10:00:00"), secs("23:00:00"))))
    }

    @Test func theRecordAndTheSettingKeep() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:01:00")
        let r = HardStopEvent.Record(calendar: "planning", eventId: "e1", start: 1, end: 2)
        try b.saveHardStopRecord(r, day: "2026-10-03")
        #expect(try b.hardStopRecord(day: "2026-10-03") == r && b.hardStopEventIds() == ["e1"])
        try b.saveHardStopRecord(nil, day: "2026-10-03")
        #expect(try b.hardStopRecord(day: "2026-10-03") == nil)
        try b.settingsSet(key: "calendar.hard_stop", value: "planning")
        #expect(try Settings.load(env.paths).hardStopCalendar == "planning")
        #expect(try b.settingsGet()["calendar.hard_stop"] as? String == "planning")
        try b.settingsSet(key: "calendar.hard_stop", value: "")
        #expect(try Settings.load(env.paths).hardStopCalendar == nil)
    }
}
