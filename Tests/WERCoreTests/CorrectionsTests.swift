import Foundation
import Testing
@testable import WERCore

/// Minutes after 09:00 on a test day, in seconds since 1970.
private let base = 1_791_097_200.0
private func m(_ minutes: Double) -> Double { base + minutes * 60 }
private func span(_ a: Double, _ b: Double) -> Span { Span(m(a), m(b)) }

private let ghostty = "com.mitchellh.ghostty"
private let desktop = "com.anthropic.claudefordesktop"
private let browser = "company.thebrowser.dia"

private struct Day {
    var actions: [LineAction] = []
    var focus: [FocusObservation] = []
    var presence = PresenceObservations()
    var corrections = LedgerCorrections()
    var end = m(120)

    mutating func open(_ line: String, at t: Double, session: String? = nil) {
        actions.append(.init(at: m(t), kind: .open, line: line))
        if let session { actions.append(.init(at: m(t), kind: .attach, line: line, session: session)) }
    }
    mutating func act(_ kind: LineAction.Kind, _ line: String? = nil, at t: Double) {
        actions.append(.init(at: m(t), kind: kind, line: line))
    }
    mutating func front(_ bundle: String, _ session: String? = nil, at t: Double) {
        focus.append(.init(at: m(t), bundleId: bundle, session: session,
                           resolution: session == nil ? FocusResolution.nonSessionApp : FocusResolution.latestPrompt))
    }
    mutating func meeting(_ line: String, _ a: Double, _ b: Double) {
        corrections.meetings.append(.init(line: line, event: span(a, b)))
        act(.open, line, at: a)
        act(.done, line, at: b)
    }
    func ledger() -> DayLedger {
        Ledger.compute(.init(window: Span(m(0), end), policy: .focusRule, actions: actions, focus: focus,
                             presence: presence, corrections: corrections))
    }
}

private extension DayLedger {
    func line(_ id: String) -> LineResult { lines.first { $0.id == id }! }
    func min(_ s: Double) -> Double { (s / 60 * 1000).rounded() / 1000 }
    var totalActive: Double { lines.reduce(0) { $0 + $1.activeS } }
}

struct MeetingLines {
    @Test func theMeetingLineIsActiveForItsEventAndTheLineBeforeItComesBack() {
        var d = Day()
        d.presence.input = [span(0, 90)]
        d.end = m(90)
        d.open("A", at: 0, session: "a")
        d.open("B", at: 0, session: "b")
        d.front(ghostty, "a", at: 0)
        d.meeting("M", 30, 60)
        d.front(browser, nil, at: 32)          // the call in the browser
        d.front(desktop, "b", at: 40)          // a look at session B: a meeting switch
        d.front(browser, nil, at: 46)          // back to the call: the meeting line again
        let l = d.ledger()
        #expect(l.switches.map(\.to) == ["A", "M", "B", "M", "A"])
        #expect(l.switches.last?.cause == "meeting_end")
        #expect(l.min(l.line("M").activeS) == 24)
        #expect(l.min(l.line("B").activeS) == 6)
        let meeting = try! #require(l.meetings.first)
        #expect(meeting.attention == 24.0 / 30.0)
        #expect(meeting.switches.map(\.to) == ["B"])
        #expect(l.line("M").state == "done")
        #expect(l.checks.overlappingIntervals == 0)
    }

    @Test func aMeetingLeftForAnotherSessionStillHandsBackToTheLineBeforeIt() {
        var d = Day()
        d.presence.input = [span(0, 90)]
        d.end = m(90)
        d.open("A", at: 0, session: "a")
        d.open("B", at: 0, session: "b")
        d.front(ghostty, "a", at: 0)
        d.meeting("M", 30, 60)
        d.front(desktop, "b", at: 50)
        let l = d.ledger()
        #expect(l.switches.map(\.to) == ["A", "M", "B", "A"])
    }
}

struct BlockReassignment {
    fileprivate func browsingThenB() -> Day {
        var d = Day()
        d.presence.input = [span(0, 60)]
        d.end = m(60)
        d.open("A", at: 0, session: "a")
        d.front(ghostty, "a", at: 0)
        d.front(browser, nil, at: 10)          // research in the browser, credited to A
        d.open("B", at: 30, session: "b")      // the task it was for opens later
        d.front(desktop, "b", at: 30)
        return d
    }

    @Test func aBrowserBlockMovesOntoALineThatOpenedAfterItWithTotalsKept() {
        let before = browsingThenB().ledger()
        var d = browsingThenB()
        d.corrections.reassign = [.init(span: span(10, 30), to: "B")]
        let l = d.ledger()
        #expect(l.totalActive == before.totalActive)
        #expect(l.min(l.line("A").activeS) == 10)
        #expect(l.min(l.line("B").activeS) == 50)
        #expect(l.line("B").elapsedS >= l.line("B").activeS)
        #expect(l.min(l.line("B").elapsedS) == 50)
        #expect(l.min(l.line("A").elapsedS) == 60)       // A stayed open at the computer
        let moved = l.intervals.filter { $0.reassignedFrom == "A" }
        #expect(moved.map(\.bundleId) == [browser])
        #expect(moved.map(\.resolution) == ["unchanged_in_non_session_app"])
        #expect(l.checks.overlappingIntervals == 0)
        #expect(l.checks.excludedSecondsInElapsed == 0)
    }

    @Test func movingABlockBackClearsItsOriginAndALaterMoveWins() {
        var d = browsingThenB()
        d.corrections.reassign = [.init(span: span(10, 30), to: "B"), .init(span: span(10, 20), to: "A")]
        let l = d.ledger()
        #expect(l.min(l.line("A").activeS) == 20)
        #expect(l.intervals.filter { $0.line == "A" }.allSatisfy { $0.reassignedFrom == nil })
        #expect(l.totalActive == browsingThenB().ledger().totalActive)
    }

    @Test func aCorrectionNamingNoLineOfTheDayChangesNothing() {
        var d = browsingThenB()
        d.corrections.reassign = [.init(span: span(10, 30), to: "Z")]
        #expect(d.ledger().intervals == browsingThenB().ledger().intervals)
    }
}

struct ManualBlocks {
    @Test func aManualBlockFillsOnlyTimeNoLineWasActiveIn() {
        var d = Day()
        d.presence.input = [span(0, 10)]
        d.end = m(60)
        d.open("A", at: 0, session: "a")
        d.front(ghostty, "a", at: 0)
        d.open("W", at: 5)
        d.corrections.manual = [.init(span: span(5, 40), line: "W")]
        let l = d.ledger()
        // A is active to 12 (input to 10 widened by 2 minutes); W takes 12 to 40
        #expect(l.min(l.line("W").activeS) == 28)
        #expect(l.checks.overlappingIntervals == 0)
        #expect(l.checks.excludedSecondsInElapsed == 0)
        #expect(l.intervals.filter { $0.line == "W" }.map(\.resolution) == [Ledger.manualAdd])
    }

    @Test func aManualBlockNeverFillsABreakOrALock() {
        var d = Day()
        d.end = m(60)
        d.open("W", at: 0)
        d.presence.breaks = [span(0, 5)]
        d.presence.locked = [span(10, 15)]
        d.presence.dayLocked = [span(20, 25)]
        d.corrections.manual = [.init(span: span(0, 30), line: "W")]
        let l = d.ledger()
        #expect(l.min(l.line("W").activeS) == 15)
        #expect(l.checks.excludedSecondsInElapsed == 0)
    }
}

struct ManualSelectionLabels {
    @Test func aRowPickIsLabelledManualAndTheNextPromptInFrontTakesOver() {
        var d = Day()
        d.presence.input = [span(0, 40)]
        d.end = m(40)
        d.open("A", at: 0, session: "a1")
        d.open("B", at: 0, session: "b")
        d.front(ghostty, "a1", at: 0)
        d.act(.select, "B", at: 10)           // a row clicked in the strip; no tab is activated
        d.front(ghostty, "a2", at: 20)        // a2 has no line: the pick holds
        d.actions.append(.init(at: m(25), kind: .attach, line: "A", session: "a2"))
        let l = d.ledger()
        let b = l.intervals.filter { $0.line == "B" }
        #expect(b.allSatisfy { $0.resolution == FocusResolution.manualSelection })
        // a2's first prompt attaches it to A; with a2 in front, A is active again by the prompt
        #expect(l.switches.map(\.cause) == [FocusResolution.latestPrompt, FocusResolution.manualSelection,
                                            FocusResolution.latestPrompt])
        #expect(l.switches.last?.at == m(25))
        #expect(l.min(l.line("B").activeS) == 15)
    }
}

struct LockEndsStretch {
    @Test func theHardStopsLockEndsTheStretchAndANewOneStartsAfterTheUnlock() {
        var d = Day()
        d.presence.input = [span(0, 60)]
        d.presence.dayLocked = [span(20, 25)]
        d.end = m(60)
        d.open("A", at: 0, session: "a")
        d.front(ghostty, "a", at: 0)
        let l = d.ledger()
        #expect(l.stretches.map { l.min($0.activeS) } == [20, 35])
        #expect(l.stretches.map(\.endedBy) == ["lock", "open"])
        #expect(l.stretches[0].end == m(20))
    }
}
