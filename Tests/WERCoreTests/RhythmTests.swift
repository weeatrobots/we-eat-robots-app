import Foundation
import Testing
@testable import WERCore

/// Minutes as seconds.
private func m(_ minutes: Double) -> Double { minutes * 60 }

private func balance(_ i: Rhythm.Input, carry: Double = 0, ratio: Double = 5) -> (spans: Rhythm.Spans, points: [Rhythm.Point], due: Double) {
    let s = Rhythm.spans(i)
    let p = Rhythm.timeline(carry: carry, spans: s, window: i.window, ratio: ratio)
    return (s, p, Rhythm.due(p, at: i.window.end))
}

struct RestBalance {
    @Test func aHundredMinutesOfScreenTimeOwesTwenty() {
        let r = balance(.init(window: Span(0, m(100)), input: [Span(0, m(100))]))
        #expect(r.spans.screen.total == m(100))
        #expect(r.due == m(20))
        #expect(RestPolicy().strongS == m(20))
    }

    @Test func seventyFiveWorkedAndFiveAwayLeavesTen() {
        let r = balance(.init(window: Span(0, m(80)), input: [Span(0, m(75)), Span(m(80), m(80))]))
        #expect(r.spans.rest.total == m(5))
        #expect(abs(r.due - m(10)) < 0.001)
    }

    @Test func theBalanceNeverGoesBelowZeroAndEarnsAgainFromZero() {
        let r = balance(.init(window: Span(0, m(60)), input: [Span(0, m(5)), Span(m(50), m(60))]))
        #expect(abs(Rhythm.due(r.points, at: m(5)) - m(1)) < 0.001)
        #expect(Rhythm.due(r.points, at: m(6)) == 0)             // one minute away repaid it
        #expect(Rhythm.due(r.points, at: m(50)) == 0)
        #expect(abs(r.due - m(2)) < 0.001)
        #expect(r.points.allSatisfy { $0.due >= 0 })
    }

    @Test func aPauseUnderTheThresholdIsScreenTimeAndOneAtTheThresholdIsNot() {
        let short = balance(.init(window: Span(0, 600), input: [Span(0, 300), Span(419, 600)]))
        #expect(short.spans.screen.total == 600)
        #expect(short.spans.gaps.isEmpty)
        let long = balance(.init(window: Span(0, 600), input: [Span(0, 300), Span(420, 600)]))
        #expect(long.spans.screen.total == 480)
        #expect(long.spans.gaps == [Rhythm.Gap(span: Span(300, 420), ended: true)])
        #expect(long.spans.rest.spans == [Span(300, 420)])
    }

    @Test func theLastStretchCountsWhileItIsShortAndBecomesAGapWhenItIsNot() {
        let near = Rhythm.spans(.init(window: Span(0, 419), input: [Span(0, 300)]))
        #expect(near.screen.total == 419)
        #expect(near.ongoing == nil)
        let far = Rhythm.spans(.init(window: Span(0, 420), input: [Span(0, 300)]))
        #expect(far.screen.total == 300)
        #expect(far.ongoing == Rhythm.Gap(span: Span(300, 420), ended: false))
        #expect(far.question == nil)
    }

    @Test func aPendingGapNeitherEarnsNorRepays() {
        // An interval runs from 0; input stops at 10 minutes and comes back at 20.
        var i = Rhythm.Input(window: Span(0, m(20)), input: [Span(0, m(10)), Span(m(20), m(20))], running: Span(0, m(20)))
        let pending = balance(i)
        #expect(pending.spans.pending.spans == [Span(m(10), m(20))])
        #expect(pending.spans.question?.span == Span(m(10), m(20)))
        #expect(abs(pending.due - m(2)) < 0.001)
        #expect(abs(Rhythm.due(pending.points, at: m(15)) - m(2)) < 0.001)
        // Still here: the gap is screen time.
        i.answers = [.init(gapStart: m(10), gapEnd: m(20), here: true)]
        let here = balance(i)
        #expect(here.spans.pending.total == 0 && here.spans.question == nil)
        #expect(abs(here.due - m(4)) < 0.001)
        // Left at minute 19: screen time until then, rest after.
        i.answers = [.init(gapStart: m(10), gapEnd: m(20), here: false, leftAt: m(19))]
        let left = balance(i)
        #expect(left.spans.screen.total == m(19))
        #expect(abs(left.due - (m(19) / 5 - m(1))) < 0.001)
        // The same gap outside an interval is rest at once.
        i.answers = []
        i.running = nil
        let outside = balance(i)
        #expect(outside.spans.pending.total == 0 && outside.spans.unanswered.isEmpty)
        #expect(outside.due == 0)
    }

    @Test func aGapStillLastingInsideAnIntervalIsPendingWithoutAQuestion() {
        let s = Rhythm.spans(.init(window: Span(0, m(20)), input: [Span(0, m(10))], running: Span(m(2), m(20))))
        #expect(s.pending.spans == [Span(m(10), m(20))])
        #expect(s.unanswered.count == 1)
        #expect(s.question == nil)
    }

    @Test func breaksLocksAndDisplaySleepAreNeverScreenTime() {
        let r = balance(.init(window: Span(0, 1000), input: [Span(0, 1000)], blocked: [Span(100, 200)], breaks: [Span(500, 600)]))
        #expect(r.spans.screen.total == 800)
        #expect(r.spans.rest.spans == [Span(100, 200), Span(500, 600)])
    }

    @Test func pointerInputAfterAWakeDoesNotCountUntilAKey() {
        let s = Rhythm.spans(.init(window: Span(0, 2000), input: [Span(0, 300), Span(1000, 1500), Span(1600, 2000)],
                                   key: [Span(0, 300), Span(1700, 1700)], wakes: [900]))
        #expect(s.screen.spans == [Span(0, 300), Span(1700, 2000)])
    }

    @Test func aDayOpensWithThePreviousBalanceLessTheTimeBetween() {
        #expect(Rhythm.carry(closing: 900, closedAt: 100, opensAt: 400) == 600)
        #expect(Rhythm.carry(closing: 900, closedAt: 100, opensAt: 5000) == 0)
        #expect(Rhythm.carry(closing: 900, closedAt: 100, opensAt: 100) == 900)
        let r = balance(.init(window: Span(1000, 1500), input: [Span(1000, 1500)]), carry: 600)
        #expect(r.points.first == Rhythm.Point(t: 1000, due: 600))
        #expect(r.due == 700)
    }

    @Test func extraRestRunsFromThePlannedEndToTheFirstInputCappedAtAnHour() {
        #expect(Rhythm.extraRest(start: 0, plannedEnd: 600, end: 600, firstInputAfterPlanned: 780, now: 2000) == 180)
        #expect(Rhythm.extraRest(start: 0, plannedEnd: 600, end: 600, firstInputAfterPlanned: nil, now: 9000) == 3600)
        #expect(Rhythm.extraRest(start: 0, plannedEnd: 600, end: 300, firstInputAfterPlanned: 300, now: 2000) == 0)   // ended early
        #expect(Rhythm.extraRest(start: 0, plannedEnd: 0, end: 240, firstInputAfterPlanned: 240, now: 2000) == 240)   // nothing was due
        #expect(Rhythm.extraRest(start: 0, plannedEnd: 600, end: nil, firstInputAfterPlanned: nil, now: 500) == 0)
    }
}

struct PresenceRules {
    @Test func leftAtLiesBetweenTheGapsStartAndOneMinuteBeforeItsEnd() {
        let b = Rhythm.leftBounds(.init(span: Span(1000, 1400), ended: true))
        #expect(b.earliest == 1000 && b.latest == 1340)
        let tight = Rhythm.leftBounds(.init(span: Span(1000, 1120), ended: true))
        #expect(tight.earliest == 1000 && tight.latest == 1060)
    }

    @Test func aGapsIdIsItsStartAndStaysTheSameWhileItGrows() {
        #expect(Rhythm.Gap(span: Span(1000.25, 1400), ended: false).id == Rhythm.Gap(span: Span(1000.25, 9000), ended: true).id)
        #expect(Rhythm.Gap(span: Span(1000.25, 1400), ended: true).id == "1000250")
    }

    @Test func aRecoveryBreakAsksOnInputAfterFiveSecondsAndContinueClearsItForThree() {
        #expect(!Rhythm.endAsk(start: 100, continueAt: nil, lastInput: 104))
        #expect(Rhythm.endAsk(start: 100, continueAt: nil, lastInput: 106))
        #expect(!Rhythm.endAsk(start: 100, continueAt: 110, lastInput: 112))
        #expect(Rhythm.endAsk(start: 100, continueAt: 110, lastInput: 114))
        #expect(!Rhythm.endAsk(start: 100, continueAt: nil, lastInput: nil))
    }

    /// Item 053: the last input is the latest end among the spans, not the end of the
    /// span that started last. An interval's start is an input of no length, and it
    /// falls inside a span of input that never paused.
    @Test func theLastInputIsTheLatestEndWhicheverSpanStartedLast() {
        let long = Span(1000, 5000), intervalStart = Span(3000, 3000)
        let spans = Rhythm.spans(.init(window: Span(0, 5000), input: [long, intervalStart], key: [long, intervalStart], wakes: [],
                                       blocked: [], breaks: [Span(4000, 5000)], running: nil, answers: [], presentS: 120))
        #expect(spans.lastInput == 5000)
        #expect(Rhythm.endAsk(start: 4000, continueAt: nil, lastInput: spans.lastInput))
        #expect(spans.firstInput(after: 4060) == 4060)
    }
}

struct TimeboxRules {
    @Test func theLimitStartsTheGraceAndItsEndEndsTheInterval() {
        func step(_ now: Double, grace: Double? = nil, gap: Double? = nil, asked: Bool = false) -> Rhythm.TimeboxStep {
            Rhythm.timeboxStep(now: now, start: 0, plannedS: 1500, graceUntil: grace, graceS: 45, ongoingGapStart: gap, questionOpen: asked)
        }
        #expect(step(1499) == .none)
        #expect(step(1500.5) == .grace(until: 1545))
        #expect(step(1520, grace: 1545) == .none)
        #expect(step(1545, grace: 1545) == .end)
        // First seen late (the collector was down): the grace starts now.
        #expect(step(1900) == .grace(until: 1945))
    }

    @Test func aLimitDuringAGapEndsTheIntervalAtTheLastInput() {
        let s = Rhythm.timeboxStep(now: 1600, start: 0, plannedS: 1500, graceUntil: nil, graceS: 45, ongoingGapStart: 1300,
                                   questionOpen: false)
        #expect(s == .departure(at: 1300))
        // A gap that began before the interval ends it at its start.
        #expect(Rhythm.timeboxStep(now: 1600, start: 50, plannedS: 1500, graceUntil: nil, graceS: 45, ongoingGapStart: 10,
                                   questionOpen: false) == .departure(at: 50))
    }

    @Test func anOpenQuestionHoldsTheLimitBackUntilTheAnswer() {
        #expect(Rhythm.timeboxStep(now: 1600, start: 0, plannedS: 1500, graceUntil: nil, graceS: 45, ongoingGapStart: nil,
                                   questionOpen: true) == .none)
    }
}

struct NudgeRules {
    /// A timeline that rises a minute of rest per five minutes from zero.
    private func rising(to t: Double) -> [Rhythm.Point] { [.init(t: 0, due: 0), .init(t: t, due: t / 5)] }

    @Test func theNudgeComesAtTheStrongThresholdThenAtEachFurtherStep() {
        let strong = RestPolicy().strongS, step = RestPolicy().stepS
        #expect(Rhythm.nudgeLevel(points: rising(to: m(100)), answers: [], strongS: strong, stepS: step) == m(20))
        // Keep going at 20 due: the next comes at 30.
        let first = Rhythm.NudgeAnswer(at: m(100), dueS: m(20))
        #expect(Rhythm.nudgeLevel(points: rising(to: m(120)), answers: [first], strongS: strong, stepS: step) == m(30))
        // Keep going at 30: the next at 40.
        let second = Rhythm.NudgeAnswer(at: m(150), dueS: m(30))
        #expect(Rhythm.nudgeLevel(points: rising(to: m(160)), answers: [first, second], strongS: strong, stepS: step) == m(40))
    }

    @Test func aBalanceBackUnderTheThresholdResetsIt() {
        let strong = RestPolicy().strongS, step = RestPolicy().stepS
        let answer = Rhythm.NudgeAnswer(at: m(100), dueS: m(20))
        // Fifteen minutes away after the answer: 26 due falls to 11, under the threshold.
        let points: [Rhythm.Point] = [.init(t: 0, due: 0), .init(t: m(130), due: m(26)), .init(t: m(145), due: m(11)),
                                      .init(t: m(200), due: m(22))]
        #expect(Rhythm.nudgeLevel(points: points, answers: [answer], strongS: strong, stepS: step) == m(20))
        // A rest that stays above the threshold does not reset it.
        let above: [Rhythm.Point] = [.init(t: 0, due: 0), .init(t: m(130), due: m(26)), .init(t: m(133), due: m(23)),
                                     .init(t: m(150), due: m(26.4))]
        #expect(Rhythm.nudgeLevel(points: above, answers: [answer], strongS: strong, stepS: step) == m(30))
    }
}

struct MomentRules {
    @Test func theFirstMatchWinsInTheSpecsOrder() {
        var i = Rhythm.MomentInput()
        #expect(Rhythm.moment(i).moment == .home)
        i.running = true
        #expect(Rhythm.moment(i).moment == .running)
        i.nudge = true
        #expect(Rhythm.moment(i).moment == .nudge)
        i.breakKind = .recovery
        #expect(Rhythm.moment(i).moment == .recoveryBreak)
        i.grace = true
        #expect(Rhythm.moment(i).moment == .grace)
        i.question = true
        #expect(Rhythm.moment(i).moment == .presence)
        i.breakKind = .committed
        #expect(Rhythm.moment(i).moment == .committedBreak)
        i.locked = true
        #expect(Rhythm.moment(i).moment == .lock)
    }

    @Test func homesVariantFollowsWhatEndedLast() {
        var i = Rhythm.MomentInput()
        #expect(Rhythm.moment(i).variant == .firstOpen)
        i.opened = true
        #expect(Rhythm.moment(i).variant == .plain)
        i.lastIntervalEnd = 100
        #expect(Rhythm.moment(i).variant == .afterInterval)
        i.lastBreakEnd = 200
        #expect(Rhythm.moment(i).variant == .backFromBreak)
        i.lastIntervalEnd = 300
        #expect(Rhythm.moment(i).variant == .afterInterval)
    }

    @Test func thePeakCountsTurnsInProgressAtOnce() {
        let p = Rhythm.peak([Span(0, 100), Span(50, 150), Span(60, 70), Span(100, 200)])
        #expect(p.count == 3 && p.at == 60)
        #expect(Rhythm.peak([]).count == 0)
    }
}

struct RestPolicyDecoding {
    @Test func aDayStoredBeforeTheIntervalModelDecodesWithTheDefaults() throws {
        let old = #"{"present_s":120,"present_s_alt":60,"stretch_absence_s":2400,"release_hour":6,"release_minute":0,"day_label":"open_date","resolution":"latest_prompt"}"#
        let p = try JSONDecoder().decode(DayPolicy.self, from: Data(old.utf8))
        #expect(p.rest == RestPolicy())
        #expect(p.rest.ratio == 5 && p.rest.strongWorkS == 6000 && p.rest.stepS == 600 && p.rest.graceS == 45 && p.rest.wayOut)
        let round = try JSONDecoder().decode(DayPolicy.self, from: JSONEncoder().encode(p))
        #expect(round == p)
    }

    @Test func aRatioOfZeroIsRefused() throws {
        let bad = try JSONDecoder().decode(DayPolicy.self, from: Data(#"{"rest":{"ratio":0}}"#.utf8))
        #expect(throws: DayPolicy.InvalidPolicy.self) { try bad.validate() }
    }
}
