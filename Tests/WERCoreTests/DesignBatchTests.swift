import Foundation
import Testing
@testable import WERCore

// The engine side of the design batch (docs/plans/2026-11-21-design-batch-proposal.md):
// Undo after shortening a Timebox, and the payload's new optional fields.

private let bangkok = TimeZone(identifier: "Asia/Bangkok")!
/// UTC; Bangkok is seven hours ahead, so a Day releases at 23:00 UTC.
private func at(_ s: String, day: String = "2026-10-03") -> Date { Clock.parse("\(day)T\(s).000Z")! }
private func secs(_ s: String, day: String = "2026-10-03") -> Double { at(s, day: day).timeIntervalSince1970 }
private let early = Clock.parse("2026-10-01T00:00:00Z")!

private func book(_ env: TestEnv, unit: DayPolicy.Unit = .tasks) throws -> DayBook {
    let b = try DayBook(store: env.store, paths: env.paths, now: early)
    b.timeZone = { bangkok }
    b.newDayUnit = unit
    return b
}

/// Input every 30 seconds from `a` to `e` (inclusive), as the sampler records it.
private func typing(_ b: DayBook, _ a: String, _ e: String, day: String = "2026-10-03") throws {
    var t = at(a, day: day)
    while t <= at(e, day: day) {
        try b.recordSample(now: t, idleAny: 0, idleKey: 0, locked: false, displayAsleep: false)
        t = t.addingTimeInterval(30)
    }
}

private func flow(_ b: DayBook, _ t: String, day: String = "2026-10-03") throws -> Flow {
    try #require(try b.strip(now: at(t, day: day)).flow)
}

/// Choice 19: a shortening can be taken back once, to the length the Timebox had.
struct UndoAfterShortening {
    @Test func aShortenedTimeboxGetsItsEarlierEndBack() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:30:00")
        try b.startInterval(mode: .timebox, minutes: 25, at: at("03:00:00"))
        #expect(try flow(b, "03:05:00").interval?.shortenedFromS == nil)
        try b.endSooner(minutes: 10, at: at("03:05:00"))
        var f = try flow(b, "03:05:30")
        #expect(f.interval?.plannedS == 900 && f.interval?.shortenedFromS == 1500)
        let iv = try b.restoreEnd(at: at("03:06:00"))
        #expect(iv.mode == .timebox && iv.plannedS == 1500)
        f = try flow(b, "03:06:30")
        #expect(f.interval?.plannedS == 1500 && f.interval?.shortenedFromS == nil)
        // Taken back once: there is nothing more to restore.
        #expect(throws: DayBook.BookError.self) { try b.restoreEnd(at: at("03:07:00")) }
    }

    @Test func undoGoesBackOneShorteningAndNeverPastIt() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:30:00")
        try b.startInterval(mode: .timebox, minutes: 50, at: at("03:00:00"))
        try b.endSooner(minutes: 30, at: at("03:05:00"))      // 35 min
        try b.endSooner(minutes: 15, at: at("03:10:00"))      // 25 min
        #expect(try flow(b, "03:10:30").interval?.shortenedFromS == 2100)
        #expect(try b.restoreEnd(at: at("03:11:00")).plannedS == 2100)
        // `interval sooner` still refuses any later end.
        #expect(throws: DayBook.BookError.self) { try b.endSooner(minutes: 45, at: at("03:11:30")) }
    }

    @Test func nothingToTakeBackOnASprintAtTheLimitOrWithNoInterval() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:40:00")
        #expect(throws: DayBook.BookError.self) { try b.restoreEnd(at: at("03:00:30")) }
        // A Sprint made a Timebox has no earlier end.
        try b.startInterval(mode: .sprint, minutes: 25, at: at("03:01:00"))
        try b.makeTimebox(minutes: 10, at: at("03:05:00"))
        #expect(try flow(b, "03:05:30").interval?.shortenedFromS == nil)
        #expect(throws: DayBook.BookError.self) { try b.restoreEnd(at: at("03:06:00")) }
        // A shortened Timebox at its limit keeps its end.
        try b.endSooner(minutes: 2, at: at("03:07:00"))
        #expect(try flow(b, "03:07:30").interval?.shortenedFromS == 840)
        try b.tickFlow(now: at("03:09:00"))
        let f = try flow(b, "03:09:05")
        #expect(f.moment == .grace && f.interval?.shortenedFromS == nil)
        #expect(throws: DayBook.BookError.self) { try b.restoreEnd(at: at("03:09:10")) }
    }
}

/// Every field the design batch adds to the payload is optional: a payload from a
/// collector that predates them still decodes, with those fields nil.
struct PayloadCompatibility {
    /// The JSON keys the design batch added, wherever they stand in the payload.
    static let added: Set<String> = ["shortened_from_s", "tags", "on_focus_s", "off_focus_s", "outside", "phone"]

    static func strip(_ value: Any) -> Any {
        if let d = value as? [String: Any] { return d.filter { !added.contains($0.key) }.mapValues(strip) }
        if let a = value as? [Any] { return a.map(strip) }
        return value
    }

    @Test func anOlderPayloadDecodesWithTheNewFieldsNil() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:30:00")
        try b.startInterval(mode: .timebox, minutes: 25, at: at("03:00:00"))
        try b.endSooner(minutes: 10, at: at("03:05:00"))
        var new = try flow(b, "03:05:30")
        #expect(new.interval?.shortenedFromS == 1500)
        // The fields this moment does not carry are set by hand, so each added key is in the payload.
        new.interval?.tags = [Celebration.unbroken]
        new.today.onFocusS = 240
        new.today.offFocusS = 30
        var yesterday = Flow.Yesterday(dayLine: [], intervals: 1, intervalS: 600, screenS: 900, restS: 0, dayStart: 0, finishedAt: 900)
        yesterday.tags = [Celebration.onTime]
        new.yesterday = yesterday
        new.outside = .init(line: "L1", name: "Desk", app: nil, since: 100, seconds: 240)
        new.phone = [.init(line: "L1", start: 100, end: 400, prompts: 2, offHours: 1)]
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(new))
        let text = String(data: try JSONSerialization.data(withJSONObject: json), encoding: .utf8) ?? ""
        #expect(Self.added.allSatisfy { text.contains("\"\($0)\"") })
        let old = try JSONDecoder().decode(Flow.self, from: JSONSerialization.data(withJSONObject: Self.strip(json)))
        #expect(old.interval?.shortenedFromS == nil && old.interval?.tags == nil)
        #expect(old.today.onFocusS == nil && old.today.offFocusS == nil)
        #expect(old.yesterday != nil && old.yesterday?.tags == nil)
        #expect(old.outside == nil && old.phone == nil)
        #expect(old.interval?.plannedS == 900 && old.moment == new.moment)
    }
}

/// Choice 5: what earns a tag.
struct CelebrationRules {
    private func p(_ minutes: Double, _ unbroken: Bool) -> Celebration.Piece { .init(lengthS: minutes * 60, unbroken: unbroken) }

    @Test func aRunAddsUpTheUnbrokenIntervalsThatEndWithThisOne() {
        let day = [p(25, true), p(10, false), p(25, true), p(15, true), p(50, false)]
        #expect(Celebration.run(endingAt: 0, day) == 25 * 60)
        #expect(Celebration.run(endingAt: 1, day) == 0)
        #expect(Celebration.run(endingAt: 3, day) == 40 * 60)
        #expect(Celebration.run(endingAt: 4, day) == 0)
        #expect(Celebration.bestRun(day) == 40 * 60)
        #expect(Celebration.bestRun([]) == 0)
    }

    @Test func theBestOfTheWeekBeatsEveryEarlierRun() {
        #expect(Celebration.isBestWeek(run: 40 * 60, earlier: 25 * 60))
        #expect(!Celebration.isBestWeek(run: 25 * 60, earlier: 25 * 60))
        #expect(!Celebration.isBestWeek(run: 20 * 60, earlier: 25 * 60))
        // The week's first run has nothing to beat.
        #expect(!Celebration.isBestWeek(run: 40 * 60, earlier: 0))
    }

    @Test func theMostClosedShowsAtTheCloseThatPassesTheWeeksMost() {
        #expect(Celebration.isMostClosed(closedToday: 6, earlier: [3, 5, 0]))
        #expect(!Celebration.isMostClosed(closedToday: 5, earlier: [3, 5, 0]))
        #expect(!Celebration.isMostClosed(closedToday: 7, earlier: [3, 5, 0]))
        // No day before, or none with a close: nothing to beat.
        #expect(!Celebration.isMostClosed(closedToday: 1, earlier: []))
        #expect(!Celebration.isMostClosed(closedToday: 1, earlier: [0, 0]))
    }

    @Test func highFocusIsNinetyPercentOverTenMinutes() {
        #expect(Celebration.isHighFocus(share: 1, lengthS: 600))
        #expect(Celebration.isHighFocus(share: 0.9, lengthS: 1500))
        #expect(!Celebration.isHighFocus(share: 0.89, lengthS: 1500))
        #expect(!Celebration.isHighFocus(share: 1, lengthS: 599))
    }

    @Test func aDayIsOnTimeWithAFinishAndNoWorkPastIt() {
        #expect(Celebration.isOnTime(finish: 1000, overrunS: 0))
        #expect(Celebration.isOnTime(finish: 1000, overrunS: 59))
        #expect(!Celebration.isOnTime(finish: 1000, overrunS: 600))
        #expect(!Celebration.isOnTime(finish: nil, overrunS: 0))
    }
}

/// Choice 5 in the engine: the tags an ended interval and the Day before carry.
struct CelebrationTags {
    @Test func tenMinutesWithNoSwitchIsUnbrokenAndNineIsNot() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:40:00")
        try b.startInterval(mode: .sprint, minutes: 10, task: "Tutorial draft", at: at("03:00:00"))
        try b.finishInterval(done: false, at: at("03:09:00"))
        #expect(try flow(b, "03:09:30").lastInterval?.tags == [])
        try b.startInterval(mode: .sprint, minutes: 10, task: "Tutorial draft", at: at("03:10:00"))
        try b.finishInterval(done: false, at: at("03:22:00"))
        // The week's first run has nothing to beat: unbroken, and no more.
        #expect(try flow(b, "03:22:30").lastInterval?.tags == [Celebration.unbroken])
    }

    @Test func aLongerRunThanAnyOfTheWeekIsTheBestOfTheWeek() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:30:00")
        try b.startInterval(mode: .sprint, minutes: 10, task: "Tutorial draft", at: at("03:00:00"))
        try b.finishInterval(done: false, at: at("03:12:00"))
        try b.releaseDue(now: at("23:00:01"))
        // The next day: a run as long as yesterday's best is no best; a longer one is.
        try typing(b, "01:00:00", "02:00:00", day: "2026-10-04")
        try b.startInterval(mode: .sprint, minutes: 10, task: "Tutorial draft", at: at("01:00:00", day: "2026-10-04"))
        try b.finishInterval(done: false, at: at("01:11:00", day: "2026-10-04"))
        #expect(try flow(b, "01:11:30", day: "2026-10-04").lastInterval?.tags == [Celebration.unbroken])
        // A second unbroken interval right after it makes the run 26 minutes.
        try b.startInterval(mode: .sprint, minutes: 10, task: "Tutorial draft", at: at("01:15:00", day: "2026-10-04"))
        try b.finishInterval(done: false, at: at("01:30:00", day: "2026-10-04"))
        let best = try flow(b, "01:30:30", day: "2026-10-04")
        #expect(best.lastInterval?.tags == [Celebration.unbroken, Celebration.bestWeek])
        // The week behind the tag, for the wrap-up's bars: yesterday's best run, then this one (backlog 122).
        #expect(best.lastInterval?.weekRunsS == [720, 1560])
        #expect(best.lastInterval?.weekClosed == nil)
        #expect(try flow(b, "01:11:30", day: "2026-10-04").lastInterval?.weekRunsS == nil)
        // Yesterday's stats are kept for its release, and read again from there.
        let y = try #require(try b.days().first)
        #expect(try b.dayStats(y) == DayBook.DayStats(bestRunS: 720, closed: 0))
        #expect(env.count("SELECT count(*) FROM meta WHERE key = 'day_stats/2026-10-03'") == 1)
    }

    @Test func yesterdayCarriesOnTimeWhenNoWorkFollowedItsFinish() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:30:00")
        try b.releaseDue(now: at("23:00:01"))
        try typing(b, "01:00:00", "01:02:00", day: "2026-10-04")
        let f = try flow(b, "01:02:00", day: "2026-10-04")
        let stop = try b.stop(try #require(try b.days().first), ledger: try b.ledger(try #require(try b.days().first), now: at("23:00:00")),
                              now: at("23:00:00"))
        // The tag follows the Day's own finish: set and not worked past, or not set at all.
        #expect(f.yesterday?.tags == (Celebration.isOnTime(finish: stop.finish, overrunS: stop.overrunS) ? [Celebration.onTime] : []))
    }

    @Test func aDayCountedInTasksHasNoShareOnIt() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:30:00")
        try b.startInterval(mode: .sprint, minutes: 10, task: "Tutorial draft", at: at("03:00:00"))
        #expect(try flow(b, "03:05:00").today.onFocusS == nil)
    }
}

/// A session with a prompt the person typed into it, in front from that instant.
private func prompt(_ env: TestEnv, _ b: DayBook, _ session: String, title: String, at t: String) throws {
    let when = at(t)
    try env.store.run("""
        INSERT OR IGNORE INTO session(id, config_dir, cwd, entrypoint, title, title_source, first_seen, provenance, tool)
        VALUES (?,?,?,'cli',?,'hook',?,'hook',NULL)
        """, [.text(session), .text(env.personal.path), .text(env.repo.path), .text(title), .text(Clock.iso(when))])
    try env.store.run("INSERT INTO prompt(uuid, session_id, ts, kind, provenance) VALUES (?,?,?,'human','hook')",
                      [.text(UUID().uuidString), .text(session), .text(Clock.iso(when))])
    try b.handlePrompts { _ in [] }
    try b.recordFocus(at: when, bundleId: DesktopShown.bundleId, session: session, resolution: FocusResolution.latestPrompt)
}

/// Backlog 071: work outside an interval.
struct WorkOutsideAnInterval {
    @Test func theRunGoesBackWhileThePausesStayShort() {
        let spans = [Span(100, 200), Span(260, 400), Span(700, 760), Span(800, 900)]
        // The last two spans are 40 seconds apart; the one before lies 300 seconds back.
        let run = DayBook.outsideRun(spans, after: 0, now: 950, gapS: 120)
        #expect(run?.since == 700 && run?.seconds == 160)
        // Nothing before the last interval or break counts.
        #expect(DayBook.outsideRun(spans, after: 850, now: 950, gapS: 120)?.since == 850)
        // Two minutes with no session in front end it.
        #expect(DayBook.outsideRun(spans, after: 0, now: 1020, gapS: 120) == nil)
        #expect(DayBook.outsideRun([], after: 0, now: 100, gapS: 120) == nil)
    }

    @Test func itShowsOnceTheOfferHasFoldedAndEndsWithAnInterval() throws {
        let env = try TestEnv()
        let b = try book(env, unit: .sessions)
        try typing(b, "03:00:00", "03:06:00")
        try prompt(env, b, "s1", title: "Desk", at: "03:00:10")
        // While the offer shows, the work outside an interval is known too.
        var f = try flow(b, "03:00:40")
        #expect(f.offer != nil && f.outside?.name == "Desk")
        // The offer has folded: the work counts on Desk, outside an interval.
        f = try flow(b, "03:04:00")
        let o = try #require(f.outside)
        #expect(f.offer == nil && o.name == "Desk" && o.line == "L1")
        #expect(o.since >= secs("03:00:00") && o.since <= secs("03:00:40"))
        #expect(o.seconds > 180 && o.seconds <= 240)
        // An interval takes the time from there on.
        try b.startInterval(mode: .sprint, minutes: 10, line: "L1", at: at("03:04:30"))
        #expect(try flow(b, "03:05:00").outside == nil)
    }

    @Test func aDayCountedInTasksHasNone() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:06:00")
        try prompt(env, b, "s1", title: "Desk", at: "03:00:10")
        #expect(try flow(b, "03:04:00").outside == nil)
    }

    /// Backlog 182: every block of the day opens to what was in front in it.
    @Test func theDayKeepsItsStretchesAndItsEndedIntervals() throws {
        let env = try TestEnv()
        let b = try book(env, unit: .sessions)
        try typing(b, "03:00:00", "03:30:00")
        try prompt(env, b, "s1", title: "Desk", at: "03:00:10")
        var f = try flow(b, "03:04:00")
        let first = try #require(f.stretches?.first)
        #expect(f.stretches?.count == 1 && f.intervals?.isEmpty == true)
        #expect(first.rows.map(\.name) == ["Desk"] && first.rows[0].line == "L1")
        #expect(first.seconds > 180 && abs(first.rows[0].totalS - first.seconds) < 1)
        // An interval ends the stretch, and once ended it is one of the day's own.
        try b.startInterval(mode: .sprint, minutes: 10, line: "L1", at: at("03:04:30"))
        try b.finishInterval(done: false, at: at("03:20:00"))
        f = try flow(b, "03:25:00")
        #expect(f.intervals?.map(\.id) == [f.lastInterval?.id].compactMap { $0 })
        #expect(f.intervals?.first == f.lastInterval)
        let spans = try #require(f.stretches)
        #expect(spans.count == 2 && spans[0].end <= secs("03:04:30") + 1 && spans[1].start >= secs("03:20:00") - 1)
    }

    @Test func aStretchEndsAtALongPauseOrAtWhatCutsIt() {
        let spans = [Span(100, 200), Span(260, 400), Span(700, 760), Span(800, 900)]
        #expect(DayBook.stretchSpans(spans, cuts: SpanSet(), gapS: 120).map(\.count) == [2, 2])
        // A break between two spans a moment apart still parts them.
        #expect(DayBook.stretchSpans(spans, cuts: SpanSet([Span(205, 255)]), gapS: 120).map(\.count) == [1, 1, 2])
    }
}

/// Backlog 121: the Day before carries its own figures for its tiles.
struct YesterdaysFigures {
    @Test func aDayCountedInSessionsLeavesItsFocusSwitchesAndRestDue() throws {
        let env = try TestEnv()
        let b = try book(env, unit: .sessions)
        try typing(b, "03:00:00", "03:30:00")
        try prompt(env, b, "s1", title: "Desk", at: "03:00:10")
        try b.startInterval(mode: .sprint, minutes: 10, line: "L1", at: at("03:04:30"))
        try b.finishInterval(done: false, at: at("03:20:00"))
        let last = try flow(b, "03:30:00")
        try b.releaseDue(now: at("23:00:01"))
        try typing(b, "01:00:00", "01:02:00", day: "2026-10-04")
        let y = try #require(try flow(b, "01:02:00", day: "2026-10-04").yesterday)
        // The same figures that Day showed as it ended.
        #expect(y.onFocusS != nil && y.onFocusS == last.today.onFocusS && y.offFocusS == last.today.offFocusS)
        #expect(y.switches == last.today.switches)
        #expect((y.restDueS ?? -1) >= 0)
    }

    @Test func aDayCountedInTasksLeavesNone() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:30:00")
        try b.releaseDue(now: at("23:00:01"))
        try typing(b, "01:00:00", "01:02:00", day: "2026-10-04")
        let y = try #require(try flow(b, "01:02:00", day: "2026-10-04").yesterday)
        #expect(y.onFocusS == nil && y.switches == nil && y.restDueS == nil)
    }
}

/// Backlog 080: prompts from the phone, as stretches.
struct PhonePrompts {
    @Test func promptsTenMinutesOrLessApartAreOneStretchToTheEndOfTheLastReply() {
        let prompts: [(session: String, at: Double)] = [("s1", 100), ("s1", 500), ("s2", 520), ("s1", 2000)]
        let turns = ["s1": [Span(100, 160), Span(500, 900), Span(2000, 2090)], "s2": [Span(521, 700)]]
        let out = DayBook.phoneStretches(prompts, turns: turns, rowOf: ["s1": "L1"]) { $0 == 500 }
        #expect(out == [.init(line: "L1", start: 100, end: 900, prompts: 2, offHours: 1),
                        .init(line: nil, start: 520, end: 700, prompts: 1, offHours: 0),
                        .init(line: "L1", start: 2000, end: 2090, prompts: 1, offHours: 0)])
        // A prompt with no turn recorded ends where it was sent.
        #expect(DayBook.phoneStretches([("s3", 50)], turns: [:], rowOf: [:]) { _ in false } == [.init(line: nil, start: 50, end: 50, prompts: 1, offHours: 0)])
    }

    @Test func theDayListsItsPhoneStretchesAndMarksTheOneInABreak() throws {
        let env = try TestEnv()
        let b = try book(env, unit: .sessions)
        try typing(b, "03:00:00", "03:06:00")
        try prompt(env, b, "s1", title: "Desk", at: "03:00:10")
        #expect(try flow(b, "03:04:00").phone == [])
        // A prompt from the phone into the same session, three minutes later.
        try env.store.run("INSERT INTO prompt(uuid, session_id, ts, kind, provenance, actor) VALUES (?,?,?,'human','hook','remote')",
                          [.text(UUID().uuidString), .text("s1"), .text(Clock.iso(at("03:03:00")))])
        let phone = try #require(try flow(b, "03:04:00").phone)
        #expect(phone.count == 1 && phone[0].line == "L1" && phone[0].prompts == 1 && phone[0].offHours == 0)
        #expect(phone[0].start == secs("03:03:00"))
    }
}

/// Choice 18: an earlier day can be looked at, and not changed.
struct AnEarlierDay {
    @Test func aReleasedDayReadsAsItStoodAndAGroupMadeLaterLeavesItAlone() throws {
        let env = try TestEnv()
        let b = try book(env, unit: .sessions)
        try typing(b, "03:00:00", "03:20:00")
        try prompt(env, b, "s1", title: "Desk", at: "03:00:10")
        try prompt(env, b, "s2", title: "Inbox", at: "03:10:00")
        let then = try #require(try b.strip(now: at("03:20:00")).flow)
        let rows = then.tasks.filter { $0.unit == "session" }.map(\.name).sorted()
        #expect(rows == ["Desk", "Inbox"])
        try b.releaseDue(now: at("23:00:01"))

        // The next day the two sessions are grouped.
        var t = at("01:00:00", day: "2026-10-04")
        while t <= at("01:10:00", day: "2026-10-04") {
            try b.recordSample(now: t, idleAny: 0, idleKey: 0, locked: false, displayAsleep: false)
            t = t.addingTimeInterval(30)
        }
        for (sid, clock) in [("s1", "01:00:10"), ("s2", "01:05:00")] {
            let when = at(clock, day: "2026-10-04")
            try env.store.run("INSERT INTO prompt(uuid, session_id, ts, kind, provenance) VALUES (?,?,?,'human','hook')",
                              [.text(UUID().uuidString), .text(sid), .text(Clock.iso(when))])
            try b.handlePrompts { _ in [] }
            try b.recordFocus(at: when, bundleId: DesktopShown.bundleId, session: sid, resolution: FocusResolution.latestPrompt)
        }
        let today = try #require(try b.strip(now: at("01:08:00", day: "2026-10-04")).flow)
        let desk = try #require(today.tasks.first { $0.name == "Desk" })
        try b.assign(session: "s2", to: desk.id, at: at("01:08:30", day: "2026-10-04"))
        #expect(try #require(try b.strip(now: at("01:09:00", day: "2026-10-04")).flow).tasks.contains { $0.unit == "group" })

        // The earlier day still reads as it stood: two sessions, no group, its own figures.
        let past = try b.strip(day: "2026-10-03", now: at("01:09:30", day: "2026-10-04"))
        let flow = try #require(past.flow)
        #expect(past.day?.id == "2026-10-03")
        #expect(flow.tasks.filter { $0.unit == "session" }.map(\.name).sorted() == ["Desk", "Inbox"])
        #expect(!flow.tasks.contains { $0.unit == "group" })
        #expect(flow.today.screenS == then.today.screenS)
        // Nothing of now: no offer, no interval, no work outside one.
        #expect(flow.offer == nil && flow.interval == nil && flow.outside == nil)
        // The open Day by its id is the Day as it is now.
        #expect(try b.strip(day: "2026-10-04", now: at("01:09:30", day: "2026-10-04")).day?.id == "2026-10-04")
        #expect(throws: DayBook.BookError.self) { try b.strip(day: "2026-01-01") }
    }

    @Test func aReleasedDayRefusesAChange() throws {
        let env = try TestEnv()
        let b = try book(env, unit: .sessions)
        try typing(b, "03:00:00", "03:20:00")
        try prompt(env, b, "s1", title: "Desk", at: "03:00:10")
        try b.releaseDue(now: at("23:00:01"))
        // A block aimed at the released Day is refused: it is frozen.
        #expect(throws: DayBook.BookError.self) {
            try b.addManual(name: "Late", from: at("03:30:00"), to: at("03:40:00"), kind: "work", at: at("23:30:00"))
        }
    }
}
