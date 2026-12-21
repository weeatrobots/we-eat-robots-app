import Foundation
import Testing
@testable import WERCore

private let bangkok = TimeZone(identifier: "Asia/Bangkok")!
/// UTC on 2026-10-03; Bangkok is seven hours ahead, so the Day releases at 23:00 UTC.
private func at(_ s: String) -> Date { Clock.parse("2026-10-03T\(s).000Z")! }
private func secs(_ s: String) -> Double { at(s).timeIntervalSince1970 }
private let early = Clock.parse("2026-10-01T00:00:00Z")!
private let day = "2026-10-03"

private func book(_ env: TestEnv) throws -> DayBook {
    let b = try DayBook(store: env.store, paths: env.paths, now: early)
    b.timeZone = { bangkok }
    return b
}

/// Input every 30 seconds from `a` to `e` (inclusive), as the sampler records it.
private func typing(_ b: DayBook, _ a: String, _ e: String) throws {
    var t = at(a)
    while t <= at(e) {
        try b.recordSample(now: t, idleAny: 0, idleKey: 0, locked: false, displayAsleep: false)
        t = t.addingTimeInterval(30)
    }
}

/// A Day at the computer from 04:00 with one meeting on the calendar, opened at its start.
private func dayWithMeeting(_ env: TestEnv, from: String = "04:30:00", to: String = "05:00:00",
                            typedUntil: String = "05:10:00") throws -> DayBook {
    let b = try book(env)
    try typing(b, "04:00:00", typedUntil)
    try b.ingestEvents([CalendarEvent(id: "ev1", title: "Weekly sync", start: secs(from), end: secs(to),
                                      hasAttendees: true, hasConferenceLink: true)], source: "test", now: at("04:00:00"))
    try b.tickMeetings(now: at(from).addingTimeInterval(1))
    return b
}

private func flow(_ b: DayBook, _ t: String) throws -> Flow { try #require(try b.strip(now: at(t)).flow) }

private func meetingBlocks(_ f: Flow) -> [Span] { f.dayLine.filter { $0.kind == .meeting }.map { Span($0.start, $0.end) } }

private func meeting(_ b: DayBook, _ t: String) throws -> DayLedger.MeetingResult {
    try #require(try b.strip(now: at(t)).lines.first { $0.isMeeting }?.meeting)
}

private func origins(_ env: TestEnv) throws -> [String] {
    try env.store.rows("SELECT origin FROM line_action WHERE kind = 'done' ORDER BY seq").compactMap { $0["origin"] as? String }
}

struct MeetingEnds {
    /// A calendar meeting that runs past a soft finish holds the question: none while it
    /// runs, and after it the question waits for the first input.
    @Test func aMeetingPastTheFinishHoldsTheQuestion() throws {
        let env = try TestEnv()
        // The usual finish is 18:00 in Bangkok, 11:00 UTC; the meeting runs 10:45 to 11:30.
        let b = try dayWithMeeting(env, from: "10:45:00", to: "11:30:00", typedUntil: "11:20:00")
        var f = try flow(b, "11:10:00")
        // The usual finish moved to the meeting's end (backlog 130).
        #expect(f.finish.mode == "soft" && f.finish.at == secs("11:30:00"))
        #expect(f.meeting != nil && f.moment != .finish)
        // Past its end the meeting is asked about first, then the finish.
        try typing(b, "11:31:00", "11:31:30")
        f = try flow(b, "11:31:30")
        #expect(f.meeting?.ask == "over" && f.moment != .finish)
        try b.meetingDone(at: at("11:31:30"))
        try typing(b, "11:32:00", "11:32:30")
        #expect(try flow(b, "11:32:30").moment == .finish)
    }

    /// A break inside the meeting ends its line, but the calendar's meeting still holds
    /// the question until its end.
    @Test func aBreakInsideTheMeetingKeepsTheQuestionHeld() throws {
        let env = try TestEnv()
        let b = try dayWithMeeting(env, from: "10:45:00", to: "11:30:00", typedUntil: "11:05:00")
        try b.takeRest(commit: false, at: at("11:05:00"))
        try b.endRest(wayOut: false, at: at("11:12:00"))
        try typing(b, "11:12:00", "11:20:00")
        let f = try flow(b, "11:20:00")
        #expect(f.meeting == nil && f.moment != .finish)
        try typing(b, "11:20:30", "11:30:30")
        #expect(try flow(b, "11:30:30").moment == .finish)
    }

    /// Meeting done ends the hold at the tap: the question comes at the next input.
    @Test func meetingDoneReleasesTheQuestion() throws {
        let env = try TestEnv()
        let b = try dayWithMeeting(env, from: "10:45:00", to: "11:30:00", typedUntil: "11:10:00")
        try b.meetingDone(at: at("11:10:00"))
        try typing(b, "11:10:30", "11:11:00")
        #expect(try flow(b, "11:11:00").moment == .finish)
    }

    @Test func aMeetingNobodyEndsRunsToItsEventsEnd() throws {
        let env = try TestEnv()
        let b = try dayWithMeeting(env)
        var f = try flow(b, "04:45:00")
        #expect(f.meeting?.line == "L1" && f.meeting?.name == "Weekly sync" && f.meeting?.ask == nil)
        #expect(f.meeting?.start == secs("04:30:00") && f.meeting?.end == secs("05:00:00"))
        #expect(meetingBlocks(f) == [Span(secs("04:30:00"), secs("04:45:00"))])
        try b.tickMeetings(now: at("05:00:02"))
        #expect(try flow(b, "05:00:30").meeting?.ask == "over")
        try b.tickMeetings(now: at("05:10:00"))
        f = try flow(b, "05:10:00")
        #expect(f.meeting == nil)
        #expect(meetingBlocks(f) == [Span(secs("04:30:00"), secs("05:00:00"))])
        let m = try meeting(b, "05:10:00")
        #expect(m.start == secs("04:30:00") && m.end == secs("05:00:00"))
        #expect(m.presentS == 1800 && m.attention == 1)
        #expect(try origins(env) == ["meeting_end"])
    }

    @Test func startingAnIntervalEndsTheMeetingThere() throws {
        let env = try TestEnv()
        let b = try dayWithMeeting(env)
        try b.startInterval(mode: .sprint, minutes: 25, task: "Write", at: at("04:42:00"))
        try b.tickMeetings(now: at("05:00:02"))            // the event's end changes nothing: it has ended
        let f = try flow(b, "05:10:00")
        #expect(f.meeting == nil)
        #expect(meetingBlocks(f) == [Span(secs("04:30:00"), secs("04:42:00"))])
        #expect(f.dayLine.contains { $0.kind == .interval && $0.start == secs("04:42:00") })
        let m = try meeting(b, "05:10:00")
        #expect(m.end == secs("04:42:00"))
        #expect(m.presentS == 720 && m.activeS == 720 && m.attention == 1)
        #expect(try b.strip(now: at("05:10:00")).lines.first { $0.isMeeting }?.closedAt == secs("04:42:00"))
        #expect(try origins(env) == ["meeting_interval"])
    }

    @Test func aRecoveryBreakEndsTheMeetingThere() throws {
        let env = try TestEnv()
        let b = try dayWithMeeting(env, typedUntil: "04:45:00")
        let rest = try b.takeRest(commit: false, at: at("04:45:00"))
        #expect(rest.kind == .recovery)
        try b.tickMeetings(now: at("05:00:02"))
        let f = try flow(b, "04:50:00")
        #expect(f.meeting == nil)
        #expect(meetingBlocks(f) == [Span(secs("04:30:00"), secs("04:45:00"))])
        #expect(f.dayLine.contains { $0.kind == .rest && $0.start == secs("04:45:00") })
        #expect(try meeting(b, "04:50:00").end == secs("04:45:00"))
        #expect(try origins(env) == ["meeting_break"])
    }

    @Test func aCommittedBreakEndsTheMeetingThere() throws {
        let env = try TestEnv()
        let b = try dayWithMeeting(env, typedUntil: "04:45:00")
        let rest = try b.takeRest(commit: true, at: at("04:45:00"))
        #expect(rest.kind == .committed)
        #expect(try meeting(b, "04:50:00").end == secs("04:45:00"))
        #expect(try flow(b, "04:50:00").meeting == nil)
        #expect(try origins(env) == ["meeting_break"])
    }

    @Test func meetingDoneEndsTheMeetingThereAndIsRefusedWhenNoneRuns() throws {
        let env = try TestEnv()
        let b = try dayWithMeeting(env)
        let runner = DayRunner(collector: env.collector, book: b)
        #expect(runner.command(["cmd": "meeting", "action": "done"], now: at("04:40:00"))["ok"] as? Bool == true)
        let f = try flow(b, "05:10:00")
        #expect(f.meeting == nil)
        #expect(meetingBlocks(f) == [Span(secs("04:30:00"), secs("04:40:00"))])
        // The attention figure and the present time are the ten minutes it ran, not the event's thirty.
        let m = try meeting(b, "05:10:00")
        #expect(m.end == secs("04:40:00") && m.presentS == 600 && m.attention == 1)
        #expect(try origins(env) == ["meeting_done"])
        let again = runner.command(["cmd": "meeting", "action": "done"], now: at("04:41:00"))
        #expect((again["error"] as? String)?.contains("no meeting is running") == true)
        #expect(runner.command(["cmd": "meeting", "action": "end"], now: at("04:41:00"))["error"] != nil)
    }

    @Test func screenTimeAfterAnEarlyEndIsNoLongerTheMeetings() throws {
        let env = try TestEnv()
        let b = try dayWithMeeting(env)
        try b.meetingDone(at: at("04:40:00"))
        let f = try flow(b, "05:10:00")
        let screen = f.dayLine.filter { $0.kind == .screen }.map { Span($0.start, $0.end) }
        #expect(screen == [Span(secs("04:00:00"), secs("04:30:00")), Span(secs("04:40:00"), secs("05:10:00"))])
    }

    @Test func anIntervalAlreadyRunningAtAMeetingsStartLeavesTheMeetingToItsEvent() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "04:00:00", "05:10:00")
        try b.ingestEvents([CalendarEvent(id: "ev1", title: "Weekly sync", start: secs("04:30:00"), end: secs("05:00:00"),
                                          hasAttendees: true, hasConferenceLink: true)], source: "test", now: at("04:00:00"))
        try b.startInterval(mode: .sprint, minutes: 25, task: "Write", at: at("04:20:00"))
        try b.tickMeetings(now: at("04:30:01"))
        // The meeting opens beside the interval; the day line draws the interval.
        var f = try flow(b, "04:35:00")
        #expect(f.moment == .running && f.meeting?.line == "L2")
        #expect(meetingBlocks(f).isEmpty)
        try b.finishInterval(done: false, at: at("04:40:00"))
        f = try flow(b, "04:50:00")
        #expect(f.meeting?.line == "L2")
        #expect(meetingBlocks(f) == [Span(secs("04:40:00"), secs("04:50:00"))])
        try b.tickMeetings(now: at("05:10:00"))
        #expect(try meeting(b, "05:10:00").end == secs("05:00:00"))
        #expect(try origins(env) == ["meeting_end"])
    }

    @Test func anIntervalOnTheMeetingsOwnTaskKeepsItsLineOpen() throws {
        let env = try TestEnv()
        let b = try dayWithMeeting(env)
        let iv = try b.startInterval(mode: .sprint, minutes: 25, line: "L1", at: at("04:42:00"))
        #expect(iv.line == "\(day)/L1")
        #expect(try b.state(day: day).isOpen("\(day)/L1"))
        #expect(try origins(env).isEmpty)
    }

    @Test func aReleasedDayReadsItsMeetingsAsBefore() throws {
        let env = try TestEnv()
        let b = try dayWithMeeting(env)
        try b.tickMeetings(now: at("05:00:02"))
        // A second meeting still running at the Day's release at 23:00.
        try b.ingestEvents([
            CalendarEvent(id: "ev1", title: "Weekly sync", start: secs("04:30:00"), end: secs("05:00:00"),
                          hasAttendees: true, hasConferenceLink: true),
            CalendarEvent(id: "ev2", title: "Late call", start: secs("22:50:00"), end: secs("23:20:00"),
                          hasAttendees: true, hasConferenceLink: true),
        ], source: "test", now: at("22:00:00"))
        try b.tickMeetings(now: at("22:50:01"))
        try b.releaseDue(now: at("23:00:01"))
        let d = try #require(try b.days().last { $0.id == day })
        #expect(d.releasedAt != nil)
        let l = try b.ledger(d, now: at("23:30:00"))
        #expect(l.meetings.map(\.end) == [secs("05:00:00"), secs("23:20:00")])
        #expect(l.lines.map(\.state) == ["done", "unfinished"])
        #expect(throws: DayBook.BookError.self) { try b.meetingDone(at: at("22:55:00")) }   // a released Day is frozen
    }
}

/// The ledger's rule alone: a meeting ends where its line is marked done.
struct MeetingSpans {
    @Test func aMeetingsSpanIsItsEventCutAtAnEarlierDone() {
        let event = Span(100, 400)
        #expect(Ledger.meetingSpan(event: event, doneAt: nil) == event)        // still open, or never done
        #expect(Ledger.meetingSpan(event: event, doneAt: 400) == event)        // done at the event's end
        #expect(Ledger.meetingSpan(event: event, doneAt: 900) == event)        // reopened and done later
        #expect(Ledger.meetingSpan(event: event, doneAt: 250) == Span(100, 250))
        #expect(Ledger.meetingSpan(event: event, doneAt: 50) == Span(100, 100))
    }

    @Test func underTheFocusRuleTheLineBeforeComesBackAtTheEarlyEnd() {
        let base = 1_791_097_200.0
        func m(_ minutes: Double) -> Double { base + minutes * 60 }
        var presence = PresenceObservations()
        presence.input = [Span(m(0), m(90))]
        let actions: [LineAction] = [
            .init(at: m(0), kind: .open, line: "A"), .init(at: m(0), kind: .attach, line: "A", session: "a"),
            .init(at: m(30), kind: .open, line: "M"), .init(at: m(45), kind: .done, line: "M"),
        ]
        let focus = [FocusObservation(at: m(0), bundleId: "com.mitchellh.ghostty", session: "a", resolution: FocusResolution.latestPrompt)]
        let l = Ledger.compute(.init(window: Span(m(0), m(90)), policy: .focusRule, actions: actions, focus: focus,
                                     presence: presence,
                                     corrections: .init(meetings: [.init(line: "M", event: Span(m(30), m(60)))])))
        #expect(l.switches.map(\.to) == ["A", "M", "A"])
        #expect(l.switches.last?.at == m(45) && l.switches.last?.cause == "meeting_end")
        let meeting = l.meetings[0]
        #expect(meeting.start == m(30) && meeting.end == m(45))
        #expect(meeting.presentS == 900 && meeting.activeS == 900 && meeting.attention == 1)
        #expect(abs((l.lines.first { $0.id == "A" }?.activeS ?? 0) - 75 * 60) < 0.001)
    }
}

// A meeting earns rest for its whole span, at the computer or not (backlog 115).
struct MeetingsEarnRest {
    /// Typing 04:00 to 04:30 and 05:00 to 05:10, nothing at the Mac in between.
    private func day(_ env: TestEnv, meeting: Bool, link: Bool = true) throws -> DayBook {
        let b = try book(env)
        try typing(b, "04:00:00", "04:30:00")
        try typing(b, "05:00:00", "05:10:00")
        if meeting {
            try b.ingestEvents([CalendarEvent(id: "ev1", title: "Phone call", start: secs("04:30:00"), end: secs("05:00:00"),
                                              hasAttendees: true, hasConferenceLink: link)], source: "test", now: at("04:00:00"))
            try b.tickMeetings(now: at("04:30:01"))
            try b.tickMeetings(now: at("05:00:02"))
        }
        return b
    }

    @Test func aMeetingAwayFromTheMacEarnsRestForItsWholeSpan() throws {
        let env = try TestEnv()
        let f = try flow(try day(env, meeting: true), "05:10:00")
        // 70 minutes of screen time owe 14 minutes; the meeting's half hour repaid nothing.
        #expect(abs(f.rest.dueS - 840) < 1)
    }

    /// An event with no conference link is no meeting: the time away is rest, and nothing is tracked.
    @Test func anEventWithNoLinkIsNoMeeting() throws {
        let env = try TestEnv()
        let b = try day(env, meeting: true, link: false)
        let f = try flow(b, "05:10:00")
        // As with no meeting: 30 minutes earn 6, the half hour away repays them, the last 10 earn 2.
        #expect(abs(f.rest.dueS - 120) < 1)
        let met = (f.met ?? []).map { $0.name }
        #expect(met.isEmpty && f.meeting == nil)
        #expect(env.count("SELECT count(*) FROM meeting") == 0)
    }

    /// A started meeting whose event loses its link stops being one.
    @Test func aStartedMeetingThatLosesItsLinkIsGone() throws {
        let env = try TestEnv()
        let b = try day(env, meeting: true, link: true)
        try b.ingestEvents([CalendarEvent(id: "ev1", title: "Phone call", start: secs("04:30:00"), end: secs("05:00:00"),
                                          hasAttendees: true, hasConferenceLink: false)], source: "test", now: at("05:05:00"))
        #expect(abs(try flow(b, "05:10:00").rest.dueS - 120) < 1)
        #expect(env.count("SELECT count(*) FROM meeting") == 0)
    }

    @Test func withoutTheMeetingTheHalfHourAwayRepays() throws {
        let env = try TestEnv()
        let f = try flow(try day(env, meeting: false), "05:10:00")
        // 30 minutes earn 6, the half hour away repays them, the last 10 earn 2.
        #expect(abs(f.rest.dueS - 120) < 1)
    }

    @Test func aMeetingEndedEarlyEarnsOnlyUpToItsEnd() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "04:00:00", "04:30:00")
        try typing(b, "05:00:00", "05:10:00")
        try b.ingestEvents([CalendarEvent(id: "ev1", title: "Phone call", start: secs("04:30:00"), end: secs("05:00:00"),
                                          hasAttendees: true, hasConferenceLink: true)], source: "test", now: at("04:00:00"))
        try b.tickMeetings(now: at("04:30:01"))
        try b.meetingDone(at: at("04:45:00"))
        let f = try flow(b, "05:10:00")
        // 45 minutes earn 9, the 15 away repay them, the last 10 earn 2.
        #expect(abs(f.rest.dueS - 120) < 1)
    }

    @Test func aMeetingDeletedFromTheCalendarLeavesTheDayAndItsRest() throws {
        let env = try TestEnv()
        let b = try day(env, meeting: true)
        try b.ingestEvents([], source: "test", now: at("05:05:00"))
        let f = try flow(b, "05:10:00")
        #expect(meetingBlocks(f).isEmpty)
        #expect(abs(f.rest.dueS - 120) < 1)
        #expect(try b.meetings(day: "2026-10-03").isEmpty)
    }

    @Test func aRunningMeetingDeletedFromTheCalendarStopsRunning() throws {
        let env = try TestEnv()
        let b = try day(env, meeting: false)
        try b.ingestEvents([CalendarEvent(id: "ev1", title: "Phone call", start: secs("04:30:00"), end: secs("05:00:00"),
                                          hasAttendees: true, hasConferenceLink: true)], source: "test", now: at("04:00:00"))
        try b.tickMeetings(now: at("04:30:01"))
        #expect(try flow(b, "04:40:00").meeting != nil)
        try b.ingestEvents([], source: "test", now: at("04:40:00"))
        let f = try flow(b, "04:41:00")
        #expect(f.meeting == nil && meetingBlocks(f).isEmpty)
        #expect(try origins(env) == ["meeting_removed"])
    }
}

// The usual finish moves to the end of the day's last meeting (backlog 130).
// The usual finish is 18:00 in Bangkok, 11:00 UTC.
struct UsualFinishAfterMeetings {
    private func day(_ env: TestEnv, _ events: [(String, String, String)]) throws -> DayBook {
        let b = try book(env)
        try typing(b, "04:00:00", "04:10:00")
        try b.ingestEvents(events.enumerated().map { i, e in
            CalendarEvent(id: "ev\(i)", title: e.0, start: secs(e.1), end: secs(e.2), hasAttendees: true, hasConferenceLink: true)
        }, source: "test", now: at("04:00:00"))
        return b
    }

    @Test func aMeetingThatEndsAfterTheUsualFinishMovesIt() throws {
        let env = try TestEnv()
        let b = try day(env, [("Standup", "05:00:00", "05:30:00"), ("Planning", "11:00:00", "14:30:00"),
                                        ("Client workshop", "10:30:00", "12:00:00")])
        let f = try flow(b, "04:10:00").finish
        #expect(f.at == secs("14:30:00") && f.usual && f.mode == "soft" && f.after == "Planning")
    }

    @Test func meetingsBeforeTheUsualFinishLeaveIt() throws {
        let env = try TestEnv()
        let b = try day(env, [("Standup", "05:00:00", "05:30:00"), ("Review", "10:00:00", "11:00:00")])
        let f = try flow(b, "04:10:00").finish
        #expect(f.at == secs("11:00:00") && f.usual && f.after == nil)
    }

    @Test func anUnavailableBlockDoesNotCount() throws {
        let env = try TestEnv()
        let b = try day(env, [("Unavailable", "10:00:00", "15:00:00")])
        let f = try flow(b, "04:10:00").finish
        #expect(f.at == secs("11:00:00") && f.after == nil)
    }

    @Test func aFinishSetByHandStays() throws {
        let env = try TestEnv()
        let b = try day(env, [("Planning", "11:00:00", "14:30:00")])
        _ = try b.setStop(mode: .soft, finish: "19:00", at: at("04:05:00"))            // 12:00 UTC
        let f = try flow(b, "04:10:00").finish
        #expect(f.at == secs("12:00:00") && !f.usual && f.after == nil)
    }

    @Test func meetingDoneBeforeTheEventsEndBringsTheFinishThere() throws {
        let env = try TestEnv()
        let b = try day(env, [("Planning", "11:00:00", "14:30:00")])
        try typing(b, "10:55:00", "12:00:00")
        try b.tickMeetings(now: at("11:00:01"))
        try b.meetingDone(at: at("11:40:00"))
        #expect(try flow(b, "11:41:00").finish.at == secs("11:40:00"))
    }
}
