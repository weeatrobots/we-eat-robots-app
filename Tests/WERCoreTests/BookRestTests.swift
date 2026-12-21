import Foundation
import Testing
@testable import WERCore

private let bangkok = TimeZone(identifier: "Asia/Bangkok")!
/// UTC on 2026-10-03; Bangkok is seven hours ahead, so the Day releases at 23:00 UTC.
private func at(_ s: String) -> Date { Clock.parse("2026-10-03T\(s)Z")! }
private let early = Clock.parse("2026-10-01T00:00:00Z")!

private func book(_ env: TestEnv) throws -> DayBook {
    // These tests follow the lock that comes ten minutes after the finish, the rule a
    // Day opened before the loop rhythm build keeps; a new Day locks at the finish.
    if !FileManager.default.fileExists(atPath: env.paths.settings.path) {
        try JSONSerialization.data(withJSONObject: ["policy": ["end_of_day": ["grace_s": 600]]]).write(to: env.paths.settings)
    }
    let b = try DayBook(store: env.store, paths: env.paths, now: early)
    b.timeZone = { bangkok }
    b.newDayAttribution = .focus
    return b
}

/// Input every 30 seconds from `a` to `b` (inclusive), as the sampler records it.
private func typing(_ b: DayBook, _ a: Date, _ e: Date) throws {
    var t = a
    while t <= e {
        try b.recordSample(now: t, idleAny: 0, idleKey: 0, locked: false, displayAsleep: false)
        t = t.addingTimeInterval(30)
    }
}

private func stopNow(_ b: DayBook, _ d: DayBook.DayRow, _ t: Date) throws -> StopState {
    let day = try #require(try b.day(id: d.id))
    return try b.stop(day, ledger: try b.ledger(day, now: t), now: t)
}

struct HardStopLock {
    @Test func theLockHoldsBeforeReleaseAndClearsAtReleaseWithItsHistoryKept() throws {
        let env = try TestEnv()
        let b = try book(env)
        let d = try #require(try b.ensureDay(at: at("03:00:00.000"), cause: "input"))
        _ = try b.setStop(mode: .hard, finish: "17:00", at: at("03:01:00.000"))     // 10:00 UTC
        #expect(try stopNow(b, d, at("09:55:00.000")).warning)
        #expect(try !stopNow(b, d, at("10:09:59.000")).locked)
        #expect(try stopNow(b, d, at("10:10:00.000")).locked)
        #expect(try b.strip(now: at("10:20:00.000")).stop?.locked == true)
        try b.releaseDue(now: at("23:00:01.000"))
        let after = try stopNow(b, d, at("23:00:01.000"))
        #expect(!after.locked)
        #expect(after.lockedSpans == [Span(at("10:10:00.000").timeIntervalSince1970, at("23:00:00.000").timeIntervalSince1970)])
        #expect(try b.strip(now: at("23:00:01.000")).stop == nil)
    }

    @Test func aRestartASleepAndAWakeBringTheSameLockBack() throws {
        let env = try TestEnv()
        let b = try book(env)
        let d = try #require(try b.ensureDay(at: at("03:00:00.000"), cause: "input"))
        _ = try b.setStop(mode: .hard, finish: "17:00", at: at("03:01:00.000"))
        #expect(try stopNow(b, d, at("10:20:00.000")).locked)
        // the collector killed and started again: a new store connection and book
        let store2 = try Store(url: env.paths.store)
        let b2 = try DayBook(store: store2, paths: env.paths, now: early)
        #expect(try stopNow(b2, d, at("10:20:00.000")).locked)
        // display sleep, an OS wake, input again: still locked, and the work is reported
        for s in 0..<5 {
            try b2.recordSample(now: at("10:21:00.000").addingTimeInterval(Double(s)), idleAny: 60, idleKey: 60,
                                locked: true, displayAsleep: true)
        }
        try b2.recordWake(at: at("10:40:00.000"))
        try typing(b2, at("10:40:05.000"), at("10:45:00.000"))
        let st = try stopNow(b2, d, at("10:50:00.000"))
        #expect(st.locked)
        #expect(st.unlocks.isEmpty)
        #expect(st.presentWhileLockedS > 0)
    }

    @Test func anUnlockAfterTheWaitIsRecordedAndCountedForTheWeek() throws {
        let env = try TestEnv()
        let b = try book(env)
        let d = try #require(try b.ensureDay(at: at("03:00:00.000"), cause: "input"))
        _ = try b.setStop(mode: .hard, finish: "17:00", at: at("03:01:00.000"))
        #expect(throws: DayBook.BookError.self) { try b.requestUnlock(at: at("10:00:00.000")) }
        _ = try b.requestUnlock(at: at("10:20:00.000"))
        #expect(try stopNow(b, d, at("10:34:59.000")).locked)
        let s = try stopNow(b, d, at("10:35:00.000"))
        #expect(!s.locked)
        #expect(s.unlocks.map(\.method) == ["wait"])
        #expect(try b.unlocksInWeek(until: at("10:40:00.000")) == 1)
    }

    @Test func aReleaseDuringAPendingUnlockRecordsNoUnlockAndTheNextDayOpensEmpty() throws {
        let env = try TestEnv()
        let b = try book(env)
        let d = try #require(try b.ensureDay(at: at("03:00:00.000"), cause: "input"))
        _ = try b.setStop(mode: .hard, finish: "05:40", at: at("03:01:00.000"))     // 22:40 UTC, lock at 22:50
        #expect(try stopNow(b, d, at("22:51:00.000")).locked)
        _ = try b.requestUnlock(at: at("22:55:00.000"))                              // would lift at 23:10
        try b.releaseDue(now: at("23:00:01.000"))
        let s = try stopNow(b, d, at("23:20:00.000"))
        #expect(!s.locked && s.unlocks.isEmpty)
        let next = try #require(try b.ensureDay(at: at("23:30:00.000"), cause: "input"))
        let strip = try b.strip(now: at("23:31:00.000"))
        #expect(strip.day?.id == next.id)
        #expect(strip.lines.isEmpty)
        // The new Day runs on the usual finish as a soft stop; yesterday's time and kind stay behind.
        #expect(strip.stop?.needsPrompt == false && strip.stop?.mode == .soft && strip.stop?.usual == true)
        #expect(strip.stop?.finish == Clock.parse("2026-10-04T11:00:00.000Z")!.timeIntervalSince1970)   // 18:00 in Bangkok
        #expect(strip.proposedFinish == nil)
    }
}

struct LockAndAbsenceInTheBook {
    @Test func theHardStopsLockCountsNothingOnAnyLineAndItsInputIsReportedApart() throws {
        let env = try TestEnv()
        let b = try book(env)
        let d = try #require(try b.ensureDay(at: at("03:00:00.000"), cause: "input"))
        _ = try b.setStop(mode: .hard, finish: "17:00", at: at("03:01:00.000"))     // lock at 10:10 UTC
        try b.openLine(name: "Late work", at: at("10:00:00.000"))
        try typing(b, at("10:00:00.000"), at("10:30:00.000"))                      // the cover was not on screen
        let strip = try b.strip(now: at("10:30:00.000"))
        let line = try #require(strip.lines.first)
        #expect(line.activeS == 600 && line.elapsedS == 600)                       // 10:00 to 10:10 only
        #expect(strip.stop?.locked == true)
        #expect(strip.stop?.presentWhileLockedS == 1200.0)
        let l = try b.ledger(d, now: at("10:30:00.000"))
        #expect(l.checks.excludedSecondsInElapsed == 0)
        #expect(l.presence.contains { $0.reason == "day_locked" })
    }

    @Test func aWaitedUnlockEndsTheStretchAtTheLockAndStartsANewOneAfter() throws {
        let env = try TestEnv()
        let b = try book(env)
        let d = try #require(try b.ensureDay(at: at("03:00:00.000"), cause: "input"))
        _ = try b.setStop(mode: .hard, finish: "17:00", at: at("03:01:00.000"))     // lock 10:10 UTC
        try b.openLine(name: "Late work", at: at("10:00:00.000"))
        try typing(b, at("10:00:00.000"), at("10:50:00.000"))
        _ = try b.requestUnlock(at: at("10:20:00.000"))                              // lifts at 10:35
        let l = try b.ledger(d, now: at("10:50:00.000"))
        #expect(l.stretches.map(\.endedBy) == ["lock", "open"])
        #expect(l.stretches[0].end == at("10:10:00.000").timeIntervalSince1970)
        #expect(l.stretches[0].activeS == 600)
        #expect(l.stretches[1].start == at("10:35:00.000").timeIntervalSince1970)
        #expect(l.stretches[1].activeS == 900)
    }

    @Test func fortyMinutesWithNobodyPresentResetsTheRunWhileAgentsKeepWorking() throws {
        let env = try TestEnv()
        // a session turn runs through the absence: agents busy, nobody present
        for (ts, kind) in [("03:05:00.000", "UserPromptSubmit"), ("03:55:00.000", "Stop")] {
            _ = env.collector.ingest(line: env.line(["ts": "2026-10-03T\(ts)Z", "event": kind, "session_id": "agent-s",
                                                     "claude_pid": 7, "claude_start": "s7"]), provenance: "hook")
        }
        let b = try book(env)
        try b.ensureDay(at: at("03:00:00.000"), cause: "input")
        try b.openLine(name: "A", at: at("03:00:00.000"))
        try typing(b, at("03:00:00.000"), at("03:08:00.000"))                      // Present to 03:10
        try typing(b, at("03:50:00.000"), at("03:55:00.000"))                      // back after exactly 40 minutes
        let d = try #require(try b.currentDay())
        let l = try b.ledger(d, now: at("03:56:00.000"))
        #expect(l.presence.contains { $0.state == "agent" })
        let (runs, _) = try b.runs(d, ledger: l, now: at("03:56:00.000"))
        #expect(runs.map(\.endedBy) == ["away", "open"])
        #expect(runs[1].start == at("03:50:00.000").timeIntervalSince1970)
    }
}

struct StopProposalsAndRestRegressions {
    @Test func aHardStopSetTodayIsNotCarriedToTomorrow() throws {
        let env = try TestEnv()
        let b = try book(env)
        try b.ensureDay(at: at("03:00:00.000"), cause: "input")
        _ = try b.setStop(mode: .hard, finish: "05:40", at: at("03:01:00.000"))        // 22:40 UTC
        // a later finish is refused under the confirmed hard stop, and nothing waits (backlog 149)
        #expect(throws: DayBook.BookError.self) { try b.setStop(mode: nil, finish: "05:55", at: at("22:55:00.000")) }
        try b.releaseDue(now: at("23:00:01.000"))
        let next = try #require(try b.ensureDay(at: at("23:30:00.000"), cause: "input"))
        #expect(try b.proposedFinish(next) == ("18:00", .soft))                        // the usual finish, never yesterday's
    }

    @Test func yesterdaysFinishIsNotProposedTomorrow() throws {
        let env = try TestEnv()
        let b = try book(env)
        try b.ensureDay(at: at("03:00:00.000"), cause: "input")
        _ = try b.setStop(mode: .soft, finish: "17:00", at: at("03:01:00.000"))
        _ = try b.setStop(mode: nil, finish: "19:00", at: at("09:00:00.000"))
        try b.releaseDue(now: at("23:00:01.000"))
        let next = try #require(try b.ensureDay(at: at("23:30:00.000"), cause: "input"))
        #expect(try b.proposedFinish(next) == ("18:00", .soft))
    }

    @Test func manualWorkInsideATakenBreakIsRefused() throws {
        let env = try TestEnv()
        let b = try book(env)
        try b.ensureDay(at: at("03:00:00.000"), cause: "input")
        try b.openLine(name: "Writing", at: at("03:00:00.000"))
        try typing(b, at("03:00:00.000"), at("03:26:00.000"))
        try b.takeBreak(at: at("03:26:00.000"))
        try b.endBreak(at: at("03:31:00.000"))
        #expect(throws: DayBook.BookError.self) {
            try b.addManual(name: "Paper", from: at("03:27:00.000"), to: at("03:29:00.000"), kind: "work", at: at("03:40:00.000"))
        }
        let l = try b.ledger(try #require(try b.currentDay()), now: at("03:40:00.000"))
        #expect(l.checks.excludedSecondsInElapsed == 0)
    }
}

struct RecurringSummaries {
    @Test func anInterruptedSummaryWriteIsCompletedWithoutRewritingTheRowsAlreadyStored() throws {
        let env = try TestEnv()
        let b = try book(env)
        try b.ensureDay(at: at("01:00:00.000"), cause: "input")
        try b.openLine(name: "Daily ritual", at: at("01:00:00.000"))
        try b.openLine(name: "Inbox", at: at("01:10:00.000"))
        try typing(b, at("01:00:00.000"), at("01:20:00.000"))
        try b.done("L1", at: at("01:20:00.000"))
        try b.done("L2", at: at("01:30:00.000"))
        try b.releaseDue(now: at("23:00:01.000"))
        // as if a write stopped after the first line, with a marker value
        try env.store.run("""
            INSERT INTO line_summary(line_id, day_id, name, name_key, state, opened_at, closed_at, active_s, elapsed_s)
            VALUES ('2026-10-03/L1', '2026-10-03', 'Daily ritual', 'daily ritual', 'done', '2026-10-03T01:00:00Z',
                    '2026-10-03T01:20:00Z', 1234, 1234)
            """)
        try b.ensureSummaries()
        let rows = try env.store.rows("SELECT line_id, active_s FROM line_summary ORDER BY line_id")
        #expect(rows.map { $0["line_id"] as? String } == ["2026-10-03/L1", "2026-10-03/L2"])
        #expect(rows.first?["active_s"] as? Double == 1234)
        try b.ensureSummaries()
        #expect(try env.store.rows("SELECT count(*) AS n FROM line_summary").first?["n"] as? Int == 2)
    }
}

struct ReleasedDaysFrozen {
    @Test func everyCorrectionOfAReleasedDayFailsWithItsIdAndTheExportStays() throws {
        let env = try TestEnv()
        let b = try book(env)
        try b.ensureDay(at: at("03:00:00.000"), cause: "input")
        try b.openLine(name: "Writing", at: at("03:00:00.000"))
        try typing(b, at("03:00:00.000"), at("03:20:00.000"))
        let released = try b.releaseDue(now: at("23:00:01.000"))
        let url = try DayExport.write(b, released[0], settings: Settings())
        let bytes = try Data(contentsOf: url)
        let frozen = DayBook.BookError.frozen("2026-10-03")
        #expect(throws: frozen) { try b.reassign(from: at("03:05:00.000"), to: at("03:10:00.000"), line: "L1", at: at("23:10:00.000")) }
        #expect(throws: frozen) { try b.addManual(name: "Paper", from: at("04:00:00.000"), to: at("04:30:00.000"), kind: "work", at: at("23:10:00.000")) }
        #expect(throws: frozen) { try b.setGoal(line: "L1", kind: .reach, targetS: 600, at: at("22:59:59.000")) }
        #expect(throws: frozen) { try b.done("L1", at: at("22:59:59.000")) }
        #expect(try Data(contentsOf: url) == bytes)
    }
}

struct BreaksInTheBook {
    @Test func aDueBreakTakenCountsNothingEndsOnItsTimerAndLeavesTheReviewWaiting() throws {
        let env = try TestEnv()
        let b = try book(env)
        try b.ensureDay(at: at("03:00:00.000"), cause: "input")
        try b.openLine(name: "Writing", at: at("03:00:00.000"))
        try typing(b, at("03:00:00.000"), at("03:40:00.000"))   // input the whole time, the break included
        #expect(try b.strip(now: at("03:24:59.000")).run?.state == .running)
        #expect(try b.strip(now: at("03:25:00.000")).run?.state == .due)
        try b.keepGoing(at: at("03:25:10.000"))
        #expect(try b.strip(now: at("03:25:20.000")).run?.state == .overrun)
        let br = try b.takeBreak(at: at("03:26:00.000"))
        #expect(br.plannedEnd - br.start == 312)                 // 26 minutes worked, 5/25
        #expect(br.cover)
        #expect(throws: DayBook.BookError.self) { try b.takeBreak(at: at("03:27:00.000")) }
        try b.tickRest(now: at("03:31:12.000"))
        let strip = try b.strip(now: at("03:40:00.000"))
        #expect(strip.breaks.first?.endedBy == "timer")
        #expect(strip.reviewDue == 1)
        #expect(strip.totals.breaksSkipped == 1)
        // the break's 312 s count nothing although input continued
        let line = try #require(strip.lines.first)
        #expect(line.elapsedS == 40 * 60 - 312)
        #expect(line.activeS == line.elapsedS)
        try b.review(run: 1, outcome: "kept", at: at("03:40:00.000"))
        #expect(try b.strip(now: at("03:40:01.000")).reviewDue == nil)
    }

    @Test func aStrictBreakStartsOnItsOwnAndEndsEarlyOnlyWithAConfirmation() throws {
        let env = try TestEnv()
        try Data("{\"policy\": {\"breaks\": {\"strict\": true, \"cover\": false}}}".utf8).write(to: env.paths.settings)
        let b = try book(env)
        try b.ensureDay(at: at("03:00:00.000"), cause: "input")
        try b.openLine(name: "Writing", at: at("03:00:00.000"))
        try typing(b, at("03:00:00.000"), at("03:26:00.000"))
        #expect(throws: DayBook.BookError.self) { try b.keepGoing(at: at("03:25:00.000")) }
        try b.tickRest(now: at("03:25:01.000"))
        let br = try #require(try b.breaks(day: "2026-10-03").first)
        #expect(br.strict && br.cover)                          // the cover stays on whatever the setting
        #expect(throws: DayBook.BookError.self) { try b.endBreak(at: at("03:26:00.000")) }
        try b.endBreak(at: at("03:26:00.000"), confirm: true)
        #expect(try b.breaks(day: "2026-10-03").first?.endedBy == "user")
    }

    @Test func withTheCoverOffATakenBreakIsMarkedForTheStripOnly() throws {
        let env = try TestEnv()
        try Data("{\"policy\": {\"breaks\": {\"cover\": false}}}".utf8).write(to: env.paths.settings)
        let b = try book(env)
        try b.ensureDay(at: at("03:00:00.000"), cause: "input")
        try b.openLine(name: "Writing", at: at("03:00:00.000"))
        try typing(b, at("03:00:00.000"), at("03:26:00.000"))
        let br = try b.takeBreak(at: at("03:26:00.000"))
        #expect(!br.cover)
        #expect(try b.strip(now: at("03:27:00.000")).run?.state == .onBreak)
    }
}

struct ReviewTiming {
    @Test func afterTheBreakTheReviewWaitsForTheHumanToComeBack() throws {
        let env = try TestEnv()
        let b = try book(env)
        try b.ensureDay(at: at("03:00:00.000"), cause: "input")
        try b.openLine(name: "Writing", at: at("03:00:00.000"))
        try typing(b, at("03:00:00.000"), at("03:26:00.000"))
        try b.takeBreak(at: at("03:26:00.000"))
        try b.tickRest(now: at("03:31:30.000"))                  // the break ends on its timer; nobody there
        #expect(try b.strip(now: at("03:35:00.000")).reviewDue == nil)
        try typing(b, at("03:36:00.000"), at("03:36:30.000"))
        #expect(try b.strip(now: at("03:37:00.000")).reviewDue == 1)
    }

    @Test func beforeTheBreakTheReviewIsDueWithTheBreakAndAStrictBreakKeepsTheAfterReview() throws {
        let env = try TestEnv()
        try Data("{\"policy\": {\"breaks\": {\"review_after_break\": false}}}".utf8).write(to: env.paths.settings)
        let b = try book(env)
        try b.ensureDay(at: at("03:00:00.000"), cause: "input")
        try b.openLine(name: "Writing", at: at("03:00:00.000"))
        try typing(b, at("03:00:00.000"), at("03:40:00.000"))
        #expect(try b.strip(now: at("03:24:00.000")).reviewDue == nil)
        #expect(try b.strip(now: at("03:25:00.000")).reviewDue == 1)
        try b.review(run: 1, outcome: "skipped", at: at("03:25:30.000"))
        #expect(try b.strip(now: at("03:25:31.000")).reviewDue == nil)
        try b.takeBreak(at: at("03:26:00.000"))
        try b.tickRest(now: at("03:32:00.000"))
        #expect(try b.strip(now: at("03:40:00.000")).reviewDue == nil)

        let env2 = try TestEnv()
        try Data("{\"policy\": {\"breaks\": {\"review_after_break\": false, \"strict\": true}}}".utf8).write(to: env2.paths.settings)
        let b2 = try book(env2)
        try b2.ensureDay(at: at("03:00:00.000"), cause: "input")
        try b2.openLine(name: "Writing", at: at("03:00:00.000"))
        try typing(b2, at("03:00:00.000"), at("03:40:00.000"))
        try b2.tickRest(now: at("03:25:01.000"))                 // the strict break starts; no review gates it
        #expect(try b2.strip(now: at("03:26:00.000")).run?.state == .onBreak)
        try b2.tickRest(now: at("03:31:00.000"))
        #expect(try b2.strip(now: at("03:40:00.000")).reviewDue == 1)
    }
}

struct ReviewAnswersNameTheirDay {
    @Test func anAnswerForAnotherOrAReleasedDayFailsAndLandsNowhere() throws {
        let env = try TestEnv()
        let b = try book(env)
        try b.ensureDay(at: at("03:00:00.000"), cause: "input")
        try b.review(run: 1, outcome: "kept", day: "2026-10-03", at: at("03:30:00.000"))
        #expect(try b.reviews(day: "2026-10-03") == [1: "kept"])
        try b.releaseDue(now: at("23:00:01.000"))
        try b.ensureDay(at: at("23:30:00.000"), cause: "input")
        // Day A's review answered after its release, while Day B is open
        #expect(throws: DayBook.BookError.frozen("2026-10-03")) {
            try b.review(run: 2, outcome: "skipped", day: "2026-10-03", at: at("23:31:00.000"))
        }
        #expect(throws: DayBook.BookError.self) {
            try b.review(run: 1, outcome: "kept", day: "2026-10-05", at: at("23:31:00.000"))
        }
        #expect(try b.reviews(day: "2026-10-04").isEmpty)
        let runner = DayRunner(collector: env.collector, book: b)
        let reply = runner.command(["cmd": "review", "run": 1, "outcome": "kept", "day": "2026-10-03"], now: at("23:32:00.000"))
        #expect((reply["error"] as? String)?.contains("frozen") == true)
        #expect(runner.command(["cmd": "review", "run": 1, "outcome": "kept", "day": "2026-10-04"], now: at("23:32:00.000"))["ok"] as? Bool == true)
    }
}

struct CalendarReaderSteps {
    struct Broken: Error, CustomStringConvertible { var description: String { "disk I/O error" } }
    let now = at("04:00:00.000")
    func day() throws -> DayBook.DayRow {
        let env = try TestEnv()
        let b = try book(env)
        return try #require(try b.ensureDay(at: at("03:00:00.000"), cause: "input"))
    }

    @Test func offUnauthorizedAndWaitingSayWhatTheyAreAndNeverRead() throws {
        let d = try day()
        let off = CalendarPlan.step(enabled: false, authorized: true, authorization: "status 3", lastRead: nil, now: now,
                                    day: .success(d), configured: [], available: ["a"])
        #expect(off == .report("calendar: off (settings calendar.enabled is false)"))
        let denied = CalendarPlan.step(enabled: true, authorized: false, authorization: "status 0", lastRead: nil, now: now,
                                       day: .success(d), configured: [], available: [])
        #expect(denied == .report("calendar: enabled but not authorized (status 0); the grant is the person's call, nothing is asked"))
        let soon = CalendarPlan.step(enabled: true, authorized: true, authorization: "", lastRead: now.addingTimeInterval(-30),
                                     now: now, day: .success(d), configured: [], available: ["a"])
        #expect(soon == .wait)
    }

    @Test func noDayAndAStoreFailureAreReportedApart() throws {
        let none = CalendarPlan.step(enabled: true, authorized: true, authorization: "", lastRead: nil, now: now,
                                     day: .success(nil), configured: [], available: ["a"])
        #expect(none == .report("calendar: no open Day"))
        let failed = CalendarPlan.step(enabled: true, authorized: true, authorization: "", lastRead: nil, now: now,
                                       day: .failure(Broken()), configured: [], available: ["a"])
        #expect(failed == .report("calendar: cannot read the open Day: disk I/O error"))
    }

    @Test func aMissingConfiguredCalendarStopsTheReadBeforeAnyQuery() throws {
        let d = try day()
        let all = CalendarPlan.step(enabled: true, authorized: true, authorization: "", lastRead: nil, now: now,
                                    day: .success(d), configured: [], available: ["a", "b"])
        #expect(all == .read(dayId: d.id, calendars: ["a", "b"]))
        let chosen = CalendarPlan.step(enabled: true, authorized: true, authorization: "", lastRead: nil, now: now,
                                       day: .success(d), configured: ["b"], available: ["a", "b"])
        #expect(chosen == .read(dayId: d.id, calendars: ["b"]))
        let partial = CalendarPlan.step(enabled: true, authorized: true, authorization: "", lastRead: nil, now: now,
                                        day: .success(d), configured: ["b", "gone"], available: ["a", "b"])
        #expect(partial == .report("calendar: configured calendar(s) not found: gone; nothing read"))
        let whole = CalendarPlan.step(enabled: true, authorized: true, authorization: "", lastRead: nil, now: now,
                                      day: .success(d), configured: ["x", "y"], available: ["a"])
        #expect(whole == .report("calendar: configured calendar(s) not found: x, y; nothing read"))
        let none = CalendarPlan.step(enabled: true, authorized: true, authorization: "", lastRead: nil, now: now,
                                     day: .success(d), configured: [], available: [])
        #expect(none == .report("calendar: no calendars available; nothing read"))
    }
}

struct GoalsAveragesMeetings {
    @Test func aRecurringLineShowsTheEarlierDaysAverageAndAGoalToBeatResolvesAtDone() throws {
        let env = try TestEnv()
        let b = try book(env)
        try b.ensureDay(at: at("01:00:00.000"), cause: "input")
        try b.openLine(name: "🌅 Daily ritual", at: at("01:00:00.000"))
        try typing(b, at("01:00:00.000"), at("01:38:00.000"))
        try b.done("L1", at: at("01:40:00.000"))
        try b.releaseDue(now: at("23:00:01.000"))
        // the next Day
        try b.ensureDay(at: at("23:30:00.000"), cause: "input")
        try b.openLine(name: "Daily ritual", at: at("23:30:00.000"))
        try b.setGoal(line: "L1", kind: .beat, targetS: 40 * 60, at: at("23:30:00.000"))
        try typing(b, at("23:30:00.000"), at("23:50:00.000"))
        var line = try #require(try b.strip(now: at("23:52:00.000")).lines.first)
        #expect(line.average?.count == 1)
        #expect(line.average?.activeS == 2400.0)
        #expect(line.emoji == "✏️")
        #expect(line.goal?.met == nil)
        try b.done("L1", at: at("23:52:00.000"))
        line = try #require(try b.strip(now: at("23:53:00.000")).lines.first)
        #expect(line.goal?.met == true)                         // 22 minutes, under 40
    }

    @Test func aCalendarMeetingOpensAndClosesItsLineAtTheEventsInstants() throws {
        let env = try TestEnv()
        let b = try book(env)
        let runner = DayRunner(collector: env.collector, book: b)
        try b.ensureDay(at: at("03:00:00.000"), cause: "input")
        let start = at("04:30:00.000").timeIntervalSince1970, end = at("05:00:00.000").timeIntervalSince1970
        let reply = runner.command(["cmd": "events", "events": [
            ["id": "ev1", "title": "Weekly sync", "start": start, "end": end, "has_attendees": true, "has_conference_link": true],
            ["id": "ev2", "title": "Focus block", "start": start, "end": end, "has_attendees": false, "has_conference_link": false],
        ]], now: at("04:00:00.000"))
        #expect(reply["ok"] as? Bool == true)
        #expect(try b.meetings(day: "2026-10-03").map(\.event.id) == ["ev1"])  // no attendees, no link: not a meeting
        try b.tickMeetings(now: at("04:00:00.000"))
        #expect(try b.state(day: "2026-10-03").openLines.isEmpty)
        try b.tickMeetings(now: at("04:30:01.000"))
        try typing(b, at("04:30:00.000"), at("04:59:00.000"))
        var strip = try b.strip(now: at("04:40:00.000"))
        #expect(strip.lines.first?.isMeeting == true)
        #expect(strip.lines.first?.name == "Weekly sync")
        #expect(strip.lines.first?.emoji == "📞")
        #expect(strip.active == "L1")
        // Nobody answers the question past its end: it ends where the calendar has it.
        try b.tickMeetings(now: at("05:10:02.000"))
        strip = try b.strip(now: at("05:10:03.000"))
        #expect(strip.lines.first?.state == "done")
        #expect(strip.lines.first?.closedAt == end)
        #expect(strip.lines.first?.meeting?.attention == 1)
    }

    @Test func aConferenceLinkIsRecognisedInTheEventsTextAndNothingElseIsKept() {
        #expect(CalendarEvent.hasConferenceLink([nil, "https://us02web.zoom.us/j/123", nil]))
        #expect(CalendarEvent.hasConferenceLink(["Room 4", nil, "Join: https://meet.google.com/abc-defg-hij"]))
        #expect(!CalendarEvent.hasConferenceLink(["Dentist", "Main street 1", nil]))
        let e = CalendarEvent(id: "x", title: "Focus", start: 0, end: 60, hasAttendees: false, hasConferenceLink: false)
        #expect(!e.isMeeting)
        // Attendees alone make no meeting: a shared family event has them too.
        #expect(!CalendarEvent(id: "y", title: "Sync", start: 0, end: 60, hasAttendees: true, hasConferenceLink: false).isMeeting)
        #expect(CalendarEvent(id: "z", title: "Sync", start: 0, end: 60, hasAttendees: false, hasConferenceLink: true).isMeeting)
    }

    @Test func aReassignmentKeepsTheDaysTotalAndLeavesEveryObservationAsStored() throws {
        let env = try TestEnv()
        let b = try book(env)
        try b.ensureDay(at: at("03:00:00.000"), cause: "input")
        try b.openLine(name: "A", at: at("03:00:00.000"))
        try typing(b, at("03:00:00.000"), at("03:30:00.000"))
        try b.openLine(name: "B", at: at("03:20:00.000"))
        let d = try #require(try b.currentDay())
        func counts() throws -> [Int] {
            try ["presence_span", "focus", "line_action", "line"].map {
                try env.store.rows("SELECT count(*) AS n FROM \($0)").first?["n"] as? Int ?? -1
            }
        }
        let before = try b.ledger(d, now: at("03:31:00.000"))
        let rows = try counts()
        let after = try b.reassign(from: at("03:05:00.000"), to: at("03:10:00.000"), line: "L2", at: at("03:31:00.000"))
        #expect(try counts() == rows)
        #expect(after.lines.reduce(0) { $0 + $1.activeS } == before.lines.reduce(0) { $0 + $1.activeS })
        #expect(after.lines[1].activeS == before.lines[1].activeS + 300)
        #expect(after.lines[1].elapsedS >= after.lines[1].activeS)
        #expect(after.checks.overlappingIntervals == 0)
        #expect(throws: DayBook.BookError.self) {
            try b.reassign(from: at("03:05:00.000"), to: at("03:40:00.000"), line: "L2", at: at("03:31:00.000"))
        }
    }

    @Test func aManualWorkBlockLogsTimeAwayAndRefusesTimeAlreadyActive() throws {
        let env = try TestEnv()
        let b = try book(env)
        try b.ensureDay(at: at("03:00:00.000"), cause: "input")
        try b.openLine(name: "A", at: at("03:00:00.000"))
        try typing(b, at("03:00:00.000"), at("03:10:00.000"))
        #expect(throws: DayBook.BookError.self) {
            try b.addManual(name: "Paper", from: at("03:05:00.000"), to: at("03:30:00.000"), kind: "work", at: at("04:00:00.000"))
        }
        let line = try b.addManual(name: "Paper", from: at("03:20:00.000"), to: at("03:50:00.000"), kind: "work", at: at("04:00:00.000"))
        #expect(line == "2026-10-03/L2")
        try b.addManual(name: "Run", from: at("03:50:00.000"), to: at("03:55:00.000"), kind: "sports", at: at("04:00:00.000"))
        let strip = try b.strip(now: at("04:00:00.000"))
        #expect(strip.lines.map(\.activeS) == [12 * 60, 30 * 60])
        #expect(try b.sportsBlocks(day: "2026-10-03").map(\.name) == ["Run"])
        let l = try b.ledger(try #require(try b.currentDay()), now: at("04:00:00.000"))
        #expect(l.checks.excludedSecondsInElapsed == 0 && l.checks.overlappingIntervals == 0)
    }
}
