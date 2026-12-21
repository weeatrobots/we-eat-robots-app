import Foundation
import SQLite3

/// The collector's SQLite store. Every instant is a UTC ISO 8601 string.
/// It holds metadata only: ids, timestamps, enums, folders and titles of in-scope
/// sessions; never prompt, reply or tool content.
public final class Store {
    let db: OpaquePointer

    public enum StoreError: Error, CustomStringConvertible {
        case sqlite(String)
        public var description: String { if case .sqlite(let m) = self { return m }; return "" }
    }

    public static let schema = """
    PRAGMA journal_mode=WAL;
    CREATE TABLE IF NOT EXISTS event(
        id TEXT PRIMARY KEY, ts TEXT NOT NULL, kind TEXT NOT NULL, session_id TEXT, pid INTEGER,
        source TEXT, reason TEXT, notification_type TEXT, agent_id TEXT, entrypoint TEXT,
        permission_mode TEXT, cwd TEXT, process_start TEXT, prompt_id TEXT, claimed_by TEXT,
        provenance TEXT NOT NULL, received_at TEXT NOT NULL);
    CREATE INDEX IF NOT EXISTS event_session ON event(session_id, ts);
    CREATE INDEX IF NOT EXISTS event_ts ON event(ts);
    CREATE TABLE IF NOT EXISTS session(
        id TEXT PRIMARY KEY, config_dir TEXT, cwd TEXT, entrypoint TEXT, title TEXT, title_source TEXT,
        branch TEXT, headless INTEGER NOT NULL DEFAULT 0, first_seen TEXT NOT NULL, provenance TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS prompt(
        uuid TEXT PRIMARY KEY, session_id TEXT NOT NULL, ts TEXT NOT NULL, kind TEXT NOT NULL, prompt_id TEXT,
        claimed_event TEXT, provenance TEXT NOT NULL);
    CREATE INDEX IF NOT EXISTS prompt_session ON prompt(session_id, ts);
    CREATE TABLE IF NOT EXISTS copied(uuid TEXT NOT NULL, session_id TEXT NOT NULL, ts TEXT NOT NULL, PRIMARY KEY(uuid, session_id));
    CREATE TABLE IF NOT EXISTS fork(child TEXT PRIMARY KEY, parent TEXT, shared INTEGER NOT NULL, decided_at TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS dropped(
        session_id TEXT PRIMARY KEY, reason TEXT NOT NULL, origin TEXT NOT NULL, first_at TEXT NOT NULL, events INTEGER NOT NULL);
    CREATE TABLE IF NOT EXISTS drop_count(day TEXT, reason TEXT, origin TEXT, n INTEGER NOT NULL, PRIMARY KEY(day, reason, origin));
    CREATE TABLE IF NOT EXISTS cursor(path TEXT PRIMARY KEY, session_id TEXT NOT NULL, offset INTEGER NOT NULL, birth TEXT);
    CREATE TABLE IF NOT EXISTS session_folder(session_id TEXT NOT NULL, folder TEXT NOT NULL, PRIMARY KEY(session_id, folder));
    CREATE TABLE IF NOT EXISTS registry(
        pid INTEGER PRIMARY KEY, session_id TEXT NOT NULL, status TEXT, status_at INTEGER, entrypoint TEXT,
        kind TEXT, bridge INTEGER NOT NULL, seen_at TEXT NOT NULL, gone_at TEXT);
    CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS day(
        id TEXT PRIMARY KEY, label TEXT NOT NULL, tz TEXT NOT NULL, opened_at TEXT NOT NULL, opened_by TEXT NOT NULL,
        release_at TEXT NOT NULL, released_at TEXT, policy TEXT NOT NULL, exported_at TEXT, export_path TEXT);
    CREATE TABLE IF NOT EXISTS line(
        id TEXT PRIMARY KEY, day_id TEXT NOT NULL, n INTEGER NOT NULL, name TEXT, name_source TEXT NOT NULL,
        name_session TEXT, created_at TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS line_action(
        seq INTEGER PRIMARY KEY AUTOINCREMENT, day_id TEXT NOT NULL, at TEXT NOT NULL, kind TEXT NOT NULL,
        line_id TEXT, other_line_id TEXT, session_id TEXT, origin TEXT NOT NULL, recorded_at TEXT NOT NULL);
    CREATE INDEX IF NOT EXISTS line_action_day ON line_action(day_id, at);
    CREATE TABLE IF NOT EXISTS day_prompt(uuid TEXT PRIMARY KEY, day_id TEXT, outcome TEXT NOT NULL, handled_at TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS presence_span(
        id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, start_at TEXT NOT NULL, end_at TEXT NOT NULL);
    CREATE INDEX IF NOT EXISTS presence_span_end ON presence_span(end_at);
    CREATE TABLE IF NOT EXISTS focus(
        id INTEGER PRIMARY KEY AUTOINCREMENT, at TEXT NOT NULL, bundle_id TEXT, session_id TEXT, resolution TEXT NOT NULL);
    CREATE INDEX IF NOT EXISTS focus_at ON focus(at);
    CREATE TABLE IF NOT EXISTS goal(
        id INTEGER PRIMARY KEY AUTOINCREMENT, day_id TEXT NOT NULL, line_id TEXT, kind TEXT NOT NULL,
        target_s REAL NOT NULL, set_at TEXT NOT NULL, cleared_at TEXT);
    CREATE TABLE IF NOT EXISTS rest_break(
        id INTEGER PRIMARY KEY AUTOINCREMENT, day_id TEXT NOT NULL, start_at TEXT NOT NULL, planned_end_at TEXT NOT NULL,
        end_at TEXT, strict INTEGER NOT NULL, cover INTEGER NOT NULL, ended_by TEXT, origin TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS keep_going(id INTEGER PRIMARY KEY AUTOINCREMENT, day_id TEXT NOT NULL, at TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS stop_action(
        seq INTEGER PRIMARY KEY AUTOINCREMENT, day_id TEXT NOT NULL, at TEXT NOT NULL, kind TEXT NOT NULL, mode TEXT,
        finish_at TEXT, origin TEXT NOT NULL, recorded_at TEXT NOT NULL, note TEXT);
    CREATE TABLE IF NOT EXISTS app_checkin(
        instance TEXT PRIMARY KEY, pid INTEGER, first_at TEXT NOT NULL, last_at TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS lock_answer(
        gap_id TEXT PRIMARY KEY, day_id TEXT NOT NULL, last_checkin TEXT NOT NULL, next_checkin TEXT NOT NULL,
        answer TEXT NOT NULL, at TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS review(
        day_id TEXT NOT NULL, run_n INTEGER NOT NULL, outcome TEXT NOT NULL, at TEXT NOT NULL, PRIMARY KEY(day_id, run_n));
    CREATE TABLE IF NOT EXISTS reassign(
        seq INTEGER PRIMARY KEY AUTOINCREMENT, day_id TEXT NOT NULL, start_at TEXT NOT NULL, end_at TEXT NOT NULL,
        to_line TEXT NOT NULL, at TEXT NOT NULL, origin TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS meeting(
        event_id TEXT NOT NULL, day_id TEXT NOT NULL, line_id TEXT, title TEXT NOT NULL, start_at TEXT NOT NULL,
        end_at TEXT NOT NULL, source TEXT NOT NULL, conference INTEGER, PRIMARY KEY(day_id, event_id));
    CREATE TABLE IF NOT EXISTS manual_block(
        id INTEGER PRIMARY KEY AUTOINCREMENT, day_id TEXT NOT NULL, line_id TEXT, name TEXT NOT NULL, kind TEXT NOT NULL,
        start_at TEXT NOT NULL, end_at TEXT NOT NULL, origin TEXT NOT NULL, recorded_at TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS line_summary(
        line_id TEXT PRIMARY KEY, day_id TEXT NOT NULL, name TEXT NOT NULL, name_key TEXT NOT NULL, state TEXT NOT NULL,
        opened_at TEXT NOT NULL, closed_at TEXT, active_s REAL NOT NULL, elapsed_s REAL NOT NULL);
    CREATE INDEX IF NOT EXISTS line_summary_key ON line_summary(name_key);
    CREATE TABLE IF NOT EXISTS interval(
        id INTEGER PRIMARY KEY AUTOINCREMENT, day_id TEXT NOT NULL, line_id TEXT, mode TEXT NOT NULL, planned_s REAL NOT NULL,
        start_at TEXT NOT NULL, end_at TEXT, ended_by TEXT, grace_until TEXT, origin TEXT NOT NULL);
    CREATE INDEX IF NOT EXISTS interval_day ON interval(day_id, start_at);
    CREATE TABLE IF NOT EXISTS presence_answer(
        gap_id TEXT NOT NULL, day_id TEXT NOT NULL, gap_start TEXT NOT NULL, gap_end TEXT NOT NULL, answer TEXT NOT NULL,
        left_at TEXT, at TEXT NOT NULL, origin TEXT NOT NULL, PRIMARY KEY(day_id, gap_id));
    CREATE TABLE IF NOT EXISTS nudge_answer(
        id INTEGER PRIMARY KEY AUTOINCREMENT, day_id TEXT NOT NULL, at TEXT NOT NULL, due_s REAL NOT NULL);
    CREATE TABLE IF NOT EXISTS flow_open(id INTEGER PRIMARY KEY AUTOINCREMENT, day_id TEXT NOT NULL, at TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS task(
        id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT, name_key TEXT, kind TEXT NOT NULL, session_id TEXT,
        created_at TEXT NOT NULL, done_at TEXT);
    CREATE INDEX IF NOT EXISTS task_key ON task(name_key);
    CREATE TABLE IF NOT EXISTS task_source(
        kind TEXT NOT NULL, key TEXT NOT NULL, task_id INTEGER NOT NULL, origin TEXT NOT NULL, at TEXT NOT NULL,
        PRIMARY KEY(kind, key));
    CREATE TABLE IF NOT EXISTS turn(
        id TEXT PRIMARY KEY, session_id TEXT NOT NULL, start_at TEXT NOT NULL, end_at TEXT, last_at TEXT NOT NULL,
        trigger TEXT);
    CREATE INDEX IF NOT EXISTS turn_start ON turn(start_at);
    CREATE TABLE IF NOT EXISTS session_close(
        session_id TEXT NOT NULL, day_id TEXT NOT NULL, at TEXT NOT NULL, how TEXT NOT NULL,
        PRIMARY KEY(session_id, at));
    CREATE INDEX IF NOT EXISTS session_close_day ON session_close(day_id);
    CREATE TABLE IF NOT EXISTS time_block(
        id TEXT PRIMARY KEY, kind TEXT NOT NULL, name TEXT NOT NULL, start_at TEXT NOT NULL, end_at TEXT NOT NULL,
        day_id TEXT NOT NULL, event_id TEXT, event_start TEXT, event_end TEXT, line_id TEXT, imported_at TEXT NOT NULL);
    """

    public static let schemaVersion = 11

    /// Columns added to earlier tables; applied once, recorded in `user_version`.
    static func migrate(_ store: Store) throws {
        let version = (try store.rows("PRAGMA user_version")).first?["user_version"] as? Int ?? 0
        guard version < Store.schemaVersion else { return }
        func columns(_ table: String) throws -> [String] {
            try store.rows("PRAGMA table_info(\(table))").compactMap { $0["name"] as? String }
        }
        if try !columns("registry").contains("host_bundle") { try store.exec("ALTER TABLE registry ADD COLUMN host_bundle TEXT") }
        // A stop action's note (the evidence beside a self-reported Force Quit).
        if try !columns("stop_action").contains("note") { try store.exec("ALTER TABLE stop_action ADD COLUMN note TEXT") }
        // Schema 5, the interval model: a break's kind (`recovery` or `committed`; null on
        // a break of the run model), the balance at its start, whether it ended through
        // the way out, and the last Continue to "End your break?". Rows are kept as they are.
        let breakCols = try columns("rest_break")
        for (name, type) in [("kind", "TEXT"), ("due_at_start_s", "REAL"), ("way_out", "INTEGER"), ("continue_at", "TEXT")]
        where !breakCols.contains(name) {
            try store.exec("ALTER TABLE rest_break ADD COLUMN \(name) \(type)")
        }
        // Schema 6, tasks: a task keeps its identity across Days and holds sources (a
        // session, a folder). Each Day's line names its task; earlier lines have none.
        if try !columns("line").contains("task_id") { try store.exec("ALTER TABLE line ADD COLUMN task_id INTEGER") }
        // Schema 7: a session a person typed into is not headless, though the desktop app
        // sent it prompts of its own (backlog 046). No column changes; the mark is recomputed.
        if version < 7 { try store.exec(Collector.clearTypedHeadless) }
        // Schema 8, hosts and bots (docs/plans/2026-11-19-hosts-and-bots.md). A prompt
        // gains who started it (`actor`: own, remote or bot; null until judged) and how
        // it arrived (`via`: remote, queued); a registry row the chat's place in its
        // host (`host_ref`, Rex's block id) and its terminal (`tty`); a session its tool
        // (`codex`; null is Claude Code). Codex turns go to the new `turn` table. Rows
        // are kept as they are: a prompt from before `actor_since` is never judged, so
        // every earlier Day computes from what it computed from.
        let promptCols = try columns("prompt")
        for name in ["actor", "via"] where !promptCols.contains(name) { try store.exec("ALTER TABLE prompt ADD COLUMN \(name) TEXT") }
        let registryCols = try columns("registry")
        for name in ["host_ref", "tty"] where !registryCols.contains(name) {
            try store.exec("ALTER TABLE registry ADD COLUMN \(name) TEXT")
        }
        if try !columns("session").contains("tool") { try store.exec("ALTER TABLE session ADD COLUMN tool TEXT") }
        try store.run("INSERT OR IGNORE INTO meta(key, value) VALUES ('actor_since', ?)", [.text(Clock.iso())])
        // Schema 9, sessions first (docs/plans/2026-11-20-sessions-first-proposal.md). One
        // new table, `session_close`: when a session was closed, and how (`archived`,
        // `ended`, `closed`, `done`). No column changes and nothing in the task tables,
        // so a build that predates it reads the store as before.
        // Schema 10, manual sessions (backlog 141): the coordination rules are retired. A
        // store from before keeps the instant of the change, `coordination_until`: an
        // interval that started before it on a name holding no session still reads as a
        // coordination interval; every later one runs as on any session. A new store has
        // none. No column changes.
        if version >= 1, version < 10 {
            try store.run("INSERT OR IGNORE INTO meta(key, value) VALUES ('coordination_until', ?)", [.text(Clock.iso())])
        }
        // Schema 11, meetings at the screen (backlog 170): a meeting keeps whether its
        // event has a conference link (`conference`: 1 or 0). Only a meeting with one
        // counts as time at the screen for the balance. Earlier rows hold null and count
        // as they did, so every earlier Day computes from what it computed from.
        if try !columns("meeting").contains("conference") { try store.exec("ALTER TABLE meeting ADD COLUMN conference INTEGER") }
        try store.exec("PRAGMA user_version = \(Store.schemaVersion)")
    }

    /// Copies a store of an earlier schema to `backups/` beside it before anything is
    /// changed: `store-schema<n>-<stamp>.sqlite`, a whole consistent copy. Restoring it
    /// over `store.sqlite` (with the collector stopped) is the way back. A new, empty
    /// store has nothing to keep.
    static func backUpBeforeMigration(_ store: Store, url: URL) throws {
        let version = (try store.rows("PRAGMA user_version")).first?["user_version"] as? Int ?? 0
        guard version > 0, version < Store.schemaVersion else { return }
        let dir = url.deletingLastPathComponent().appendingPathComponent("backups")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        f.locale = Locale(identifier: "en_US_POSIX")
        var target = dir.appendingPathComponent("store-schema\(version)-\(f.string(from: Date())).sqlite")
        var n = 1
        while FileManager.default.fileExists(atPath: target.path) {
            n += 1
            target = dir.appendingPathComponent("store-schema\(version)-\(f.string(from: Date()))-\(n).sqlite")
        }
        try store.exec("VACUUM INTO '\(target.path.replacingOccurrences(of: "'", with: "''"))'")
        FileHandle.standardError.write(Data("store: schema \(version) backed up to \(target.path) before migration\n".utf8))
    }

    public init(url: URL, readOnly: Bool = false) throws {
        var handle: OpaquePointer?
        let flags = readOnly ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        guard sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK, let handle else {
            throw StoreError.sqlite("cannot open store at \(url.path)")
        }
        db = handle
        sqlite3_busy_timeout(db, 2000)
        if !readOnly {
            try Store.backUpBeforeMigration(self, url: url)
            try exec(Store.schema)
            try Store.migrate(self)
        }
    }

    /// Another program's database, read without touching it: read-only, or, when
    /// `immutable`, as a file nobody writes (a write-ahead database whose `-shm` file
    /// is absent opens no other way). Nothing is created or migrated.
    public init(foreign url: URL, immutable: Bool) throws {
        var handle: OpaquePointer?
        var path = url.path
        var flags = SQLITE_OPEN_READONLY
        if immutable {
            let escaped = url.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? url.path
            path = "file:\(escaped)?immutable=1"
            flags |= SQLITE_OPEN_URI
        }
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK, let handle else {
            throw StoreError.sqlite("cannot open \(url.path)")
        }
        db = handle
        sqlite3_busy_timeout(db, 500)
    }

    deinit { sqlite3_close(db) }

    public func exec(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(err)
            throw StoreError.sqlite(msg)
        }
    }

    public enum Value { case text(String?), int(Int?), double(Double?) }

    @discardableResult
    public func run(_ sql: String, _ args: [Value] = []) throws -> Int {
        let stmt = try prepare(sql, args)
        defer { sqlite3_finalize(stmt) }
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else { throw StoreError.sqlite(String(cString: sqlite3_errmsg(db))) }
        return Int(sqlite3_changes(db))
    }

    /// Runs a statement and reports a failure on stderr instead of throwing; for writes
    /// whose failure must stay visible without stopping the collector.
    public func tryRun(_ sql: String, _ args: [Value] = []) {
        do { try run(sql, args) } catch {
            FileHandle.standardError.write(Data("store error: \(error) in \(sql.prefix(60))\n".utf8))
        }
    }

    public func rows(_ sql: String, _ args: [Value] = []) throws -> [[String: Any]] {
        let stmt = try prepare(sql, args)
        defer { sqlite3_finalize(stmt) }
        var out: [[String: Any]] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw StoreError.sqlite(String(cString: sqlite3_errmsg(db))) }
            var row: [String: Any] = [:]
            for i in 0..<sqlite3_column_count(stmt) {
                let name = String(cString: sqlite3_column_name(stmt, i))
                switch sqlite3_column_type(stmt, i) {
                case SQLITE_INTEGER: row[name] = Int(sqlite3_column_int64(stmt, i))
                case SQLITE_FLOAT: row[name] = sqlite3_column_double(stmt, i)
                case SQLITE_TEXT: row[name] = String(cString: sqlite3_column_text(stmt, i))
                default: break
                }
            }
            out.append(row)
        }
        return out
    }

    private func prepare(_ sql: String, _ args: [Value]) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw StoreError.sqlite(String(cString: sqlite3_errmsg(db)))
        }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, arg) in args.enumerated() {
            let idx = Int32(i + 1)
            switch arg {
            case .text(let v?): sqlite3_bind_text(stmt, idx, v, -1, transient)
            case .int(let v?): sqlite3_bind_int64(stmt, idx, Int64(v))
            case .double(let v?): sqlite3_bind_double(stmt, idx, v)
            default: sqlite3_bind_null(stmt, idx)
            }
        }
        return stmt
    }

    public func transaction<T>(_ body: () throws -> T) throws -> T {
        try exec("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try exec("COMMIT")
            return result
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }
}

public enum Clock {
    public static func iso(_ date: Date = Date()) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    public static func parse(_ s: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(s))
            ?? (try? Date.ISO8601FormatStyle().parse(s))
    }
}
