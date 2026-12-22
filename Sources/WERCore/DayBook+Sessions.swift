import Foundation

/// Sessions first (docs/plans/2026-11-20-sessions-first-proposal.md). Under the
/// `sessions` unit a Day lists the sessions the person worked in that Day, a group of
/// sessions counts as one, and the stack is how many of them are open at each moment.
///
/// The task and line store carries all of it: a session is its own task and line, a
/// group is a task whose line holds two or more sessions, and a manual session is a
/// name made by hand whose task holds none. The one new record is `session_close`.
extension DayBook {
    /// How a session came to be closed.
    public enum CloseHow: String, Sendable {
        /// Archived in its app (the Claude desktop app, Codex).
        case archived
        /// Its process ended (a terminal, Rex).
        case ended
        /// Close in We Eat Robots.
        case closed
        /// Done on its interval.
        case done
    }

    /// One session of a unit on the Day's list.
    struct ListedSession {
        var session: String
        var joinedAt: Double
        /// From joining to a close, again from the next own prompt to the next close.
        var open: [Span]
        /// Set while the session is closed at the end of what was computed.
        var closedAt: Double?
    }

    /// A row of the Day's list: a session or a group.
    struct ListedUnit {
        var line: String
        var sessions: [ListedSession]
        var open: SpanSet
        var joinedAt: Double
        var closedAt: Double?
    }

    func sessionsFirst(_ d: DayRow) -> Bool { d.policy.unit == .sessions }

    // MARK: Reads

    /// Each line's task in a Day: its kind, the session a `session` task was made for,
    /// how the line was named, and when it was created.
    func lineTasks(day: String) throws -> [String: (kind: String, session: String?, source: String, created: Double?, task: Int?)] {
        var out: [String: (kind: String, session: String?, source: String, created: Double?, task: Int?)] = [:]
        for r in try store.rows("""
            SELECT l.id, l.name_source, l.name_session, l.created_at, l.task_id, t.kind, t.session_id
            FROM line l LEFT JOIN task t ON t.id = l.task_id WHERE l.day_id = ?
            """, [.text(day)]) {
            guard let id = r["id"] as? String else { continue }
            let kind = r["kind"] as? String ?? (r["name_session"] != nil ? "session" : "named")
            out[id] = (kind, kind == "session" ? (r["session_id"] as? String ?? r["name_session"] as? String) : nil,
                       r["name_source"] as? String ?? "", Self.t(r["created_at"]), r["task_id"] as? Int)
        }
        return out
    }

    /// The lines in a Day of a name made by hand whose task holds no session. Empty
    /// under the task unit.
    func namedOnlyLines(_ d: DayRow) throws -> Set<String> {
        guard sessionsFirst(d) else { return [] }
        return Set(try store.rows("""
            SELECT l.id FROM line l JOIN task t ON t.id = l.task_id
            WHERE l.day_id = ? AND t.kind = 'named' AND l.name_source = 'typed'
            AND NOT EXISTS (SELECT 1 FROM task_source s WHERE s.task_id = t.id AND s.kind = 'session')
            """, [.text(d.id)]).compactMap { $0["id"] as? String })
    }

    /// When this store retired the coordination rules (backlog 141; the schema 10
    /// migration stores it). Nil in a store made since: nothing in it is coordination.
    public var coordinationUntil: Date? {
        get {
            if let cached = coordinationUntilCache { return cached }
            let s = (try? store.rows("SELECT value FROM meta WHERE key = 'coordination_until'"))?.first?["value"] as? String
            let d = s.flatMap(Clock.parse)
            coordinationUntilCache = .some(d)
            return d
        }
        set {
            coordinationUntilCache = .some(newValue)
            if let newValue {
                store.tryRun("INSERT OR REPLACE INTO meta(key, value) VALUES ('coordination_until', ?)", [.text(Clock.iso(newValue))])
            } else {
                store.tryRun("DELETE FROM meta WHERE key = 'coordination_until'")
            }
        }
    }

    /// What still reads as coordination (backlog 141): the intervals that started before
    /// the rules were retired on a name holding no session, and the lines whose every
    /// interval is one of those. Anything later on such a name is a manual session.
    func legacyCoordination(_ d: DayRow) throws -> (lines: Set<String>, intervals: Set<Int>) {
        guard let until = coordinationUntil?.timeIntervalSince1970 else { return ([], []) }
        let named = try namedOnlyLines(d)
        guard !named.isEmpty else { return ([], []) }
        var ids = Set<Int>(), old = Set<String>(), new = Set<String>()
        for iv in try intervals(day: d.id) {
            guard let line = iv.line, named.contains(line) else { continue }
            if iv.start < until { ids.insert(iv.id); old.insert(line) } else { new.insert(line) }
        }
        return (old.subtracting(new), ids)
    }

    /// The lines a grouping emptied (backlog 134): a session's own line whose session now
    /// belongs to another line of the Day, by that other line. Such a line takes no
    /// interval and stands in no picker; an interval picked on it runs on the other line.
    func emptiedLines(_ d: DayRow) throws -> [String: String] {
        guard sessionsFirst(d) else { return [:] }
        let belongs = try sessionLines(d)
        let st = try state(day: d.id)
        // The lines that still hold a session: attached there and not assigned elsewhere.
        let holding = Set(st.sessionLine.compactMap { s, l in belongs[s] == nil || belongs[s] == l ? l : nil })
        var out: [String: String] = [:]
        for (line, k) in try lineTasks(day: d.id) where k.kind == "session" && !holding.contains(line) {
            if let own = k.session, let now = belongs[own], now != line { out[line] = now }
        }
        return out
    }

    /// The manual sessions of a Day: names made by hand whose task holds no session,
    /// apart from the coordination activities of before the change.
    func manualLines(_ d: DayRow) throws -> Set<String> {
        try namedOnlyLines(d).subtracting(legacyCoordination(d).lines)
    }

    func closes(day: String) throws -> [String: [(at: Double, how: String)]] {
        var out: [String: [(at: Double, how: String)]] = [:]
        for r in try store.rows("SELECT session_id, at, how FROM session_close WHERE day_id = ? ORDER BY at", [.text(day)]) {
            guard let s = r["session_id"] as? String, let at = Self.t(r["at"]) else { continue }
            out[s, default: []].append((at, r["how"] as? String ?? ""))
        }
        return out
    }

    /// The person's own prompts of a Day, by session, in time order.
    func ownPromptTimes(_ d: DayRow, until end: Double) throws -> [String: [Double]] {
        var out: [String: [Double]] = [:]
        // Typed at the Mac or sent from the phone: both put a session on the list.
        let mine: (String, [Store.Value]) = d.policy.actors == .record
            ? (ownPrompts(.record).sql, ownPrompts(.record).args)
            : ("p.kind = 'human' AND (p.actor IN ('own', 'remote') OR (p.actor IS NULL AND p.ts < ?))", [.text(Clock.iso(actorSince))])
        for r in try store.rows("SELECT p.session_id, p.ts FROM prompt p WHERE \(mine.0) AND p.ts >= ? AND p.ts <= ? ORDER BY p.ts",
                                mine.1 + [.text(Clock.iso(d.openedAt)), .text(Self.iso(end))]) {
            if let s = r["session_id"] as? String, let t = Self.t(r["ts"]) { out[s, default: []].append(t) }
        }
        return out
    }

    /// When a session was open on the list: from `joined` to its first close after
    /// that, and again from each own prompt that follows a close.
    static func openSpans(joined: Double, prompts: [Double], closes: [Double], until end: Double) -> (spans: [Span], closedAt: Double?) {
        var spans: [Span] = []
        var from: Double? = joined
        var closedAt: Double?
        // A close and a prompt at one instant: the prompt came first, so the close holds.
        let events = prompts.filter { $0 > joined }.map { ($0, 0) } + closes.filter { $0 >= joined }.map { ($0, 1) }
        for (t, kind) in events.sorted(by: { ($0.0, $0.1) < ($1.0, $1.1) }) where t <= end {
            if kind == 1, let f = from {
                spans.append(Span(f, t))
                from = nil
                closedAt = t
            } else if kind == 0, from == nil {
                from = t
                closedAt = nil
            }
        }
        if let f = from { spans.append(Span(f, max(f, end))) }
        return (spans, closedAt)
    }

    /// The sessions of a Day that intervals were picked on, by line, each with the first
    /// such start (issue 185).
    func pickedSessions(day: String) throws -> [String: [String: Double]] {
        var out: [String: [String: Double]] = [:]
        for a in try actions(day: day) where a.kind == .select {
            guard let line = a.line, let s = a.session, out[line]?[s] == nil else { continue }
            out[line, default: [:]][s] = a.at
        }
        return out
    }

    /// The session an interval was picked on: the one its start's select names.
    func pickedSession(_ iv: IntervalRecord) throws -> String? {
        // The select is written at the start, or after it when the start was moved back
        // to when the chat opened (backlog 132).
        try actions(day: iv.day).first { $0.kind == .select && $0.line == iv.line && $0.at >= iv.start - 0.001 }?.session
    }

    /// The Day's list: each line that holds sessions, with the sessions that joined
    /// the Day (an own prompt in the Day, the session its line was opened for, or one an
    /// interval was picked on) and when each was open. A group's other sessions with no
    /// prompt that Day are not on it.
    func listedUnits(_ d: DayRow, ledger l: DayLedger, until end: Double) throws -> [ListedUnit] {
        let tasks = try lineTasks(day: d.id)
        let prompts = try ownPromptTimes(d, until: end)
        let closed = try closes(day: d.id)
        let assigned = try sessionLines(d)
        let manual = try manualLines(d)
        let picks = try pickedSessions(day: d.id)
        var out: [ListedUnit] = []
        for x in l.lines where x.state != "merged" {
            guard let k = tasks[x.id], k.source != "calendar" else { continue }
            var ids = x.sessions
            // The session a line was opened for, unless it has since joined a group.
            if let own = k.session, !ids.contains(own), assigned[own] == nil || assigned[own] == x.id { ids.append(own) }
            var sessions: [ListedSession] = []
            for sid in ids {
                // Picked for an interval before any prompt: the session joins with its line.
                let picked = k.session == sid ? (x.openSpans.first?.start ?? k.created) : picks[x.id]?[sid]
                guard let joined = [prompts[sid]?.first, picked].compactMap({ $0 }).min() else { continue }
                let o = Self.openSpans(joined: joined, prompts: prompts[sid] ?? [], closes: (closed[sid] ?? []).map(\.at), until: end)
                sessions.append(ListedSession(session: sid, joinedAt: joined, open: o.spans, closedAt: o.closedAt))
            }
            if sessions.isEmpty, manual.contains(x.id) {
                // A manual session is open while its line is: from the name's line opening
                // to Done, and again after a reopen.
                let spans = x.openSpans.map { Span($0.start, min($0.end, end)) }.filter { $0.end >= $0.start }
                guard let first = spans.first else { continue }
                out.append(ListedUnit(line: x.id, sessions: [], open: SpanSet(spans), joinedAt: first.start,
                                      closedAt: x.state == "done" ? spans.last?.end : nil))
                continue
            }
            guard !sessions.isEmpty else { continue }
            let open = SpanSet(sessions.flatMap(\.open))
            let allClosed = sessions.allSatisfy { $0.closedAt != nil }
            out.append(ListedUnit(line: x.id, sessions: sessions, open: open, joinedAt: sessions.map(\.joinedAt).min() ?? end,
                                  closedAt: allClosed ? sessions.compactMap(\.closedAt).max() : nil))
        }
        return out
    }

    /// The stack through the Day: one step up when a session or group joins or opens
    /// again, one down when it closes.
    static func stack(_ units: [ListedUnit], until end: Double) -> Flow.Stack {
        var deltas: [(Double, Int)] = []
        for u in units {
            for s in u.open.spans {
                deltas.append((s.start, 1))
                if s.end < end - 0.001 { deltas.append((s.end, -1)) }
            }
        }
        // At one instant a close counts before a join, so the count never overshoots.
        deltas.sort { ($0.0, $0.1) < ($1.0, $1.1) }
        var steps: [Flow.Stack.Step] = []
        var n = 0, peak = 0
        var peakAt: Double?
        for (t, delta) in deltas {
            n += delta
            if let last = steps.last, last.at == t { steps[steps.count - 1].open = n } else { steps.append(.init(at: t, open: n)) }
        }
        for s in steps where s.open > peak { peak = s.open; peakAt = s.at }
        return Flow.Stack(steps: steps, open: n, peak: peak, peakAt: peakAt, started: units.count,
                          closed: units.filter { $0.closedAt != nil }.count)
    }

    // MARK: Closing

    /// Records a close, once per session and instant.
    func recordClose(session sid: String, day: String, at t: Double, how: CloseHow) throws {
        try store.run("INSERT OR IGNORE INTO session_close(session_id, day_id, at, how) VALUES (?,?,?,?)",
                      [.text(sid), .text(day), .text(Self.iso(t)), .text(how.rawValue)])
    }

    /// Closes every session of a unit that is open on the list now. A manual session
    /// holds none: its line is done, and an interval picked on it again reopens it.
    func closeUnit(line: String, day d: DayRow, at t: Date, how: CloseHow) throws {
        let now = t.timeIntervalSince1970
        let units = try listedUnits(d, ledger: try ledger(d, now: t), until: now)
        guard let u = units.first(where: { $0.line == line }) else { return }
        if u.sessions.isEmpty {
            if try state(day: d.id).isOpen(line) { try append(day: d.id, at: t, kind: .done, line: line, origin: "manual") }
            return
        }
        for s in u.sessions where s.closedAt == nil { try recordClose(session: s.session, day: d.id, at: now, how: how) }
    }

    /// A manual session closed today opens again on its line (backlog 141), so its row
    /// and its time stay one.
    func reopenManual(line: String, day d: DayRow, at t: Date) throws {
        let st = try state(day: d.id)
        guard st.status[line] == .done, try manualLines(d).contains(line) else { return }
        try append(day: d.id, at: t, kind: .reopen, line: line, origin: "manual")
    }

    /// Close in We Eat Robots: a row of the list by its line (`L3`), or one session by
    /// its id. A later prompt in the session opens it again.
    public func close(line ref: String? = nil, session: String? = nil, at t: Date = Date()) throws {
        let d = try writableDay(at: t)
        guard sessionsFirst(d) else { throw BookError.invalid("closing a session belongs to a Day counted in sessions") }
        if let ref {
            let line = try resolveLine(ref, day: d.id)
            if let iv = try intervals(day: d.id).last(where: { $0.end == nil }), iv.line == line {
                throw BookError.invalid("an interval is running on it; Done closes it")
            }
            try closeUnit(line: line, day: d, at: t, how: .closed)
        } else if let session {
            let sid = try resolveSession(session, day: d.id)
            try recordClose(session: sid, day: d.id, at: t.timeIntervalSince1970, how: .closed)
        } else {
            throw BookError.invalid("close needs a line or a session")
        }
    }

    /// What the hosts show about the listed sessions: the desktop app's archive mark,
    /// Codex's archive time, and the end of a terminal's or Rex's process.
    public struct HostCloses: Sendable {
        /// Desktop chats by session id: archived or not, and the chat file's last write.
        public var desktop: [String: (archived: Bool, written: Double)]
        /// Archived Codex threads by id, with the time of archiving.
        public var codex: [String: Double]

        public init(desktop: [String: (archived: Bool, written: Double)] = [:], codex: [String: Double] = [:]) {
            self.desktop = desktop; self.codex = codex
        }
    }

    /// Records the closes the hosts show for the open Day's listed sessions. A session
    /// is closed once after its last own prompt: archived in the desktop app or Codex,
    /// or, in a terminal or Rex, when its last process has ended. A desktop session
    /// never closes on a process end (the app restarting ends them all). The close is
    /// dated by the host where it gives a time, never before the last prompt.
    public func detectCloses(now: Date, hosts: HostCloses) throws {
        guard let d = try currentDay(), sessionsFirst(d), d.openedAt <= now, now < d.releaseAt else { return }
        try detectCloses(in: d, until: now.timeIntervalSince1970, hosts: hosts)
    }

    /// The same for one Day up to `t`. A close the host dates after `t` is not one yet,
    /// so an earlier Day can be read again from what the hosts hold now.
    func detectCloses(in d: DayRow, until t: Double, hosts: HostCloses) throws {
        let prompts = try ownPromptTimes(d, until: t)
        let closed = try closes(day: d.id)
        var listed = Set(prompts.keys)
        for r in try store.rows("""
            SELECT coalesce(t.session_id, l.name_session) AS s FROM line l LEFT JOIN task t ON t.id = l.task_id
            WHERE l.day_id = ? AND coalesce(t.session_id, l.name_session) IS NOT NULL AND (t.kind IS NULL OR t.kind = 'session')
            """, [.text(d.id)]) {
            if let s = r["s"] as? String { listed.insert(s) }
        }
        for sid in listed.sorted() {
            let last = prompts[sid]?.last ?? d.openedAt.timeIntervalSince1970
            if let c = closed[sid]?.last, c.at >= last { continue }
            if let chat = hosts.desktop[sid] {
                if chat.archived, chat.written <= t { try recordClose(session: sid, day: d.id, at: max(last, chat.written), how: .archived) }
                continue
            }
            if try !store.rows("SELECT 1 FROM session WHERE id = ? AND tool = ?", [.text(sid), .text(CodexSource.tool)]).isEmpty {
                if let at = hosts.codex[sid], at <= t { try recordClose(session: sid, day: d.id, at: max(last, at), how: .archived) }
                continue
            }
            // A chat the desktop app hosts whose file is not known: no verdict.
            if try chatApp(sid, at: t) == DesktopShown.bundleId { continue }
            let rows = try store.rows("SELECT gone_at FROM registry WHERE session_id = ?", [.text(sid)])
            guard !rows.isEmpty, rows.allSatisfy({ $0["gone_at"] as? String != nil }),
                  let gone = rows.compactMap({ Self.t($0["gone_at"]) }).max(), gone >= last, gone <= t else { continue }
            try recordClose(session: sid, day: d.id, at: gone, how: .ended)
        }
    }

    // MARK: Groups

    /// Renames a group for good: its task takes the name, so the group carries it on
    /// later Days. A group under its parent session's title becomes a named task here.
    func nameGroup(line: String, name: String, at t: Date) throws {
        guard let id = try taskOfLine(line),
              try store.rows("SELECT count(*) AS n FROM task_source WHERE task_id = ? AND kind = 'session'", [.int(id)])
                .first?["n"] as? Int ?? 0 >= 2 else { return }
        try promote(line: line, at: t)
        try store.run("UPDATE task SET name = ?, name_key = ? WHERE id = ?", [.text(name), .text(Averages.nameKey(name)), .int(id)])
    }

    // MARK: Briefing a new chat

    /// The stretch in which a new desktop chat was briefed (backlog 132): from the chat's
    /// process start to its first prompt.
    struct Briefing: Equatable {
        var session: String
        var from: Double
        var to: Double
    }

    /// When a chat's process started, before `t`: the `SessionStart` that came last by
    /// then, at the start its process gives (`ps`'s local clock), or at the event when
    /// the two lie more than two minutes apart.
    func processStart(session sid: String, before t: Double) throws -> Double? {
        guard let r = try store.rows(
            "SELECT ts, process_start FROM event WHERE session_id = ? AND kind = 'SessionStart' AND ts <= ? ORDER BY ts DESC LIMIT 1",
            [.text(sid), .text(Self.iso(t))]).first, let ts = Self.t(r["ts"]) else { return nil }
        if let raw = r["process_start"] as? String {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = timeZone()
            f.dateFormat = "EEE MMM d HH:mm:ss yyyy"
            let spaced = raw.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
            if let p = f.date(from: spaced)?.timeIntervalSince1970, p <= ts, ts - p <= 120 { return p }
        }
        return ts
    }

    /// Whether a chat runs in the Claude desktop app.
    func isDesktopChat(_ sid: String, at t: Double) throws -> Bool {
        if try chatApp(sid, at: t) == DesktopShown.bundleId { return true }
        return try store.rows("SELECT entrypoint FROM session WHERE id = ?", [.text(sid)]).first?["entrypoint"] as? String
            == "claude-desktop"
    }

    /// The briefings of a Day: each desktop chat whose first prompt ever is one of the
    /// person's prompts of the Day (`prompts`, in time order), from its process start,
    /// no earlier than the Day's open, to that prompt.
    func briefings(_ d: DayRow, prompts: [LedgerInput.TypedPrompt], now: Date) throws -> [Briefing] {
        guard sessionsFirst(d) else { return [] }
        var seen = Set<String>(), out: [Briefing] = []
        for p in prompts where seen.insert(p.session).inserted {
            guard try store.rows("SELECT 1 FROM prompt WHERE session_id = ? AND kind = 'human' AND ts < ? LIMIT 1",
                                 [.text(p.session), .text(Self.iso(p.at))]).isEmpty,
                  try isDesktopChat(p.session, at: now.timeIntervalSince1970),
                  let start = try processStart(session: p.session, before: p.at) else { continue }
            let from = max(start, d.openedAt.timeIntervalSince1970)
            if from < p.at { out.append(Briefing(session: p.session, from: from, to: p.at)) }
        }
        return out
    }

    /// The focus record with a briefing read into it: while the desktop app is in front
    /// from the process start to the first prompt, the chat it names is the new one
    /// (the app writes a new chat's file only at that prompt, so it still names the chat
    /// shown before). A click into another chat ends the briefing there.
    static func briefed(_ focus: [FocusObservation], _ b: Briefing) -> [FocusObservation] {
        let desktop = DesktopShown.bundleId
        let atStart = focus.last { $0.at <= b.from }
        // The chat the app named when the new one opened: the one shown before it.
        var stale: String?? = atStart?.bundleId == desktop ? .some(atStart?.session) : nil
        var out = focus.filter { $0.at < b.from }
        if atStart?.bundleId == desktop {
            out.append(FocusObservation(at: b.from, bundleId: desktop, session: b.session, resolution: FocusResolution.desktopShown))
        }
        var open = true
        for f in focus where f.at >= b.from {
            guard open, f.at < b.to, f.bundleId == desktop else { out.append(f); continue }
            if stale == nil { stale = .some(f.session) }
            if f.session == nil || f.session == b.session || .some(f.session) == stale {
                out.append(FocusObservation(at: f.at, bundleId: desktop, session: b.session, resolution: FocusResolution.desktopShown))
            } else {
                open = false
                out.append(f)
            }
        }
        return out
    }

    // MARK: The offer

    /// How long the offer shows after the session came to the front (backlog 092, 098).
    static let offerS: Double = 60

    /// The interval offered on the session Tim goes to while nothing runs (backlog 092,
    /// 098): the session he clicks into, in the Claude desktop app, Rex, a terminal, or
    /// Codex, or the session he prompts, new or resumed, on the Day's list or not yet.
    /// Since the last interval or break ended, the session he went to last is offered
    /// from the moment it came to the front, for `offerS`; going to another session or
    /// app and back offers it again. The cross keeps that session quiet until the next
    /// interval or break. A bot's app, a bot's prompt, and one from the phone offer
    /// nothing. The caller shows it only at plain Home.
    func offer(_ d: DayRow, names: [String: (name: String, source: String)], now t: Double) throws -> Flow.Offer? {
        let ivs = try intervals(day: d.id), brs = try flowBreaks(day: d.id)
        if ivs.contains(where: { $0.end == nil && $0.start <= t }) || brs.contains(where: { $0.end == nil && $0.start <= t }) { return nil }
        let boundary = (ivs.compactMap(\.end) + brs.compactMap(\.end)).filter { $0 <= t }
            .reduce(d.openedAt.timeIntervalSince1970, max)
        let range: [Store.Value] = [.text(Self.iso(boundary)), .text(Self.iso(t))]
        // Each step to the front: a session, or nil for anything else (another app, a bot's app).
        var steps: [(at: Double, session: String?, back: Bool)] = []
        for r in try store.rows("SELECT at, session_id, resolution FROM focus WHERE at > ? AND at <= ?", range) {
            guard let at = Self.t(r["at"]) else { continue }
            let bots = r["resolution"] as? String == FocusResolution.botApp
            steps.append((at, bots ? nil : r["session_id"] as? String, false))
        }
        for r in try store.rows("""
            SELECT session_id, ts FROM prompt WHERE kind = 'human' AND COALESCE(actor, 'own') = 'own' AND ts > ? AND ts <= ?
            """, range) {
            if let at = Self.t(r["ts"]), let s = r["session_id"] as? String { steps.append((at, s, false)) }
        }
        // Coming back to the Mac goes to the session already in front: the first input
        // after a gap, with the last focus observation before it (backlog 098).
        for r in try store.rows("SELECT start_at FROM presence_span WHERE kind = 'input' AND start_at > ? AND start_at <= ?", range) {
            guard let at = Self.t(r["start_at"]) else { continue }
            let f = try store.rows("SELECT session_id, resolution FROM focus WHERE at <= ? ORDER BY at DESC, id DESC LIMIT 1",
                                   [.text(Self.iso(at))]).first
            steps.append((at, f?["resolution"] as? String == FocusResolution.botApp ? nil : f?["session_id"] as? String, true))
        }
        steps.sort { $0.at < $1.at }
        guard let last = steps.lastIndex(where: { $0.session != nil }), let session = steps[last].session else { return nil }
        var first = last
        // The stay runs back over steps of the same session, to a return at the latest.
        while first > 0, !steps[first].back, steps[first - 1].session == session { first -= 1 }
        let at = steps[first].at
        guard at >= t - Self.offerS else { return nil }
        if (try store.rows("SELECT value FROM meta WHERE key = 'offer_dismissed'")).first?["value"] as? String
            == Self.dismissKey(session: session, boundary: boundary) { return nil }
        let lines = try lineTasks(day: d.id)
        var line = lines.first { $0.value.session == session && ($0.value.kind == "session" || $0.value.source == "session") }?.key
        let ownName = line.flatMap { names[$0] }
        // A line a grouping emptied is no offer's: Start goes by the session, to its group (backlog 134).
        if let l = line, try emptiedLines(d)[l] != nil { line = nil }
        let named: (name: String, source: String)
        if let n = ownName { named = n }
        else {
            let s = try store.rows("SELECT title, cwd FROM session WHERE id = ?", [.text(session)]).first
            if let title = s?["title"] as? String, !title.isEmpty { named = (title, "session_title") }
            else if let c = s?["cwd"] as? String { named = ((c as NSString).lastPathComponent, "working_directory") }
            else { named = ("untitled", "none") }
        }
        let lastSprint = try store.rows("SELECT * FROM interval WHERE mode = 'sprint' ORDER BY id DESC LIMIT 1")
            .compactMap(Self.interval).first
        let g = LineGlyph.glyph(name: named.name, source: named.source)
        var o = Flow.Offer(line: line.map(DayExport.shortId), session: session, name: g.name,
                           app: try chatApp(session, at: t), mode: .sprint,
                           plannedS: lastSprint?.plannedS ?? 1500, presetsS: Self.presetsS, at: at, until: at + Self.offerS)
        // A new desktop chat: Start begins when the chat opened, so its briefing falls
        // inside the interval (backlog 132), never before the last interval or break.
        if let first = try store.rows("SELECT min(ts) AS ts FROM prompt WHERE session_id = ? AND kind = 'human'",
                                      [.text(session)]).first.flatMap({ Self.t($0["ts"]) }),
           first > boundary, try isDesktopChat(session, at: t),
           let start = try processStart(session: session, before: first) {
            let from = max(start, boundary)
            if from < at { o.from = from }
        }
        return o
    }

    /// What the cross remembers: the session and the start of its stretch.
    static func dismissKey(session: String, boundary: Double) -> String { "\(session)|\(Self.iso(boundary))" }

    /// The cross on the offer: the island does not ask again for that session in this stretch.
    public func dismissOffer(at t: Date = Date()) throws {
        guard let d = try currentDay(), d.openedAt <= t, t < d.releaseAt else { return }
        let l = try ledger(d, now: t)
        let now = t.timeIntervalSince1970
        guard let o = try offer(d, names: try lineNames(day: d.id, ledger: l), now: now), let session = o.session else { return }
        let boundary = (try intervals(day: d.id).compactMap(\.end) + flowBreaks(day: d.id).compactMap(\.end))
            .filter { $0 <= now }.reduce(d.openedAt.timeIntervalSince1970, max)
        try store.run("INSERT OR REPLACE INTO meta(key, value) VALUES ('offer_dismissed', ?)",
                      [.text(Self.dismissKey(session: session, boundary: boundary))])
    }
}
