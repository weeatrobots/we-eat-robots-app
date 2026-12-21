import Foundation
import Testing
@testable import WERCore

/// Seconds after an interval's start on a test day, in seconds since 1970.
private let base = 1_791_097_200.0
private func s(_ seconds: Double) -> Double { base + seconds }

private let claude = "com.anthropic.claudefordesktop"
private let browser = "company.thebrowser.dia"

/// A Day under the `interval_first` rule, built from a few readable calls. Times are
/// seconds from the interval under test; the Day opens ten minutes before it.
private struct Day {
    var actions: [LineAction] = []
    var focus: [FocusObservation] = []
    var prompts: [LedgerInput.TypedPrompt] = []
    var intervals: [LedgerInput.TaskInterval] = []
    var end = 0.0
    var policy = DayPolicy.intervalFirstRule

    /// A session's line, opened on its first prompt as the book opens it.
    mutating func session(_ id: String, line: String, firstPrompt t: Double) {
        actions.append(.init(at: s(t), kind: .open, line: line))
        actions.append(.init(at: s(t), kind: .attach, line: line, session: id))
        prompts.append(.init(at: s(t), session: id))
    }
    /// A task typed in Preparation: its line opens and is picked at the interval's start.
    mutating func typed(_ line: String, at t: Double) {
        actions.append(.init(at: s(t), kind: .open, line: line))
        actions.append(.init(at: s(t), kind: .select, line: line))
    }
    mutating func prompt(_ id: String, at t: Double) { prompts.append(.init(at: s(t), session: id)) }
    mutating func front(_ bundle: String, _ session: String? = nil, at t: Double) {
        focus.append(.init(at: s(t), bundleId: bundle, session: session,
                           resolution: session == nil ? FocusResolution.nonSessionApp : FocusResolution.latestPrompt))
    }
    mutating func interval(_ line: String?, from a: Double, to b: Double) {
        intervals.append(.init(span: Span(s(a), s(b)), line: line))
        end = max(end, b)
    }

    func ledger() -> DayLedger {
        var presence = PresenceObservations()
        presence.input = [Span(s(-600), s(end))]
        return Ledger.compute(.init(window: Span(s(-600), s(end)), policy: policy, actions: actions, focus: focus,
                                    presence: presence, intervals: intervals, prompts: prompts))
    }
}

private extension DayLedger {
    /// Active seconds on a line inside a span.
    func seconds(_ line: String, from a: Double, to b: Double) -> Double {
        let within = SpanSet(intervals.filter { $0.line == line }.map { Span($0.start, $0.end) }).clipped(to: Span(s(a), s(b)))
        return (within.total * 10).rounded() / 10
    }
}

/// Three intervals shaped like what the store records, seconds rounded
/// (docs/plans/2026-11-16-tasks-and-island-proposal.md, "Time attribution").
struct IntervalsOfOneAfternoon {
    /// A Sprint on a typed task. A session closed before the Sprint still had the
    /// latest prompt when Claude came to the front; it takes nothing.
    @Test func aSessionPromptedBeforeTheIntervalTakesNoTime() {
        var d = Day()
        d.session("x", line: "Moon phases", firstPrompt: -400)
        d.prompt("x", at: -369)
        d.front(browser, at: -300)
        d.typed("App", at: 0)
        d.interval("App", from: 0, to: 261)
        d.front(claude, "x", at: 11)                       // the stale guess
        d.session("d", line: "Docs", firstPrompt: 104)
        d.front(claude, "d", at: 104)
        d.front(browser, at: 122)
        d.front(claude, "d", at: 134)
        d.session("f", line: "Fork", firstPrompt: 223)
        d.front(claude, "f", at: 223)
        let l = d.ledger()
        #expect(l.seconds("Moon phases", from: 0, to: 261) == 0)
        #expect(l.seconds("Docs", from: 0, to: 261) == 107)   // 18 s, then 89 s after the browser
        #expect(l.seconds("Fork", from: 0, to: 261) == 38)
        #expect(l.seconds("App", from: 0, to: 261) == 116)
        #expect(l.checks.overlappingIntervals == 0)
    }

    /// A Timebox on a task with no session, spent in the browser. Claude came to the
    /// front twice with no prompt; the whole Timebox stays on the task.
    @Test func aGlanceAtAnotherSessionWithoutAPromptMovesNoTime() {
        var d = Day()
        d.session("f", line: "Fork", firstPrompt: -500)
        d.front(browser, at: -400)
        d.typed("Research", at: 0)
        d.interval("Research", from: 0, to: 1530)
        d.front(claude, "f", at: 15)
        d.front(browser, at: 18)
        d.front(claude, "f", at: 22)
        d.front(browser, at: 33)
        let l = d.ledger()
        #expect(l.seconds("Research", from: 0, to: 1530) == 1530)
        #expect(l.seconds("Fork", from: 0, to: 1530) == 0)
    }

    /// A Sprint on a session's task with prompts to two other tasks. Each takes the
    /// time from its prompt while Claude stays in front with that session.
    @Test func aPromptToAnotherTaskTakesTimeWhileClaudeIsInFront() {
        var d = Day()
        d.session("f", line: "Fork", firstPrompt: -550)
        d.session("a", line: "Station import", firstPrompt: -366)
        d.session("w", line: "Folders", firstPrompt: -212)
        d.prompt("w", at: -105)
        d.front(claude, "w", at: -105)
        d.actions.append(.init(at: s(0), kind: .select, line: "Fork"))
        d.interval("Fork", from: 0, to: 1106)
        d.front(browser, at: 38)
        d.front(claude, "w", at: 58)                       // still the stale guess
        d.prompt("f", at: 265); d.front(claude, "f", at: 265)
        d.front(browser, at: 348)
        d.front(claude, "f", at: 364)
        d.prompt("a", at: 374); d.front(claude, "a", at: 374)
        d.prompt("f", at: 501); d.front(claude, "f", at: 501)
        d.prompt("a", at: 526); d.front(claude, "a", at: 526)
        d.prompt("a", at: 564); d.prompt("a", at: 575)
        d.front(browser, at: 607)
        d.front(claude, "f", at: 662)                      // the import session had closed; the fork was the one left
        d.prompt("f", at: 723); d.front(claude, "f", at: 723)
        d.prompt("f", at: 802); d.prompt("f", at: 880)
        d.front(browser, at: 910)
        d.front(claude, "w", at: 997)                      // recorded early; the prompt came at 1061
        d.prompt("w", at: 1061); d.prompt("w", at: 1104)
        let l = d.ledger()
        #expect(l.seconds("Station import", from: 0, to: 1106) == 208)     // 127 + 81
        #expect(l.seconds("Folders", from: 0, to: 1106) == 45)
        #expect(l.seconds("Fork", from: 0, to: 1106) == 853)
        #expect(l.seconds("Fork", from: 0, to: 1106) + l.seconds("Station import", from: 0, to: 1106)
                + l.seconds("Folders", from: 0, to: 1106) == 1106)
    }
}

struct OutsideAnInterval {
    @Test func aTaskGetsTimeOnlyWhileItsSessionIsInFront() {
        var d = Day()
        d.session("a", line: "A", firstPrompt: -600)
        d.front(claude, "a", at: -600)
        d.front(browser, at: -300)                         // other apps count toward no task
        d.front(claude, "a", at: -100)
        d.end = 0
        let l = d.ledger()
        #expect(l.seconds("A", from: -600, to: 0) == 400)
        #expect(l.intervals.allSatisfy { $0.line == "A" })
    }

    @Test func anIntervalWithoutATaskCountsAsOutside() {
        var d = Day()
        d.session("a", line: "A", firstPrompt: -600)
        d.front(claude, "a", at: -600)
        d.interval(nil, from: 0, to: 300)
        d.front(browser, at: 100)
        let l = d.ledger()
        #expect(l.seconds("A", from: 0, to: 300) == 100)
    }

    @Test func afterTheIntervalTheSessionInFrontTakesTheTimeAgain() {
        var d = Day()
        d.session("b", line: "B", firstPrompt: -600)
        d.front(claude, "b", at: -600)
        d.typed("T", at: 0)
        d.interval("T", from: 0, to: 300)
        d.end = 500
        let l = d.ledger()
        #expect(l.seconds("T", from: 0, to: 300) == 300)   // no prompt to B in the interval
        #expect(l.seconds("B", from: 300, to: 500) == 200)
    }
}

struct AttributionPolicy {
    @Test func aDayStoredBeforeTheFieldKeepsTheFocusRule() throws {
        let stored = try JSONDecoder().decode(DayPolicy.self, from: Data(#"{"present_s": 120}"#.utf8))
        #expect(stored.attribution == .focus)
        #expect(DayPolicy().attribution == .lastVisit)
        let again = try JSONDecoder().decode(DayPolicy.self, from: JSONEncoder().encode(DayPolicy()))
        #expect(again.attribution == .lastVisit)
        // A Day stored under `interval_first` keeps it.
        let first = try JSONDecoder().decode(DayPolicy.self, from: Data(#"{"attribution":"interval_first"}"#.utf8))
        #expect(first.attribution == .intervalFirst)
    }

    @Test func settingsThatNameNoAttributionMeanTheCurrentRule() throws {
        let env = try TestEnv()
        try Data(#"{"policy": {"rest": {"grace_s": 30}}}"#.utf8).write(to: env.paths.settings)
        #expect(try Settings.load(env.paths).policy.attribution == .lastVisit)
        try Data(#"{"policy": {"attribution": "focus"}}"#.utf8).write(to: env.paths.settings)
        #expect(try Settings.load(env.paths).policy.attribution == .focus)
    }
}
