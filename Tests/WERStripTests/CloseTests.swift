import Foundation
import Testing
@testable import WERCore
@testable import WERStrip

// Today, folded and unfolded (option B of the design batch).

private func row(_ id: String, joined: Double, spans: [Span] = [], closed: Double? = nil) -> Flow.TaskRow {
    .init(id: id, name: id, emoji: "", totalS: spans.reduce(0) { $0 + $1.end - $1.start }, done: false, busy: false, sessions: 1,
          spans: spans, busySpans: [], kind: "session", unit: "session", joinedAt: joined, closedAt: closed)
}

private func flow(tasks: [Flow.TaskRow] = [], dayLine: [Flow.DaySegment] = [], dueS: Double = 0, stack: Flow.Stack? = nil,
                  today: Flow.TodayTotals? = nil) -> Flow {
    Flow(moment: .home, homeVariant: .plain, rest: .init(dueS: dueS, strongS: 1200, stepS: 600, strong: false, ratio: 5, strongAt: nil),
         dayLine: dayLine, tasks: tasks, prep: .init(line: nil, mode: .sprint, plannedS: 600, presetsS: [600, 900, 1500]),
         bots: .init(running: 0, peakToday: 0, peakAt: nil),
         finish: .init(at: nil, mode: nil, proposed: nil, overrunS: 0, needsSetting: false),
         today: today ?? .init(screenS: 0, awayS: 0, restTakenS: 0, extraRestS: 0, intervalS: 0, intervals: 0, longestStretchS: 0,
                               switches: 0, dayStart: 0),
         unit: "sessions", stack: stack)
}

@Suite struct CloseTests {
    @Test func aCloseIsSeenBetweenTwoPayloads() {
        let before = flow(tasks: [row("L1", joined: 0), row("L2", joined: 10)],
                          stack: .init(steps: [], open: 2, peak: 2, peakAt: 10, started: 2, closed: 0))
        let after = flow(tasks: [row("L1", joined: 0), row("L2", joined: 10, closed: 500)],
                         stack: .init(steps: [], open: 1, peak: 2, peakAt: 10, started: 2, closed: 1))
        let m = ClosePlan.closed(from: before, to: after)
        #expect(m == CloseMoment(line: "L2", name: "L2", app: nil, openBefore: 2, open: 1))
        // Nothing to compare with, nothing new, or a session that opens again: no moment.
        #expect(ClosePlan.closed(from: nil, to: after) == nil)
        #expect(ClosePlan.closed(from: after, to: after) == nil)
        #expect(ClosePlan.closed(from: after, to: before) == nil)
        // Never over a break's cover.
        var onBreak = after
        onBreak.moment = .committedBreak
        #expect(ClosePlan.closed(from: before, to: onBreak) == nil)
    }
}

@Suite struct DayStripTests {
    @Test func workOutsideAnIntervalIsOneThinStretch() {
        func seg(_ kind: Flow.DaySegment.Kind, _ a: Double, _ b: Double) -> Flow.DaySegment { .init(start: a, end: b, kind: kind) }
        let line = [seg(.interval, 0, 600), seg(.task, 600, 660), seg(.screen, 660, 700), seg(.away, 700, 800), seg(.task, 800, 900),
                    seg(.away, 900, 1500), seg(.screen, 1500, 1560), seg(.rest, 1560, 1700)]
        let p = DayStripPlan.pieces(line)
        #expect(p.map(\.kind) == [.interval, .screen, .screen, .rest])
        #expect(p[1].start == 600 && p[1].end == 900 && p[2].start == 1500)
    }
}
