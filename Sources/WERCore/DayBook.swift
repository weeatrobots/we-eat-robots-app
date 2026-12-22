import Foundation

/// Optional `settings.json` beside the store. Read when a Day opens (its policy is then
/// frozen into the Day) and when a Day is exported. A missing file means the defaults;
/// an unreadable one is an error.
public struct Settings: Sendable {
    public var policy = DayPolicy()
    public var exportDir: URL?
    /// How the strip app's covers hold: `dev` (always escapable; the default) or
    /// `full` (the concept's cover, which needs Tim's go before it is used).
    public var enforcement = "dev"
    /// The Today report's span, local `HH:MM` (work hours by default).
    public var reportStart = "09:00"
    public var reportEnd = "18:00"
    /// Calendar meetings: off until Tim grants the Calendars permission and enables it.
    public var calendarEnabled = false
    /// The calendars read, by identifier; empty reads every calendar.
    public var calendars: [String] = []
    /// The calendar a confirmed hard stop is written to, by identifier (backlog 154); nil writes none.
    public var hardStopCalendar: String?
    /// Apps the person has given to the bots, by bundle id (`bot_apps`). A turn in a
    /// chat one of them hosts is a bot's, and time with one in front counts toward no
    /// task. Empty unless the person fills it; the app names none.
    public var botApps: [String] = []
    /// The time-block ledger (`time_blocks.ledger`), which the collector imports
    /// on its own when the file changes and every few minutes (backlog 063). Unset: no
    /// automatic import.
    public var timeBlocksLedger: URL?

    public static func load(_ paths: Paths) throws -> Settings {
        guard FileManager.default.fileExists(atPath: paths.settings.path) else { return Settings() }
        let data = try Data(contentsOf: paths.settings)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DayBook.BookError.settings("settings.json is not an object")
        }
        var s = Settings()
        if let p = obj["policy"] {
            s.policy = try JSONDecoder().decode(DayPolicy.self, from: JSONSerialization.data(withJSONObject: p))
            // A settings file that names no attribution means the current rule; only a
            // stored Day without the field keeps the earlier one.
            if (p as? [String: Any])?["attribution"] == nil { s.policy.attribution = DayPolicy().attribution }
            if (p as? [String: Any])?["actors"] == nil { s.policy.actors = DayPolicy().actors }
            if (p as? [String: Any])?["unit"] == nil { s.policy.unit = DayPolicy().unit }
            // The same for the usual finish: a settings file that does not name the rule means the current one.
            if ((p as? [String: Any])?["end_of_day"] as? [String: Any])?["usual_applies"] == nil {
                s.policy.endOfDay.usualApplies = EndOfDayPolicy().usualApplies
            }
            // And for the hard stop that only tightens (backlog 149).
            if ((p as? [String: Any])?["end_of_day"] as? [String: Any])?["tighten_only"] == nil {
                s.policy.endOfDay.tightenOnly = EndOfDayPolicy().tightenOnly
            }
        }
        try s.policy.validate()
        if let dir = obj["export_dir"] as? String, !dir.isEmpty {
            s.exportDir = URL(fileURLWithPath: (dir as NSString).expandingTildeInPath)
        }
        if let e = obj["enforcement"] as? String {
            guard ["dev", "full"].contains(e) else { throw DayBook.BookError.settings("enforcement must be dev or full") }
            s.enforcement = e
        }
        if let r = obj["report"] as? [String: Any] {
            for (k, v) in [("start", r["start"]), ("end", r["end"])] {
                guard let v else { continue }
                guard let c = v as? String, EndOfDay.parseClock(c) != nil else {
                    throw DayBook.BookError.settings("report.\(k) must be HH:MM")
                }
                if k == "start" { s.reportStart = c } else { s.reportEnd = c }
            }
        }
        if let c = obj["calendar"] as? [String: Any] {
            s.calendarEnabled = c["enabled"] as? Bool ?? false
            s.calendars = c["calendars"] as? [String] ?? []
            s.hardStopCalendar = (c["hard_stop"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        }
        if let apps = obj["bot_apps"] {
            guard let list = apps as? [String] else { throw DayBook.BookError.settings("bot_apps must be a list of bundle ids") }
            s.botApps = list.filter { !$0.isEmpty }
        }
        if let tb = obj["time_blocks"] {
            guard let t = tb as? [String: Any], (t["ledger"] == nil || t["ledger"] is String) else {
                throw DayBook.BookError.settings("time_blocks.ledger must be a path")
            }
            if let path = t["ledger"] as? String, !path.isEmpty {
                s.timeBlocksLedger = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            }
        }
        return s
    }
}

/// The Day, its lines and the observations the ledger is computed from, kept in the
/// store. Line decisions (open, attach, merge, ...) are appended to `line_action`;
/// state is always the replay of those actions (`LineState`).
public final class DayBook {
    public let store: Store
    public let paths: Paths
    /// The zone a new Day stores; tests set it.
    public var timeZone: () -> TimeZone = { TimeZone.current }
    /// The attribution a new Day freezes instead of the settings' one; tests of the
    /// earlier rule set it.
    public var newDayAttribution: DayPolicy.Attribution?
    /// The unit a new Day freezes instead of the settings' one; tests of the task rules set it.
    public var newDayUnit: DayPolicy.Unit?
    var actorSinceCache: Date?
    var coordinationUntilCache: Date??
    /// Skydive's process runs, as the last sample saw it.
    public var agentRuns = false
    /// The person's own input during a committed break that has no cover.
    var touched: (id: Int, seconds: Double)?

    public enum BookError: Error, CustomStringConvertible, Equatable {
        case settings(String)
        case noDay
        case unknownLine(String)
        case lineNotOpen(String)
        case unknownSession(String)
        case invalid(String)
        case corruptDay(String, String)
        case export(String)
        /// A correction aimed at a released Day: its export is written and it stays as it was.
        case frozen(String)

        public var description: String {
            switch self {
            case .settings(let m): return "settings: \(m)"
            case .noDay: return "no Day is open"
            case .unknownLine(let l): return "no line \(l) in the current Day"
            case .lineNotOpen(let l): return "line \(l) is not open"
            case .unknownSession(let s): return "no session \(s) on an open line"
            case .invalid(let m): return m
            case .corruptDay(let id, let what): return "stored Day \(id) is unreadable: \(what)"
            case .export(let m): return "export: \(m)"
            case .frozen(let id):
                return "Day \(id) is released and frozen; corrections of released Days wait for a revision policy"
            }
        }
    }

    public struct DayRow: Sendable, Equatable {
        public let id: String
        public let label: String
        public let tz: TimeZone
        public let openedAt: Date
        public let releaseAt: Date
        public let releasedAt: Date?
        public let policy: DayPolicy
        public let openedBy: String
    }

    /// Prompts and presence older than this never open a Day: the instant phase 3
    /// first ran on this store.
    public private(set) var floor: Date

    public init(store: Store, paths: Paths, now: Date = Date()) throws {
        self.store = store
        self.paths = paths
        if let f = (try store.rows("SELECT value FROM meta WHERE key = 'day_floor'")).first?["value"] as? String,
           let d = Clock.parse(f) {
            floor = d
        } else {
            try store.run("INSERT INTO meta(key, value) VALUES ('day_floor', ?)", [.text(Clock.iso(now))])
            floor = now
        }
        try loadOpenSpans()
        try backfillTasks()
    }

    // MARK: Days

    /// A stored Day, or a `corruptDay` error naming it: a Day that cannot be read is
    /// never skipped, since skipping it would let a second Day open over its span.
    func row(_ r: [String: Any]) throws -> DayRow {
        let id = r["id"] as? String ?? "?"
        func corrupt(_ what: String) -> BookError { .corruptDay(id, what) }
        guard let label = r["label"] as? String else { throw corrupt("label") }
        guard let tz = (r["tz"] as? String).flatMap(TimeZone.init(identifier:)) else { throw corrupt("tz") }
        guard let opened = (r["opened_at"] as? String).flatMap(Clock.parse) else { throw corrupt("opened_at") }
        guard let release = (r["release_at"] as? String).flatMap(Clock.parse) else { throw corrupt("release_at") }
        let policy: DayPolicy
        do {
            policy = try JSONDecoder().decode(DayPolicy.self, from: Data((r["policy"] as? String ?? "").utf8))
            try policy.validate()
        } catch {
            throw corrupt("policy (\(error))")
        }
        var releasedAt: Date?
        if let s = r["released_at"] as? String {
            guard let d = Clock.parse(s) else { throw corrupt("released_at") }
            releasedAt = d
        }
        return DayRow(id: id, label: label, tz: tz, openedAt: opened, releaseAt: release, releasedAt: releasedAt,
                      policy: policy, openedBy: r["opened_by"] as? String ?? "")
    }

    public func days() throws -> [DayRow] {
        try store.rows("SELECT * FROM day ORDER BY opened_at").map(row)
    }

    public func day(id: String) throws -> DayRow? {
        try store.rows("SELECT * FROM day WHERE id = ?", [.text(id)]).map(row).first
    }

    /// The Day whose span holds `t`, opened or not yet released.
    public func day(containing t: Date) throws -> DayRow? {
        try store.rows("SELECT * FROM day WHERE opened_at <= ? AND release_at > ? ORDER BY opened_at DESC LIMIT 1",
                       [.text(Clock.iso(t)), .text(Clock.iso(t))]).map(row).first
    }

    /// The Day that is open now (not released).
    public func currentDay() throws -> DayRow? {
        try store.rows("SELECT * FROM day WHERE released_at IS NULL ORDER BY opened_at DESC LIMIT 1").map(row).first
    }

    /// The Day for an opening signal at `t` (Present input, a human prompt, a manual
    /// action), opening one when none holds `t`. A signal earlier than the open Day's
    /// opening but after the previous release moves the opening back. Nil before the
    /// floor or inside a Day already released.
    @discardableResult
    public func ensureDay(at t: Date, cause: String) throws -> DayRow? {
        guard t >= floor else { return nil }
        if let d = try day(containing: t) { return d.releasedAt == nil ? d : nil }
        if let open = try currentDay(), open.releaseAt > t,
           try open.policy.release(atOrBefore: open.releaseAt.addingTimeInterval(-1), tz: open.tz) <= t {
            try store.run("UPDATE day SET opened_at = ?, opened_by = ? WHERE id = ?",
                          [.text(Clock.iso(t)), .text(cause), .text(open.id)])
            return try day(id: open.id)
        }
        let settings = try Settings.load(paths)
        let tz = timeZone()
        var policy = settings.policy
        if let a = newDayAttribution { policy.attribution = a }
        if let u = newDayUnit { policy.unit = u }
        let label = try policy.label(openedAt: t, tz: tz)
        let existing = try store.rows("SELECT count(*) AS n FROM day WHERE label = ?", [.text(label)]).first?["n"] as? Int ?? 0
        let id = existing == 0 ? label : "\(label)-\(existing + 1)"
        let policyJSON = String(decoding: try JSONEncoder().encode(policy), as: UTF8.self)
        try store.run("""
            INSERT INTO day(id, label, tz, opened_at, opened_by, release_at, policy) VALUES (?,?,?,?,?,?,?)
            """, [.text(id), .text(label), .text(tz.identifier), .text(Clock.iso(t)), .text(cause),
                  .text(Clock.iso(try policy.release(after: t, tz: tz))), .text(policyJSON)])
        return try day(id: id)
    }

    /// Releases every Day whose release time has passed: open lines close unfinished,
    /// and a running interval carries on into the next Day (`carryOver`).
    /// Returns the released Days; the caller exports them.
    @discardableResult
    public func releaseDue(now: Date = Date()) throws -> [DayRow] {
        let due = try store.rows("SELECT * FROM day WHERE released_at IS NULL AND release_at <= ?",
                                 [.text(Clock.iso(now))]).map(row)
        for d in due {
            var carried: IntervalRecord?
            try store.transaction {
                carried = try releaseFlow(d)
                try append(day: d.id, at: d.releaseAt, kind: .release, origin: "release")
                try store.run("UPDATE day SET released_at = ? WHERE id = ?", [.text(Clock.iso(d.releaseAt)), .text(d.id)])
            }
            if let iv = carried { try carryOver(iv, from: d, now: now) }
        }
        return try due.compactMap { try day(id: $0.id) }
    }

    // MARK: Lines

    func append(day: String, at: Date, kind: LineAction.Kind, line: String? = nil, other: String? = nil,
                session: String? = nil, origin: String) throws {
        try store.run("""
            INSERT INTO line_action(day_id, at, kind, line_id, other_line_id, session_id, origin, recorded_at)
            VALUES (?,?,?,?,?,?,?,?)
            """, [.text(day), .text(Clock.iso(at)), .text(kind.rawValue), .text(line), .text(other), .text(session),
                  .text(origin), .text(Clock.iso())])
    }

    public func actions(day: String) throws -> [LineAction] {
        try store.rows("SELECT * FROM line_action WHERE day_id = ? ORDER BY at, seq", [.text(day)]).compactMap { r in
            guard let at = (r["at"] as? String).flatMap(Clock.parse),
                  let kind = (r["kind"] as? String).flatMap(LineAction.Kind.init(rawValue:)) else { return nil }
            return LineAction(at: at.timeIntervalSince1970, kind: kind, line: r["line_id"] as? String,
                              other: r["other_line_id"] as? String, session: r["session_id"] as? String)
        }
    }

    public func state(day: String) throws -> LineState {
        var st = LineState()
        for a in try actions(day: day) { st.apply(a) }
        return st
    }

    func newLine(day: String, at: Date, name: String?, source: String, session: String?, task: Int? = nil) throws -> String {
        let n = (try store.rows("SELECT coalesce(max(n), 0) + 1 AS n FROM line WHERE day_id = ?", [.text(day)]))
            .first?["n"] as? Int ?? 1
        let id = "\(day)/L\(n)"
        try store.run("INSERT INTO line(id, day_id, n, name, name_source, name_session, created_at, task_id) VALUES (?,?,?,?,?,?,?,?)",
                      [.text(id), .text(day), .int(n), .text(name), .text(source), .text(session), .text(Clock.iso(at)), .int(task)])
        return id
    }

    /// `L3`, `3`, or a full line id of the given Day.
    public func resolveLine(_ ref: String, day: String) throws -> String {
        let n = Int(ref.hasPrefix("L") || ref.hasPrefix("l") ? String(ref.dropFirst()) : ref)
        let id = n.map { "\(day)/L\($0)" } ?? ref
        guard (try store.rows("SELECT 1 FROM line WHERE id = ? AND day_id = ?", [.text(id), .text(day)])).isEmpty == false
        else { throw BookError.unknownLine(ref) }
        return id
    }

    /// Attaches sessions on their human prompts: each prompt not yet handled, after the
    /// floor, in time order. A session already on an open line stays there; otherwise
    /// it joins the open line of a session it is chained to (`trailMates`), the most
    /// recently attached one, or a new line named from the session.
    ///
    /// Whose a prompt is follows the rule of the Day it falls in (`DayPolicy.actors`).
    /// Under `front`, a prompt waits for its verdict, and the ones after it wait behind
    /// it so sessions attach in time order; a bot's prompt attaches nothing and opens no
    /// Day; the person's own and their remote ones attach. Under `record`, the earlier
    /// rule, every typed prompt of a Claude Code chat attaches, as it did.
    public func handlePrompts(trailMates: (String) -> [String]) throws {
        let prompts = try store.rows("""
            SELECT p.uuid, p.session_id, p.ts, p.actor, s.tool FROM prompt p LEFT JOIN session s ON s.id = p.session_id
            WHERE p.kind = 'human' AND p.ts >= ? AND NOT EXISTS (SELECT 1 FROM day_prompt d WHERE d.uuid = p.uuid)
            ORDER BY p.ts
            """, [.text(Clock.iso(floor))])
        var newDayRule: DayPolicy.Actors?
        for p in prompts {
            guard let uuid = p["uuid"] as? String, let sid = p["session_id"] as? String,
                  let t = (p["ts"] as? String).flatMap(Clock.parse) else { continue }
            var rule = try day(containing: t)?.policy.actors
            if rule == nil {
                if newDayRule == nil { newDayRule = try Settings.load(paths).policy.actors }
                rule = newDayRule
            }
            var skipped: String?
            if rule == .record {
                if p["tool"] != nil { skipped = "other_tool" }
            } else {
                guard let actor = p["actor"] as? String ?? (t < actorSince ? PromptActor.own : nil) else { break }
                if actor == PromptActor.bot { skipped = "bot" }
            }
            if let skipped {
                try store.run("INSERT OR IGNORE INTO day_prompt(uuid, day_id, outcome, handled_at) VALUES (?,NULL,?,?)",
                              [.text(uuid), .text(skipped), .text(Clock.iso())])
                continue
            }
            let outcome: String
            var dayId: String?
            if let d = try ensureDay(at: t, cause: "human_prompt") {
                dayId = d.id
                outcome = try attach(session: sid, at: t, day: d.id, trailMates: trailMates)
            } else {
                outcome = "after_release"
            }
            try store.run("INSERT OR IGNORE INTO day_prompt(uuid, day_id, outcome, handled_at) VALUES (?,?,?,?)",
                          [.text(uuid), .text(dayId), .text(outcome), .text(Clock.iso())])
        }
    }

    struct ActionRow { let seq: Int; let action: LineAction; let origin: String }

    func actionRows(day: String) throws -> [ActionRow] {
        try store.rows("SELECT * FROM line_action WHERE day_id = ? ORDER BY at, seq", [.text(day)]).compactMap { r in
            guard let seq = r["seq"] as? Int, let at = (r["at"] as? String).flatMap(Clock.parse),
                  let kind = (r["kind"] as? String).flatMap(LineAction.Kind.init(rawValue:)) else { return nil }
            return ActionRow(seq: seq, action: LineAction(at: at.timeIntervalSince1970, kind: kind, line: r["line_id"] as? String,
                                                          other: r["other_line_id"] as? String, session: r["session_id"] as? String),
                             origin: r["origin"] as? String ?? "")
        }
    }

    /// Decides a prompt on the line state at its own time, so a prompt that arrives
    /// late (backfilled from a transcript) is judged on the Day as it stood then.
    /// When later actions already involve the session or its trail, a decision now
    /// could contradict them. One case is settled: the session's later decision was an
    /// automatic open of a new line, with nothing about the session, its trail or that
    /// line in between, and no trail mate on an open line at the prompt's time; that
    /// open and attach move back to the prompt, ids kept. Any
    /// other case is held as `pending_reconciliation`, visible in the export and the
    /// day check, and nothing is rewritten.
    func attach(session sid: String, at t: Date, day: String, trailMates: (String) -> [String]) throws -> String {
        let rows = try actionRows(day: day)
        let tt = t.timeIntervalSince1970
        var st = LineState()
        for r in rows where r.action.at <= tt { st.apply(r.action) }
        if st.isOpen(st.sessionLine[sid]) { return "on_open_line" }
        let mates = Set(trailMates(sid)).subtracting([sid])
        let later = rows.filter { $0.action.at > tt }
        // The session on a select is the one an interval was picked on (issue 185): no
        // decision about where it belongs.
        func involvesTrail(_ r: ActionRow) -> Bool {
            r.action.kind != .select && (r.action.session.map { mates.contains($0) || $0 == sid } ?? false)
        }
        // The open line of a trail mate at the prompt's time, which the session joins.
        var chained: String?
        for r in rows where r.action.at <= tt && (r.action.kind == .attach || r.action.kind == .move) {
            guard let s = r.action.session, mates.contains(s), let line = st.sessionLine[s], st.isOpen(line) else { continue }
            chained = line
        }
        if let first = later.first(where: { $0.action.kind != .select && $0.action.session == sid }) {
            // Moving the later automatic open back is right only when, at the prompt's
            // time, no trail mate's open line would have taken the session instead.
            if chained == nil, first.origin == "prompt", first.action.kind == .attach, let line = first.action.line,
               let open = later.first(where: { $0.action.kind == .open && $0.action.line == line }),
               open.origin == "prompt", open.action.at == first.action.at,
               !later.contains(where: { r in
                   r.action.at <= first.action.at && r.seq != first.seq && r.seq != open.seq
                       && (involvesTrail(r) || r.action.line == line || r.action.other == line) }) {
                try store.transaction {
                    for seq in [open.seq, first.seq] {
                        try store.run("UPDATE line_action SET at = ? WHERE seq = ?", [.text(Clock.iso(t)), .int(seq)])
                    }
                    try store.run("UPDATE line SET created_at = ? WHERE id = ?", [.text(Clock.iso(t)), .text(line)])
                }
                return "moved_earlier"
            }
            return "pending_reconciliation"
        }
        if later.contains(where: involvesTrail) { return "pending_reconciliation" }
        // The session's task decides its line: the task it was assigned to, the task of a
        // session it continues or forks from, a folder rule's task, or a task of its own.
        let known = try taskOfSession(sid)
        var mateHasTask = false
        for mate in mates where try taskOfSession(mate) != nil { mateHasTask = true }
        if known == nil, !mateHasTask, let line = chained {
            // A trail mate on a line from before tasks: the session joins that line.
            try append(day: day, at: t, kind: .attach, line: line, session: sid, origin: "chain")
            if let lineTask = try taskOfLine(line) { try setSource(kind: "session", key: sid, task: lineTask, origin: "fork", at: t) }
            return "chained"
        }
        let task = try resolveTask(session: sid, mates: mates, at: t)
        if let line = try openLine(ofTask: task, day: day, state: st) {
            let viaMate = try known == nil && taskOfSession(sid)?.origin == "fork"
            try append(day: day, at: t, kind: .attach, line: line, session: sid, origin: viaMate ? "chain" : "task")
            return viaMate ? "chained" : "joined_task"
        }
        try store.transaction {
            let rec = try self.task(task)
            let named = rec?.kind == .named
            let line = try newLine(day: day, at: t, name: named ? rec?.name : nil, source: named ? "typed" : "session",
                                   session: named ? nil : sid, task: task)
            try append(day: day, at: t, kind: .open, line: line, origin: "prompt")
            try append(day: day, at: t, kind: .attach, line: line, session: sid, origin: "prompt")
            try store.run("UPDATE task SET done_at = NULL WHERE id = ?", [.int(task)])
        }
        return "opened"
    }

    /// Prompts held for reconciliation in a Day: session and time, for the export.
    public func pendingPrompts(day: String) throws -> [(session: String, at: String)] {
        try store.rows("""
            SELECT p.session_id, p.ts FROM day_prompt d JOIN prompt p ON p.uuid = d.uuid
            WHERE d.day_id = ? AND d.outcome = 'pending_reconciliation' ORDER BY p.ts
            """, [.text(day)]).compactMap { r in
            (r["session_id"] as? String).flatMap { s in (r["ts"] as? String).map { (s, $0) } }
        }
    }

    /// A line opened by hand becomes the active line.
    @discardableResult
    public func openLine(name: String, at t: Date = Date()) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw BookError.invalid("a line needs a name") }
        let d = try openDayForManual(t)
        return try store.transaction {
            let line = try typedLine(name: trimmed, day: d.id, at: t)
            try append(day: d.id, at: t, kind: .select, line: line, origin: "manual")
            return line
        }
    }

    /// A task for the Day with no time on it yet: the open line of the task the typed
    /// name continues, or a new one. Nothing is picked; time reaches the task through
    /// an interval or a session assigned to it.
    public func addTask(name: String, at t: Date = Date()) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw BookError.invalid("a task needs a name") }
        let d = try openDayForManual(t)
        return try store.transaction { try typedLine(name: trimmed, day: d.id, at: t) }
    }

    /// A chat as a task for the Day with no time on it yet: its task gets a line here,
    /// and a chat nobody assigned becomes a task under its title, as it does when an
    /// interval starts on it. Nothing is picked and nothing starts.
    public func addTask(session: String, at t: Date = Date()) throws -> String {
        let d = try openDayForManual(t)
        return try store.transaction {
            let line = try chatLine(session, day: d.id, at: t)
            try promote(line: line, at: t)
            return line
        }
    }

    /// The line of a chat from any Day, by its id or a unique start of it: the open
    /// line of its task (its own when nobody assigned it), or a new one.
    func chatLine(_ session: String, day: String, at t: Date) throws -> String {
        let sid = try knownSession(session)
        let parents = Set(try store.rows("SELECT parent FROM fork WHERE child = ?", [.text(sid)])
            .compactMap { $0["parent"] as? String })
        return try ensureLine(task: try resolveTask(session: sid, mates: parents, at: t), day: day, at: t)
    }

    /// The one session whose id starts with `ref`.
    func knownSession(_ ref: String) throws -> String {
        let hits = try store.rows("SELECT id FROM session WHERE id LIKE ? ESCAPE '\\'", [.text(Self.likePrefix(ref))])
            .compactMap { $0["id"] as? String }
        guard !ref.isEmpty, hits.count == 1 else { throw BookError.unknownSession(ref) }
        return hits[0]
    }

    /// The line of a typed name in the Day: the open line of the task that name
    /// continues, or a new line for it (and a new task when no open task has the name).
    func typedLine(name: String, day: String, at t: Date) throws -> String {
        let task = try namedTask(name: name, at: t)
        let st = try state(day: day)
        if let open = try openLine(ofTask: task, day: day, state: st) { return open }
        // Under sessions, a manual session closed today opens again (backlog 141).
        if let d = try self.day(id: day), sessionsFirst(d), let closed = try store.rows(
            "SELECT id FROM line WHERE day_id = ? AND task_id = ? ORDER BY n DESC LIMIT 1", [.text(day), .int(task)]
        ).first?["id"] as? String, st.status[closed] == .done, try manualLines(d).contains(closed) {
            try append(day: day, at: t, kind: .reopen, line: closed, origin: "manual")
            return closed
        }
        let line = try newLine(day: day, at: t, name: name, source: "typed", session: nil, task: task)
        try append(day: day, at: t, kind: .open, line: line, origin: "manual")
        return line
    }

    /// The Day a manual action at `t` belongs to, opened if none holds `t`; an action
    /// inside a released Day fails as frozen.
    func openDayForManual(_ t: Date) throws -> DayRow {
        if let d = try day(containing: t), d.releasedAt != nil { throw BookError.frozen(d.id) }
        guard let d = try ensureDay(at: t, cause: "manual") else { throw BookError.noDay }
        return d
    }

    public func done(_ ref: String, at t: Date = Date()) throws {
        let d = try openDayForManual(t)
        let line = try resolveLine(ref, day: d.id)
        guard try state(day: d.id).isOpen(line) else { throw BookError.lineNotOpen(ref) }
        try append(day: d.id, at: t, kind: .done, line: line, origin: "manual")
        try markTaskDone(line: line, at: t)
    }

    public func select(_ ref: String, at t: Date = Date()) throws {
        let d = try openDayForManual(t)
        let line = try resolveLine(ref, day: d.id)
        guard try state(day: d.id).isOpen(line) else { throw BookError.lineNotOpen(ref) }
        try append(day: d.id, at: t, kind: .select, line: line, origin: "manual")
    }

    /// Moves the sessions of `from` into `into` from now on; `from` closes.
    public func merge(_ fromRef: String, into intoRef: String, at t: Date = Date()) throws {
        let d = try openDayForManual(t)
        let from = try resolveLine(fromRef, day: d.id), into = try resolveLine(intoRef, day: d.id)
        guard from != into else { throw BookError.invalid("a line cannot merge into itself") }
        let st = try state(day: d.id)
        guard st.isOpen(from) else { throw BookError.lineNotOpen(fromRef) }
        guard st.isOpen(into) else { throw BookError.lineNotOpen(intoRef) }
        try append(day: d.id, at: t, kind: .merge, line: from, other: into, origin: "manual")
    }

    /// Moves sessions off their line: back to the line each was merged from (which
    /// reopens), or together onto one new line named from the first of them.
    @discardableResult
    public func split(sessions refs: [String], at t: Date = Date()) throws -> [String] {
        let d = try openDayForManual(t)
        let st = try state(day: d.id)
        let sessions = try refs.map { ref -> String in
            let hits = st.sessionLine.keys.filter { $0.hasPrefix(ref) && st.isOpen(st.sessionLine[$0]) }
            guard hits.count == 1 else { throw BookError.unknownSession(ref) }
            return hits[0]
        }
        return try store.transaction {
            var targets: [String] = []
            var newLine: String?
            for s in sessions {
                if let back = st.mergedFrom[s]?.first, st.status[back] == .merged || targets.contains(back) {
                    if !targets.contains(back) { try append(day: d.id, at: t, kind: .reopen, line: back, origin: "manual") }
                    try append(day: d.id, at: t, kind: .move, other: back, session: s, origin: "manual")
                    targets.append(back)
                } else {
                    if newLine == nil {
                        newLine = try self.newLine(day: d.id, at: t, name: nil, source: "session", session: s)
                        try append(day: d.id, at: t, kind: .open, line: newLine, origin: "manual")
                    }
                    try append(day: d.id, at: t, kind: .move, other: newLine, session: s, origin: "manual")
                    targets.append(newLine!)
                }
            }
            return targets
        }
    }

    // MARK: Presence and focus

    struct OpenSpan { var id: Int; var start: Date; var end: Date }
    var current: [String: OpenSpan] = [:]
    var lastSample: Date?
    /// The turns in progress of the last window asked for (`agentSpansBySession`).
    var turnCache: (from: String, to: String, spans: [String: [Span]])?
    /// The Day before the open one, as Home's start of the day shows it; built once per Day.
    var yesterdayCache: (day: String, value: Flow.Yesterday?)?
    /// Chats from earlier Days for Preparation's field, kept for half a minute.
    var earlierChats: (day: String?, bucket: Int, chats: [Flow.Earlier])?
    /// Each chat's app by bundle ID, read for half a minute at a time; "" is a chat whose app is unknown.
    var chatApps: (bucket: Int, apps: [String: String])?
    var lastWake: Date?
    /// The sleep the system announced and has not woken from yet (backlog 073).
    var openSleep: OpenSpan?

    func loadOpenSpans() throws {
        // A wake not yet followed by a key-down keeps masking pointer input after a restart.
        if let w = (try store.rows("SELECT start_at FROM presence_span WHERE kind = 'wake' ORDER BY start_at DESC LIMIT 1"))
            .first?["start_at"] as? String {
            lastWake = Clock.parse(w)
        }
        for kind in ["input", "key", "locked", "display_sleep", "mic"] {
            if let r = try store.rows("SELECT id, start_at, end_at FROM presence_span WHERE kind = ? ORDER BY id DESC LIMIT 1",
                                      [.text(kind)]).first,
               let id = r["id"] as? Int, let s = (r["start_at"] as? String).flatMap(Clock.parse),
               let e = (r["end_at"] as? String).flatMap(Clock.parse) {
                // a span from before the latest wake does not continue across it
                if let w = lastWake, s <= w { continue }
                current[kind] = OpenSpan(id: id, start: s, end: e)
            }
        }
    }

    /// Extends the kind's latest span to `t` when it ended less than `gap` before,
    /// else starts a new span at `start`.
    func extend(_ kind: String, to t: Date, from start: Date, gap: TimeInterval) throws {
        if var c = current[kind], t.timeIntervalSince(c.end) < gap {
            guard t > c.end else { return }
            c.end = t
            try store.run("UPDATE presence_span SET end_at = ? WHERE id = ?", [.text(Clock.iso(t)), .int(c.id)])
            current[kind] = c
        } else {
            if let c = current[kind], start <= c.end { return }
            try store.run("INSERT INTO presence_span(kind, start_at, end_at) VALUES (?,?,?)",
                          [.text(kind), .text(Clock.iso(start)), .text(Clock.iso(t))])
            let id = (try store.rows("SELECT last_insert_rowid() AS id")).first?["id"] as? Int ?? 0
            current[kind] = OpenSpan(id: id, start: start, end: t)
        }
    }

    /// One sample of the no-permission presence readings: seconds since any input and
    /// since a key-down (counters only), the screen-lock flag, display sleep, and
    /// whether some app runs the microphone. Input points closer than 60 s join one
    /// span. New input opens the Day; the microphone does not. The microphone is kept
    /// only while the screen is unlocked and awake, so a lock still reads as away.
    public func recordSample(now: Date, idleAny: TimeInterval, idleKey: TimeInterval, locked: Bool, displayAsleep: Bool,
                             micInUse: Bool = false, inCall: Bool = false, agentPosted: Bool = false) throws {
        let prev = lastSample
        lastSample = now
        try settleSleep(now: now, prev: prev)
        let lastInput = now.addingTimeInterval(-max(0, idleAny))
        let lastKey = now.addingTimeInterval(-max(0, idleKey))
        let afterWake = lastWake.map { lastInput > $0 } ?? true
        // Pointer input after a wake counts only once a key has been pressed since it.
        let keyedSinceWake = lastWake.map { lastKey > $0 } ?? true
        let fresh = current["input"].map { lastInput.timeIntervalSince($0.end) > 0.5 } ?? true
        if fresh && afterWake {
            try extend("input", to: lastInput, from: lastInput, gap: 60)
            if !locked && !displayAsleep && keyedSinceWake {
                try ensureDay(at: lastInput, cause: "input")
            }
        }
        if (current["key"].map { lastKey.timeIntervalSince($0.end) > 0.5 } ?? true) && (lastWake.map { lastKey > $0 } ?? true) {
            try extend("key", to: lastKey, from: lastKey, gap: 60)
        }
        let continuous = prev.map { now.timeIntervalSince($0) <= 3 } ?? false
        for (kind, on) in [("locked", locked), ("display_sleep", displayAsleep), ("mic", micInUse && !locked && !displayAsleep),
                           ("call", inCall && !locked), ("agent", agentPosted)] where on {
            try extend(kind, to: now, from: continuous ? prev! : now, gap: continuous ? 3.5 : 0)
        }
    }

    /// The system is about to sleep (a closed lid, the Apple menu's Sleep, or idle):
    /// a `sleep` span from now that the wake ends (backlog 073).
    public func recordSleep(at t: Date) throws {
        try store.run("INSERT INTO presence_span(kind, start_at, end_at) VALUES ('sleep', ?, ?)",
                      [.text(Clock.iso(t)), .text(Clock.iso(t))])
        let id = (try store.rows("SELECT last_insert_rowid() AS id")).first?["id"] as? Int ?? 0
        openSleep = OpenSpan(id: id, start: t, end: t)
    }

    /// Ends the announced sleep at `t`.
    func closeSleep(at t: Date) throws {
        guard let s = openSleep else { return }
        openSleep = nil
        guard t > s.start else { return }
        try store.run("UPDATE presence_span SET end_at = ? WHERE id = ?", [.text(Clock.iso(t)), .int(s.id)])
    }

    /// A sample after an announced sleep: the first one after a pause in the ticks since
    /// the announcement ends the sleep there, should it come before the wake's notification. Ticks that go on
    /// for ten seconds after the announcement mean the sleep never came, and the span
    /// keeps no length.
    func settleSleep(now: Date, prev: Date?) throws {
        guard let s = openSleep else { return }
        if let prev, now.timeIntervalSince(max(prev, s.start)) > 3, prev <= s.start.addingTimeInterval(10) {
            try closeSleep(at: now)
        } else if now.timeIntervalSince(s.start) > 10 {
            openSleep = nil
        }
    }

    /// A system wake: pointer input after it counts only from the next key-down, and
    /// spans in progress do not continue across it. It ends an announced sleep.
    public func recordWake(at t: Date) throws {
        try closeSleep(at: t)
        try store.run("INSERT INTO presence_span(kind, start_at, end_at) VALUES ('wake', ?, ?)",
                      [.text(Clock.iso(t)), .text(Clock.iso(t))])
        current["input"] = nil
        current["key"] = nil
        current["locked"] = nil
        current["display_sleep"] = nil
        current["mic"] = nil
        lastSample = nil
        lastWake = t
    }

    /// Records the frontmost app and the session in front when either changes.
    public func recordFocus(at t: Date, bundleId: String?, session: String?, resolution: String) throws {
        let last = try store.rows("SELECT bundle_id, session_id, resolution FROM focus ORDER BY id DESC LIMIT 1").first
        if let last, last["bundle_id"] as? String == bundleId, last["session_id"] as? String == session,
           last["resolution"] as? String == resolution { return }
        try store.run("INSERT INTO focus(at, bundle_id, session_id, resolution) VALUES (?,?,?,?)",
                      [.text(Clock.iso(t)), .text(bundleId), .text(session), .text(resolution)])
    }

    // MARK: Ledger

    /// The ledger of a Day, computed under the Day's frozen policy, up to its release
    /// or `now`.
    public func ledger(_ d: DayRow, now: Date = Date()) throws -> DayLedger {
        let w = window(d, now: now)
        let start = w.start, end = w.end
        let endIso = Clock.iso(Date(timeIntervalSince1970: end))
        let p = try presence(d, now: now)
        var focus: [FocusObservation] = []
        let before = try store.rows("SELECT * FROM focus WHERE at < ? ORDER BY id DESC LIMIT 1", [.text(Clock.iso(d.openedAt))])
        let within = try store.rows("SELECT * FROM focus WHERE at >= ? AND at <= ? ORDER BY at, id",
                                    [.text(Clock.iso(d.openedAt)), .text(endIso)])
        for r in before + within {
            guard let at = (r["at"] as? String).flatMap(Clock.parse) else { continue }
            focus.append(.init(at: max(at.timeIntervalSince1970, start), bundleId: r["bundle_id"] as? String,
                               session: r["session_id"] as? String, resolution: r["resolution"] as? String ?? ""))
        }
        // An interval from before the coordination rules were retired keeps reading as one
        // on its own line; a coordination interval of today has no line, so each session it
        // touches keeps its own time.
        let legacy = try legacyCoordination(d).intervals
        let taskIntervals = try intervals(day: d.id).map {
            LedgerInput.TaskInterval(span: Span($0.start, max($0.start, min($0.end ?? end, end))), line: $0.line,
                                     coordination: legacy.contains($0.id))
        }
        // The prompts the person typed at this Mac, under the Day's own rule.
        let own = ownPrompts(d.policy.actors)
        let typed = try store.rows("SELECT p.session_id, p.ts FROM prompt p WHERE \(own.sql) AND p.ts >= ? AND p.ts <= ? ORDER BY p.ts",
                                   own.args + [.text(Clock.iso(d.openedAt)), .text(endIso)]).compactMap { r -> LedgerInput.TypedPrompt? in
            guard let s = r["session_id"] as? String, let t = (r["ts"] as? String).flatMap(Clock.parse) else { return nil }
            return LedgerInput.TypedPrompt(at: t.timeIntervalSince1970, session: s)
        }
        // A new desktop chat's briefing counts on it (backlog 132).
        for b in try briefings(d, prompts: typed, now: now) { focus = Self.briefed(focus, b) }
        var input = LedgerInput(window: w, policy: d.policy, actions: try actions(day: d.id), focus: focus, presence: p,
                                corrections: try corrections(d), intervals: taskIntervals, prompts: typed)
        return Ledger.compute(input)
    }

    /// The Day's computed window: its open to its release, or to `now`.
    public func window(_ d: DayRow, now: Date) -> Span {
        Span(d.openedAt.timeIntervalSince1970,
             min(d.releasedAt ?? d.releaseAt, max(now, d.openedAt)).timeIntervalSince1970)
    }

    /// The presence observations the Day is computed from, taken breaks included.
    public func presence(_ d: DayRow, now: Date) throws -> PresenceObservations {
        let w = window(d, now: now)
        let start = w.start, end = w.end
        let reach = Clock.iso(Date(timeIntervalSince1970: start - d.policy.presentSeconds - 1))
        let endIso = Clock.iso(Date(timeIntervalSince1970: end))
        var p = PresenceObservations()
        for r in try store.rows("SELECT kind, start_at, end_at FROM presence_span WHERE end_at >= ? AND start_at <= ?",
                                [.text(reach), .text(endIso)]) {
            guard let s = (r["start_at"] as? String).flatMap(Clock.parse)?.timeIntervalSince1970,
                  let e = (r["end_at"] as? String).flatMap(Clock.parse)?.timeIntervalSince1970 else { continue }
            switch r["kind"] as? String {
            case "input": p.input.append(Span(s, e))
            case "key": p.key.append(Span(s, e))
            case "wake": p.wakes.append(s)
            case "locked": p.locked.append(Span(s, e))
            case "display_sleep": p.displaySleep.append(Span(s, e))
            case "sleep": p.sleep.append(Span(s, e))
            case "mic": p.mic.append(Span(s, e))
            case "break": p.breaks.append(Span(s, e))
            default: break
            }
        }
        // A wake before the lookback still masks pointer input until its first key, and
        // a key after the window can end a mask that started inside it.
        if let w = try store.rows("SELECT start_at FROM presence_span WHERE kind = 'wake' AND start_at < ? ORDER BY start_at DESC LIMIT 1",
                                  [.text(reach)]).first?["start_at"] as? String, let wt = Clock.parse(w) {
            p.wakes.append(wt.timeIntervalSince1970)
            if let k = try store.rows("SELECT start_at FROM presence_span WHERE kind = 'key' AND start_at >= ? ORDER BY start_at LIMIT 1",
                                      [.text(w)]).first?["start_at"] as? String, let kt = Clock.parse(k) {
                p.key.append(Span(kt.timeIntervalSince1970, kt.timeIntervalSince1970))
            }
        }
        if let k = try store.rows("SELECT start_at FROM presence_span WHERE kind = 'key' AND start_at > ? ORDER BY start_at LIMIT 1",
                                  [.text(endIso)]).first?["start_at"] as? String, let t = Clock.parse(k) {
            p.key.append(Span(t.timeIntervalSince1970, t.timeIntervalSince1970))
        }
        p.agent = try agentSpans(from: Clock.iso(d.openedAt), to: endIso)
        for b in try breaks(day: d.id) { p.breaks.append(b.span(now: end)) }
        // Sports and other activities away from the screen are rest, on whichever Day
        // their time falls (`wer add --kind sports`, the imported time blocks).
        for r in try store.rows("SELECT start_at, end_at FROM manual_block WHERE kind IN ('sports', 'other') AND end_at > ? AND start_at < ?",
                                [.text(Clock.iso(d.openedAt)), .text(endIso)]) {
            guard let s = Self.t(r["start_at"]), let e = Self.t(r["end_at"]) else { continue }
            p.breaks.append(Span(max(s, start), min(e, end)))
        }
        // The hard stop's lock depends on the stored actions only, never on presence.
        p.dayLocked = EndOfDay.state(try stopActions(day: d.id), policy: d.policy.endOfDay, now: end, windowEnd: end,
                                     release: (d.releasedAt ?? d.releaseAt).timeIntervalSince1970,
                                     present: SpanSet()).lockedSpans
        return p
    }

    /// Turns in progress from hook events: from a `UserPromptSubmit` to the session's
    /// next `Stop` or `SessionEnd`, clipped to the window; a turn that began before the
    /// window is seeded from the session's last turn event before it. A turn with no
    /// end runs to the end of the window while the session's process is live in the
    /// registry, else to its last event. Subagent events take no part.
    func agentSpans(from: String, to: String) throws -> [Span] {
        SpanSet(try agentSpansBySession(from: from, to: to).values.flatMap { $0 }).spans
    }
}
