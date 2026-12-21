import Foundation
import Testing
@testable import WERCore

private let bangkok = TimeZone(identifier: "Asia/Bangkok")!
/// UTC on 2026-10-03; Bangkok is seven hours ahead, so the Day releases at 23:00 UTC.
private func at(_ s: String, day: String = "2026-10-03") -> Date { Clock.parse("\(day)T\(s).000Z")! }
private func secs(_ s: String) -> Double { at(s).timeIntervalSince1970 }
private let early = Clock.parse("2026-10-01T00:00:00Z")!
private let claude = "com.anthropic.claudefordesktop"

private func book(_ env: TestEnv) throws -> DayBook {
    let b = try DayBook(store: env.store, paths: env.paths, now: early)
    b.timeZone = { bangkok }
    // These suites test the task rules, which Days opened before sessions first keep.
    b.newDayUnit = .tasks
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

/// A session as the collector stores it, with a prompt typed into it and the session
/// in front from that instant; `mates` are the sessions it continues or forks from.
@discardableResult
private func prompt(_ env: TestEnv, _ b: DayBook, _ session: String, title: String, at t: String, day: String = "2026-10-03",
                    cwd: URL? = nil, mates: [String] = [], front: Bool = true) throws -> String {
    let when = at(t, day: day)
    try env.store.run("""
        INSERT OR IGNORE INTO session(id, config_dir, cwd, entrypoint, title, title_source, first_seen, provenance)
        VALUES (?,?,?,'cli',?,'hook',?,'hook')
        """, [.text(session), .text(env.personal.path), .text((cwd ?? env.repo).path), .text(title), .text(Clock.iso(when))])
    try env.store.run("INSERT INTO prompt(uuid, session_id, ts, kind, provenance) VALUES (?,?,?,'human','hook')",
                      [.text(UUID().uuidString), .text(session), .text(Clock.iso(when))])
    try b.handlePrompts { $0 == session ? mates : [] }
    if front { try b.recordFocus(at: when, bundleId: claude, session: session, resolution: FocusResolution.latestPrompt) }
    return try env.store.rows("SELECT outcome FROM day_prompt ORDER BY handled_at DESC, rowid DESC LIMIT 1").first?["outcome"] as? String ?? ""
}

private func active(_ b: DayBook, _ line: String, at t: String, day: String = "2026-10-03") throws -> Double {
    let d = try #require(try b.day(id: day))
    return (try b.ledger(d, now: at(t, day: day)).lines.first { $0.id == "\(day)/\(line)" }?.activeS ?? -1).rounded()
}

private func flow(_ b: DayBook, _ t: String, day: String = "2026-10-03") throws -> Flow {
    try #require(try b.strip(now: at(t, day: day)).flow)
}

struct Assignment {
    /// An assignment moves the session's time in the open Day with it and keeps the Day's sum; Undo takes it back.
    @Test func anAssignmentMovesTheSessionsTimeAndUndoTakesItBack() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:30:00")
        try prompt(env, b, "s1", title: "Desk", at: "03:00:10")                       // L1, a task of its own
        try b.startInterval(mode: .sprint, minutes: 10, task: "App", at: at("03:10:00"))   // L2
        try b.finishInterval(done: false, at: at("03:20:00"))
        #expect(try active(b, "L1", at: "03:20:00") == 590 && active(b, "L2", at: "03:20:00") == 600)
        var f = try flow(b, "03:20:00")
        #expect(f.tasks.map(\.kind) == ["session", "named"] && f.tasks[0].name == "Desk")

        let sid = try b.assign(session: "L1", to: "L2", at: at("03:20:00"))
        #expect(sid == "s1")
        #expect(try active(b, "L1", at: "03:20:00") == 0 && active(b, "L2", at: "03:20:00") == 1190)
        f = try flow(b, "03:20:00")
        #expect(f.tasks.map(\.id) == ["L2"])                                         // the session's own line is gone from the list
        #expect(f.tasks[0].members.map(\.session) == ["s1"] && f.tasks[0].members[0].title == "Desk")
        #expect(abs(f.tasks[0].members[0].totalS - 1190) < 1)                         // in front before and through the interval
        #expect(f.assigned?.session == "s1" && f.assigned?.line == "L2" && f.assigned?.task == "App" && f.assigned?.folderRule == false)
        #expect(f.assigned?.folder == "we-eat-robots")

        // The next prompt in the session counts toward the task.
        try prompt(env, b, "s1", title: "Desk", at: "03:22:00")
        #expect(try active(b, "L2", at: "03:25:00") == 1190 + 300 && active(b, "L1", at: "03:25:00") == 0)

        try b.undoAssignment(at: at("03:25:00"))
        #expect(try active(b, "L1", at: "03:25:00") == 890 && active(b, "L2", at: "03:25:00") == 600)
        #expect(try flow(b, "03:25:00").assigned == nil)
        #expect(throws: DayBook.BookError.self) { try b.undoAssignment(at: at("03:25:00")) }
    }

    @Test func aSessionIsAssignedToATaskNeverToAnotherSession() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:10:00")
        try prompt(env, b, "s1", title: "Desk", at: "03:00:10")
        try prompt(env, b, "s2", title: "Other", at: "03:01:00")
        #expect(throws: DayBook.BookError.self) { try b.assign(session: "s1", to: "L2", at: at("03:02:00")) }
        #expect(throws: DayBook.BookError.self) { try b.assign(session: "nobody", to: "L1", at: at("03:02:00")) }
    }

    /// A session dragged out of a task counts under its own title again.
    @Test func anUnassignedSessionGoesBackToItsOwnTitle() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:20:00")
        try prompt(env, b, "s1", title: "Desk", at: "03:00:00")
        try b.openLine(name: "App", at: at("03:05:00"))                             // L2
        try b.assign(session: "s1", to: "L2", at: at("03:05:00"))
        try b.recordFocus(at: at("03:05:00"), bundleId: claude, session: "s1", resolution: FocusResolution.latestPrompt)
        #expect(try active(b, "L2", at: "03:10:00") == 600)
        try b.unassign(session: "s1", at: at("03:10:00"))
        #expect(try active(b, "L1", at: "03:10:00") == 600 && active(b, "L2", at: "03:10:00") == 0)
        #expect(try flow(b, "03:10:00").tasks.map(\.kind) == ["session", "named"])
    }
}

struct FolderRules {
    /// With the folder rule, sessions in the folder that nobody assigned join the task, and so does each new one started there.
    @Test func aFolderRuleTakesTheFoldersSessionsNowAndLater() throws {
        let env = try TestEnv()
        let b = try book(env)
        let elsewhere = env.root.appendingPathComponent("Projects/other")
        try typing(b, "03:00:00", "03:30:00")
        try prompt(env, b, "s1", title: "Desk", at: "03:00:00")                       // L1, in the repo
        try prompt(env, b, "s2", title: "Docs", at: "03:01:00")                       // L2, in the repo
        try prompt(env, b, "s3", title: "Song", at: "03:02:00", cwd: elsewhere)       // L3, another folder
        try b.openLine(name: "App", at: at("03:03:00"))                             // L4
        try b.assign(session: "s1", to: "L4", folder: true, at: at("03:04:00"))
        var f = try flow(b, "03:04:00")
        #expect(f.assigned?.folderRule == true)
        #expect(Set(f.tasks.first { $0.id == "L4" }?.members.map(\.session) ?? []) == ["s1", "s2"])
        #expect(f.tasks.map(\.id) == ["L3", "L4"])

        // A new session in a folder under it joins on its first prompt; one elsewhere does not.
        let sub = env.repo.appendingPathComponent(".claude/worktrees/x")
        #expect(try prompt(env, b, "s4", title: "Side", at: "03:10:00", cwd: sub) == "joined_task")
        #expect(try prompt(env, b, "s5", title: "Else", at: "03:11:00", cwd: elsewhere) == "opened")
        f = try flow(b, "03:12:00")
        #expect(Set(f.tasks.first { $0.id == "L4" }?.members.map(\.session) ?? []) == ["s1", "s2", "s4"])

        // Undo takes the rule and the swept session back.
        try b.undoAssignment(at: at("03:12:00"))
        #expect(try env.count("SELECT count(*) FROM task_source WHERE kind = 'folder'") == 0)
        f = try flow(b, "03:12:00")
        #expect(f.tasks.first { $0.id == "L1" }?.members.map(\.session) == ["s1"])
        #expect(f.tasks.first { $0.id == "L2" }?.members.map(\.session) == ["s2"])
    }

    /// The rule on the nearest folder wins over one on a folder above it.
    @Test func theNearestFolderRuleWins() throws {
        let env = try TestEnv()
        let b = try book(env)
        try b.ensureDay(at: at("03:00:00"), cause: "input")
        let outer = try b.namedTask(name: "Outer", at: at("03:00:00")), inner = try b.namedTask(name: "Inner", at: at("03:00:00"))
        try b.setSource(kind: "folder", key: Scope.canonical(env.root.appendingPathComponent("Projects").path), task: outer,
                        origin: "rule", at: at("03:00:00"))
        try b.setSource(kind: "folder", key: Scope.canonical(env.repo.path), task: inner, origin: "rule", at: at("03:00:00"))
        #expect(try b.folderTask(cwd: env.repo.appendingPathComponent("app").path) == inner)
        #expect(try b.folderTask(cwd: env.root.appendingPathComponent("Projects/other").path) == outer)
        #expect(try b.folderTask(cwd: env.root.appendingPathComponent("Elsewhere").path) == nil)
    }
}

struct TasksAcrossDays {
    /// A typed name continues its open task: one line in a Day, and the same task the next Day.
    @Test func aTypedNameContinuesItsOpenTask() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:10:00")
        let first = try b.openLine(name: "WER app", at: at("03:00:00"))
        #expect(try b.openLine(name: "wer  app", at: at("03:05:00")) == first)
        #expect(try env.count("SELECT count(*) FROM task WHERE kind = 'named'") == 1)
        try b.releaseDue(now: at("23:00:01"))
        try typing(b, "03:00:00", "03:10:00", day: "2026-10-04")
        let next = try b.openLine(name: "WER app", at: at("03:00:00", day: "2026-10-04"))
        #expect(next == "2026-10-04/L1")
        #expect(try b.taskOfLine(next) == b.taskOfLine(first))
    }

    /// A session assigned to a task opens that task on its first prompt of the next Day.
    @Test func anAssignedSessionOpensItsTaskTheNextDay() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:10:00")
        try prompt(env, b, "s1", title: "Desk", at: "03:00:00")
        let app = try b.openLine(name: "App", at: at("03:01:00"))
        try b.assign(session: "s1", to: "L2", at: at("03:02:00"))
        try b.releaseDue(now: at("23:00:01"))
        try typing(b, "03:00:00", "03:10:00", day: "2026-10-04")
        #expect(try prompt(env, b, "s1", title: "Desk", at: "03:00:00", day: "2026-10-04") == "opened")
        let f = try flow(b, "03:05:00", day: "2026-10-04")
        #expect(f.tasks.map(\.name) == ["App"] && f.tasks[0].kind == "named" && f.tasks[0].members.map(\.session) == ["s1"])
        #expect(try b.taskOfLine("2026-10-04/L1") == b.taskOfLine(app))
        #expect(abs(f.tasks[0].totalS - 300) < 1)
        // The released Day keeps its numbers.
        #expect(try active(b, "L1", at: "23:00:00") == 0 && active(b, "L2", at: "23:00:00") > 0)
    }

    /// A fork or continuation joins the task of the session it comes from.
    @Test func aForkJoinsItsParentsTask() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:10:00")
        try prompt(env, b, "s1", title: "Desk", at: "03:00:00")
        try b.openLine(name: "App", at: at("03:01:00"))
        try b.assign(session: "s1", to: "L2", at: at("03:02:00"))
        #expect(try prompt(env, b, "s1-fork", title: "Desk (fork)", at: "03:03:00", mates: ["s1"]) == "chained")
        #expect(try b.taskOfSession("s1-fork")?.origin == "fork")
        #expect(Set(try flow(b, "03:05:00").tasks.first { $0.id == "L2" }?.members.map(\.session) ?? []) == ["s1", "s1-fork"])
    }

    /// Done marks the task done; a later prompt in one of its sessions opens it again.
    @Test func aDoneTaskComesBackOnALaterPrompt() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:20:00")
        try prompt(env, b, "s1", title: "Desk", at: "03:00:00")
        try b.done("L1", at: at("03:05:00"))
        let task = try #require(try b.taskOfLine("2026-10-03/L1"))
        #expect(try b.task(task)?.doneAt == secs("03:05:00"))
        #expect(try flow(b, "03:06:00").tasks.map(\.done) == [true])
        #expect(try prompt(env, b, "s1", title: "Desk", at: "03:10:00") == "opened")
        #expect(try b.task(task)?.doneAt == nil)
        #expect(try b.taskOfLine("2026-10-03/L2") == task)
        // The list shows the task once, open, with all its time of the Day.
        let f = try flow(b, "03:11:00")
        #expect(f.tasks.map(\.id) == ["L2"] && f.tasks[0].done == false && abs(f.tasks[0].totalS - 660) < 1)
    }

    /// A session picked for an interval becomes a task under the session's title.
    @Test func aSessionPickedForAnIntervalBecomesATask() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:10:00")
        try prompt(env, b, "s1", title: "WER app (fork)", at: "03:00:00")
        #expect(try flow(b, "03:01:00").tasks.map(\.kind) == ["session"])
        try b.startInterval(mode: .sprint, minutes: 10, line: "L1", at: at("03:01:00"))
        let f = try flow(b, "03:02:00")
        #expect(f.tasks.map(\.kind) == ["named"] && f.tasks[0].name == "WER app (fork)")
        #expect(try b.taskOfSession("s1")?.origin == "picked")
    }
}

struct LanesAndTheDayLine {
    /// Two sessions of one task share one lane under the task's name; an unassigned session has its own.
    @Test func aLaneStandsForATask() throws {
        let env = try TestEnv()
        let b = try book(env)
        b.newDayAttribution = .intervalFirst                                       // the browser stays on the interval's task
        try typing(b, "03:00:00", "03:30:00")
        try prompt(env, b, "r1", title: "Station import", at: "03:00:00")
        try prompt(env, b, "r2", title: "Sources", at: "03:00:30")
        try b.openLine(name: "Research", at: at("03:01:00"))                        // L3
        try b.assign(session: "r1", to: "L3", at: at("03:01:00"))
        try b.assign(session: "r2", to: "L3", at: at("03:01:00"))
        try prompt(env, b, "x", title: "Folders", at: "03:01:30")                   // L4, unassigned
        try b.startInterval(mode: .sprint, minutes: 10, task: "App", at: at("03:02:00"))   // L5
        try prompt(env, b, "r1", title: "Station import", at: "03:04:00")
        try prompt(env, b, "r2", title: "Sources", at: "03:05:00")
        try prompt(env, b, "x", title: "Folders", at: "03:06:00")
        try b.recordFocus(at: at("03:07:00"), bundleId: "browser", session: nil, resolution: FocusResolution.nonSessionApp)
        try prompt(env, b, "x", title: "Folders", at: "03:09:00")
        let iv = try #require(try flow(b, "03:10:00").interval)
        #expect(iv.lanes.map(\.name) == ["Research", "Folders"])
        #expect(iv.lanes.map(\.kind) == ["named", "session"] && iv.lanes[1].session == "x" && iv.lanes[0].session == nil)
        #expect(iv.lanes[0].spans == [Span(secs("03:04:00"), secs("03:06:00"))] && abs(iv.lanes[0].totalS - 120) < 0.01)
        #expect(iv.lanes[1].spans.count == 2 && abs(iv.lanes[1].totalS - 120) < 0.01)
        #expect(iv.lanes[1].live && !iv.lanes[0].live)
        #expect(abs(iv.onTaskS + iv.elsewhereS - 480) < 0.01)                       // the parts add up to the interval
    }

    /// Outside an interval, time on a task is its own kind on the day line, and Home has the share inside intervals.
    @Test func timeOnATaskOutsideAnIntervalShowsOnTheDayLine() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:30:00")
        try prompt(env, b, "s1", title: "Desk", at: "03:00:00")
        try b.recordFocus(at: at("03:05:00"), bundleId: "browser", session: nil, resolution: FocusResolution.nonSessionApp)
        try b.startInterval(mode: .sprint, minutes: 10, task: "App", at: at("03:10:00"))
        try b.finishInterval(done: false, at: at("03:20:00"))
        let f = try flow(b, "03:30:00")
        #expect(f.dayLine.map(\.kind) == [.task, .screen, .interval, .screen])
        #expect(f.dayLine[0].start == secs("03:00:00") && f.dayLine[0].end == secs("03:05:00"))
        #expect(abs(f.today.outsideTaskS - 300) < 0.01 && abs(f.today.intervalScreenS - 600) < 0.01)
        #expect(abs(f.today.screenS - 1800) < 0.01)
    }

    @Test func theDayBeforeComesWithTheStartOfTheDay() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:30:00")
        try b.startInterval(mode: .sprint, minutes: 10, task: "App", at: at("03:10:00"))
        try b.finishInterval(done: false, at: at("03:20:00"))
        #expect(try flow(b, "03:30:00").yesterday == nil)
        try b.releaseDue(now: at("23:00:01"))
        try typing(b, "03:00:00", "03:01:00", day: "2026-10-04")
        let y = try #require(try flow(b, "03:01:00", day: "2026-10-04").yesterday)
        #expect(y.intervals == 1 && abs(y.intervalS - 600) < 0.01 && abs(y.screenS - 1800) < 0.01)
        #expect(y.dayStart == secs("03:00:00") && y.finishedAt == secs("03:30:00"))
        #expect(y.dayLine.contains { $0.kind == .interval })
    }

    /// A session that is open and unassigned shows under the unassigned ones before its first prompt of the day.
    @Test func anOpenSessionWithNoPromptTodayCanBeAssigned() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:10:00")
        try env.store.run("""
            INSERT INTO session(id, config_dir, cwd, entrypoint, title, title_source, first_seen, provenance)
            VALUES ('idle1', ?, ?, 'cli', 'Tide notes', 'hook', ?, 'hook')
            """, [.text(env.personal.path), .text(env.repo.path), .text(Clock.iso(early))])
        try env.store.run("INSERT INTO registry(pid, session_id, bridge, seen_at) VALUES (4242, 'idle1', 0, ?)", [.text(Clock.iso(early))])
        try b.openLine(name: "App", at: at("03:01:00"))
        var f = try flow(b, "03:02:00")
        #expect(f.idle.map(\.title) == ["Tide notes"] && f.idle[0].open)
        try b.assign(session: "idle1", to: "L1", at: at("03:02:00"))
        f = try flow(b, "03:02:00")
        #expect(f.idle.isEmpty && f.tasks[0].members.map(\.session) == ["idle1"])
    }
}

struct SchemaSix {
    /// A schema 5 store is copied to `backups/` before it changes; the open Day's lines
    /// get their tasks and the interval-first rule, and a released Day stays as stored.
    @Test func aSchemaFiveStoreIsBackedUpAndItsOpenDayGetsTasks() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("mig6-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("store.sqlite")
        do {
            let old = try Store(url: url)
            try old.exec("""
                DROP TABLE task; DROP TABLE task_source; ALTER TABLE line DROP COLUMN task_id;
                DELETE FROM meta WHERE key = 'tasks_backfilled';
                PRAGMA user_version = 5;
                """)
            let policy = #"{"present_s":120}"#
            for (id, released) in [("2026-10-02", "'2026-10-02T23:00:00.000Z'"), ("2026-10-03", "NULL")] {
                try old.run("""
                    INSERT INTO day(id, label, tz, opened_at, opened_by, release_at, released_at, policy)
                    VALUES (?, ?, 'Asia/Bangkok', ?, 'input', ?, \(released), ?)
                    """, [.text(id), .text(id), .text("\(id)T03:00:00.000Z"), .text("\(id)T23:00:00.000Z"), .text(policy)])
                try old.run("""
                    INSERT INTO line(id, day_id, n, name, name_source, name_session, created_at) VALUES
                    (?, ?, 1, 'WER app', 'typed', NULL, ?), (?, ?, 2, NULL, 'session', 's1', ?)
                    """, [.text("\(id)/L1"), .text(id), .text("\(id)T03:00:00.000Z"), .text("\(id)/L2"), .text(id), .text("\(id)T03:01:00.000Z")])
                for (kind, line, session) in [("open", "L1", nil), ("open", "L2", nil), ("attach", "L2", "s1"), ("attach", "L2", "s1-fork")] as [(String, String, String?)] {
                    try old.run("""
                        INSERT INTO line_action(day_id, at, kind, line_id, session_id, origin, recorded_at) VALUES (?,?,?,?,?,'prompt',?)
                        """, [.text(id), .text("\(id)T03:01:00.000Z"), .text(kind), .text("\(id)/\(line)"), .text(session), .text("\(id)T03:01:00.000Z")])
                }
            }
        }
        let store = try Store(url: url)
        #expect((try store.rows("PRAGMA user_version")).first?["user_version"] as? Int == Store.schemaVersion)
        // The copy holds the store as it was: schema 5, no task tables.
        let backups = try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("backups").path)
        #expect(backups.count == 1 && backups[0].hasPrefix("store-schema5-"))
        let copy = try Store(url: dir.appendingPathComponent("backups").appendingPathComponent(backups[0]), readOnly: true)
        #expect((try copy.rows("PRAGMA user_version")).first?["user_version"] as? Int == 5)
        #expect(try copy.rows("SELECT name FROM sqlite_master WHERE name = 'task'").isEmpty)
        #expect(try copy.rows("SELECT count(*) AS n FROM line").first?["n"] as? Int == 4)

        let b = try DayBook(store: store, paths: Paths(base: dir), now: early)
        let open = try #require(try b.day(id: "2026-10-03")), released = try #require(try b.day(id: "2026-10-02"))
        #expect(open.policy.attribution == .intervalFirst && released.policy.attribution == .focus)
        let typed = try #require(try b.taskOfLine("2026-10-03/L1")), own = try #require(try b.taskOfLine("2026-10-03/L2"))
        #expect(try b.task(typed)?.kind == .named && b.task(typed)?.name == "WER app")
        #expect(try b.task(own)?.kind == .session && b.task(own)?.session == "s1")
        #expect(try b.taskOfSession("s1")?.origin == "own" && b.taskOfSession("s1-fork")?.origin == "fork")
        #expect(try b.taskOfSession("s1-fork")?.task == own)
        #expect(try b.taskOfLine("2026-10-02/L1") == nil && b.taskOfLine("2026-10-02/L2") == nil)
        // Opening it again copies nothing and changes nothing.
        _ = try Store(url: url)
        _ = try DayBook(store: store, paths: Paths(base: dir), now: early)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("backups").path).count == 1)
        #expect(try store.rows("SELECT count(*) AS n FROM task").first?["n"] as? Int == 2)
    }
}

struct MergeAndReopen {
    /// A task merged into another moves its sessions and its time of the Day there; Undo opens it again.
    @Test func aMergedTaskCountsOnTheTaskItMergedInto() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:40:00")
        try prompt(env, b, "r1", title: "Station import", at: "03:00:00")                    // L1
        try b.startInterval(mode: .sprint, minutes: 10, task: "Research", at: at("03:05:00"))   // L2
        try b.assign(session: "r1", to: "L2", at: at("03:05:00"))
        try b.finishInterval(done: false, at: at("03:15:00"))
        try b.startInterval(mode: .sprint, minutes: 10, task: "Tutorial draft", at: at("03:20:00"))   // L3
        try b.finishInterval(done: false, at: at("03:30:00"))
        let research = try active(b, "L2", at: "03:30:00"), draft = try active(b, "L3", at: "03:30:00")
        #expect(research > 0 && draft == 600)

        try b.mergeTask("L2", into: "L3", at: at("03:30:00"))
        #expect(try active(b, "L2", at: "03:30:00") == 0 && active(b, "L3", at: "03:30:00") == research + draft)
        var f = try flow(b, "03:30:00")
        #expect(f.tasks.map(\.id) == ["L3"] && f.tasks[0].members.map(\.session) == ["r1"])
        #expect(f.assigned?.merged == true && f.assigned?.title == "Research" && f.assigned?.task == "Tutorial draft")
        #expect(f.lastInterval?.line == "L3")
        #expect(try b.taskOfSession("r1")?.task == b.taskOfLine("2026-10-03/L3"))
        // The merged task's name starts a new task when typed again.
        #expect(try b.namedTask(name: "Research", at: at("03:30:00")) != b.taskOfLine("2026-10-03/L2"))

        try b.undoAssignment(at: at("03:31:00"))
        #expect(try active(b, "L2", at: "03:31:00") == research)
        #expect(try active(b, "L3", at: "03:31:00") == draft)
        f = try flow(b, "03:31:00")
        #expect(f.tasks.map(\.id) == ["L2", "L3"] && f.assigned == nil)
        #expect(throws: DayBook.BookError.self) { try b.mergeTask("L2", into: "L2", at: at("03:32:00")) }
    }

    @Test func aDoneTaskOpensAgainFromTheDoneList() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:20:00")
        try b.startInterval(mode: .sprint, minutes: 10, task: "Daily planning", at: at("03:00:00"))
        try b.finishInterval(done: true, at: at("03:05:00"))
        #expect(try flow(b, "03:06:00").tasks.map(\.done) == [true])
        #expect(throws: DayBook.BookError.self) { try b.reopen("L9", at: at("03:06:00")) }
        try b.reopen("L1", at: at("03:06:00"))
        let f = try flow(b, "03:07:00")
        #expect(f.tasks.map(\.id) == ["L1"] && f.tasks[0].done == false && abs(f.tasks[0].totalS - 300) < 1)
        #expect(try b.task(try #require(try b.taskOfLine("2026-10-03/L1")))?.doneAt == nil)
        #expect(throws: DayBook.BookError.self) { try b.reopen("L1", at: at("03:08:00")) }   // it is open
    }

    /// Every command the engine answers is one the collector's socket passes on.
    @Test func theTaskCommandsReachTheEngineThroughTheSocketsList() throws {
        let env = try TestEnv()
        let b = try book(env)
        let runner = DayRunner(collector: env.collector, book: b)
        try typing(b, "03:00:00", "03:10:00")
        try prompt(env, b, "s1", title: "Desk", at: "03:00:00")
        try b.openLine(name: "App", at: at("03:01:00"))
        #expect(DayRunner.commands.contains("task") && DayRunner.commands.contains("line"))
        for request in [["cmd": "task", "action": "assign", "session": "L1", "line": "L2"],
                        ["cmd": "task", "action": "undo"], ["cmd": "task", "action": "settle"],
                        ["cmd": "task", "action": "assign", "session": "s1", "line": "L2", "folder": true],
                        ["cmd": "task", "action": "unassign", "session": "s1"]] as [[String: Any]] {
            let reply = runner.command(request, now: at("03:02:00"))
            #expect(reply["error"] == nil, "\(request): \(reply)")
        }
        #expect(runner.command(["cmd": "task", "action": "nonsense"], now: at("03:02:00"))["error"] != nil)
    }
}

struct NewTaskWithoutAnInterval {
    /// A name entered in Preparation is a task at once, with no time on it; a session
    /// assigned to it brings its time, and the same name again is the same task.
    @Test func anAddedTaskIsOnTheListBeforeAnyInterval() throws {
        let env = try TestEnv()
        let b = try book(env)
        let runner = DayRunner(collector: env.collector, book: b)
        try typing(b, "03:00:00", "03:20:00")
        try prompt(env, b, "s1", title: "Desk", at: "03:00:00")                     // L1
        let reply = runner.command(["cmd": "task", "action": "new", "name": " Live column "], now: at("03:05:00"))
        #expect(reply["line"] as? String == "L2")
        var f = try flow(b, "03:06:00")
        #expect(f.tasks.map(\.name) == ["Desk", "Live column"] && f.tasks[1].totalS == 0 && f.tasks[1].kind == "named")
        #expect(f.interval == nil)
        #expect(try active(b, "L1", at: "03:06:00") > 0)                            // the session keeps its time

        #expect(runner.command(["cmd": "task", "action": "new", "name": "live column"], now: at("03:07:00"))["line"] as? String == "L2")
        #expect(runner.command(["cmd": "task", "action": "new", "name": "  "], now: at("03:07:00"))["error"] != nil)

        try b.assign(session: "s1", to: "L2", at: at("03:08:00"))
        f = try flow(b, "03:09:00")
        #expect(f.tasks.map(\.id) == ["L2"] && f.tasks[0].members.map(\.session) == ["s1"] && f.tasks[0].totalS > 0)
    }
}
