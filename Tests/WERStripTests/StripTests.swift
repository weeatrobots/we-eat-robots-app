import Foundation
import Testing
@testable import WERCore
@testable import WERStrip

/// Payloads built by hand for these tests only: a Day opened at 09:00 local
/// (midnight at 0), times in seconds from that midnight.
private func h(_ hour: Double, _ minute: Double = 0) -> Double { hour * 3600 + minute * 60 }

private func line(_ id: String, _ name: String, state: String = "open", opened: Double = h(9), intervals: [Span] = [],
                  goal: GoalStatus? = nil, average: Averages.Average? = nil, meeting: Bool = false,
                  appBlocks: [StripPayload.AppBlock] = [], sessions: [String] = ["s-\(UUID().uuidString.prefix(4))"])
    -> StripPayload.Line {
    StripPayload.Line(id: id, name: name, emoji: "💬", nameSource: "session_title", state: state, openedAt: opened,
                      closedAt: state == "open" ? nil : intervals.last?.end, intervals: intervals, appBlocks: appBlocks,
                      activeS: SpanSet(intervals).total, elapsedS: SpanSet(intervals).total, liveStretchS: nil,
                      goal: goal, average: average, sessions: sessions.count, sessionIds: sessions, isMeeting: meeting,
                      meeting: meeting ? DayLedger.MeetingResult(line: id, start: h(11), end: h(12), presentS: 3600,
                                                                 activeS: 2880, attention: 0.8, switches: []) : nil)
}

private func payload(now: Double, lines: [StripPayload.Line], active: String?, run: RunNow? = nil, stop: StopState? = nil,
                     breaks: BreakPolicy = BreakPolicy(), enforcement: String = "dev", runs: [RunResult] = [],
                     reviewDue: Int? = nil) -> StripPayload {
    var p = StripPayload.empty(now: now, settings: .init(breaks: breaks, enforcement: enforcement,
                                                        reportStart: "09:00", reportEnd: "18:00"))
    p.day = .init(id: "2026-10-03", tz: "UTC", openedAt: h(9), releaseAt: h(30), midnight: 0)
    p.lines = lines
    p.active = active
    p.run = run
    p.stop = stop
    p.runs = runs
    p.reviewDue = reviewDue
    return p
}

private func runResult(_ n: Int, _ start: Double, _ end: Double, due: Double? = nil, endedBy: String = "open",
                       work: Double = 0, earned: Double = 0) -> RunResult {
    RunResult(n: n, start: start, end: end, endedBy: endedBy, workS: work, dueAt: due, effectiveDueAt: nil, awayS: 0,
              earnedS: earned, overrunS: 0, keptGoing: false)
}

private func stopState(locked: Bool, finish: Double = h(18), pending: [StopState.Pending] = [], warning: Bool = false)
    -> StopState {
    StopState(needsPrompt: false, mode: .hard, plannedFinish: finish, finish: finish, warnAt: finish - 600,
              lockAt: finish + 600, warning: warning, locked: locked, lockedSpans: [], pending: pending, unlocks: [],
              overrunS: 0, presentWhileLockedS: 0)
}

private func flow(_ moment: Flow.Moment, variant: Flow.HomeVariant = .plain, dueS: Double = 0, interval: Flow.IntervalNow? = nil,
                  presence: Flow.PresenceQuestion? = nil, breakNow: Flow.BreakNow? = nil, lastBreak: Flow.BreakDone? = nil) -> Flow {
    Flow(moment: moment, homeVariant: variant,
         rest: .init(dueS: dueS, strongS: 1200, stepS: 600, strong: dueS >= 1200, ratio: 5, strongAt: nil),
         interval: interval, presence: presence, breakNow: breakNow, lastBreak: lastBreak, dayLine: [], tasks: [],
         prep: .init(line: nil, mode: .timebox, plannedS: 1500, presetsS: [600, 900, 1500, 2700, 3000, 3600, 5400]),
         bots: .init(running: 0, peakToday: 0, peakAt: nil),
         finish: .init(at: nil, mode: nil, proposed: "18:00", overrunS: 0, needsSetting: true),
         today: .init(screenS: 0, awayS: 0, restTakenS: 0, extraRestS: 0, intervalS: 0, intervals: 0, longestStretchS: 0,
                      switches: 0, dayStart: h(9)))
}

private func interval(_ mode: Flow.Mode, start: Double, plannedS: Double, end: Double? = nil) -> Flow.IntervalNow {
    Flow.IntervalNow(id: 7, mode: mode, line: "L1", name: "Build", emoji: "🧠", start: start, plannedS: plannedS, end: end,
                     onTaskS: 0, elsewhereS: 0, segments: [], branches: [])
}

struct SnapshotFromPayload {
    @Test func theRunAxisWingsAndLanesComeFromTheCollectorsFigures() {
        let run = runResult(1, h(10), h(10, 14), work: 840)
        let p = payload(now: h(10, 14), lines: [
            line("L1", "Build", intervals: [Span(h(10), h(10, 14))]),
            line("L2", "Newsletter", intervals: [Span(h(9, 30), h(9, 50))]),
        ], active: "L1", run: RunNow(state: .running, run: run, breakNow: nil, toBreakS: 660, ramp: 0))
        let s = StripSnapshot(p)
        #expect(s.runLabel == "Run 1")
        #expect(s.breakNumber == "11:00" && s.breakWords == "to break")
        #expect(s.live?.id == "L1")
        #expect(s.live?.restCell == "14:00")
        #expect(s.lanes.count == 2)
        #expect(s.runSegments.map(\.lineID) == ["L1"])          // L2's work lies before the run
        #expect(abs(s.dueFraction - 1) < 1e-9)
        #expect(abs(s.nowFraction - 14.0 / 25.0) < 1e-9)
    }

    @Test func theActiveRecurringLineShowsItsAverageWhenItHasNoGoal() {
        let avg = Averages.Average(activeS: 2400, elapsedS: 3000, count: 3, lastActiveS: 2300)
        let p = payload(now: h(10), lines: [
            line("L1", "Daily ritual", intervals: [Span(h(9, 50), h(10))], average: avg),
            line("L2", "Other", average: avg),
        ], active: "L1")
        let s = StripSnapshot(p)
        #expect(s.lanes[0].context?.text == "avg 40:00")
        #expect(s.lanes[1].context == nil)                       // one figure, on the active line only
        let goal = GoalStatus(kind: .beat, targetS: 1800, progressS: 600, leftS: 1200, met: nil, over: false)
        let withGoal = payload(now: h(10), lines: [line("L1", "Daily ritual", intervals: [Span(h(9, 50), h(10))],
                                                        goal: goal, average: avg)], active: "L1")
        #expect(StripSnapshot(withGoal).lanes[0].context?.text == "20 min to goal")
    }

    @Test func aMeetingLineCarriesItsAttention() {
        let p = payload(now: h(11, 30), lines: [line("L1", "Weekly sync", intervals: [Span(h(11), h(11, 30))], meeting: true)],
                        active: "L1")
        #expect(StripSnapshot(p).lanes[0].context == ContextFigure(text: "80% attention", tone: .meeting))
    }
}

struct CoversAndPrompts {
    @Test func bothKindsOfBreakCoverTheScreens() {
        var p = payload(now: h(10, 26), lines: [], active: nil)
        p.flow = flow(.committedBreak, breakNow: .init(id: 1, kind: .committed, start: h(10, 25), plannedEnd: h(10, 30),
                                                      wayOut: true, endAsk: false, dueAtStartS: 300))
        let c = Screens.cover(p)
        #expect(c.kind == .breakCover)
        #expect(c.countdown == "4:00")
        #expect(c.action == "Way out" && c.holdS == 2)
        p.flow?.breakNow?.wayOut = false
        #expect(Screens.cover(p).action == nil)                  // the setting removes the way out
        // A recovery break covers too: its cover asks on input, and End break is its exit.
        p.flow = flow(.recoveryBreak, breakNow: .init(id: 1, kind: .recovery, start: h(10, 25), plannedEnd: h(10, 30),
                                                     wayOut: false, endAsk: false, dueAtStartS: 300))
        var r = Screens.cover(p)
        #expect(r.kind == .recoveryCover && r.countdown == "4:00")
        #expect(r.action == "End break")
        p.flow?.breakNow?.endAsk = true
        #expect(Screens.cover(p).title == "End your break?")
        // With nothing due the cover counts up.
        p.flow?.breakNow = .init(id: 1, kind: .recovery, start: h(10, 25), plannedEnd: h(10, 25), wayOut: false, endAsk: false,
                                 dueAtStartS: 0)
        r = Screens.cover(p)
        #expect(r.kind == .recoveryCover && r.countdown == "1:00")
        #expect(CoverPlan.escape(kind: .recoveryCover, hold: .committedBreak, unlockPending: false) == .none)
        // The old run model's break never covers: only the flow's moment does.
        let b = BreakRecord(id: 1, start: h(10, 25), plannedEnd: h(10, 30), strict: false, cover: true)
        let run = runResult(1, h(10), h(10, 25), due: h(10, 25), endedBy: "break", work: 1500, earned: 300)
        let old = payload(now: h(10, 26), lines: [], active: nil,
                          run: RunNow(state: .onBreak, run: run, breakNow: b, toBreakS: nil, ramp: 0))
        #expect(Screens.cover(old).kind == .none)
    }

    @Test func theLockWinsAndShowsTheWaitWhileItRuns() {
        let pending = StopState.Pending(kind: "unlock", requestedAt: h(18, 20), appliesAt: h(18, 35), finish: nil, mode: nil)
        let p = payload(now: h(18, 30), lines: [], active: nil, stop: stopState(locked: true, pending: [pending]))
        let c = Screens.cover(p)
        #expect(c.kind == .lock)
        #expect(c.countdown == "5:00" && c.caption == "until unlock")
        #expect(c.action == "Unlocking…")
        #expect(c.title == "That's the day.")
        #expect(c.figures.map(\.label).prefix(2) == ["intervals", "at the screen"] && c.figures.last?.value == "locked since")
        #expect(c.footer.first?.hasPrefix("Opens at") == true)       // dev: Escape hides, so it promises no cancel
        let idle = Screens.cover(payload(now: h(18, 30), lines: [], active: nil, stop: stopState(locked: true)))
        #expect(idle.action == "Unlock" && idle.footer.first?.hasPrefix("Opens at") == true)
    }
}

struct CoverPlanRules {
    @Test func escapeHidesUnderDevForBreakAndLockAndCancelsOnlyAWaitUnderFull() {
        let dev = CoverHold.of(enforcement: "dev"), full = CoverHold.of(enforcement: "full")
        #expect(CoverPlan.escape(kind: .breakCover, hold: dev, unlockPending: false) == .none)   // only the way out
        #expect(CoverPlan.escape(kind: .lock, hold: dev, unlockPending: true) == .hide)
        #expect(CoverPlan.escape(kind: .lock, hold: full, unlockPending: true) == .cancelWait)
        #expect(CoverPlan.escape(kind: .lock, hold: full, unlockPending: false) == .none)
        #expect(CoverPlan.escape(kind: .breakCover, hold: full, unlockPending: false) == .none)
    }

    /// Item 053: the recovery break's cover asks on its own keys and clicks, by the
    /// collector's rule, when the collector has raised nothing.
    @Test func theRecoveryCoverAsksOnItsOwnInput() {
        typealias Seen = CoverPlan.RecoveryInput
        func asks(_ collector: Bool, _ seen: Seen?) -> Bool {
            CoverPlan.recoveryAsks(collectorAsks: collector, breakId: 7, start: 1000, seen: seen)
        }
        #expect(!asks(false, nil))
        #expect(asks(true, nil))                                              // the collector's question shows as before
        #expect(!asks(false, Seen(id: 7, lastInput: 1004)))                   // the first five seconds
        #expect(asks(false, Seen(id: 7, lastInput: 1006)))                    // a key or a click, no collector
        #expect(!asks(false, Seen(id: 6, lastInput: 1006)))                   // an earlier break's input
        #expect(!asks(false, Seen(id: 7, lastInput: 1020, continuedAt: 1021)))   // Continue break quiets it
        #expect(!asks(false, Seen(id: 7, lastInput: 1023, continuedAt: 1021)))   // for three seconds
        #expect(asks(false, Seen(id: 7, lastInput: 1025, continuedAt: 1021)))
    }

    @Test func keysOnTheRecoveryCoverAskThenEndOrContinue() {
        for key in [CoverPlan.RecoveryKey.escape, .enter, .other] {
            #expect(CoverPlan.recoveryKey(key, asking: false) == .ask)        // no key ends a break unasked
        }
        #expect(CoverPlan.recoveryKey(.escape, asking: true) == .endBreak)
        #expect(CoverPlan.recoveryKey(.enter, asking: true) == .continueBreak)
        #expect(CoverPlan.recoveryKey(.other, asking: true) == .ask)
    }

    @Test func aBreaksCoverComesDownAtItsPlannedEndByTheAppsClock() {
        #expect(!CoverPlan.pastPlannedEnd(start: 1000, plannedEnd: 1600, now: 1599))
        #expect(!CoverPlan.pastPlannedEnd(start: 1000, plannedEnd: 1600, now: 1601))   // the collector's two seconds
        #expect(CoverPlan.pastPlannedEnd(start: 1000, plannedEnd: 1600, now: 1602))
        #expect(CoverPlan.pastPlannedEnd(start: 1000, plannedEnd: 1600, now: 9000))    // a collector that never answers
        #expect(!CoverPlan.pastPlannedEnd(start: 1000, plannedEnd: 1000, now: 9000))   // nothing due: no planned end
    }

    @Test func holdsNeverBlockForceQuitAndOnlyFullHoldsTheMac() {
        let dev = CoverHold.of(enforcement: "dev"), full = CoverHold.of(enforcement: "full")
        #expect(!dev.hideDock && !dev.hideMenuBar && !dev.disableProcessSwitching && dev.escapeHides)
        #expect(full.hideDock && full.hideMenuBar && full.disableProcessSwitching && !full.escapeHides)
        #expect(!dev.disableForceQuit && !full.disableForceQuit)
        #expect(CoverHold.of(enforcement: "anything else") == dev)
    }

    @Test func aChangeOfHoldRebuildsTheCoversEitherWay() {
        let dev = CoverHold.of(enforcement: "dev"), full = CoverHold.of(enforcement: "full")
        #expect(CoverPlan.needsRebuild(shown: (.lock, full), wanted: (.lock, dev)))
        #expect(CoverPlan.needsRebuild(shown: (.lock, dev), wanted: (.lock, full)))
        #expect(!CoverPlan.needsRebuild(shown: (.lock, dev), wanted: (.lock, dev)))
        #expect(CoverPlan.needsRebuild(shown: (.breakCover, dev), wanted: (.lock, dev)))
        #expect(CoverPlan.needsRebuild(shown: (.lock, dev), wanted: (.none, dev)))
        #expect(!CoverPlan.needsRebuild(shown: (.none, nil), wanted: (.none, full)))
    }

    @Test func aSilentCollectorLeavesTheCoverWithItsNoticeAndUnlocksNothing() {
        #expect(CoverPlan.notice(problem: nil, payloadAt: 100, now: 102) == nil)
        #expect(CoverPlan.notice(problem: nil, payloadAt: 100, now: 110) == "showing the state from 10 s ago")
        #expect(CoverPlan.notice(problem: "collector: connection refused", payloadAt: 100, now: 110)
                == "collector: connection refused · showing the state from 10 s ago")
        // the stale payload still says locked: the cover stays a lock
        let p = payload(now: h(18, 30), lines: [], active: nil, stop: stopState(locked: true))
        #expect(Screens.cover(p).kind == .lock)
    }
}

struct EscapeOnTheCovers {
    @Test func escapeHidesUnderDevAndCancelsAWaitUnderFull() {
        #expect(CoverPlan.escape(kind: .lock, hold: .of(enforcement: "dev"), unlockPending: false) == .hide)
        #expect(CoverPlan.escape(kind: .lock, hold: .of(enforcement: "full"), unlockPending: true) == .cancelWait)
        #expect(CoverPlan.escape(kind: .lock, hold: .of(enforcement: "full"), unlockPending: false) == .none)
        // Escape does nothing on a break's cover
        #expect(CoverPlan.escape(kind: .breakCover, hold: .committedBreak, unlockPending: false) == .none)
    }
}

struct FlowIslandRules {
    @Test func theIslandOpensByItselfForAQuestionOrACountdownAndHoldsUntilItPasses() {
        var p = payload(now: h(12, 29), lines: [], active: nil)
        #expect(IslandTrigger.of(p) == nil)                      // a collector without the flow asks for nothing
        p.flow = flow(.running, interval: interval(.sprint, start: h(12, 20), plannedS: 1500))
        #expect(IslandTrigger.of(p) == nil)
        p.flow = flow(.presence, presence: .init(gapId: "g1", from: h(12, 24), to: h(12, 29), earliestLeft: h(12, 24),
                                                 latestLeft: h(12, 28)))
        #expect(IslandTrigger.of(p) == IslandTrigger(kind: .presence, id: "g1"))
        #expect(IslandTrigger.of(p)?.holdsOpen == true)
        p.flow = flow(.grace, interval: interval(.timebox, start: h(12), plannedS: 1500))
        #expect(IslandTrigger.of(p)?.kind == .grace)
        p.flow = flow(.nudge, dueS: 1200)
        #expect(IslandTrigger.of(p)?.kind == .nudge && IslandTrigger.of(p)?.holdsOpen == true)
    }

    @Test func aNoticeStandsBesideARunningIntervalAndDoesNotHoldTheIsland() {
        // Backlog 137: with an interval running, rest due and the finish question stand
        // in a panel beside the running view; the island opens for them and lets go.
        var p = payload(now: h(12, 40), lines: [], active: nil)
        let i = interval(.sprint, start: h(12, 20), plannedS: 1500)
        p.flow = flow(.nudge, dueS: 1200, interval: i)
        #expect(NoticePlan.kind(p.flow, aheadPage: false) == .rest)
        #expect(NoticePlan.base(p, fits: true) == .running && NoticePlan.base(p, fits: false) == .nudge)
        #expect(IslandTrigger.of(p)?.kind == .nudge && IslandTrigger.of(p)?.holdsOpen == false)
        p.flow = flow(.finish, interval: i)
        #expect(NoticePlan.kind(p.flow, aheadPage: false) == .finish && NoticePlan.base(p, fits: true) == .running)
        #expect(IslandTrigger.of(p)?.holdsOpen == false)
        // A stop's last minutes stand there while their page is open, over rest due too.
        p.flow = flow(.nudge, dueS: 1200, interval: i)
        p.flow?.finish = .init(at: h(13), mode: "hard", proposed: nil, overrunS: 0, needsSetting: false, lockAt: h(13), warning: true)
        #expect(NoticePlan.kind(p.flow, aheadPage: true) == .hardStop && NoticePlan.kind(p.flow, aheadPage: false) == .rest)
        p.flow?.moment = .running
        p.flow?.finish = .init(at: h(13), mode: "soft", proposed: nil, overrunS: 0, needsSetting: false, softWarning: true)
        #expect(NoticePlan.kind(p.flow, aheadPage: true) == .softStop && NoticePlan.kind(p.flow, aheadPage: false) == nil)
        // Outside an interval, and once it has ended, the notice has the island to itself.
        p.flow = flow(.nudge, dueS: 1200)
        #expect(NoticePlan.kind(p.flow, aheadPage: false) == nil && NoticePlan.base(p, fits: true) == .nudge)
        p.flow = flow(.nudge, dueS: 1200, interval: interval(.sprint, start: h(12, 20), plannedS: 1500, end: h(12, 39)))
        #expect(NoticePlan.kind(p.flow, aheadPage: false) == nil)
        // A question, a wrap-up, and a break never share the island with a panel.
        for m in [Flow.Moment.presence, .grace, .recoveryBreak, .committedBreak, .lock, .home] {
            p.flow = flow(m, interval: i)
            #expect(NoticePlan.kind(p.flow, aheadPage: true) == nil)
        }
    }

    @Test func aMeetingAsksOnceAndStandsBesideAnInterval() {
        var p = payload(now: h(14, 10), lines: [], active: nil)
        var m = Flow.MeetingNow(line: "L9", name: "Team sync", start: h(14), end: h(14, 30))
        // At Home a running meeting opens nothing: the closed island shows it.
        p.flow = flow(.home)
        p.flow?.meeting = m
        #expect(IslandTrigger.of(p) == nil && NoticePlan.kind(p.flow, aheadPage: false) == nil)
        // Its call stopped, or its end has passed: one question each.
        m.ask = "ended"
        p.flow?.meeting = m
        let ended = IslandTrigger.of(p)
        #expect(ended?.kind == .meetingOver && ended?.holdsOpen == false)
        m.ask = "over"
        p.flow?.meeting = m
        #expect(IslandTrigger.of(p)?.kind == .meetingOver && IslandTrigger.of(p) != ended)
        // During an interval it stands in the panel until it is answered with Not now.
        m.ask = nil
        p.flow = flow(.running, interval: interval(.sprint, start: h(13, 50), plannedS: 1500))
        p.flow?.meeting = m
        #expect(NoticePlan.kind(p.flow, aheadPage: false) == .meeting && IslandTrigger.of(p)?.kind == .meeting)
        #expect(NoticePlan.kind(p.flow, aheadPage: false, meetingSeen: "L9") == nil)
    }

    @Test func anUncoveredCommittedBreakHasNoCover() {
        var p = payload(now: h(14, 10), lines: [], active: nil)
        p.flow = flow(.committedBreak)
        p.flow?.breakNow = .init(id: 1, kind: .committed, start: h(14, 8), plannedEnd: h(14, 16), wayOut: true, endAsk: false, dueAtStartS: 480)
        #expect(Screens.cover(p).kind == .breakCover)
        p.flow?.breakNow?.uncovered = true
        #expect(Screens.cover(p).kind == .none)
        p.flow = flow(.recoveryBreak)
        p.flow?.breakNow = .init(id: 2, kind: .recovery, start: h(14, 8), plannedEnd: h(14, 16), wayOut: false, endAsk: false, dueAtStartS: 480)
        #expect(Screens.cover(p).kind == .recoveryCover)
        p.flow?.breakNow?.uncovered = true
        #expect(Screens.cover(p).kind == .none)
    }

    @Test func aTimeboxReachingItsLimitSoundsOnceAsItsGraceBegins() {
        // Backlog 157: a Timebox of 25 minutes from 12:00 enters its grace at 12:25.
        let t = interval(.timebox, start: h(12), plannedS: 1500)
        var before = payload(now: h(12, 25) - 1, lines: [], active: nil)
        before.flow = flow(.running, interval: t)
        var after = payload(now: h(12, 25) + 0.5, lines: [], active: nil)
        after.flow = flow(.grace, interval: t)
        #expect(TargetPlan.timeboxReached(from: before, to: after) == 7)
        // The grace goes on: no second sound.
        var later = after
        later.now = h(12, 25) + 1.5
        #expect(TargetPlan.timeboxReached(from: after, to: later) == nil)
        // A running Timebox before its limit, and the first payload of the app, have none.
        #expect(TargetPlan.timeboxReached(from: before, to: before) == nil)
        #expect(TargetPlan.timeboxReached(from: nil, to: after) == nil)
        // A sprint never enters a grace; if one did, it would not sound here.
        after.flow?.interval = interval(.sprint, start: h(12), plannedS: 1500)
        #expect(TargetPlan.timeboxReached(from: before, to: after) == nil)
    }

    @Test func anIntervalReachingItsTargetIsSeenOnceAcrossTwoPayloads() {
        // Backlog 143: 25 minutes planned from 12:00; the target is 12:25.
        let i = interval(.sprint, start: h(12), plannedS: 1500)
        var before = payload(now: h(12, 25) - 1, lines: [], active: nil)
        before.flow = flow(.running, interval: i)
        var after = payload(now: h(12, 25) + 0.5, lines: [], active: nil)
        after.flow = flow(.running, interval: i)
        #expect(TargetPlan.reached(from: before, to: after) == TargetMoment(interval: 7, plannedS: 1500))
        // The next payload is past it already: no second signal.
        var later = after
        later.now = h(12, 25) + 1.5
        #expect(TargetPlan.reached(from: after, to: later) == nil)
        // Rest due raised at the same instant does not silence it; a question does.
        after.flow?.moment = .nudge
        #expect(TargetPlan.reached(from: before, to: after) != nil)
        after.flow?.moment = .presence
        #expect(TargetPlan.reached(from: before, to: after) == nil)
        after.flow?.moment = .running
        // A Timebox has no target moment, and neither has an interval that has ended.
        after.flow?.interval = interval(.timebox, start: h(12), plannedS: 1500)
        #expect(TargetPlan.reached(from: before, to: after) == nil)
        after.flow?.interval = interval(.sprint, start: h(12), plannedS: 1500, end: h(12, 25))
        #expect(TargetPlan.reached(from: before, to: after) == nil)
        // A payload that comes long after the target (the Mac slept) is too late for it.
        after.flow?.interval = i
        after.now = h(12, 31)
        #expect(TargetPlan.reached(from: before, to: after) == nil)
        // The first payload has nothing to compare with.
        after.now = h(12, 25) + 0.5
        #expect(TargetPlan.reached(from: nil, to: after) == nil)
        // The row holds while that interval runs, and goes with it.
        let m = TargetMoment(interval: 7, plannedS: 1500)
        #expect(TargetPlan.holds(m, in: after))
        after.flow?.interval?.end = h(12, 26)
        #expect(!TargetPlan.holds(m, in: after))
        #expect(!TargetPlan.holds(TargetMoment(interval: 8, plannedS: 1500), in: before))
    }

    @Test func pastItsTargetTheLineRunsOnOutsideTheIslandAtItsScale() {
        // Backlog 111: a 25-minute plan on an island 275 points wide, with 600 points of room.
        var over = OverLine(plannedS: 1500, overS: 750, islandWidth: 275, room: 600)
        #expect(over.length == 137.5 && !over.folded && over.notches.isEmpty)
        #expect(over.x(375) == 68.75 && over.x(9999) == 137.5 && over.x(-5) == 0)
        // As much again as the plan is one island's length.
        over.overS = 1500
        #expect(over.length == 275)
        // At the screen's edge it folds: the whole time over fits, and each plan's length is marked.
        over.overS = 4500
        #expect(over.folded && over.length == 600)
        #expect(over.notches == [200, 400])
        #expect(over.x(4500) == 600 && over.x(2250) == 300)
        // Only a running interval with no box, past its target.
        let i = interval(.sprint, start: h(12), plannedS: 1500)
        #expect(OverLine.applies(i, now: h(12, 26)) && !OverLine.applies(i, now: h(12, 24)))
        #expect(!OverLine.applies(interval(.timebox, start: h(12), plannedS: 1500), now: h(12, 26)))
        #expect(!OverLine.applies(interval(.sprint, start: h(12), plannedS: 1500, end: h(12, 30)), now: h(12, 31)))
        #expect(!OverLine.applies(nil, now: h(12)))
    }

    @Test func theClosedIslandKeepsItsWidthForThePlanPastTheTarget() {
        // The open line rescales past the target; the closed island's does not (backlog 111).
        let i = interval(.sprint, start: h(12), plannedS: 1500)
        let open = EdgeAxis(interval: i, now: h(12, 35), width: 275)
        #expect(open.targetX < 275)
        let closed = EdgeAxis(interval: i, now: h(12, 35), width: 275, overOutside: true)
        #expect(closed.targetX == 275 && closed.frontX == 275 && closed.storey == 1)
        // The planned part fills the width a storey taller; the time over is not drawn inside.
        #expect(closed.pieces(h(12), h(12, 35)) == [EdgeAxis.Piece(x: 0, width: 275, storey: 1)])
        #expect(closed.pieces(h(12, 26), h(12, 30)).isEmpty)
        // Before the target the two agree.
        #expect(EdgeAxis(interval: i, now: h(12, 10), width: 275, overOutside: true).pieces(h(12), h(12, 10))
                == EdgeAxis(interval: i, now: h(12, 10), width: 275).pieces(h(12), h(12, 10)))
    }

    @Test func restsMarkWidensTheSpaceBesideTheNotch() {
        // Backlog 104, choice 9: the mark stands right of the face, and the wing grows for it.
        let s = ScreenInfo(frame: CGRect(x: 0, y: 0, width: 1512, height: 982), visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 949),
                           safeTop: 32, auxiliaryTopLeft: CGRect(x: 0, y: 950, width: 663.5, height: 32),
                           auxiliaryTopRight: CGRect(x: 848.5, y: 950, width: 663.5, height: 32))
        let plain = CompactIsland.rect(s, line: true, timer: true)
        let rest = CompactIsland.rect(s, line: true, timer: true, rest: true)
        #expect(rest.width == plain.width + CompactIsland.restWing && rest.minX == plain.minX)
        #expect(CompactIsland.width(s, timer: false, rest: true) == CompactIsland.width(s, timer: false) + CompactIsland.restWingAlone)
    }

    @Test func thePanelNeedsRoomRightOfTheRunningView() {
        let wide = ScreenInfo(frame: CGRect(x: 0, y: 0, width: 1512, height: 982), visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 949),
                              safeTop: 32, auxiliaryTopLeft: nil, auxiliaryTopRight: nil)
        #expect(NoticePlan.fits(wide, focused: 640))
        let narrow = ScreenInfo(frame: CGRect(x: 0, y: 0, width: 1147, height: 745), visibleFrame: CGRect(x: 0, y: 0, width: 1147, height: 712),
                                safeTop: 32, auxiliaryTopLeft: nil, auxiliaryTopRight: nil)
        #expect(!NoticePlan.fits(narrow, focused: 640))
    }

    @Test func aRecoveryBreakNeverOpensTheIslandItsCoverAsks() {
        var p = payload(now: h(10, 26), lines: [], active: nil)
        let b = Flow.BreakNow(id: 3, kind: .recovery, start: h(10, 25), plannedEnd: h(10, 30), wayOut: false, endAsk: false,
                              dueAtStartS: 300)
        p.flow = flow(.recoveryBreak, breakNow: b)
        #expect(IslandTrigger.of(p) == nil)
        p.flow?.breakNow?.endAsk = true
        #expect(IslandTrigger.of(p) == nil)
    }

    @Test func theFinishOpensTheIslandAndASoftStopHoldsIt() {
        var p = payload(now: h(20), lines: [], active: nil)
        // A soft stop's question holds the island, and each new finish asks again.
        p.flow = flow(.finish)
        p.flow?.finish = .init(at: h(20), mode: "soft", proposed: nil, overrunS: 0, needsSetting: false)
        let first = IslandTrigger.of(p)
        #expect(first == IslandTrigger(kind: .finish, id: "finish-\(Int(h(20)))") && first?.holdsOpen == true)
        p.flow?.finish.at = h(20, 30)
        #expect(IslandTrigger.of(p) != first)
        // A hard stop's last minutes open it once on activity, over a running interval too.
        p.flow = flow(.running, interval: interval(.sprint, start: h(19, 40), plannedS: 1500))
        p.flow?.finish = .init(at: h(20), mode: "hard", proposed: nil, overrunS: 0, needsSetting: false, lockAt: h(20), warning: true)
        let hard = IslandTrigger.of(p)
        #expect(hard?.kind == .hardStop && hard?.holdsOpen == false && hard?.waitsForActivity == true)
        // A soft stop's last minutes open it once on activity too, for the lighter notice (backlog 139).
        p.flow?.finish = .init(at: h(20), mode: "soft", proposed: nil, overrunS: 0, needsSetting: false, softWarning: true)
        let soft = IslandTrigger.of(p)
        #expect(soft == IslandTrigger(kind: .softStop, id: "soft-\(Int(h(20)))") && soft?.waitsForActivity == true)
        p.flow?.finish = .init(at: h(20), mode: "hard", proposed: nil, overrunS: 0, needsSetting: false, lockAt: h(20), warning: true)
        // A question of the moment comes first.
        p.flow?.moment = .presence
        #expect(IslandTrigger.of(p)?.kind == .presence)
        #expect(IslandMoment(p) == .presence)
        p.flow?.moment = .finish
        #expect(IslandMoment(p) == .finish)
    }

    @Test func backFromABreakAndTheFirstOpenWaitForActivity() {
        var p = payload(now: h(10, 40), lines: [], active: nil)
        p.flow = flow(.home, variant: .backFromBreak,
                      lastBreak: .init(id: 3, kind: .recovery, start: h(10, 25), end: h(10, 30), dueAtStartS: 300, dueAfterS: 0,
                                       extraS: 0, endedBy: "timer"))
        let t = IslandTrigger.of(p)
        #expect(t == IslandTrigger(kind: .backFromBreak, id: "back-3"))
        #expect(t?.waitsForActivity == true && t?.holdsOpen == false)
        p.flow = flow(.home, variant: .firstOpen)
        #expect(IslandTrigger.of(p) == IslandTrigger(kind: .firstOpen, id: "first-2026-10-03"))
        p.flow = flow(.home, variant: .afterInterval)
        #expect(IslandTrigger.of(p) == nil)
    }

    @Test func theBreakSoundPlaysOnceWhenTheCountdownReachesZero() {
        let b = Flow.BreakNow(id: 3, kind: .recovery, start: h(10, 25), plannedEnd: h(10, 30), wayOut: false, endAsk: false,
                              dueAtStartS: 300)
        var before = payload(now: h(10, 29) + 59, lines: [], active: nil)
        before.flow = flow(.recoveryBreak, breakNow: b)
        var ended = payload(now: h(10, 30), lines: [], active: nil)
        ended.flow = flow(.home, variant: .backFromBreak,
                          lastBreak: .init(id: 3, kind: .recovery, start: h(10, 25), end: h(10, 30), dueAtStartS: 300,
                                           dueAfterS: 0, extraS: 0, endedBy: "timer"))
        #expect(BreakEnd.reachedZero(from: before, to: ended))
        #expect(!BreakEnd.reachedZero(from: ended, to: ended))   // once
        ended.flow?.lastBreak?.endedBy = "user"                  // End break is not the countdown's end
        #expect(!BreakEnd.reachedZero(from: before, to: ended))
        var still = payload(now: h(10, 30) + 1, lines: [], active: nil)
        still.flow = flow(.recoveryBreak, breakNow: b)           // the tick has not ended it yet
        #expect(BreakEnd.reachedZero(from: before, to: still))
        var open = before
        open.flow?.breakNow?.plannedEnd = h(10, 25)              // nothing was due: no countdown, no sound
        #expect(!BreakEnd.reachedZero(from: open, to: ended))
    }

    @Test func numbersReadAsOnTheBoards() {
        #expect(FlowFmt.minutes(15.9 * 60) == 15)                // rest due rounds down
        #expect(FlowFmt.left(699.4) == "11:40" && FlowFmt.left(0) == "0:00")
        #expect(FlowFmt.elapsed(699.9) == "11:39")
        #expect(FlowFmt.short(120) == "2m" && FlowFmt.short(45) == "45s" && FlowFmt.short(3900) == "1h 05m")
        #expect(FlowFmt.length(1500) == "25 min" && FlowFmt.length(5400) == "1 h 30 min" && FlowFmt.length(3600) == "1 h")
        #expect(FlowFmt.hourLabel(h(9), tz: "UTC") == "9:00" && FlowFmt.clock(h(12, 45), tz: "UTC") == "12:45")
    }

    @Test func aTimeboxFillsItsLineAndASprintRunsPastItsTarget() {
        let box = IntervalAxis(interval: interval(.timebox, start: h(12, 20), plannedS: 1500), now: h(12, 33), width: 576)
        #expect(abs(box.plannedX - 576) < 1e-9)
        #expect(abs(box.x(h(12, 32) + 30) - 288) < 1e-9)
        let sprint = IntervalAxis(interval: interval(.sprint, start: h(12, 20), plannedS: 1500), now: h(12, 33), width: 500)
        #expect(abs(sprint.plannedX - 400) < 1e-9)               // the target at four fifths
        let late = IntervalAxis(interval: interval(.sprint, start: h(12, 20), plannedS: 1500), now: h(13, 20), width: 500)
        #expect(late.plannedX < 400)                             // the scale stretches
        #expect(late.x(h(13, 20)) <= 500 * 0.96 + 1e-9)          // and now stays on the line
    }

    @Test func theEdgeLineEndsAtTheWallAndASprintRescalesPastItsTarget() {
        // A Timebox fills the width to its end and holds there through the wrap-up countdown.
        let box = EdgeAxis(interval: interval(.timebox, start: h(12, 20), plannedS: 1500), now: h(12, 32) + 30, width: 600)
        #expect(abs(box.frontX - 300) < 1e-9 && box.storey == 0 && !box.reached)
        let over = EdgeAxis(interval: interval(.timebox, start: h(12, 20), plannedS: 1500), now: h(12, 46), width: 600)
        #expect(abs(over.frontX - 600) < 1e-9 && over.storey == 0 && over.reached)
        #expect(over.pieces(h(12, 44), h(12, 46)) == [.init(x: 576, width: 24, storey: 0)])

        // A Sprint's target is the wall: before it, the same scale as a Timebox of that length.
        let before = EdgeAxis(interval: interval(.sprint, start: h(12, 20), plannedS: 1500), now: h(12, 40), width: 600)
        #expect(abs(before.frontX - 480) < 1e-9 && before.storey == 0)
        #expect(before.pieces(h(12, 20), h(12, 30)) == [.init(x: 0, width: 240, storey: 0)])
        #expect(before.pieces(h(12, 30), h(12, 50)) == [.init(x: 240, width: 240, storey: 0)])   // cut at now
        let at = EdgeAxis(interval: interval(.sprint, start: h(12, 20), plannedS: 1500), now: h(12, 45), width: 600)
        #expect(abs(at.frontX - 600) < 1e-9 && at.storey == 0 && at.reached)

        // Past the target the line rescales: the target slides left, the planned part rises
        // a storey, the time past it runs on at the line's height, and room opens on the right.
        let past = EdgeAxis(interval: interval(.sprint, start: h(12, 20), plannedS: 1500), now: h(12, 55), width: 600)
        // 35 min so far, 10 past the target: the width stands for 37.5 min.
        #expect(past.storey == 1 && abs(past.frontX - 560) < 1e-9 && abs(past.targetX - 400) < 1e-9)
        #expect(past.pieces(h(12, 40), h(12, 55)) == [.init(x: 320, width: 80, storey: 1),
                                                      .init(x: 400, width: 160, storey: 0)])
        let late = EdgeAxis(interval: interval(.sprint, start: h(12, 20), plannedS: 1500), now: h(14, 20), width: 600)
        #expect(late.frontX < 600 * 0.85 && late.frontX > 600 * 0.8 && late.targetX < 160)                  // room stays open
        let twice = EdgeAxis(interval: interval(.sprint, start: h(12, 20), plannedS: 1500), now: h(13, 10), width: 600)
        #expect(twice.storey == 1 && twice.frontX < 600)
        #expect(past.pieces(h(12, 10), h(12, 20)).isEmpty && past.pieces(h(13), h(13, 5)).isEmpty)           // outside the interval
    }

    @Test func theCompactIslandKeepsTheNotchWithOneWingForTheRobot() {
        let s = ScreenInfo(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                           visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 949), safeTop: 32,
                           auxiliaryTopLeft: CGRect(x: 0, y: 950, width: 663.5, height: 32),
                           auxiliaryTopRight: CGRect(x: 848.5, y: 950, width: 663.5, height: 32))
        let home = CompactIsland.rect(s, line: false, timer: false)
        #expect(home.minX == 663.5 - 34 && home.width == 185 + 34 && home.height == 33)
        let running = CompactIsland.rect(s, line: true, timer: false)
        #expect(running.height == 33 + 10 && running.maxY == 982)
        #expect(CompactIsland.rect(s, line: true, timer: true).width == 275)
        #expect(CompactIsland.lineWidth(s) == 149)
        #expect(IslandLayout.expandedRect(s, width: 640, contentHeight: 200).midX == 756)
        #expect(IslandLayout.flowWidth(s, wanted: 840) == 840)
    }

    @Test func eachOtherTaskAddsALaneUnderTheLineAndThePointerNearbyFoldsThem() {
        let s = ScreenInfo(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                           visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 949), safeTop: 32,
                           auxiliaryTopLeft: CGRect(x: 0, y: 950, width: 663.5, height: 32),
                           auxiliaryTopRight: CGRect(x: 848.5, y: 950, width: 663.5, height: 32))
        let plain = CompactIsland.rect(s, line: true, timer: false)
        let lanes = CompactIsland.rect(s, line: true, timer: false, lanes: 2)
        #expect(lanes.height == plain.height + 12 && lanes.maxY == plain.maxY)   // it grows downward
        #expect(CompactIsland.laneTop(s, 0) == 33 + 2 + 4 + 3 && CompactIsland.laneTop(s, 1) == CompactIsland.laneTop(s, 0) + 6)
        // Near: under the menu bar, within the island's width plus a margin, up to 40 pt below it.
        #expect(ApproachZone.contains(CGPoint(x: lanes.midX, y: lanes.minY - 30), island: lanes, screen: s))
        #expect(ApproachZone.contains(CGPoint(x: lanes.minX - 20, y: lanes.minY + 2), island: lanes, screen: s))
        #expect(!ApproachZone.contains(CGPoint(x: lanes.midX, y: lanes.minY - 60), island: lanes, screen: s))
        #expect(!ApproachZone.contains(CGPoint(x: lanes.minX - 40, y: lanes.minY), island: lanes, screen: s))
        #expect(!ApproachZone.contains(CGPoint(x: lanes.midX, y: 975), island: lanes, screen: s))   // in the menu bar

        var fold = FoldState(hold: 0.5)
        #expect(fold.pointer(inZone: true) == .fold)
        #expect(fold.pointer(inZone: true) == .none)
        #expect(fold.pointer(inZone: false) == .scheduleUnfold(0.5))
        #expect(fold.pointer(inZone: true) == .cancelUnfold)                      // back before the hold: still folded
        #expect(fold.folded)
        #expect(fold.pointer(inZone: false) == .scheduleUnfold(0.5))
        #expect(fold.holdElapsed() == .unfold)
        #expect(!fold.folded)
    }
}

struct TaskFieldRules {
    private func day() -> Flow {
        var f = flow(.home)
        f.today.dayStart = h(7)
        f.tasks = [
            .init(id: "L1", name: "WER app", emoji: "", totalS: 4320, done: false, busy: false, sessions: 0, spans: [Span(h(8), h(9, 30))], busySpans: []),
            .init(id: "L2", name: "Tutorial review", emoji: "", totalS: 1980, done: false, busy: false, sessions: 0, spans: [Span(h(9), h(9, 20))], busySpans: []),
            .init(id: "L3", name: "Station tutorial", emoji: "", totalS: 1620, done: true, busy: false, sessions: 0, spans: [Span(h(7), h(7, 30))], busySpans: []),
        ]
        f.idle = [.init(session: "s-riff", title: "Sketch the tutorial intro", totalS: 0, open: true)]
        f.earlier = [
            .init(kind: "named", name: "Tutorial draft", at: h(10) - 86_400),
            .init(kind: "session", name: "Outline the tutorial page", session: "s-outline", at: h(16) - 2 * 86_400),
            .init(kind: "named", name: "Buoy report", at: h(21) - 86_400),
        ]
        return f
    }

    @Test func theFieldFindsTodayEarlierDaysAndChatsStartsBeforeContains() {
        let rows = TaskSearch.matches("tuto", flow: day(), now: h(9, 31), tz: "Asia/Bangkok")
        // Names that start with the text first, each by most recent use; then names that contain it.
        // An open chat with no prompt today ranks under what was worked on today and over earlier days.
        #expect(rows.map(\.name) == ["Tutorial review", "Tutorial draft", "Station tutorial", "Sketch the tutorial intro",
                                     "Outline the tutorial page", "New task \"tuto\""])
        // The test's clock starts at 1970, so two days back is 30 December.
        #expect(rows.map(\.note) == ["today · 33m", "yesterday", "done today · 27m", "open chat", "chat · 30 Dec", ""])
        #expect(rows[0].target == .line("L2", done: false) && rows[1].target == .task("Tutorial draft"))
        #expect(rows[2].target == .line("L3", done: true) && rows[3].target == .session("s-riff"))
        #expect(rows[4].target == .session("s-outline") && rows[5].target == .new("tuto"))
        // A task of that very name is continued: no new one is offered. Case and accents aside.
        #expect(TaskSearch.matches("wer APP", flow: day(), now: h(9, 31), tz: nil).map(\.kind) == ["named"])
        #expect(TaskSearch.matches("  ", flow: day(), now: h(9, 31), tz: nil).isEmpty)
    }

    /// Item 058: a click puts the row's task in today's list; what it asks the collector for.
    @Test func aClickOnARowAsksForItsTaskInTodaysList() {
        let rows = TaskSearch.matches("tuto", flow: day(), now: h(9, 31), tz: "Asia/Bangkok")
        #expect(rows.map(TaskSearch.pick) == [
            .line("L2"),                               // a task of today is picked as it stands
            .add(name: "Tutorial draft"),                // yesterday's task joins today under its name
            .reopen("L3"),                             // a task done today opens again
            .addChat(session: "s-riff"),               // an open chat joins as a task under its title
            .addChat(session: "s-outline"),            // and so does a chat from an earlier day
            .add(name: "tuto"),                        // the last row adds the typed text
        ])
    }

    /// Item 058: Add shows only while the text finds nothing; with a match the last row adds.
    @Test func addShowsOnlyWhenTheTextFindsNothing() {
        func offers(_ text: String) -> Bool {
            TaskSearch.offersAdd(text, rows: TaskSearch.matches(text, flow: day(), now: h(9, 31), tz: "Asia/Bangkok"))
        }
        #expect(!offers("tuto"))                       // five matches and the New task row
        #expect(!offers("wer app"))                    // the task of that very name
        #expect(offers("Quarterly plan"))              // nothing found: the New task row alone, and Add
        #expect(!offers("") && !offers("   "))
        #expect(TaskSearch.matches("Quarterly plan", flow: day(), now: h(9, 31), tz: nil).map(\.kind) == ["new"])
    }

    @Test func earlierTasksFillTheListToFive() {
        var f = day()
        #expect(TaskSearch.earlierRows(f, now: h(9, 31), tz: "Asia/Bangkok").map(\.name) == ["Tutorial draft", "Buoy report"])
        f.tasks = []
        f.earlier = (1...7).map { .init(kind: "named", name: "Task \($0)", at: h(10) - Double($0) * 86_400) }
        #expect(TaskSearch.earlierRows(f, now: h(9, 31), tz: "Asia/Bangkok").count == 5)
        #expect(TaskSearch.dayNote(h(10) - 86_400, now: h(9, 31), tz: "Asia/Bangkok") == "yesterday")
        #expect(TaskSearch.dayNote(h(9), now: h(9, 31), tz: "Asia/Bangkok") == "today")
    }

    @Test func theRestAheadAndTheStopsBeforeAMeeting() {
        // Five minutes due and fifty planned: ten more, fifteen in all.
        #expect(RestAhead.addedS(minutes: 50, ratio: 5) == 600)
        #expect(RestAhead.breakS(minutes: 50, dueS: 300, ratio: 5) == 900)
        // An hour to the meeting with five due: 45 minutes and its 14 of rest end a minute before it.
        #expect(RestAhead.fitsWithBreak(untilS: 3600, dueS: 300, ratio: 5) == 45)
        #expect(RestAhead.meetingStops(meetingStart: h(10, 30), now: h(9, 30), dueS: 300, ratio: 5, range: 5...120) == [60, 45])
        #expect(RestAhead.meetingStops(meetingStart: nil, now: h(9, 30), dueS: 300, ratio: 5, range: 5...120).isEmpty)
    }
}

/// Backlog 138 and 135: the flag's rule, and one hour scale for the morning screen's two lines.
@Suite struct FinishOnTheLines {
    @Test func theFinishIsSettledBySettingOrDismissing() {
        var f = Flow.Finish(at: 1000, mode: "soft", proposed: nil, overrunS: 0, needsSetting: false, usual: true)
        #expect(!f.settled)
        f.usual = false
        #expect(f.settled)
        f = Flow.Finish(at: nil, mode: nil, proposed: "18:00", overrunS: 0, needsSetting: true)
        #expect(!f.settled)
        f.dismissed = true
        #expect(f.settled)
    }

    @Test func yesterdayAndTodayShareOneHourScale() {
        let tz = 7 * 3600.0
        // Today from 06:40 local to a 20:00 finish; yesterday from 05:10 to 22:15, finish 20:00.
        let day = 86_400.0 * 20_000 - tz
        let now = day + 6 * 3600 + 40 * 60
        var y = Flow.Yesterday(dayLine: [], intervals: 0, intervalS: 0, screenS: 0, restS: 0,
                               dayStart: day - 86_400 + 5 * 3600 + 10 * 60, finishedAt: day - 86_400 + 22 * 3600 + 15 * 60)
        y.finish = day - 86_400 + 20 * 3600
        let a = WholeDayAxis(dayStart: now, now: now, finish: day + 20 * 3600, tzOffset: tz, width: 700,
                             yesterday: WholeDayAxis.span(of: y))
        #expect(a.start == day + 5 * 3600 && a.end == day + 22 * 3600 + 15 * 60)
        // The same clock time sits at the same x on both lines.
        #expect(a.xYesterday(y.finish!) == a.x(day + 20 * 3600))
        #expect(a.xYesterday(y.dayStart) > 0 && a.xYesterday(y.finishedAt) == 700)
        // Without yesterday the axis is today's alone.
        let alone = WholeDayAxis(dayStart: now, now: now, finish: day + 20 * 3600, tzOffset: tz, width: 700)
        #expect(alone.start == day + 6 * 3600)
    }
}
