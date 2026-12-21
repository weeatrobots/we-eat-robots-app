import Foundation

/// Codex threads and their turns, from Codex's own files (docs/plans/2026-11-19-hosts-and-bots.md).
/// The Codex app keeps its threads in `~/.codex/state_5.sqlite` and each thread's
/// records in a rollout file. Two record kinds are read from a rollout: a turn's start,
/// which says how the turn began (`turn_attribution.turn_trigger`), and its end.
///
/// Names and times only. The thread table's `title`, `first_user_message` and `preview`
/// hold the person's words and are never selected; a thread's `name` is taken unless it
/// repeats the first message, which the database compares itself. A rollout line is
/// parsed only when its head names one of the turn records, and a turn's end, which
/// carries the agent's last message, is dropped with its dictionary once the turn id
/// and time are taken.
public final class CodexSource {
    /// `session.tool` of a Codex thread; null is Claude Code.
    public static let tool = "codex"
    public static var defaultHome: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex") }

    /// How far into a rollout the first read reaches back; a thread's file runs to
    /// hundreds of megabytes, and only its recent turns matter.
    static let firstReadBytes: UInt64 = 8 * 1024 * 1024
    static let chunkBytes = 1024 * 1024
    /// A line longer than this with no turn record in its head is passed over unread.
    static let headBytes = 600

    public let home: URL

    public init(home: URL = CodexSource.defaultHome) { self.home = home }

    /// Whose a turn is, from how it began: typed in the Codex app, sent from the phone,
    /// or started by something that is no person (a schedule, another agent, a review,
    /// a goal step, a resume). A trigger this build does not know starts as a bot's.
    static func typed(_ trigger: String?) -> (human: Bool, via: String?) {
        guard let trigger else { return (false, nil) }
        if trigger == "composer" { return (true, nil) }
        if trigger.hasPrefix("remote_") { return (true, "remote") }
        return (false, nil)
    }

    /// Archived threads by id, with the time of archiving in seconds since 1970, for
    /// the stack of open sessions. Ids and times only.
    public func archived() -> [String: Double] {
        let dbURL = home.appendingPathComponent("state_5.sqlite")
        guard FileManager.default.fileExists(atPath: dbURL.path) else { return [:] }
        let sql = "SELECT id, archived_at FROM threads WHERE archived = 1 AND archived_at IS NOT NULL"
        let rows = (try? Store(foreign: dbURL, immutable: false).rows(sql)) ?? (try? Store(foreign: dbURL, immutable: true).rows(sql)) ?? []
        var out: [String: Double] = [:]
        for r in rows {
            guard let id = r["id"] as? String, let at = r["archived_at"] as? Double ?? (r["archived_at"] as? Int).map(Double.init) else { continue }
            // Codex has written this column in seconds and in milliseconds.
            out[id] = at < 1e11 ? at : at / 1000
        }
        return out
    }

    /// Takes in the threads Codex touched since the last call and the turns their
    /// rollouts gained. Nothing dated before `since` is taken, so no earlier Day gains a
    /// turn. Returns the errors met, for the host to log.
    @discardableResult
    public func sync(store: Store, scope: Scope, since: Date, now: Date = Date()) -> [String] {
        let dbURL = home.appendingPathComponent("state_5.sqlite")
        guard FileManager.default.fileExists(atPath: dbURL.path) else { return [] }
        let sinceMs = Int(since.timeIntervalSince1970 * 1000)
        let mark = max(sinceMs, Int((try? store.rows("SELECT value FROM meta WHERE key = 'codex_mark'"))?.first?["value"] as? String ?? "") ?? 0)
        let sql = """
            SELECT id, rollout_path, cwd, source, updated_at_ms,
                   CASE WHEN name IS NULL OR name = '' OR substr(first_user_message, 1, length(name)) = name THEN NULL ELSE name END AS name
            FROM threads WHERE updated_at_ms > ? AND source NOT LIKE '{%' ORDER BY updated_at_ms
            """
        var threads: [[String: Any]]
        do {
            threads = try Store(foreign: dbURL, immutable: false).rows(sql, [.int(mark)])
        } catch {
            // A write-ahead database with no `-shm` beside it (Codex not running) opens
            // only as an immutable file.
            do { threads = try Store(foreign: dbURL, immutable: true).rows(sql, [.int(mark)]) } catch { return ["codex: \(error)"] }
        }
        var errors: [String] = []
        var newMark = mark
        var paths: [String: String] = [:]
        for t in threads {
            guard let id = t["id"] as? String, let path = t["rollout_path"] as? String else { continue }
            newMark = max(newMark, t["updated_at_ms"] as? Int ?? mark)
            guard let cwd = t["cwd"] as? String, !cwd.isEmpty, !scope.isDenied(cwd), !scope.isDenied(path) else { continue }
            let source = t["source"] as? String ?? ""
            store.tryRun("""
                INSERT INTO session(id, config_dir, cwd, entrypoint, title, title_source, headless, first_seen, provenance, tool)
                VALUES (?, NULL, ?, ?, ?, ?, ?, ?, 'codex', ?)
                ON CONFLICT(id) DO UPDATE SET cwd = excluded.cwd, title = COALESCE(excluded.title, session.title),
                    title_source = COALESCE(excluded.title_source, session.title_source)
                """, [.text(id), .text(cwd), .text("codex-" + (source.isEmpty ? "app" : source)), .text(t["name"] as? String),
                      .text((t["name"] as? String) == nil ? nil : "codex"), .int(source == "exec" ? 1 : 0), .text(Clock.iso(now)), .text(CodexSource.tool)])
            paths[id] = path
        }
        // A thread with a turn in progress is read again, whether or not Codex touched its row.
        for r in (try? store.rows("""
            SELECT DISTINCT c.session_id, c.path FROM turn u JOIN cursor c ON c.session_id = u.session_id
            JOIN session s ON s.id = u.session_id WHERE u.end_at IS NULL AND s.tool = ?
            """, [.text(CodexSource.tool)])) ?? [] {
            if let id = r["session_id"] as? String, let path = r["path"] as? String, paths[id] == nil { paths[id] = path }
        }
        for (id, path) in paths.sorted(by: { $0.key < $1.key }) {
            do { try read(rollout: URL(fileURLWithPath: path), thread: id, store: store, since: since, now: now) }
            catch { errors.append("codex: \(path): \(error)") }
        }
        renames(store: store, dbURL: dbURL)
        if newMark > mark {
            store.tryRun("INSERT OR REPLACE INTO meta(key, value) VALUES ('codex_mark', ?)", [.text(String(newMark))])
        }
        return errors
    }

    /// Takes a new name for each thread the store already knows. Renaming a thread in
    /// Codex leaves its `updated_at_ms` as it was, so the pass above never sees it; only
    /// the known threads are asked for, by id, with the same rule against a name that
    /// repeats the first message. A name Codex removed leaves the stored one in place.
    func renames(store: Store, dbURL: URL) {
        let known = (try? store.rows("SELECT id, title FROM session WHERE tool = ?", [.text(CodexSource.tool)])) ?? []
        guard !known.isEmpty else { return }
        let stored = Dictionary(known.compactMap { r in (r["id"] as? String).map { ($0, r["title"] as? String) } },
                                uniquingKeysWith: { a, _ in a })
        let sql = """
            SELECT id, CASE WHEN name IS NULL OR name = '' OR substr(first_user_message, 1, length(name)) = name THEN NULL ELSE name END AS name
            FROM threads WHERE id IN (\(Array(repeating: "?", count: stored.count).joined(separator: ",")))
            """
        let args = stored.keys.sorted().map { Store.Value.text($0) }
        let rows = (try? Store(foreign: dbURL, immutable: false).rows(sql, args)) ?? (try? Store(foreign: dbURL, immutable: true).rows(sql, args)) ?? []
        for r in rows {
            guard let id = r["id"] as? String, let name = r["name"] as? String, stored[id] != .some(name) else { continue }
            store.tryRun("UPDATE session SET title = ?, title_source = 'codex' WHERE id = ?", [.text(name), .text(id)])
        }
    }

    /// Reads what a rollout gained since its cursor and records the turns in it.
    func read(rollout url: URL, thread: String, store: Store, since: Date, now: Date) throws {
        guard let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.uint64Value else { return }
        let known = try store.rows("SELECT offset FROM cursor WHERE path = ?", [.text(url.path)]).first?["offset"] as? Int
        var offset = known.map(UInt64.init) ?? (size > CodexSource.firstReadBytes ? size - CodexSource.firstReadBytes : 0)
        // A first read that starts inside the file starts inside a line; that line is skipped.
        var skipPartial = known == nil && offset > 0
        if offset > size { offset = 0; skipPartial = false }     // the file was replaced
        guard size > offset else { return }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: offset)
        var pending = Data()
        var skipping = skipPartial
        var consumed = offset
        while let chunk = try handle.read(upToCount: CodexSource.chunkBytes), !chunk.isEmpty {
            pending.append(chunk)
            while let nl = pending.firstIndex(of: 0x0A) {
                let line = pending[pending.startIndex..<nl]
                consumed += UInt64(line.count) + 1
                if skipping { skipping = false } else { record(line, thread: thread, store: store, since: since) }
                pending = pending[(nl + 1)...]
            }
            // A long line still without its end: unless its head names a turn record,
            // the rest of it is passed over without being kept.
            if pending.count > 4 * CodexSource.chunkBytes, !CodexSource.namesTurn(pending) {
                consumed += UInt64(pending.count)
                pending = Data()
                skipping = true
            } else {
                pending = Data(pending)
            }
        }
        store.tryRun("""
            INSERT INTO cursor(path, session_id, offset, birth) VALUES (?,?,?,NULL)
            ON CONFLICT(path) DO UPDATE SET offset = excluded.offset
            """, [.text(url.path), .text(thread), .int(Int(consumed))])
        // The file grew: a turn still in progress was alive at this moment.
        store.tryRun("UPDATE turn SET last_at = ? WHERE session_id = ? AND end_at IS NULL", [.text(Clock.iso(now)), .text(thread)])
    }

    static let marks = ["task_started", "task_complete", "turn_aborted"].map { Data($0.utf8) }

    /// Whether a line's head names a turn record. The rollout writes the record's kind
    /// before its content, so content further on is never searched.
    static func namesTurn(_ line: Data) -> Bool {
        let head = line.prefix(CodexSource.headBytes)
        return marks.contains { head.range(of: $0) != nil }
    }

    func record(_ line: Data, thread: String, store: Store, since: Date) {
        guard CodexSource.namesTurn(line),
              let obj = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any], obj["type"] as? String == "event_msg",
              let payload = obj["payload"] as? [String: Any], let kind = payload["type"] as? String,
              let ts = obj["timestamp"] as? String, let at = Clock.parse(ts), at >= since else { return }
        let turn = payload["turn_id"] as? String
        switch kind {
        case "task_started":
            guard let turn else { return }
            let trigger = (payload["turn_attribution"] as? [String: Any])?["turn_trigger"] as? String
            // A turn left open when the next one starts ended no later than that.
            store.tryRun("UPDATE turn SET end_at = ? WHERE session_id = ? AND end_at IS NULL AND id <> ?",
                         [.text(ts), .text(thread), .text(turn)])
            store.tryRun("INSERT OR IGNORE INTO turn(id, session_id, start_at, end_at, last_at, trigger) VALUES (?,?,?,NULL,?,?)",
                         [.text(turn), .text(thread), .text(ts), .text(ts), .text(trigger)])
            let typed = CodexSource.typed(trigger)
            if typed.human {
                store.tryRun("""
                    INSERT OR IGNORE INTO prompt(uuid, session_id, ts, kind, prompt_id, provenance, via) VALUES (?,?,?,'human',NULL,'codex',?)
                    """, [.text(turn), .text(thread), .text(ts), .text(typed.via)])
            }
        case "task_complete", "turn_aborted":
            if let turn {
                store.tryRun("UPDATE turn SET end_at = ?, last_at = ? WHERE id = ? AND end_at IS NULL", [.text(ts), .text(ts), .text(turn)])
            } else {
                store.tryRun("UPDATE turn SET end_at = ?, last_at = ? WHERE session_id = ? AND end_at IS NULL",
                             [.text(ts), .text(ts), .text(thread)])
            }
        default:
            return
        }
    }
}

/// ChatGPT threads in the Codex app (docs/plans/2026-11-23-chatgpt-threads.md). A thread
/// in a ChatGPT project runs on OpenAI's side, so it has no rollout and no row in
/// `state_5.sqlite`. Codex lists it in `sqlite/codex.db`, table `local_thread_catalog`,
/// whose row moves when a reply ends; each send from this Mac rewrites the thread's
/// entry under `chatgpt-conversation-resume-tokens-v1` in the state file, with a new
/// message id and an expiry four hours ahead. A send becomes a typed prompt that opens a
/// turn, judged by the same rule as a Codex turn; the next move of the catalog row ends
/// the turn. A catalog move with no send from this Mac is no one's prompt (Tim's
/// decision 2 of 23 November). The thread is a Codex session (decision 3), in the folder
/// of the local project that backs its ChatGPT project.
///
/// Ids, titles and times only. The catalog's `thread_timeline_ledger` is never read, and
/// of a resume entry only the thread id, the message id and the expiry are taken; the
/// token beside them is never kept, stored or logged.
public final class ChatGPTSource {
    /// `session.entrypoint` of a ChatGPT thread; its `tool` is Codex's.
    public static let entrypoint = "codex-chatgpt"
    /// `turn.trigger` of a send from this Mac.
    public static let trigger = "chatgpt_send"
    /// How long ahead of a send Codex sets the resume entry to expire.
    static let resumeSpanMs = 4.0 * 3600 * 1000

    public let catalog: URL
    public let stateFile: URL
    /// Threads the catalog no longer lists, with the moment they were first missed:
    /// archiving a ChatGPT thread deletes its row.
    var missing: [String: Double] = [:]

    public init(home: URL = CodexSource.defaultHome) {
        catalog = home.appendingPathComponent("sqlite/codex.db")
        stateFile = home.appendingPathComponent(".codex-global-state.json")
    }

    /// A send from this Mac: the thread, the message id, and when it was sent.
    struct Send: Equatable { let thread: String; let message: String; let at: Double }

    /// The archived threads by id with the time they left the catalog, for the stack of
    /// open sessions.
    public func archived() -> [String: Double] { missing }

    /// Takes in the ChatGPT threads, the sends since `since`, and the ends of their turns.
    /// Returns the errors met, for the host to log.
    @discardableResult
    public func sync(store: Store, scope: Scope, since: Date, now: Date = Date()) -> [String] {
        guard FileManager.default.fileExists(atPath: catalog.path) else { return [] }
        let sql = """
            SELECT thread_id, display_title, source_updated_at, project_id FROM local_thread_catalog
            WHERE source_kind = 'chatgpt' AND missing_candidate = 0
            """
        let rows: [[String: Any]]
        do { rows = try Store(foreign: catalog, immutable: false).rows(sql) }
        catch {
            do { rows = try Store(foreign: catalog, immutable: true).rows(sql) } catch { return ["chatgpt: \(error)"] }
        }
        let state = (try? Data(contentsOf: stateFile)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let mtime = ((try? FileManager.default.attributesOfItem(atPath: stateFile.path))?[.modificationDate] as? Date)?.timeIntervalSince1970
        let folders = state.map(ChatGPTSource.projectFolders) ?? [:]
        let sends = state.map { ChatGPTSource.sends($0, written: mtime ?? now.timeIntervalSince1970) } ?? []
        let sinceT = since.timeIntervalSince1970
        let sent = Set(sends.filter { $0.at >= sinceT }.map(\.thread))

        struct Row { let id: String; let title: String?; let updated: Double; let cwd: String? }
        var listed: [String: Row] = [:]
        for r in rows {
            guard let id = r["thread_id"] as? String,
                  let updated = r["source_updated_at"] as? Double ?? (r["source_updated_at"] as? Int).map(Double.init) else { continue }
            let title = (r["display_title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            listed[id] = Row(id: id, title: title, updated: updated, cwd: (r["project_id"] as? String).flatMap { folders[$0] })
        }
        let known = Set(((try? store.rows("SELECT id FROM session WHERE tool = ? AND entrypoint = ?",
                                          [.text(CodexSource.tool), .text(ChatGPTSource.entrypoint)])) ?? [])
            .compactMap { $0["id"] as? String })

        // Threads: the ones touched since `since`, sent to from here, or known already.
        var inScope: Set<String> = []
        for row in listed.values.sorted(by: { $0.id < $1.id })
        where row.updated >= sinceT || sent.contains(row.id) || known.contains(row.id) {
            guard !scope.isDenied(row.cwd) else { continue }
            inScope.insert(row.id)
            store.tryRun("""
                INSERT INTO session(id, config_dir, cwd, entrypoint, title, title_source, headless, first_seen, provenance, tool)
                VALUES (?, NULL, ?, ?, ?, ?, 0, ?, 'codex', ?)
                ON CONFLICT(id) DO UPDATE SET cwd = COALESCE(excluded.cwd, session.cwd),
                    title = COALESCE(excluded.title, session.title), title_source = COALESCE(excluded.title_source, session.title_source)
                """, [.text(row.id), .text(row.cwd), .text(ChatGPTSource.entrypoint), .text(row.title),
                      .text(row.title == nil ? nil : "codex"), .text(Clock.iso(now)), .text(CodexSource.tool)])
        }

        // Sends: a typed prompt and the start of a turn. A send to a thread the catalog
        // does not list yet (a new chat lands there when its first reply ends) waits for
        // its row, so its folder is known before anything is taken in.
        for s in sends.sorted(by: { $0.at < $1.at }) where s.at >= sinceT && inScope.contains(s.thread) {
            let ts = Clock.iso(Date(timeIntervalSince1970: s.at))
            store.tryRun("UPDATE turn SET end_at = ? WHERE session_id = ? AND end_at IS NULL AND id <> ? AND start_at < ?",
                         [.text(ts), .text(s.thread), .text(s.message), .text(ts)])
            store.tryRun("INSERT OR IGNORE INTO turn(id, session_id, start_at, end_at, last_at, trigger) VALUES (?,?,?,NULL,?,?)",
                         [.text(s.message), .text(s.thread), .text(ts), .text(ts), .text(ChatGPTSource.trigger)])
            store.tryRun("""
                INSERT OR IGNORE INTO prompt(uuid, session_id, ts, kind, prompt_id, provenance, via) VALUES (?,?,?,'human',NULL,'codex',NULL)
                """, [.text(s.message), .text(s.thread), .text(ts)])
        }

        // A reply ended: the catalog row moved past the turn's start.
        for id in inScope.sorted() {
            guard let row = listed[id] else { continue }
            let ts = Clock.iso(Date(timeIntervalSince1970: row.updated))
            store.tryRun("UPDATE turn SET end_at = ?, last_at = ? WHERE session_id = ? AND end_at IS NULL AND start_at < ?",
                         [.text(ts), .text(ts), .text(id), .text(ts)])
        }

        // Archived: a known thread the catalog stopped listing.
        let stillKnown = known.union(inScope)
        for id in stillKnown where listed[id] == nil { missing[id] = missing[id] ?? now.timeIntervalSince1970 }
        for id in Array(missing.keys) where listed[id] != nil { missing[id] = nil }
        return []
    }

    /// The folder of each ChatGPT project that a local Codex project backs, from the
    /// state file's `local-projects`: project id to the local project's first root.
    static func projectFolders(_ state: [String: Any]) -> [String: String] {
        var out: [String: String] = [:]
        for case let p as [String: Any] in (state["local-projects"] as? [String: Any] ?? [:]).values {
            guard let id = (p["chatGptBacking"] as? [String: Any])?["projectId"] as? String,
                  let root = (p["rootPaths"] as? [String])?.first else { continue }
            out[id] = root
        }
        return out
    }

    /// The sends the state file holds: one per thread, the latest. Its time is the
    /// expiry less four hours, which landed within a second of each send on 23 November;
    /// should Codex lengthen the span, the file's own write time bounds it.
    static func sends(_ state: [String: Any], written: Double) -> [Send] {
        var out: [Send] = []
        for (key, value) in state where key.hasPrefix("electron-owner-atoms:") {
            guard let entries = (value as? [String: Any])?["chatgpt-conversation-resume-tokens-v1"] as? [String: Any] else { continue }
            for (k, v) in entries {
                guard let pair = (try? JSONSerialization.jsonObject(with: Data(k.utf8))) as? [Any], pair.count == 2,
                      let thread = pair[1] as? String, let entry = v as? [String: Any],
                      let message = entry["promptMessageId"] as? String,
                      let expires = (entry["expiresAtMs"] as? NSNumber)?.doubleValue else { continue }
                let issued = (expires - resumeSpanMs).rounded() / 1000
                out.append(Send(thread: thread, message: message, at: issued <= written + 1 ? issued : written))
            }
        }
        return out
    }
}
