import Foundation
import Testing
@testable import WERCore

// Backlog 127: inside an interval, once a visit to another task's session counts, apps
// that host no session stay on that session's task until a session comes to the front
// again (the `last_visit` attribution, brief 2026-11-24-browser-follows-last-visit.md).

private let base = 1_791_097_200.0
private func s(_ seconds: Double) -> Double { base + seconds }
private let claude = DesktopShown.bundleId
private let browser = "company.thebrowser.dia"
private let terminal = "com.mitchellh.ghostty"

/// A Day under `last_visit`, as in AttributionTests: times are seconds from the
/// interval under test, and the Day opens ten minutes before it.
private struct Day {
    var actions: [LineAction] = []
    var focus: [FocusObservation] = []
    var prompts: [LedgerInput.TypedPrompt] = []
    var intervals: [LedgerInput.TaskInterval] = []
    var end = 0.0
    var policy = DayPolicy()
    /// Input spans in seconds from the interval's start; nil is input throughout.
    var input: [(Double, Double)]?

    mutating func session(_ id: String, line: String, firstPrompt t: Double) {
        actions.append(.init(at: s(t), kind: .open, line: line))
        actions.append(.init(at: s(t), kind: .attach, line: line, session: id))
        prompts.append(.init(at: s(t), session: id))
    }
    mutating func prompt(_ id: String, at t: Double) { prompts.append(.init(at: s(t), session: id)) }
    mutating func shown(_ session: String, at t: Double) {
        focus.append(.init(at: s(t), bundleId: claude, session: session, resolution: FocusResolution.desktopShown))
    }
    mutating func typedIn(_ session: String, at t: Double) {
        focus.append(.init(at: s(t), bundleId: terminal, session: session, resolution: FocusResolution.latestPrompt))
    }
    mutating func other(at t: Double) {
        focus.append(.init(at: s(t), bundleId: browser, session: nil, resolution: FocusResolution.nonSessionApp))
    }
    mutating func bot(at t: Double) {
        focus.append(.init(at: s(t), bundleId: "com.example.botbrowser", session: nil, resolution: FocusResolution.botApp))
    }
    mutating func interval(_ line: String?, from a: Double, to b: Double) {
        intervals.append(.init(span: Span(s(a), s(b)), line: line))
        end = max(end, b)
    }

    func ledger() -> DayLedger {
        var presence = PresenceObservations()
        presence.input = input.map { $0.map { Span(s($0.0), s($0.1)) } } ?? [Span(s(-600), s(end))]
        return Ledger.compute(.init(window: Span(s(-600), s(end)), policy: policy, actions: actions, focus: focus,
                                    presence: presence, intervals: intervals, prompts: prompts))
    }
}

private extension DayLedger {
    func seconds(_ line: String, from a: Double, to b: Double) -> Double {
        let within = SpanSet(intervals.filter { $0.line == line }.map { Span($0.start, $0.end) }).clipped(to: Span(s(a), s(b)))
        return (within.total * 10).rounded() / 10
    }
    func seconds(from a: Double, to b: Double) -> Double {
        let within = SpanSet(intervals.map { Span($0.start, $0.end) }).clipped(to: Span(s(a), s(b)))
        return (within.total * 10).rounded() / 10
    }
}

/// The two sessions of every case: the interval's own (Book) and another task's (Tutorial).
private func twoSessions(_ d: inout Day, interval: (Double, Double) = (0, 600)) {
    d.session("b", line: "Book", firstPrompt: -500)
    d.session("t", line: "Tutorial", firstPrompt: -400)
    d.shown("b", at: -10)
    d.actions.append(.init(at: s(0), kind: .select, line: "Book"))
    d.interval("Book", from: interval.0, to: interval.1)
}

/// A focus sequence of 25 minutes with many short switches, seconds from the Timebox's start:
/// a prompt to the other task's chat, then a video in the browser with short returns
/// to the chat, until the book's chat is shown again.
private func manySwitches(_ d: inout Day) {
    twoSessions(&d, interval: (0, 1500))
    d.shown("t", at: 405)
    d.prompt("t", at: 425)
    d.other(at: 429)
    d.shown("t", at: 437)
    d.other(at: 438)
    d.shown("t", at: 509)
    d.other(at: 511)
    d.shown("t", at: 514)
    d.other(at: 515)
    d.shown("t", at: 523)
    d.prompt("t", at: 529)
    d.other(at: 530)
    d.shown("t", at: 742)
    d.shown("b", at: 765)
    d.other(at: 800)                                    // after the book's chat: the interval's task
}

struct BrowserFollowsTheLastVisit {
    @Test func newDaysOpenWithTheRule() {
        #expect(DayPolicy().attribution == .lastVisit && DayPolicy.Attribution.lastVisit.rawValue == "last_visit")
        #expect(DayPolicy.Attribution.lastVisit.intervalTaskFirst && DayPolicy.Attribution.intervalFirst.intervalTaskFirst)
        #expect(!DayPolicy.Attribution.focus.intervalTaskFirst)
    }

    /// The case: the video in the browser counts on the other task's session, visited on
    /// purpose, until the book's chat comes back.
    @Test func aSequenceOfManySwitches() {
        var d = Day()
        manySwitches(&d)
        let l = d.ledger()
        #expect(l.seconds("Tutorial", from: 0, to: 1500) == 360)
        #expect(l.seconds("Book", from: 0, to: 1500) == 1140)
        #expect(l.seconds(from: 0, to: 1500) == 1500)  // the interval's task plus its other tasks is its screen time
        let carried = l.intervals.filter { $0.resolution == Ledger.lastVisit }
        #expect(!carried.isEmpty && carried.allSatisfy { $0.line == "Tutorial" && $0.session == "t" && $0.bundleId == browser })
        #expect(l.intervals.contains { $0.line == "Book" && $0.start == s(800) && $0.resolution == Ledger.intervalTask })
    }

    /// The same record under `interval_first`, as a Day under that rule computes it.
    @Test func aDayUnderTheOldValueComputesUnchanged() {
        var d = Day()
        d.policy = .intervalFirstRule
        manySwitches(&d)
        let l = d.ledger()
        #expect(l.seconds("Tutorial", from: 0, to: 1500) == 58)
        #expect(l.seconds("Book", from: 0, to: 1500) == 1442)
        #expect(!l.intervals.contains { $0.resolution == Ledger.lastVisit })
    }

    /// A look under `visitS` moves no time and starts no carry; a read of `visitS` does,
    /// and a short return to the same chat keeps it.
    @Test func aLookStartsNothingAndAReadCarries() {
        var d = Day()
        twoSessions(&d)
        d.shown("t", at: 100)
        d.other(at: 105)                                // a five-second look
        d.shown("b", at: 300)
        d.shown("t", at: 400)
        d.other(at: 412)                                // a twelve-second read
        d.shown("t", at: 500)
        d.other(at: 503)                                // back for three seconds: the same visit
        d.shown("b", at: 550)
        let l = d.ledger()
        #expect(l.seconds("Tutorial", from: 0, to: 400) == 0)
        #expect(l.seconds("Tutorial", from: 400, to: 600) == 150)
        #expect(l.seconds("Book", from: 0, to: 600) == 450)
    }

    /// Another session coming to the front ends the carry, even for a look.
    @Test func anotherSessionEndsTheCarry() {
        var d = Day()
        twoSessions(&d)
        d.session("x", line: "Mail", firstPrompt: -300)
        d.shown("t", at: 100)
        d.prompt("t", at: 110)
        d.other(at: 120)
        d.shown("x", at: 200)                           // a three-second look at a third task
        d.other(at: 203)
        let l = d.ledger()
        #expect(l.seconds("Tutorial", from: 0, to: 600) == 100)
        #expect(l.seconds("Mail", from: 0, to: 600) == 0)
        #expect(l.seconds("Book", from: 0, to: 600) == 500)
    }

    /// The interval's own session coming back ends the carry, as another session does.
    @Test func theIntervalsOwnSessionEndsTheCarry() {
        var d = Day()
        twoSessions(&d)
        d.shown("t", at: 100)
        d.prompt("t", at: 110)
        d.other(at: 120)
        d.shown("b", at: 300)
        d.other(at: 302)
        let l = d.ledger()
        #expect(l.seconds("Tutorial", from: 0, to: 600) == 200)
        #expect(l.seconds("Book", from: 0, to: 600) == 400)
    }

    /// A gap in Present shorter than `stretch_absence_s` (a video watched without input)
    /// keeps the carry; a longer absence ends it, and the browser counts on the
    /// interval's task again.
    @Test func onlyALongAbsenceEndsTheCarry() {
        var d = Day()
        twoSessions(&d, interval: (0, 3600))
        // Present: -600 to 270, 400 to 720, 3200 to 3600 (two minutes after each last input).
        d.input = [(-600, 150), (400, 600), (3200, 3600)]
        d.shown("t", at: 100)
        d.prompt("t", at: 110)
        d.other(at: 120)
        let l = d.ledger()
        #expect(l.seconds("Tutorial", from: 0, to: 720) == 490)   // a 130-second gap keeps it
        #expect(l.seconds("Book", from: 0, to: 720) == 100)
        #expect(l.seconds("Book", from: 3200, to: 3600) == 400) // a 2480-second absence ends it
        #expect(l.seconds("Tutorial", from: 720, to: 3600) == 0)
    }

    /// A bot app counts toward no task and leaves the carry as it was.
    @Test func aBotAppCountsTowardNoTask() {
        var d = Day()
        twoSessions(&d)
        d.shown("t", at: 100)
        d.prompt("t", at: 110)
        d.other(at: 120)
        d.bot(at: 200)
        d.other(at: 230)
        let l = d.ledger()
        #expect(l.seconds("Tutorial", from: 0, to: 600) == 470)
        #expect(l.seconds("Book", from: 0, to: 600) == 100)
        #expect(l.seconds(from: 200, to: 230) == 0)
        #expect(l.seconds(from: 0, to: 600) == 570)
    }

    /// The carry ends with its interval: outside one the browser counts toward no task,
    /// and the next interval starts on its own task.
    @Test func theCarryEndsWithItsInterval() {
        var d = Day()
        twoSessions(&d, interval: (0, 300))
        d.shown("t", at: 100)
        d.prompt("t", at: 110)
        d.other(at: 120)
        d.interval("Book", from: 400, to: 700)
        let l = d.ledger()
        #expect(l.seconds("Tutorial", from: 0, to: 700) == 200)
        #expect(l.seconds(from: 300, to: 400) == 0)
        #expect(l.seconds("Book", from: 400, to: 700) == 300)
    }

    /// A session found by its latest prompt (a terminal) carries as a shown chat does.
    @Test func aTerminalSessionCarriesToo() {
        var d = Day()
        twoSessions(&d)
        d.typedIn("t", at: 100)
        d.prompt("t", at: 110)
        d.other(at: 150)
        d.shown("b", at: 400)
        let l = d.ledger()
        #expect(l.seconds("Tutorial", from: 0, to: 600) == 290)
        #expect(l.seconds("Book", from: 0, to: 600) == 310)
    }
}
