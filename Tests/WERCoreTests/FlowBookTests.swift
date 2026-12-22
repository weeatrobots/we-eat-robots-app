import Foundation
import Testing
@testable import WERCore

private let bangkok = TimeZone(identifier: "Asia/Bangkok")!
/// UTC on 2026-10-03; Bangkok is seven hours ahead, so the Day releases at 23:00 UTC.
private func at(_ s: String) -> Date { Clock.parse("2026-10-03T\(s).000Z")! }
private func secs(_ s: String) -> Double { at(s).timeIntervalSince1970 }
private let early = Clock.parse("2026-10-01T00:00:00Z")!

private func book(_ env: TestEnv, settings: [String: Any]? = nil) throws -> DayBook {
    if let settings { try JSONSerialization.data(withJSONObject: settings).write(to: env.paths.settings) }
    let b = try DayBook(store: env.store, paths: env.paths, now: early)
    b.timeZone = { bangkok }
    // This suite tests rules of Days counted in tasks, which earlier Days keep.
    b.newDayUnit = .tasks
    return b
}

/// Input every 30 seconds from `a` to `e` (inclusive), as the sampler records it.
private func typing(_ b: DayBook, _ a: String, _ e: String) throws {
    var t = at(a)
    while t <= at(e) {
        try b.recordSample(now: t, idleAny: 0, idleKey: 0, locked: false, displayAsleep: false)
        t = t.addingTimeInterval(30)
    }
}

private func input(_ b: DayBook, _ t: String) throws {
    try b.recordSample(now: at(t), idleAny: 0, idleKey: 0, locked: false, displayAsleep: false)
}

private func flow(_ b: DayBook, _ t: String) throws -> Flow { try #require(try b.strip(now: at(t)).flow) }

/// A strong threshold of two minutes and a step of one, so a test reaches the nudge in minutes.
private var quick: [String: Any] { ["policy": ["rest": ["strong_work_s": 600, "step_s": 60]]] }

struct ScriptedDay {
    /// One Day through every moment the collector names, in the spec's order, and both
    /// of Home's variants after an interval and after a break.
    @Test func aDayWalksEveryMoment() throws {
        let env = try TestEnv()
        let b = try book(env)

        // Home, the first open of the Day; ten minutes at the computer owe two.
        try typing(b, "03:00:00", "03:10:00")
        var f = try flow(b, "03:10:00")
        #expect(f.moment == .home && f.homeVariant == .firstOpen)
        #expect(abs(f.rest.dueS - 120) < 0.01 && !f.rest.strong)
        #expect(abs((f.rest.strongAt ?? 0) - (secs("03:10:00") + (1200 - 120) * 5)) < 0.01)
        #expect(f.interval == nil && f.prep.mode == .timebox && f.prep.plannedS == 1500 && f.prep.presetsS.contains(1500))
        try b.flowOpened(at: at("03:10:00"))
        #expect(try flow(b, "03:10:00").homeVariant == .plain)

        // A Timebox on a new task: running.
        let iv = try b.startInterval(mode: .timebox, minutes: 25, task: "🧠 Concept", at: at("03:10:00"))
        f = try flow(b, "03:10:01")
        #expect(f.moment == .running)
        #expect(f.interval?.id == iv.id && f.interval?.mode == .timebox && f.interval?.line == "L1")
        #expect(f.interval?.name == "Concept" && f.interval?.emoji == "🧠" && f.interval?.plannedS == 1500)
        #expect(f.tasks.map(\.id) == ["L1"] && f.prep.line == "L1")
        #expect(throws: DayBook.BookError.self) { try b.startInterval(mode: .sprint, minutes: 10, at: at("03:10:02")) }

        // Input stops at 03:20. While the gap lasts the interval keeps counting and the
        // balance stands still; no question yet.
        try typing(b, "03:10:30", "03:20:00")
        f = try flow(b, "03:25:00")
        #expect(f.moment == .running && f.presence == nil)
        #expect(abs(f.rest.dueS - 240) < 0.01)
        #expect(f.interval?.segments.last?.kind == .pending)

        // Back at 03:26: the presence question, alone until answered.
        try typing(b, "03:26:00", "03:26:30")
        f = try flow(b, "03:26:30")
        #expect(f.moment == .presence)
        let q = try #require(f.presence)
        #expect(q.from == secs("03:20:00") && q.to == secs("03:26:00"))
        #expect(q.earliestLeft == secs("03:20:00") && q.latestLeft == secs("03:25:00"))
        #expect(abs(f.rest.dueS - 246) < 0.01)                          // the gap earned nothing; the 30 s back earned 6
        #expect(throws: DayBook.BookError.self) { try b.answerPresence(gap: q.gapId, leftAt: at("03:25:30"), at: at("03:26:35")) }
        #expect(throws: DayBook.BookError.self) { try b.answerPresence(gap: q.gapId, leftAt: at("03:19:00"), at: at("03:26:35")) }
        #expect(throws: DayBook.BookError.self) { try b.answerPresence(gap: "1", at: at("03:26:35")) }
        #expect(throws: DayBook.BookError.self) { try b.finishInterval(done: true, at: at("03:26:35")) }
        try b.tickFlow(now: at("03:26:36"))
        #expect(try flow(b, "03:26:36").moment == .presence)

        // "I was still here": the gap is screen time and the interval continues.
        try b.answerPresence(gap: q.gapId, at: at("03:26:40"))
        f = try flow(b, "03:26:40")
        #expect(f.moment == .running && f.presence == nil)
        #expect(abs(f.rest.dueS - 320) < 0.01)
        #expect(f.interval?.segments.map(\.kind) == [.main])

        // The limit: the grace, then the committed break for everything due.
        try typing(b, "03:27:00", "03:35:00")
        try b.tickFlow(now: at("03:34:59"))
        #expect(try flow(b, "03:34:59").moment == .running)
        try b.tickFlow(now: at("03:35:00"))
        f = try flow(b, "03:35:10")
        #expect(f.moment == .grace && f.interval?.graceUntil == secs("03:35:45"))
        try b.tickFlow(now: at("03:35:44"))
        #expect(try flow(b, "03:35:44").moment == .grace)
        try b.tickFlow(now: at("03:35:45"))
        f = try flow(b, "03:35:46")
        #expect(f.moment == .committedBreak && f.interval == nil)
        #expect(f.lastInterval?.endedBy == "limit" && f.lastInterval?.end == secs("03:35:45"))
        let cb = try #require(f.breakNow)
        #expect(cb.kind == .committed && cb.wayOut && !cb.endAsk)
        #expect(abs(cb.dueAtStartS - 429) < 0.01 && abs(cb.plannedEnd - (secs("03:35:45") + 429)) < 0.01)
        #expect(throws: DayBook.BookError.self) { try b.endRest(wayOut: false, at: at("03:36:00")) }
        #expect(throws: DayBook.BookError.self) { try b.startInterval(mode: .sprint, minutes: 10, at: at("03:36:00")) }
        // Input does not end a committed break.
        try input(b, "03:38:00")
        try b.tickFlow(now: at("03:38:01"))
        #expect(try flow(b, "03:38:01").moment == .committedBreak)

        // It ends by itself: Home, back from a break, fully recharged.
        try b.tickFlow(now: at("03:42:53"))
        #expect(try flow(b, "03:42:53").moment == .committedBreak)
        try b.tickFlow(now: at("03:42:55"))
        f = try flow(b, "03:43:00")
        #expect(f.moment == .home && f.homeVariant == .backFromBreak && f.breakNow == nil)
        #expect(f.lastBreak?.endedBy == "timer" && (f.lastBreak?.dueAfterS ?? 1) < 0.01)
        #expect(f.rest.dueS == 0)

        // A Sprint on the same task, done early: Home after an interval, the task done.
        try typing(b, "03:44:00", "03:50:00")
        try b.startInterval(mode: .sprint, minutes: 10, line: "L1", at: at("03:44:00"))
        f = try flow(b, "03:49:00")
        #expect(f.moment == .running && f.interval?.mode == .sprint)
        #expect(abs((f.lastBreak?.extraS ?? 0) - 66) < 0.01)            // from 03:42:54 to the input at 03:44:00
        try b.finishInterval(done: true, at: at("03:50:00"))
        f = try flow(b, "03:50:01")
        #expect(f.moment == .home && f.homeVariant == .afterInterval && f.breakNow == nil)
        #expect(f.lastInterval?.endedBy == "task_done" && f.lastInterval?.mode == .sprint)
        #expect(f.tasks.first?.done == true && f.prep.line == nil && f.prep.mode == .sprint && f.prep.plannedS == 600)

        // A hundred minutes of screen time from zero: the strong nudge, outside an interval.
        try typing(b, "03:50:30", "05:24:30")
        #expect(try flow(b, "05:23:00").moment == .home)
        f = try flow(b, "05:24:30")
        #expect(f.moment == .nudge && f.rest.strong && f.rest.strongAt == nil && f.interval == nil)
        try b.keepGoingPastNudge(at: at("05:24:30"))
        #expect(try flow(b, "05:24:31").moment == .home)
        #expect(throws: DayBook.BookError.self) { try b.keepGoingPastNudge(at: at("05:24:32")) }

        // Ten minutes more due: the nudge again. Take a break: a recovery break.
        try typing(b, "05:25:00", "06:15:00")
        #expect(try flow(b, "06:14:00").moment == .home)
        #expect(try flow(b, "06:15:00").moment == .nudge)
        let rb = try b.takeRest(commit: false, at: at("06:15:00"))
        #expect(rb.kind == .recovery && abs(rb.dueAtStartS - 1812) < 0.01)
        f = try flow(b, "06:15:03")
        #expect(f.moment == .recoveryBreak && f.breakNow?.endAsk == false && f.breakNow?.wayOut == false)
        // Input during it asks "End your break?"; Continue clears the question for 3 s.
        try input(b, "06:15:20")
        #expect(try flow(b, "06:15:21").breakNow?.endAsk == true)
        try b.continueRest(at: at("06:15:22"))
        #expect(try flow(b, "06:15:23").breakNow?.endAsk == false)
        try input(b, "06:15:24")
        #expect(try flow(b, "06:15:24").breakNow?.endAsk == false)
        try input(b, "06:15:26")
        #expect(try flow(b, "06:15:26").breakNow?.endAsk == true)
        // End break: what is still due stays due.
        try b.endRest(wayOut: false, at: at("06:16:00"))
        f = try flow(b, "06:16:01")
        #expect(f.moment == .home && f.homeVariant == .backFromBreak)
        #expect(f.lastBreak?.endedBy == "user" && abs((f.lastBreak?.dueAfterS ?? 0) - 1752) < 0.01)
        #expect(abs(f.rest.dueS - 1752.2) < 0.01)

        // The Day so far.
        #expect(f.today.intervals == 2 && abs(f.today.intervalS - (1545 + 360)) < 0.01)
        #expect(Set(f.dayLine.map(\.kind)) == [.interval, .rest, .away, .screen])
        #expect(f.dayLine.filter { $0.kind == .interval }.map(\.mode) == [.timebox, .sprint])
        #expect(f.dayLine.first { $0.kind == .rest }?.cleared == 1)
        #expect(abs((f.dayLine.last { $0.kind == .rest }?.cleared ?? 0) - 60.0 / 1812) < 0.001)
        #expect(abs(f.today.restTakenS - (429 + 60)) < 0.01 && f.today.extraRestS == 66)
        #expect(f.today.dayStart == secs("03:00:00"))
        #expect(zip(f.dayLine, f.dayLine.dropFirst()).allSatisfy { $0.end <= $1.start + 0.001 })
    }

    @Test func theHardStopsLockComesBeforeEveryOtherMoment() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:20:00")
        _ = try b.setStop(mode: .hard, finish: "10:05", at: at("03:01:00"))      // 03:05 UTC; the lock comes at the finish
        try b.startInterval(mode: .sprint, minutes: 30, at: at("03:02:00"))
        var early = try flow(b, "03:04:00")
        #expect(early.moment == .running && early.finish.warning && early.finish.lockAt == secs("03:05:00"))
        early = try flow(b, "03:05:00")
        #expect(early.moment == .lock)
        let f = try flow(b, "03:16:00")
        #expect(f.moment == .lock)
        #expect(f.finish.at == secs("03:05:00") && f.finish.mode == "hard" && !f.finish.needsSetting)
        #expect(throws: DayBook.BookError.self) { try b.takeRest(commit: false, at: at("03:16:00")) }
    }

    /// The lock ends a running interval at the lock, and coming back asks nothing (backlog 096).
    @Test func theHardStopsLockEndsTheIntervalWithNoQuestionAfter() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:04:30")
        _ = try b.setStop(mode: .hard, finish: "10:05", at: at("03:01:00"))
        try b.startInterval(mode: .sprint, minutes: 30, at: at("03:02:00"))
        try b.tickFlow(now: at("03:04:59"))
        #expect(try flow(b, "03:04:59").interval != nil)
        try b.tickFlow(now: at("03:05:01"))
        let iv = try #require(try b.intervals(day: "2026-10-03").last)
        #expect(iv.end == secs("03:05:00") && iv.endedBy == "hard_stop")
        // Back at the Mac twenty minutes later: no presence question, nothing running.
        try typing(b, "03:25:00", "03:26:00")
        let f = try flow(b, "03:26:00")
        #expect(f.moment != .presence && f.interval == nil)
    }
}

struct TimeboxEnds {
    /// Break in a Timebox, before any nudge, is End: the Timebox ends into its committed break.
    @Test func breakEndsATimeboxIntoItsCommittedBreak() throws {
        let env = try TestEnv()
        let b = try book(env, settings: quick)
        try typing(b, "03:00:00", "03:08:00")
        let iv = try b.startInterval(mode: .timebox, minutes: 25, at: at("03:05:00"))
        let br = try b.takeRest(commit: false, at: at("03:08:00"))
        #expect(br.kind == .committed && br.dueAtStartS >= 1)
        let ended = try #require(try b.intervals(day: "2026-10-03").last)
        #expect(ended.id == iv.id && ended.end == secs("03:08:00") && ended.endedBy == "break")
        #expect(try flow(b, "03:08:01").moment == .committedBreak)
    }

    @Test func theStrongNudgeEndsATimeboxIntoItsCommittedBreakAndTheWayOutLeavesIt() throws {
        let env = try TestEnv()
        let b = try book(env, settings: quick)
        try typing(b, "03:00:00", "03:10:00")
        try b.startInterval(mode: .timebox, minutes: 25, at: at("03:05:00"))
        var f = try flow(b, "03:10:00")
        #expect(f.moment == .nudge && f.interval != nil && f.rest.strongS == 120)
        // Keep going: the next nudge a step higher, at three minutes due.
        try b.keepGoingPastNudge(at: at("03:10:00"))
        try typing(b, "03:10:30", "03:15:00")
        #expect(try flow(b, "03:14:30").moment == .running)
        f = try flow(b, "03:15:00")
        #expect(f.moment == .nudge)
        // Take a break in a Timebox is the committed break, whatever was asked for.
        let br = try b.takeRest(commit: false, at: at("03:15:00"))
        #expect(br.kind == .committed && abs(br.dueAtStartS - 180) < 0.01)
        f = try flow(b, "03:15:01")
        #expect(f.moment == .committedBreak && f.lastInterval?.endedBy == "break")
        // The way out, when the setting offers it.
        try b.settingsSet(key: "rest.way_out", value: false)
        #expect(try flow(b, "03:15:02").breakNow?.wayOut == false)
        #expect(throws: DayBook.BookError.self) { try b.endRest(wayOut: true, at: at("03:15:10")) }
        try b.settingsSet(key: "rest.way_out", value: true)
        try b.endRest(wayOut: true, at: at("03:15:30"))
        f = try flow(b, "03:15:31")
        // 150 s still due: strong, but under the level the Keep going set (180), so no nudge yet.
        #expect(f.moment == .home && f.homeVariant == .backFromBreak && f.rest.strong)
        #expect(f.lastBreak?.endedBy == "way_out" && abs((f.lastBreak?.dueAfterS ?? 0) - 150) < 0.01)
        #expect(env.count("SELECT count(*) FROM rest_break WHERE way_out = 1") == 1)
    }

    @Test func theCalendarSettingIsReadAndWrittenBesideThePolicy() throws {
        let env = try TestEnv()
        let b = try book(env)
        #expect(try b.settingsGet()["calendar.enabled"] as? Bool == false)
        try b.settingsSet(key: "calendar.enabled", value: true)
        #expect(try b.settingsGet()["calendar.enabled"] as? Bool == true)
        #expect(try Settings.load(b.paths).calendarEnabled)
        try b.settingsSet(key: "calendar.enabled", value: "off")
        #expect(try Settings.load(b.paths).calendarEnabled == false)
        #expect(throws: DayBook.BookError.self) { try b.settingsSet(key: "calendar.enabled", value: "maybe") }
        // The policy beside it is untouched.
        #expect(try b.settingsGet()["rest.way_out"] as? Bool != nil)
    }

    @Test func theDayStartIsASettingThatMovesTheRelease() throws {
        let env = try TestEnv()
        let b = try book(env)
        #expect(try b.settingsGet()["day.release"] as? String == "06:00")
        try b.settingsSet(key: "day.release", value: "04:30")
        #expect(try b.settingsGet()["day.release"] as? String == "04:30")
        let p = try Settings.load(b.paths).policy
        #expect(p.releaseHour == 4 && p.releaseMinute == 30)
        let tz = TimeZone(identifier: "Asia/Bangkok")!
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        let evening = cal.date(from: DateComponents(year: 2026, month: 11, day: 22, hour: 21))!
        #expect(try p.release(after: evening, tz: tz) == cal.date(from: DateComponents(year: 2026, month: 11, day: 23, hour: 4, minute: 30)))
        #expect(throws: DayBook.BookError.self) { try b.settingsSet(key: "day.release", value: "25:00") }
        #expect(throws: DayBook.BookError.self) { try b.settingsSet(key: "day.release", value: 4) }
        #expect(try b.settingsGet()["day.release"] as? String == "04:30")
    }

    @Test func taskDoneAndEndBothEndATimeboxIntoItsCommittedBreak() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:10:00")
        try b.startInterval(mode: .timebox, minutes: 25, task: "Draft", at: at("03:05:00"))
        try b.finishInterval(done: true, at: at("03:10:00"))
        var f = try flow(b, "03:10:01")
        #expect(f.moment == .committedBreak && abs((f.breakNow?.dueAtStartS ?? 0) - 120) < 0.01)
        #expect(f.lastInterval?.endedBy == "task_done" && f.tasks.first?.done == true)
        try b.tickFlow(now: at("03:12:01"))
        // End, during the grace too.
        try typing(b, "03:13:00", "03:20:00")
        try b.startInterval(mode: .timebox, minutes: 5, at: at("03:13:00"))
        try b.tickFlow(now: at("03:18:00"))
        #expect(try flow(b, "03:18:01").moment == .grace)
        try b.graceNow(at: at("03:18:10"))
        f = try flow(b, "03:18:11")
        #expect(f.moment == .committedBreak && f.lastInterval?.endedBy == "limit" && f.lastInterval?.end == secs("03:18:10"))
        #expect(throws: DayBook.BookError.self) { try b.graceNow(at: at("03:18:12")) }
    }

    @Test func aLimitDuringAGapEndsTheIntervalAtTheLastInputWithNoGrace() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:12:00")
        try b.startInterval(mode: .timebox, minutes: 10, at: at("03:05:00"))
        try b.tickFlow(now: at("03:15:00"))                              // the limit; nobody there since 03:12
        let f = try flow(b, "03:15:01")
        #expect(f.moment == .home && f.homeVariant == .afterInterval)
        #expect(f.lastInterval?.endedBy == "departure" && f.lastInterval?.end == secs("03:12:00"))
        #expect(env.count("SELECT count(*) FROM interval WHERE grace_until IS NOT NULL") == 0)
        // 144 s were due at 03:12 and three minutes away repaid them: the committed break of zero length is skipped.
        #expect(f.breakNow == nil && f.lastBreak == nil && f.rest.dueS == 0)
    }

    @Test func leavingDoesNotEscapeATimeboxsBreak() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:30:00")
        try b.startInterval(mode: .timebox, minutes: 25, at: at("03:20:00"))
        try typing(b, "03:33:00", "03:33:00")                            // back after three minutes
        var f = try flow(b, "03:33:05")
        #expect(f.moment == .presence)
        let q = try #require(f.presence)
        try b.answerPresence(gap: q.gapId, leftAt: at("03:31:00"), at: at("03:33:10"))
        f = try flow(b, "03:33:11")
        #expect(f.lastInterval?.endedBy == "departure" && f.lastInterval?.end == secs("03:31:00"))
        // 31 minutes of screen time owed 372 s; two minutes away repaid 120; ten seconds back earned 2.
        #expect(f.moment == .committedBreak && abs((f.breakNow?.dueAtStartS ?? 0) - 254) < 0.01)
    }
}

struct SprintEnds {
    @Test func leftAtEndsASprintThereAndTheTimeAwayIsRest() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:10:00")
        try b.startInterval(mode: .sprint, minutes: 20, at: at("03:05:00"))
        try input(b, "03:20:00")
        var f = try flow(b, "03:20:00")
        #expect(f.moment == .presence && f.presence?.from == secs("03:10:00") && f.presence?.to == secs("03:20:00"))
        try b.answerPresence(gap: try #require(f.presence).gapId, leftAt: at("03:12:00"), at: at("03:20:05"))
        f = try flow(b, "03:20:05")
        #expect(f.moment == .home && f.homeVariant == .afterInterval && f.breakNow == nil)
        #expect(f.lastInterval?.endedBy == "departure" && f.lastInterval?.end == secs("03:12:00"))
        #expect(f.lastInterval?.line == nil && f.lastInterval?.name == nil)
        // Twelve minutes owed 144 s; eight away repaid them; five seconds back earned one.
        #expect(abs(f.rest.dueS - 1) < 0.01)
        #expect(f.dayLine.contains { $0.kind == .away && $0.start == secs("03:12:00") && $0.end == secs("03:20:00") && $0.cleared == 1 })
    }

    @Test func aRecoveryBreakEndsARunningSprintAndCommitLocksInTheBalance() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:10:00")
        try b.startInterval(mode: .sprint, minutes: 20, at: at("03:05:00"))
        try b.takeRest(commit: false, at: at("03:10:00"))
        var f = try flow(b, "03:10:01")
        #expect(f.moment == .recoveryBreak && f.lastInterval?.endedBy == "break" && f.interval == nil)
        #expect(throws: DayBook.BookError.self) { try b.takeRest(commit: true, at: at("03:10:02")) }
        try b.tickFlow(now: at("03:12:00"))                              // 120 s due: it ends by itself
        f = try flow(b, "03:12:01")
        #expect(f.moment == .home && f.lastBreak?.endedBy == "timer")
        // Commit to the full break, by choice.
        try typing(b, "03:13:00", "03:18:00")
        let c = try b.takeRest(commit: true, at: at("03:18:00"))
        #expect(c.kind == .committed && abs(c.dueAtStartS - 60) < 0.01)
        #expect(try flow(b, "03:18:01").moment == .committedBreak)
    }

    @Test func withNothingDueARecoveryBreakIsOpenEndedAndACommittedOneIsRefused() throws {
        let env = try TestEnv()
        let b = try book(env)
        try input(b, "03:00:00")
        #expect(throws: DayBook.BookError.self) { try b.takeRest(commit: true, at: at("03:00:00")) }
        let br = try b.takeRest(commit: false, at: at("03:00:00"))
        #expect(br.openEnded && br.plannedEnd == br.start)
        try input(b, "03:00:20")
        try b.tickFlow(now: at("03:00:21"))
        #expect(try flow(b, "03:00:21").moment == .recoveryBreak)         // input inside the first minute
        try b.tickFlow(now: at("03:01:20"))
        #expect(try flow(b, "03:01:20").moment == .recoveryBreak)
        try input(b, "03:01:30")
        try b.tickFlow(now: at("03:01:31"))
        let f = try flow(b, "03:01:31")
        #expect(f.moment == .home && f.homeVariant == .backFromBreak)
        #expect(f.lastBreak?.endedBy == "input" && f.lastBreak?.end == secs("03:01:30") && f.lastBreak?.extraS == 90)
    }
}

struct TasksAndBots {
    /// A session with a task of its own, as the collector stores it, and a prompt typed into it.
    private func prompt(_ env: TestEnv, _ b: DayBook, session: String, title: String, at t: String) throws {
        try env.store.run("""
            INSERT OR IGNORE INTO session(id, config_dir, cwd, entrypoint, title, title_source, first_seen, provenance)
            VALUES (?,?,?,'cli',?,'hook',?,'hook')
            """, [.text(session), .text(env.personal.path), .text(env.repo.path), .text(title), .text(Clock.iso(at(t)))])
        try env.store.run("INSERT INTO prompt(uuid, session_id, ts, kind, provenance) VALUES (?,?,?,'human','hook')",
                          [.text(UUID().uuidString), .text(session), .text(Clock.iso(at(t)))])
        try b.handlePrompts { _ in [] }
    }

    @Test func aPromptToAnotherTasksSessionInsideAnIntervalShowsAsABranch() throws {
        let env = try TestEnv()
        let b = try book(env)
        b.newDayAttribution = .intervalFirst                                       // a Day opened before `last_visit`
        try typing(b, "03:00:00", "03:20:00")
        try prompt(env, b, session: "s1", title: "🔧 Beta", at: "03:00:10")
        try b.startInterval(mode: .timebox, minutes: 25, task: "📝 Alpha", at: at("03:00:30"))
        // The session in front without a prompt in the interval moves no time.
        try b.recordFocus(at: at("03:02:00"), bundleId: "claude", session: "s1", resolution: FocusResolution.latestPrompt)
        var f = try flow(b, "03:04:00")
        #expect(f.interval?.branches.isEmpty == true && abs((f.interval?.onTaskS ?? 0) - 210) < 0.01)
        // A prompt typed into it does, until another app comes to the front.
        try prompt(env, b, session: "s1", title: "🔧 Beta", at: "03:05:00")
        try b.recordFocus(at: at("03:07:00"), bundleId: "browser", session: nil, resolution: FocusResolution.nonSessionApp)
        f = try flow(b, "03:10:00")
        let iv = try #require(f.interval)
        #expect(iv.segments.map(\.kind) == [.main, .branch, .main])
        #expect(iv.branches.count == 1)
        #expect(iv.branches.first?.line == "L1" && iv.branches.first?.name == "Beta" && iv.branches.first?.emoji == "🔧")
        #expect(iv.branches.first?.start == secs("03:05:00") && iv.branches.first?.end == secs("03:07:00"))
        #expect(abs(iv.elsewhereS - 120) < 0.01 && abs(iv.onTaskS - 450) < 0.01)
        #expect(f.tasks.map(\.id) == ["L1", "L2"] && f.tasks.map(\.name) == ["Beta", "Alpha"])
        #expect(f.tasks[0].spans == [Span(secs("03:05:00"), secs("03:07:00"))])
        #expect(abs(f.tasks[1].totalS - 450) < 0.01)
        try b.finishInterval(done: false, at: at("03:10:00"))
        #expect(try flow(b, "03:10:01").lastInterval?.endedBy == "end")
    }

    /// Under `last_visit` (backlog 127) the browser after the prompt stays on the
    /// visited session: the branch runs on, the focus drops, and the session's lane holds it.
    @Test func underLastVisitTheBrowserAfterAPromptStaysOnTheBranch() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:20:00")
        try prompt(env, b, session: "s1", title: "🔧 Beta", at: "03:00:10")
        try b.startInterval(mode: .timebox, minutes: 25, task: "📝 Alpha", at: at("03:00:30"))
        #expect(try b.currentDay()?.policy.attribution == .lastVisit)
        try b.recordFocus(at: at("03:02:00"), bundleId: "claude", session: "s1", resolution: FocusResolution.latestPrompt)
        try prompt(env, b, session: "s1", title: "🔧 Beta", at: "03:05:00")
        try b.recordFocus(at: at("03:07:00"), bundleId: "browser", session: nil, resolution: FocusResolution.nonSessionApp)
        let f = try flow(b, "03:10:00")
        let iv = try #require(f.interval)
        #expect(iv.segments.map(\.kind) == [.main, .branch])
        #expect(iv.branches.first?.line == "L1" && iv.branches.first?.start == secs("03:05:00")
                && iv.branches.first?.end == secs("03:10:00"))
        #expect(abs(iv.elsewhereS - 300) < 0.01 && abs(iv.onTaskS - 270) < 0.01)
        #expect(f.tasks[0].spans == [Span(secs("03:05:00"), secs("03:10:00"))])
        let lane = try #require(iv.lanes.first { $0.line == "L1" })
        #expect(lane.spans == [Span(secs("03:05:00"), secs("03:10:00"))] && abs(lane.totalS - 300) < 0.01 && lane.live)
    }

    @Test func theBotsAreTurnsInProgressPerSession() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:10:00")
        func event(_ id: String, _ kind: String, _ sid: String, _ t: String) throws {
            try env.store.run("INSERT INTO event(id, ts, kind, session_id, provenance, received_at) VALUES (?,?,?,?,'hook',?)",
                              [.text(id), .text(Clock.iso(at(t))), .text(kind), .text(sid), .text(Clock.iso(at(t)))])
        }
        try event("e1", "UserPromptSubmit", "S1", "03:01:00")
        try event("e2", "Stop", "S1", "03:03:00")
        try event("e3", "UserPromptSubmit", "S2", "03:02:00")
        try event("e4", "UserPromptSubmit", "S3", "03:04:00")
        try event("e5", "Stop", "S3", "03:05:00")
        try env.store.run("INSERT INTO registry(pid, session_id, bridge, seen_at) VALUES (7, 'S2', 0, 'x')")
        let f = try flow(b, "03:10:00")
        #expect(f.bots.running == 1 && f.bots.peakToday == 2 && f.bots.peakAt == secs("03:02:00"))
        // The run model's merged spans stay what they were.
        let merged = try b.agentSpans(from: Clock.iso(at("03:00:00")), to: Clock.iso(at("03:10:00")))
        #expect(merged == [Span(secs("03:01:00"), secs("03:10:00"))])
    }
}

struct DayBoundaries {
    @Test func theReleaseResolvesAnOpenQuestionAsLeftAndEndsTheInterval() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "22:40:00", "22:50:00")
        try b.startInterval(mode: .sprint, minutes: 30, at: at("22:45:00"))
        let d = try #require(try b.currentDay())
        try b.releaseDue(now: at("23:00:01"))
        let iv = try #require(try b.intervals(day: d.id).last)
        #expect(iv.endedBy == "departure" && iv.end == secs("22:50:00"))
        let a = try env.store.rows("SELECT * FROM presence_answer")
        #expect(a.count == 1 && a.first?["answer"] as? String == "left" && a.first?["origin"] as? String == "release")
    }

    @Test func theReleaseEndsARunningIntervalAndARunningBreak() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "22:40:00", "22:59:30")
        try b.startInterval(mode: .timebox, minutes: 60, at: at("22:45:00"))
        let d = try #require(try b.currentDay())
        try b.releaseDue(now: at("23:00:01"))
        let iv = try #require(try b.intervals(day: d.id).last)
        #expect(iv.endedBy == "release" && iv.end == secs("23:00:00"))
        // It carries on into the next Day for the rest of its hour (103).
        let next = try #require(try b.currentDay())
        let carried = try #require(try b.intervals(day: next.id).last)
        #expect(next.id != d.id && carried.end == nil && carried.mode == .timebox && carried.line == nil)
        #expect(carried.start == secs("23:00:00") && abs(carried.plannedS - 45 * 60) < 0.01)

        let env2 = try TestEnv()
        let b2 = try book(env2)
        try typing(b2, "22:00:00", "22:55:00")
        try b2.takeRest(commit: false, at: at("22:55:00"))               // 660 s due: it would end at 23:06
        let d2 = try #require(try b2.currentDay())
        try b2.releaseDue(now: at("23:00:01"))
        let br = try #require(try b2.flowBreaks(day: d2.id).last)
        #expect(br.endedBy == "release" && br.end == secs("23:00:00"))
    }

    @Test func aSprintRunningAtTheReleaseCarriesOnOnItsTask() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "22:30:00", "22:59:30")
        try b.startInterval(mode: .sprint, minutes: 50, task: "Tutorial", at: at("22:36:30"))
        let d = try #require(try b.currentDay())
        try b.releaseDue(now: at("23:00:01"))
        let old = try #require(try b.intervals(day: d.id).last)
        #expect(old.endedBy == "release" && old.end == secs("23:00:00"))
        let next = try #require(try b.currentDay())
        let iv = try #require(try b.intervals(day: next.id).last)
        // The rest of the fifty minutes, so it ends at 23:26:30 as it would have.
        #expect(next.id != d.id && iv.end == nil && iv.mode == .sprint && iv.start == secs("23:00:00"))
        #expect(abs(iv.plannedS - 1590) < 0.01)
        let oldTask = try b.taskOfLine(try #require(old.line))
        let newTask = try b.taskOfLine(try #require(iv.line))
        #expect(oldTask != nil && newTask == oldTask)
        try typing(b, "23:00:01", "23:02:00")
        #expect(try flow(b, "23:02:00").moment == .running)
    }

    @Test func anIntervalPastItsEndOrProcessedLateIsNotCarried() throws {
        // A Sprint already over its target at the release ends there.
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "22:00:00", "22:59:30")
        try b.startInterval(mode: .sprint, minutes: 30, at: at("22:20:00"))
        try b.releaseDue(now: at("23:00:01"))
        let running = try b.currentDay().map { try b.intervals(day: $0.id) } ?? []
        #expect(running.isEmpty)

        // The collector was down across the release and past the planned end.
        let env2 = try TestEnv()
        let b2 = try book(env2)
        try typing(b2, "22:30:00", "22:59:30")
        try b2.startInterval(mode: .sprint, minutes: 50, at: at("22:36:30"))
        try b2.releaseDue(now: at("23:40:00"))
        let running2 = try b2.currentDay().map { try b2.intervals(day: $0.id) } ?? []
        #expect(running2.isEmpty)
    }

    @Test func aDayOpensWithWhatThePreviousOneLeftLessTheTimeBetween() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "22:00:00", "22:59:30")
        #expect(abs(try flow(b, "22:59:59").rest.dueS - 719.8) < 0.01)
        try b.releaseDue(now: at("23:00:30"))
        // No Day is open: Home, with the balance as it stands now.
        let none = try flow(b, "23:00:30")
        #expect(none.moment == .home && none.homeVariant == .firstOpen && abs(none.rest.dueS - 690) < 0.01)
        try typing(b, "23:00:30", "23:02:00")
        let f = try flow(b, "23:02:00")
        #expect(abs(f.rest.dueS - (690 + 18)) < 0.01)
        #expect(f.homeVariant == .firstOpen && f.today.intervals == 0)
        // A night away is rest: nothing is carried.
        let env2 = try TestEnv()
        let b2 = try book(env2)
        try typing(b2, "22:00:00", "22:30:00")
        try b2.releaseDue(now: at("23:00:01"))
        try b2.recordSample(now: Clock.parse("2026-10-04T02:00:00Z")!, idleAny: 0, idleKey: 0, locked: false, displayAsleep: false)
        #expect(try #require(try b2.strip(now: Clock.parse("2026-10-04T02:00:00Z")!).flow).rest.dueS == 0)
    }
}

struct FlowCommands {
    @Test func theSocketCommandsDriveAnIntervalAndTheOldBreakCommandNamesTheNewOne() throws {
        let env = try TestEnv()
        let b = try book(env)
        let runner = DayRunner(collector: env.collector, book: b)
        try typing(b, "03:00:00", "03:10:00")
        func cmd(_ obj: [String: Any], _ t: String) -> [String: Any] { runner.command(obj, now: at(t)) }
        #expect((cmd(["cmd": "break", "action": "take"], "03:10:00")["error"] as? String)?.contains("rest take") == true)
        #expect(cmd(["cmd": "interval", "action": "start", "mode": "box", "minutes": 25], "03:10:00")["error"] != nil)
        let started = cmd(["cmd": "interval", "action": "start", "mode": "sprint", "minutes": 20, "task": "Notes"], "03:10:00")
        #expect(started["ok"] as? Bool == true && started["line"] as? String == "L1")
        #expect(cmd(["cmd": "flow"], "03:10:01")["moment"] as? String == "running")
        #expect(cmd(["cmd": "flow"], "03:10:01")["home_variant"] as? String == "first_open")
        #expect(cmd(["cmd": "flow", "action": "opened"], "03:10:02")["ok"] as? Bool == true)
        // A gap, then "left at" as a local clock time of the Day's zone.
        try input(b, "03:20:00")
        let gap = try #require((cmd(["cmd": "flow"], "03:20:01")["presence"] as? [String: Any])?["gap_id"] as? String)
        #expect(cmd(["cmd": "presence", "action": "left", "gap": gap, "at": "10:25:00"], "03:20:02")["error"] != nil)   // out of bounds
        #expect(cmd(["cmd": "presence", "action": "left", "gap": gap, "at": "10:15:30"], "03:20:02")["ok"] as? Bool == true)
        let after = cmd(["cmd": "flow"], "03:20:03")
        #expect(after["moment"] as? String == "home" && after["home_variant"] as? String == "after_interval")
        #expect((after["last_interval"] as? [String: Any])?["end"] as? Double == secs("03:15:30"))
        // Rest, and the settings the Settings window shows.
        #expect(cmd(["cmd": "rest", "action": "keep"], "03:20:04")["error"] as? String == "no nudge is raised")
        #expect(cmd(["cmd": "rest", "action": "take", "commit": false], "03:20:05")["ok"] as? Bool == true)
        #expect(cmd(["cmd": "rest", "action": "end"], "03:20:30")["ok"] as? Bool == true)
        let set = cmd(["cmd": "settings", "action": "set", "key": "rest.grace_s", "value": 30], "03:21:00")
        #expect((set["settings"] as? [String: Any])?["rest.grace_s"] as? Double == 30)
        #expect(cmd(["cmd": "settings", "action": "set", "key": "rest.grace_s", "value": 9000], "03:21:00")["error"] != nil)
        #expect(cmd(["cmd": "settings", "action": "set", "key": "rest.ratio", "value": 4], "03:21:00")["error"] != nil)
        let got = try #require(cmd(["cmd": "settings", "action": "get"], "03:21:00")["settings"] as? [String: Any])
        #expect(got["rest.way_out"] as? Bool == true && got["end_of_day.default_finish"] as? String == "18:00")
        // The grace length is read live: it applies to the Day that is already open.
        #expect(cmd(["cmd": "interval", "action": "start", "mode": "timebox", "minutes": 1], "03:22:00")["ok"] as? Bool == true)
        try typing(b, "03:22:00", "03:23:00")
        try b.tickFlow(now: at("03:23:00"))
        #expect(try flow(b, "03:23:01").interval?.graceUntil == secs("03:23:30"))
    }

    @Test func intervalStartTakesAnEarlierStartFromTheCommand() throws {
        let env = try TestEnv()
        let b = try book(env)
        let runner = DayRunner(collector: env.collector, book: b)
        try typing(b, "03:00:00", "03:10:00")
        func cmd(_ obj: [String: Any], _ t: String) -> [String: Any] { runner.command(obj, now: at(t)) }
        let start: [String: Any] = ["cmd": "interval", "action": "start", "mode": "sprint", "minutes": 25, "task": "Notes"]
        // An unreadable time is refused, not read as now.
        #expect((cmd(start.merging(["from": "soon"]) { $1 }, "03:10:00")["error"] as? String)?.contains("from") == true)
        #expect(cmd(start.merging(["from": "2026-10-03T03:04:00Z"]) { $1 }, "03:10:00")["ok"] as? Bool == true)
        #expect(try flow(b, "03:10:01").interval?.start == secs("03:04:00"))
    }

    /// The Day opened in the Chatham Islands (13:45 ahead of UTC on this date), a zone the
    /// Mac that runs the test is not in, so a time read in the Mac's zone would miss.
    @Test func aTypedTimeIsReadInTheDaysZoneAndNotTheMacs() throws {
        let env = try TestEnv()
        let b = try book(env)
        b.timeZone = { TimeZone(identifier: "Pacific/Chatham")! }
        let runner = DayRunner(collector: env.collector, book: b)
        try typing(b, "03:00:00", "03:10:00")
        func cmd(_ obj: [String: Any], _ t: String) -> [String: Any] { runner.command(obj, now: at(t)) }
        #expect(cmd(["cmd": "interval", "action": "start", "mode": "sprint", "minutes": 25, "task": "Notes", "from": "16:49"],
                    "03:10:00")["ok"] as? Bool == true)
        #expect(try flow(b, "03:10:01").interval?.start == secs("03:04:00"))

        #expect(cmd(["cmd": "block", "from": "16:50", "to": "16:52", "line": "L1"], "03:10:02")["error"] == nil)
        let moved = try #require(try env.store.rows("SELECT start_at, end_at FROM reassign").first)
        #expect(moved["start_at"] as? String == Clock.iso(at("03:05:00")) && moved["end_at"] as? String == Clock.iso(at("03:07:00")))

        #expect(cmd(["cmd": "add", "from": "16:46", "to": "16:48", "name": "Stretching", "kind": "sports"], "03:10:03")["error"] == nil)
        let added = try #require(try env.store.rows("SELECT start_at, end_at FROM manual_block").first)
        #expect(added["start_at"] as? String == Clock.iso(at("03:01:00")) && added["end_at"] as? String == Clock.iso(at("03:03:00")))

        #expect((cmd(["cmd": "block", "from": "soon", "to": "16:52", "line": "L1"], "03:10:04")["error"] as? String)?.contains("HH:MM") == true)
    }

    @Test func theTickRunsTheFlowAndNoLongerStartsTheRunModelsBreaks() throws {
        let env = try TestEnv()
        let b = try book(env, settings: ["policy": ["breaks": ["strict": true]]])
        let runner = DayRunner(collector: env.collector, book: b)
        func tick(_ t: Date) -> [String] {
            runner.tick(.init(now: t, idleAny: 0, idleKey: 0, locked: false, displayAsleep: false, frontmost: nil))
        }
        var t = at("03:00:00")
        #expect(tick(t).isEmpty)
        try b.startInterval(mode: .timebox, minutes: 1, task: "Tick", at: t)
        while t < at("03:02:30") {
            t = t.addingTimeInterval(5)
            #expect(tick(t).isEmpty)
        }
        // The Timebox reached its limit, its grace ran out, and its committed break ended by itself (21 s were due).
        let d = try #require(try b.currentDay())
        #expect(try b.intervals(day: d.id).map(\.endedBy) == ["limit"])
        #expect(try b.flowBreaks(day: d.id).map(\.endedBy) == ["timer"])
        // A strict break of the run model would have started at 25 minutes of work; none does.
        try b.startInterval(mode: .sprint, minutes: 30, line: "L1", at: at("03:02:35"))
        while t < at("03:30:00") {
            t = t.addingTimeInterval(30)
            #expect(tick(t).isEmpty)
        }
        #expect(env.count("SELECT count(*) FROM rest_break WHERE kind IS NULL") == 0)
        #expect(try flow(b, "03:30:00").moment == .running)
    }
}

struct SchemaFive {
    @Test func aSchemaFourStoreGainsTheIntervalTablesAndKeepsItsBreaks() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("mig5-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("store.sqlite")
        do {
            let old = try Store(url: url, readOnly: false)
            try old.exec("""
                DROP TABLE interval; DROP TABLE presence_answer; DROP TABLE nudge_answer; DROP TABLE flow_open;
                DROP TABLE rest_break; CREATE TABLE rest_break(
                    id INTEGER PRIMARY KEY AUTOINCREMENT, day_id TEXT NOT NULL, start_at TEXT NOT NULL, planned_end_at TEXT NOT NULL,
                    end_at TEXT, strict INTEGER NOT NULL, cover INTEGER NOT NULL, ended_by TEXT, origin TEXT NOT NULL);
                PRAGMA user_version = 4;
                """)
            try old.run("""
                INSERT INTO rest_break(day_id, start_at, planned_end_at, end_at, strict, cover, ended_by, origin)
                VALUES ('2026-10-03', '2026-10-03T03:25:00.000Z', '2026-10-03T03:30:00.000Z', '2026-10-03T03:30:00.000Z', 0, 1, 'timer', 'manual')
                """)
            try old.run("""
                INSERT INTO day(id, label, tz, opened_at, opened_by, release_at, released_at, policy)
                VALUES ('2026-10-03', '2026-10-03', 'Asia/Bangkok', '2026-10-03T03:00:00.000Z', 'input', '2026-10-03T23:00:00.000Z',
                        '2026-10-03T23:00:00.000Z', '{"present_s":120,"breaks":{"preset":"pomodoro"}}')
                """)
        }
        let store = try Store(url: url)
        #expect((try store.rows("PRAGMA user_version")).first?["user_version"] as? Int == Store.schemaVersion)
        let cols = try store.rows("PRAGMA table_info(rest_break)").compactMap { $0["name"] as? String }
        #expect(Set(["kind", "due_at_start_s", "way_out", "continue_at"]).isSubset(of: Set(cols)))
        let rows = try store.rows("SELECT * FROM rest_break")
        #expect(rows.count == 1 && rows.first?["ended_by"] as? String == "timer" && rows.first?["kind"] == nil)
        for t in ["interval", "presence_answer", "nudge_answer", "flow_open"] {
            #expect(try store.rows("SELECT count(*) AS n FROM \(t)").first?["n"] as? Int == 0)
        }
        // The stored Day reads under the interval model: its break is rest, none of it a flow break.
        let paths = Paths(base: dir)
        let b = try DayBook(store: store, paths: paths, now: early)
        let d = try #require(try b.day(id: "2026-10-03"))
        #expect(d.policy.rest == RestPolicy())
        #expect(d.policy.attribution == .focus)                          // a released Day keeps the rule it was counted under
        #expect(try b.breaks(day: d.id).count == 1 && b.flowBreaks(day: d.id).isEmpty)
        // Opening it again changes nothing.
        let again = try Store(url: url)
        #expect(try again.rows("SELECT count(*) AS n FROM rest_break").first?["n"] as? Int == 1)
    }
}
