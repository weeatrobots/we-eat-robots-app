import Foundation
import Testing
@testable import WERCore

// Sessions first (docs/plans/2026-11-20-sessions-first-proposal.md): the rules of a Day
// counted in sessions. Every book here opens its Days under the default unit.

private let bangkok = TimeZone(identifier: "Asia/Bangkok")!
/// UTC on 2026-10-03; Bangkok is seven hours ahead, so the Day releases at 23:00 UTC.
private func at(_ s: String, day: String = "2026-10-03") -> Date { Clock.parse("\(day)T\(s).000Z")! }
private func secs(_ s: String, day: String = "2026-10-03") -> Double { at(s, day: day).timeIntervalSince1970 }
private let early = Clock.parse("2026-10-01T00:00:00Z")!
private let claude = DesktopShown.bundleId
private let ghostty = "com.mitchellh.ghostty"

private func book(_ env: TestEnv) throws -> DayBook {
    let b = try DayBook(store: env.store, paths: env.paths, now: early)
    b.timeZone = { bangkok }
    return b
}

/// Input every 30 seconds from `a` to `e` (inclusive), as the sampler records it.
private func typing(_ b: DayBook, _ a: String, _ e: String, day: String = "2026-10-03") throws {
    var t = at(a, day: day)
    while t <= at(e, day: day) {
        try b.recordSample(now: t, idleAny: 0, idleKey: 0, locked: false, displayAsleep: false)
        t = t.addingTimeInterval(30)
    }
}

/// A session with a prompt the person typed into it, in front from that instant;
/// `mates` are the sessions it continues, forks from, or was started by.
private func prompt(_ env: TestEnv, _ b: DayBook, _ session: String, title: String, at t: String, day: String = "2026-10-03",
                    mates: [String] = [], front: Bool = true, tool: String? = nil) throws {
    let when = at(t, day: day)
    try env.store.run("""
        INSERT OR IGNORE INTO session(id, config_dir, cwd, entrypoint, title, title_source, first_seen, provenance, tool)
        VALUES (?,?,?,'cli',?,'hook',?,'hook',?)
        """, [.text(session), .text(env.personal.path), .text(env.repo.path), .text(title), .text(Clock.iso(when)), .text(tool)])
    try env.store.run("INSERT INTO prompt(uuid, session_id, ts, kind, provenance) VALUES (?,?,?,'human','hook')",
                      [.text(UUID().uuidString), .text(session), .text(Clock.iso(when))])
    try b.handlePrompts { $0 == session ? mates : [] }
    if front { try b.recordFocus(at: when, bundleId: claude, session: session, resolution: FocusResolution.latestPrompt) }
}

/// A process the registry saw for the session, in a host, ended at `gone` if given.
private func process(_ env: TestEnv, _ session: String, pid: Int, host: String, gone: String? = nil) throws {
    try env.store.run("INSERT OR REPLACE INTO registry(pid, session_id, bridge, seen_at, host_bundle, gone_at) VALUES (?,?,0,'x',?,?)",
                      [.int(pid), .text(session), .text(host), .text(gone.map { Clock.iso(at($0)) })])
}

private func active(_ b: DayBook, _ line: String, at t: String, day: String = "2026-10-03") throws -> Double {
    let d = try #require(try b.day(id: day))
    return (try b.ledger(d, now: at(t, day: day)).lines.first { $0.id == "\(day)/\(line)" }?.activeS ?? -1).rounded()
}

private func flow(_ b: DayBook, _ t: String, day: String = "2026-10-03") throws -> Flow {
    try #require(try b.strip(now: at(t, day: day)).flow)
}

private func step(_ t: String, _ open: Int, day: String = "2026-10-03") -> Flow.Stack.Step { .init(at: secs(t, day: day), open: open) }

struct SessionsUnit {
    /// A new Day opens under sessions; a Day stored before the field existed reads as tasks.
    @Test func aNewDayCountsInSessionsAndAStoredOneInTasks() throws {
        #expect(DayPolicy().unit == .sessions)
        let stored = try JSONDecoder().decode(DayPolicy.self, from: Data(#"{"attribution":"interval_first","actors":"front"}"#.utf8))
        #expect(stored.unit == .tasks)
        let again = try JSONDecoder().decode(DayPolicy.self, from: JSONEncoder().encode(DayPolicy()))
        #expect(again.unit == .sessions)

        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:02:00")
        try prompt(env, b, "s1", title: "Desk", at: "03:00:10")
        #expect(try b.day(id: "2026-10-03")?.policy.unit == .sessions)
        #expect(try flow(b, "03:01:00").unit == "sessions")
    }

    /// A session picked for an interval stays the session it is: no task is made of it.
    @Test func aSessionPickedForAnIntervalIsNotMadeATask() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:10:00")
        try prompt(env, b, "s1", title: "Desk", at: "03:00:10")
        try b.startInterval(mode: .sprint, minutes: 10, line: "L1", at: at("03:01:00"))
        #expect(try env.store.rows("SELECT kind FROM task").map { $0["kind"] as? String } == ["session"])
        let f = try flow(b, "03:05:00")
        #expect(f.tasks.map(\.unit) == ["session"] && f.tasks[0].kind == "session" && f.tasks[0].app == claude)
        #expect(f.interval?.name == "Desk" && f.interval?.app == claude && f.interval?.coordination == nil)
    }
}

struct SessionsCleanSheet {
    /// The list starts empty each Day; a session joins on the person's first prompt in
    /// it that Day, though it was open since the day before.
    @Test func theDaysListBuildsUpFromPrompts() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:10:00")
        try prompt(env, b, "s1", title: "Desk", at: "03:00:10")
        try prompt(env, b, "s2", title: "Tutorial", at: "03:05:00")
        try process(env, "s1", pid: 11, host: ghostty)                               // still open the next morning
        try process(env, "s2", pid: 12, host: ghostty)
        var f = try flow(b, "03:06:00")
        #expect(f.tasks.map(\.name) == ["Desk", "Tutorial"] && f.idle.isEmpty)
        #expect(f.tasks.map(\.joinedAt) == [secs("03:00:10"), secs("03:05:00")])

        try b.releaseDue(now: at("23:00:00"))
        try typing(b, "03:00:00", "03:10:00", day: "2026-10-04")
        f = try flow(b, "03:01:00", day: "2026-10-04")
        #expect(f.tasks.isEmpty && f.idle.isEmpty && f.stack?.open == 0 && f.stack?.started == 0)
        // Yesterday's stack: two started, none closed, both left open.
        #expect(f.yesterday?.stack?.started == 2 && f.yesterday?.stack?.open == 2 && f.yesterday?.stack?.closed == 0)
        // The session from the day before is one search away.
        #expect(f.earlier?.map(\.name).sorted() == ["Desk", "Tutorial"])

        try prompt(env, b, "s2", title: "Tutorial", at: "03:02:00", day: "2026-10-04")
        f = try flow(b, "03:03:00", day: "2026-10-04")
        #expect(f.tasks.map(\.name) == ["Tutorial"] && f.stack?.open == 1)
        #expect(f.earlier?.map(\.name) == ["Desk"])
    }

    /// A prompt a bot sends never joins a session.
    @Test func aBotsPromptJoinsNothing() throws {
        let env = try TestEnv()
        let b = try book(env)
        b.actorSince = early
        try typing(b, "03:00:00", "03:05:00")
        try env.store.run("""
            INSERT INTO session(id, config_dir, cwd, entrypoint, title, title_source, first_seen, provenance)
            VALUES ('bot', ?, ?, 'cli', 'Nightly', 'hook', ?, 'hook')
            """, [.text(env.personal.path), .text(env.repo.path), .text(Clock.iso(at("03:00:00")))])
        try env.store.run("INSERT INTO prompt(uuid, session_id, ts, kind, provenance, actor) VALUES ('p', 'bot', ?, 'human', 'hook', 'bot')",
                          [.text(Clock.iso(at("03:01:00")))])
        try b.handlePrompts { _ in [] }
        #expect(try flow(b, "03:02:00").tasks.isEmpty)
    }
}

struct SessionsStack {
    /// The stack steps up when a session joins and down when it closes; a later prompt
    /// in a closed session opens it again.
    @Test func joiningClosingAndOpeningAgain() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:40:00")
        try prompt(env, b, "s1", title: "Desk", at: "03:00:10")
        try prompt(env, b, "s2", title: "Tutorial", at: "03:05:00")
        try prompt(env, b, "s3", title: "Inbox", at: "03:10:00")
        try b.close(line: "L2", at: at("03:15:00"))
        var f = try flow(b, "03:20:00")
        #expect(f.stack?.steps == [step("03:00:10", 1), step("03:05:00", 2), step("03:10:00", 3), step("03:15:00", 2)])
        #expect(f.stack?.open == 2 && f.stack?.peak == 3 && f.stack?.peakAt == secs("03:10:00"))
        #expect(f.stack?.started == 3 && f.stack?.closed == 1)
        #expect(f.tasks.map(\.closedAt) == [nil, secs("03:15:00"), nil])
        #expect(f.tasks[1].openSpans == [Span(secs("03:05:00"), secs("03:15:00"))])

        try prompt(env, b, "s2", title: "Tutorial", at: "03:25:00")
        f = try flow(b, "03:30:00")
        #expect(f.stack?.steps.last == step("03:25:00", 3) && f.stack?.open == 3 && f.stack?.closed == 0)
        #expect(f.tasks[1].closedAt == nil)
        #expect(f.tasks[1].openSpans == [Span(secs("03:05:00"), secs("03:15:00")), Span(secs("03:25:00"), secs("03:30:00"))])
        // The close stays in the record: the stack was lower in between.
        #expect(env.count("SELECT count(*) FROM session_close") == 1)
    }

    /// Nothing closes by time: a session untouched for hours stays on the stack.
    @Test func nothingClosesByTime() throws {
        let env = try TestEnv()
        let b = try book(env)
        let runner = DayRunner(collector: env.collector, book: b)
        try typing(b, "03:00:00", "03:01:00")
        try prompt(env, b, "s1", title: "Desk", at: "03:00:10")
        try process(env, "s1", pid: 11, host: ghostty)
        try runner.detectCloses(now: at("12:00:00"))
        #expect(try flow(b, "12:00:00").stack?.open == 1 && env.count("SELECT count(*) FROM session_close") == 0)
    }

    /// In a terminal or Rex the end of the session's process closes it, dated at that end.
    @Test func aTerminalSessionClosesWhenItsProcessEnds() throws {
        let env = try TestEnv()
        let b = try book(env)
        let runner = DayRunner(collector: env.collector, book: b)
        try typing(b, "03:00:00", "03:30:00")
        try prompt(env, b, "s1", title: "Desk", at: "03:00:10")
        try process(env, "s1", pid: 11, host: ghostty, gone: "03:12:00")
        try runner.detectCloses(now: at("03:20:00"))
        var f = try flow(b, "03:21:00")
        #expect(f.tasks[0].closedAt == secs("03:12:00") && f.stack?.open == 0)
        #expect(try env.store.rows("SELECT how FROM session_close").map { $0["how"] as? String } == ["ended"])
        // One process still alive keeps it open.
        try prompt(env, b, "s1", title: "Desk", at: "03:22:00")
        try process(env, "s1", pid: 12, host: ghostty)
        runner.lastCloseCheck = nil
        try runner.detectCloses(now: at("03:25:00"))
        f = try flow(b, "03:26:00")
        #expect(f.tasks[0].closedAt == nil && f.stack?.open == 1)
    }

    /// A desktop session closes when it is archived, never when its process ends: the
    /// app restarting ends every process at once.
    @Test func aDesktopSessionClosesOnTheArchiveMarkOnly() throws {
        let env = try TestEnv()
        let b = try book(env)
        let runner = DayRunner(collector: env.collector, book: b)
        try typing(b, "03:00:00", "03:30:00")
        try prompt(env, b, "s1", title: "Desk", at: "03:00:10")
        try prompt(env, b, "s2", title: "Tutorial", at: "03:01:00")
        try process(env, "s1", pid: 11, host: claude, gone: "03:05:00")
        try process(env, "s2", pid: 12, host: claude, gone: "03:05:00")
        var chats: [String: (archived: Bool, written: Double)] = ["s1": (false, secs("03:05:00")), "s2": (false, secs("03:05:00"))]
        runner.hostCloses = { DayBook.HostCloses(desktop: chats) }
        try runner.detectCloses(now: at("03:06:00"))
        #expect(try flow(b, "03:06:00").stack?.open == 2)

        chats["s2"] = (true, secs("03:10:00"))
        runner.lastCloseCheck = nil
        try runner.detectCloses(now: at("03:11:00"))
        let f = try flow(b, "03:12:00")
        #expect(f.tasks.map(\.closedAt) == [nil, secs("03:10:00")] && f.stack?.open == 1)
        #expect(try env.store.rows("SELECT how FROM session_close").map { $0["how"] as? String } == ["archived"])
        // A desktop chat whose file is unknown gets no verdict from its process either.
        runner.hostCloses = { DayBook.HostCloses() }
        runner.lastCloseCheck = nil
        try runner.detectCloses(now: at("03:13:00"))
        #expect(try flow(b, "03:13:00").tasks[0].closedAt == nil)
    }

    /// A Codex thread closes at its archive time, never before the last prompt in it.
    @Test func aCodexThreadClosesWhenArchived() throws {
        let env = try TestEnv()
        let b = try book(env)
        let runner = DayRunner(collector: env.collector, book: b)
        try typing(b, "03:00:00", "03:30:00")
        try prompt(env, b, "c1", title: "Matrix", at: "03:00:10", tool: CodexSource.tool)
        try prompt(env, b, "c1", title: "Matrix", at: "03:08:00", tool: CodexSource.tool)
        runner.hostCloses = { DayBook.HostCloses(codex: ["c1": secs("03:04:00")]) }     // archived before the last prompt
        try runner.detectCloses(now: at("03:09:00"))
        #expect(try flow(b, "03:09:30").tasks[0].closedAt == secs("03:08:00"))
    }

    /// The checks run every few seconds, not at every tick.
    @Test func theHostsAreReadEveryFewSeconds() throws {
        let env = try TestEnv()
        let b = try book(env)
        let runner = DayRunner(collector: env.collector, book: b)
        try typing(b, "03:00:00", "03:01:00")
        try prompt(env, b, "s1", title: "Desk", at: "03:00:10")
        var reads = 0
        runner.hostCloses = { reads += 1; return DayBook.HostCloses() }
        for s in 0..<11 { try runner.detectCloses(now: at("03:02:00").addingTimeInterval(Double(s))) }
        #expect(reads == 3)
    }
}

struct SessionsDone {
    /// Done ends the interval and closes its session; End leaves it open.
    @Test func doneClosesTheIntervalsSessionAndEndLeavesItOpen() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:40:00")
        try prompt(env, b, "s1", title: "Desk", at: "03:00:10")
        try b.startInterval(mode: .sprint, minutes: 10, line: "L1", at: at("03:01:00"))
        try b.finishInterval(done: false, at: at("03:05:00"))
        var f = try flow(b, "03:06:00")
        #expect(f.lastInterval?.endedBy == "end" && f.lastInterval?.closedAt == nil && f.stack?.open == 1)
        #expect(f.prep.line == "L1")

        try b.startInterval(mode: .sprint, minutes: 10, line: "L1", at: at("03:07:00"))
        // Close is refused while its interval runs.
        #expect(throws: DayBook.BookError.self) { try b.close(line: "L1", at: at("03:08:00")) }
        try b.finishInterval(done: true, at: at("03:10:00"))
        f = try flow(b, "03:11:00")
        #expect(f.lastInterval?.endedBy == "task_done" && f.lastInterval?.closedAt == secs("03:10:00"))
        #expect(f.stack?.open == 0 && f.stack?.closed == 1 && f.tasks[0].closedAt == secs("03:10:00"))
        #expect(try env.store.rows("SELECT how FROM session_close").map { $0["how"] as? String } == ["done"])
        // The line is not marked done, so the row stays one row; a closed one takes no next interval.
        #expect(f.tasks[0].done == false && f.prep.line == nil)
    }
}

struct SessionGroups {
    /// A session dropped on another makes a group under the name of the one it was
    /// dropped on; time moves and the Day's sum stays; Undo takes it back.
    @Test func droppingASessionOnAnotherMakesAGroup() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:30:00")
        try prompt(env, b, "s1", title: "Acme tide tables", at: "03:00:00")              // L1, ten minutes in front
        try prompt(env, b, "c1", title: "Tide tables", at: "03:10:00", tool: CodexSource.tool)   // L2, ten more
        #expect(try active(b, "L1", at: "03:20:00") == 600 && active(b, "L2", at: "03:20:00") == 600)

        try b.assign(session: "c1", to: "L1", at: at("03:20:00"))
        #expect(try active(b, "L1", at: "03:20:00") == 1200 && active(b, "L2", at: "03:20:00") == 0)
        var f = try flow(b, "03:20:00")
        #expect(f.tasks.map(\.id) == ["L1"] && f.tasks[0].unit == "group" && f.tasks[0].name == "Acme tide tables")
        #expect(f.tasks[0].members.map(\.session) == ["s1", "c1"] && f.tasks[0].sessions == 2)
        #expect(f.stack?.open == 1 && f.stack?.started == 1)                         // a group counts once
        #expect(f.assigned?.session == "c1" && f.assigned?.task == "Acme tide tables")
        // In the store a group is an ordinary named task with its sessions: nothing a build before sessions first cannot read.
        #expect(try env.store.rows("SELECT kind, name FROM task WHERE id = (SELECT task_id FROM task_source WHERE key = 'c1')")
            .map { "\($0["kind"] ?? "")/\($0["name"] ?? "")" } == ["named/Acme tide tables"])
        #expect(try env.store.rows("SELECT origin FROM task_source WHERE key = 'c1'").map { $0["origin"] as? String } == ["assigned"])

        try b.undoAssignment(at: at("03:21:00"))
        f = try flow(b, "03:21:00")
        #expect(f.tasks.map(\.unit) == ["session", "session"] && f.stack?.open == 2)
        #expect(try active(b, "L1", at: "03:21:00") + active(b, "L2", at: "03:21:00") == 1260)
    }

    /// A session dragged out of a group is a session again; a group stays one group on a later Day.
    @Test func ungroupingAndTheGroupOnALaterDay() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:30:00")
        try prompt(env, b, "s1", title: "Desk", at: "03:00:00")
        try prompt(env, b, "s2", title: "Build", at: "03:05:00")
        try prompt(env, b, "s3", title: "Check", at: "03:10:00")
        try b.assign(session: "s2", to: "L1", at: at("03:12:00"))
        try b.assign(session: "s3", to: "L1", at: at("03:12:00"))
        try b.rename("L1", to: "Tide desk", at: at("03:13:00"))
        try b.unassign(session: "s3", at: at("03:14:00"))
        var f = try flow(b, "03:15:00")
        #expect(f.tasks.map(\.name) == ["Desk", "Check"] && f.tasks.map(\.unit) == ["group", "session"])
        #expect(f.stack?.open == 2)
        // Closing one of a group's two sessions leaves the group open; closing both closes it.
        try b.close(session: "s1", at: at("03:16:00"))
        #expect(try flow(b, "03:17:00").tasks[0].closedAt == nil)
        try b.close(session: "s2", at: at("03:18:00"))
        f = try flow(b, "03:19:00")
        #expect(f.tasks[0].closedAt == secs("03:18:00") && f.stack?.open == 1)
        #expect(f.tasks[0].members.map(\.closedAt) == [secs("03:16:00"), secs("03:18:00")])

        // The next Day: one member's prompt puts the linked sessions on the list, under a session's own name.
        try b.releaseDue(now: at("23:00:00"))
        try typing(b, "03:00:00", "03:10:00", day: "2026-10-04")
        try prompt(env, b, "s2", title: "Build", at: "03:01:00", day: "2026-10-04")
        f = try flow(b, "03:02:00", day: "2026-10-04")
        #expect(f.tasks.map(\.name) == ["Desk"] && f.tasks[0].unit == "group" && f.stack?.open == 1)
        // The member with no prompt today is in the group and not on today's list.
        #expect(Dictionary(uniqueKeysWithValues: f.tasks[0].members.map { ($0.session, $0.joinedAt) })
            == ["s1": nil, "s2": secs("03:01:00", day: "2026-10-04")])
    }

    /// A session started by another joins its parent's group on its first prompt, and
    /// moving between the two inside an interval is no switch.
    @Test func aChildSessionJoinsItsParentsGroupAndKeepsTheLineWhole() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:30:00")
        try prompt(env, b, "parent", title: "Tutorial outline", at: "03:00:00")
        try prompt(env, b, "other", title: "Inbox", at: "03:01:00")
        try b.recordFocus(at: at("03:02:00"), bundleId: claude, session: "parent", resolution: FocusResolution.latestPrompt)
        try b.startInterval(mode: .timebox, minutes: 25, line: "L1", at: at("03:02:00"))
        try prompt(env, b, "child", title: "Tutorial sources", at: "03:06:00", mates: ["parent"])   // four minutes in the parent, then the child
        try prompt(env, b, "other", title: "Inbox", at: "03:10:00")                                 // four in the child, then two elsewhere
        try prompt(env, b, "parent", title: "Tutorial outline", at: "03:12:00")
        let f = try flow(b, "03:16:00")
        #expect(f.tasks.map(\.name) == ["Tutorial outline", "Inbox"] && f.tasks[0].unit == "group")
        #expect(try env.store.rows("SELECT origin FROM task_source WHERE key = 'child'").map { $0["origin"] as? String } == ["fork"])
        let iv = try #require(f.interval)
        #expect(iv.lanes.map(\.name) == ["Inbox"] && abs(iv.elsewhereS - 120) < 1 && abs(iv.onTaskS - 720) < 1)
        #expect(iv.switches == 2)                                                    // to Inbox and back; parent to child is none
        #expect(iv.members?.map(\.session) == ["parent", "child"])
        #expect(abs((iv.members?[0].totalS ?? 0) - 480) < 1 && abs((iv.members?[1].totalS ?? 0) - 240) < 1)
        #expect(f.stack?.open == 2)
    }

    /// Done closes the session the interval stands under, the one worked in last, also when
    /// its line was linked away while the interval ran; the linked one stays open in WIP.
    @Test func doneClosesOnlyTheSessionShown() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:40:00")
        try prompt(env, b, "s1", title: "Desk", at: "03:00:00")
        try prompt(env, b, "s2", title: "Build", at: "03:01:00")
        try b.startInterval(mode: .sprint, minutes: 25, line: "L2", at: at("03:02:00"))
        try b.assign(session: "s2", to: "L1", at: at("03:03:00"))
        try prompt(env, b, "s1", title: "Desk", at: "03:04:00")
        try prompt(env, b, "s2", title: "Build", at: "03:08:00")
        #expect(try flow(b, "03:10:00").interval?.name == "Build" && flow(b, "03:10:00").interval?.session == "s2")
        try b.finishInterval(done: true, at: at("03:12:00"))
        var f = try flow(b, "03:13:00")
        #expect(f.lastInterval?.session == "s2" && f.lastInterval?.closedAt == nil && f.stack?.open == 1)
        #expect(Dictionary(uniqueKeysWithValues: f.tasks[0].members.map { ($0.session, $0.closedAt) }) == ["s1": nil, "s2": secs("03:12:00")])
        try b.close(session: "s1", at: at("03:14:00"))
        f = try flow(b, "03:15:00")
        #expect(f.lastInterval?.closedAt == secs("03:14:00") && f.stack?.open == 0)
        // A prompt opens the one it is in, and only that one.
        try prompt(env, b, "s2", title: "Build", at: "03:20:00")
        f = try flow(b, "03:21:00")
        #expect(f.stack?.open == 1 && f.tasks[0].members.filter { $0.closedAt == nil }.map(\.session) == ["s2"])
    }

    /// A session grouped from a lane takes its forks with it: the fork's time counts on
    /// the group, and no lane stays open under the session's name (backlog 153).
    @Test func aGroupedSessionTakesItsForksAlong() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:30:00")
        try prompt(env, b, "prep", title: "Conference prep", at: "03:00:00")
        try prompt(env, b, "chart", title: "Demo video", at: "03:01:00")
        try prompt(env, b, "chart-fork", title: "Demo video", at: "03:02:00", mates: ["chart"])
        #expect(try b.taskOfSession("chart-fork")?.origin == "fork")
        try b.recordFocus(at: at("03:03:00"), bundleId: claude, session: "prep", resolution: FocusResolution.latestPrompt)
        try b.startInterval(mode: .timebox, minutes: 25, line: "L1", at: at("03:03:00"))
        try b.recordFocus(at: at("03:05:00"), bundleId: claude, session: "chart-fork", resolution: FocusResolution.desktopShown)
        try b.recordFocus(at: at("03:09:00"), bundleId: claude, session: "prep", resolution: FocusResolution.desktopShown)
        let chartLine = try #require(try flow(b, "03:09:30").interval?.lanes.first?.line)
        try b.assign(session: chartLine, to: "L1", at: at("03:10:00"))
        let f = try flow(b, "03:12:00")
        #expect(try b.taskOfSession("chart-fork")?.task == b.taskOfSession("chart")?.task)
        #expect(f.interval?.lanes.isEmpty == true)
        try b.undoAssignment(at: at("03:13:00"))
        #expect(try b.taskOfSession("chart-fork")?.task == b.taskOfSession("chart")?.task)
        #expect(try b.taskOfSession("chart-fork")?.task != b.taskOfSession("prep")?.task)
    }
}

/// A new desktop chat opened at 03:26:53 (its process start, as `ps` gives it in
/// Bangkok) and first prompted at 03:30:45, while the desktop app still named the chat
/// shown before it.
private func newDesktopChat(_ env: TestEnv, _ b: DayBook, _ session: String, title: String, first: String = "03:30:45",
                            front: Bool = true) throws {
    try env.store.run("""
        INSERT OR IGNORE INTO session(id, config_dir, cwd, entrypoint, title, title_source, first_seen, provenance)
        VALUES (?,?,?,'claude-desktop',?,'hook',?,'hook')
        """, [.text(session), .text(env.personal.path), .text(env.repo.path), .text(title), .text(Clock.iso(at("03:26:54")))])
    try env.store.run("""
        INSERT INTO event(id, ts, kind, session_id, process_start, provenance, received_at)
        VALUES (?, ?, 'SessionStart', ?, 'Sat Oct  3 10:26:53 2026', 'hook', 'x')
        """, [.text(UUID().uuidString), .text(Clock.iso(at("03:26:54"))), .text(session)])
    try process(env, session, pid: 40, host: claude)
    try prompt(env, b, session, title: title, at: first, front: false)
    if front { try b.recordFocus(at: at(first), bundleId: claude, session: session, resolution: FocusResolution.desktopShown) }
}

struct BriefingANewChat {
    /// The minutes from opening a new desktop chat to its first prompt count on it
    /// (backlog 132), not on the chat the desktop app still named.
    @Test func theBriefingCountsOnTheNewChat() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:40:00")
        try prompt(env, b, "chart", title: "2026 tide accuracy analysis", at: "03:20:00", front: false)   // L1
        try b.recordFocus(at: at("03:20:00"), bundleId: claude, session: "chart", resolution: FocusResolution.desktopShown)
        try newDesktopChat(env, b, "new", title: "Release checklist and task planning")                // L2
        #expect(try active(b, "L1", at: "03:35:00") == 413)                          // 03:20:00 to 03:26:53
        #expect(try active(b, "L2", at: "03:35:00") == 487)                          // 03:26:53 to 03:35:00
    }

    /// Reading the briefings leaves the table of each chat's app standing for the next
    /// read in the same half minute, however old the prompts are (backlog 187).
    @Test func theBriefingsKeepTheTableOfApps() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:40:00")
        try newDesktopChat(env, b, "new", title: "Planning")
        #expect(try b.chatApp("new", at: at("03:35:00").timeIntervalSince1970) == claude)
        b.chatApps?.apps["mark"] = "kept"
        let day = try #require(try b.currentDay())
        #expect(try b.briefings(day, prompts: [.init(at: at("03:30:45").timeIntervalSince1970, session: "new")], now: at("03:35:00")).count == 1)
        _ = try b.ledger(day, now: at("03:35:00"))
        #expect(b.chatApps?.apps["mark"] == "kept")
    }

    /// Another app in front stays its own; a click into another chat ends the briefing.
    @Test func anotherAppAndAClickElsewhereAreNotTheBriefing() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:40:00")
        try prompt(env, b, "other", title: "Inbox", at: "03:10:00", front: false)    // L1
        try prompt(env, b, "chart", title: "Accuracy", at: "03:20:00", front: false)        // L2
        try b.recordFocus(at: at("03:20:00"), bundleId: claude, session: "chart", resolution: FocusResolution.desktopShown)
        try b.recordFocus(at: at("03:27:30"), bundleId: "com.apple.finder", session: nil, resolution: FocusResolution.nonSessionApp)
        try b.recordFocus(at: at("03:28:30"), bundleId: claude, session: "chart", resolution: FocusResolution.desktopShown)
        try b.recordFocus(at: at("03:29:00"), bundleId: claude, session: "other", resolution: FocusResolution.desktopShown)
        try newDesktopChat(env, b, "new", title: "Planning")                         // L3
        #expect(try active(b, "L3", at: "03:35:00") == 37 + 30 + 255)                // to Finder, back to the click, from the prompt
        #expect(try active(b, "L1", at: "03:35:00") == 105)                          // the chat clicked, 03:29:00 to 03:30:45
        #expect(try active(b, "L2", at: "03:35:00") == 413)
    }

    /// The briefing goes to the group the new chat belongs to by then; a terminal chat
    /// and a chat prompted before are left as they were.
    @Test func itGoesToTheGroupAndOnlyToANewDesktopChat() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:40:00")
        try prompt(env, b, "chart", title: "Accuracy", at: "03:20:00", front: false)        // L1
        try b.recordFocus(at: at("03:20:00"), bundleId: claude, session: "chart", resolution: FocusResolution.desktopShown)
        let ritual = try b.addTask(name: "Daily ritual", at: at("03:21:00"))
        try newDesktopChat(env, b, "new", title: "Planning")
        try b.assign(session: "new", to: ritual, at: at("03:31:00"))
        #expect(try active(b, ritual.split(separator: "/").last.map(String.init) ?? "", at: "03:35:00") == 487)

        // The same, with the chat in a terminal: dated from its prompt.
        let env2 = try TestEnv()
        let b2 = try book(env2)
        try typing(b2, "03:00:00", "03:40:00")
        try prompt(env2, b2, "chart", title: "Accuracy", at: "03:20:00", front: false)
        try b2.recordFocus(at: at("03:20:00"), bundleId: claude, session: "chart", resolution: FocusResolution.desktopShown)
        try env2.store.run("""
            INSERT INTO event(id, ts, kind, session_id, process_start, provenance, received_at)
            VALUES ('e1', ?, 'SessionStart', 'term', 'Sat Oct  3 10:26:53 2026', 'hook', 'x')
            """, [.text(Clock.iso(at("03:26:54")))])
        try process(env2, "term", pid: 41, host: ghostty)
        try prompt(env2, b2, "term", title: "Terminal chat", at: "03:30:45", front: false)
        try b2.recordFocus(at: at("03:30:45"), bundleId: ghostty, session: "term", resolution: FocusResolution.ttyInput)
        let termS = try active(b2, "L2", at: "03:35:00")
        #expect(termS == 255)
    }

    /// Start on the offer for a new chat begins the interval when the chat opened, never
    /// before the last interval ended.
    @Test func startOnTheOfferBeginsWhenTheChatOpened() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:40:00")
        try prompt(env, b, "chart", title: "Accuracy", at: "03:20:00", front: false)
        try b.recordFocus(at: at("03:20:00"), bundleId: claude, session: "chart", resolution: FocusResolution.desktopShown)
        try newDesktopChat(env, b, "new", title: "Planning")
        let o = try #require(try flow(b, "03:30:50").offer)
        #expect(o.session == "new" && o.at == secs("03:30:45") && o.from == secs("03:26:53"))
        try b.startInterval(mode: o.mode, minutes: 25, line: o.line, session: o.line == nil ? o.session : nil,
                            at: at("03:31:00"), from: o.from.map { Date(timeIntervalSince1970: $0) })
        let iv = try #require(try flow(b, "03:35:00").interval)
        #expect(iv.start == secs("03:26:53") && abs(iv.onTaskS - 487) < 1 && iv.lanes.isEmpty)

        // An interval that ended at 03:28 bounds it.
        let env2 = try TestEnv()
        let b2 = try book(env2)
        try typing(b2, "03:00:00", "03:40:00")
        try prompt(env2, b2, "chart", title: "Accuracy", at: "03:20:00", front: false)
        try b2.recordFocus(at: at("03:20:00"), bundleId: claude, session: "chart", resolution: FocusResolution.desktopShown)
        try b2.startInterval(mode: .sprint, minutes: 5, line: "L1", at: at("03:22:00"))
        try b2.finishInterval(done: false, at: at("03:28:00"))
        try newDesktopChat(env2, b2, "new", title: "Planning")
        let o2 = try #require(try flow(b2, "03:30:50").offer)
        #expect(o2.from == secs("03:28:00"))
        try b2.startInterval(mode: .sprint, minutes: 25, line: o2.line, session: o2.line == nil ? o2.session : nil,
                             at: at("03:31:00"), from: Date(timeIntervalSince1970: secs("03:00:00")))
        #expect(try flow(b2, "03:32:00").interval?.start == secs("03:28:00"))
    }
}

struct GroupedStarts {
    /// An interval picked on a chat that sits in a group runs on that group (backlog 134);
    /// the chat's own line, emptied by the grouping, leaves the pickers and takes no interval.
    @Test func anIntervalOnAGroupedChatRunsOnItsGroup() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "04:00:00")
        try prompt(env, b, "s1", title: "Station validation", at: "03:00:00")       // L1
        try prompt(env, b, "s2", title: "Release coordination", at: "03:05:00")       // L2
        // An interval on L2 while another app is in front: that time stays on L2.
        try b.startInterval(mode: .sprint, minutes: 5, line: "L2", at: at("03:10:00"))
        try b.recordFocus(at: at("03:10:00"), bundleId: "com.apple.finder", session: nil, resolution: FocusResolution.nonSessionApp)
        try b.finishInterval(done: false, at: at("03:13:00"))
        try b.assign(session: "s2", to: "L1", at: at("03:14:00"))                    // the coordination chat joins the group
        #expect(try active(b, "L2", at: "03:14:00") == 180)

        var f = try flow(b, "03:15:00")
        let emptied = try #require(f.tasks.first { $0.id == "L2" })
        #expect(emptied.unit == "other" && emptied.joinedAt == nil)
        #expect(f.tasks.first { $0.id == "L1" }?.unit == "group" && f.stack?.open == 1)

        // Picked on the emptied line, by an old key or an old payload: it runs on the group.
        try b.startInterval(mode: .sprint, minutes: 10, line: "L2", at: at("03:16:00"))
        try b.recordFocus(at: at("03:16:00"), bundleId: claude, session: "s2", resolution: FocusResolution.desktopShown)
        f = try flow(b, "03:20:00")
        let iv = try #require(f.interval)
        #expect(iv.line == "L1" && iv.name == "Release coordination" && iv.lanes.isEmpty && abs(iv.onTaskS - 240) < 1)
        #expect(try active(b, "L2", at: "03:20:00") == 180)
        try b.finishInterval(done: false, at: at("03:20:00"))
        #expect(try flow(b, "03:21:00").prep.line != "L2")
    }

    /// The offer on a grouped chat keeps the chat's name, and its Start runs on the group.
    @Test func theOfferOnAGroupedChatIsTheGroups() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "04:00:00")
        try prompt(env, b, "s1", title: "Chart color decisions review", at: "03:00:00")   // L1
        try prompt(env, b, "s2", title: "November monthly tide tables", at: "03:05:00") // L2
        try b.assign(session: "s2", to: "L1", at: at("03:06:00"))
        try b.recordFocus(at: at("03:10:00"), bundleId: claude, session: "s1", resolution: FocusResolution.desktopShown)
        try b.recordFocus(at: at("03:12:00"), bundleId: claude, session: "s2", resolution: FocusResolution.desktopShown)
        let o = try #require(try flow(b, "03:12:05").offer)
        #expect(o.session == "s2" && o.line == nil && o.name == "November monthly tide tables")
        try b.startInterval(mode: .sprint, minutes: 10, session: o.session, at: at("03:12:10"))
        #expect(try flow(b, "03:13:00").interval?.line == "L1")
    }
}

/// The name of an interval started on a session of a group before any prompt in it that
/// Day (issue 185). The ids sort against the order the sessions were worked in, so a
/// name taken from the ids shows.
struct NamesOfGroupedStarts {
    private let next = "2026-10-04"

    /// Yesterday's group of three under a typed name, which none of them made: "z" worked
    /// in last, "a" archived, "m" between them.
    private func grouped(_ env: TestEnv) throws -> DayBook {
        let b = try book(env)
        try typing(b, "03:00:00", "03:30:00")
        try prompt(env, b, "a", title: "Printer settings", at: "03:00:00")          // L1
        try prompt(env, b, "m", title: "Tide sources", at: "03:05:00")              // L2
        try prompt(env, b, "z", title: "Tide research", at: "03:10:00")             // L3
        let line = try b.addTask(name: "Tide week", at: at("03:11:00"))
        for (i, s) in ["a", "m", "z"].enumerated() { try b.assign(session: s, to: line, at: at("03:12:0\(i)")) }
        let d = try #require(try b.day(id: "2026-10-03"))
        try b.recordClose(session: "a", day: d.id, at: secs("03:20:00"), how: .archived)
        try b.releaseDue(now: at("23:00:00"))
        try typing(b, "03:00:00", "04:00:00", day: next)
        return b
    }

    private func front(_ b: DayBook, _ session: String?, at t: String) throws {
        try b.recordFocus(at: at(t, day: next), bundleId: session == nil ? "com.apple.finder" : claude, session: session,
                          resolution: session == nil ? FocusResolution.nonSessionApp : FocusResolution.desktopShown)
    }

    /// Started from the offer and only read: the interval stands under the session picked.
    @Test func theIntervalKeepsTheNameItWasStartedOn() throws {
        let env = try TestEnv()
        let b = try grouped(env)
        for picked in [("z", "Tide research"), ("m", "Tide sources")] {
            let start = picked.0 == "z" ? "03:01:00" : "03:11:00"
            try front(b, picked.0, at: start)
            try b.startInterval(mode: .timebox, minutes: 25, session: picked.0, at: at(start, day: next))
            let f = try flow(b, picked.0 == "z" ? "03:05:00" : "03:15:00", day: next)
            let iv = try #require(f.interval)
            #expect(iv.name == picked.1 && iv.session == picked.0)
            #expect(iv.lanes.isEmpty && abs(iv.onTaskS - 240) < 1)
            // On the list from its start, as a session of its own is.
            #expect(f.stack?.open == 1 && f.tasks.count == 1 && f.tasks[0].joinedAt == secs("03:01:00", day: next))
            #expect(f.tasks[0].name == "Tide research")
            try b.finishInterval(done: false, at: at(picked.0 == "z" ? "03:06:00" : "03:16:00", day: next))
            try b.endRest(wayOut: true, at: at(picked.0 == "z" ? "03:07:00" : "03:17:00", day: next))
        }
    }

    /// Another app in front from the first second on: the pick is all there is to go by.
    @Test func anotherAppInFrontKeepsTheName() throws {
        let env = try TestEnv()
        let b = try grouped(env)
        try front(b, nil, at: "03:01:00")
        try b.startInterval(mode: .sprint, minutes: 25, session: "m", at: at("03:01:00", day: next))
        let iv = try #require(try flow(b, "03:05:00", day: next).interval)
        #expect(iv.name == "Tide sources" && iv.session == "m" && iv.members?.map(\.session) == ["m"])
    }

    /// Work in another session of the group moves the name there, as before.
    @Test func workInAnotherSessionOfTheGroupMovesTheName() throws {
        let env = try TestEnv()
        let b = try grouped(env)
        try front(b, "m", at: "03:01:00")
        try b.startInterval(mode: .sprint, minutes: 25, session: "m", at: at("03:01:00", day: next))
        try prompt(env, b, "z", title: "Tide research", at: "03:06:00", day: next)
        #expect(try flow(b, "03:05:00", day: next).interval?.name == "Tide sources")
        #expect(try flow(b, "03:08:00", day: next).interval?.name == "Tide research")
    }

    /// A session of the group worked in earlier today does not take the name from the pick.
    @Test func aPickOutranksASessionWorkedInEarlierToday() throws {
        let env = try TestEnv()
        let b = try grouped(env)
        try prompt(env, b, "z", title: "Tide research", at: "03:01:00", day: next)
        try front(b, nil, at: "03:05:00")
        try b.startInterval(mode: .sprint, minutes: 25, session: "m", at: at("03:05:00", day: next))
        #expect(try flow(b, "03:08:00", day: next).interval?.name == "Tide sources")
    }

    /// Started on the group itself: the session worked in last, never an archived one.
    @Test func aGroupWithNoPickGoesByTheSessionWorkedInLast() throws {
        let env = try TestEnv()
        let b = try grouped(env)
        try front(b, nil, at: "03:01:00")
        try b.startInterval(mode: .sprint, minutes: 25, task: "Tide week", at: at("03:01:00", day: next))
        #expect(try flow(b, "03:02:00", day: next).interval?.name == "Tide research")
        // Archived after its last prompt, "z" gives way to the next one.
        try b.recordClose(session: "z", day: next, at: secs("03:03:00", day: next), how: .archived)
        #expect(try flow(b, "03:04:00", day: next).interval?.name == "Tide sources")
    }

    /// Done closes the session picked, and the rest of the group is left alone.
    @Test func doneClosesTheSessionPicked() throws {
        let env = try TestEnv()
        let b = try grouped(env)
        try front(b, "m", at: "03:01:00")
        try b.startInterval(mode: .sprint, minutes: 25, session: "m", at: at("03:01:00", day: next))
        try b.finishInterval(done: true, at: at("03:05:00", day: next))
        let closed = try env.store.rows("SELECT session_id FROM session_close WHERE day_id = ?", [.text(next)])
        #expect(closed.compactMap { $0["session_id"] as? String } == ["m"])
        #expect(try flow(b, "03:06:00", day: next).stack?.open == 0)
    }

    /// A prompt from before the start that arrives after it still joins its group: the
    /// pick is no decision about where the session belongs.
    @Test func aLatePromptStillJoinsAfterAPick() throws {
        let env = try TestEnv()
        let b = try grouped(env)
        try b.startInterval(mode: .sprint, minutes: 25, session: "m", at: at("03:05:00", day: next))
        try prompt(env, b, "m", title: "Tide sources", at: "03:04:00", day: next, front: false)
        #expect(try b.pendingPrompts(day: next).isEmpty)
        #expect(try b.actions(day: next).contains { $0.kind == .attach && $0.session == "m" })
    }

    /// An interval that runs across the release keeps its session's name on the next Day.
    @Test func anIntervalCarriedOverKeepsItsSession() throws {
        let env = try TestEnv()
        let b = try grouped(env)
        try typing(b, "22:50:00", "23:10:00", day: next)
        try front(b, "m", at: "22:50:00")
        _ = try b.setStop(mode: .noStop, finish: nil, at: at("22:45:00", day: next))
        try b.startInterval(mode: .sprint, minutes: 60, session: "m", at: at("22:50:00", day: next))
        try b.releaseDue(now: at("23:00:01", day: next))
        try front(b, nil, at: "23:00:02")
        let iv = try #require(try flow(b, "23:05:00", day: next).interval)
        #expect(iv.start == secs("23:00:00", day: next) && iv.name == "Tide sources" && iv.session == "m")
    }
}

struct ManualSessions {
    /// A name made by hand is a manual session (backlog 141): it joins the list and the
    /// stack, and an interval on it has a share, switches and lanes like any session's.
    @Test func aNameMadeByHandIsASessionLikeAnyOther() throws {
        let env = try TestEnv()
        let b = try book(env)
        #expect(b.coordinationUntil == nil)                                          // a new store has no old intervals
        try typing(b, "03:00:00", "03:40:00")
        try b.startInterval(mode: .sprint, minutes: 30, task: "Daily ritual", at: at("03:00:00"))   // L1
        try prompt(env, b, "s1", title: "Inbox", at: "03:05:00")
        try prompt(env, b, "s2", title: "Calendar", at: "03:10:00")
        let f = try flow(b, "03:15:00")
        let iv = try #require(f.interval)
        #expect(iv.coordination == nil && iv.name == "Daily ritual" && iv.app == nil)
        #expect(iv.lanes.map(\.name) == ["Inbox", "Calendar"])
        #expect(abs(iv.onTaskS - 300) < 1 && abs(iv.elsewhereS - 600) < 1)
        #expect(iv.switches == 2)
        #expect(iv.members?.isEmpty == true)
        // It sits in WIP with the sessions, and counts on the stack.
        #expect(f.tasks.map(\.unit) == ["session", "session", "session"])
        #expect(f.tasks[0].joinedAt == secs("03:00:00") && f.tasks[0].closedAt == nil && f.tasks[0].app == nil)
        #expect(f.stack?.started == 3 && f.stack?.open == 3)
        #expect(f.today.onFocusS.map { abs($0 - 300) < 1 } == true)
    }

    /// A chat grouped into it with the plus counts on it, as on any session.
    @Test func aChatGroupedIntoItCountsOnIt() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:40:00")
        try b.startInterval(mode: .sprint, minutes: 30, task: "Launch post draft", at: at("03:00:00"))   // L1
        try prompt(env, b, "s1", title: "Tutorial notes", at: "03:05:00")
        try prompt(env, b, "s2", title: "Calendar", at: "03:10:00")
        try b.assign(session: "s1", to: "L1", at: at("03:14:00"))
        let f = try flow(b, "03:15:00")
        let iv = try #require(f.interval)
        #expect(iv.lanes.map(\.name) == ["Calendar"] && abs(iv.onTaskS - 600) < 1 && abs(iv.elsewhereS - 300) < 1)
        #expect(iv.members?.map(\.session) == ["s1"])
        #expect(f.tasks.first { $0.id == "L1" }?.unit == "session")
    }

    /// Done closes it; picked again, by its row or its name, the same line opens again.
    @Test func doneClosesItAndAPickReopensIt() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:50:00")
        try b.startInterval(mode: .sprint, minutes: 30, task: "Daily ritual", at: at("03:00:00"))   // L1
        try b.finishInterval(done: true, at: at("03:20:00"))
        var f = try flow(b, "03:21:00")
        #expect(f.tasks[0].closedAt == secs("03:20:00") && f.stack?.open == 0 && f.stack?.closed == 1)
        #expect(env.count("SELECT count(*) FROM session_close") == 0)
        try b.startInterval(mode: .sprint, minutes: 10, task: "Daily ritual", at: at("03:25:00"))
        f = try flow(b, "03:26:00")
        #expect(f.interval?.line == "L1" && f.tasks.count == 1 && f.tasks[0].closedAt == nil && f.stack?.open == 1)
        try b.finishInterval(done: true, at: at("03:30:00"))
        try b.startInterval(mode: .sprint, minutes: 10, line: "L1", at: at("03:35:00"))
        #expect(try flow(b, "03:36:00").interval?.line == "L1")
        #expect(env.count("SELECT count(*) FROM line") == 1)
        // The name holds no session, and is offered again on a later Day.
        try b.releaseDue(now: at("23:00:00"))
        try typing(b, "03:00:00", "03:02:00", day: "2026-10-04")
        let next = try flow(b, "03:01:00", day: "2026-10-04")
        #expect(next.earlier?.first { $0.kind == "named" }?.name == "Daily ritual")
        #expect(next.earlier?.first { $0.kind == "named" }?.members == 0)
    }

    /// An interval with no name and no session takes the first session the person prompts in.
    @Test func anIntervalWithNoNameCountsOnTheSessionInFront() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:20:00")
        try b.startInterval(mode: .sprint, minutes: 10, at: at("03:00:00"))
        try prompt(env, b, "s1", title: "Inbox", at: "03:02:00")
        #expect(try active(b, "L1", at: "03:10:00") == 480)
    }
}

struct RetiredCoordination {
    /// An interval that started on a name holding no session before the rules were
    /// retired still reads as a coordination interval; a later one runs as a manual session.
    @Test func anOldIntervalKeepsItsReadingAndALaterOneIsAManualSession() throws {
        let env = try TestEnv()
        let b = try book(env)
        b.coordinationUntil = at("03:30:00")
        try typing(b, "03:00:00", "03:50:00")
        try b.startInterval(mode: .sprint, minutes: 30, task: "Daily ritual", at: at("03:00:00"))   // L1
        try prompt(env, b, "s1", title: "Inbox", at: "03:05:00")
        try prompt(env, b, "s2", title: "Calendar", at: "03:10:00")
        var f = try flow(b, "03:15:00")
        var iv = try #require(f.interval)
        #expect(iv.coordination == true && iv.lanes.isEmpty && iv.switches == 0)
        #expect(abs(iv.onTaskS - 900) < 1 && iv.elsewhereS == 0)
        #expect(iv.members?.map(\.title) == ["Inbox", "Calendar"])
        #expect(f.tasks.map(\.unit) == ["coordination", "session", "session"] && f.stack?.open == 2)
        // Done only ends it.
        try b.finishInterval(done: true, at: at("03:20:00"))
        #expect(try flow(b, "03:21:00").lastInterval?.coordination == true)
        #expect(env.count("SELECT count(*) FROM session_close") == 0)

        // After the change the same name is a manual session, and the old interval still reads.
        try b.startInterval(mode: .sprint, minutes: 10, task: "Daily ritual", at: at("03:35:00"))
        try prompt(env, b, "s1", title: "Inbox", at: "03:38:00")
        f = try flow(b, "03:40:00")
        iv = try #require(f.interval)
        #expect(iv.coordination == nil && iv.line == "L1" && iv.lanes.map(\.name) == ["Inbox"])
        #expect(f.tasks.first { $0.id == "L1" }?.unit == "session")
        #expect(try active(b, "L1", at: "03:40:00") == 1200 + 180)                     // the old interval whole, and 03:35 to 03:38
    }

    /// A store from before keeps the moment of the change; a new one has none.
    @Test func theMigrationRecordsTheChange() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fs-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("store.sqlite")
        do {
            let fresh = try Store(url: url)
            #expect(try fresh.rows("SELECT value FROM meta WHERE key = 'coordination_until'").isEmpty)
            try fresh.exec("PRAGMA user_version = 9;")
        }
        let store = try Store(url: url)
        #expect((try store.rows("PRAGMA user_version")).first?["user_version"] as? Int == Store.schemaVersion)
        let kept = try store.rows("SELECT value FROM meta WHERE key = 'coordination_until'").first?["value"] as? String
        #expect(kept.flatMap(Clock.parse) != nil)
    }
}

struct SessionsOffer {
    /// A session that joins the list at Home is offered an interval for a minute;
    /// Start begins the interval at the press.
    @Test func aSessionThatJoinsIsOfferedAnInterval() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:20:00")
        try b.flowOpened(at: at("03:00:00"))
        try prompt(env, b, "s1", title: "Daily ritual", at: "03:01:00")
        var f = try flow(b, "03:01:05")
        let o = try #require(f.offer)
        #expect(o.line == "L1" && o.session == "s1" && o.name == "Daily ritual" && o.app == claude)
        #expect(o.mode == .sprint && o.plannedS == 1500 && o.at == secs("03:01:00") && o.until == secs("03:02:00"))
        #expect(try flow(b, "03:02:01").offer == nil)                                // it folds back
        #expect(try flow(b, "03:01:20").offer != nil)

        try b.startInterval(mode: .sprint, minutes: 25, line: o.line, at: at("03:01:20"))
        f = try flow(b, "03:01:25")
        #expect(f.offer == nil && f.interval?.start == secs("03:01:20"))             // at the press, not at the prompt
    }

    /// No offer during an interval or a break, and none after the cross.
    @Test func theOfferStaysAwayDuringAnIntervalAndAfterTheCross() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:30:00")
        try prompt(env, b, "s1", title: "Desk", at: "03:00:10")
        try b.startInterval(mode: .sprint, minutes: 10, line: "L1", at: at("03:00:20"))
        try prompt(env, b, "s2", title: "Side question", at: "03:03:00")
        #expect(try flow(b, "03:03:05").offer == nil)                                // the session is a lane
        try b.finishInterval(done: false, at: at("03:03:10"))
        #expect(try flow(b, "03:03:12").offer == nil)                                // joined inside the interval

        try prompt(env, b, "s3", title: "Inbox", at: "03:05:00")
        #expect(try flow(b, "03:05:05").offer?.name == "Inbox")
        try b.dismissOffer(at: at("03:05:06"))
        #expect(try flow(b, "03:05:07").offer == nil)
        // Typing on in the same stretch after the cross offers nothing.
        try prompt(env, b, "s3", title: "Inbox", at: "03:06:00")
        #expect(try flow(b, "03:06:05").offer == nil)
        // The next session that joins is offered again, at the last Sprint's length.
        try prompt(env, b, "s4", title: "Tutorial", at: "03:07:00")
        let o = try #require(try flow(b, "03:07:05").offer)
        #expect(o.name == "Tutorial" && o.plannedS == 600)
        // A break answers it too.
        try b.takeRest(commit: false, at: at("03:07:10"))
        #expect(try flow(b, "03:07:12").offer == nil)
    }
}

struct SessionsOfferOnResume {
    /// A session already on the list is offered again when Tim prompts it after an
    /// interval or a break, once per stretch; a bot's prompt offers nothing (backlog 092).
    @Test func aResumedSessionIsOfferedOncePerStretch() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "04:00:00")
        try prompt(env, b, "s1", title: "Desk", at: "03:00:10")
        try b.startInterval(mode: .sprint, minutes: 10, line: "L1", at: at("03:00:20"))
        try b.finishInterval(done: false, at: at("03:10:20"))
        #expect(try flow(b, "03:10:30").offer == nil)                                 // nothing since the interval

        // Back in the same session: offered, from its first prompt of the stretch.
        try prompt(env, b, "s1", title: "Desk", at: "03:12:00")
        var o = try #require(try flow(b, "03:12:05").offer)
        #expect(o.session == "s1" && o.at == secs("03:12:00") && o.until == secs("03:13:00"))
        try prompt(env, b, "s1", title: "Desk", at: "03:12:40")
        #expect(try flow(b, "03:12:45").offer?.at == secs("03:12:00"))               // typing on keeps the first
        #expect(try flow(b, "03:13:01").offer == nil)                                 // it folds back
        try prompt(env, b, "s1", title: "Desk", at: "03:14:00")
        #expect(try flow(b, "03:14:05").offer == nil)                                 // and stays away this stretch

        // Another session in the same stretch is offered.
        try prompt(env, b, "s2", title: "Inbox", at: "03:15:00")
        #expect(try flow(b, "03:15:05").offer?.session == "s2")

        // After a break, the first session is offered again.
        try b.takeRest(commit: false, at: at("03:16:00"))
        try b.endRest(wayOut: false, at: at("03:20:00"))
        try prompt(env, b, "s1", title: "Desk", at: "03:21:00")
        o = try #require(try flow(b, "03:21:05").offer)
        #expect(o.session == "s1" && o.at == secs("03:21:00"))

        // A bot's prompt in a listed session offers nothing.
        try b.takeRest(commit: false, at: at("03:22:00"))
        try b.endRest(wayOut: false, at: at("03:25:00"))
        try env.store.run("INSERT INTO prompt(uuid, session_id, ts, kind, provenance, actor) VALUES ('bot1','s2',?,'human','hook','bot')",
                          [.text(Clock.iso(at("03:26:00")))])
        #expect(try flow(b, "03:26:05").offer == nil)
    }
}

struct DesktopChatLineage {
    /// The head of a chat's file gives its two ids and the archive mark.
    @Test func theHeadGivesTheIdsAndTheArchiveMark() throws {
        let written = at("03:00:00")
        let head = #"{"sessionId":"local_abc-1","cliSessionId":"0f1e-22","cwd":"/x","lastFocusedAt":1,"model":"m","isArchived":true,"title":"T""#
        let chat = try #require(DesktopChats.parseHead(Data(head.utf8), written: written))
        #expect(chat == .init(local: "local_abc-1", session: "0f1e-22", archived: true, written: written, title: "T"))
        // Cut before the mark's end: not yet known.
        #expect(DesktopChats.parseHead(Data(#"{"sessionId":"local_abc-1","cliSessionId":"0f1e-22","isArchived":tr"#.utf8), written: written) == nil)
        let none = #"{"sessionId":"local_abc-2","cwd":"/x","isArchived":false,"title":"T"}"#
        #expect(DesktopChats.parseHead(Data(none.utf8), written: written)?.session == nil)
    }

    /// A chat's parent is the chat that started it or that it was forked from, unless
    /// the person detached it; the reader maps the app's ids to session ids.
    @Test func theParentIsReadUnlessTheChatWasDetached() throws {
        #expect(DesktopChats.parent(in: ["spawnedFrom": ["sessionId": "local_p", "sideSession": true]]) == "local_p")
        #expect(DesktopChats.parent(in: ["forkedFromSessionId": "local_f"]) == "local_f")
        #expect(DesktopChats.parent(in: ["spawnedFrom": ["sessionId": "local_p"], "lineageDetached": true]) == nil)
        #expect(DesktopChats.parent(in: ["title": "T"]) == nil)

        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("chats-\(UUID().uuidString.prefix(8))")
        let dir = root.appendingPathComponent("acct/org")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func write(_ local: String, _ session: String, archived: Bool, tail: String = "") throws {
            let filler = String(repeating: "x", count: 40_000)                        // the parent keys sit after the chat's content
            let text = #"{"sessionId":"\#(local)","cliSessionId":"\#(session)","isArchived":\#(archived),"title":"T","notes":"\#(filler)"\#(tail)}"#
            try Data(text.utf8).write(to: dir.appendingPathComponent("\(local).json"))
        }
        try write("local_p", "sess-p", archived: true)
        try write("local_c", "sess-c", archived: false, tail: #","spawnedFrom":{"sessionId":"local_p","sideSession":true}"#)
        try write("local_d", "sess-d", archived: false, tail: #","spawnedFrom":{"sessionId":"local_p"},"lineageDetached":true"#)
        let chats = DesktopChats(root: root)
        #expect(chats.parent(of: "sess-c") == "sess-p" && chats.parent(of: "sess-d") == nil && chats.parent(of: "sess-p") == nil)
        #expect(chats.parent(of: "unknown") == nil)
        let archive = chats.archive()
        #expect(archive["sess-p"]?.archived == true && archive["sess-c"]?.archived == false && archive.count == 3)
    }

    /// The runner passes a desktop chat's parent on as a mate, so the child joins the parent's group.
    @Test func theRunnerGroupsADesktopChildWithItsParent() throws {
        let env = try TestEnv()
        let b = try book(env)
        b.actorSince = early
        let runner = DayRunner(collector: env.collector, book: b)
        runner.desktopParent = { $0 == "child" ? "parent" : nil }
        try typing(b, "03:00:00", "03:10:00")
        for (sid, title, t) in [("parent", "Desk", "03:00:10"), ("child", "Build", "03:02:00")] {
            try env.store.run("""
                INSERT INTO session(id, config_dir, cwd, entrypoint, title, title_source, first_seen, provenance)
                VALUES (?,?,?,'cli',?,'hook',?,'hook')
                """, [.text(sid), .text(env.personal.path), .text(env.repo.path), .text(title), .text(Clock.iso(at(t)))])
            try env.store.run("INSERT INTO prompt(uuid, session_id, ts, kind, provenance, actor) VALUES (?,?,?,'human','hook','own')",
                              [.text(UUID().uuidString), .text(sid), .text(Clock.iso(at(t)))])
            try runner.attachPending(now: at(t).addingTimeInterval(5))
        }
        let f = try flow(b, "03:03:00")
        #expect(f.tasks.map(\.name) == ["Desk"] && f.tasks[0].unit == "group" && f.tasks[0].members.map(\.session) == ["parent", "child"])
    }
}

struct DesktopChildRead {
    /// A chat another chat started, read for ten seconds with no prompt in it, joins its
    /// starter's group from the moment it was shown; a shorter look, a read while the
    /// person is away, and a chat whose starter is not in the Day join nothing (backlog 163).
    @Test func aChildReadForTenSecondsJoinsItsStartersGroup() throws {
        let env = try TestEnv()
        let b = try book(env)
        b.actorSince = early
        let runner = DayRunner(collector: env.collector, book: b)
        runner.desktopParent = { ["child": "parent", "orphan": "stranger"][$0] }
        try typing(b, "03:00:00", "03:10:00")
        for (sid, title) in [("parent", "Desk"), ("child", "Build"), ("orphan", "Other")] {
            try env.store.run("""
                INSERT INTO session(id, config_dir, cwd, entrypoint, title, title_source, first_seen, provenance)
                VALUES (?,?,?,'claude-desktop',?,'hook',?,'hook')
                """, [.text(sid), .text(env.personal.path), .text(env.repo.path), .text(title), .text(Clock.iso(at("03:00:10")))])
        }
        try env.store.run("INSERT INTO prompt(uuid, session_id, ts, kind, provenance, actor) VALUES ('p1','parent',?,'human','hook','own')",
                          [.text(Clock.iso(at("03:00:10")))])
        try runner.attachPending(now: at("03:00:15"))
        func members() throws -> [[String]] { try flow(b, "03:09:00").tasks.map { $0.members.map(\.session) } }

        // Shown for nine seconds: nothing.
        runner.lastFocus = (DesktopShown.bundleId, "child", FocusResolution.desktopShown, at("03:02:00"))
        try runner.attachRead(now: at("03:02:09"), idleAny: 1, away: false)
        #expect(try members() == [["parent"]])
        // Ten seconds, but the screen is locked or nobody touched the Mac: nothing.
        runner.lastFocus = (DesktopShown.bundleId, "child", FocusResolution.desktopShown, at("03:03:00"))
        try runner.attachRead(now: at("03:03:30"), idleAny: 1, away: true)
        runner.lastFocus = (DesktopShown.bundleId, "child", FocusResolution.desktopShown, at("03:04:00"))
        try runner.attachRead(now: at("03:08:00"), idleAny: 200, away: false)
        #expect(try members() == [["parent"]])
        // A chat whose starter is not in the Day stays out.
        runner.lastFocus = (DesktopShown.bundleId, "orphan", FocusResolution.desktopShown, at("03:05:00"))
        try runner.attachRead(now: at("03:05:20"), idleAny: 1, away: false)
        #expect(try members() == [["parent"]])
        // Ten seconds at the Mac: the child joins its starter's group, dated at the click.
        runner.lastFocus = (DesktopShown.bundleId, "child", FocusResolution.desktopShown, at("03:06:00"))
        try runner.attachRead(now: at("03:06:10"), idleAny: 1, away: false)
        let f = try flow(b, "03:09:00")
        #expect(f.tasks.map(\.name) == ["Desk"] && f.tasks[0].unit == "group" && f.tasks[0].members.map(\.session) == ["parent", "child"])
        let joined = try env.store.rows("SELECT at FROM line_action WHERE session_id = 'child' AND kind = 'attach'").first?["at"] as? String
        #expect(joined == Clock.iso(at("03:06:00")))
    }
}

struct SessionsOfferOnFront {
    /// A click into a session offers it, before any prompt; going elsewhere and back
    /// offers it again, and the cross keeps it quiet until the next interval or break
    /// (backlog 098).
    @Test func aSessionClickedIntoIsOfferedBeforeAnyPrompt() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "04:00:00")
        try prompt(env, b, "s1", title: "Desk", at: "03:00:10")
        try prompt(env, b, "s2", title: "Inbox", at: "03:00:30")
        try b.startInterval(mode: .sprint, minutes: 10, line: "L1", at: at("03:00:40"))
        try b.finishInterval(done: false, at: at("03:10:40"))

        // A click into s1: offered from the click, with no prompt.
        try b.recordFocus(at: at("03:12:00"), bundleId: claude, session: "s1", resolution: FocusResolution.desktopShown)
        var o = try #require(try flow(b, "03:12:05").offer)
        #expect(o.session == "s1" && o.at == secs("03:12:00") && o.until == secs("03:13:00"))
        // Reading on, then typing, keeps the click as its start.
        try prompt(env, b, "s1", title: "Desk", at: "03:12:50", front: false)
        #expect(try flow(b, "03:12:55").offer?.at == secs("03:12:00"))
        #expect(try flow(b, "03:13:01").offer == nil)                                 // it folds back

        // Another app and back: offered again.
        try b.recordFocus(at: at("03:14:00"), bundleId: "com.apple.finder", session: nil, resolution: FocusResolution.nonSessionApp)
        #expect(try flow(b, "03:14:05").offer == nil)
        try b.recordFocus(at: at("03:15:00"), bundleId: claude, session: "s1", resolution: FocusResolution.desktopShown)
        o = try #require(try flow(b, "03:15:05").offer)
        #expect(o.session == "s1" && o.at == secs("03:15:00"))

        // A switch to s2 offers s2.
        try b.recordFocus(at: at("03:15:30"), bundleId: claude, session: "s2", resolution: FocusResolution.desktopShown)
        #expect(try flow(b, "03:15:35").offer?.session == "s2")

        // The cross keeps s2 quiet this stretch, even after going back to it.
        try b.dismissOffer(at: at("03:15:40"))
        #expect(try flow(b, "03:15:45").offer == nil)
        try b.recordFocus(at: at("03:16:00"), bundleId: claude, session: "s1", resolution: FocusResolution.desktopShown)
        #expect(try flow(b, "03:16:05").offer?.session == "s1")                       // s1 is not crossed
        try b.recordFocus(at: at("03:16:30"), bundleId: claude, session: "s2", resolution: FocusResolution.desktopShown)
        #expect(try flow(b, "03:16:35").offer == nil)

        // A bot's app in front offers nothing.
        try b.recordFocus(at: at("03:18:00"), bundleId: "com.mitchellh.ghostty", session: nil, resolution: FocusResolution.botApp)
        #expect(try flow(b, "03:18:05").offer == nil)
    }

    /// Coming back to the Mac offers the session already in front, with no click and no
    /// prompt: the first input after a gap goes to it (backlog 098).
    @Test func comingBackOffersTheSessionAlreadyInFront() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:20:00")
        try prompt(env, b, "s1", title: "Desk", at: "03:00:10")
        try b.startInterval(mode: .sprint, minutes: 10, line: "L1", at: at("03:00:20"))
        try b.recordFocus(at: at("03:05:00"), bundleId: claude, session: "s1", resolution: FocusResolution.desktopShown)
        try b.finishInterval(done: false, at: at("03:10:20"))
        #expect(try flow(b, "03:21:00").offer == nil)                                 // nothing since the interval
        // Away from 03:20, back at 03:40 with s1 still on screen.
        try typing(b, "03:40:00", "03:42:00")
        let o = try #require(try flow(b, "03:40:05").offer)
        #expect(o.session == "s1" && o.at == secs("03:40:00"))
        #expect(try flow(b, "03:41:01").offer == nil)                                 // it folds back
    }

    /// A session that joined a named task (a folder rule from the task days) is offered
    /// too, and starting the offer runs the interval on that task's line.
    @Test func aSessionOnANamedTaskIsOfferedAndStartsOnItsLine() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "04:00:00")
        try prompt(env, b, "s1", title: "Desk", at: "03:00:10")
        let task = try b.addTask(name: "WER app", at: at("03:00:20"))
        _ = try b.assign(session: "s1", to: task, at: at("03:00:25"))
        // The next day s1 joins as the task's line, not a line of its own.
        let next = "2026-10-04"
        try typing(b, "03:00:00", "04:00:00", day: next)
        try prompt(env, b, "s1", title: "Desk", at: "03:00:10", day: next)
        try b.recordFocus(at: at("03:01:00", day: next), bundleId: "com.apple.finder", session: nil,
                          resolution: FocusResolution.nonSessionApp)
        try b.recordFocus(at: at("03:02:00", day: next), bundleId: claude, session: "s1", resolution: FocusResolution.desktopShown)
        let o = try #require(try flow(b, "03:02:05", day: next).offer)
        #expect(o.session == "s1" && o.name == "Desk" && o.line == nil)
        try b.startInterval(mode: o.mode, minutes: o.plannedS / 60, session: o.session, at: at("03:02:10", day: next))
        let d = try #require(try b.day(id: next))
        let held = try b.store.rows("SELECT t.name FROM line l JOIN task t ON t.id = l.task_id WHERE l.day_id = ?", [.text(d.id)])
            .compactMap { $0["name"] as? String }
        #expect(held == ["WER app"])
        #expect(try flow(b, "03:02:15", day: next).interval != nil)
    }
}
