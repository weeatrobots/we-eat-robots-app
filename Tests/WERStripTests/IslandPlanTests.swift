import Foundation
import Testing
@testable import WERCore
@testable import WERStrip

/// Times in seconds from a UTC midnight at 0.
private func hm(_ h: Double, _ m: Double = 0) -> Double { h * 3600 + m * 60 }

@Suite struct WholeDayAxisTests {
    @Test func spansFromTheWholeHourToTheFinish() {
        let a = WholeDayAxis(dayStart: hm(7, 2), now: hm(11, 52), finish: hm(20), tzOffset: 0, width: 776)
        #expect(a.start == hm(7))
        #expect(a.end == hm(20))
        #expect(a.x(hm(7)) == 0)
        #expect(a.x(hm(20)) == 776)
        #expect(a.hours.count == 14)
        #expect(a.hours.first == hm(7) && a.hours.last == hm(20))
        #expect(a.noon == hm(12))
    }

    @Test func extendsToNowPastTheFinish() {
        let a = WholeDayAxis(dayStart: hm(8, 30), now: hm(21, 10), finish: hm(20), tzOffset: 0, width: 100)
        #expect(a.start == hm(8))
        #expect(a.end == hm(21, 10))
        #expect(a.x(hm(21, 10)) == 100)
    }

    @Test func wholeHoursFollowTheTimeZone() {
        // Bangkok is seven hours east: 07:02 local is 00:02 UTC.
        let off = 7 * 3600.0
        let a = WholeDayAxis(dayStart: hm(0, 2), now: hm(0, 4), finish: hm(13), tzOffset: off, width: 100)
        #expect(a.start == 0)
        #expect(a.noon == hm(5))
        #expect(a.hours.allSatisfy { ($0 + off).truncatingRemainder(dividingBy: 3600) == 0 })
    }

    @Test func yesterdaySitsOnTheSameClock() {
        let a = WholeDayAxis(dayStart: hm(7, 2), now: hm(7, 4), finish: hm(20), tzOffset: 0, width: 780)
        #expect(a.xYesterday(hm(9, 40) - 86_400) == a.x(hm(9, 40)))
    }

    @Test func proposedFinishIsOnTodaysDate() {
        let now = 3 * 86_400 + hm(7, 4)
        #expect(WholeDayAxis.proposedFinish("20:00", now: now, tzOffset: 0) == 3 * 86_400 + hm(20))
        #expect(WholeDayAxis.proposedFinish(nil, now: now, tzOffset: 0) == nil)
    }
}

@Suite struct LabelLayoutTests {
    @Test func higherPriorityWins() {
        // now (0) at 120, start (3) at 0, noon (2) at 130, finish (1) at the right edge.
        let items: [LabelLayout.Item] = [
            .init(x: 0, width: 40, anchor: .leading, priority: 3),
            .init(x: 130, width: 40, anchor: .center, priority: 2),
            .init(x: 400, width: 50, anchor: .trailing, priority: 1),
            .init(x: 120, width: 26, anchor: .center, priority: 0),
        ]
        let p = LabelLayout.place(items, width: 400)
        #expect(p[0] == 0)
        #expect(p[1] == nil)
        #expect(p[2] == 350)
        #expect(p[3] == 107)
    }

    @Test func clampsInsideTheWidth() {
        let p = LabelLayout.place([.init(x: 570, width: 60, anchor: .center, priority: 0)], width: 576)
        #expect(p[0] == 516)
        let q = LabelLayout.place([.init(x: 5, width: 60, anchor: .center, priority: 0)], width: 576)
        #expect(q[0] == 0)
    }

    @Test func aClockClearOfTheTimerStays() {
        let p = LabelLayout.place([.init(x: 0, width: 40, anchor: .leading, priority: 2),
                                   .init(x: 300, width: 70, anchor: .center, priority: 0)], width: 576)
        #expect(p[0] == 0 && p[1] == 265)
    }
}

@Suite struct LanePlanTests {
    private func lane(_ id: String, _ total: Double, live: Bool = false) -> Flow.Lane {
        Flow.Lane(line: id, name: id, kind: "named", totalS: total, spans: [Span(0, total)], live: live)
    }

    @Test func dropsShortLanesAndKeepsOrder() {
        let rows = LanePlan.rows([lane("A", 120), lane("B", 14), lane("C", 15)])
        #expect(rows.map(\.line) == ["A", "C"])
        #expect(rows.map(\.grey) == [0xD1D1D6, 0x98989F])
    }

    @Test func greysRepeatByOrder() {
        #expect((0..<5).map(LanePlan.grey) == [0xD1D1D6, 0x98989F, 0x6E6E76, 0xD1D1D6, 0x98989F])
    }

    @Test func theFifthRowHoldsTheRest() {
        let rows = LanePlan.rows((1...7).map { lane("L\($0)", 60, live: $0 == 6) })
        #expect(rows.count == 5)
        #expect(rows.prefix(4).map(\.line) == ["L1", "L2", "L3", "L4"])
        #expect(rows[4].totalS == 180)
        #expect(rows[4].live)
        #expect(rows[4].spans.count == 3)
        #expect(rows[4].grey == 0x98989F)
    }
}

@Suite struct LengthStepTests {
    let presets: [Double] = [600, 900, 1500, 2700, 3000, 3600, 5400]

    @Test func stepsToTheNeighbours() {
        #expect(LengthStep.step(1500, presetsS: presets, up: true) == 2700)
        #expect(LengthStep.step(1500, presetsS: presets, up: false) == 900)
    }

    @Test func fromBetweenPresets() {
        #expect(LengthStep.step(1200, presetsS: presets, up: true) == 1500)
        #expect(LengthStep.step(1200, presetsS: presets, up: false) == 900)
    }

    @Test func staysAtTheEnds() {
        #expect(LengthStep.step(5400, presetsS: presets, up: true) == 5400)
        #expect(LengthStep.step(600, presetsS: presets, up: false) == 600)
    }
}

struct TimeboxScale {
    private func timebox(end: Double?) -> Flow.IntervalNow {
        Flow.IntervalNow(id: 1, mode: .timebox, line: "L1", name: "Task", emoji: "", start: 1000, plannedS: 900, end: end,
                         onTaskS: 0, elsewhereS: 0, segments: [], branches: [])
    }

    /// Through the wrap-up countdown the running Timebox keeps its scale: what is drawn does not shrink.
    @Test func aRunningTimeboxKeepsItsScalePastItsLimit() {
        let atLimit = IntervalAxis(interval: timebox(end: nil), now: 1900, width: 576)
        let inCountdown = IntervalAxis(interval: timebox(end: nil), now: 1925, width: 576)
        #expect(atLimit.x(1450) == inCountdown.x(1450) && inCountdown.plannedX == 576)
        #expect(inCountdown.x(1925) == 576)                         // now stays at the end mark
    }

    @Test func anEndedTimeboxFillsTheWidthToItsEnd() {
        let ended = IntervalAxis(interval: timebox(end: 1930), now: 2000, width: 576)
        #expect(ended.x(1930) == 576 && ended.plannedX < 576)
    }
}
