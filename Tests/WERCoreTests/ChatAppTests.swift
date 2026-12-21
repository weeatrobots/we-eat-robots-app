import Foundation
import Testing
@testable import WERCore

// Backlog 081: each chat in the payload carries the app it runs in, so the island can
// draw that app's icon beside the chat's name.

private let bangkok = TimeZone(identifier: "Asia/Bangkok")!
private func at(_ s: String) -> Date { Clock.parse("2026-10-03T\(s).000Z")! }
private let early = Clock.parse("2026-10-01T00:00:00Z")!
private let claude = "com.anthropic.claudefordesktop"
private let botGhostty = "com.example.terminal.bot"

private func book(_ env: TestEnv) throws -> DayBook {
    let b = try DayBook(store: env.store, paths: env.paths, now: early)
    b.timeZone = { bangkok }
    // These suites test the task rules, which Days opened before sessions first keep.
    b.newDayUnit = .tasks
    return b
}

private func typing(_ b: DayBook, _ a: String, _ e: String) throws {
    var t = at(a)
    while t <= at(e) {
        try b.recordSample(now: t, idleAny: 0, idleKey: 0, locked: false, displayAsleep: false)
        t = t.addingTimeInterval(30)
    }
}

/// A chat as the collector stores it, with a typed prompt; `front` records the desktop
/// app in front on it from that instant.
private func session(_ env: TestEnv, _ id: String, title: String) throws {
    try env.store.run("""
        INSERT OR IGNORE INTO session(id, config_dir, cwd, entrypoint, title, title_source, first_seen, provenance)
        VALUES (?,?,?,'cli',?,'hook',?,'hook')
        """, [.text(id), .text(env.personal.path), .text(env.repo.path), .text(title), .text(Clock.iso(early))])
}

private func prompt(_ env: TestEnv, _ b: DayBook, _ id: String, title: String, at t: String, front: String? = claude) throws {
    try session(env, id, title: title)
    try env.store.run("INSERT INTO prompt(uuid, session_id, ts, kind, provenance) VALUES (?,?,?,'human','hook')",
                      [.text(UUID().uuidString), .text(id), .text(Clock.iso(at(t)))])
    try b.handlePrompts { _ in [] }
    if let front { try b.recordFocus(at: at(t), bundleId: front, session: id, resolution: FocusResolution.latestPrompt) }
}

private func host(_ env: TestEnv, _ id: String, _ bundle: String, pid: Int) throws {
    try env.store.run("INSERT INTO registry(pid, session_id, bridge, seen_at, host_bundle) VALUES (?,?,0,?,?)",
                      [.int(pid), .text(id), .text(Clock.iso(early)), .text(bundle)])
}

private func flow(_ b: DayBook, _ t: String) throws -> Flow { try #require(try b.strip(now: at(t)).flow) }

struct ChatApps {
    /// The host the registry saw wins, then Codex for a Codex thread, then the app that was
    /// in front on the chat; a chat with none of the three has no app.
    @Test func eachChatCarriesItsApp() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:20:00")
        try prompt(env, b, "ghost", title: "Acme marina widget", at: "03:00:10")          // L1
        try host(env, "ghost", botGhostty, pid: 4101)
        try prompt(env, b, "codex", title: "Marina widget Acme", at: "03:00:40")           // L2
        try env.store.run("UPDATE session SET tool = ? WHERE id = 'codex'", [.text(CodexSource.tool)])
        try prompt(env, b, "desk", title: "Desk", at: "03:01:10")                            // L3, only the focus knows it
        try prompt(env, b, "blind", title: "Unknown", at: "03:01:40", front: nil)            // L4, nothing knows it
        let f = try flow(b, "03:02:00")
        let apps = Dictionary(uniqueKeysWithValues: f.tasks.filter { $0.kind == "session" }.map { ($0.name, $0.app) })
        #expect(apps["Acme marina widget"] == botGhostty)
        #expect(apps["Marina widget Acme"] == CodexDrafts.bundleId)
        #expect(apps["Desk"] == claude)
        #expect(apps["Unknown"] == .some(nil))
        let members = Dictionary(uniqueKeysWithValues: f.tasks.flatMap(\.members).map { ($0.session, $0.app) })
        #expect(members["ghost"] == botGhostty && members["codex"] == CodexDrafts.bundleId && members["desk"] == claude)
        #expect(members["blind"] == .some(nil))
    }

    /// A chat assigned to a named task keeps its app as a member; the named task has none.
    @Test func aNamedTaskHasNoAppAndItsMembersDo() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:10:00")
        try prompt(env, b, "ghost", title: "Acme marina widget", at: "03:00:10")
        try host(env, "ghost", botGhostty, pid: 4101)
        try b.openLine(name: "Acme", at: at("03:01:00"))
        try b.assign(session: "ghost", to: "L2", at: at("03:01:00"))
        let task = try #require(try flow(b, "03:02:00").tasks.first { $0.name == "Acme" })
        #expect(task.kind == "named" && task.app == nil && task.members.map(\.app) == [botGhostty])
    }

    /// An unassigned chat's lane in an interval carries its app; a named task's lane none.
    @Test func aChatsLaneCarriesItsApp() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:20:00")
        try prompt(env, b, "codex", title: "Marina widget Acme", at: "03:00:10")
        try env.store.run("UPDATE session SET tool = ? WHERE id = 'codex'", [.text(CodexSource.tool)])
        try b.openLine(name: "Research", at: at("03:00:30"))
        try b.startInterval(mode: .sprint, minutes: 10, task: "App", at: at("03:01:00"))
        try prompt(env, b, "codex", title: "Marina widget Acme", at: "03:03:00")
        try b.recordFocus(at: at("03:05:00"), bundleId: "browser", session: nil, resolution: FocusResolution.nonSessionApp)
        let iv = try #require(try flow(b, "03:06:00").interval)
        let lane = try #require(iv.lanes.first { $0.kind == "session" })
        #expect(lane.session == "codex" && lane.app == CodexDrafts.bundleId)
    }

    /// An open chat with no prompt today carries its host as well.
    @Test func anIdleChatCarriesItsApp() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:05:00")
        try session(env, "idle1", title: "Tide notes")
        try host(env, "idle1", "com.superlogical.rex", pid: 4242)
        try b.openLine(name: "App", at: at("03:01:00"))
        let f = try flow(b, "03:02:00")
        #expect(f.idle.map(\.session) == ["idle1"] && f.idle[0].app == "com.superlogical.rex")
    }

    /// A chat from an earlier Day that the task search finds carries its app.
    @Test func anEarlierChatCarriesItsApp() throws {
        let env = try TestEnv()
        let b = try book(env)
        try session(env, "old", title: "Marina widget Acme")
        try env.store.run("UPDATE session SET tool = ? WHERE id = 'old'", [.text(CodexSource.tool)])
        try env.store.run("INSERT INTO prompt(uuid, session_id, ts, kind, provenance) VALUES (?,?,?,'human','hook')",
                          [.text(UUID().uuidString), .text("old"), .text(Clock.iso(early))])
        let chats = try b.earlier(day: "2026-10-03", now: at("03:00:00").timeIntervalSince1970, known: [])
        #expect(chats.first { $0.session == "old" }?.app == CodexDrafts.bundleId)
    }

    /// The registry's latest host is the one: a chat resumed in another app moves with it.
    @Test func theLatestHostWins() throws {
        let env = try TestEnv()
        let b = try book(env)
        try session(env, "s", title: "Moved")
        try env.store.run("INSERT INTO registry(pid, session_id, bridge, seen_at, host_bundle, gone_at) VALUES (1, 's', 0, ?, ?, ?)",
                          [.text(Clock.iso(early)), .text(claude), .text(Clock.iso(early))])
        try env.store.run("INSERT INTO registry(pid, session_id, bridge, seen_at, host_bundle) VALUES (2, 's', 0, ?, ?)",
                          [.text(Clock.iso(early.addingTimeInterval(60))), .text(botGhostty)])
        #expect(try b.chatApp("s", at: 0) == botGhostty)
        #expect(try b.readChatApp("s") == botGhostty)
    }

    /// A payload without the field, from a collector that predates it, reads with no app;
    /// one with it keeps it through a round trip.
    @Test func thePayloadFieldIsOptional() throws {
        let old = #"{"session":"s","title":"T","total_s":0,"open":true}"#
        #expect(try JSONDecoder().decode(Flow.Member.self, from: Data(old.utf8)).app == nil)
        let lane = Flow.Lane(line: "L1", name: "T", kind: "session", session: "s", totalS: 1, spans: [], app: botGhostty)
        let back = try JSONDecoder().decode(Flow.Lane.self, from: JSONEncoder().encode(lane))
        #expect(back.app == botGhostty)
        let json = try #require(String(data: JSONEncoder().encode(lane), encoding: .utf8))
        #expect(json.contains(#""app":"com.example.terminal.bot""#))
        let row = Flow.TaskRow(id: "L1", name: "T", emoji: "", totalS: 0, done: false, busy: false, sessions: 0, spans: [],
                               busySpans: [], kind: "session", app: CodexDrafts.bundleId)
        #expect(try JSONDecoder().decode(Flow.TaskRow.self, from: JSONEncoder().encode(row)).app == CodexDrafts.bundleId)
        let earlier = Flow.Earlier(kind: "session", name: "T", session: "s", at: 0, app: claude)
        #expect(try JSONDecoder().decode(Flow.Earlier.self, from: JSONEncoder().encode(earlier)).app == claude)
    }
}
