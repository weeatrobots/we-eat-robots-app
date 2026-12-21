import Foundation

/// Takes hook lines, registry entries and transcript records, applies the scope before
/// anything is stored or read, and keeps the store. Single-threaded: the host calls it
/// from one queue.
public final class Collector {
    public let paths: Paths
    public let scope: Scope
    public let store: Store
    public var reader: TranscriptReader
    public let startedAt: String
    /// Window within which a `UserPromptSubmit` and a transcript record can be the same prompt.
    public static let promptMatchSeconds = 2.0

    var dirty = Set<String>()
    var registryOnlySince: [String: Date] = [:]
    var undecidedForks = Set<String>()
    var refusedFolders = Set<String>()

    public init(paths: Paths, scope: Scope, store: Store) {
        self.paths = paths
        self.scope = scope
        self.store = store
        reader = TranscriptReader(scope: scope)
        startedAt = Clock.iso()
    }

    // MARK: Intake

    public enum Outcome: Equatable {
        case stored, duplicate, marker, invalid, failed
        case dropped(String)
    }

    @discardableResult
    public func ingest(line: Data, provenance: String) -> Outcome {
        guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let kind = obj["event"] as? String else {
            countDrop(reason: "invalid", origin: "core")
            return .invalid
        }
        let ts = (obj["ts"] as? String) ?? Clock.iso()
        let sid = (obj["session_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        if kind == "_dropped" {
            recordDrop(sessionId: sid, reason: (obj["reason"] as? String) ?? "unknown", origin: "hook", at: ts)
            return .marker
        }
        if let reason = scope.dropReason(configDir: obj["config_dir"] as? String, cwd: obj["cwd"] as? String,
                                         transcriptPath: obj["transcript_path"] as? String,
                                         projectDir: obj["project_dir"] as? String) {
            recordDrop(sessionId: sid, reason: reason.rawValue, origin: "core", at: ts)
            return .dropped(reason.rawValue)
        }
        guard let sid, let id = obj["id"] as? String else {
            countDrop(reason: "invalid", origin: "core")
            return .invalid
        }
        if let reason = droppedReason(sid) {
            store.tryRun("UPDATE dropped SET events = events + 1 WHERE session_id = ?", [.text(sid)])
            return .dropped(reason)
        }
        do {
            let inserted = try store.run("""
                INSERT OR IGNORE INTO event(id, ts, kind, session_id, pid, source, reason, notification_type,
                    agent_id, entrypoint, permission_mode, cwd, process_start, prompt_id, provenance, received_at)
                VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                """, [.text(id), .text(ts), .text(kind), .text(sid), .int((obj["claude_pid"] as? NSNumber)?.intValue),
                      .text(obj["source"] as? String), .text(obj["reason"] as? String),
                      .text(obj["notification_type"] as? String), .text(obj["agent_id"] as? String),
                      .text(obj["entrypoint"] as? String), .text(obj["permission_mode"] as? String),
                      .text(obj["cwd"] as? String), .text(obj["claude_start"] as? String),
                      .text(obj["prompt_id"] as? String), .text(provenance), .text(Clock.iso())])
            if inserted == 0 { return .duplicate }
            try store.run("""
                INSERT OR IGNORE INTO session(id, config_dir, cwd, entrypoint, first_seen, provenance)
                VALUES (?,?,?,?,?,?)
                """, [.text(sid), .text(obj["config_dir"] as? String), .text(obj["cwd"] as? String),
                      .text(obj["entrypoint"] as? String), .text(ts), .text(provenance)])
            try store.run("UPDATE session SET cwd = ?, entrypoint = COALESCE(?, entrypoint) WHERE id = ?",
                          [.text(obj["cwd"] as? String), .text(obj["entrypoint"] as? String), .text(sid)])
            for path in [obj["cwd"] as? String, obj["project_dir"] as? String].compactMap({ $0 }) where !path.isEmpty {
                trustFolders(of: path, session: sid)
            }
            if let title = obj["session_title"] as? String, !title.isEmpty, obj["agent_id"] == nil {
                // A rename in the chat's own record wins: the hook keeps the name the chat started with.
                try store.run("UPDATE session SET title = ?, title_source = 'hook' WHERE id = ? AND COALESCE(title_source, '') NOT IN ('custom-title', 'desktop')",
                              [.text(title), .text(sid)])
            }
            if kind == "UserPromptSubmit", obj["agent_id"] == nil { reconcilePrompts(sid) }
            if kind == "SessionStart", obj["source"] as? String == "fork" { undecidedForks.insert(sid) }
            dirty.insert(sid)
            return .stored
        } catch {
            FileHandle.standardError.write(Data("store error: \(error)\n".utf8))
            return .failed
        }
    }

    /// Takes hook lines as objects and reports, per event id, what became of each
    /// (`stored`, `duplicate`, `dropped:<reason>`, `invalid`, `failed`), so a sender can
    /// tell persisted and deliberately dropped events from failures.
    public func intake(_ events: [[String: Any]], provenance: String) -> [String: String] {
        var out: [String: String] = [:]
        for (i, e) in events.enumerated() {
            let key = e["id"] as? String ?? "#\(i)"
            guard let data = try? JSONSerialization.data(withJSONObject: e) else { out[key] = "invalid"; continue }
            switch ingest(line: data, provenance: provenance) {
            case .stored: out[key] = "stored"
            case .duplicate: out[key] = "duplicate"
            case .marker: out[key] = "marker"
            case .invalid: out[key] = "invalid"
            case .failed: out[key] = "failed"
            case .dropped(let r): out[key] = "dropped:\(r)"
            }
        }
        return out
    }

    /// Records the transcript folder names of a scope-checked directory of the session;
    /// only these folders are ever opened for it.
    func trustFolders(of path: String, session sid: String) {
        for name in Scope.projectFolderNames(for: path) {
            store.tryRun("INSERT OR IGNORE INTO session_folder(session_id, folder) VALUES (?,?)", [.text(sid), .text(name)])
        }
    }

    func trustedFolders(_ sid: String) -> Set<String> {
        Set(((try? store.rows("SELECT folder FROM session_folder WHERE session_id = ?", [.text(sid)])) ?? [])
            .compactMap { $0["folder"] as? String })
    }

    func locate(_ sid: String) -> [URL] {
        let located = reader.locate(sid, trustedFolders: trustedFolders(sid))
        for folder in located.refusedFolders where refusedFolders.insert(sid + "/" + folder).inserted {
            countDrop(reason: "transcript_folder_ambiguous", origin: "transcript")
            FileHandle.standardError.write(Data("transcript folder skipped: its name collides with a denied folder\n".utf8))
        }
        return located.files
    }

    func droppedReason(_ sid: String) -> String? {
        (try? store.rows("SELECT reason FROM dropped WHERE session_id = ?", [.text(sid)]))?.first?["reason"] as? String
    }

    /// A session dropped once stays dropped, and anything stored for it before is removed.
    func recordDrop(sessionId: String?, reason: String, origin: String, at ts: String) {
        guard let sid = sessionId else { countDrop(reason: reason, origin: origin); return }
        do {
            try store.transaction {
                try store.run("INSERT OR IGNORE INTO dropped(session_id, reason, origin, first_at, events) VALUES (?,?,?,?,0)",
                              [.text(sid), .text(reason), .text(origin), .text(ts)])
                try store.run("UPDATE dropped SET events = events + 1 WHERE session_id = ?", [.text(sid)])
                for table in ["event WHERE session_id", "prompt WHERE session_id", "session WHERE id",
                              "cursor WHERE session_id", "registry WHERE session_id", "fork WHERE child",
                              "session_folder WHERE session_id"] {
                    try store.run("DELETE FROM \(table) = ?", [.text(sid)])
                }
            }
        } catch {
            FileHandle.standardError.write(Data("store error: \(error)\n".utf8))
        }
        dirty.remove(sid)
        undecidedForks.remove(sid)
        registryOnlySince[sid] = nil
    }

    func countDrop(reason: String, origin: String) {
        let day = String(Clock.iso().prefix(10))
        store.tryRun("""
            INSERT INTO drop_count(day, reason, origin, n) VALUES (?,?,?,1)
            ON CONFLICT(day, reason, origin) DO UPDATE SET n = n + 1
            """, [.text(day), .text(reason), .text(origin)])
    }

    // MARK: Spool

    /// Drains the recovery spool. The live spool is renamed, then the renamed file is
    /// locked (waiting out any hook mid-append) and read; a hook that opened the old file
    /// and locks it later finds the path moved and reopens it (see the hook's `spool`).
    /// Lines that fail to store, or cannot be read, go to `failed-<ms>.jsonl` beside it
    /// and stay there; out-of-scope lines are dropped by `ingest` as anywhere else.
    @discardableResult
    public func drainSpool() -> (lines: Int, stored: Int, failed: Int) {
        let fm = FileManager.default
        if let size = (try? fm.attributesOfItem(atPath: paths.spool.path))?[.size] as? Int, size > 0 {
            let stamp = Int(Date().timeIntervalSince1970 * 1000)
            var target = paths.spoolDir.appendingPathComponent("draining-\(stamp).jsonl")
            var n = 0
            while fm.fileExists(atPath: target.path) {
                n += 1
                target = paths.spoolDir.appendingPathComponent("draining-\(stamp)-\(n).jsonl")
            }
            if rename(paths.spool.path, target.path) != 0 {
                FileHandle.standardError.write(Data("spool rename failed: \(String(cString: strerror(errno)))\n".utf8))
            }
        }
        var lines = 0, stored = 0, failedTotal = 0
        let names = (try? fm.contentsOfDirectory(atPath: paths.spoolDir.path)) ?? []
        for name in names.sorted() where name.hasPrefix("draining-") && name.hasSuffix(".jsonl") {
            let url = paths.spoolDir.appendingPathComponent(name)
            let fd = open(url.path, O_RDONLY)
            guard fd >= 0 else { continue }
            flock(fd, LOCK_EX)
            let data = LocalSocket.readAll(fd, limit: Int.max)
            var failedLines: [Data] = []
            for line in data.split(separator: 0x0A) where !line.isEmpty {
                lines += 1
                switch ingest(line: Data(line), provenance: "spool") {
                case .stored, .duplicate: stored += 1
                case .failed, .invalid: failedLines.append(Data(line))
                case .marker, .dropped: break
                }
            }
            if !failedLines.isEmpty {
                let failed = paths.spoolDir.appendingPathComponent("failed-\(Int(Date().timeIntervalSince1970 * 1000)).jsonl")
                let out = failedLines.reduce(Data()) { $0 + $1 + Data("\n".utf8) }
                if fm.createFile(atPath: failed.path, contents: out, attributes: [.posixPermissions: 0o600]) {
                    FileHandle.standardError.write(Data("spool: \(failedLines.count) line(s) not stored, kept in \(failed.lastPathComponent)\n".utf8))
                } else {
                    FileHandle.standardError.write(Data("spool: \(failedLines.count) line(s) not stored and \(name) kept\n".utf8))
                    close(fd)
                    return (lines, stored, failedTotal + failedLines.count)
                }
            }
            failedTotal += failedLines.count
            unlink(url.path)
            close(fd)
        }
        return (lines, stored, failedTotal)
    }

    public func failedSpoolLines() -> Int {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: paths.spoolDir.path)) ?? []
        return names.filter { $0.hasPrefix("failed-") }.reduce(0) { total, name in
            let data = (try? Data(contentsOf: paths.spoolDir.appendingPathComponent(name))) ?? Data()
            return total + data.split(separator: 0x0A).count
        }
    }

    public func spoolBacklog() -> Int {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: paths.spoolDir.path)) ?? []
        return names.filter { $0.hasSuffix(".jsonl") && !$0.hasPrefix("failed-") }.reduce(0) { total, name in
            let data = (try? Data(contentsOf: paths.spoolDir.appendingPathComponent(name))) ?? Data()
            return total + data.split(separator: 0x0A).count
        }
    }

    // MARK: Transcripts

    /// Reads new transcript records for the given sessions (default: those with new
    /// events), after the scope has admitted each session and each file.
    public func syncTranscripts(_ sessions: Set<String>? = nil) {
        let targets = sessions ?? dirty
        for sid in targets where droppedReason(sid) == nil {
            guard (try? store.rows("SELECT 1 FROM session WHERE id = ?", [.text(sid)]))?.isEmpty == false else { continue }
            for url in locate(sid) {
                let offset = ((try? store.rows("SELECT offset FROM cursor WHERE path = ?", [.text(url.path)]))?
                    .first?["offset"] as? Int).map(UInt64.init) ?? 0
                guard let result = try? reader.read(url, from: offset) else { continue }
                if result.deniedCwd {
                    recordDrop(sessionId: sid, reason: DropReason.denyPath.rawValue, origin: "transcript", at: Clock.iso())
                    break
                }
                let born = TranscriptReader.birth(url)
                let birth = born.map { Clock.iso($0) }
                store.tryRun("INSERT OR REPLACE INTO cursor(path, session_id, offset, birth) VALUES (?,?,?,?)",
                             [.text(url.path), .text(sid), .int(Int(result.nextOffset)), .text(birth)])
                apply(result.records, session: sid, fileBirth: born)
            }
        }
        if sessions == nil { dirty.removeAll() }
        for child in undecidedForks { decideFork(child) }
    }

    /// The creation time of a session's earliest transcript file.
    func sessionBirth(_ sid: String) -> String? {
        (try? store.rows("SELECT min(birth) AS b FROM cursor WHERE session_id = ?", [.text(sid)]))?.first?["b"] as? String
    }

    /// A fork's transcript starts with copies of its parent's records: the parent's
    /// record ids and timestamps under the fork's session id. Two guards keep them the
    /// parent's in either read order. Records older than a recorded fork `SessionStart`
    /// are skipped; and a record id already held by another session belongs to the
    /// session whose transcript file was created first, since the fork's file is
    /// created when it forks. A prompt record dated before its own file was created
    /// is history copied in from elsewhere: it is held in `copied` and attributed to
    /// nobody, visibly, rather than to this session.
    func apply(_ records: [TranscriptRecord], session sid: String, fileBirth: Date? = nil) {
        let forkStart = (try? store.rows("""
            SELECT min(ts) AS ts FROM event WHERE session_id = ? AND kind = 'SessionStart' AND source = 'fork'
            """, [.text(sid)]))?.first?["ts"] as? String
        for r in records {
            if let forkStart, let ts = r.timestamp, ts < forkStart { continue }
            if r.isHumanPrompt || r.isTaskNotice, let uuid = r.uuid, let ts = r.timestamp {
                if let born = fileBirth, let t = Clock.parse(ts), t < born.addingTimeInterval(-Collector.promptMatchSeconds) {
                    store.tryRun("INSERT OR IGNORE INTO copied(uuid, session_id, ts) VALUES (?,?,?)",
                                 [.text(uuid), .text(sid), .text(ts)])
                    // History copied in is how a fork starts. The session is matched to
                    // its parent by the records they share, with or without a hook's
                    // `SessionStart` of source fork, once.
                    if (try? store.rows("SELECT 1 FROM fork WHERE child = ?", [.text(sid)]))?.isEmpty != false {
                        undecidedForks.insert(sid)
                    }
                    continue
                }
                if let holder = (try? store.rows("SELECT session_id FROM prompt WHERE uuid = ?", [.text(uuid)]))?
                    .first?["session_id"] as? String, holder != sid {
                    if let mine = sessionBirth(sid), let theirs = sessionBirth(holder), mine < theirs {
                        store.tryRun("UPDATE event SET claimed_by = NULL WHERE claimed_by = ?", [.text(uuid)])
                        store.tryRun("""
                            UPDATE prompt SET session_id = ?, claimed_event = NULL, provenance = 'backfill' WHERE uuid = ?
                            """, [.text(sid), .text(uuid)])
                        reconcilePrompts(holder)
                    }
                    continue
                }
                store.tryRun("""
                    INSERT OR IGNORE INTO prompt(uuid, session_id, ts, kind, prompt_id, provenance, via) VALUES (?,?,?,?,?,'backfill',?)
                    """, [.text(uuid), .text(sid), .text(ts), .text(r.isHumanPrompt ? "human" : "task"), .text(r.promptId),
                          .text(r.isHumanPrompt ? r.via : nil)])
            } else if r.isHeadlessPrompt {
                store.tryRun("UPDATE session SET headless = 1 WHERE id = ?", [.text(sid)])
            }
            if let (kind, value) = r.title {
                store.tryRun("""
                    UPDATE session SET title = ?, title_source = ? WHERE id = ?
                    AND COALESCE(title_source, '') <> 'desktop' AND (? = 'custom-title' OR COALESCE(title_source, '') NOT IN ('hook', 'custom-title'))
                    """, [.text(value), .text(kind), .text(sid), .text(kind)])
            }
            if let branch = r.branch, !branch.isEmpty {
                store.tryRun("UPDATE session SET branch = ? WHERE id = ?", [.text(branch), .text(sid)])
            }
        }
        // A session a person typed into is never headless. The desktop app sends
        // prompts of its own into typed chats (a side session's opening brief, turns it
        // injects), with the same sdk origin as a `claude -p` run.
        store.tryRun(Collector.clearTypedHeadless + " AND id = ?", [.text(sid)])
        reconcilePrompts(sid)
    }

    /// Clears the headless mark of sessions that hold a human prompt; the schema 7
    /// migration runs it over the whole store.
    static let clearTypedHeadless = """
        UPDATE session SET headless = 0 WHERE headless = 1
        AND EXISTS (SELECT 1 FROM prompt p WHERE p.session_id = session.id AND p.kind = 'human')
        """

    /// Pairs each transcript prompt record (human or task notice) with at most one
    /// `UserPromptSubmit`, and each event with at most one record, within the window.
    /// A shared prompt id decides first; it names a turn, so the nearest event with that
    /// id wins. Otherwise a pair is made only when each is the other's sole candidate.
    /// A human prompt takes its event's provenance (hook or spool); one with candidates
    /// but no unique pair is `ambiguous`; one with none stays `backfill`.
    func reconcilePrompts(_ sid: String) {
        let window = Collector.promptMatchSeconds
        struct Rec { let uuid: String; let ts: Date; let promptId: String?; let human: Bool }
        struct Ev { let id: String; let ts: Date; let promptId: String?; let provenance: String }
        let recs: [Rec] = ((try? store.rows("""
            SELECT uuid, ts, prompt_id, kind FROM prompt WHERE session_id = ? AND claimed_event IS NULL ORDER BY ts
            """, [.text(sid)])) ?? []).compactMap { r in
            guard let u = r["uuid"] as? String, let t = (r["ts"] as? String).flatMap(Clock.parse) else { return nil }
            return Rec(uuid: u, ts: t, promptId: r["prompt_id"] as? String, human: r["kind"] as? String == "human")
        }
        var evs: [Ev] = ((try? store.rows("""
            SELECT id, ts, prompt_id, provenance FROM event WHERE session_id = ? AND kind = 'UserPromptSubmit'
            AND agent_id IS NULL AND claimed_by IS NULL ORDER BY ts
            """, [.text(sid)])) ?? []).compactMap { r in
            guard let i = r["id"] as? String, let t = (r["ts"] as? String).flatMap(Clock.parse) else { return nil }
            return Ev(id: i, ts: t, promptId: r["prompt_id"] as? String, provenance: r["provenance"] as? String ?? "hook")
        }
        func near(_ a: Date, _ b: Date) -> Bool { abs(a.timeIntervalSince(b)) <= window }
        func claim(_ r: Rec, _ e: Ev) {
            store.tryRun("UPDATE event SET claimed_by = ? WHERE id = ?", [.text(r.uuid), .text(e.id)])
            store.tryRun("""
                UPDATE prompt SET claimed_event = ?, provenance = CASE kind WHEN 'human' THEN ? ELSE provenance END WHERE uuid = ?
                """, [.text(e.id), .text(e.provenance), .text(r.uuid)])
            evs.removeAll { $0.id == e.id }
        }
        var open: [Rec] = []
        for r in recs {
            if let pid = r.promptId,
               let e = evs.filter({ $0.promptId == pid && near($0.ts, r.ts) })
                   .min(by: { abs($0.ts.timeIntervalSince(r.ts)) < abs($1.ts.timeIntervalSince(r.ts)) }) {
                claim(r, e)
            } else {
                open.append(r)
            }
        }
        func compatible(_ r: Rec, _ e: Ev) -> Bool {
            near(r.ts, e.ts) && (r.promptId == nil || e.promptId == nil || r.promptId == e.promptId)
        }
        var ambiguous: [Rec] = []
        for r in open {
            let cands = evs.filter { compatible(r, $0) }
            if cands.count == 1, open.filter({ compatible($0, cands[0]) }).count == 1 {
                claim(r, cands[0])
            } else if !cands.isEmpty {
                ambiguous.append(r)
            }
        }
        for r in ambiguous where r.human {
            store.tryRun("UPDATE prompt SET provenance = 'ambiguous' WHERE uuid = ? AND claimed_event IS NULL", [.text(r.uuid)])
        }
    }

    // MARK: Forks

    /// Links a fork to the in-scope session whose transcripts share the most record ids
    /// with it. Waits while the child has no records yet.
    func decideFork(_ child: String) {
        func recordIds(_ sid: String) -> Set<String>? {
            var ids = Set<String>()
            for url in locate(sid) {
                guard let result = try? reader.read(url, from: 0) else { continue }
                if result.deniedCwd { return nil }
                ids.formUnion(result.records.compactMap(\.uuid))
            }
            return ids
        }
        guard let childIds = recordIds(child) else {
            recordDrop(sessionId: child, reason: DropReason.denyPath.rawValue, origin: "transcript", at: Clock.iso())
            return
        }
        guard !childIds.isEmpty else { return }
        let candidates = (try? store.rows("SELECT id FROM session WHERE id <> ?", [.text(child)])) ?? []
        var shared: [String: Int] = [:]
        for row in candidates {
            guard let sid = row["id"] as? String, droppedReason(sid) == nil else { continue }
            guard let ids = recordIds(sid) else {
                recordDrop(sessionId: sid, reason: DropReason.denyPath.rawValue, origin: "transcript", at: Clock.iso())
                continue
            }
            let n = ids.intersection(childIds).count
            if n > 0 { shared[sid] = n }
        }
        let parent = Chaining.forkParent(child: child, shared: shared)
        store.tryRun("INSERT OR REPLACE INTO fork(child, parent, shared, decided_at) VALUES (?,?,?,?)",
                       [.text(child), .text(parent), .int(parent.map { shared[$0] ?? 0 } ?? 0), .text(Clock.iso())])
        undecidedForks.remove(child)
    }

    // MARK: Registry

    /// Records live sessions from the registry after the scope admits each one: the
    /// process's config folder and the session's folder. A session seen only there,
    /// with a transcript after 2 s, is captured from its transcript (provenance registry).
    public func scanRegistry(now: Date = Date()) {
        let entries = Registry.scan(scope: scope)
        let nowIso = Clock.iso(now)
        var live = Set<Int>()
        for e in entries {
            if droppedReason(e.sessionId) != nil { continue }
            let config: String?
            switch Registry.configDir(pid: e.pid) {
            case .unknown:
                countDrop(reason: DropReason.configUnknown.rawValue, origin: "registry")
                continue
            case .unset: config = nil
            case .set(let dir): config = dir
            }
            if let reason = scope.dropReason(configDir: config, cwd: e.cwd, transcriptPath: nil) {
                recordDrop(sessionId: e.sessionId, reason: reason.rawValue, origin: "registry", at: nowIso)
                continue
            }
            live.insert(e.pid)
            let host = Registry.host(pid: e.pid)
            upsertRegistry(e, host: host.bundle, ref: host.ref, tty: host.tty, at: nowIso)
            let known = (try? store.rows("SELECT 1 FROM session WHERE id = ?", [.text(e.sessionId)]))?.isEmpty == false
            if known {
                registryOnlySince[e.sessionId] = nil
                if e.status == "busy" || e.status == "waiting" { dirty.insert(e.sessionId) }
            } else {
                let since = registryOnlySince[e.sessionId] ?? now
                registryOnlySince[e.sessionId] = since
                if let cwd = e.cwd { trustFolders(of: cwd, session: e.sessionId) }
                if now.timeIntervalSince(since) >= 2, !locate(e.sessionId).isEmpty {
                    store.tryRun("""
                        INSERT OR IGNORE INTO session(id, config_dir, cwd, entrypoint, first_seen, provenance)
                        VALUES (?,?,?,?,?,'registry')
                        """, [.text(e.sessionId), .text(config ?? Scope.defaultConfigDir), .text(e.cwd),
                              .text(e.entrypoint), .text(nowIso)])
                    registryOnlySince[e.sessionId] = nil
                    dirty.insert(e.sessionId)
                }
            }
        }
        let rows = (try? store.rows("SELECT pid FROM registry WHERE gone_at IS NULL")) ?? []
        for row in rows {
            if let pid = row["pid"] as? Int, !live.contains(pid) {
                store.tryRun("UPDATE registry SET gone_at = ? WHERE pid = ?", [.text(nowIso), .int(pid)])
            }
        }
    }

    /// Records a live registry entry. A host that cannot be read now stays unknown,
    /// unless the row is the same live session on the same pid, whose host was read
    /// before; a reused pid never inherits another session's host.
    func upsertRegistry(_ e: RegistryEntry, host: String?, ref: String? = nil, tty: String? = nil, at nowIso: String) {
        // The place in the host and the terminal follow the host's rule: kept for the
        // same live session on the same pid, never inherited by a reused pid.
        func kept(_ column: String) -> String {
            """
            \(column) = CASE WHEN excluded.\(column) IS NOT NULL THEN excluded.\(column)
                               WHEN registry.session_id = excluded.session_id AND registry.gone_at IS NULL
                                   THEN registry.\(column)
                               ELSE NULL END
            """
        }
        store.tryRun("""
            INSERT INTO registry(pid, session_id, status, status_at, entrypoint, kind, bridge, seen_at, gone_at, host_bundle,
                                 host_ref, tty)
            VALUES (?,?,?,?,?,?,?,?,NULL,?,?,?)
            ON CONFLICT(pid) DO UPDATE SET session_id = excluded.session_id, status = excluded.status,
                status_at = excluded.status_at, bridge = excluded.bridge, gone_at = NULL,
                \(kept("host_bundle")), \(kept("host_ref")), \(kept("tty"))
            """, [.int(e.pid), .text(e.sessionId), .text(e.status), .int(e.statusUpdatedAt),
                  .text(e.entrypoint), .text(e.kind), .int(e.bridge ? 1 : 0), .text(nowIso), .text(host), .text(ref), .text(tty)])
    }

    // MARK: Trails and status

    /// Events for trails. A session attaches on its first human prompt, and one
    /// conversation can run in several processes at once (`claude -p --resume` of a
    /// typed session runs headless in a new one), so each process instance is judged by
    /// its own run: it counts when one of its own `UserPromptSubmit` events is matched to
    /// a human prompt record. An instance with no `UserPromptSubmit` of its own (hooks
    /// missed, prompts backfilled) counts when a human prompt no event claims falls in
    /// its span. Subagent events never count.
    public func chainEvents(since: String? = nil) -> [ChainEvent] {
        let rows = (try? store.rows("""
            SELECT e.id, e.ts, e.kind, e.session_id, e.pid, e.source, e.reason, e.agent_id, e.process_start FROM event e
            JOIN session s ON s.id = e.session_id
            WHERE (? IS NULL OR e.ts >= ?) AND e.agent_id IS NULL
            ORDER BY e.rowid
            """, [.text(since), .text(since)])) ?? []
        var events = rows.enumerated().map { i, r -> ChainEvent in
            var e = ChainEvent(ts: r["ts"] as? String ?? "", kind: r["kind"] as? String ?? "",
                               sessionId: r["session_id"] as? String ?? "", pid: r["pid"] as? Int,
                               source: r["source"] as? String, reason: r["reason"] as? String,
                               agentId: r["agent_id"] as? String, processStart: r["process_start"] as? String)
            e.seq = i
            return e
        }
        let instance = Chaining.instances(events)
        struct Key: Hashable { let session: String; let pid: Int?; let n: Int }
        var span: [Key: (Date, Date)] = [:]
        for e in events {
            guard let t = Clock.parse(e.ts) else { continue }
            let k = Key(session: e.sessionId, pid: e.pid, n: instance[e.id] ?? 0)
            let s = span[k] ?? (t, t)
            span[k] = (min(s.0, t), max(s.1, t))
        }
        let humanClaimed = Set(((try? store.rows("""
            SELECT e.id FROM event e JOIN prompt p ON p.uuid = e.claimed_by AND p.kind = 'human'
            """)) ?? []).compactMap { $0["id"] as? String })
        var unclaimedHuman: [String: [Date]] = [:]
        for r in (try? store.rows("SELECT session_id, ts FROM prompt WHERE kind = 'human' AND claimed_event IS NULL")) ?? [] {
            if let sid = r["session_id"] as? String, let t = (r["ts"] as? String).flatMap(Clock.parse) {
                unclaimedHuman[sid, default: []].append(t)
            }
        }
        let ids = rows.map { $0["id"] as? String ?? "" }
        var ownPrompts: [Key: (any: Bool, human: Bool)] = [:]
        for e in events where e.kind == "UserPromptSubmit" {
            let k = Key(session: e.sessionId, pid: e.pid, n: instance[e.id] ?? 0)
            let human = humanClaimed.contains(ids[e.seq])
            let prev = ownPrompts[k] ?? (false, false)
            ownPrompts[k] = (true, prev.human || human)
        }
        let w = Collector.promptMatchSeconds
        let attached = Set(span.compactMap { k, s -> Key? in
            if let own = ownPrompts[k] { return own.human ? k : nil }
            return (unclaimedHuman[k.session] ?? []).contains {
                $0 >= s.0.addingTimeInterval(-w) && $0 <= s.1.addingTimeInterval(w) } ? k : nil
        })
        events = events.filter { attached.contains(Key(session: $0.sessionId, pid: $0.pid, n: instance[$0.id] ?? 0)) }
        return events
    }

    /// For each session, the sessions on its trail (events since `since`), for chaining
    /// a session into the line of one it continues.
    public func trailMates(since: String?) -> [String: [String]] {
        var map: [String: [String]] = [:]
        for t in Chaining.trails(chainEvents(since: since), forkParents: forkParents()) {
            for s in t.sessions { map[s] = t.sessions }
        }
        return map
    }

    public func forkParents() -> [String: String] {
        let rows = (try? store.rows("SELECT child, parent FROM fork WHERE parent IS NOT NULL")) ?? []
        return Dictionary(rows.compactMap { r in
            (r["child"] as? String).flatMap { c in (r["parent"] as? String).map { (c, $0) } }
        }, uniquingKeysWith: { a, _ in a })
    }

    /// Today's trails with their sessions, processes and links.
    public func trailsReport(now: Date = Date()) -> [[String: Any]] {
        let trails = Chaining.trails(chainEvents(since: Collector.localMidnightUTC(now)), forkParents: forkParents())
        let enc = JSONEncoder()
        return trails.map { t in
            let links = t.links.compactMap { (try? JSONSerialization.jsonObject(with: enc.encode($0))) as? [String: Any] }
            return ["sessions": t.sessions, "pids": t.pids, "links": links]
        }
    }

    public static func localMidnightUTC(_ now: Date = Date()) -> String {
        Clock.iso(Calendar.current.startOfDay(for: now))
    }

    public func status(now: Date = Date()) -> [String: Any] {
        let midnight = Collector.localMidnightUTC(now)
        let trails = Chaining.trails(chainEvents(since: midnight), forkParents: forkParents())
        var trailOf: [String: Int] = [:]
        for (i, t) in trails.enumerated() { for s in t.sessions { trailOf[s] = i + 1 } }

        let live = (try? store.rows("""
            SELECT r.pid, r.session_id, r.status, r.bridge, s.title, s.cwd, s.headless,
                   (SELECT max(ts) FROM prompt p WHERE p.session_id = r.session_id AND p.kind = 'human') AS last_human_at,
                   CASE WHEN EXISTS (SELECT 1 FROM event e WHERE e.session_id = r.session_id) THEN 'hooks'
                        ELSE 'registry_only' END AS evidence
            FROM registry r LEFT JOIN session s ON s.id = r.session_id
            WHERE r.gone_at IS NULL ORDER BY r.pid
            """)) ?? []
        let copied = (try? store.rows("SELECT count(*) AS n FROM copied"))?.first?["n"] as? Int ?? 0
        let prompts = (try? store.rows("SELECT provenance, count(*) AS n FROM prompt WHERE kind = 'human' AND ts >= ? GROUP BY provenance",
                                       [.text(midnight)])) ?? []
        let drops = (try? store.rows("SELECT reason, origin, count(*) AS sessions, sum(events) AS events FROM dropped GROUP BY reason, origin")) ?? []
        let counts = (try? store.rows("SELECT reason, origin, sum(n) AS n FROM drop_count WHERE day = ? GROUP BY reason, origin",
                                      [.text(String(Clock.iso(now).prefix(10)))])) ?? []
        let today = (try? store.rows("SELECT count(DISTINCT session_id) AS n FROM event WHERE ts >= ?", [.text(midnight)]))?
            .first?["n"] as? Int ?? 0
        // Sessions known only from the registry and their transcripts: prompts can be
        // backfilled, but without hook events there is no chain evidence for them.
        let registryOnly = (try? store.rows("""
            SELECT count(*) AS n FROM session s WHERE NOT EXISTS (SELECT 1 FROM event e WHERE e.session_id = s.id)
            AND EXISTS (SELECT 1 FROM prompt p WHERE p.session_id = s.id AND p.ts >= ?)
            """, [.text(midnight)]))?.first?["n"] as? Int ?? 0
        return [
            "collector": ["started_at": startedAt, "pid": Int(getpid()), "store": paths.store.path,
                          "spool_backlog": spoolBacklog(), "spool_failed_lines": failedSpoolLines()],
            "scope": ["config_dirs": scope.configDirs, "deny_paths": scope.denyPaths],
            "live": live.map { row -> [String: Any] in
                var r = row
                if let sid = row["session_id"] as? String { r["trail"] = trailOf[sid] ?? NSNull() }
                return r
            },
            "today": [
                "since": midnight, "sessions": today, "trails": trails.count,
                "sessions_without_chain_evidence": registryOnly,
                "human_prompts": Dictionary(uniqueKeysWithValues: prompts.compactMap { r in
                    (r["provenance"] as? String).map { ($0, r["n"] as? Int ?? 0) } }),
                "unattributed_drop_counts": counts,
                "copied_prompts_held": copied,
            ],
            "dropped_sessions": drops,
        ]
    }
}
