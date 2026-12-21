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

/// Builds a Day from a few readable calls and computes its ledger.
private struct Day {
    var actions: [LineAction] = []
    var focus: [FocusObservation] = []
    var presence = PresenceObservations()
    var policy = DayPolicy.focusRule
    var end = m(600)

    mutating func open(_ line: String, at t: Double, session: String? = nil) {
        actions.append(.init(at: m(t), kind: .open, line: line))
        if let session { actions.append(.init(at: m(t), kind: .attach, line: line, session: session)) }
    }
    mutating func attach(_ session: String, to line: String, at t: Double) {
        actions.append(.init(at: m(t), kind: .attach, line: line, session: session))
    }
    mutating func act(_ kind: LineAction.Kind, _ line: String? = nil, other: String? = nil, session: String? = nil, at t: Double) {
        actions.append(.init(at: m(t), kind: kind, line: line, other: other, session: session))
    }
    mutating func front(_ bundle: String, _ session: String? = nil, at t: Double,
                        resolution: String = FocusResolution.latestPrompt) {
        focus.append(.init(at: m(t), bundleId: bundle, session: session,
                           resolution: session == nil ? FocusResolution.nonSessionApp : resolution))
    }
    /// Continuous input across the span (one span, as the recorder merges it).
    mutating func typing(_ a: Double, _ b: Double) { presence.input.append(span(a, b)) }

    func ledger() -> DayLedger {
        Ledger.compute(.init(window: Span(m(0), end), policy: policy, actions: actions, focus: focus, presence: presence))
    }
}

private extension DayLedger {
    func line(_ id: String) -> LineResult { lines.first { $0.id == id }! }
    func minutes(_ s: Double) -> Double { (s / 60 * 1000).rounded() / 1000 }
}

struct ElapsedAndActive {
    @Test func activeFollowsTheSessionInFrontAndElapsedCountsEveryOpenLine() {
        var d = Day()
        d.typing(0, 60)
        d.end = m(60)
        d.open("A", at: 0, session: "a")
        d.front(ghostty, "a", at: 0)
        d.open("B", at: 20, session: "b")
        d.front(desktop, "b", at: 20)
        d.front(ghostty, "a", at: 40)
        let l = d.ledger()
        #expect(l.minutes(l.line("A").elapsedS) == 60)
        #expect(l.minutes(l.line("A").activeS) == 40)
        #expect(l.minutes(l.line("B").elapsedS) == 40)
        #expect(l.minutes(l.line("B").activeS) == 20)
        #expect(l.checks.overlappingIntervals == 0)
        #expect(l.switches.map(\.to) == ["A", "B", "A"])
    }

    @Test func anAppThatHostsNoSessionKeepsTheActiveLineAndRecordsItsBundleId() {
        var d = Day()
        d.typing(0, 30)
        d.end = m(30)
        d.open("A", at: 0, session: "a")
        d.front(ghostty, "a", at: 0)
        d.open("B", at: 1, session: "b")
        d.front(browser, nil, at: 10)
        d.front(desktop, "b", at: 20)
        let l = d.ledger()
        #expect(l.minutes(l.line("A").activeS) == 20)
        let browserBlock = l.intervals.first { $0.bundleId == browser }!
        #expect(browserBlock.line == "A")
        #expect(browserBlock.resolution == "unchanged_in_non_session_app")
        #expect(l.minutes(browserBlock.end - browserBlock.start) == 10)
        #expect(l.intervals.first { $0.bundleId == ghostty }!.resolution == FocusResolution.latestPrompt)
    }

    @Test func noActiveIntervalsOverlapAndActiveNeverExceedsPresent() {
        var d = Day()
        d.typing(0, 120)
        d.end = m(120)
        for (i, id) in ["A", "B", "C"].enumerated() { d.open(id, at: Double(i), session: id.lowercased()) }
        var t = 3.0
        for i in 0..<60 {
            let s = ["a", "b", "c", nil][i % 4]
            d.front(s == nil ? browser : ghostty, s, at: t)
            if i % 7 == 0 { d.act(.select, ["A", "B", "C"][i % 3], at: t + 0.5) }
            t += 1.9
        }
        let l = d.ledger()
        #expect(l.checks.overlappingIntervals == 0)
        #expect(l.checks.excludedSecondsInElapsed == 0)
        let active = l.lines.reduce(0) { $0 + $1.activeS }
        #expect(active <= l.presentS + 0.001)
        let sorted = l.intervals.sorted { $0.start < $1.start }
        for (a, b) in zip(sorted, sorted.dropFirst()) { #expect(b.start >= a.end) }
    }
}

struct Presence {
    @Test func presentLastsTheThresholdAfterInputAndTheAltThresholdIsComputedBeside() {
        var d = Day()
        d.typing(0, 10)
        d.end = m(60)
        d.open("A", at: 0, session: "a")
        d.front(ghostty, "a", at: 0)
        let l = d.ledger()
        #expect(l.minutes(l.presentS) == 12)
        #expect(l.minutes(l.presentSAlt) == 11)
        #expect(l.minutes(l.line("A").elapsedS) == 12)
        #expect(l.minutes(l.line("A").activeSAlt) == 11)
        #expect(l.presence.map(\.state) == ["present", "away"])
    }

    @Test func screenLockAndDisplaySleepCountNothingEvenWithinTheThreshold() {
        var d = Day()
        d.typing(0, 10)
        d.typing(20, 30)
        d.presence.locked = [span(10, 15)]
        d.presence.displaySleep = [span(30, 40)]
        d.end = m(60)
        d.open("A", at: 0, session: "a")
        d.front(ghostty, "a", at: 0)
        let l = d.ledger()
        // 0-10 typing, 10-15 locked, 15-12 nothing, 20-30 typing, 30+ asleep
        #expect(l.minutes(l.line("A").elapsedS) == 20)
        #expect(l.presence.contains { $0.state == "away" && $0.reason == "locked" })
        #expect(l.presence.contains { $0.state == "away" && $0.reason == "display_sleep" })
        // the lock is Away only: the line stays open
        #expect(l.line("A").state == "open")
    }

    @Test func anExplicitBreakCountsNothingAndEndsTheStretch() {
        var d = Day()
        d.typing(0, 60)
        d.presence.breaks = [span(25, 30)]
        d.end = m(60)
        d.open("A", at: 0, session: "a")
        d.front(ghostty, "a", at: 0)
        let l = d.ledger()
        #expect(l.minutes(l.line("A").elapsedS) == 55)
        #expect(l.minutes(l.line("A").activeS) == 55)
        #expect(l.stretches.map(\.endedBy) == ["break", "open"])
        #expect(l.stretches.map { l.minutes($0.activeS) } == [25, 30])
        #expect(l.stretches.map(\.end) == [m(25), m(60)])
        #expect(l.presence.contains { $0.state == "break" })
    }

    @Test func pointerInputAfterAWakeCountsOnlyFromTheFirstKeypress() {
        var d = Day()
        d.presence.wakes = [m(10)]
        d.typing(10, 20)                         // a phantom mouse right after wake, then real use
        d.presence.key = [span(15, 20)]
        d.end = m(20)
        d.open("A", at: 0, session: "a")
        d.front(ghostty, "a", at: 0)
        let l = d.ledger()
        #expect(l.minutes(l.presentS) == 5)
        #expect(l.intervals.first!.start == m(15))
    }

    @Test func inputBeforeAWakeDoesNotCarryPresentAcrossIt() {
        let p = PresenceObservations(input: [Span(0, 1), Span(500, 500), Span(1000, 1000)], key: [Span(1000, 1000)],
                                     wakes: [10])
        let present = Ledger.present(p, threshold: 120, window: Span(0, 2000))
        // the pointer at 500 is a phantom; the key at 1000, a single instant, counts
        #expect(present.intersect(SpanSet([Span(10, 1000)])).total == 0)
        #expect(present.total == 10 + 120)
    }

    @Test func agentWorkWithNobodyPresentIsAgentAndCountsNothing() {
        var d = Day()
        d.typing(0, 10)
        d.presence.agent = [span(5, 40)]
        d.end = m(60)
        d.open("A", at: 0, session: "a")
        d.front(ghostty, "a", at: 0)
        let l = d.ledger()
        #expect(l.presence.map(\.state) == ["present", "agent", "away"])
        #expect(l.minutes(l.line("A").elapsedS) == 12)
    }
}

struct Stretches {
    @Test func shortAbsenceOnTheSameLineLeavesTheStretchUnbroken() {
        var d = Day()
        d.typing(0, 20)
        d.typing(50, 60)                       // 28 min away between 22 and 50
        d.end = m(60)
        d.open("A", at: 0, session: "a")
        d.front(ghostty, "a", at: 0)
        let l = d.ledger()
        #expect(l.stretches.count == 1)
        #expect(l.minutes(l.stretches[0].activeS) == 32)
    }

    @Test func absenceOverFortyMinutesEndsTheStretchEvenWhileAgentsWork() {
        var d = Day()
        d.typing(0, 10)
        d.presence.agent = [span(8, 70)]        // agents busy the whole time Tim is away
        d.typing(70, 80)
        d.end = m(80)
        d.open("A", at: 0, session: "a")
        d.front(ghostty, "a", at: 0)
        let l = d.ledger()
        #expect(l.stretches.map(\.endedBy) == ["absence", "open"])
        // Present until 12; absence passes 40 minutes at 52
        #expect(l.stretches[0].end == m(52))
        #expect(l.minutes(l.stretches[0].activeS) == 12)
        #expect(l.minutes(l.line("A").elapsedS) == 22)
    }

    @Test func everySwitchEndsTheStretchAndAGlanceIsAnExcursion() {
        var d = Day()
        d.typing(0, 60)
        d.end = m(60)
        d.open("A", at: 0, session: "a")
        d.open("B", at: 0, session: "b")
        d.front(ghostty, "a", at: 0)
        d.front(desktop, "b", at: 30)
        d.front(ghostty, "a", at: 30.5)       // a 30 s glance
        let l = d.ledger()
        #expect(l.stretches.map(\.line) == ["A", "B", "A"])
        #expect(l.stretches.map(\.endedBy) == ["switch", "switch", "open"])
        #expect(l.excursions.count == 1)
        #expect(l.excursions[0].from == "A" && l.excursions[0].to == "B")
        #expect(l.excursions[0].activeS == 30)
        #expect(l.stretches.map(\.end) == [m(30), m(30.5), m(60)])
    }

    @Test func aStretchEndsAtTheSwitchThatEndsItNotAtItsLastActiveSecond() {
        var d = Day()
        d.typing(0, 8)                         // Present until 10
        d.typing(30, 40)
        d.end = m(40)
        d.open("A", at: 0, session: "a")
        d.open("B", at: 0, session: "b")
        d.front(ghostty, "a", at: 0)
        d.front(desktop, "b", at: 30)
        let l = d.ledger()
        #expect(l.stretches[0].line == "A")
        #expect(l.minutes(l.stretches[0].activeS) == 10)
        #expect(l.stretches[0].end == m(30))
        #expect(l.stretches[0].endedBy == "switch")
    }
}

struct LinesAndSelection {
    @Test func aHandPickHoldsUntilTheSessionInFrontChanges() {
        var d = Day()
        d.typing(0, 40)
        d.end = m(40)
        d.open("A", at: 0, session: "a")
        d.open("M", at: 0)
        d.front(ghostty, "a", at: 0)
        d.act(.select, "M", at: 10)
        d.front(browser, nil, at: 20)          // a non-session app changes nothing
        d.front(ghostty, "a", at: 30)          // back to the session: its line is active again
        let l = d.ledger()
        #expect(l.minutes(l.line("M").activeS) == 20)
        #expect(l.minutes(l.line("A").activeS) == 20)
        #expect(l.switches.map(\.cause) == [FocusResolution.latestPrompt, FocusResolution.manualSelection, FocusResolution.latestPrompt])
        #expect(l.intervals.filter { $0.line == "M" }.map(\.resolution) == [FocusResolution.manualSelection, "unchanged_in_non_session_app"])
    }

    @Test func anotherSessionOfTheSameLineInFrontEndsAHandPick() {
        var d = Day()
        d.typing(0, 30)
        d.end = m(30)
        d.open("A", at: 0, session: "a1")
        d.attach("a2", to: "A", at: 0)
        d.open("M", at: 0)
        d.front(ghostty, "a1", at: 0)
        d.act(.select, "M", at: 10)
        d.front(desktop, "a2", at: 20)         // a different session in front, on the same line A
        let l = d.ledger()
        #expect(l.switches.map(\.to) == ["A", "M", "A"])
        #expect(l.minutes(l.line("M").activeS) == 10)
        #expect(l.minutes(l.line("A").activeS) == 20)
    }

    @Test func aSessionWithNoLineInFrontKeepsTheActiveLine() {
        var d = Day()
        d.typing(0, 20)
        d.end = m(20)
        d.open("A", at: 0, session: "a")
        d.front(ghostty, "a", at: 0)
        d.front(ghostty, "fresh", at: 5)       // a session not yet prompted
        d.attach("fresh", to: "A", at: 15)     // its first prompt chains it into A
        let l = d.ledger()
        #expect(l.minutes(l.line("A").activeS) == 20)
        #expect(l.intervals.map(\.resolution) == [FocusResolution.latestPrompt, "unchanged_in_unattached_session",
                                                   FocusResolution.latestPrompt])
    }

    @Test func doneClosesTheLineAndLeavesNoActiveLine() {
        var d = Day()
        d.typing(0, 30)
        d.end = m(30)
        d.open("A", at: 0, session: "a")
        d.front(ghostty, "a", at: 0)
        d.act(.done, "A", at: 10)
        let l = d.ledger()
        #expect(l.line("A").state == "done")
        #expect(l.minutes(l.line("A").elapsedS) == 10)
        #expect(l.minutes(l.line("A").activeS) == 10)
        #expect(l.switches.last!.to == nil)
    }

    @Test func mergeIsProspectiveAndSplitMovesSessionsBack() {
        var d = Day()
        d.typing(0, 60)
        d.end = m(60)
        d.open("A", at: 0, session: "a")
        d.open("B", at: 0, session: "b")
        d.front(desktop, "b", at: 0)
        d.act(.merge, "B", other: "A", at: 20)
        d.act(.reopen, "B", at: 40)
        d.act(.move, other: "B", session: "b", at: 40)
        let l = d.ledger()
        // time before the merge stays on B; B stops accruing while merged
        #expect(l.minutes(l.line("B").activeS) == 40)
        #expect(l.minutes(l.line("B").elapsedS) == 40)
        #expect(l.line("B").openSpans.count == 2)
        #expect(l.minutes(l.line("A").activeS) == 20)
        #expect(l.line("A").sessions == ["a", "b"])
        #expect(l.switches.map(\.to) == ["B", "A", "B"])
    }

    @Test func releaseClosesOpenLinesUnfinished() {
        var d = Day()
        d.typing(0, 10)
        d.end = m(30)
        d.open("A", at: 0, session: "a")
        d.open("B", at: 0, session: "b")
        d.act(.done, "B", at: 5)
        d.act(.release, at: 30)
        let l = d.ledger()
        #expect(l.line("A").state == "unfinished")
        #expect(l.line("B").state == "done")
    }
}

struct DayClock {
    let bangkok = TimeZone(identifier: "Asia/Bangkok")!

    func date(_ s: String) -> Date { try! Date.ISO8601FormatStyle().parse(s) }

    @Test func releaseIsTheNextSixOClock() throws {
        let p = DayPolicy()
        #expect(try p.release(after: date("2026-10-04T02:05:00Z"), tz: bangkok) == date("2026-10-04T23:00:00Z"))
        #expect(try p.release(after: date("2026-10-03T21:30:00Z"), tz: bangkok) == date("2026-10-03T23:00:00Z"))
        #expect(try p.release(atOrBefore: date("2026-10-04T02:05:00Z"), tz: bangkok) == date("2026-10-03T23:00:00Z"))
    }

    @Test func aDayOpenedBeforeReleaseIsLabelledByTheChosenRule() throws {
        var p = DayPolicy()
        let twoAM = date("2026-10-04T19:00:00Z")    // 02:00 on 10-05 in Bangkok
        let nineAM = date("2026-10-04T02:00:00Z")   // 09:00 on 10-04
        #expect(try p.label(openedAt: twoAM, tz: bangkok) == "2026-10-05")
        #expect(try p.label(openedAt: nineAM, tz: bangkok) == "2026-10-04")
        p.dayLabel = .releaseWindow
        #expect(try p.label(openedAt: twoAM, tz: bangkok) == "2026-10-04")
        #expect(try p.label(openedAt: nineAM, tz: bangkok) == "2026-10-04")
    }

    @Test func aStoredPolicyDecodesWithItsOwnValues() throws {
        var p = DayPolicy()
        p.presentSeconds = 90
        p.dayLabel = .releaseWindow
        let back = try JSONDecoder().decode(DayPolicy.self, from: JSONEncoder().encode(p))
        #expect(back == p)
        let partial = try JSONDecoder().decode(DayPolicy.self, from: Data("{\"present_s\": 75}".utf8))
        #expect(partial.presentSeconds == 75 && partial.stretchAbsenceSeconds == 2400)
    }
}
