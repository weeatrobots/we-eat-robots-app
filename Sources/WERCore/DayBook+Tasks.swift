import Foundation

/// A task as stored. It keeps its identity across Days and holds sources: the sessions
/// assigned to it, and folders whose sessions join it. A session nobody assigned has a
/// task of its own (`session`), shown under the session's title.
public struct TaskRecord: Sendable, Equatable {
    public enum Kind: String, Sendable, Codable { case named, session }

    public var id: Int
    public var name: String?
    public var kind: Kind
    /// The session a `session` task was made for.
    public var session: String?
    public var doneAt: Double?
}

/// Tasks and their sources (docs/plans/2026-11-16-tasks-and-island-proposal.md, "Task
/// model"). A Day's line names its task; a session's time counts on the line of its
/// task, resolved when the Day is read, so an assignment moves the session's time in
/// the open Day with it and nothing stored is rewritten.
extension DayBook {
    // MARK: Reads

    func task(_ id: Int) throws -> TaskRecord? {
        try store.rows("SELECT * FROM task WHERE id = ?", [.int(id)]).first.flatMap { r in
            guard let id = r["id"] as? Int, let kind = (r["kind"] as? String).flatMap(TaskRecord.Kind.init(rawValue:)) else { return nil }
            return TaskRecord(id: id, name: r["name"] as? String, kind: kind, session: r["session_id"] as? String,
                              doneAt: Self.t(r["done_at"]))
        }
    }

    func taskOfLine(_ line: String) throws -> Int? {
        try store.rows("SELECT task_id FROM line WHERE id = ?", [.text(line)]).first?["task_id"] as? Int
    }

    func taskOfSession(_ sid: String) throws -> (task: Int, origin: String)? {
        try store.rows("SELECT task_id, origin FROM task_source WHERE kind = 'session' AND key = ?", [.text(sid)]).first
            .flatMap { r in (r["task_id"] as? Int).map { ($0, r["origin"] as? String ?? "") } }
    }

    /// The open line of a task in a Day, the latest one, in the given line state.
    func openLine(ofTask task: Int, day: String, state st: LineState) throws -> String? {
        try store.rows("SELECT id FROM line WHERE day_id = ? AND task_id = ? ORDER BY n DESC", [.text(day), .int(task)])
            .compactMap { $0["id"] as? String }.first { st.isOpen($0) }
    }

    func sessionCwd(_ sid: String) throws -> String? {
        try store.rows("SELECT cwd FROM session WHERE id = ?", [.text(sid)]).first?["cwd"] as? String
    }

    /// The task of the folder rule that covers `cwd`: the rule on the folder itself or
    /// on the nearest folder above it.
    func folderTask(cwd: String?) throws -> Int? {
        guard let cwd, !cwd.isEmpty else { return nil }
        let path = Scope.components(cwd)
        var best: (depth: Int, task: Int)?
        for r in try store.rows("SELECT key, task_id FROM task_source WHERE kind = 'folder'") {
            guard let key = r["key"] as? String, let task = r["task_id"] as? Int else { continue }
            let folder = Scope.components(key)
            if Scope.isUnder(path, folder), folder.count > (best?.depth ?? -1) { best = (folder.count, task) }
        }
        return best?.task
    }

    /// The line of each assigned session's task in a Day, for the ledger. A released
    /// Day reads only the assignments made before its release.
    func sessionLines(_ d: DayRow) throws -> [String: String] {
        var out: [String: String] = [:]
        let before = d.releasedAt.map { Clock.iso($0) }
        for r in try store.rows("""
            SELECT s.key, l.id FROM task_source s JOIN line l ON l.task_id = s.task_id
            WHERE s.kind = 'session' AND l.day_id = ? AND (? IS NULL OR s.at < ?) ORDER BY l.n
            """, [.text(d.id), .text(before), .text(before)]) {
            if let s = r["key"] as? String, let l = r["id"] as? String { out[s] = l }
        }
        return out
    }

    // MARK: Writes

    func setSource(kind: String, key: String, task: Int, origin: String, at t: Date) throws {
        try store.run("INSERT OR REPLACE INTO task_source(kind, key, task_id, origin, at) VALUES (?,?,?,?,?)",
                      [.text(kind), .text(key), .int(task), .text(origin), .text(Clock.iso(t))])
    }

    func insertTask(name: String?, kind: TaskRecord.Kind, session: String?, at t: Date) throws -> Int {
        try store.run("INSERT INTO task(name, name_key, kind, session_id, created_at) VALUES (?,?,?,?,?)",
                      [.text(name), .text(name.map(Averages.nameKey)), .text(kind.rawValue), .text(session), .text(Clock.iso(t))])
        return (try store.rows("SELECT last_insert_rowid() AS id")).first?["id"] as? Int ?? 0
    }

    /// The task an unassigned session counts under: its own, made on first need.
    func ownTask(session sid: String, at t: Date) throws -> Int {
        if let id = try store.rows("SELECT id FROM task WHERE kind = 'session' AND session_id = ? ORDER BY id LIMIT 1", [.text(sid)])
            .first?["id"] as? Int { return id }
        return try insertTask(name: nil, kind: .session, session: sid, at: t)
    }

    /// The open task of a typed name, or a new one: a name that matches a task not yet
    /// done continues it.
    func namedTask(name: String, at t: Date) throws -> Int {
        let key = Averages.nameKey(name)
        if !key.isEmpty, let id = try store.rows("""
            SELECT id FROM task WHERE kind = 'named' AND name_key = ? AND done_at IS NULL ORDER BY id DESC LIMIT 1
            """, [.text(key)]).first?["id"] as? Int { return id }
        return try insertTask(name: name, kind: .named, session: nil, at: t)
    }

    /// The task a session's prompt counts toward, recorded as its source when new: the
    /// task it was assigned to; else the task of a session it continues or forks from;
    /// else the task of a folder rule over its working folder; else a task of its own.
    func resolveTask(session sid: String, mates: Set<String>, at t: Date) throws -> Int {
        if let known = try taskOfSession(sid) { return known.task }
        for mate in mates.sorted() {
            if let m = try taskOfSession(mate) {
                try setSource(kind: "session", key: sid, task: m.task, origin: "fork", at: t)
                return m.task
            }
        }
        if let f = try folderTask(cwd: try sessionCwd(sid)) {
            try setSource(kind: "session", key: sid, task: f, origin: "rule", at: t)
            return f
        }
        let own = try ownTask(session: sid, at: t)
        try setSource(kind: "session", key: sid, task: own, origin: "own", at: t)
        return own
    }

    /// A line for the task in the Day: its open one, or a new one opened at `t`.
    @discardableResult
    func ensureLine(task: Int, day: String, at t: Date) throws -> String {
        if let line = try openLine(ofTask: task, day: day, state: try state(day: day)) { return line }
        guard let rec = try self.task(task) else { throw BookError.invalid("no task \(task)") }
        let named = rec.kind == .named
        let line = try newLine(day: day, at: t, name: named ? rec.name : nil, source: named ? "typed" : "session",
                               session: named ? nil : rec.session, task: task)
        try append(day: day, at: t, kind: .open, line: line, origin: "task")
        try store.run("UPDATE task SET done_at = NULL WHERE id = ?", [.int(task)])
        return line
    }

    /// Done on a line marks its task done; a later prompt in one of its sessions opens it again.
    func markTaskDone(line: String, at t: Date) throws {
        try store.run("UPDATE task SET done_at = ? WHERE id = (SELECT task_id FROM line WHERE id = ?)",
                      [.text(Clock.iso(t)), .text(line)])
    }

    /// A session picked for an interval becomes a task under the session's title.
    func promote(line: String, at t: Date) throws {
        guard let id = try taskOfLine(line), let rec = try task(id), rec.kind == .session else { return }
        let title = try rec.session.flatMap { s in
            try store.rows("SELECT title, cwd FROM session WHERE id = ?", [.text(s)]).first
        }
        let name = (title?["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (title?["cwd"] as? String).map { ($0 as NSString).lastPathComponent } ?? "untitled"
        try store.run("UPDATE task SET kind = 'named', name = ?, name_key = ? WHERE id = ?",
                      [.text(name), .text(Averages.nameKey(name)), .int(id)])
        try store.run("UPDATE task_source SET origin = 'picked' WHERE kind = 'session' AND task_id = ? AND origin = 'own'", [.int(id)])
    }

    // MARK: Assignment

    /// A session by its id (or a unique start of it), or by the line (`L4`) of an
    /// unassigned session.
    func resolveSession(_ ref: String, day: String) throws -> String {
        if let line = try? resolveLine(ref, day: day), let t = try taskOfLine(line), let rec = try task(t),
           rec.kind == .session, let s = rec.session { return s }
        let hits = try store.rows("SELECT id FROM session WHERE id LIKE ? ESCAPE '\\'", [.text(Self.likePrefix(ref))])
            .compactMap { $0["id"] as? String }
        guard !ref.isEmpty, hits.count == 1 else { throw BookError.unknownSession(ref) }
        return hits[0]
    }

    static func likePrefix(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_") + "%"
    }

    struct Undo: Codable {
        struct Prior: Codable { var session: String; var task: Int?; var origin: String? }
        var session: String
        var task: Int
        var prior: [Prior]
        var folder: String?
        /// The folder rule the folder had before, if any.
        var folderPrior: Int?
        /// A task merge: the merged task, its line, and the folder rules that moved with it.
        var mergedTask: Int?
        var mergedLine: String?
        var mergedFolders: [String]?
    }

    func loadUndo() throws -> Undo? {
        guard let v = (try store.rows("SELECT value FROM meta WHERE key = 'task_undo'")).first?["value"] as? String else { return nil }
        return try? JSONDecoder().decode(Undo.self, from: Data(v.utf8))
    }

    func saveUndo(_ u: Undo?) throws {
        guard let u else { try store.run("DELETE FROM meta WHERE key = 'task_undo'"); return }
        try store.run("INSERT OR REPLACE INTO meta(key, value) VALUES ('task_undo', ?)",
                      [.text(String(decoding: try JSONEncoder().encode(u), as: UTF8.self))])
    }

    /// Assigns a session to the task of an open line, and remembers it: the session's
    /// time in the open Day counts on that task, and so does every later prompt in it.
    /// With `folder`, a rule is added too: every unassigned session in the session's
    /// working folder joins the task, and so does each new one started there.
    @discardableResult
    public func assign(session ref: String, to lineRef: String, folder: Bool = false, at t: Date = Date()) throws -> String {
        let d = try writableDay(at: t)
        let sid = try resolveSession(ref, day: d.id)
        let target = try resolveLine(lineRef, day: d.id)
        guard try state(day: d.id).isOpen(target) else { throw BookError.lineNotOpen(lineRef) }
        guard let taskId = try taskOfLine(target), let rec = try task(taskId) else {
            throw BookError.invalid("line \(lineRef) has no task")
        }
        // Sessions first: a session dropped on another makes a group under the name of
        // the one it was dropped on, which becomes a named task here.
        let grouping = sessionsFirst(d) && rec.kind == .session
        guard rec.kind == .named || grouping else { throw BookError.invalid("a session is assigned to a task, not to another session") }
        if grouping, rec.session == sid { throw BookError.invalid("a session cannot be grouped with itself") }
        try store.transaction {
            if grouping { try promote(line: target, at: t) }
            let earlier = try loadUndo().flatMap { $0.session == sid && $0.task == taskId ? $0 : nil }
            var undo = earlier ?? Undo(session: sid, task: taskId, prior: [], folder: nil, folderPrior: nil)
            let prior = try taskOfSession(sid)
            if earlier == nil {
                undo.prior.append(.init(session: sid, task: prior?.task, origin: prior?.origin))
            }
            try setSource(kind: "session", key: sid, task: taskId, origin: "assigned", at: t)
            // Its forks go with it: a fork filed under the session's own task would keep
            // that task's line, and its lane, open under the session's name (backlog 153).
            if let p = prior, p.task != taskId, let own = try task(p.task), own.kind == .session, own.session == sid {
                for r in try store.rows("SELECT key FROM task_source WHERE kind = 'session' AND task_id = ? AND origin = 'fork' AND key != ?",
                                        [.int(p.task), .text(sid)]) {
                    guard let fork = r["key"] as? String else { continue }
                    if !undo.prior.contains(where: { $0.session == fork }) {
                        undo.prior.append(.init(session: fork, task: p.task, origin: "fork"))
                    }
                    try setSource(kind: "session", key: fork, task: taskId, origin: "fork", at: t)
                }
            }
            if folder, let cwd = try sessionCwd(sid), !cwd.isEmpty, undo.folder == nil {
                let key = Scope.canonical(cwd)
                undo.folder = key
                undo.folderPrior = try store.rows("SELECT task_id FROM task_source WHERE kind = 'folder' AND key = ?", [.text(key)])
                    .first?["task_id"] as? Int
                try setSource(kind: "folder", key: key, task: taskId, origin: "rule", at: t)
                // Sessions in the folder that nobody assigned join the task too.
                let root = Scope.components(key)
                for r in try store.rows("""
                    SELECT s.key, s.task_id, s.origin, x.cwd FROM task_source s JOIN session x ON x.id = s.key
                    WHERE s.kind = 'session' AND s.origin = 'own'
                    """) {
                    guard let other = r["key"] as? String, other != sid, let cwd = r["cwd"] as? String,
                          Scope.isUnder(Scope.components(cwd), root) else { continue }
                    undo.prior.append(.init(session: other, task: r["task_id"] as? Int, origin: r["origin"] as? String))
                    try setSource(kind: "session", key: other, task: taskId, origin: "rule", at: t)
                }
            }
            try saveUndo(undo)
        }
        return sid
    }

    /// Moves a session back to the unassigned sessions, under a task of its own.
    public func unassign(session ref: String, at t: Date = Date()) throws {
        let d = try writableDay(at: t)
        let sid = try resolveSession(ref, day: d.id)
        try store.transaction {
            let prior = try taskOfSession(sid)
            let own = try ownTask(session: sid, at: t)
            try setSource(kind: "session", key: sid, task: own, origin: "own", at: t)
            try ensureLine(task: own, day: d.id, at: t)
            try saveUndo(Undo(session: sid, task: own, prior: [.init(session: sid, task: prior?.task, origin: prior?.origin)],
                              folder: nil, folderPrior: nil))
        }
    }

    /// Merges the task of one open line into the task of another: its sessions and
    /// folder rules move there, and its time in the open Day counts on that task. The
    /// merged task is closed; Undo opens it again.
    public func mergeTask(_ fromRef: String, into intoRef: String, at t: Date = Date()) throws {
        let d = try writableDay(at: t)
        let from = try resolveLine(fromRef, day: d.id), into = try resolveLine(intoRef, day: d.id)
        guard from != into else { throw BookError.invalid("a task cannot merge into itself") }
        let st = try state(day: d.id)
        guard st.isOpen(from) else { throw BookError.lineNotOpen(fromRef) }
        guard st.isOpen(into) else { throw BookError.lineNotOpen(intoRef) }
        guard let a = try taskOfLine(from), let b = try taskOfLine(into), a != b, let target = try task(b) else {
            throw BookError.invalid("both lines need a task of their own")
        }
        let grouping = sessionsFirst(d) && target.kind == .session
        guard target.kind == .named || grouping else { throw BookError.invalid("a task merges into a task, not into a session") }
        try store.transaction {
            if grouping { try promote(line: into, at: t) }
            var undo = Undo(session: "", task: b, prior: [], folder: nil, folderPrior: nil, mergedTask: a, mergedLine: from,
                            mergedFolders: [])
            for r in try store.rows("SELECT kind, key, origin FROM task_source WHERE task_id = ?", [.int(a)]) {
                guard let kind = r["kind"] as? String, let key = r["key"] as? String else { continue }
                if kind == "session" {
                    undo.prior.append(.init(session: key, task: a, origin: r["origin"] as? String))
                } else {
                    undo.mergedFolders?.append(key)
                }
            }
            try store.run("UPDATE task_source SET task_id = ?, at = ? WHERE task_id = ?", [.int(b), .text(Clock.iso(t)), .int(a)])
            try append(day: d.id, at: t, kind: .merge, line: from, other: into, origin: "task")
            try store.run("UPDATE task SET done_at = ? WHERE id = ?", [.text(Clock.iso(t)), .int(a)])
            try saveUndo(undo)
        }
    }

    /// Opens a done line again, and its task with it.
    public func reopen(_ ref: String, at t: Date = Date()) throws {
        let d = try writableDay(at: t)
        let line = try resolveLine(ref, day: d.id)
        guard try state(day: d.id).status[line] == .done else { throw BookError.invalid("line \(ref) is not done") }
        try store.transaction {
            try append(day: d.id, at: t, kind: .reopen, line: line, origin: "manual")
            try store.run("UPDATE task SET done_at = NULL WHERE id = (SELECT task_id FROM line WHERE id = ?)", [.text(line)])
        }
    }

    /// Takes back the last assignment or merge: each session returns to the task it had,
    /// a folder rule added with it goes, and a merged task opens again.
    public func undoAssignment(at t: Date = Date()) throws {
        guard let u = try loadUndo() else { throw BookError.invalid("no assignment to undo") }
        let d = try writableDay(at: t)
        try store.transaction {
            if let merged = u.mergedTask, let line = u.mergedLine {
                try store.run("UPDATE task SET done_at = NULL WHERE id = ?", [.int(merged)])
                if try state(day: d.id).status[line] == .merged {
                    try append(day: d.id, at: t, kind: .reopen, line: line, origin: "task")
                }
                for folder in u.mergedFolders ?? [] {
                    try setSource(kind: "folder", key: folder, task: merged, origin: "rule", at: t)
                }
            }
            for p in u.prior {
                if let task = p.task {
                    try setSource(kind: "session", key: p.session, task: task, origin: p.origin ?? "own", at: t)
                    try ensureLine(task: task, day: d.id, at: t)
                } else {
                    try store.run("DELETE FROM task_source WHERE kind = 'session' AND key = ?", [.text(p.session)])
                }
            }
            if let folder = u.folder {
                if let before = u.folderPrior {
                    try setSource(kind: "folder", key: folder, task: before, origin: "rule", at: t)
                } else {
                    try store.run("DELETE FROM task_source WHERE kind = 'folder' AND key = ?", [.text(folder)])
                }
            }
            try saveUndo(nil)
        }
    }

    /// The last assignment while it can be taken back, for the island.
    public func lastAssignment(day: String, names: [String: (name: String, source: String)]) throws -> Flow.Assigned? {
        guard let u = try loadUndo(), let rec = try task(u.task), rec.kind == .named,
              let line = try openLine(ofTask: u.task, day: day, state: try state(day: day)) else { return nil }
        if let merged = u.mergedLine {
            return Flow.Assigned(session: "", title: names[merged]?.name ?? "untitled", line: DayExport.shortId(line),
                                 task: names[line]?.name ?? rec.name ?? "untitled", folder: nil, folderRule: false, merged: true)
        }
        let row = try store.rows("SELECT title, cwd FROM session WHERE id = ?", [.text(u.session)]).first
        let cwd = row?["cwd"] as? String
        let title = (row?["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? cwd.map { ($0 as NSString).lastPathComponent } ?? "untitled"
        return Flow.Assigned(session: u.session, title: title, line: DayExport.shortId(line),
                        task: names[line]?.name ?? rec.name ?? "untitled",
                        folder: cwd.flatMap { $0.isEmpty ? nil : ($0 as NSString).lastPathComponent }, folderRule: u.folder != nil)
    }

    /// The island closed: the confirmation line goes, and with it the way back.
    public func clearUndo() throws { try saveUndo(nil) }

    // MARK: Backfill

    /// Gives the lines of the open Day their tasks, once, on a store that predates
    /// tasks: a typed line the task of its name, a session's line a task of the
    /// session's own with every session on it as a source. The open Day is then counted
    /// under the `interval_first` attribution. Released Days stay as they are.
    func backfillTasks() throws {
        guard (try store.rows("SELECT 1 FROM meta WHERE key = 'tasks_backfilled'")).isEmpty else { return }
        try store.transaction {
            for d in try days() where d.releasedAt == nil {
                let st = try state(day: d.id)
                for r in try store.rows("SELECT * FROM line WHERE day_id = ? AND task_id IS NULL ORDER BY n", [.text(d.id)]) {
                    guard let line = r["id"] as? String, let at = (r["created_at"] as? String).flatMap(Clock.parse) else { continue }
                    var task: Int?
                    if let owner = r["name_session"] as? String {
                        let own = try ownTask(session: owner, at: at)
                        for (s, l) in st.sessionLine where l == line {
                            if try taskOfSession(s) == nil {
                                try setSource(kind: "session", key: s, task: own, origin: s == owner ? "own" : "fork", at: at)
                            }
                        }
                        if try taskOfSession(owner) == nil { try setSource(kind: "session", key: owner, task: own, origin: "own", at: at) }
                        task = own
                    } else if let name = r["name"] as? String, ["typed", "manual"].contains(r["name_source"] as? String ?? "") {
                        task = try namedTask(name: name, at: at)
                    }
                    if let task { try store.run("UPDATE line SET task_id = ? WHERE id = ?", [.int(task), .text(line)]) }
                }
                if d.policy.attribution != .intervalFirst {
                    var policy = d.policy
                    policy.attribution = .intervalFirst
                    try store.run("UPDATE day SET policy = ? WHERE id = ?",
                                  [.text(String(decoding: try JSONEncoder().encode(policy), as: UTF8.self)), .text(d.id)])
                }
            }
            try store.run("INSERT OR REPLACE INTO meta(key, value) VALUES ('tasks_backfilled', ?)", [.text(Clock.iso())])
        }
    }
}
