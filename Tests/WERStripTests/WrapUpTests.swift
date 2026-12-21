import Foundation
import Testing
@testable import WERCore
@testable import WERStrip

// The wrap-up of the interval that just ended (option B of the design batch).

private func flow(variant: Flow.HomeVariant, last: Flow.IntervalNow?, unit: String? = "sessions", lastBreak: Flow.BreakDone? = nil,
                  dueS: Double = 0, stack: Flow.Stack? = nil) -> Flow {
    var f = Flow(moment: .home, homeVariant: variant,
                 rest: .init(dueS: dueS, strongS: 1200, stepS: 600, strong: false, ratio: 5, strongAt: nil),
                 dayLine: [], tasks: [], prep: .init(line: nil, mode: .sprint, plannedS: 600, presetsS: [600, 900, 1500]),
                 bots: .init(running: 0, peakToday: 0, peakAt: nil),
                 finish: .init(at: nil, mode: nil, proposed: nil, overrunS: 0, needsSetting: false),
                 today: .init(screenS: 0, awayS: 0, restTakenS: 0, extraRestS: 0, intervalS: 0, intervals: 0, longestStretchS: 0,
                              switches: 0, dayStart: 0),
                 unit: unit, stack: stack)
    f.lastInterval = last
    f.lastBreak = lastBreak
    return f
}

private func lane(_ line: String, _ name: String, session: String?, _ spans: [(Double, Double)]) -> Flow.Lane {
    .init(line: line, name: name, kind: "session", session: session, totalS: spans.reduce(0) { $0 + $1.1 - $1.0 },
          spans: spans.map { Span($0.0, $0.1) })
}

private func sprint(id: Int = 7, lengthS: Double = 1200, plannedS: Double = 600, onS: Double = 900, lanes: [Flow.Lane] = [],
                    switches: Int = 0, closedAt: Double? = nil, coordination: Bool? = nil, line: String? = "L1") -> Flow.IntervalNow {
    .init(id: id, mode: .sprint, line: line, name: "Tutorial draft", emoji: nil, start: 1000, plannedS: plannedS, end: 1000 + lengthS,
          endedBy: closedAt == nil ? "end" : "task_done", onTaskS: onS, elsewhereS: lengthS - onS, segments: [], branches: [],
          lanes: lanes, switches: switches, coordination: coordination, closedAt: closedAt)
}

@Suite struct WrapUpPlanTests {
    @Test func theWrapUpShowsAfterAnIntervalUntilItWasLeft() {
        let i = sprint()
        #expect(WrapUpPlan.interval(flow(variant: .afterInterval, last: i), firstOpen: false, seen: nil)?.id == 7)
        // Left by Today: the same interval's wrap-up does not come back.
        #expect(WrapUpPlan.interval(flow(variant: .afterInterval, last: i), firstOpen: false, seen: 7) == nil)
        // An earlier interval's mark does not hide this one's.
        #expect(WrapUpPlan.interval(flow(variant: .afterInterval, last: i), firstOpen: false, seen: 6)?.id == 7)
    }

    /// The interval's other sessions keep their place once closed, and one closed before
    /// the end, or looked at for a moment, is not offered.
    @Test func theOtherSessionsWaitToBeClosed() {
        func row(_ id: String, closedAt: Double? = nil) -> Flow.TaskRow {
            .init(id: id, name: id, emoji: "", totalS: 60, done: false, busy: false, sessions: 1, spans: [], busySpans: [], kind: "session",
                  open: true, members: [.init(session: "s\(id)", title: id, totalS: 60, open: true, joinedAt: 0, closedAt: closedAt)],
                  app: nil, unit: "session", joinedAt: 0, closedAt: closedAt, openSpans: [])
        }
        var i = sprint(lanes: [lane("L2", "Inbox", session: "sL2", [(1100, 1200)]), lane("L3", "Calendar", session: "sL3", [(1300, 1400)]),
                               lane("L4", "Early", session: "sL4", [(1010, 1100)]), lane("L5", "Glance", session: "sL5", [(1500, 1505)])])
        i.session = "a"
        i.members = [.init(session: "a", title: "Main", totalS: 600, open: true, joinedAt: 0, closedAt: 2200),
                     .init(session: "b", title: "Linked", totalS: 0, open: true, joinedAt: 0),
                     .init(session: "c", title: "Not today", totalS: 0, open: true)]
        var f = flow(variant: .afterInterval, last: i)
        f.tasks = [row("L2"), row("L3", closedAt: 2300), row("L4", closedAt: 1500), row("L5")]
        let o = WrapUpPlan.others(f, i)
        #expect(o.map(\.name) == ["Linked", "Inbox", "Calendar"] && o.map(\.closed) == [false, false, true])
        #expect(o.map(\.session) == ["b", "sL2", "sL3"] && o[0].totalS == nil)
        #expect(WrapUpPlan.mainClosedAt(i) == 2200 && i.closedAt == nil)
    }

    @Test func backFromABreakItShowsOnceForTheIntervalTheBreakEnded() {
        let i = sprint()
        #expect(WrapUpPlan.interval(flow(variant: .backFromBreak, last: i), firstOpen: false, seen: nil)?.id == 7)
        #expect(WrapUpPlan.interval(flow(variant: .backFromBreak, last: i), firstOpen: false, seen: 7) == nil)
    }

    @Test func noWrapUpAtPlainHomeAtTheFirstOpenOrInADayCountedInTasks() {
        let i = sprint()
        #expect(WrapUpPlan.interval(flow(variant: .plain, last: i), firstOpen: false, seen: nil) == nil)
        #expect(WrapUpPlan.interval(flow(variant: .done, last: i), firstOpen: false, seen: nil) == nil)
        #expect(WrapUpPlan.interval(flow(variant: .afterInterval, last: i), firstOpen: true, seen: nil) == nil)
        #expect(WrapUpPlan.interval(flow(variant: .afterInterval, last: i, unit: "tasks"), firstOpen: false, seen: nil) == nil)
        #expect(WrapUpPlan.interval(flow(variant: .afterInterval, last: nil), firstOpen: false, seen: nil) == nil)
    }

    // Backlog 122: a reward is a mark on the figure it is about.

    @Test func highFocusMarksTheShareFromNinetyPercentOverTenMinutes() {
        // 100%, and anything from the threshold up, over an interval of ten minutes or more.
        #expect(WrapUpPlan.marks(sprint(lengthS: 1200, onS: 1200), now: 5000).highFocus)
        #expect(WrapUpPlan.marks(sprint(lengthS: 1200, onS: 1200 * Celebration.highFocus), now: 5000).highFocus)
        #expect(!WrapUpPlan.marks(sprint(lengthS: 1200, onS: 1200 * Celebration.highFocus - 2), now: 5000).highFocus)
        // A short interval earns nothing, however clean; neither does one on no session, or a coordination interval.
        #expect(!WrapUpPlan.marks(sprint(lengthS: 599, onS: 599), now: 5000).highFocus)
        #expect(!WrapUpPlan.marks(sprint(lengthS: 1200, onS: 1200, line: nil), now: 5000).highFocus)
        #expect(WrapUpPlan.marks(sprint(lengthS: 1200, onS: 1200, coordination: true), now: 5000) == WrapUpPlan.Marks())
        #expect(Celebration.highFocus == 0.9)
    }

    @Test func theWeeksBarsShowOnlyWithTheirTags() {
        var i = sprint(lengthS: 1500, onS: 1500, closedAt: 2500)
        i.weekRunsS = [600, 900, 1500]
        i.weekClosed = [2, 3, 4]
        i.tags = [Celebration.unbroken, Celebration.closed]
        var m = WrapUpPlan.marks(i, now: 5000)
        #expect(m.closed && m.highFocus && m.weekRunsS == nil && m.weekClosed == nil)
        i.tags = [Celebration.unbroken, Celebration.bestWeek, Celebration.closed, Celebration.mostClosedWeek]
        m = WrapUpPlan.marks(i, now: 5000)
        #expect(m.weekRunsS == [600, 900, 1500] && m.weekClosed == [2, 3, 4])
        // A session left open has no closed mark.
        #expect(!WrapUpPlan.marks(sprint(), now: 5000).closed)
    }

    @Test func theFiguresCountTheShareTheOverrunAndTheSessionsThatTookTime() {
        let lanes = [lane("L2", "Tide desk", session: "s2", [(1100, 1250), (1400, 1500)]), lane("L3", "Inbox", session: "s3", [(1600, 1650)]),
                     lane("L4", "A glance", session: "s4", [(1700, 1710)])]
        let f = WrapUpPlan.figures(sprint(lengthS: 1200, plannedS: 600, onS: 900, lanes: lanes, switches: 6), now: 5000)
        #expect(f.share == 0.75)
        #expect(f.onS == 900 && f.lengthS == 1200 && f.plannedS == 600)
        #expect(f.overS == 600)
        #expect(f.switches == 6)
        // The interval's own session and the two lanes of 15 seconds or more.
        #expect(f.sessions == 3)
        // Under a minute past the plan is no overrun.
        #expect(WrapUpPlan.figures(sprint(lengthS: 630, plannedS: 600, onS: 630), now: 5000).overS == nil)
    }

    @Test func aCoordinationIntervalHasNoShareAndNoTags() {
        let i = sprint(coordination: true)
        #expect(WrapUpPlan.figures(i, now: 5000).share == nil)
        #expect(WrapUpPlan.tags(i).isEmpty)
    }

    @Test func tenMinutesWithNoSwitchIsUnbrokenAndDoneIsClosed() {
        #expect(WrapUpPlan.tags(sprint(lengthS: 600, onS: 600)) == [.unbroken])
        #expect(WrapUpPlan.tags(sprint(lengthS: 599, onS: 599)).isEmpty)
        #expect(WrapUpPlan.tags(sprint(lengthS: 900, onS: 900, switches: 1)).isEmpty)
        #expect(WrapUpPlan.tags(sprint(lengthS: 900, onS: 900, closedAt: 1900)) == [.unbroken, .closed])
        // An interval on no session yet has nothing to stay on.
        #expect(WrapUpPlan.tags(sprint(lengthS: 900, onS: 900, line: nil)).isEmpty)
    }

    // Backlog 117: a glance shows in the figures, is never rounded away, and ends "Unbroken".
    @Test func aGlanceCountsInTheFiguresAndEndsUnbroken() {
        var i = sprint(lengthS: 6000, onS: 5990)
        i.segments = [.init(start: 1000, end: 3000, kind: .main), .init(start: 3000, end: 3010, kind: .glance, app: "com.openai.codex"),
                      .init(start: 3010, end: 7000, kind: .main)]
        let f = WrapUpPlan.figures(i, now: 9000)
        #expect(f.glances == 1 && f.switches == 0 && f.sessions == 1)
        #expect(IntervalFigures.glances(i).map(\.app) == ["com.openai.codex"])
        // Ten seconds of a hundred minutes is 99.8%: the figure reads 99, not 100.
        #expect(IntervalFigures.share(i) == 99)
        #expect(WrapUpPlan.tags(i).isEmpty)
        i.coordination = true
        #expect(WrapUpPlan.figures(i, now: 9000).glances == 0)
    }

    @Test func aShareUnderAHundredNeverReadsAHundred() {
        #expect(IntervalFigures.percent(1) == 100)
        #expect(IntervalFigures.percent(0.9999) == 99)
        #expect(IntervalFigures.percent(0.995) == 99)
        #expect(IntervalFigures.percent(0.994) == 99)
        #expect(IntervalFigures.percent(0.914) == 91)
        #expect(IntervalFigures.percent(0) == 0)
        #expect(IntervalFigures.share(sprint(lengthS: 600, onS: 600)) == 100)
    }

    @Test func theEnginesTagsLeadWhenThePayloadCarriesThem() {
        var i = sprint(lengthS: 900, onS: 900, closedAt: 1900)
        i.tags = [Celebration.unbroken, Celebration.bestWeek, Celebration.closed, Celebration.mostClosedWeek, "a_later_tag"]
        #expect(WrapUpPlan.tags(i) == [.unbroken, .bestWeek, .closed, .mostClosedWeek])
        // An empty list from the engine means no tag, whatever the figures say.
        i.tags = []
        #expect(WrapUpPlan.tags(i).isEmpty)
    }

    @Test func theBreakHasItsTwoKindsOnlyAfterASprintWithRestDue() {
        #expect(WrapUpPlan.breakHasKinds(sprint(), dueS: 300))
        #expect(!WrapUpPlan.breakHasKinds(sprint(), dueS: 30))
        var t = sprint()
        t.mode = .timebox
        #expect(!WrapUpPlan.breakHasKinds(t, dueS: 300))
    }

    @Test func aLaneDroppedOnAnotherGroupsTheTwoByPreparationsRules() {
        let rows = LanePlan.rows([lane("L2", "Tide desk", session: "s2", [(1100, 1250)]), lane("L3", "Inbox", session: "s3", [(1600, 1650)]),
                                  lane("L9", "Benchmark group", session: nil, [(1700, 1760)])], sessions: true)
        // A session onto a session, and a session onto a group: it joins that line.
        #expect(WrapUpPlan.drop(rows[1], onto: rows[0]) == .add(session: "s3", onto: "L2"))
        #expect(WrapUpPlan.drop(rows[0], onto: rows[2]) == .add(session: "s2", onto: "L9"))
        // A group onto a session does nothing; a lane onto itself or onto no lane neither.
        #expect(WrapUpPlan.drop(rows[2], onto: rows[0]) == .none)
        #expect(WrapUpPlan.drop(rows[0], onto: rows[0]) == .none)
        #expect(WrapUpPlan.drop(rows[0], onto: nil) == .none)
    }

    @Test func theMergedLastRowNeitherDragsNorTakesADrop() {
        let lanes = (2...8).map { lane("L\($0)", "Session \($0)", session: "s\($0)", [(1100, 1160)]) }
        let rows = LanePlan.rows(lanes, sessions: true)
        #expect(rows.count == 5 && rows[4].line.isEmpty)
        #expect(WrapUpPlan.dragged(rows[4]) == nil)
        #expect(WrapUpPlan.drop(rows[0], onto: rows[4]) == .none)
        #expect(WrapUpPlan.drop(rows[4], onto: rows[0]) == .none)
    }
}

@Suite struct FocusRingTests {
    @Test func theRingIsYellowAtFullAndGreyFromHalfDown() {
        #expect(FocusRing.color(1) == 0xE8F21F)
        #expect(FocusRing.color(0.5) == 0x6E6E76)
        #expect(FocusRing.color(0.25) == 0x6E6E76)
        #expect(FocusRing.fade(0.75) == 0.5)
        // Halfway between the two at 75%.
        #expect(FocusRing.color(0.75) == 0xABB04B)
    }
}

@Suite struct CompactFaceTests {
    private func running(_ i: Flow.IntervalNow?, moment: Flow.Moment = .running, breakNow: Flow.BreakNow? = nil) -> Flow {
        var f = flow(variant: .plain, last: nil)
        f.moment = moment
        f.interval = i
        f.breakNow = breakNow
        return f
    }

    private func live(onS: Double, elsewhereS: Double, coordination: Bool? = nil, line: String? = "L1") -> Flow.IntervalNow {
        .init(id: 3, mode: .sprint, line: line, name: "Tutorial draft", emoji: nil, start: 1000, plannedS: 900, onTaskS: onS,
              elsewhereS: elsewhereS, segments: [], branches: [], coordination: coordination)
    }

    @Test func theRingShowsTheShareWhileAnIntervalOnASessionRuns() {
        #expect(CompactFace.shown(.ring, flow: running(live(onS: 640, elsewhereS: 360))) == .ring(0.64))
        // Before any time is counted the ring is full.
        #expect(CompactFace.shown(.ring, flow: running(live(onS: 0, elsewhereS: 0))) == .ring(1))
        // No one session to stay on: no ring.
        #expect(CompactFace.shown(.ring, flow: running(live(onS: 600, elsewhereS: 0, coordination: true))) == .nothing)
        #expect(CompactFace.shown(.ring, flow: running(live(onS: 600, elsewhereS: 0, line: nil))) == .nothing)
        #expect(CompactFace.shown(.ring, flow: running(nil, moment: .home)) == .nothing)
        #expect(CompactFace.shown(.ring, flow: nil) == .nothing)
    }

    @Test func aBreakHasTheTimerAndNoRing() {
        let b = Flow.BreakNow(id: 1, kind: .recovery, start: 2000, plannedEnd: 2300, wayOut: true, endAsk: false, dueAtStartS: 300)
        let f = running(nil, moment: .recoveryBreak, breakNow: b)
        #expect(CompactFace.shown(.ring, flow: f) == .nothing)
        #expect(CompactFace.shown(.timer, flow: f) == .timer)
    }

    @Test func theCupShowsThroughAnIntervalFromEmptyWhereTheSettingAsksForIt() {
        // Backlog 104: Rest is a fourth value of the setting.
        var f = running(live(onS: 600, elsewhereS: 0))
        f.rest = .init(dueS: 0, strongS: 1200, stepS: 600, strong: false, ratio: 5, strongAt: nil)
        #expect(CompactFace.shown(.rest, flow: f) == .rest(0))
        f.rest.dueS = 900
        #expect(CompactFace.shown(.rest, flow: f) == .rest(0.75))
        #expect(CompactFace.shown(.rest, flow: running(nil, moment: .home)) == .nothing)
        let b = Flow.BreakNow(id: 1, kind: .recovery, start: 2000, plannedEnd: 2300, wayOut: true, endAsk: false, dueAtStartS: 300)
        #expect(CompactFace.shown(.rest, flow: running(nil, moment: .recoveryBreak, breakNow: b)) == .nothing)
    }

    @Test func theCupStandsRightOfTheFaceFromHalfFull() {
        var f = running(live(onS: 600, elsewhereS: 0))
        f.rest = .init(dueS: 590, strongS: 1200, stepS: 600, strong: false, ratio: 5, strongAt: nil)
        #expect(!RestMarkPlan.besideFace(f, face: .ring))
        f.rest.dueS = 600
        #expect(RestMarkPlan.besideFace(f, face: .ring) && RestMarkPlan.besideFace(f, face: .nothing) && RestMarkPlan.besideFace(f, face: .timer))
        // Where the cup is the face itself, it does not stand twice.
        #expect(!RestMarkPlan.besideFace(f, face: .rest))
        // Only while an interval runs.
        #expect(!RestMarkPlan.besideFace(running(nil, moment: .home), face: .ring))
        // Full at the strong threshold; steam from 24 and from 30 minutes due.
        f.rest.dueS = 1200
        #expect(RestMarkPlan.level(f.rest) == 1 && RestMarkPlan.wisps(1) == 0)
        #expect(RestMarkPlan.wisps(1.2) == 1 && RestMarkPlan.wisps(1.49) == 1 && RestMarkPlan.wisps(1.5) == 2)
    }

    @Test func theTimerShowsWhileAnIntervalRunsAndNothingShowsNothing() {
        let f = running(live(onS: 600, elsewhereS: 0))
        #expect(CompactFace.shown(.timer, flow: f) == .timer)
        #expect(CompactFace.shown(.nothing, flow: f) == .nothing)
        #expect(CompactFace.shown(.timer, flow: running(nil, moment: .home)) == .nothing)
    }
}

@Suite struct EndPlanTests {
    @Test func aTimeboxShortensToFiveMinuteLengthsStillAhead() {
        // 25 minutes, 5:23 in: 10, 15, and 20 minutes are left to pick.
        #expect(EndPlan.shorter(elapsedS: 323, plannedS: 1500) == [600, 900, 1200])
        // 9:30 in, ten minutes is under a minute away: it is not offered.
        #expect(EndPlan.shorter(elapsedS: 570, plannedS: 1500) == [900, 1200])
        // Past twenty minutes of twenty-five, nothing shorter is left.
        #expect(EndPlan.shorter(elapsedS: 1210, plannedS: 1500).isEmpty)
        #expect(EndPlan.shorter(elapsedS: 60, plannedS: 600) == [300])
    }

    @Test func aSprintTakesItsTargetOrAFiveMinuteLengthAsItsEnd() {
        // 15 minutes planned, 11:46 in: the target, then every five minutes to 35 (backlog 140).
        #expect(EndPlan.timebox(elapsedS: 706, plannedS: 900) == [900, 1200, 1500, 1800, 2100])
        #expect(EndPlan.initial(elapsedS: 706, plannedS: 900) == 900)
        // Past its target of 10 minutes at 16:10: the next length is 20 minutes.
        #expect(EndPlan.timebox(elapsedS: 970, plannedS: 600) == [1200, 1500, 1800, 2100, 2400])
        #expect(EndPlan.initial(elapsedS: 970, plannedS: 600) == 1200)
        // A target off the five-minute grid stays a choice while it is ahead.
        #expect(EndPlan.timebox(elapsedS: 100, plannedS: 720).contains(720))
    }

    @Test func bothKindsTakeTheirStopsFromOnePlace() {
        #expect(EndPlan.choices(mode: .timebox, elapsedS: 323, plannedS: 1500) == [600, 900, 1200, 1500])
        #expect(EndPlan.choices(mode: .timebox, elapsedS: 1210, plannedS: 1500).isEmpty)
        #expect(EndPlan.choices(mode: .sprint, elapsedS: 706, plannedS: 900) == EndPlan.timebox(elapsedS: 706, plannedS: 900))
    }

    @Test func theLineOfEndsGrowsWhenTheHandleIsLetGoOnItsLastStop() {
        let choices = EndPlan.timebox(elapsedS: 706, plannedS: 900)
        #expect(EndPlan.grown(lengthS: 1500, choices: choices) == nil)
        #expect(EndPlan.grown(lengthS: 2100, choices: choices) == 3300)
        #expect(EndPlan.timebox(elapsedS: 706, plannedS: 900, reachS: 3300).last == 3300)
    }

    @Test func theHandleSnapsToTheNearestChoice() {
        #expect(EndPlan.snap(1000, to: [600, 900, 1200]) == 900)
        #expect(EndPlan.snap(100, to: [600, 900, 1200]) == 600)
        #expect(EndPlan.snap(5000, to: [600, 900, 1200]) == 1200)
        #expect(EndPlan.snap(700, to: []) == nil)
        #expect(EndPlan.minutesFromNow(lengthS: 900, elapsedS: 323) == (900.0 - 323) / 60)
    }
}

@Suite struct LengthStopsTests {
    @Test func aStopFallsEveryFiveMinutes() {
        let stops = LengthStops.stops()
        #expect(stops.first == 5 && stops.last == 120 && stops.count == 24)
        #expect(LengthStops.stops(10...30) == [10, 15, 20, 25, 30])
    }

    @Test func aMeetingAheadAddsAStopOfItsOwn() {
        #expect(LengthStops.stops(10...30, extra: [23, 25, 44]) == [10, 15, 20, 23, 25, 30])
    }

    @Test func theHandleTakesTheNearestStop() {
        let stops = LengthStops.stops()
        #expect(LengthStops.snap(27.4, to: stops) == 25)
        #expect(LengthStops.snap(27.6, to: stops) == 30)
        #expect(LengthStops.snap(0, to: stops) == 5)
        #expect(LengthStops.snap(500, to: stops) == 120)
        #expect(LengthStops.snap(12, to: []) == nil)
    }

    @Test func theKeysStepFromStopToStop() {
        #expect(LengthStops.step(25, stops: [20, 25, 30], up: true) == 30)
        #expect(LengthStops.step(25, stops: [20, 25, 30], up: false) == 20)
        #expect(LengthStops.step(30, stops: [20, 25, 30], up: true) == 30)
    }
}

@Suite struct RobotPlanTests {
    private func running(_ kinds: [Flow.Segment.Kind], moment: Flow.Moment = .running) -> Flow {
        var f = flow(variant: .plain, last: nil)
        f.moment = moment
        var at = 1000.0
        let segments = kinds.map { kind -> Flow.Segment in
            defer { at += 300 }
            return Flow.Segment(start: at, end: at + 300, kind: kind)
        }
        f.interval = .init(id: 3, mode: .sprint, line: "L1", name: "Tutorial draft", emoji: nil, start: 1000, plannedS: 1500, onTaskS: 300,
                           elsewhereS: 0, segments: segments, branches: [])
        return f
    }

    @Test func theRobotSleepsWhileAGapWaitsForItsAnswer() {
        // The interval's last stretch is a gap with no answer.
        #expect(RobotPlan.asleep(running([.main, .pending])))
        // The presence question is open.
        #expect(RobotPlan.asleep(running([.main], moment: .presence)))
    }

    @Test func itIsAwakeWhileWorkGoesOnAndOutsideAnInterval() {
        #expect(!RobotPlan.asleep(running([.main, .branch, .main])))
        // An earlier gap that was answered leaves the robot awake.
        #expect(!RobotPlan.asleep(running([.pending, .main])))
        #expect(!RobotPlan.asleep(flow(variant: .plain, last: nil)))
        #expect(!RobotPlan.asleep(nil))
    }

    @Test func theIslandOpensOnceForTheGapTheRobotSleepsOn() {
        // A gap with no question yet carries a key that stays the same as it grows.
        let key = RobotPlan.sleepingGap(running([.main, .pending]))
        #expect(key == "3-1300000")
        var longer = running([.main, .pending])
        longer.interval?.segments[1].end += 120
        #expect(RobotPlan.sleepingGap(longer) == key)
        // The question opens the island by itself; work and an answered gap need nothing.
        #expect(RobotPlan.sleepingGap(running([.main], moment: .presence)) == nil)
        #expect(RobotPlan.sleepingGap(running([.main, .branch, .main])) == nil)
        #expect(RobotPlan.sleepingGap(running([.pending, .main])) == nil)
        #expect(RobotPlan.sleepingGap(nil) == nil)
    }
}

@Suite struct OutsidePlanTests {
    @Test func theOutlineRunsAtTheScaleOfTheSprintNotStartedAndRescalesPastIt() {
        #expect(OutsidePlan.scaleS(seconds: 300, plannedS: 900) == 900)
        #expect(OutsidePlan.scaleS(seconds: 900, plannedS: 900) == 900)
        #expect(OutsidePlan.scaleS(seconds: 1200, plannedS: 900) == 1500)
        #expect(OutsidePlan.scaleS(seconds: 60, plannedS: 0) == 900)
    }
}
