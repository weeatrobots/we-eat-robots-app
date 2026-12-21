import Foundation
import Testing
@testable import WERCore

// Backlog 046: the desktop app sends prompts of its own into typed chats (a side
// session's opening brief, turns it injects), with the sdk origin of a `claude -p` run.
// A session a person typed into is never headless.

private func human(_ uuid: String, _ ts: String, cwd: URL) -> [String: Any] {
    ["type": "user", "uuid": uuid, "timestamp": "2026-10-03T\(ts)Z", "cwd": cwd.path, "turnOrigin": "human",
     "origin": ["kind": "human"], "message": ["content": "SECRET PROMPT"]]
}

private func sdk(_ uuid: String, _ ts: String, cwd: URL) -> [String: Any] {
    ["type": "user", "uuid": uuid, "timestamp": "2026-10-03T\(ts)Z", "cwd": cwd.path, "turnOrigin": "sdk",
     "promptSource": "sdk", "message": ["content": "BRIEF"]]
}

private func headless(_ env: TestEnv, _ sid: String) -> Int? {
    try? env.store.rows("SELECT headless FROM session WHERE id = ?", [.text(sid)]).first?["headless"] as? Int
}

private func known(_ env: TestEnv, _ sid: String) throws {
    try env.store.run("""
        INSERT INTO session(id, config_dir, cwd, entrypoint, first_seen, provenance) VALUES (?,?,?,'claude-desktop','x','registry')
        """, [.text(sid), .text(env.personal.path), .text(env.repo.path)])
    env.collector.trustFolders(of: env.repo.path, session: sid)
}

struct HeadlessMark {
    @Test func aChatOpenedByABriefAndTypedIntoIsNotHeadless() throws {
        let env = try TestEnv()
        for sid in ["D", "H", "L"] { try known(env, sid) }
        // D: a side session the app opened with a brief, then typed into, then a turn the app injected.
        try env.writeTranscript("D", cwd: env.repo, records: [
            sdk("d0", "10:00:00.000", cwd: env.repo), human("d1", "10:01:00.000", cwd: env.repo),
            sdk("d2", "10:02:00.000", cwd: env.repo)])
        // H: a headless run and nothing typed.
        try env.writeTranscript("H", cwd: env.repo, records: [sdk("h0", "10:00:00.000", cwd: env.repo)])
        // L: a brief first; the person types only in a later read.
        try env.writeTranscript("L", cwd: env.repo, records: [sdk("l0", "10:00:00.000", cwd: env.repo)])
        env.collector.syncTranscripts(["D", "H", "L"])
        #expect(headless(env, "D") == 0)
        #expect(headless(env, "H") == 1)
        #expect(headless(env, "L") == 1)
        try env.writeTranscript("L", cwd: env.repo, records: [
            sdk("l0", "10:00:00.000", cwd: env.repo), human("l1", "10:05:00.000", cwd: env.repo)])
        env.collector.syncTranscripts(["L"])
        #expect(headless(env, "L") == 0)
        #expect(env.count("SELECT count(*) FROM prompt WHERE kind = 'human'") == 2)
    }

    /// The shown chat and the latest-prompt rule both find a typed chat the app opened
    /// with a brief.
    @Test func aTypedChatOpenedByABriefIsTheSessionInFront() throws {
        let env = try TestEnv()
        try known(env, "D")
        try env.store.run("INSERT INTO registry(pid, session_id, bridge, seen_at, host_bundle) VALUES (10,'D',0,'x',?)",
                          [.text(DesktopShown.bundleId)])
        try env.writeTranscript("D", cwd: env.repo, records: [
            sdk("d0", "10:00:00.000", cwd: env.repo), human("d1", "10:01:00.000", cwd: env.repo)])
        env.collector.syncTranscripts(["D"])
        let b = try DayBook(store: env.store, paths: env.paths, now: Clock.parse("2026-10-03T09:00:00Z")!)
        let runner = DayRunner(collector: env.collector, book: b)
        try runner.recordFocus(frontmost: DesktopShown.bundleId, now: Clock.parse("2026-10-03T10:02:00Z")!)
        runner.desktopShown = { .init(session: "D", shownAt: Clock.parse("2026-10-03T10:03:00Z")!) }
        try runner.recordFocus(frontmost: DesktopShown.bundleId, now: Clock.parse("2026-10-03T10:04:00Z")!)
        let rows = try env.store.rows("SELECT session_id, resolution FROM focus ORDER BY id")
        #expect(rows.map { "\($0["session_id"] as? String ?? "-") \($0["resolution"] as? String ?? "")" }
                == ["D latest_prompt", "D desktop_shown"])
    }
}

struct SchemaSevenMigration {
    /// A schema 6 store is backed up, its typed sessions lose the headless mark, a
    /// headless run keeps it, and restoring the backup is the way back.
    @Test func typedSessionsLoseTheMarkAndTheBackupRestoresIt() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("mig7-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("store.sqlite")
        do {
            let old = try Store(url: url)
            try old.exec("""
                INSERT INTO session(id, entrypoint, headless, first_seen, provenance) VALUES
                    ('typed', 'claude-desktop', 1, 'x', 'hook'), ('run', 'sdk-cli', 1, 'x', 'hook'),
                    ('plain', 'cli', 0, 'x', 'hook');
                INSERT INTO prompt(uuid, session_id, ts, kind, provenance) VALUES
                    ('p1', 'typed', '2026-10-03T10:00:00.000Z', 'human', 'hook'),
                    ('p2', 'run', '2026-10-03T10:00:00.000Z', 'task', 'hook');
                PRAGMA user_version = 6;
                """)
        }
        let store = try Store(url: url)
        #expect((try store.rows("PRAGMA user_version")).first?["user_version"] as? Int == Store.schemaVersion)
        let marks = { (s: Store) in
            try s.rows("SELECT id, headless FROM session ORDER BY id").map { "\($0["id"]!):\($0["headless"]!)" }
        }
        #expect(try marks(store) == ["plain:0", "run:1", "typed:0"])
        let backups = try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("backups").path)
        #expect(backups.count == 1 && backups[0].hasPrefix("store-schema6-"))
        let copy = try Store(url: dir.appendingPathComponent("backups").appendingPathComponent(backups[0]), readOnly: true)
        #expect((try copy.rows("PRAGMA user_version")).first?["user_version"] as? Int == 6)
        #expect(try marks(copy) == ["plain:0", "run:1", "typed:1"])
    }
}

/// The schema 7 step on a copy of the live store, and the way back. It runs only when
/// `WER_HEADLESS_COPY` names a throwaway folder holding `store.sqlite` (a copy of a
/// schema 6 store, never the live file) and `pristine.sqlite` (the same copy, untouched):
///
///     WER_HEADLESS_COPY=/path/to/folder swift test --filter LiveStoreHeadless
struct LiveStoreHeadless {
    static var folder: URL? {
        ProcessInfo.processInfo.environment["WER_HEADLESS_COPY"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
    }

    func table(_ s: Store, _ sql: String) throws -> [String] {
        try s.rows(sql).map { r in r.keys.sorted().map { "\($0)=\(r[$0] ?? "nil")" }.joined(separator: " ") }
    }

    @Test(.enabled(if: LiveStoreHeadless.folder != nil))
    func onlyTheMarksOfTypedSessionsChangeAndTheBackupRestoresThem() throws {
        let dir = try #require(Self.folder)
        let pristine = try Store(url: dir.appendingPathComponent("pristine.sqlite"), readOnly: true)
        let typedMarked = """
            SELECT count(*) AS n FROM session s WHERE headless = 1
            AND EXISTS (SELECT 1 FROM prompt p WHERE p.session_id = s.id AND p.kind = 'human')
            """
        let before = try pristine.rows(typedMarked).first?["n"] as? Int ?? 0
        let headlessBefore = try pristine.rows("SELECT count(*) AS n FROM session WHERE headless = 1").first?["n"] as? Int ?? 0

        let store = try Store(url: dir.appendingPathComponent("store.sqlite"))
        #expect(try store.rows(typedMarked).first?["n"] as? Int == 0)
        #expect(try store.rows("SELECT count(*) AS n FROM session WHERE headless = 1").first?["n"] as? Int == headlessBefore - before)
        // Nothing else in the session table moved; the other tables are the same.
        let others = "SELECT id, config_dir, cwd, entrypoint, title, branch, first_seen, provenance FROM session ORDER BY id"
        #expect(try table(store, others) == table(pristine, others))
        for t in ["prompt", "event", "focus", "day", "line", "line_action", "task", "task_source"] {
            #expect(try table(store, "SELECT count(*) AS n FROM \(t)") == table(pristine, "SELECT count(*) AS n FROM \(t)"))
        }
        print("schema 7: \(before) typed sessions lose the headless mark, \(headlessBefore - before) headless sessions keep it")

        // The way back: the backup is the store as it was.
        let backups = try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("backups").path)
            .filter { $0.hasPrefix("store-schema6-") }
        #expect(backups.count == 1)
        let copy = try Store(url: dir.appendingPathComponent("backups").appendingPathComponent(backups[0]), readOnly: true)
        #expect(try copy.rows("PRAGMA integrity_check").first?["integrity_check"] as? String == "ok")
        #expect(try copy.rows(typedMarked).first?["n"] as? Int == before)
        #expect(try table(copy, "SELECT id, headless FROM session ORDER BY id") == table(pristine, "SELECT id, headless FROM session ORDER BY id"))
    }
}
