import Foundation
import Testing
@testable import WERCore

// Backlog 065, 011, 028, 049: the chat in front in Rex, a terminal and Codex, and the
// person's own turns told from the bots' (docs/plans/2026-11-19-hosts-and-bots.md).

private let bangkok = TimeZone(identifier: "Asia/Bangkok")!
private func at(_ s: String) -> Date { Clock.parse("2026-10-03T\(s)Z")! }
private func iso(_ s: String) -> String { Clock.iso(at(s)) }
private let early = Clock.parse("2026-10-01T00:00:00Z")!
private let claude = DesktopShown.bundleId
private let rex = RexShown.bundleId
private let codex = CodexDrafts.bundleId
private let terminal = "com.example.terminal"
private let browser = "com.example.browser"

private func obs(_ t: Double, _ bundle: String?, _ session: String?, _ resolution: String) -> FocusObservation {
    .init(at: t, bundleId: bundle, session: session, resolution: resolution)
}

struct WhoseAPromptIs {
    /// A prompt at second 100 in chat A of the desktop app, looked at from second 90.
    func judge(host: String? = claude, via: String? = nil, botApps: Set<String> = [], input: [Span] = [Span(60, 101)],
               _ focus: [FocusObservation]) -> String {
        PromptActor.judge(at: 100, session: "A", host: host, via: via, botApps: botApps, from: 90, focus: focus, input: SpanSet(input))
    }

    @Test func theChatInFrontWithInputIsThePersons() {
        #expect(judge([obs(0, claude, "A", FocusResolution.desktopShown)]) == PromptActor.own)
    }

    @Test func anotherAppInFrontMakesItABots() {
        #expect(judge([obs(0, browser, nil, FocusResolution.nonSessionApp)]) == PromptActor.bot)
    }

    @Test func noInputMakesItABots() {
        #expect(judge(input: [], [obs(0, claude, "A", FocusResolution.desktopShown)]) == PromptActor.bot)
        #expect(judge(input: [Span(10, 80)], [obs(0, claude, "A", FocusResolution.desktopShown)]) == PromptActor.bot)
    }

    @Test func theWindowReachesTenSecondsBack() {
        // The person left the chat five seconds before the record: still theirs.
        #expect(judge([obs(0, claude, "A", FocusResolution.desktopShown), obs(95, browser, nil, FocusResolution.nonSessionApp)])
                == PromptActor.own)
        // Twenty seconds before: a bot typed it while they were elsewhere.
        #expect(judge([obs(0, claude, "A", FocusResolution.desktopShown), obs(80, browser, nil, FocusResolution.nonSessionApp)])
                == PromptActor.bot)
    }

    /// The case: a typed-looking record in a chat of the desktop app while
    /// the app showed another chat.
    @Test func anotherChatShownMakesItABots() {
        #expect(judge([obs(0, claude, "B", FocusResolution.desktopShown)]) == PromptActor.bot)
        #expect(judge(host: rex, [obs(0, rex, "B", FocusResolution.rexFocus)]) == PromptActor.bot)
    }

    @Test func aSourceThatDoesNotKnowTheChatShownRulesNothingOut() {
        // A chat the store did not know yet, the latest prompt, a tab typed in earlier and
        // a Codex draft name a chat without knowing which one is on screen.
        #expect(judge([obs(0, claude, nil, FocusResolution.desktopShown)]) == PromptActor.own)
        #expect(judge([obs(0, claude, "B", FocusResolution.latestPrompt)]) == PromptActor.own)
        #expect(judge(host: terminal, [obs(0, terminal, "B", FocusResolution.ttyInput)]) == PromptActor.own)
        #expect(judge(host: codex, [obs(0, codex, "B", FocusResolution.codexDraft)]) == PromptActor.own)
    }

    @Test func aPhonePromptIsThePersonsAwayFromTheMac() {
        #expect(judge(via: "remote", [obs(0, browser, nil, FocusResolution.nonSessionApp)]) == PromptActor.remote)
    }

    @Test func aBotAppMakesEveryTurnABots() {
        let inFront = [obs(0, terminal, "A", FocusResolution.ttyInput)]
        #expect(judge(host: terminal, inFront) == PromptActor.own)
        #expect(judge(host: terminal, botApps: [terminal], inFront) == PromptActor.bot)
        #expect(judge(host: terminal, via: "remote", botApps: [terminal], inFront) == PromptActor.bot)
    }

    @Test func aChatWithNoHostIsNotInFrontOfAnyone() {
        #expect(judge(host: nil, [obs(0, claude, "A", FocusResolution.desktopShown)]) == PromptActor.bot)
    }
}

struct HostOfASession {
    @Test func aRexChatGetsRexAndItsBlock() {
        let h = Registry.host(environment: ["TERM_PROGRAM": "rex", "REX_BLOCK": "block:1"], tty: "/dev/ttys004")
        #expect(h == Registry.Host(bundle: rex, ref: "block:1", tty: "/dev/ttys004"))
    }

    @Test func anyOtherChatKeepsTheBundleItInherited() {
        #expect(Registry.host(environment: ["__CFBundleIdentifier": terminal, "TERM_PROGRAM": "ghostty"], tty: nil)
                == Registry.Host(bundle: terminal))
        #expect(Registry.host(environment: [:], tty: nil) == Registry.Host())
    }

    /// The test's own process has a host the same reader can read.
    @Test func theTerminalOfARunningProcessIsADeviceOrNothing() {
        let tty = Registry.tty(pid: Int(getpid()))
        #expect(tty == nil || tty!.hasPrefix("/dev/"))
    }

    @Test func aPidReusedByAnotherSessionInheritsNoPlace() throws {
        let env = try TestEnv()
        let a = RegistryEntry(pid: 7, sessionId: "A", status: nil, statusUpdatedAt: nil, entrypoint: "cli", kind: nil, bridge: false, cwd: nil)
        let b = RegistryEntry(pid: 7, sessionId: "B", status: nil, statusUpdatedAt: nil, entrypoint: "cli", kind: nil, bridge: false, cwd: nil)
        env.collector.upsertRegistry(a, host: rex, ref: "block:1", tty: "/dev/ttys001", at: "x")
        env.collector.upsertRegistry(a, host: nil, at: "x")
        #expect(try env.store.rows("SELECT host_ref, tty FROM registry").first?["host_ref"] as? String == "block:1")
        env.collector.upsertRegistry(b, host: nil, at: "x")
        let row = try #require(try env.store.rows("SELECT * FROM registry").first)
        #expect(row["host_bundle"] == nil && row["host_ref"] == nil && row["tty"] == nil)
    }
}

struct RexFocusedBlock {
    static let view = Data("""
        {"revision":27,"session_id":"session:1","active_window_id":"window:b","windows":[
          {"window_id":"window:a","focused_block_id":"block:a"},{"window_id":"window:b","focused_block_id":"block:b"}]}
        """.utf8)

    @Test func theActiveWindowsFocusedBlockIsTheOne() {
        #expect(RexShown.focusedBlock(Self.view) == "block:b")
        #expect(RexShown.focusedBlock(Data("{}".utf8)) == nil)
        #expect(RexShown.focusedBlock(Data("not json".utf8)) == nil)
        #expect(RexShown.sessionIds(Data(#"{"sessions":[{"session_id":"session:1","label":"x"}]}"#.utf8)) == ["session:1"])
    }

    @Test func oneWorkspaceIsAskedAndTheListIsKept() {
        let r = RexShown()
        var calls: [String] = []
        r.call = { args in
            calls.append(args.joined(separator: " "))
            return args.contains("session.list") ? Data(#"{"sessions":[{"session_id":"session:1"}]}"#.utf8) : Self.view
        }
        let t = at("02:00:00.000")
        #expect(r.focusedBlock(now: t) == "block:b")
        #expect(r.focusedBlock(now: t.addingTimeInterval(1)) == "block:b")
        #expect(calls == ["api call session.list", "api call -s session:1 session.view", "api call -s session:1 session.view"])
    }

    @Test func severalWorkspacesNeedTheOneTheAppShows() {
        let r = RexShown()
        r.call = { args in
            args.contains("session.list") ? Data(#"{"sessions":[{"session_id":"session:1"},{"session_id":"session:2"}]}"#.utf8)
                : (args.contains("session:2") ? Self.view : nil)
        }
        r.lastFocusedSession = { nil }
        #expect(r.focusedBlock(now: at("02:00:00.000")) == nil)
        r.lastFocusedSession = { "session:2" }
        #expect(r.focusedBlock(now: at("02:00:01.000")) == "block:b")
    }

    @Test func aSilentRexIsLeftAloneForAMinuteAndSaidOnce() {
        let r = RexShown()
        var asked = 0
        var said: [String] = []
        r.call = { _ in asked += 1; return nil }
        r.onChange = { said.append($0) }
        let t = at("02:00:00.000")
        for i in 0..<10 { #expect(r.focusedBlock(now: t.addingTimeInterval(Double(i))) == nil) }
        #expect(asked == 5 && said.count == 1)
        r.call = { args in args.contains("session.list") ? Data(#"{"sessions":[{"session_id":"session:1"}]}"#.utf8) : Self.view }
        #expect(r.focusedBlock(now: t.addingTimeInterval(30)) == nil)        // still inside the minute
        #expect(r.focusedBlock(now: t.addingTimeInterval(70)) == "block:b")
        #expect(said.count == 2)
    }
}

struct TypingInATerminalTab {
    @Test func theTabWhoseInputTimeMovesWithAKeyIsTypedIn() {
        var input = TerminalInput()
        var times = ["/dev/a": 10.0, "/dev/b": 10.0]
        let tabs = [(session: "A", tty: "/dev/a"), (session: "B", tty: "/dev/b")]
        #expect(input.typed(tabs: tabs, keyDown: true) { times[$0] } == nil)          // the baseline
        times["/dev/b"] = 11
        #expect(input.typed(tabs: tabs, keyDown: true) { times[$0] } == "B")
        #expect(input.typed(tabs: tabs, keyDown: true) { times[$0] } == nil)          // nothing moved
    }

    /// A focus report reaches a tab as input: a click moves both tabs' times with no key,
    /// and a keyboard switch moves both with one.
    @Test func focusReportsAreNotTyping() {
        var input = TerminalInput()
        var times = ["/dev/a": 10.0, "/dev/b": 10.0]
        let tabs = [(session: "A", tty: "/dev/a"), (session: "B", tty: "/dev/b")]
        _ = input.typed(tabs: tabs, keyDown: false) { times[$0] }
        times["/dev/a"] = 11
        #expect(input.typed(tabs: tabs, keyDown: false) { times[$0] } == nil)         // no key: not typing
        times = ["/dev/a": 12, "/dev/b": 12]
        #expect(input.typed(tabs: tabs, keyDown: true) { times[$0] } == nil)          // two tabs: not typing
    }

    @Test func aTabThatLeftIsForgotten() {
        var input = TerminalInput()
        _ = input.typed(tabs: [(session: "A", tty: "/dev/a")], keyDown: true) { _ in 10 }
        _ = input.typed(tabs: [], keyDown: true) { _ in 10 }
        #expect(input.typed(tabs: [(session: "A", tty: "/dev/a")], keyDown: true) { _ in 99 } == nil)   // a new baseline
    }
}

struct CodexDraftNamesTheThread {
    func state(_ drafts: [String: String]) -> Data {
        var d: [String: Any] = [:]
        for (k, v) in drafts { d[k] = ["prompt": ["document": ["content": v]]] }
        return try! JSONSerialization.data(withJSONObject: ["electron-persisted-atom-state": ["composer-prompt-drafts-v2": d]])
    }

    func write(_ url: URL, _ data: Data, second: Int) throws {
        try data.write(to: url)
        try FileManager.default.setAttributes([.modificationDate: at("02:00:00.000").addingTimeInterval(Double(second))], ofItemAtPath: url.path)
    }

    @Test func aChangedDraftNamesItsThreadAndKeepsNoText() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("codex-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("state.json")
        let drafts = CodexDrafts(path: url)
        #expect(drafts.typed() == nil)                                                 // no file
        try write(url, state(["local:T1": "", "client-new-thread:x": ""]), second: 0)
        #expect(drafts.typed() == nil)                                                 // the baseline
        try write(url, state(["local:T1": "a secret", "client-new-thread:x": "a secret"]), second: 2)
        let typed = try #require(drafts.typed())
        #expect(typed.thread == "T1" && typed.at == at("02:00:02.000"))
        #expect(drafts.typed() == nil)                                                 // the file did not change
        // Two drafts changed in one write: no single thread to name.
        try write(url, state(["local:T1": "", "local:T2": "x"]), second: 4)
        #expect(drafts.typed() == nil)
        // A file caught mid-write is read again when it is whole.
        try write(url, Data("{\"electron-persisted".utf8), second: 6)
        #expect(drafts.typed() == nil)
        try write(url, state(["local:T1": "", "local:T2": "xy"]), second: 8)
        #expect(drafts.typed()?.thread == "T2")
        // Away from Codex and back: the first read is a baseline again.
        drafts.reset()
        try write(url, state(["local:T1": "z", "local:T2": "xy"]), second: 10)
        #expect(drafts.typed() == nil)
        // Only hashes are held.
        #expect(drafts.hashes?.keys.sorted() == ["T1", "T2"])
    }
}

/// A Codex home with a thread table and rollouts, as the Codex app keeps them.
private final class CodexHome {
    let home: URL
    let db: Store

    init() throws {
        home = URL(fileURLWithPath: Scope.canonicalCase(NSTemporaryDirectory())).appendingPathComponent("codex-home-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        db = try Store(foreignForTests: home.appendingPathComponent("state_5.sqlite"))
        try db.exec("""
            CREATE TABLE threads(id TEXT PRIMARY KEY, rollout_path TEXT NOT NULL, cwd TEXT NOT NULL, source TEXT NOT NULL,
                title TEXT NOT NULL, first_user_message TEXT NOT NULL DEFAULT '', preview TEXT NOT NULL DEFAULT '', name TEXT,
                updated_at_ms INTEGER);
            """)
    }

    deinit { try? FileManager.default.removeItem(at: home) }

    func rollout(_ thread: String) -> URL { home.appendingPathComponent("rollout-\(thread).jsonl") }

    func thread(_ id: String, cwd: String, source: String = "vscode", name: String? = "Thread name", updated: String) throws {
        try db.run("""
            INSERT OR REPLACE INTO threads(id, rollout_path, cwd, source, title, first_user_message, preview, name, updated_at_ms)
            VALUES (?,?,?,?,?,?,?,?,?)
            """, [.text(id), .text(rollout(id).path), .text(cwd), .text(source), .text("SECRET first words"),
                  .text("SECRET first words of the person"), .text("SECRET preview"), .text(name),
                  .int(Int(at(updated).timeIntervalSince1970 * 1000))])
    }

    func append(_ thread: String, _ lines: [String]) throws {
        let url = rollout(thread)
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        let h = try FileHandle(forWritingTo: url)
        defer { try? h.close() }
        try h.seekToEnd()
        try h.write(contentsOf: Data(lines.map { $0 + "\n" }.joined().utf8))
    }

    static func started(_ turn: String, _ t: String, _ trigger: String) -> String {
        #"{"timestamp":"\#(iso(t))","type":"event_msg","payload":{"type":"task_started","turn_id":"\#(turn)","started_at":1,"turn_attribution":{"turn_trigger":"\#(trigger)","turn_id":"\#(turn)"}}}"#
    }
    static func complete(_ turn: String, _ t: String) -> String {
        #"{"timestamp":"\#(iso(t))","type":"event_msg","payload":{"type":"task_complete","turn_id":"\#(turn)","last_agent_message":"SECRET the agent's last words"}}"#
    }
    static func message(_ t: String) -> String {
        #"{"timestamp":"\#(iso(t))","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"SECRET a prompt that mentions task_started in its words"}]}}"#
    }
}

private extension Store {
    /// A plain database file for a test's stand-in of another program's store.
    convenience init(foreignForTests url: URL) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        try self.init(url: url, readOnly: false)
    }
}

struct CodexThreadsAndTurns {
    func everyText(_ store: Store) throws -> String {
        var out = ""
        for t in try store.rows("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'") {
            for r in try store.rows("SELECT * FROM \"\(t["name"] as! String)\"") { out += r.values.map { "\($0)" }.joined(separator: " ") + "\n" }
        }
        return out
    }

    @Test func aRenamedThreadTakesItsNewNameThoughCodexLeftItsTimeAlone() throws {
        let env = try TestEnv()
        let cx = try CodexHome()
        try cx.thread("T1", cwd: env.repo.path, name: "Old name", updated: "02:10:00.000")
        try cx.thread("T9", cwd: env.repo.path, name: "Never seen", updated: "00:10:00.000")   // before `since`: not known
        let source = CodexSource(home: cx.home)
        _ = source.sync(store: env.store, scope: env.scope, since: at("01:00:00.000"), now: at("02:10:00.000"))
        #expect(try env.store.rows("SELECT title FROM session WHERE id = 'T1'").first?["title"] as? String == "Old name")
        // Codex renames the thread without moving updated_at_ms.
        try cx.db.run("UPDATE threads SET name = 'New name' WHERE id = 'T1'")
        _ = source.sync(store: env.store, scope: env.scope, since: at("01:00:00.000"), now: at("02:11:00.000"))
        #expect(try env.store.rows("SELECT title FROM session WHERE id = 'T1'").first?["title"] as? String == "New name")
        #expect(env.count("SELECT count(*) FROM session WHERE id = 'T9'") == 0)
        // A name that repeats the first message, or no name, leaves the stored one.
        try cx.db.run("UPDATE threads SET name = 'SECRET first' WHERE id = 'T1'")
        _ = source.sync(store: env.store, scope: env.scope, since: at("01:00:00.000"), now: at("02:12:00.000"))
        try cx.db.run("UPDATE threads SET name = NULL WHERE id = 'T1'")
        _ = source.sync(store: env.store, scope: env.scope, since: at("01:00:00.000"), now: at("02:13:00.000"))
        #expect(try env.store.rows("SELECT title FROM session WHERE id = 'T1'").first?["title"] as? String == "New name")
    }

    @Test func threadsBecomeSessionsAndTurnsSayHowTheyStarted() throws {
        let env = try TestEnv()
        let cx = try CodexHome()
        try cx.thread("T1", cwd: env.repo.path, updated: "02:10:00.000")
        try cx.thread("T2", cwd: env.deny.path, updated: "02:10:00.000")                       // a denied folder
        try cx.thread("T3", cwd: env.repo.path, source: "exec", name: nil, updated: "02:10:00.000")
        try cx.thread("T4", cwd: env.repo.path, source: #"{"subagent":{"other":"guardian"}}"#, updated: "02:10:00.000")
        try cx.thread("T5", cwd: env.repo.path, name: "SECRET first", updated: "02:10:00.000") // a name that repeats the first message
        try cx.append("T1", [
            CodexHome.started("old", "00:30:00.000", "composer"),                              // before `since`
            CodexHome.started("u1", "02:00:00.000", "composer"), CodexHome.message("02:00:01.000"),
            CodexHome.complete("u1", "02:01:00.000"),
            CodexHome.started("u2", "02:02:00.000", "automation_heartbeat_scheduled"), CodexHome.complete("u2", "02:03:00.000"),
            CodexHome.started("u3", "02:04:00.000", "remote_ios"), CodexHome.complete("u3", "02:05:00.000"),
            CodexHome.started("u4", "02:06:00.000", "app_tool_send_message"),
            CodexHome.started("u5", "02:07:00.000", "composer"),                               // no end yet
        ])
        try cx.append("T2", [CodexHome.started("d1", "02:00:00.000", "composer")])
        try cx.append("T3", [CodexHome.started("e1", "02:00:00.000", "composer")])
        try cx.append("T5", [CodexHome.started("n1", "02:00:00.000", "composer")])

        let source = CodexSource(home: cx.home)
        #expect(source.sync(store: env.store, scope: env.scope, since: at("01:00:00.000"), now: at("02:10:00.000")).isEmpty)

        // Sessions: the thread in scope, with Codex's name; never the denied one or a subagent.
        let sessions = try env.store.rows("SELECT id, tool, title, headless, entrypoint FROM session ORDER BY id")
        #expect(sessions.map { $0["id"] as? String } == ["T1", "T3", "T5"])
        #expect(sessions[0]["tool"] as? String == "codex" && sessions[0]["title"] as? String == "Thread name")
        #expect(sessions[1]["headless"] as? Int == 1 && sessions[1]["title"] == nil)
        #expect(sessions[2]["title"] == nil)

        // Turns, each with its trigger; one left open by the next one's start ends there.
        let turns = try env.store.rows("SELECT id, trigger, start_at, end_at FROM turn WHERE session_id = 'T1' ORDER BY start_at")
        #expect(turns.map { $0["id"] as? String } == ["u1", "u2", "u3", "u4", "u5"])
        #expect(turns[0]["end_at"] as? String == iso("02:01:00.000"))
        #expect(turns[3]["end_at"] as? String == iso("02:07:00.000"))
        #expect(turns[4]["end_at"] == nil)

        // Prompts: only the turns a person started; the phone's is marked remote.
        let prompts = try env.store.rows("SELECT uuid, via, kind, provenance, actor FROM prompt WHERE session_id = 'T1' ORDER BY ts")
        #expect(prompts.map { $0["uuid"] as? String } == ["u1", "u3", "u5"])
        #expect(prompts[0]["via"] == nil && prompts[1]["via"] as? String == "remote" && prompts[0]["actor"] == nil)

        // None of the person's or the agent's words reached the store.
        #expect(try !everyText(env.store).contains("SECRET"))

        // The rollout grows: only the new lines are read, and the open turn ends.
        try cx.append("T1", [CodexHome.complete("u5", "02:12:00.000"), CodexHome.started("u6", "02:13:00.000", "goal")])
        #expect(source.sync(store: env.store, scope: env.scope, since: at("01:00:00.000"), now: at("02:14:00.000")).isEmpty)
        let after = try env.store.rows("SELECT id, end_at, last_at FROM turn WHERE session_id = 'T1' ORDER BY start_at")
        #expect(after.count == 6 && after[4]["end_at"] as? String == iso("02:12:00.000"))
        #expect(after[5]["end_at"] == nil && after[5]["last_at"] as? String == iso("02:14:00.000"))
        #expect(try env.store.rows("SELECT count(*) AS n FROM prompt WHERE session_id = 'T1'").first?["n"] as? Int == 3)
    }

    /// A rollout of hundreds of megabytes is read from near its end the first time.
    @Test func theFirstReadOfALongRolloutStartsNearItsEnd() throws {
        let env = try TestEnv()
        let cx = try CodexHome()
        try cx.thread("T1", cwd: env.repo.path, updated: "02:10:00.000")
        try cx.append("T1", [CodexHome.started("far", "02:00:00.000", "composer")])
        let filler = String(repeating: "x", count: 1024 * 1024)
        for _ in 0..<9 { try cx.append("T1", [#"{"timestamp":"t","type":"response_item","payload":{"text":"\#(filler)"}}"#]) }
        try cx.append("T1", [CodexHome.started("near", "02:05:00.000", "composer")])
        CodexSource(home: cx.home).sync(store: env.store, scope: env.scope, since: at("01:00:00.000"), now: at("02:10:00.000"))
        #expect(try env.store.rows("SELECT id FROM turn").map { $0["id"] as? String } == ["near"])
        let size = try FileManager.default.attributesOfItem(atPath: cx.rollout("T1").path)[.size] as? Int
        #expect(try env.store.rows("SELECT offset FROM cursor").first?["offset"] as? Int == size)
    }

    @Test func howATurnStartedDecidesWhoseItIs() {
        #expect(CodexSource.typed("composer") == (true, nil))
        #expect(CodexSource.typed("remote_ios") == (true, "remote"))
        for bot in ["automation_heartbeat_scheduled", "app_tool_send_message", "guardian_review", "goal",
                    "send_user_message_async_question", "resume_interrupted_task", "something_new"] {
            #expect(CodexSource.typed(bot).human == false)
        }
        #expect(CodexSource.typed(nil).human == false)
    }
}

/// A book whose prompts are judged (the rule applies from before the test's times),
/// with chats A and B in the desktop app, R1 and R2 in Rex, G in a terminal, and the
/// Codex thread C.
private struct World {
    let env: TestEnv
    let book: DayBook
    let runner: DayRunner

    init(settings: [String: Any]? = nil) throws {
        env = try TestEnv()
        if let settings { try JSONSerialization.data(withJSONObject: settings).write(to: env.paths.settings) }
        for (pid, sid, host, ref, tty) in [(10, "A", claude, nil, nil), (20, "B", claude, nil, nil),
                                           (30, "R1", rex, "block:1", "/dev/r1"), (40, "R2", rex, "block:2", "/dev/r2"),
                                           (50, "G", terminal, nil, "/dev/g")] as [(Int, String, String, String?, String?)] {
            try env.store.run("""
                INSERT INTO session(id, config_dir, cwd, entrypoint, title, first_seen, provenance) VALUES (?,?,?,'cli',?,'x','registry')
                """, [.text(sid), .text(env.personal.path), .text(env.repo.path), .text("Chat \(sid)")])
            try env.store.run("INSERT INTO registry(pid, session_id, bridge, seen_at, host_bundle, host_ref, tty) VALUES (?,?,0,'x',?,?,?)",
                              [.int(pid), .text(sid), .text(host), .text(ref), .text(tty)])
        }
        try env.store.run("""
            INSERT INTO session(id, cwd, entrypoint, title, first_seen, provenance, tool) VALUES ('C',?,'codex-vscode','Thread C','x','codex','codex')
            """, [.text(env.repo.path)])
        book = try DayBook(store: env.store, paths: env.paths, now: early)
        book.timeZone = { bangkok }
        // This suite tests rules of Days counted in tasks, which earlier Days keep.
        book.newDayUnit = .tasks
        book.actorSince = early
        runner = DayRunner(collector: env.collector, book: book)
    }

    func prompt(_ uuid: String, _ session: String, _ t: String, via: String? = nil, actor: String? = nil) throws {
        try env.store.run("INSERT INTO prompt(uuid, session_id, ts, kind, provenance, via, actor) VALUES (?,?,?,'human','hook',?,?)",
                          [.text(uuid), .text(session), .text(iso(t)), .text(via), .text(actor)])
    }

    func input(_ t: String) throws {
        try book.recordSample(now: at(t), idleAny: 0, idleKey: 0, locked: false, displayAsleep: false)
    }

    func actor(_ uuid: String) throws -> String? {
        try env.store.rows("SELECT actor FROM prompt WHERE uuid = ?", [.text(uuid)]).first?["actor"] as? String
    }

    func outcome(_ uuid: String) throws -> String? {
        try env.store.rows("SELECT outcome FROM day_prompt WHERE uuid = ?", [.text(uuid)]).first?["outcome"] as? String
    }

    func focusRows() throws -> [String] {
        try env.store.rows("SELECT at, session_id, resolution FROM focus ORDER BY id").map {
            "\(String(($0["at"] as? String ?? "").dropFirst(11).prefix(8))) \($0["session_id"] as? String ?? "-") \($0["resolution"] as? String ?? "")"
        }
    }

    func lines() throws -> [String] {
        try env.store.rows("SELECT l.id, a.session_id FROM line l JOIN line_action a ON a.line_id = l.id AND a.kind = 'attach' ORDER BY l.n")
            .map { "\(DayExport.shortId($0["id"] as? String ?? "")) \($0["session_id"] as? String ?? "")" }
    }
}

struct PromptsUnderTheRule {
    @Test func aPromptInTheChatInFrontOpensItsTask() throws {
        let w = try World()
        try w.input("02:00:00.000")
        try w.book.recordFocus(at: at("02:00:00.000"), bundleId: claude, session: "A", resolution: FocusResolution.desktopShown)
        try w.prompt("p1", "A", "02:00:05.000")
        try w.input("02:00:05.000")
        // Too fresh to judge: it waits, and nothing is attached.
        try w.runner.attachPending(now: at("02:00:07.000"))
        #expect(try w.actor("p1") == nil && w.outcome("p1") == nil)
        try w.runner.attachPending(now: at("02:00:11.000"))
        #expect(try w.actor("p1") == PromptActor.own && w.outcome("p1") == "opened")
        #expect(try w.lines() == ["L1 A"])
    }

    /// The lane case: an agent's command record in chat B while the person was in chat A.
    @Test func aBotsPromptOpensNoTaskAndNoLane() throws {
        let w = try World()
        try w.input("02:00:00.000")
        try w.book.recordFocus(at: at("02:00:00.000"), bundleId: claude, session: "A", resolution: FocusResolution.desktopShown)
        try w.prompt("p1", "A", "02:00:05.000")
        try w.prompt("p2", "B", "02:00:15.000")
        try w.input("02:00:15.000")
        try w.runner.attachPending(now: at("02:01:00.000"))
        #expect(try w.actor("p2") == PromptActor.bot && w.outcome("p2") == "bot")
        #expect(try w.lines() == ["L1 A"])
    }

    @Test func aBotsPromptOpensNoDay() throws {
        let w = try World()
        try w.prompt("p1", "G", "02:00:05.000")                 // nobody at the keyboard, the terminal not in front
        try w.runner.attachPending(now: at("02:01:00.000"))
        #expect(try w.actor("p1") == PromptActor.bot)
        #expect(try w.book.days().isEmpty)
    }

    @Test func aPhonePromptKeepsTheChatThePersonsAndMovesNoFocus() throws {
        let w = try World()
        try w.prompt("p1", "G", "02:00:05.000", via: "remote")
        try w.runner.attachPending(now: at("02:01:00.000"))
        #expect(try w.actor("p1") == PromptActor.remote && w.outcome("p1") == "opened")
        #expect(try w.lines() == ["L1 G"])
        // The terminal comes to the front: the phone's prompt did not make G the chat in front.
        try w.runner.recordFocus(frontmost: terminal, now: at("02:02:00.000"))
        #expect(try w.focusRows() == ["02:02:00 - latest_prompt"])
    }

    @Test func aPromptInABotAppIsABotsHoweverItLooks() throws {
        let w = try World(settings: ["bot_apps": [terminal]])
        try w.input("02:00:00.000")
        try w.book.recordFocus(at: at("02:00:00.000"), bundleId: terminal, session: "G", resolution: FocusResolution.ttyInput)
        try w.prompt("p1", "G", "02:00:05.000")
        try w.runner.attachPending(now: at("02:01:00.000"))
        #expect(try w.actor("p1") == PromptActor.bot)
        #expect(try w.lines().isEmpty)
    }

    @Test func aQueuedPromptLooksBackToTheTurnItWaitedBehind() throws {
        let w = try World()
        try w.input("02:00:00.000")
        try w.book.recordFocus(at: at("02:00:00.000"), bundleId: terminal, session: "G", resolution: FocusResolution.ttyInput)
        try w.prompt("p1", "G", "02:00:05.000", actor: PromptActor.own)
        try w.input("02:00:30.000")                             // the queued prompt is typed here
        try w.book.recordFocus(at: at("02:01:00.000"), bundleId: browser, session: nil, resolution: FocusResolution.nonSessionApp)
        try w.prompt("p2", "G", "02:05:00.000", via: "queued")  // delivered when the turn ended
        try w.prompt("p3", "G", "02:05:01.000")                 // the same moment, not queued
        try w.book.judgePrompts(now: at("02:06:00.000"), botApps: [])
        #expect(try w.actor("p2") == PromptActor.own)
        #expect(try w.actor("p3") == PromptActor.bot)
    }

    @Test func aPromptFromBeforeTheRuleIsThePersonsUnjudged() throws {
        let w = try World()
        w.book.actorSince = at("03:00:00.000")
        try w.prompt("p1", "G", "02:00:05.000")
        try w.runner.attachPending(now: at("02:01:00.000"))
        #expect(try w.actor("p1") == nil && w.outcome("p1") == "opened")
    }

    /// A Day opened under the earlier rule keeps it: every typed prompt of a Claude
    /// chat attaches, judged a bot's or not, and a Codex thread's prompt does not.
    @Test func aDayUnderTheEarlierRuleTakesTheRecordsWord() throws {
        let w = try World(settings: ["policy": ["actors": "record"]])
        try w.prompt("p1", "G", "02:00:05.000")
        try w.prompt("p2", "C", "02:00:06.000")
        try w.runner.attachPending(now: at("02:01:00.000"))
        #expect(try w.book.currentDay()?.policy.actors == .record)
        #expect(try w.actor("p1") == PromptActor.bot)            // judged, and not asked
        #expect(try w.outcome("p1") == "opened" && w.outcome("p2") == "other_tool")
        #expect(try w.lines() == ["L1 G"])
    }
}

struct TheChatInFront {
    @Test func rexNamesTheChatInItsFocusedBlock() throws {
        let w = try World()
        var block: String? = "block:1"
        var asked = 0
        w.runner.rexShown = { _ in asked += 1; return block }
        try w.runner.recordFocus(frontmost: rex, now: at("02:00:00.000"))
        block = "block:2"
        try w.runner.recordFocus(frontmost: rex, now: at("02:00:05.000"))
        block = "block:9"                                         // a tab that holds no chat
        try w.runner.recordFocus(frontmost: rex, now: at("02:00:10.000"))
        try w.runner.recordFocus(frontmost: browser, now: at("02:00:15.000"))
        #expect(asked == 3)
        #expect(try w.focusRows() == ["02:00:00 R1 rex_focus", "02:00:05 R2 rex_focus", "02:00:10 - rex_focus",
                                      "02:00:15 - non_session_app"])
    }

    @Test func aSilentRexFallsBackToTypingAndTheLatestPrompt() throws {
        let w = try World()
        w.runner.rexShown = { _ in nil }
        var times = ["/dev/r1": 10.0, "/dev/r2": 10.0]
        w.runner.ttyInputTime = { times[$0] }
        try w.prompt("p1", "R1", "01:00:00.000", actor: PromptActor.own)
        try w.runner.recordFocus(frontmost: rex, now: at("02:00:00.000"), keyDown: true)
        times["/dev/r2"] = 11
        try w.runner.recordFocus(frontmost: rex, now: at("02:00:01.000"), keyDown: true)
        // A prompt typed into R1 after the keys in R2 takes the front back.
        try w.prompt("p2", "R1", "02:00:20.000", actor: PromptActor.own)
        try w.runner.recordFocus(frontmost: rex, now: at("02:00:21.000"))
        #expect(try w.focusRows() == ["02:00:00 R1 latest_prompt", "02:00:01 R2 tty_input", "02:00:21 R1 latest_prompt"])
    }

    @Test func aBotsPromptDoesNotMoveTheChatInFront() throws {
        let w = try World()
        try w.prompt("p1", "G", "01:00:00.000", actor: PromptActor.bot)
        try w.prompt("p2", "G", "01:00:01.000")                   // not judged yet
        try w.runner.recordFocus(frontmost: terminal, now: at("02:00:00.000"))
        #expect(try w.focusRows() == ["02:00:00 - latest_prompt"])
    }

    @Test func aBotAppHasNoChatInFront() throws {
        let w = try World(settings: ["bot_apps": [terminal, browser]])
        try w.prompt("p1", "G", "01:00:00.000", actor: PromptActor.own)
        try w.runner.recordFocus(frontmost: terminal, now: at("02:00:00.000"))
        try w.runner.recordFocus(frontmost: browser, now: at("02:00:05.000"))
        try w.runner.recordFocus(frontmost: claude, now: at("02:00:10.000"))
        #expect(try w.focusRows() == ["02:00:00 - bot_app", "02:00:05 - bot_app", "02:00:10 - latest_prompt"])
    }

    @Test func codexFollowsTheDraftAndElseTheLatestTypedTurn() throws {
        let w = try World()
        try w.env.store.run("INSERT INTO session(id, cwd, first_seen, provenance, tool) VALUES ('C2', ?, 'x', 'codex', 'codex')",
                            [.text(w.env.repo.path)])
        try w.prompt("p1", "C", "01:59:00.000", actor: PromptActor.own)
        var typed: (thread: String, at: Date)?
        var left = 0
        w.runner.codexTyped = { typed }
        w.runner.codexLeft = { left += 1 }
        try w.runner.recordFocus(frontmost: codex, now: at("02:00:00.000"))
        typed = ("C2", at("02:00:08.000"))                        // the state file was written two seconds before it was seen
        try w.runner.recordFocus(frontmost: codex, now: at("02:00:10.000"))
        typed = ("unknown-thread", at("02:00:12.000"))
        try w.runner.recordFocus(frontmost: codex, now: at("02:00:14.000"))
        typed = nil
        try w.runner.recordFocus(frontmost: browser, now: at("02:00:20.000"))
        #expect(left == 1)
        #expect(try w.focusRows() == ["02:00:00 C latest_prompt", "02:00:08 C2 codex_draft", "02:00:20 - non_session_app"])
    }
}

struct TimeUnderTheNewSources {
    private let base = 1_791_097_200.0
    private func s(_ t: Double) -> Double { base + t }

    func ledger(focus: [FocusObservation], prompts: [LedgerInput.TypedPrompt]) -> DayLedger {
        let actions: [LineAction] = [
            .init(at: s(-500), kind: .open, line: "L1"), .init(at: s(-500), kind: .attach, line: "L1", session: "A"),
            .init(at: s(-400), kind: .open, line: "L2"), .init(at: s(-400), kind: .attach, line: "L2", session: "R"),
        ]
        var presence = PresenceObservations()
        presence.input = [Span(s(-600), s(600))]
        return Ledger.compute(.init(window: Span(s(-600), s(600)), policy: DayPolicy(), actions: actions, focus: focus, presence: presence,
                                    intervals: [.init(span: Span(s(0), s(600)), line: "L1")], prompts: prompts))
    }

    func seconds(_ l: DayLedger, _ line: String?) -> Double {
        SpanSet(l.intervals.filter { $0.line == line }.map { Span($0.start, $0.end) }).clipped(to: Span(s(0), s(600))).total.rounded()
    }

    /// In an interval, time in an app the person gave to the bots is no task's.
    @Test func aBotAppInFrontCountsTowardNoTask() {
        let l = ledger(focus: [obs(s(-600), claude, "A", FocusResolution.desktopShown), obs(s(100), browser, nil, FocusResolution.botApp),
                               obs(s(300), claude, "A", FocusResolution.desktopShown)], prompts: [])
        #expect(seconds(l, "L1") == 400)
        // Another app that hosts no session keeps counting toward the interval's task.
        let other = ledger(focus: [obs(s(-600), claude, "A", FocusResolution.desktopShown),
                                   obs(s(100), browser, nil, FocusResolution.nonSessionApp)], prompts: [])
        #expect(seconds(other, "L1") == 600)
    }

    /// A visit to a Rex chat counts from the click once a prompt follows in it, or once
    /// it lasts ten seconds (backlog 100).
    @Test func aRexChatsTaskTakesTheVisitFromTheClick() {
        let focus = [obs(s(-600), claude, "A", FocusResolution.desktopShown), obs(s(100), rex, "R", FocusResolution.rexFocus),
                     obs(s(400), claude, "A", FocusResolution.desktopShown)]
        #expect(seconds(ledger(focus: focus, prompts: []), "L2") == 300)                             // read, typed nothing
        let glance = [obs(s(-600), claude, "A", FocusResolution.desktopShown), obs(s(100), rex, "R", FocusResolution.rexFocus),
                      obs(s(106), claude, "A", FocusResolution.desktopShown)]
        #expect(seconds(ledger(focus: glance, prompts: []), "L2") == 0)                              // a glance
        let l = ledger(focus: focus, prompts: [.init(at: s(250), session: "R")])
        #expect(seconds(l, "L2") == 300 && seconds(l, "L1") == 300)
    }
}

struct BotTime {
    private func event(_ w: World, _ kind: String, _ session: String, _ t: String) throws {
        try w.env.store.run("INSERT INTO event(id, ts, kind, session_id, provenance, received_at) VALUES (?,?,?,?,'hook','x')",
                            [.text(UUID().uuidString), .text(iso(t)), .text(kind), .text(session)])
    }

    @Test func botTimeIsSplitByWhoStartedTheTurnAndCodexCounts() throws {
        let w = try World()
        try w.env.store.run("INSERT INTO session(id, cwd, entrypoint, headless, first_seen, provenance) VALUES ('H', ?, 'sdk-cli', 1, 'x', 'hook')",
                            [.text(w.env.repo.path)])
        var t = at("02:00:00.000")
        while t <= at("03:00:00.000") {
            try w.book.recordSample(now: t, idleAny: 0, idleKey: 0, locked: false, displayAsleep: false)
            t = t.addingTimeInterval(30)
        }
        // The person's turn in A: ten minutes. A bot's prompt into B: five. A script's run: twenty.
        try w.prompt("p1", "A", "02:10:00.000", actor: PromptActor.own)
        try event(w, "UserPromptSubmit", "A", "02:10:00.500"); try event(w, "Stop", "A", "02:20:00.500")
        try w.prompt("p2", "B", "02:10:00.000", actor: PromptActor.bot)
        try event(w, "UserPromptSubmit", "B", "02:10:00.200"); try event(w, "Stop", "B", "02:15:00.200")
        try event(w, "UserPromptSubmit", "H", "02:30:00.000"); try event(w, "Stop", "H", "02:50:00.000")
        // Codex: a typed turn of four minutes, a scheduled one of six, and one still running.
        try w.prompt("c1", "C", "02:20:00.000", actor: PromptActor.own)
        for (id, start, end, trigger) in [("c1", "02:20:00.000", "02:24:00.000", "composer"),
                                          ("c2", "02:40:00.000", "02:46:00.000", "automation_heartbeat_scheduled"),
                                          ("c3", "02:58:00.000", nil, "automation_heartbeat_scheduled")] as [(String, String, String?, String)] {
            try w.env.store.run("INSERT INTO turn(id, session_id, start_at, end_at, last_at, trigger) VALUES (?,'C',?,?,?,?)",
                                [.text(id), .text(iso(start)), .text(end.map(iso)), .text(iso(end ?? "02:59:30.000")), .text(trigger)])
        }
        try w.book.handlePrompts { _ in [] }
        let flow = try #require(try w.book.strip(now: at("03:00:00.000")).flow)
        #expect(abs((flow.today.botStartedS ?? 0) - (600 + 240)) < 1)
        #expect(abs((flow.today.botAloneS ?? 0) - (300 + 1200 + 360 + 120)) < 1)
        #expect(flow.bots.running == 1)                           // the Codex turn still in progress
        // B was driven only by a bot: it is no chat to assign, and opened no task.
        #expect(!flow.idle.contains { $0.session == "B" })
        #expect(flow.idle.contains { $0.session == "R1" })
        #expect(flow.tasks.flatMap(\.members).map(\.session).sorted() == ["A", "C"])
    }

    @Test func aCodexTurnWhoseRolloutWentQuietEndsAtItsLastWrite() throws {
        let w = try World()
        try w.env.store.run("INSERT INTO turn(id, session_id, start_at, end_at, last_at, trigger) VALUES ('c1','C',?,NULL,?,'composer')",
                            [.text(iso("02:00:00.000")), .text(iso("02:10:00.000"))])
        let spans = try w.book.agentSpansBySession(from: iso("01:00:00.000"), to: iso("03:00:00.000"))
        #expect(spans["C"] == [Span(at("02:00:00.000").timeIntervalSince1970, at("02:10:00.000").timeIntervalSince1970)])
    }
}

struct SettingsAndRecords {
    @Test func botAppsAreAListOfBundleIdsAndEmptyByDefault() throws {
        let env = try TestEnv()
        #expect(try Settings.load(env.paths).botApps.isEmpty)
        try JSONSerialization.data(withJSONObject: ["bot_apps": ["com.example.one", "", "com.example.two"]]).write(to: env.paths.settings)
        #expect(try Settings.load(env.paths).botApps == ["com.example.one", "com.example.two"])
        try JSONSerialization.data(withJSONObject: ["bot_apps": "com.example.one"]).write(to: env.paths.settings)
        #expect(throws: DayBook.BookError.self) { try Settings.load(env.paths) }
    }

    @Test func aStoredDayWithoutTheRuleKeepsTheEarlierOne() throws {
        let stored = try JSONDecoder().decode(DayPolicy.self, from: Data(#"{"attribution":"interval_first"}"#.utf8))
        #expect(stored.actors == .record)
        #expect(DayPolicy().actors == .front)
        // A settings file that names no rule means the current one.
        let env = try TestEnv()
        try JSONSerialization.data(withJSONObject: ["policy": ["release_hour": 5]]).write(to: env.paths.settings)
        #expect(try Settings.load(env.paths).policy.actors == .front)
        // A new Day stores its rule, so it reads back as it was opened.
        let policy = try JSONDecoder().decode(DayPolicy.self, from: JSONEncoder().encode(DayPolicy()))
        #expect(policy.actors == .front)
    }

    @Test func aRecordSaysWhenItCameFromThePhoneOrWaitedInTheQueue() {
        func record(_ extra: [String: Any]) -> TranscriptRecord {
            TranscriptRecord(["type": "user", "origin": ["kind": "human"]].merging(extra) { $1 })
        }
        #expect(record(["clientPlatform": "desktop_app", "promptSource": "sdk"]).via == nil)
        #expect(record(["clientPlatform": "ios"]).via == "remote")
        #expect(record(["promptSource": "queued"]).via == "queued")
        #expect(record(["promptSource": "typed"]).via == nil)
    }

    @Test func aTranscriptPromptKeepsHowItArrived() throws {
        let env = try TestEnv()
        try env.store.run("INSERT INTO session(id, config_dir, cwd, first_seen, provenance) VALUES ('S', ?, ?, 'x', 'hook')",
                          [.text(env.personal.path), .text(env.repo.path)])
        func human(_ uuid: String, _ t: String, _ extra: [String: Any]) -> [String: Any] {
            ["type": "user", "uuid": uuid, "timestamp": iso(t), "origin": ["kind": "human"], "cwd": env.repo.path].merging(extra) { $1 }
        }
        try env.writeTranscript("S", cwd: env.repo, records: [
            human("u1", "02:00:00.000", ["clientPlatform": "ios"]), human("u2", "02:01:00.000", ["clientPlatform": "desktop_app"])])
        env.collector.trustFolders(of: env.repo.path, session: "S")
        env.collector.syncTranscripts(["S"])
        let rows = try env.store.rows("SELECT uuid, via FROM prompt ORDER BY ts")
        #expect(rows.map { "\($0["uuid"] as? String ?? "") \($0["via"] as? String ?? "-")" } == ["u1 remote", "u2 -"])
    }
}

struct SchemaEightMigration {
    /// A schema 7 store is backed up and gains the columns and the turn table; its rows
    /// stay as they were, its prompts stay unjudged, and the backup is the way back.
    @Test func theStoreGainsTheColumnsAndTheBackupRestoresIt() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("mig8-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("store.sqlite")
        do {
            let old = try Store(url: url)
            try old.exec("""
                ALTER TABLE prompt DROP COLUMN actor; ALTER TABLE prompt DROP COLUMN via;
                ALTER TABLE registry DROP COLUMN host_ref; ALTER TABLE registry DROP COLUMN tty;
                ALTER TABLE session DROP COLUMN tool; DROP TABLE turn; DELETE FROM meta WHERE key = 'actor_since';
                INSERT INTO session(id, entrypoint, first_seen, provenance) VALUES ('S', 'cli', 'x', 'hook');
                INSERT INTO prompt(uuid, session_id, ts, kind, provenance) VALUES ('p1', 'S', '2026-10-03T10:00:00.000Z', 'human', 'hook');
                INSERT INTO registry(pid, session_id, bridge, seen_at, host_bundle) VALUES (1, 'S', 0, 'x', 'com.example.terminal');
                PRAGMA user_version = 7;
                """)
        }
        let before = Date()
        let store = try Store(url: url)
        #expect((try store.rows("PRAGMA user_version")).first?["user_version"] as? Int == Store.schemaVersion)
        func columns(_ s: Store, _ table: String) throws -> Set<String> {
            Set(try s.rows("PRAGMA table_info(\(table))").compactMap { $0["name"] as? String })
        }
        #expect(try columns(store, "prompt").isSuperset(of: ["actor", "via"]))
        #expect(try columns(store, "registry").isSuperset(of: ["host_ref", "tty"]))
        #expect(try columns(store, "session").contains("tool") && !columns(store, "turn").isEmpty)
        let prompt = try #require(try store.rows("SELECT * FROM prompt").first)
        #expect(prompt["actor"] == nil && prompt["via"] == nil)
        // The rule starts at the migration: the earlier prompt is never judged.
        let book = try DayBook(store: store, paths: Paths(base: dir), now: before)
        #expect(book.actorSince >= before.addingTimeInterval(-1) && book.actorSince <= Date())
        try book.judgePrompts(now: Date(), botApps: [])
        #expect(try store.rows("SELECT actor FROM prompt").first?["actor"] == nil)
        // Opening it again changes nothing and makes no second backup.
        _ = try Store(url: url)
        #expect(try DayBook(store: store, paths: Paths(base: dir)).actorSince == book.actorSince)
        let backups = try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("backups").path)
        #expect(backups.count == 1 && backups[0].hasPrefix("store-schema7-"))
        let copy = try Store(url: dir.appendingPathComponent("backups").appendingPathComponent(backups[0]), readOnly: true)
        #expect((try copy.rows("PRAGMA user_version")).first?["user_version"] as? Int == 7)
        #expect(try !columns(copy, "prompt").contains("actor") && columns(copy, "turn").isEmpty)
        #expect(try copy.rows("SELECT count(*) AS n FROM prompt").first?["n"] as? Int == 1)
    }
}

/// The schema 8 step on a copy of the live store, and the way back. It runs only when
/// `WER_HOSTS_COPY` names a throwaway folder holding `store.sqlite` (a copy of a schema
/// 7 store, never the live file), `pristine.sqlite` (the same copy, untouched), and
/// `exports/` (copies of the released Days' exports):
///
///     WER_HOSTS_COPY=/path/to/folder swift test --filter LiveStoreHosts
struct LiveStoreHosts {
    static var folder: URL? {
        ProcessInfo.processInfo.environment["WER_HOSTS_COPY"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
    }

    func table(_ s: Store, _ sql: String) throws -> [String] {
        try s.rows(sql).map { r in r.keys.sorted().map { "\($0)=\(r[$0] ?? "nil")" }.joined(separator: " ") }
    }

    @Test(.enabled(if: LiveStoreHosts.folder != nil))
    func earlierDaysComputeAsTheyDidAndTheBackupRestoresTheStore() throws {
        let dir = try #require(Self.folder)
        let pristine = try Store(url: dir.appendingPathComponent("pristine.sqlite"), readOnly: true)
        #expect((try pristine.rows("PRAGMA user_version")).first?["user_version"] as? Int == 7)
        let store = try Store(url: dir.appendingPathComponent("store.sqlite"))
        #expect((try store.rows("PRAGMA user_version")).first?["user_version"] as? Int == Store.schemaVersion)

        // No row was added, removed or changed in what the earlier Days compute from.
        for t in ["prompt", "event", "focus", "day", "line", "line_action", "task", "task_source", "interval", "presence_span",
                  "session", "registry", "day_prompt"] {
            #expect(try table(store, "SELECT count(*) AS n FROM \(t)") == table(pristine, "SELECT count(*) AS n FROM \(t)"))
        }
        let prompts = "SELECT uuid, session_id, ts, kind, prompt_id, claimed_event, provenance FROM prompt ORDER BY uuid"
        #expect(try table(store, prompts) == table(pristine, prompts))
        #expect(try store.rows("SELECT count(*) AS n FROM prompt WHERE actor IS NOT NULL OR via IS NOT NULL").first?["n"] as? Int == 0)
        #expect(try table(store, "SELECT id, policy FROM day ORDER BY id") == table(pristine, "SELECT id, policy FROM day ORDER BY id"))

        // Every released Day computes to the numbers its export holds, and reads under the earlier rule.
        let book = try DayBook(store: store, paths: Paths(base: dir), now: Date())
        var checked = 0
        for name in try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("exports").path).sorted()
        where name.hasSuffix(".json") {
            let export = try JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("exports/\(name)"))) as? [String: Any]
            guard let dayId = (export?["day"] as? [String: Any])?["id"] as? String, let d = try book.day(id: dayId),
                  let released = d.releasedAt else { continue }
            #expect(d.policy.actors == .record)
            let ledger = try book.ledger(d, now: released)
            for line in export?["lines"] as? [[String: Any]] ?? [] {
                let id = line["id"] as? String ?? "?"
                let stored = (line["active_s"] as? NSNumber)?.doubleValue ?? -1
                let now = ledger.lines.first { DayExport.shortId($0.id) == id }?.activeS ?? -2
                #expect(abs(stored - now) <= 1, "line \(id) of \(dayId): export \(stored), computed \(now)")
                checked += 1
            }
        }
        print("schema 8: \(checked) lines of released Days compute to their exports")
        #expect(checked > 0)

        // The Day open at the migration keeps the earlier rule to its release: nothing waits for a verdict in it.
        if let open = try book.currentDay() {
            #expect(open.policy.actors == .record)
            try book.judgePrompts(now: Date(), botApps: [])
            try book.handlePrompts { _ in [] }
            #expect(try book.strip(now: Date()).flow != nil)
        }

        // The way back: the backup is the store as it was.
        let backups = try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("backups").path)
            .filter { $0.hasPrefix("store-schema7-") }
        #expect(backups.count == 1)
        let copy = try Store(url: dir.appendingPathComponent("backups").appendingPathComponent(backups[0]), readOnly: true)
        #expect(try copy.rows("PRAGMA integrity_check").first?["integrity_check"] as? String == "ok")
        #expect((try copy.rows("PRAGMA user_version")).first?["user_version"] as? Int == 7)
        for t in ["prompt", "event", "focus", "day", "line", "line_action", "session", "registry", "meta"] {
            #expect(try table(copy, "SELECT * FROM \(t) ORDER BY 1, 2") == table(pristine, "SELECT * FROM \(t) ORDER BY 1, 2"))
        }
    }
}

// Backlog 065, 23 November: ChatGPT threads in the Codex app, from Codex's catalog and
// the send marks in its state file (docs/plans/2026-11-23-chatgpt-threads.md).

/// A Codex home with the catalog of ChatGPT threads and a state file, as the Codex app
/// keeps them on 23 November.
private final class ChatGPTHome {
    let home: URL
    let db: Store
    var state: URL { home.appendingPathComponent(".codex-global-state.json") }

    init() throws {
        home = URL(fileURLWithPath: Scope.canonicalCase(NSTemporaryDirectory())).appendingPathComponent("chatgpt-home-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: home.appendingPathComponent("sqlite"), withIntermediateDirectories: true)
        db = try Store(foreignForTests: home.appendingPathComponent("sqlite/codex.db"))
        try db.exec("""
            CREATE TABLE local_thread_catalog(host_id TEXT NOT NULL, thread_id TEXT NOT NULL, display_title TEXT NOT NULL,
                source_created_at REAL NOT NULL, source_updated_at REAL NOT NULL, cwd TEXT, source_kind TEXT NOT NULL,
                missing_candidate INTEGER NOT NULL DEFAULT 0, project_id TEXT, conversation_origin TEXT,
                PRIMARY KEY (host_id, thread_id));
            CREATE TABLE thread_timeline_ledger(host_id TEXT, thread_id TEXT, sequence INTEGER, record_id TEXT, payload_json TEXT);
            INSERT INTO thread_timeline_ledger VALUES ('chatgpt:a:u', 'X', 1, 'r', '{"text":"SECRET the conversation"}');
            """)
    }

    deinit { try? FileManager.default.removeItem(at: home) }

    func row(_ id: String, _ title: String, updated: String, project: String? = "g-p-1", kind: String = "chatgpt") throws {
        try db.run("""
            INSERT OR REPLACE INTO local_thread_catalog(host_id, thread_id, display_title, source_created_at, source_updated_at, cwd,
                source_kind, project_id, conversation_origin) VALUES ('chatgpt:a:u', ?, ?, ?, ?, NULL, ?, ?, 'tpp')
            """, [.text(id), .text(title), .double(at("01:00:00.000").timeIntervalSince1970), .double(at(updated).timeIntervalSince1970),
                  .text(kind), .text(project)])
    }

    /// The state file with the projects that back ChatGPT projects, the latest send per
    /// thread, and the ChatGPT drafts, written at `written`.
    func write(projects: [String: String], sends: [(thread: String, message: String, sent: String)],
               drafts: [String: String] = [:], written: String) throws {
        var local: [String: Any] = ["local-plain": ["id": "local-plain", "name": "plain", "rootPaths": ["/elsewhere"]]]
        for (project, root) in projects {
            local["local-\(project)"] = ["id": "local-\(project)", "name": "p", "rootPaths": [root],
                                         "chatGptBacking": ["accountId": "a", "userId": "u", "projectId": project]]
        }
        var tokens: [String: Any] = [:]
        for s in sends {
            let key = String(data: try JSONSerialization.data(withJSONObject: [#"["u","a"]"#, s.thread]), encoding: .utf8)!
            tokens[key] = ["expiresAtMs": (at(s.sent).timeIntervalSince1970 + 4 * 3600) * 1000, "promptMessageId": s.message,
                           "turnTraceId": "trace", "token": "SECRET token"]
        }
        var draftAtom: [String: Any] = [:]
        for (thread, text) in drafts {
            let key = String(data: try JSONSerialization.data(withJSONObject: ["u", "a", thread]), encoding: .utf8)!
            draftAtom[key] = ["homeConversationId": NSNull(), "prompt": text, "usedDictation": false]
        }
        let obj: [String: Any] = ["local-projects": local, "electron-owner-atoms:abc": ["chatgpt-conversation-resume-tokens-v1": tokens],
                                  "electron-persisted-atom-state": ["chatgpt-conversation-prompt-drafts-v2": draftAtom]]
        try JSONSerialization.data(withJSONObject: obj).write(to: state)
        try FileManager.default.setAttributes([.modificationDate: at(written)], ofItemAtPath: state.path)
    }
}

struct ChatGPTThreads {
    func everyText(_ store: Store) throws -> String { try CodexThreadsAndTurns().everyText(store) }

    /// A stored time within two milliseconds of `t`; the store's format truncates.
    func near(_ stored: Any?, _ t: String) -> Bool {
        guard let d = (stored as? String).flatMap(Clock.parse) else { return false }
        return abs(d.timeIntervalSince(at(t))) < 0.002
    }

    @Test func aSendFromThisMacIsATypedTurnThatTheCatalogEnds() throws {
        let env = try TestEnv()
        let g = try ChatGPTHome()
        let source = ChatGPTSource(home: g.home)
        let projects = ["g-p-1": env.repo.path, "g-p-2": env.deny.path]
        // A new chat: sent at 02:00:00.9, listed only once its first reply ends.
        try g.write(projects: projects, sends: [("X", "m1", "02:00:00.900")], written: "02:00:01.200")
        #expect(source.sync(store: env.store, scope: env.scope, since: at("01:30:00.000"), now: at("02:00:02.000")).isEmpty)
        #expect(env.count("SELECT count(*) FROM prompt") == 0 && env.count("SELECT count(*) FROM session") == 0)
        try g.row("X", "WER App Test", updated: "02:00:07.600")
        try g.row("D", "In a denied folder", updated: "02:00:07.000", project: "g-p-2")
        try g.row("Q", "Moved with no send from here", updated: "02:00:05.000")
        try g.row("O", "Before since", updated: "01:00:00.000")
        try g.row("L", "A local thread", updated: "02:00:05.000", kind: "vscode")
        source.sync(store: env.store, scope: env.scope, since: at("01:30:00.000"), now: at("02:00:09.000"))

        let sessions = try env.store.rows("SELECT id, tool, entrypoint, cwd, title, headless FROM session ORDER BY id")
        #expect(sessions.map { $0["id"] as? String } == ["Q", "X"])
        #expect(sessions[1]["tool"] as? String == "codex" && sessions[1]["entrypoint"] as? String == ChatGPTSource.entrypoint)
        #expect(sessions[1]["cwd"] as? String == env.repo.path && sessions[1]["title"] as? String == "WER App Test")
        // The send is a typed prompt at its moment; the catalog's move after it ended the turn.
        let prompts = try env.store.rows("SELECT uuid, session_id, ts, kind, via, actor FROM prompt")
        #expect(prompts.count == 1 && prompts[0]["uuid"] as? String == "m1" && near(prompts[0]["ts"], "02:00:00.900"))
        #expect(prompts[0]["kind"] as? String == "human" && prompts[0]["via"] == nil && prompts[0]["actor"] == nil)
        let turn = try #require(try env.store.rows("SELECT * FROM turn").first)
        #expect(near(turn["start_at"], "02:00:00.900") && near(turn["end_at"], "02:00:07.600"))
        #expect(turn["trigger"] as? String == ChatGPTSource.trigger)

        // The next send, read twice, opens one turn that runs until the row moves again.
        try g.write(projects: projects, sends: [("X", "m2", "02:01:00.300")], written: "02:01:00.500")
        source.sync(store: env.store, scope: env.scope, since: at("01:30:00.000"), now: at("02:01:02.000"))
        source.sync(store: env.store, scope: env.scope, since: at("01:30:00.000"), now: at("02:01:03.000"))
        #expect(env.count("SELECT count(*) FROM prompt") == 2)
        #expect(try env.store.rows("SELECT end_at FROM turn WHERE id = 'm2'").first?["end_at"] == nil)
        try g.row("X", "WER App Test", updated: "02:01:15.000")
        source.sync(store: env.store, scope: env.scope, since: at("01:30:00.000"), now: at("02:01:16.000"))
        #expect(near(try env.store.rows("SELECT end_at FROM turn WHERE id = 'm2'").first?["end_at"], "02:01:15.000"))

        // Archiving deletes the row: the thread is archived from the moment it was missed.
        try g.db.run("DELETE FROM local_thread_catalog WHERE thread_id = 'X'")
        source.sync(store: env.store, scope: env.scope, since: at("01:30:00.000"), now: at("02:02:00.000"))
        source.sync(store: env.store, scope: env.scope, since: at("01:30:00.000"), now: at("02:02:05.000"))
        #expect(source.archived() == ["X": at("02:02:00.000").timeIntervalSince1970])

        // Only ids, titles and times reached the store: no token, no conversation.
        #expect(try !everyText(env.store).contains("SECRET"))
    }

    @Test func aSendIsDatedByItsExpiryUnlessCodexLengthenedIt() throws {
        let sent = at("02:00:00.900").timeIntervalSince1970
        let key = #"["[\"u\",\"a\"]","X"]"#
        func state(expiresAt: Double) -> [String: Any] {
            ["electron-owner-atoms:abc": ["chatgpt-conversation-resume-tokens-v1": [key: ["expiresAtMs": expiresAt * 1000, "promptMessageId": "m"]]]]
        }
        #expect(ChatGPTSource.sends(state(expiresAt: sent + 4 * 3600), written: sent + 0.3) == [.init(thread: "X", message: "m", at: sent)])
        // An expiry eight hours ahead would date the send after the file was written: the write time bounds it.
        #expect(ChatGPTSource.sends(state(expiresAt: sent + 8 * 3600), written: sent + 0.3).first?.at == sent + 0.3)
    }

    @Test func typingInAChatGPTThreadNamesItAndANewChatNamesNone() throws {
        let g = try ChatGPTHome()
        let drafts = CodexDrafts(path: g.state)
        try g.write(projects: [:], sends: [], drafts: ["new-conversation": ""], written: "02:00:00.000")
        #expect(drafts.typed() == nil)                                                 // the baseline
        try g.write(projects: [:], sends: [], drafts: ["new-conversation": "SECRET a new chat"], written: "02:00:02.000")
        #expect(drafts.typed() == nil)                                                 // no thread yet
        try g.write(projects: [:], sends: [], drafts: ["new-conversation": "SECRET a new chat", "X": "SECRET"], written: "02:00:04.000")
        #expect(drafts.typed()?.thread == "X")
        #expect(drafts.hashes?.keys.sorted() == ["X"])
    }

    /// A manual test, steps 3 and 4: a send with ChatGPT in front opens a lane, and so
    /// does one sent a moment before the person switched away while the reply ran.
    @Test func aSendWithChatGPTInFrontOpensALaneAndAMoveWithNoSendDoesNot() throws {
        let w = try World()
        let g = try ChatGPTHome()
        let source = ChatGPTSource(home: g.home)
        let projects = ["g-p-1": w.env.repo.path]
        try w.book.recordFocus(at: at("02:00:40.000"), bundleId: codex, session: nil, resolution: FocusResolution.latestPrompt)
        try w.input("02:00:44.000")
        try w.input("02:00:46.000")
        try g.row("X", "WER App Test", updated: "02:00:40.000")
        try g.write(projects: projects, sends: [("X", "m2", "02:00:48.800")], written: "02:00:49.300")
        source.sync(store: w.env.store, scope: w.env.scope, since: early, now: at("02:00:50.000"))
        try w.runner.attachPending(now: at("02:01:00.000"))
        #expect(try w.actor("m2") == PromptActor.own && w.outcome("m2") == "opened")
        #expect(try w.lines() == ["L1 X"])

        // Step 4: sent at 02:01:16.5, the mark at 02:01:20.3, the desktop app in front from 02:01:17.
        try w.input("02:01:14.000")
        try w.input("02:01:16.000")
        try w.book.recordFocus(at: at("02:01:17.000"), bundleId: claude, session: "A", resolution: FocusResolution.desktopShown)
        try g.write(projects: projects, sends: [("X", "m3", "02:01:20.300")], written: "02:01:20.800")
        source.sync(store: w.env.store, scope: w.env.scope, since: early, now: at("02:01:21.000"))
        try g.row("X", "WER App Test", updated: "02:01:31.200")                        // the reply ends, the person elsewhere
        source.sync(store: w.env.store, scope: w.env.scope, since: early, now: at("02:01:32.000"))
        try w.runner.attachPending(now: at("02:01:40.000"))
        #expect(try w.actor("m3") == PromptActor.own)

        // The row moves again with no send from this Mac: no prompt, nothing opened.
        try g.row("X", "WER App Test", updated: "02:05:00.000")
        source.sync(store: w.env.store, scope: w.env.scope, since: early, now: at("02:05:01.000"))
        #expect(w.env.count("SELECT count(*) FROM prompt WHERE session_id = 'X'") == 2)
        // A send with another app in front and no input is a bot's.
        try g.write(projects: projects, sends: [("X", "m4", "02:10:00.000")], written: "02:10:00.400")
        source.sync(store: w.env.store, scope: w.env.scope, since: early, now: at("02:10:01.000"))
        try w.runner.attachPending(now: at("02:10:10.000"))
        #expect(try w.actor("m4") == PromptActor.bot)
        #expect(try w.lines() == ["L1 X"])
    }
}
