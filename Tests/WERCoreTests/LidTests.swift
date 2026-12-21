import Foundation
import Testing
@testable import WERCore

// Backlog 073: a lid close, sleep, or screen lock ends the running interval as a
// departure once it has lasted 30 seconds.

private let bangkok = TimeZone(identifier: "Asia/Bangkok")!
private func at(_ s: String) -> Date { Clock.parse("2026-10-03T\(s).000Z")! }
private func secs(_ s: String) -> Double { at(s).timeIntervalSince1970 }
private let early = Clock.parse("2026-10-01T00:00:00Z")!

private func book(_ env: TestEnv) throws -> DayBook {
    let b = try DayBook(store: env.store, paths: env.paths, now: early)
    b.timeZone = { bangkok }
    b.newDayUnit = .tasks
    return b
}

/// Input every 30 seconds from `a` to `e` (inclusive).
private func typing(_ b: DayBook, _ a: String, _ e: String) throws {
    var t = at(a)
    while t <= at(e) {
        try b.recordSample(now: t, idleAny: 0, idleKey: 0, locked: false, displayAsleep: false)
        t = t.addingTimeInterval(30)
    }
}

/// Samples every two seconds from `a` to `e` with no input since `since`, the screen
/// locked or not, and the collector's step after each.
private func still(_ b: DayBook, _ a: String, _ e: String, since: String, locked: Bool) throws {
    var t = at(a)
    while t <= at(e) {
        let idle = t.timeIntervalSince(at(since))
        try b.recordSample(now: t, idleAny: idle, idleKey: idle, locked: locked, displayAsleep: false)
        try b.tickFlow(now: t)
        t = t.addingTimeInterval(2)
    }
}

private func flow(_ b: DayBook, _ t: String) throws -> Flow { try #require(try b.strip(now: at(t)).flow) }

struct LidRule {
    @Test func aStretchShorterThanTheGraceEndsNothing() {
        let screen = SpanSet([Span(0, 100), Span(125, 200)])
        #expect(Rhythm.lidDeparture(start: 0, now: 200, blocks: [Span(100, 125)], screen: screen, presentS: 120) == nil)
    }

    @Test func aStretchOfThirtySecondsEndsTheIntervalWhereItBegan() {
        let screen = SpanSet([Span(0, 100)])
        #expect(Rhythm.lidDeparture(start: 0, now: 129, blocks: [Span(100, 129)], screen: screen, presentS: 120) == nil)
        #expect(Rhythm.lidDeparture(start: 0, now: 130, blocks: [Span(100, 130)], screen: screen, presentS: 120) == 100)
    }

    /// A lock, the sleep, and the lock screen after the wake are one closing.
    @Test func thePiecesOfOneClosingJoin() {
        let screen = SpanSet([Span(0, 100)])
        let pieces = [Span(100, 112), Span(113, 120), Span(122, 135)]
        #expect(Rhythm.lidDeparture(start: 0, now: 135, blocks: pieces, screen: screen, presentS: 120) == 100)
        #expect(Rhythm.lidDeparture(start: 0, now: 135, blocks: [Span(100, 112), Span(120, 135)], screen: screen, presentS: 120) == nil)
    }

    /// A lock macOS makes after idle time comes after a presence gap: the interval ends
    /// at the last presence.
    @Test func aLockAfterAGapEndsTheIntervalAtTheLastPresence() {
        let screen = SpanSet([Span(0, 100)])
        #expect(Rhythm.lidDeparture(start: 0, now: 400, blocks: [Span(300, 400)], screen: screen, presentS: 120) == 100)
        // Under the gap, the stretch's start is the instant.
        #expect(Rhythm.lidDeparture(start: 0, now: 400, blocks: [Span(190, 400)], screen: screen, presentS: 120) == 190)
    }

    @Test func aStretchBeforeTheIntervalCountsOnlyFromItsStart() {
        #expect(Rhythm.lidDeparture(start: 50, now: 60, blocks: [Span(0, 60)], screen: SpanSet(), presentS: 120) == nil)
        #expect(Rhythm.lidDeparture(start: 50, now: 80, blocks: [Span(0, 80)], screen: SpanSet(), presentS: 120) == 50)
    }
}

struct LidBook {
    @Test func aLockOfHalfAMinuteEndsTheIntervalAtTheLockWithNoQuestion() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:10:00")
        try b.startInterval(mode: .sprint, minutes: 25, at: at("03:05:00"))
        try still(b, "03:10:02", "03:10:28", since: "03:10:00", locked: true)
        #expect(try flow(b, "03:10:28").moment == .running)
        try still(b, "03:10:30", "03:10:34", since: "03:10:00", locked: true)
        let d = try #require(try b.currentDay())
        let iv = try #require(try b.intervals(day: d.id).last)
        // The lock began between the samples at 03:10:00 and 03:10:02; the sampler dates it at the first.
        #expect(iv.endedBy == "departure" && iv.end == secs("03:10:00"))
        // Back after five minutes: no presence question, and a Sprint takes no break.
        try still(b, "03:10:36", "03:15:00", since: "03:10:00", locked: true)
        try typing(b, "03:15:02", "03:16:02")
        let f = try flow(b, "03:16:03")
        #expect(f.presence == nil && f.moment != .presence && f.breakNow == nil && f.interval == nil)
    }

    @Test func aReturnWithinTheGraceCarriesOn() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:10:00")
        try b.startInterval(mode: .sprint, minutes: 25, at: at("03:05:00"))
        try still(b, "03:10:02", "03:10:22", since: "03:10:00", locked: true)
        try still(b, "03:10:24", "03:10:26", since: "03:10:24", locked: false)
        try typing(b, "03:10:30", "03:12:00")
        try b.tickFlow(now: at("03:12:00"))
        let f = try flow(b, "03:12:01")
        #expect(f.moment == .running && f.presence == nil)
        let d = try #require(try b.currentDay())
        #expect(try b.intervals(day: d.id).last?.end == nil)
    }

    /// A closed lid: the system sleeps and wakes. The Timebox ends where the sleep
    /// began, and its committed break covers what the sleep did not repay.
    @Test func aClosedLidEndsATimeboxIntoItsCommittedBreak() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "04:00:00")
        try b.startInterval(mode: .timebox, minutes: 90, at: at("03:10:00"))
        try b.recordSleep(at: at("04:00:05"))
        try b.recordWake(at: at("04:05:05"))
        #expect(env.count("SELECT count(*) FROM presence_span WHERE kind = 'sleep' AND end_at > start_at") == 1)
        try still(b, "04:05:06", "04:05:10", since: "04:00:00", locked: true)
        let d = try #require(try b.currentDay())
        let iv = try #require(try b.intervals(day: d.id).last)
        #expect(iv.endedBy == "departure" && iv.end == secs("04:00:05"))
        let f = try flow(b, "04:05:11")
        // An hour at the screen owed 720 s; the 306 s from the last input to the first tick after the wake repaid 306.
        #expect(f.moment == .committedBreak && abs((f.breakNow?.dueAtStartS ?? 0) - 414) < 0.5)
    }

    /// The first tick after the wake can come before the wake's notification: the pause
    /// in the ticks ends the sleep.
    @Test func aTickBeforeTheWakesNotificationEndsTheSleep() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:10:00")
        try b.startInterval(mode: .sprint, minutes: 25, at: at("03:05:00"))
        try b.recordSample(now: at("03:10:01"), idleAny: 1, idleKey: 1, locked: false, displayAsleep: false)
        try b.recordSleep(at: at("03:10:02"))
        try b.recordSample(now: at("03:20:00"), idleAny: 600, idleKey: 600, locked: true, displayAsleep: false)
        try b.tickFlow(now: at("03:20:00"))
        let d = try #require(try b.currentDay())
        #expect(try b.intervals(day: d.id).last?.end == secs("03:10:02"))
        try b.recordWake(at: at("03:20:01"))
        #expect(env.count("SELECT count(*) FROM presence_span WHERE kind = 'sleep' AND end_at = '\(Clock.iso(at("03:20:00")))'") == 1)
    }

    /// An announced sleep the ticks run on through never came.
    @Test func aSleepThatNeverCameEndsNothing() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:10:00")
        try b.startInterval(mode: .sprint, minutes: 25, at: at("03:05:00"))
        try b.recordSleep(at: at("03:10:05"))
        var t = at("03:10:06")
        while t <= at("03:12:06") {
            try b.recordSample(now: t, idleAny: 0, idleKey: 0, locked: false, displayAsleep: false)
            t = t.addingTimeInterval(1)
        }
        try b.tickFlow(now: at("03:12:06"))
        let d = try #require(try b.currentDay())
        #expect(try b.intervals(day: d.id).last?.end == nil)
        #expect(env.count("SELECT count(*) FROM presence_span WHERE kind = 'sleep' AND end_at > start_at") == 0)
    }

    /// The lock macOS makes after idle time: the interval ends at the last input.
    @Test func anIdleLockEndsTheIntervalAtTheLastInput() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:10:00")
        try b.startInterval(mode: .sprint, minutes: 25, at: at("03:05:00"))
        try still(b, "03:10:02", "03:13:00", since: "03:10:00", locked: false)
        try still(b, "03:13:02", "03:13:40", since: "03:10:00", locked: true)
        let d = try #require(try b.currentDay())
        let iv = try #require(try b.intervals(day: d.id).last)
        #expect(iv.endedBy == "departure" && iv.end == secs("03:10:00"))
    }
}
