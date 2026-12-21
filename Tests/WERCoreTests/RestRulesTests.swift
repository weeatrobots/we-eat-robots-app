import Foundation
import Testing
@testable import WERCore

/// Seconds from a test origin; every span here is Present and active unless noted.
private func s(_ a: Double, _ b: Double) -> Span { Span(a, b) }

private func compute(active: [Span], present: [Span]? = nil, now: Double, breaks: [BreakRecord] = [],
                     meetings: [MeetingWindow] = [], keep: [Double] = [], policy: BreakPolicy = BreakPolicy())
    -> (runs: [RunResult], now: RunNow) {
    Runs.compute(.init(window: Span(0, now), now: now, active: active, present: SpanSet(present ?? active),
                       breaks: breaks, meetings: meetings, keepGoing: keep, policy: policy))
}

struct RunsAndBreaks {
    @Test func theBreakFallsDueAtExactlyTheWorkLength() {
        let before = compute(active: [s(0, 1499)], now: 1499)
        #expect(before.now.state == .running)
        #expect(before.now.toBreakS == 1)
        let at = compute(active: [s(0, 1500)], now: 1500)
        #expect(at.now.state == .due)
        #expect(at.now.run?.dueAt == 1500)
        #expect(at.now.run?.earnedS == 300)
        #expect(Runs.breakLength(at.now, policy: BreakPolicy()) == 300)
    }

    @Test func awayPaysTheBreakDownMinuteForMinute() {
        // 25 minutes of work with 2 minutes Away in it: 3 minutes left to take.
        let r = compute(active: [s(0, 1200), s(1320, 1620)], now: 1620)
        #expect(r.now.state == .due)
        #expect(r.now.run?.awayS == 120)
        #expect(r.now.run?.earnedS == 180)
    }

    @Test func awayThatPaysTheWholeBreakCompletesTheRunWithNoBreakDue() {
        // 25 minutes of work and 5 minutes Away: the break is paid; the run ends at
        // its due point and the next run starts there.
        let r = compute(active: [s(0, 1200), s(1500, 2000)], now: 2000)
        #expect(r.runs.count == 2)
        #expect(r.runs[0].endedBy == "paid")
        #expect(r.runs[0].end == 1800)
        #expect(r.runs[0].earnedS == 0)
        #expect(r.runs[1].start == 1800)
        #expect(r.now.state == .running)
        // the new run earns from zero: 200 s of work, 40 s of break
        #expect(r.now.run?.earnedS == 40)
        // at the paid instant nothing is due and nothing is earned
        let paid = compute(active: [s(0, 1200), s(1500, 1800)], now: 1800)
        #expect(paid.now.state == .none)
        #expect(Runs.breakLength(paid.now, policy: BreakPolicy()) == 0)
        // the same day with strict breaks: nothing is due, so no extra rest starts
        var strict = BreakPolicy()
        strict.strict = true
        #expect(compute(active: [s(0, 1200), s(1500, 2000)], now: 2000, policy: strict).now.state == .running)
    }

    @Test func fiveMinutesAwayAfterTwentyFiveOfWorkOwesNothingAndTheReturnStartsAFreshRun() {
        // The case: work 25 minutes, the break falls due, 5 minutes Away, back.
        let away = compute(active: [s(0, 1500)], now: 1650)
        #expect(away.now.state == .due)               // still owed while Away pays it
        #expect(away.now.run?.earnedS == 150)
        let back = compute(active: [s(0, 1500), s(1800, 1900)], now: 1900)
        #expect(back.runs.map(\.endedBy) == ["paid", "open"])
        #expect(back.runs[0].end == 1800)
        #expect(back.runs[1].start == 1800)
        #expect(back.now.state == .running)
        #expect(back.now.toBreakS == 1400.0)       // a fresh 25 minutes
        var strict = BreakPolicy()
        strict.strict = true
        #expect(compute(active: [s(0, 1500), s(1800, 1900)], now: 1900, policy: strict).now.state == .running)
    }

    @Test func awayDuringAnOverrunPaysTheBreakOffAtTheInstantTheBalanceReachesZero() {
        // due at 1500 (earned 300); Keep going; work to 1600 (earned 320); 400 s Away.
        let r = compute(active: [s(0, 1600), s(2000, 2100)], now: 2100, keep: [1510])
        #expect(r.runs[0].endedBy == "paid")
        #expect(r.runs[0].end == 1920)
        #expect(r.runs[1].start == 2000)
        // 300 s Away leaves 20 s to take
        let partial = compute(active: [s(0, 1600), s(1900, 1950)], now: 1950, keep: [1510])
        #expect(partial.runs.count == 1)
        #expect(partial.now.state == .overrun)
        #expect(partial.now.run?.earnedS == 30)
    }

    @Test func exactlyFortyMinutesAwayResetsTheRunAndOneSecondLessDoesNot() {
        let reset = compute(active: [s(0, 600), s(3000, 3100)], now: 3100)
        #expect(reset.runs.map(\.endedBy) == ["away", "open"])
        #expect(reset.runs[1].start == 3000)
        let kept = compute(active: [s(0, 600), s(2999, 3100)], now: 3100)
        #expect(kept.runs.count == 1)
        #expect(kept.runs[0].awayS == 2399)
    }

    @Test func aBreakDueWhileTheMeetingLineIsActiveWaitsForTheEventsEnd() {
        let meeting = MeetingWindow(event: s(0, 3600), active: [s(0, 1600)])
        let during = compute(active: [s(0, 1600)], now: 1600, meetings: [meeting])
        #expect(during.now.state == .deferred)
        #expect(during.now.run?.effectiveDueAt == 3600)
        let after = compute(active: [s(0, 1600), s(3600, 3610)], present: [s(0, 3610)], now: 3610, meetings: [meeting])
        #expect(after.now.state == .due)
    }

    @Test func aMeetingRunningWithAnotherLineActiveDefersNothing() {
        // the event runs 0 to 3600, but a coding line was active at the due point
        let meeting = MeetingWindow(event: s(0, 3600), active: [])
        let r = compute(active: [s(0, 1500)], now: 1500, meetings: [meeting])
        #expect(r.now.state == .due)
        #expect(r.now.run?.effectiveDueAt == nil)
    }

    @Test func keepGoingTurnsDueIntoAnOverrunWithTheRamp() {
        let r = compute(active: [s(0, 2250)], now: 2250, keep: [1500])
        #expect(r.now.state == .overrun)
        #expect(r.now.run?.overrunS == 750)
        #expect(r.now.ramp == 0.5)
    }

    @Test func aFixedIntervalFallsDueByTheClockWhateverTheWork() {
        var p = BreakPolicy()
        p.fixedIntervalS = 1500
        let r = compute(active: [s(0, 600), s(1400, 1500)], present: [s(0, 1500)], now: 1500, policy: p)
        #expect(r.now.state == .due)
        #expect(r.now.run?.earnedS == 300)
    }

    @Test func aTakenBreakEndsTheRunAndCountsAsRestNotAway() {
        let b = BreakRecord(id: 1, start: 1500, plannedEnd: 1800, end: 1800)
        let r = compute(active: [s(0, 1500), s(1800, 1900)], now: 1900, breaks: [b])
        #expect(r.runs.map(\.endedBy) == ["break", "open"])
        #expect(r.runs[1].awayS == 0)
        let on = compute(active: [s(0, 1500)], now: 1600, breaks: [BreakRecord(id: 1, start: 1500, plannedEnd: 1800)])
        #expect(on.now.state == .onBreak)
    }

    @Test func presetsCarryTheirLengthsAndACustomRatioNeedsItsName() throws {
        let deep = try JSONDecoder().decode(BreakPolicy.self, from: Data("{\"preset\": \"deep_rest\"}".utf8))
        #expect((deep.workS, deep.breakS) == (2700, 900))
        let bad = try JSONDecoder().decode(BreakPolicy.self, from: Data("{\"work_s\": 3000}".utf8))
        #expect(throws: DayPolicy.InvalidPolicy.self) { try bad.validate() }
        #expect(BreakPolicy().coverTakenBreaks)
        var off = BreakPolicy()
        off.cover = false
        #expect(!off.coverTakenBreaks)
        off.strict = true
        #expect(off.coverTakenBreaks)          // strict breaks cover whatever the setting says
    }
}

private func stop(_ actions: [StopAction], now: Double, release: Double = 100_000, present: [Span] = [],
                  tight: Bool = true) -> StopState {
    var p = EndOfDayPolicy()
    p.tightenOnly = tight
    p.graceS = 600
    p.waitS = 900
    p.warnS = 600
    return EndOfDay.state(actions, policy: p, now: now, windowEnd: now, release: release, present: SpanSet(present))
}

struct EndOfDayStop {
    let hard = StopAction(at: 0, kind: .set, mode: .hard, finish: 100)

    @Test func aHardStopWarnsThenLocksAtTheFinishPlusTheGrace() {
        #expect(stop([hard], now: 0).needsPrompt == false)
        #expect(stop([], now: 50).needsPrompt)
        #expect(stop([hard], now: 650).warning)
        #expect(!stop([hard], now: 699).locked)
        let s = stop([hard], now: 700)
        #expect(s.locked && !s.warning)
        #expect(s.lockAt == 700)
    }

    @Test func anUnlockLiftsOnlyAfterTheWaitAndIsRecorded() {
        let a = [hard, StopAction(at: 800, kind: .unlockRequest)]
        #expect(stop(a, now: 1699).locked)
        let s = stop(a, now: 1700)
        #expect(!s.locked)
        #expect(s.unlocks == [Unlock(at: 1700, method: "wait", waitedS: 900)])
        #expect(s.lockedSpans == [Span(700, 1700)])
        // the lock does not come back that Day
        #expect(!stop(a, now: 5000).locked)
        // a cancel inside the wait keeps the lock and records nothing
        let c = stop(a + [StopAction(at: 900, kind: .cancel)], now: 2000)
        #expect(c.locked && c.unlocks.isEmpty)
    }

    // A Day from before the rule that a hard stop only tightens (backlog 149) replays as it was recorded.
    @Test func inADayFromBeforeTheRuleAWaitedLaterFinishThatLiftsTheLockIsRecordedAsAnUnlock() {
        let a = [hard, StopAction(at: 800, kind: .change, finish: 2000)]
        #expect(stop(a, now: 1699, tight: false).locked)
        let s = stop(a, now: 1700, tight: false)
        #expect(!s.locked)
        #expect(s.finish == 2000)
        #expect(s.unlocks == [Unlock(at: 1700, method: "finish_change", waitedS: 900)])
        // the later finish locks again at its own time plus the grace
        #expect(stop(a, now: 2600, tight: false).locked)
    }

    @Test func inADayFromBeforeTheRuleSoftModeFromAHardLockWaitsAndIsRecorded() {
        let a = [hard, StopAction(at: 800, kind: .change, mode: .soft)]
        #expect(stop(a, now: 1000, tight: false).locked)
        let s = stop(a, now: 1700, tight: false)
        #expect(!s.locked && s.mode == .soft)
        #expect(s.unlocks.map(\.method) == ["finish_change"])
    }

    @Test func aConfirmedHardStopOnlyMovesEarlier() {
        // a later finish, soft mode, no stop, and more time change nothing, and nothing waits
        for loosening in [StopAction(at: 50, kind: .change, finish: 2000), StopAction(at: 50, kind: .change, mode: .soft),
                          StopAction(at: 50, kind: .change, mode: .noStop), StopAction(at: 50, kind: .more, finish: 2000),
                          StopAction(at: 50, kind: .change, mode: .soft, finish: 60)] {
            let s = stop([hard, loosening], now: 60)
            #expect(s.mode == .hard && s.finish == 100 && s.pending.isEmpty, "\(loosening)")
            #expect(stop([hard, loosening], now: 5000).locked)
        }
        // a loosening asked for while locked lifts nothing
        let locked = stop([hard, StopAction(at: 800, kind: .change, finish: 9000)], now: 5000)
        #expect(locked.locked && locked.unlocks.isEmpty && locked.finish == 100)
        // an earlier finish applies at once
        let earlier = stop([hard, StopAction(at: 10, kind: .change, finish: 50)], now: 20)
        #expect(earlier.finish == 50 && earlier.mode == .hard)
    }

    @Test func aSoftStopMovesFreelyAndCanBecomeNoStopOrAHardStopLater() {
        let soft = StopAction(at: 0, kind: .set, mode: .soft, finish: 100)
        #expect(stop([soft, StopAction(at: 10, kind: .change, finish: 5000)], now: 20).finish == 5000)
        let none = stop([soft, StopAction(at: 10, kind: .change, mode: .noStop)], now: 5000)
        #expect(none.mode == .noStop && none.finish == nil && !none.needsPrompt && !none.locked && none.overrunS == 0)
        // from no stop back to a stop, and a hard stop set late in the Day holds from then
        let back = stop([soft, StopAction(at: 10, kind: .change, mode: .noStop), StopAction(at: 20, kind: .change, mode: .hard, finish: 400)],
                        now: 1000)
        #expect(back.mode == .hard && back.finish == 400 && back.locked)
        // a kind with no time, on a Day with no finish, sets nothing
        #expect(stop([StopAction(at: 0, kind: .set, mode: .hard)], now: 10).needsPrompt)
    }

    @Test func aStoredForceQuitAnswerStillReplaysAsAnUnlock() {
        // The lock asked "did you force-quit it?" until 26 November 2026; a Yes stored then stays in the record.
        let s = stop([hard, StopAction(at: 800, kind: .selfReportedForceQuit, note: "gap")], now: 900)
        #expect(!s.locked && s.unlocks.map(\.method) == ["force_quit"])
    }

    @Test func aHardStopJustConfirmedCanBeUndoneForTenSeconds() {
        let soft = StopAction(at: 0, kind: .set, mode: .soft, finish: 5000)
        let confirm = StopAction(at: 100, kind: .change, mode: .hard, finish: 4000)
        #expect(stop([soft, confirm], now: 105).undoUntil == 110)
        #expect(stop([soft, confirm], now: 111).undoUntil == nil)
        let undone = stop([soft, confirm, StopAction(at: 109, kind: .undo)], now: 200)
        #expect(undone.mode == .soft && undone.finish == 5000 && undone.undoUntil == nil)
        // too late, the hard stop holds
        let late = stop([soft, confirm, StopAction(at: 111, kind: .undo)], now: 200)
        #expect(late.mode == .hard && late.finish == 4000)
        // a move earlier can be taken back the same way, to the hard stop it moved
        let moved = stop([soft, confirm, StopAction(at: 500, kind: .change, finish: 3000), StopAction(at: 505, kind: .undo)], now: 600)
        #expect(moved.mode == .hard && moved.finish == 4000)
        // once the lock is up there is nothing to undo
        let lockedNow = stop([soft, StopAction(at: 6000, kind: .change, mode: .hard, finish: 100), StopAction(at: 6002, kind: .undo)], now: 6005)
        #expect(lockedNow.locked && lockedNow.mode == .hard && lockedNow.undoUntil == nil)
    }

    @Test func tighteningAppliesAtOnce() {
        let a = [StopAction(at: 0, kind: .set, mode: .soft, finish: 5000), StopAction(at: 10, kind: .change, mode: .hard, finish: 100)]
        #expect(stop(a, now: 700).locked)
        let earlier = [hard, StopAction(at: 10, kind: .change, finish: 50)]
        #expect(stop(earlier, now: 650).locked)
    }

    @Test func inADayFromBeforeTheRuleATighteningSupersedesAnExtensionStillWaiting() {
        let a = [hard, StopAction(at: 800, kind: .change, finish: 2000), StopAction(at: 900, kind: .change, finish: 50)]
        let st = stop(a, now: 1800, tight: false)
        #expect(st.finish == 50)
        #expect(st.pending.isEmpty)
        #expect(st.locked && st.unlocks.isEmpty)
    }

    @Test func theLockNeverHoldsAtOrAfterReleaseAndItsHistoryStays() {
        let s = stop([hard], now: 1200, release: 1000)
        #expect(!s.locked && !s.warning)
        #expect(s.lockedSpans == [Span(700, 1000)])
        // a release during a pending unlock: the lock goes with the Day, no unlock is recorded
        let p = stop([hard, StopAction(at: 800, kind: .unlockRequest)], now: 2000, release: 1000)
        #expect(!p.locked)
        #expect(p.unlocks.isEmpty)
    }

    @Test func overrunAndWorkWhileLockedArePresentTime() {
        let st = stop([hard], now: 1000, present: [s(0, 200), s(800, 900)])
        #expect(st.overrunS == 200)
        #expect(st.presentWhileLockedS == 100)
        let soft = stop([StopAction(at: 0, kind: .set, mode: .soft, finish: 100)], now: 5000, present: [s(0, 4000)])
        #expect(!soft.locked && soft.overrunS == 3900)
    }
}

struct GoalBoundaries {
    let beat = GoalRecord(id: 1, line: "L1", kind: .beat, targetS: 600, setAt: 0)

    @Test func aGoalToBeatIsMetOnlyStrictlyUnderItsTarget() {
        #expect(Goals.status(beat, activeS: 599, lineState: "done", stretches: []).met == true)
        #expect(Goals.status(beat, activeS: 600, lineState: "done", stretches: []).met == false)
        #expect(Goals.status(beat, activeS: 599, lineState: "open", stretches: []).met == nil)
        #expect(Goals.status(beat, activeS: 600, lineState: "open", stretches: []).met == false)
        #expect(Goals.status(beat, activeS: 601, lineState: "open", stretches: []).over)
        #expect(!Goals.status(beat, activeS: 600, lineState: "open", stretches: []).over)
    }

    @Test func goalsToReachAndFocusGoalsAreMetAtTheirTarget() {
        let reach = GoalRecord(id: 2, line: "L1", kind: .reach, targetS: 600, setAt: 0)
        #expect(Goals.status(reach, activeS: 599, lineState: "open", stretches: []).met == false)
        #expect(Goals.status(reach, activeS: 600, lineState: "open", stretches: []).met == true)
        let focus = GoalRecord(id: 3, line: nil, kind: .focus, targetS: 600, setAt: 0)
        let st = [DayLedger.Stretch(line: "L1", start: 0, end: 700, activeS: 600, endedBy: "switch")]
        #expect(Goals.status(focus, activeS: 0, lineState: nil, stretches: st).met == true)
        #expect(Goals.status(focus, activeS: 0, lineState: nil, stretches: []).met == false)
    }

    @Test func recurringLinesMatchByNameAndAverageEarlierDoneLines() {
        #expect(Averages.nameKey("🌅 Daily  ritual") == "daily ritual")
        #expect(Averages.nameKey("Daily Ritual") == "daily ritual")
        let all = [
            Averages.Summary(line: "a", nameKey: "daily ritual", state: "done", openedAt: 0, closedAt: 100, activeS: 600, elapsedS: 900),
            Averages.Summary(line: "b", nameKey: "daily ritual", state: "unfinished", openedAt: 0, closedAt: 200, activeS: 60, elapsedS: 60),
            Averages.Summary(line: "c", nameKey: "daily ritual", state: "done", openedAt: 300, closedAt: 400, activeS: 1200, elapsedS: 1500),
        ]
        #expect(Averages.average(key: "daily ritual", before: 50, excluding: "x", all) == nil)
        let one = Averages.average(key: "daily ritual", before: 300, excluding: "x", all)
        #expect(one?.count == 1 && one?.activeS == 600)
        let two = Averages.average(key: "daily ritual", before: 500, excluding: "x", all)
        #expect(two?.count == 2 && two?.activeS == 900 && two?.lastActiveS == 1200)
        #expect(LineGlyph.glyph(name: "🌅 Daily ritual", source: "typed") == ("🌅", "Daily ritual"))
        #expect(LineGlyph.glyph(name: "Weekly sync", source: "calendar").emoji == "📞")
    }
}
