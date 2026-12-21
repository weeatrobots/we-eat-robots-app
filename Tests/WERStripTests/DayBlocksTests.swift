import Foundation
import Testing
@testable import WERCore
@testable import WERStrip

// What a block of the day opens to on Home (backlog 182).

private func interval(_ id: Int, start: Double, end: Double?, coordination: Bool = false, lanes: [Flow.Lane] = [],
                      segments: [Flow.Segment] = []) -> Flow.IntervalNow {
    var i = Flow.IntervalNow(id: id, mode: .sprint, line: coordination ? nil : "L1", name: coordination ? nil : "Desk", emoji: "",
                             start: start, plannedS: 600, end: end, onTaskS: 500, elsewhereS: 100, segments: segments, branches: [], lanes: lanes)
    i.coordination = coordination ? true : nil
    i.app = coordination ? nil : "com.anthropic.claudefordesktop"
    return i
}

private func lane(_ line: String, _ name: String, _ spans: [Span]) -> Flow.Lane {
    Flow.Lane(line: line, name: name, kind: "session", session: "s-" + line, totalS: spans.reduce(0) { $0 + $1.length }, spans: spans)
}

struct ABlockOfTheDay {
    @Test func anIntervalsOwnSessionIsTheFocusAndTheOthersAreNot() {
        let i = interval(3, start: 0, end: 600, lanes: [lane("L2", "Mail", [Span(100, 160)]), lane("L3", "Blip", [Span(300, 305)])],
                         segments: [.init(start: 0, end: 100, kind: .main), .init(start: 100, end: 160, kind: .branch, line: "L2"),
                                    .init(start: 160, end: 600, kind: .main)])
        let b = DayBlocks.of(i, now: 900)
        #expect(b.id == "i3" && b.kind == .interval && b.name == "Desk" && b.lengthS == 600 && b.emptyS == 0)
        // A visit under the lanes' floor has no row of its own.
        #expect(b.rows.map(\.name) == ["Desk", "Mail"] && b.rows.map(\.focus) == [true, false])
        #expect(b.rows[0].spans == [Span(0, 100), Span(160, 600)] && b.rows[0].totalS == 500)
    }

    @Test func aCoordinationIntervalHasNoOtherSessions() {
        let i = interval(4, start: 0, end: 600, coordination: true, lanes: [lane("L2", "Mail", [Span(0, 200)]), lane("L3", "Plan", [Span(300, 400)])],
                         segments: [.init(start: 0, end: 500, kind: .main), .init(start: 500, end: 600, kind: .away)])
        let b = DayBlocks.of(i, now: 900)
        #expect(b.kind == .coordination && b.name == "Coordination" && b.rows.allSatisfy(\.focus))
        // 600 less 100 away and 300 in sessions.
        #expect(b.emptyS == 200)
    }

    @Test func workOutsideAnIntervalHasNoFocus() {
        let b = DayBlocks.of(Flow.Stretch(start: 1000, end: 1600, seconds: 420, rows: [lane("L2", "Mail", [Span(1000, 1420)])]))
        #expect(b.id == "o1000" && b.kind == .outside && b.interval == nil && b.rows.map(\.focus) == [false] && b.emptyS == 180)
    }

    @Test func aClickTakesTheNearestBlockWithinItsSlop() {
        let blocks = [DayBlocks.of(interval(1, start: 0, end: 600), now: 5000),
                      DayBlocks.of(Flow.Stretch(start: 700, end: 760, seconds: 60, rows: []))]
        #expect(DayBlocks.hit(blocks, at: 300, slopS: 60)?.id == "i1")
        #expect(DayBlocks.hit(blocks, at: 690, slopS: 60)?.id == "o700")
        #expect(DayBlocks.hit(blocks, at: 640, slopS: 60)?.id == "i1")
        #expect(DayBlocks.hit(blocks, at: 2000, slopS: 60) == nil)
    }

    @Test func homeOpensThePickedBlockElseTheIntervalJustEnded() {
        let last = interval(2, start: 1000, end: 1600)
        let blocks = [DayBlocks.of(interval(1, start: 0, end: 600), now: 5000), DayBlocks.of(last, now: 5000)]
        #expect(DayBlocks.open(blocks, picked: nil, ended: last)?.id == "i2")
        #expect(DayBlocks.open(blocks, picked: "i1", ended: last)?.id == "i1")
        #expect(DayBlocks.open(blocks, picked: nil, ended: nil) == nil)
    }

    @Test func singleRowsReadAcrossTwoColumnsAndAGroupKeepsThemEven() {
        #expect(DayBlocks.columns([1, 1, 1, 1, 1]).left == [0, 2, 4])
        let c = DayBlocks.columns([3, 1, 1, 1, 1])
        #expect(c.left == [0, 4] && c.right == [1, 2, 3])
    }

    @Test func theHoursLabelsTakeTheSmallestStepThatFits() {
        // Twelve and a half hours on 616 points leave 49 points an hour.
        #expect(DayHours.step(spanS: 12.5 * 3600, width: 616, labelWidth: 35) == 2)
        #expect(DayHours.step(spanS: 3 * 3600, width: 616, labelWidth: 35) == 1)
        let hours = (0..<5).map { Double($0) * 3600 }
        #expect(DayHours.labelled(hours, step: 2, tzOffset: 3600) == [3600, 3 * 3600])
    }
}
