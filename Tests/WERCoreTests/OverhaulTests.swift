import Foundation
import Testing
@testable import WERCore

// The rules of the 17 December overhaul: Skydive, calls, coordination, names.

private func at(_ s: String) -> Date { Clock.parse("2026-10-03T\(s).000Z")! }
private func secs(_ s: String) -> Double { at(s).timeIntervalSince1970 }

private func book(_ env: TestEnv) throws -> DayBook {
    let b = try DayBook(store: env.store, paths: env.paths, now: Clock.parse("2026-10-01T00:00:00Z")!)
    b.timeZone = { TimeZone(identifier: "Asia/Bangkok")! }
    return b
}

/// One sample a second from `a` to `e`; `idle` is the person's, `posted` Skydive's input.
private func run(_ b: DayBook, _ a: String, _ e: String, step: Double = 1, idle: Double = 0, call: Bool = false, posted: Bool = false,
                 agent: Bool = false, tick: Bool = false) throws {
    var t = at(a), left = idle
    b.agentRuns = agent
    while t <= at(e) {
        try b.recordSample(now: t, idleAny: left, idleKey: left, locked: false, displayAsleep: false, inCall: call, agentPosted: posted)
        if tick {
            try b.tickMeetings(now: t)
            try b.tickFlow(now: t)
            try b.tickOpenBreak(now: t, touching: left < 1.5)
        }
        t = t.addingTimeInterval(step)
        if idle > 0 { left += step }
    }
}

private func flow(_ b: DayBook, _ t: String) throws -> Flow { try #require(try b.strip(now: at(t)).flow) }

private func prompt(_ env: TestEnv, _ b: DayBook, _ session: String, title: String, at t: String, mates: [String] = []) throws {
    try env.store.run("""
        INSERT OR IGNORE INTO session(id, config_dir, cwd, entrypoint, title, title_source, first_seen, provenance)
        VALUES (?,?,?,'cli',?,'hook',?,'hook')
        """, [.text(session), .text(env.personal.path), .text(env.repo.path), .text(title), .text(Clock.iso(at(t)))])
    try env.store.run("INSERT INTO prompt(uuid, session_id, ts, kind, provenance) VALUES (?,?,?,'human','hook')",
                      [.text(UUID().uuidString), .text(session), .text(Clock.iso(at(t)))])
    try b.handlePrompts { $0 == session ? mates : [] }
    try b.recordFocus(at: at(t), bundleId: DesktopShown.bundleId, session: session, resolution: FocusResolution.desktopShown)
}

struct HandOrAgent {
    @Test func postedInputIsTheAgentsOnlyWhileItRuns() {
        var h = HumanInput()
        #expect(h.read(idleAny: 0.1, idleKey: 50, hardware: (300, 300), agentRuns: false) == .init(idleAny: 0.1, idleKey: 50, posted: false))
        for _ in 0..<HumanInput.warmUp { _ = h.read(idleAny: 0.1, idleKey: 50, hardware: (300, 300), agentRuns: true) }
        #expect(h.read(idleAny: 0.1, idleKey: 50, hardware: (300, 400), agentRuns: true) == .init(idleAny: 300, idleKey: 400, posted: true))
        // The person's own hand, a sample late.
        #expect(h.read(idleAny: 0.1, idleKey: 50, hardware: (1, 50), agentRuns: true).posted == false)
        #expect(h.read(idleAny: 0.1, idleKey: 50, hardware: nil, agentRuns: true).idleAny == 0.1)
    }

    @Test func aCommittedBreakStaysOpenForSkydiveAndThePersonBreaksIt() throws {
        let env = try TestEnv(), b = try book(env)
        try run(b, "03:00:00", "03:30:00", step: 30)
        try b.takeRest(commit: true, at: at("03:30:00"))
        #expect(try flow(b, "03:30:01").breakNow?.uncovered == nil)
        // Skydive works on; the person is away.
        try run(b, "03:30:01", "03:31:00", idle: 1, posted: true, agent: true, tick: true)
        var f = try flow(b, "03:31:00")
        #expect(f.moment == .committedBreak && f.breakNow?.uncovered == true && f.agent?.working == true)
        // Seconds of the person's own input add up.
        try run(b, "03:31:01", "03:31:04", posted: true, agent: true, tick: true)
        #expect(try flow(b, "03:31:04").breakNow?.broken == 0.5)
        try run(b, "03:31:05", "03:31:09", posted: true, agent: true, tick: true)
        f = try flow(b, "03:31:09")
        #expect(f.breakNow == nil && f.lastBreak?.endedBy == "broken")
    }

    @Test func aBreakThatIsNotCommittedStaysOpenForSkydiveToo() throws {
        let env = try TestEnv(), b = try book(env)
        try run(b, "03:00:00", "03:30:00", step: 30)
        try b.takeRest(commit: false, at: at("03:30:00"))
        #expect(try flow(b, "03:30:01").breakNow?.uncovered == nil)
        try run(b, "03:30:01", "03:31:00", idle: 1, posted: true, agent: true, tick: true)
        let f = try flow(b, "03:31:00")
        #expect(f.moment == .recoveryBreak && f.breakNow?.uncovered == true)
        // The person's own hand never breaks it: it asks, as under the cover.
        try run(b, "03:31:01", "03:31:12", posted: true, agent: true, tick: true)
        #expect(try flow(b, "03:31:12").breakNow?.broken == 0)
    }

    @Test func withoutSkydiveTheCoverStays() throws {
        let env = try TestEnv(), b = try book(env)
        try run(b, "03:00:00", "03:30:00", step: 30)
        try b.takeRest(commit: true, at: at("03:30:00"))
        try run(b, "03:30:01", "03:31:00", tick: true)
        #expect(try flow(b, "03:31:00").breakNow?.uncovered == nil)
        #expect(throws: (any Error).self) { try b.yieldCover(at: at("03:31:00")) }
        b.agentRuns = true
        try b.yieldCover(at: at("03:31:00"))
        #expect(try flow(b, "03:31:00").breakNow?.uncovered == true)
    }
}

struct Calls {
    private func day(_ env: TestEnv) throws -> DayBook {
        let b = try book(env)
        try run(b, "04:00:00", "04:29:00", step: 30)
        try b.ingestEvents([CalendarEvent(id: "ev1", title: "Weekly sync", start: secs("04:30:00"), end: secs("05:00:00"),
                                          hasAttendees: true, hasConferenceLink: true)], source: "test", now: at("04:00:00"))
        return b
    }

    @Test func aCallPastTheCalendarsEndKeepsTheMeetingAndEndsIt() throws {
        let env = try TestEnv(), b = try day(env)
        try run(b, "04:29:30", "05:07:00", step: 2, call: true, tick: true)
        var f = try flow(b, "05:07:00")
        #expect(f.meeting?.call == true && f.meeting?.ask == nil)
        try run(b, "05:07:02", "05:09:30", step: 2, tick: true)
        f = try flow(b, "05:09:30")
        #expect(f.meeting == nil)
        #expect(f.dayLine.first { $0.kind == .meeting }.map { abs($0.end - secs("05:07:00")) < 3 } == true)
    }

    @Test func aCallThatStopsEarlyIsAskedAbout() throws {
        let env = try TestEnv(), b = try day(env)
        try run(b, "04:30:00", "04:45:00", step: 2, call: true, tick: true)
        try run(b, "04:45:02", "04:46:30", step: 2, tick: true)
        #expect(try flow(b, "04:46:30").meeting?.ask == "ended")
        try b.meetingStill(at: at("04:46:30"))
        #expect(try flow(b, "04:46:40").meeting?.ask == nil)
        try env.store.run("DELETE FROM meta WHERE key LIKE 'meeting_still/%'")
        // Done ends it where the call stopped.
        try b.meetingDone(at: at("04:47:00"))
        let f = try flow(b, "04:47:10")
        #expect(f.meeting == nil && f.dayLine.first { $0.kind == .meeting }?.end == secs("04:45:00"))
    }

    @Test func aCallTakesOverARunningInterval() throws {
        let env = try TestEnv(), b = try day(env)
        try b.startInterval(mode: .timebox, minutes: 60, task: "Write", at: at("04:20:00"))
        try run(b, "04:30:00", "04:31:00", step: 1, call: true, tick: true)
        let f = try flow(b, "04:31:00")
        #expect(f.interval == nil && f.breakNow == nil && f.lastInterval?.endedBy == "meeting" && f.meeting?.call == true)
        #expect(f.lastInterval?.end == secs("04:30:00"))
        #expect(throws: (any Error).self) { try b.startInterval(mode: .sprint, minutes: 10, task: "Write", at: at("04:31:00")) }
    }

    @Test func stillInItRunsOnAndIsAskedAgain() throws {
        let env = try TestEnv(), b = try day(env)
        try run(b, "04:30:00", "05:01:00", step: 30, tick: true)
        #expect(try flow(b, "05:01:00").meeting?.ask == "over")
        try b.meetingStill(at: at("05:01:00"))
        #expect(try flow(b, "05:10:00").meeting.map { $0.ask == nil && $0.end == secs("05:16:00") } == true)
        #expect(try flow(b, "05:17:00").meeting?.ask == "over")
    }
}

struct Overlay {
    @Test func coordinationShowsTheSessionsTouchedAndKeepsTheirTime() throws {
        let env = try TestEnv(), b = try book(env)
        try run(b, "03:00:00", "03:30:00", step: 30)
        try prompt(env, b, "s1", title: "Desk", at: "03:00:10")
        try prompt(env, b, "s2", title: "Build", at: "03:02:00")
        try b.startInterval(mode: .sprint, minutes: 25, coordination: true, at: at("03:05:00"))
        try prompt(env, b, "s1", title: "Desk", at: "03:08:00")
        let f = try flow(b, "03:12:00")
        let iv = try #require(f.interval)
        #expect(iv.coordination == true && iv.line == nil && abs(iv.onTaskS - 420) < 1 && iv.elsewhereS == 0)
        #expect(iv.lanes.map(\.name) == ["Build", "Desk"] && iv.lanes.map { $0.totalS.rounded() } == [180, 240])
        #expect(f.tasks.allSatisfy { $0.unit == "session" } && f.stack?.open == 2)
        #expect(throws: (any Error).self) { try b.startInterval(mode: .sprint, minutes: 5, line: "L1", coordination: true, at: at("03:13:00")) }
    }

    @Test func aRenameShowsOnLinkedSessionsToo() throws {
        let env = try TestEnv(), b = try book(env)
        try run(b, "03:00:00", "03:30:00", step: 30)
        try prompt(env, b, "s1", title: "Desk", at: "03:00:10")
        try prompt(env, b, "s2", title: "Build", at: "03:02:00", mates: ["s1"])
        #expect(try flow(b, "03:03:00").tasks.map(\.name) == ["Desk"])
        let runner = DayRunner(collector: env.collector, book: b)
        try env.store.run("INSERT INTO registry(pid, session_id, bridge, seen_at) VALUES (1,'s1',0,'x')")
        runner.hostTitles = { ["s1": "Tide desk"] }
        try runner.followTitles(now: at("03:03:00"))
        let f = try flow(b, "03:04:00")
        #expect(f.tasks.map(\.name) == ["Tide desk"] && f.stack?.open == 1 && f.tasks[0].members.map(\.title) == ["Tide desk", "Build"])
    }

    @Test func theOfferStandsWithRestStronglyDue() throws {
        let env = try TestEnv(), b = try book(env)
        try run(b, "03:00:00", "05:10:00", step: 60)
        try prompt(env, b, "s1", title: "Desk", at: "05:10:00")
        let f = try flow(b, "05:10:10")
        #expect(f.rest.strong && f.moment == .nudge && f.offer?.name == "Desk")
    }
}
