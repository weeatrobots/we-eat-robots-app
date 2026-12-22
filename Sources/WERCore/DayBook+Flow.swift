import Foundation

/// An interval as stored: a Timebox or Sprint the user started.
public struct IntervalRecord: Sendable, Equatable {
    public var id: Int
    public var day: String
    /// The task's full line id, if the interval has one.
    public var line: String?
    public var mode: Flow.Mode
    public var plannedS: Double
    public var start: Double
    /// Nil while it runs.
    public var end: Double?
    /// `limit`, `task_done`, `end`, `departure`, `break`, `release`.
    public var endedBy: String?
    /// Set once a Timebox reached its limit: when its committed break starts.
    public var graceUntil: Double?
    /// On no session of its own: an overlay on the sessions it touches.
    public var coordination = false
}

/// A break of the interval model as stored (a `rest_break` row with a kind).
public struct FlowBreak: Sendable, Equatable {
    public var id: Int
    public var kind: Flow.BreakKind
    public var start: Double
    public var plannedEnd: Double
    public var end: Double?
    public var dueAtStartS: Double
    public var continueAt: Double?
    /// `timer`, `user`, `way_out`, `input`, `release`.
    public var endedBy: String?

    /// Nothing was due at its start: it has no countdown.
    public var openEnded: Bool { plannedEnd <= start + 0.5 }

    func span(now: Double) -> Span { Span(start, end ?? max(start, now)) }
}

/// Everything the interval model's rules read at one instant of a Day.
struct FlowContext {
    let day: DayBook.DayRow
    let window: Span
    /// The Day's frozen accounting, with the live grace length and way out.
    let rest: RestPolicy
    let intervals: [IntervalRecord]
    let breaks: [FlowBreak]
    /// Every break of the Day, the run model's included.
    let breakSpans: SpanSet
    /// The screen lock and display sleep.
    let blocked: SpanSet
    /// The screen lock, display sleep, and system sleep, for the closed lid (backlog 073).
    let lid: [Span]
    let nudges: [Rhythm.NudgeAnswer]
    let spans: Rhythm.Spans
    let points: [Rhythm.Point]
    let carry: Double
    /// The calendar meetings that hold a soft finish's question (`DayBook.finishHolds`).
    var finishHolds: [Span] = []

    var now: Double { window.end }
    var running: IntervalRecord? { intervals.last { $0.end == nil } }
    var breakNow: FlowBreak? { breaks.last { $0.end == nil } }
    var due: Double { Rhythm.due(points, at: now) }
    var nudgeLevel: Double { Rhythm.nudgeLevel(points: points, answers: nudges, strongS: rest.strongS, stepS: rest.stepS) }
    var nudgeRaised: Bool { breakNow == nil && due >= nudgeLevel }
    var question: Rhythm.Gap? { running == nil ? nil : spans.question }

    func extra(_ b: FlowBreak) -> Double {
        Rhythm.extraRest(start: b.start, plannedEnd: b.plannedEnd, end: b.end,
                         firstInputAfterPlanned: spans.firstInput(after: b.plannedEnd), now: now)
    }
}

/// The interval model on a Day: intervals, the rest balance, the presence question,
/// breaks and the strong nudge (docs/plans/2026-11-15-we-eat-robots-v1.md). Its rules
/// are `Rhythm`'s; this extension stores the decisions and builds `Flow`.
extension DayBook {
    static let coordinationOrigin = "coordination"

    static let presetsS: [Double] = [10, 15, 25, 45, 50, 60, 90].map { $0 * 60 }

    // MARK: Reads

    public func intervals(day: String) throws -> [IntervalRecord] {
        try store.rows("SELECT * FROM interval WHERE day_id = ? ORDER BY start_at, id", [.text(day)]).compactMap(Self.interval)
    }

    static func interval(_ r: [String: Any]) -> IntervalRecord? {
        guard let id = r["id"] as? Int, let day = r["day_id"] as? String, let s = t(r["start_at"]),
              let mode = (r["mode"] as? String).flatMap(Flow.Mode.init(rawValue:)),
              let planned = r["planned_s"] as? Double ?? (r["planned_s"] as? Int).map(Double.init) else { return nil }
        return IntervalRecord(id: id, day: day, line: r["line_id"] as? String, mode: mode, plannedS: planned, start: s,
                              end: t(r["end_at"]), endedBy: r["ended_by"] as? String, graceUntil: t(r["grace_until"]),
                              coordination: r["origin"] as? String == Self.coordinationOrigin)
    }

    public func flowBreaks(day: String) throws -> [FlowBreak] {
        try store.rows("SELECT * FROM rest_break WHERE day_id = ? AND kind IS NOT NULL ORDER BY start_at, id", [.text(day)])
            .compactMap { r in
                guard let id = r["id"] as? Int, let s = Self.t(r["start_at"]), let pe = Self.t(r["planned_end_at"]),
                      let kind = (r["kind"] as? String).flatMap(Flow.BreakKind.init(rawValue:)) else { return nil }
                return FlowBreak(id: id, kind: kind, start: s, plannedEnd: pe, end: Self.t(r["end_at"]),
                                 dueAtStartS: r["due_at_start_s"] as? Double ?? (r["due_at_start_s"] as? Int).map(Double.init) ?? 0,
                                 continueAt: Self.t(r["continue_at"]), endedBy: r["ended_by"] as? String)
            }
    }

    func presenceAnswers(day: String) throws -> [Rhythm.Answer] {
        try store.rows("SELECT * FROM presence_answer WHERE day_id = ? ORDER BY gap_start", [.text(day)]).compactMap { r in
            guard let s = Self.t(r["gap_start"]), let e = Self.t(r["gap_end"]), let a = r["answer"] as? String else { return nil }
            return Rhythm.Answer(gapStart: s, gapEnd: e, here: a == "here", leftAt: Self.t(r["left_at"]))
        }
    }

    func nudgeAnswers(day: String) throws -> [Rhythm.NudgeAnswer] {
        try store.rows("SELECT at, due_s FROM nudge_answer WHERE day_id = ? ORDER BY at", [.text(day)]).compactMap { r in
            guard let at = Self.t(r["at"]), let due = r["due_s"] as? Double ?? (r["due_s"] as? Int).map(Double.init) else { return nil }
            return Rhythm.NudgeAnswer(at: at, dueS: due)
        }
    }

    /// The rest policy the Day runs under: its frozen accounting, with the grace length
    /// and the way out as `settings.json` has them now.
    func restPolicy(_ d: DayRow) throws -> RestPolicy {
        var p = d.policy.rest
        let live = try Settings.load(paths).policy.rest
        p.graceS = live.graceS
        p.wayOut = live.wayOut
        return p
    }

    func flowContext(_ d: DayRow, now: Date) throws -> FlowContext {
        let w = window(d, now: now)
        let p = try presence(d, now: now)
        let ivs = try intervals(day: d.id)
        let running = ivs.last { $0.end == nil }
        // Starting an interval is activity at the computer, whatever the sampler saw:
        // a gap never reaches back before the interval it is asked about.
        let starts = ivs.map { Span($0.start, $0.start) }
        let spans = Rhythm.spans(.init(
            window: w, input: p.input + starts, key: p.key + starts, wakes: p.wakes,
            blocked: p.locked + p.displaySleep + p.dayLocked,
            breaks: p.breaks, running: running.map { Span($0.start, w.end) }, answers: try presenceAnswers(day: d.id),
            presentS: d.policy.presentSeconds, mic: p.mic, meetings: try meetingSpans(d)))
        let carry = try self.carry(into: d)
        return FlowContext(day: d, window: w, rest: try restPolicy(d), intervals: ivs, breaks: try flowBreaks(day: d.id),
                           breakSpans: SpanSet(p.breaks).clipped(to: w), blocked: SpanSet(p.locked + p.displaySleep).clipped(to: w),
                           lid: p.locked + p.displaySleep + p.sleep,
                           nudges: try nudgeAnswers(day: d.id), spans: spans,
                           points: Rhythm.timeline(carry: carry, spans: spans, window: w, ratio: d.policy.rest.ratio),
                           carry: carry, finishHolds: try finishHolds(d))
    }

    /// The calendar meetings that hold a soft finish's question: each started meeting
    /// from its event's start to its end, as the calendar has it. A break or an interval
    /// taken inside it ends the meeting's line but not the hold; only Meeting done
    /// (`meeting_done`) ends it early, at the tap.
    func finishHolds(_ d: DayRow) throws -> [Span] {
        let st = try state(day: d.id)
        return try meetings(day: d.id).compactMap { m in
            guard let line = m.line else { return nil }
            let done = try store.rows("""
                SELECT at FROM line_action WHERE day_id = ? AND line_id = ? AND kind = 'done' AND origin = 'meeting_done'
                ORDER BY at DESC LIMIT 1
                """, [.text(d.id), .text(line)]).first.flatMap { Self.t($0["at"]) }
            // Past its end the meeting is asked about first.
            let end = done.map { min($0, m.event.end) } ?? m.event.end + (st.isOpen(line) && !m.actual ? Self.overS : 0)
            return end > m.event.start ? Span(m.event.start, end) : nil
        }
    }

    /// The Day's meetings as they ran: from the event's start to its end, or to the
    /// instant its line was marked done before that (`Ledger.meetingSpan`); an imported
    /// time block's times as they are (backlog 063). Only a meeting held at the screen,
    /// one whose event has a conference link, is here: these spans count as screen time
    /// for the balance, and a meeting away from the Mac is rest like any time away
    /// (backlog 170).
    func meetingSpans(_ d: DayRow) throws -> [Span] {
        let st = try state(day: d.id)
        return try meetings(day: d.id).compactMap { m in
            guard let line = m.line, m.atScreen else { return nil }
            if m.actual { return Span(m.event.start, m.event.end) }
            return Ledger.meetingSpan(event: Span(m.event.start, m.event.end),
                                      doneAt: st.status[line] == .done ? st.openSpans[line]?.last?.end : nil)
        }
    }

    /// The balance a Day opens with: the previous Day's closing balance less the time
    /// up to this Day's open. Kept in `meta` once the previous Day is released, for the
    /// opening it was computed for.
    func carry(into d: DayRow) throws -> Double {
        let key = "rest_carry/\(d.id)"
        let stamp = Clock.iso(d.openedAt)
        if let v = (try store.rows("SELECT value FROM meta WHERE key = ?", [.text(key)])).first?["value"] as? String {
            let parts = v.split(separator: "|")
            if parts.count == 2, parts[0] == stamp, let c = Double(parts[1]) { return c }
        }
        guard let prev = try days().last(where: { $0.id != d.id && $0.openedAt < d.openedAt }) else { return 0 }
        let closedAt = prev.releasedAt ?? prev.releaseAt
        let ctx = try flowContext(prev, now: closedAt)
        let c = Rhythm.carry(closing: ctx.due, closedAt: ctx.now, opensAt: d.openedAt.timeIntervalSince1970)
        if prev.releasedAt != nil {
            try store.run("INSERT OR REPLACE INTO meta(key, value) VALUES (?, ?)", [.text(key), .text("\(stamp)|\(c)")])
        }
        return c
    }

    /// Turns in progress per session, from hook events, clipped to the window: the
    /// rule of `agentSpans`, kept apart by session.
    func agentSpansBySession(from: String, to: String) throws -> [String: [Span]] {
        // One strip asks for the same window several times; the answer is kept for it.
        if let hit = turnCache, hit.from == from, hit.to == to { return hit.spans }
        let start = Clock.parse(from)?.timeIntervalSince1970 ?? 0
        let end = Clock.parse(to)?.timeIntervalSince1970 ?? 0
        // A turn still open at the window's start is looked for in the day before it;
        // an older one is taken as ended, so the scan never covers the whole table.
        let seedFrom = Clock.iso(Date(timeIntervalSince1970: start - 86_400))
        var open: [String: (start: Double, last: Double)] = [:]
        for r in try store.rows("""
            SELECT e.session_id, e.ts, e.kind FROM event e WHERE e.agent_id IS NULL AND e.ts >= ? AND e.ts < ?
            AND e.kind IN ('UserPromptSubmit', 'Stop', 'SessionEnd')
            AND e.ts = (SELECT max(x.ts) FROM event x WHERE x.session_id = e.session_id AND x.agent_id IS NULL
                        AND x.ts >= ? AND x.ts < ? AND x.kind IN ('UserPromptSubmit', 'Stop', 'SessionEnd'))
            """, [.text(seedFrom), .text(from), .text(seedFrom), .text(from)]) where r["kind"] as? String == "UserPromptSubmit" {
            guard let sid = r["session_id"] as? String, let t = (r["ts"] as? String).flatMap(Clock.parse)?.timeIntervalSince1970
            else { continue }
            open[sid] = (t, t)
        }
        let rows = try store.rows("""
            SELECT session_id, ts, kind FROM event WHERE agent_id IS NULL AND ts >= ? AND ts <= ?
            AND kind IN ('UserPromptSubmit', 'Stop', 'SessionEnd', 'PostToolUse', 'Notification') ORDER BY ts
            """, [.text(from), .text(to)])
        var out: [String: [Span]] = [:]
        for r in rows {
            guard let sid = r["session_id"] as? String, let t = (r["ts"] as? String).flatMap(Clock.parse)?.timeIntervalSince1970,
                  let kind = r["kind"] as? String else { continue }
            switch kind {
            case "UserPromptSubmit":
                if open[sid] == nil { open[sid] = (t, t) } else { open[sid]!.last = t }
            case "Stop", "SessionEnd":
                if let o = open[sid] { out[sid, default: []].append(Span(o.start, t)); open[sid] = nil }
            default:
                open[sid]?.last = t
            }
        }
        let live = Set(try store.rows("SELECT session_id FROM registry WHERE gone_at IS NULL").compactMap { $0["session_id"] as? String })
        for (sid, o) in open { out[sid, default: []].append(Span(o.start, live.contains(sid) ? max(end, o.start) : o.last)) }
        // Codex turns, from its rollouts (`CodexSource`). A turn with no end runs to the
        // end of the window while its rollout was written in the last five minutes,
        // else to that last write.
        for r in try store.rows("SELECT session_id, start_at, end_at, last_at FROM turn WHERE start_at <= ? AND (end_at IS NULL OR end_at >= ?)",
                                [.text(to), .text(from)]) {
            guard let sid = r["session_id"] as? String, let s = Self.t(r["start_at"]) else { continue }
            let lastWrite = Self.t(r["last_at"]) ?? s
            let e = Self.t(r["end_at"]) ?? (end - lastWrite <= 300 ? end : lastWrite)
            out[sid, default: []].append(Span(s, max(s, e)))
        }
        let result = out.mapValues { SpanSet($0).clipped(to: Span(start, end)).spans }.filter { !$0.value.isEmpty }
        turnCache = (from, to, result)
        return result
    }

    /// Bot time of a Day: its turns in progress added up over the chats, split by who
    /// started each. A turn is the person's when a prompt they typed (at the Mac or from
    /// the phone, under the Day's rule) opened it; every other turn started without them.
    func botTime(_ d: DayRow, turns: [String: [Span]], until end: Double) throws -> (started: Double, alone: Double) {
        let rule = d.policy.actors
        let mine: (sql: String, args: [Store.Value]) = rule == .record ? ownPrompts(.record)
            : ("p.kind = 'human' AND (p.actor IN ('own', 'remote') OR (p.actor IS NULL AND p.ts < ?))", [.text(Clock.iso(actorSince))])
        var typed: [String: [Double]] = [:]
        for r in try store.rows("SELECT p.session_id, p.ts FROM prompt p WHERE \(mine.sql) AND p.ts >= ? AND p.ts <= ?",
                                mine.args + [.text(Clock.iso(d.openedAt.addingTimeInterval(-5))), .text(Self.iso(end))]) {
            if let s = r["session_id"] as? String, let t = Self.t(r["ts"]) { typed[s, default: []].append(t) }
        }
        var started = 0.0, alone = 0.0
        for (sid, spans) in turns {
            let prompts = typed[sid] ?? []
            for span in spans {
                // The prompt and the turn's first event are the same moment, give or take
                // the hook's delivery.
                if prompts.contains(where: { abs($0 - span.start) <= Collector.promptMatchSeconds }) { started += span.length }
                else { alone += span.length }
            }
        }
        return (started, alone)
    }

    // MARK: Flow

    /// The interval model's view of the Day at `now`.
    public func flow(_ d: DayRow, ledger l: DayLedger, names: [String: (name: String, source: String)], stop: StopState,
                     now: Date) throws -> Flow {
        let ctx = try flowContext(d, now: now)
        let t = ctx.now
        let due = ctx.due
        func glyph(_ line: String) -> (emoji: String, name: String) {
            LineGlyph.glyph(name: names[line]?.name ?? "untitled", source: names[line]?.source ?? "none")
        }
        let slices = l.intervals.sorted { $0.start < $1.start }
        // Sessions first: the Day's list of sessions, manual sessions and groups, and what
        // still reads as coordination from before those rules were retired (backlog 141).
        let sessions = sessionsFirst(d)
        let units = sessions ? try listedUnits(d, ledger: l, until: t) : []
        let unitOf = Dictionary(units.map { ($0.line, $0) }, uniquingKeysWith: { a, _ in a })
        let legacy = try legacyCoordination(d)
        // A session's own line that a grouping emptied leaves every picker (backlog 134).
        let emptied = try emptiedLines(d)
        // Each line's task: named, or a session nobody assigned.
        var lineKind: [String: (kind: String, session: String?)] = [:]
        for r in try store.rows("""
            SELECT l.id, l.name_session, t.kind, t.session_id FROM line l LEFT JOIN task t ON t.id = l.task_id WHERE l.day_id = ?
            """, [.text(d.id)]) {
            guard let id = r["id"] as? String else { continue }
            let kind = r["kind"] as? String ?? (r["name_session"] != nil ? "session" : "named")
            lineKind[id] = (kind, kind == "session" ? (r["session_id"] as? String ?? r["name_session"] as? String) : nil)
        }

        /// The line a merged task's line counts on, or a session's own line once it was linked to another.
        let mergedInto = Dictionary(uniqueKeysWithValues: l.lines.compactMap { x in x.mergedInto.map { (x.id, $0) } })
        func liveLine(_ line: String) -> String {
            var id = line
            var hops = 0
            while let into = mergedInto[id] ?? emptied[id], hops < 32 { id = into; hops += 1 }
            return id
        }

        // Each unassigned session's app, for its lane.
        var laneApps: [String: String] = [:]
        for case let (_, (kind, session?)) in lineKind where kind == "session" {
            if let app = try chatApp(session, at: t) { laneApps[session] = app }
        }

        var titles: [String: String] = [:]
        func title(_ sid: String) throws -> String {
            if let hit = titles[sid] { return hit }
            let r = try store.rows("SELECT title, cwd FROM session WHERE id = ?", [.text(sid)]).first
            let name = (r?["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (r?["cwd"] as? String).map { ($0 as NSString).lastPathComponent } ?? "untitled"
            titles[sid] = name
            return name
        }

        func intervalNow(_ record: IntervalRecord) -> Flow.IntervalNow {
            var iv = record
            iv.line = record.line.map(liveLine)
            let span = Span(iv.start, max(iv.start, min(iv.end ?? t, t)))
            let pending = iv.end == nil ? ctx.spans.pending.clipped(to: span) : SpanSet()
            let away = ctx.blocked.clipped(to: span).subtract(pending)
            var branchPieces: [(span: Span, line: String)] = []
            // A visit under `Ledger.glanceS` is a glance (backlog 117): a segment of its own,
            // with the app in front and, where the focus record is sure of the chat, its session.
            var glances: [Flow.Segment] = []
            if let line = iv.line {
                var merged: [(span: Span, line: String, first: DayLedger.Interval)] = []
                for s in slices where s.line != line && s.end > span.start && s.start < span.end {
                    let c = Span(max(s.start, span.start), min(s.end, span.end))
                    if let last = merged.last, last.line == s.line, c.start - last.span.end <= 0.5 {
                        merged[merged.count - 1].span.end = max(last.span.end, c.end)
                    } else {
                        merged.append((c, s.line, s))
                    }
                }
                for m in merged {
                    let pieces = SpanSet([m.span]).subtract(pending).subtract(away).spans
                    if m.span.length < Ledger.glanceS {
                        let k = lineKind[m.line]
                        // Only the chat an app shows names the session: a chat named from
                        // where a prompt or a draft last went is a guess for a glance.
                        let shown = Ledger.glanceNames.contains(m.first.resolution) ? m.first.session : nil
                        // A session of its own can be grouped from the glance, as from a lane.
                        let own = shown.flatMap { k?.kind == "session" && k?.session == $0 ? $0 : nil }
                        let name = shown.map { sid in own != nil ? glyph(m.line).name : ((try? title(sid)) ?? glyph(m.line).name) }
                        for piece in pieces where piece.length >= Ledger.glanceFloorS {
                            glances.append(Flow.Segment(start: piece.start, end: piece.end, kind: .glance, line: DayExport.shortId(m.line),
                                                        app: m.first.bundleId ?? k?.session.flatMap { laneApps[$0] },
                                                        name: name, session: own))
                        }
                    } else {
                        for piece in pieces where piece.length >= Ledger.glanceS { branchPieces.append((piece, m.line)) }
                    }
                }
            }
            // Coordination is an overlay: the sessions it touches show as lanes, and none of
            // their time is off its focus.
            if iv.coordination {
                for s in slices where s.end > span.start && s.start < span.end && lineKind[s.line] != nil {
                    let c = Span(max(s.start, span.start), min(s.end, span.end))
                    for piece in SpanSet([c]).subtract(pending).subtract(away).spans { branchPieces.append((piece, s.line)) }
                }
            }
            let branchSet = iv.coordination ? SpanSet() : SpanSet(branchPieces.map(\.span))
            let glanceSet = SpanSet(glances.map { Span($0.start, $0.end) })
            let main = SpanSet([span]).subtract(pending).subtract(away).subtract(branchSet).subtract(glanceSet)
            var segments = main.spans.map { Flow.Segment(start: $0.start, end: $0.end, kind: .main) }
            if !iv.coordination { segments += branchPieces.map { Flow.Segment(start: $0.span.start, end: $0.span.end, kind: .branch, line: DayExport.shortId($0.line)) } }
            segments += glances
            segments += pending.spans.map { Flow.Segment(start: $0.start, end: $0.end, kind: .pending) }
            segments += away.spans.map { Flow.Segment(start: $0.start, end: $0.end, kind: .away) }
            segments.sort { $0.start < $1.start }
            let branches = branchPieces.sorted { $0.span.start < $1.span.start }.map { b in
                let g = glyph(b.line)
                return Flow.Branch(line: DayExport.shortId(b.line), name: g.name, emoji: g.emoji, start: b.span.start, end: b.span.end)
            }
            // One lane per other task, in the order the tasks first took time.
            var laneOrder: [String] = []
            var laneSpans: [String: [Span]] = [:]
            for b in branchPieces.sorted(by: { $0.span.start < $1.span.start }) {
                if laneSpans[b.line] == nil { laneOrder.append(b.line) }
                laneSpans[b.line, default: []].append(b.span)
            }
            let lanes = laneOrder.map { line -> Flow.Lane in
                let spans = SpanSet(laneSpans[line] ?? []).spans
                let k = lineKind[line]
                return Flow.Lane(line: DayExport.shortId(line), name: glyph(line).name, kind: k?.kind ?? "named", session: k?.session,
                                 totalS: spans.reduce(0) { $0 + $1.length }, spans: spans,
                                 live: iv.end == nil && (spans.last.map { $0.end >= t - 1.5 } ?? false),
                                 app: k?.session.flatMap { laneApps[$0] })
            }
            let g = iv.line.map(glyph)
            return Flow.IntervalNow(id: iv.id, mode: iv.mode, line: iv.line.map(DayExport.shortId), name: g?.name, emoji: g?.emoji,
                                    start: iv.start, plannedS: iv.plannedS, end: iv.end, endedBy: iv.endedBy,
                                    graceUntil: iv.end == nil ? iv.graceUntil : nil, onTaskS: main.total,
                                    elsewhereS: branchSet.total + glanceSet.total, segments: segments, branches: branches, lanes: lanes)
        }

        // The moment.
        let running = ctx.running
        let breakNow = ctx.breakNow
        let question = ctx.question
        let lastInterval = ctx.intervals.filter { $0.end != nil }.max { ($0.end ?? 0) < ($1.end ?? 0) }
        let lastBreak = ctx.breaks.filter { $0.end != nil }.max { ($0.end ?? 0) < ($1.end ?? 0) }
        var mi = Rhythm.MomentInput()
        mi.locked = stop.locked
        mi.breakKind = breakNow?.kind
        mi.question = question != nil
        mi.grace = running?.graceUntil != nil
        mi.nudge = ctx.nudgeRaised
        mi.finish = d.releasedAt == nil && Self.finishAsked(stop, ctx)
        mi.stopped = stop.stoppedAt != nil
        mi.running = running != nil
        mi.lastIntervalEnd = lastInterval?.end
        mi.lastBreakEnd = lastBreak?.end
        mi.opened = try !store.rows("SELECT 1 FROM flow_open WHERE day_id = ? LIMIT 1", [.text(d.id)]).isEmpty
        let (moment, variant) = Rhythm.moment(mi)

        let strongS = ctx.rest.strongS
        let rest = Flow.Rest(dueS: due, strongS: strongS, stepS: ctx.rest.stepS, strong: due >= strongS, ratio: ctx.rest.ratio,
                             strongAt: due >= strongS ? nil : t + (strongS - due) * ctx.rest.ratio)

        let presence = question.map { g -> Flow.PresenceQuestion in
            let b = Rhythm.leftBounds(g)
            return Flow.PresenceQuestion(gapId: g.id, from: g.span.start, to: g.span.end, earliestLeft: b.earliest, latestLeft: b.latest)
        }
        let open = try breakNow.map { try uncovered($0, at: t) } ?? false
        let flowBreakNow = breakNow.map { b -> Flow.BreakNow in
            var now = Flow.BreakNow(id: b.id, kind: b.kind, start: b.start, plannedEnd: b.plannedEnd,
                          wayOut: b.kind == .committed && ctx.rest.wayOut,
                          endAsk: b.kind == .recovery
                              && Rhythm.endAsk(start: b.start, continueAt: b.continueAt, lastInput: ctx.spans.lastInput),
                          dueAtStartS: b.dueAtStartS)
            if open {
                now.uncovered = true
                now.broken = touched?.id == b.id ? min(1, (touched?.seconds ?? 0) / Agent.breakingS) : 0
            }
            return now
        }
        let flowLastBreak = lastBreak.map { b in
            Flow.BreakDone(id: b.id, kind: b.kind, start: b.start, end: b.end ?? t, dueAtStartS: b.dueAtStartS,
                           dueAfterS: Rhythm.due(ctx.points, at: b.end ?? t), extraS: ctx.extra(b), endedBy: b.endedBy ?? "")
        }

        // The day line: intervals, breaks, meetings, then the rest of the window as time
        // on a task outside an interval, other screen time and time away.
        let intervalSpans = ctx.intervals.map { Span($0.start, max($0.start, min($0.end ?? t, t))) }
        let intervalSet = SpanSet(intervalSpans)
        let meetingSet = SpanSet(l.meetings.map { Span($0.start, $0.end) }).clipped(to: ctx.window)
            .subtract(intervalSet).subtract(ctx.breakSpans)
        // Under the focus rule a line keeps the time through every app, so its time
        // outside intervals says nothing; only the interval-first rule shows it.
        let outside = d.policy.attribution.intervalTaskFirst
            ? SpanSet(slices.map { Span($0.start, $0.end) }).intersect(ctx.spans.screen)
                .subtract(intervalSet).subtract(ctx.breakSpans).subtract(meetingSet)
            : SpanSet()
        let dayLine = Self.daySegments(ctx, meetings: meetingSet, tasks: outside)

        // Tasks and the bots.
        let endIso = Clock.iso(Date(timeIntervalSince1970: t))
        let turns = try agentSpansBySession(from: Clock.iso(d.openedAt), to: endIso)
        func busyNow(_ spans: [Span]) -> Bool { d.releasedAt == nil && (spans.last.map { $0.end >= t - 0.5 } ?? false) }
        let live = Set(try store.rows("SELECT session_id FROM registry WHERE gone_at IS NULL").compactMap { $0["session_id"] as? String })
        var inFront: [String: Double] = [:]
        for s in slices { if let sid = s.session { inFront[s.line + "|" + sid, default: 0] += s.end - s.start } }
        var tasks: [Flow.TaskRow] = []
        for x in l.lines where x.state != "merged" {
            let k = lineKind[x.id]
            let kind = k?.kind ?? "named"
            // A session's own line is empty once the session is assigned to a task.
            if kind == "session", x.sessions.isEmpty, x.activeS < 0.5, unitOf[x.id] == nil { continue }
            let g = glyph(x.id)
            let busy = SpanSet(x.sessions.flatMap { turns[$0] ?? [] }).spans
            var members: [Flow.Member] = []
            for sid in x.sessions {
                let listed = unitOf[x.id]?.sessions.first { $0.session == sid }
                members.append(Flow.Member(session: sid, title: try title(sid), totalS: inFront[x.id + "|" + sid] ?? 0,
                                           open: live.contains(sid), app: try chatApp(sid, at: t),
                                           joinedAt: listed?.joinedAt, closedAt: listed?.closedAt))
            }
            let u = unitOf[x.id]
            let unit: String? = !sessions ? nil : legacy.lines.contains(x.id) ? "coordination"
                : emptied[x.id] != nil && x.sessions.isEmpty ? "other"
                : x.sessions.count >= 2 ? "group" : (u != nil || kind == "session" || x.sessions.count == 1) ? "session" : "other"
            // A session's app shows on its row whichever task record carries it.
            let only = sessions && unit == "session" ? (x.sessions.first ?? k?.session) : nil
            tasks.append(Flow.TaskRow(id: DayExport.shortId(x.id), name: g.name, emoji: g.emoji, totalS: x.activeS,
                                      done: x.state == "done", busy: busyNow(busy), sessions: x.sessions.count,
                                      spans: SpanSet(slices.filter { $0.line == x.id }.map { Span($0.start, $0.end) }).spans,
                                      busySpans: busy, kind: kind,
                                      open: kind == "named" || (k?.session.map { live.contains($0) } ?? false), members: members,
                                      app: try only.flatMap { try chatApp($0, at: t) }
                                          ?? (kind == "session" ? try k?.session.flatMap { try chatApp($0, at: t) } : nil),
                                      unit: unit, joinedAt: u?.joinedAt, closedAt: u?.closedAt, openSpans: u?.open.spans))
        }
        // Open sessions nobody assigned that have no prompt today: they can be assigned too.
        // Under sessions the list starts empty each Day, so none are offered.
        var idle: [Flow.Member] = []
        if d.releasedAt == nil, !sessions {
            let onLines = Set(l.lines.flatMap(\.sessions))
            for r in try store.rows("""
                SELECT DISTINCT r.session_id FROM registry r JOIN session s ON s.id = r.session_id
                LEFT JOIN task_source x ON x.kind = 'session' AND x.key = r.session_id
                WHERE r.gone_at IS NULL AND (x.origin IS NULL OR x.origin = 'own')
                AND (s.headless = 0 OR EXISTS (SELECT 1 FROM prompt p WHERE p.session_id = s.id AND p.kind = 'human'))
                AND (? = 0 OR NOT \(Self.botOnly("s.id")))
                ORDER BY r.pid
                """, [.int(d.policy.actors == .front ? 1 : 0)]) {
                guard let sid = r["session_id"] as? String, !onLines.contains(sid) else { continue }
                idle.append(Flow.Member(session: sid, title: try title(sid), totalS: 0, open: true, app: try chatApp(sid, at: t)))
            }
        }
        let peak = Rhythm.peak(turns.values.flatMap { $0 })
        let bots = Flow.Bots(running: turns.values.filter(busyNow).count, peakToday: peak.count, peakAt: peak.at)

        let waiting = stop.pending.first { $0.kind == "change" }
        var finish = Flow.Finish(at: stop.finish, mode: stop.mode?.rawValue,
                                 proposed: stop.needsPrompt ? try proposedFinish(d).clock : nil,
                                 overrunS: stop.overrunS, needsSetting: stop.needsPrompt, usual: stop.usual,
                                 moved: stop.moved, stoppedAt: stop.stoppedAt, lockAt: stop.lockAt,
                                 warning: d.releasedAt == nil && stop.warning,
                                 pendingFinish: waiting?.finish, pendingAt: waiting?.appliesAt,
                                 dismissed: stop.dismissed, softWarning: d.releasedAt == nil && stop.softWarning)
        finish.proposedMode = proposedKind(d, stop: stop)?.rawValue
        finish.after = try finishAfter(d, stop: stop)
        finish.tight = d.policy.endOfDay.tightenOnly && stop.mode == .hard
        finish.undoUntil = d.releasedAt == nil ? stop.undoUntil : nil
        let newBreaks = SpanSet(ctx.breaks.map { $0.span(now: t) }).clipped(to: ctx.window)
        let today = Flow.TodayTotals(
            screenS: ctx.spans.screen.total, awayS: ctx.spans.rest.subtract(ctx.breakSpans).total,
            restTakenS: newBreaks.total, extraRestS: ctx.breaks.reduce(0) { $0 + ctx.extra($1) },
            intervalS: intervalSpans.reduce(0) { $0 + $1.length }, intervals: ctx.intervals.count,
            longestStretchS: ctx.spans.screen.spans.map(\.length).max() ?? 0,
            switches: Ledger.withoutGlances(l.switches, until: t).filter { $0.from != nil && $0.to != nil }.count,
            dayStart: ctx.spans.screen.spans.first?.start ?? ctx.window.start,
            intervalScreenS: ctx.spans.screen.intersect(intervalSet).total, outsideTaskS: outside.total)
        var todayTotals = today
        let botSeconds = try botTime(d, turns: turns, until: t)
        todayTotals.botStartedS = botSeconds.started
        todayTotals.botAloneS = botSeconds.alone
        // Sessions first: the day's time on its intervals' own sessions, and off them.
        if sessions {
            var on = 0.0, off = 0.0
            for record in ctx.intervals where record.line != nil && !legacy.intervals.contains(record.id) {
                let piece = intervalNow(record)
                on += piece.onTaskS
                off += piece.elsewhereS
            }
            todayTotals.onFocusS = on
            todayTotals.offFocusS = off
        }

        let openLines = Set(l.lines.filter { $0.state == "open" }.map(\.id))
        // The meeting running now: its line is open.
        let meetingNow = d.releasedAt != nil ? nil : try runningMeetings(day: d.id, at: t).last.flatMap { m -> Flow.MeetingNow? in
            guard let line = m.line else { return nil }
            var now = Flow.MeetingNow(line: DayExport.shortId(line), name: glyph(line).name, start: m.event.start, end: m.event.end)
            let a = try meetingAsk(m, at: t)
            now.call = a.call
            now.ask = a.ask
            return now
        }
        // Meetings on the calendar that have not started, within the two hours ahead.
        let ahead = d.releasedAt != nil ? [] : try meetings(day: d.id)
            .filter { $0.line == nil && $0.event.start > t && $0.event.start <= t + 7200 }
            .map { Flow.MeetingAhead(name: $0.event.title, start: $0.event.start, end: $0.event.end) }
        let known = Set(l.lines.flatMap(\.sessions)).union(idle.map(\.session))
        let held = Dictionary(l.lines.map { ($0.id, $0.sessions.count) }, uniquingKeysWith: { a, _ in a })
        /// Sessions first: what the interval says about the switching, and the sessions
        /// of its focus with the time each was in front inside it.
        func sessionsNow(_ record: IntervalRecord) throws -> Flow.IntervalNow {
            var now = intervalNow(record)
            guard sessions else { return now }
            let span = Span(record.start, max(record.start, min(record.end ?? t, t)))
            // A change at the interval's last instant is the time leaving it, not a switch inside it.
            now.switches = Ledger.withoutGlances(l.switches, until: t)
                .filter { $0.at > span.start && $0.at < span.end && $0.from != nil && $0.to != nil }.count
            if record.coordination {
                now.coordination = true
                now.lanes.removeAll { $0.totalS < Ledger.glanceS }
                return now
            }
            guard let line = record.line.map(liveLine) else { return now }
            if legacy.intervals.contains(record.id) { now.coordination = true }
            var order: [String] = []
            var per: [String: Double] = [:]
            for s in slices where s.line == line && s.end > span.start && s.start < span.end {
                guard let sid = s.session else { continue }
                if per[sid] == nil { order.append(sid) }
                per[sid, default: 0] += min(s.end, span.end) - max(s.start, span.start)
            }
            let u = unitOf[line]
            for s in u?.sessions ?? [] where per[s.session] == nil {
                order.append(s.session)
                per[s.session] = 0
            }
            now.members = try order.map { sid in
                let listed = units.lazy.flatMap(\.sessions).first { $0.session == sid }
                return Flow.Member(session: sid, title: try title(sid), totalS: per[sid] ?? 0, open: live.contains(sid),
                                   app: try chatApp(sid, at: t), joinedAt: listed?.joinedAt, closedAt: listed?.closedAt)
            }
            // Linked sessions count as one, under the name of the one worked in last.
            if now.coordination != true,
               let front = Self.shownSession(line: line, unit: u, span: span, slices: slices, picked: try pickedSession(record)) ?? order.first {
                now.session = front
                if order.count > 1 || (held[line] ?? 0) > 1 { now.name = try title(front) }
                now.app = try chatApp(front, at: t)
            }
            now.closedAt = u?.closedAt
            return now
        }
        // Lines that can take the next interval under sessions: open, and not closed.
        let usable = sessions ? openLines.subtracting(units.filter { $0.closedAt != nil }.map(\.line)).subtracting(emptied.keys) : nil
        let stack = sessions ? Self.stack(units, until: t) : nil
        let offered = sessions && d.releasedAt == nil && (moment == .home || moment == .nudge) && running == nil && variant != .done && meetingNow == nil
            ? try offer(d, names: names, now: t) : nil
        var runningNow = try running.map(sessionsNow)
        if let iv = running { runningNow?.shortenedFromS = try shortenedFrom(iv) }
        var lastNow = try lastInterval.map(sessionsNow)
        if let last = lastInterval, d.releasedAt == nil {
            let closedAt = lastNow?.closedAt
            let earned = try tags(last, closedAt: closedAt, closedToday: stack?.closed, day: d, ctx: ctx, ledger: l)
            lastNow?.tags = earned.tags
            lastNow?.weekRunsS = earned.weekRunsS
            lastNow?.weekClosed = earned.weekClosed
        }
        // Work outside an interval: the stretch of screen time on sessions since the last
        // interval or break, while the pauses in it stay under the presence gap.
        var outsideNow: Flow.Outside?
        if sessions, d.releasedAt == nil, moment == .home || moment == .nudge, running == nil, variant != .done, meetingNow == nil,
           let run = Self.outsideRun(outside.spans, after: max(lastInterval?.end ?? 0, lastBreak?.end ?? 0), now: t,
                                     gapS: d.policy.presentSeconds),
           let front = slices.last(where: { $0.end > run.since && $0.start < t }) {
            let id = DayExport.shortId(liveLine(front.line))
            if let row = tasks.first(where: { $0.id == id && ($0.unit == "session" || $0.unit == "group") }) {
                outsideNow = Flow.Outside(line: row.id, name: row.name, app: row.app ?? row.members.first(where: { $0.app != nil })?.app,
                                          since: run.since, seconds: run.seconds)
            }
        }
        var out = Flow(moment: moment, homeVariant: variant, rest: rest, interval: runningNow,
                    lastInterval: lastNow, presence: presence, breakNow: flowBreakNow,
                    lastBreak: flowLastBreak, dayLine: dayLine, tasks: tasks,
                    prep: try prepDefaults(openLines: openLines, active: l.switches.last?.to, day: d, usable: usable,
                                           units: Set(units.map(\.line))),
                    bots: bots, finish: finish, today: todayTotals, idle: idle,
                    assigned: d.releasedAt == nil ? try lastAssignment(day: d.id, names: names) : nil,
                    yesterday: d.releasedAt == nil ? try yesterday(of: d) : nil, meeting: meetingNow,
                    earlier: d.releasedAt == nil ? try earlier(day: d.id, now: t, known: known, sessions: sessions) : nil,
                    ahead: ahead, unit: d.policy.unit.rawValue, stack: stack, offer: offered)
        out.outside = outsideNow
        // Every block of the day opens to what was in front in it (backlog 182).
        if sessions {
            out.intervals = try ctx.intervals.filter { $0.end != nil }.sorted { $0.start < $1.start }.map { record in
                if let last = lastNow, last.id == record.id { return last }
                return try sessionsNow(record)
            }
            let cuts = intervalSet.union(ctx.breakSpans).union(meetingSet)
            out.stretches = Self.stretchSpans(outside.spans, cuts: cuts, gapS: d.policy.presentSeconds).compactMap { group in
                let inside = SpanSet(group)
                guard inside.total >= Ledger.stretchFloorS, let first = group.first, let last = group.last else { return nil }
                var order: [String] = []
                var per: [String: [Span]] = [:]
                for s in slices where s.end > first.start && s.start < last.end {
                    let line = liveLine(s.line)
                    let pieces = SpanSet([Span(s.start, s.end)]).intersect(inside).spans
                    guard !pieces.isEmpty else { continue }
                    if per[line] == nil { order.append(line) }
                    per[line, default: []] += pieces
                }
                let rows = order.map { line -> Flow.Lane in
                    let spans = SpanSet(per[line] ?? []).spans
                    let k = lineKind[line]
                    return Flow.Lane(line: DayExport.shortId(line), name: glyph(line).name, kind: k?.kind ?? "named", session: k?.session,
                                     totalS: spans.reduce(0) { $0 + $1.length }, spans: spans, app: k?.session.flatMap { laneApps[$0] })
                }
                return Flow.Stretch(start: first.start, end: last.end, seconds: inside.total, rows: rows)
            }
        }
        if d.releasedAt == nil, agentRuns { out.agent = .init(name: Agent.name, working: try agentWorking(at: t)) }
        // The rest of the Day's calendar meetings, for the day lines (backlog 135).
        let calendar = d.releasedAt != nil ? [] : try meetings(day: d.id)
        out.later = calendar.filter { $0.line == nil && $0.event.start > t }
            .map { Flow.MeetingAhead(name: $0.event.title, start: $0.event.start, end: $0.event.end) }
        // Those that have started, for their names on the first open's line (backlog 147).
        out.met = calendar.filter { !($0.line == nil && $0.event.start > t) }
            .map { Flow.MeetingAhead(name: $0.event.title, start: $0.event.start, end: $0.event.end) }
        // Prompts from the phone, as stretches, each on the row its session counts on.
        var rowOf: [String: String] = [:]
        for x in l.lines where x.state != "merged" { for sid in x.sessions { rowOf[sid] = DayExport.shortId(x.id) } }
        let remote = try store.rows("""
            SELECT session_id, ts FROM prompt WHERE kind = 'human' AND actor = 'remote' AND ts >= ? AND ts <= ? ORDER BY ts
            """, [.text(Clock.iso(d.openedAt)), .text(endIso)]).compactMap { r -> (session: String, at: Double)? in
            guard let sid = r["session_id"] as? String, let at = Self.t(r["ts"]) else { return nil }
            return (sid, at)
        }
        let after = [stop.stoppedAt, stop.finish].compactMap { $0 }.min()
        out.phone = Self.phoneStretches(remote, turns: turns, rowOf: rowOf) { at in
            ctx.breaks.contains { $0.start <= at && at < ($0.end ?? t) } || (after.map { at >= $0 } ?? false)
        }
        return out
    }

    /// Prompts from the phone within this of each other, in one session, are one stretch.
    static let phoneGapS: Double = 600

    /// The stretches of phone prompts: per session, prompts ten minutes or less apart,
    /// from the first prompt to the end of the reply to the last one (the turn that
    /// prompt opened, else the prompt itself). `off` says whether a prompt fell inside a
    /// break or after the finish.
    static func phoneStretches(_ prompts: [(session: String, at: Double)], turns: [String: [Span]], rowOf: [String: String],
                               off: (Double) -> Bool) -> [Flow.PhoneStretch] {
        var out: [Flow.PhoneStretch] = []
        for (sid, mine) in Dictionary(grouping: prompts, by: \.session) {
            let times = mine.map(\.at).sorted()
            func replyEnd(_ at: Double) -> Double {
                (turns[sid] ?? []).first { $0.start >= at - Collector.promptMatchSeconds && $0.start <= at + Collector.promptMatchSeconds }?.end
                    ?? (turns[sid] ?? []).first { $0.start <= at && $0.end >= at }?.end ?? at
            }
            var group: [Double] = []
            func close() {
                guard let first = group.first, let last = group.last else { return }
                out.append(.init(line: rowOf[sid], start: first, end: max(last, replyEnd(last)), prompts: group.count,
                                 offHours: group.filter(off).count))
                group = []
            }
            for at in times {
                if let last = group.last, at - last > phoneGapS { close() }
                group.append(at)
            }
            close()
        }
        return out.sorted { $0.start < $1.start }
    }

    /// The stretch of work outside an interval that is going on at `t`: the spans after
    /// `floor`, back from the last one while each pause is shorter than `gapS`. Nil
    /// when the last span ended `gapS` or more ago.
    /// Work outside an interval in stretches: spans closer than `gapS` with no interval,
    /// break, or meeting between them are one stretch.
    static func stretchSpans(_ spans: [Span], cuts: SpanSet, gapS: Double) -> [[Span]] {
        var out: [[Span]] = []
        for s in spans.sorted(by: { $0.start < $1.start }) {
            if let last = out.last?.last, s.start - last.end < gapS,
               s.start <= last.end || cuts.intersect(SpanSet([Span(last.end, s.start)])).total < 0.5 {
                out[out.count - 1].append(s)
            } else {
                out.append([s])
            }
        }
        return out
    }

    static func outsideRun(_ spans: [Span], after floor: Double, now t: Double, gapS: Double) -> (since: Double, seconds: Double)? {
        let later = spans.filter { $0.end > floor }.map { Span(max($0.start, floor), $0.end) }.sorted { $0.start < $1.start }
        guard let last = later.last, t - last.end < gapS else { return nil }
        var since = last.start, total = last.length
        for s in later.dropLast().reversed() {
            if since - s.end >= gapS { break }
            since = s.start
            total += s.length
        }
        return (since, total)
    }

    /// A soft stop asks once its finish has come and the user is at the computer: the
    /// question waits for the first input at or after the finish, and goes with Stop
    /// for today or more time. A calendar meeting holds it (`finishHolds`): none is
    /// asked while one is on, and after meetings that ran past the finish the question
    /// waits for the first input after the last of them ended.
    static func finishAsked(_ stop: StopState, _ ctx: FlowContext) -> Bool {
        guard stop.mode == .soft, stop.stoppedAt == nil, let f = stop.finish, ctx.now >= f else { return false }
        let t = ctx.now
        if ctx.finishHolds.contains(where: { $0.start <= t && t < $0.end }) { return false }
        let from = ctx.finishHolds.filter { $0.end > f && $0.start <= t }.map(\.end).reduce(f, max)
        return ctx.spans.firstInput(after: from) != nil
    }

    /// A Day's line: its intervals, breaks and meetings, then the rest of the window as
    /// time on a task outside an interval, other screen time and time away.
    static func daySegments(_ ctx: FlowContext, meetings: SpanSet, tasks: SpanSet) -> [Flow.DaySegment] {
        let t = ctx.now
        func cleared(_ s: Span) -> Double {
            let before = Rhythm.due(ctx.points, at: s.start)
            return before <= 0.5 ? 1 : min(1, max(0, (before - Rhythm.due(ctx.points, at: s.end)) / before))
        }
        let intervalSpans = ctx.intervals.map { Span($0.start, max($0.start, min($0.end ?? t, t))) }
        let intervalSet = SpanSet(intervalSpans)
        var line: [Flow.DaySegment] = []
        for (iv, s) in zip(ctx.intervals, intervalSpans) where s.length >= 1 {
            line.append(.init(start: s.start, end: s.end, kind: .interval, mode: iv.mode))
        }
        for s in ctx.breakSpans.subtract(intervalSet).spans where s.length >= 1 {
            line.append(.init(start: s.start, end: s.end, kind: .rest, cleared: cleared(s)))
        }
        for s in meetings.spans where s.length >= 1 { line.append(.init(start: s.start, end: s.end, kind: .meeting)) }
        let taken = intervalSet.union(ctx.breakSpans).union(meetings)
        for s in ctx.spans.rest.subtract(taken).spans where s.length >= 1 {
            line.append(.init(start: s.start, end: s.end, kind: .away, cleared: cleared(s)))
        }
        for s in tasks.spans where s.length >= 1 { line.append(.init(start: s.start, end: s.end, kind: .task)) }
        for s in ctx.spans.screen.subtract(taken).subtract(tasks).spans where s.length >= 1 {
            line.append(.init(start: s.start, end: s.end, kind: .screen))
        }
        return line.sorted { $0.start < $1.start }
    }

    /// The Day before `d`, for the start of the day: its line and totals, kept once built.
    func yesterday(of d: DayRow) throws -> Flow.Yesterday? {
        if let hit = yesterdayCache, hit.day == d.id { return hit.value }
        var value: Flow.Yesterday?
        if let prev = try days().last(where: { $0.id != d.id && $0.openedAt < d.openedAt && $0.releasedAt != nil }),
           let closed = prev.releasedAt {
            let ctx = try flowContext(prev, now: closed)
            let spans = ctx.intervals.map { Span($0.start, max($0.start, min($0.end ?? ctx.now, ctx.now))) }
            if let first = ctx.spans.screen.spans.first, let last = ctx.spans.screen.spans.last {
                // Its meetings from the record, as today's line draws them (backlog 135).
                let l = try ledger(prev, now: closed)
                let intervalSet = SpanSet(spans)
                let meetingSet = SpanSet(l.meetings.map { Span($0.start, $0.end) }).clipped(to: ctx.window)
                    .subtract(intervalSet).subtract(ctx.breakSpans)
                value = Flow.Yesterday(dayLine: Self.daySegments(ctx, meetings: meetingSet, tasks: SpanSet()),
                                       intervals: ctx.intervals.count, intervalS: spans.reduce(0) { $0 + $1.length },
                                       screenS: ctx.spans.screen.total,
                                       restS: SpanSet(ctx.breaks.map { $0.span(now: ctx.now) }).clipped(to: ctx.window).total,
                                       dayStart: first.start, finishedAt: last.end)
                // A Day counted in sessions shows its stack; an earlier one recorded no closes.
                let ledger = try ledger(prev, now: closed)
                if sessionsFirst(prev) {
                    let units = try listedUnits(prev, ledger: ledger, until: ctx.now)
                    value?.stack = Self.stack(units, until: ctx.now)
                }
                // The Day stopped at or before its finish.
                let stop = try stop(prev, ledger: ledger, now: closed)
                value?.tags = Celebration.isOnTime(finish: stop.finish, overrunS: stop.overrunS) ? [Celebration.onTime] : []
                // Where its finish stood, beside when it really ended (backlog 139).
                value?.finish = stop.finish
                value?.finishMode = stop.mode?.rawValue
                // Its figures as its tiles show them (backlog 121), read from that Day's own flow.
                if sessionsFirst(prev) {
                    let f = try flow(prev, ledger: ledger, names: try lineNames(day: prev.id, ledger: ledger), stop: stop, now: closed)
                    value?.onFocusS = f.today.onFocusS
                    value?.offFocusS = f.today.offFocusS
                    value?.switches = f.today.switches
                    value?.restDueS = f.rest.dueS
                }
            }
        }
        yesterdayCache = (d.id, value)
        return value
    }

    // MARK: Celebrations

    /// The Day's ended intervals in the order they ran, each with whether it stayed on
    /// its session with no switch and no glance (`Celebration.Piece`): a glance ends
    /// "Unbroken" as a switch does (backlog 117), so every change of line counts here.
    static func pieces(_ intervals: [IntervalRecord], switches: [DayLedger.Switch], until t: Double) -> [(id: Int, piece: Celebration.Piece)] {
        intervals.filter { $0.end != nil }.sorted { $0.start < $1.start }.map { iv in
            let span = Span(iv.start, max(iv.start, min(iv.end ?? t, t)))
            let switched = switches.contains { $0.at > span.start && $0.at < span.end && $0.from != nil && $0.to != nil }
            return (iv.id, .init(lengthS: span.length, unbroken: iv.line != nil && span.length >= Celebration.unbrokenS && !switched))
        }
    }

    /// What a released Day leaves for the celebrations of the Days after it: its
    /// longest run of unbroken intervals, and the sessions it closed.
    struct DayStats: Equatable {
        var bestRunS: Double
        var closed: Int
    }

    /// A released Day's stats, kept in `meta` once computed, for the release they were
    /// computed for. Nil for the open Day.
    func dayStats(_ d: DayRow) throws -> DayStats? {
        guard let released = d.releasedAt else { return nil }
        let key = "day_stats/\(d.id)", stamp = Clock.iso(released)
        if let v = try store.rows("SELECT value FROM meta WHERE key = ?", [.text(key)]).first?["value"] as? String {
            let parts = v.split(separator: "|")
            if parts.count == 3, parts[0] == stamp, let run = Double(parts[1]), let closed = Int(parts[2]) {
                return DayStats(bestRunS: run, closed: closed)
            }
        }
        let l = try ledger(d, now: released)
        let ctx = try flowContext(d, now: released)
        let run = Celebration.bestRun(Self.pieces(ctx.intervals, switches: l.switches, until: ctx.now).map(\.piece))
        let closed = sessionsFirst(d) ? Self.stack(try listedUnits(d, ledger: l, until: ctx.now), until: ctx.now).closed : 0
        try store.run("INSERT OR REPLACE INTO meta(key, value) VALUES (?, ?)", [.text(key), .text("\(stamp)|\(run)|\(closed)")])
        return DayStats(bestRunS: run, closed: closed)
    }

    /// The released Days of the six days before `d` opened.
    func weekBefore(_ d: DayRow) throws -> [DayStats] {
        let from = d.openedAt.addingTimeInterval(-6.5 * 86_400)
        return try days().filter { $0.id != d.id && $0.releasedAt != nil && $0.openedAt >= from && $0.openedAt < d.openedAt }
            .compactMap(dayStats)
    }

    /// What the interval just ended earned a tag for, and the week behind each of the
    /// week's tags (the earlier days in order, then today). The week's stats are read
    /// only when the interval could earn one of the week's tags.
    func tags(_ last: IntervalRecord, closedAt: Double?, closedToday: Int?, day d: DayRow, ctx: FlowContext,
              ledger l: DayLedger) throws -> (tags: [String], weekRunsS: [Double]?, weekClosed: [Int]?) {
        var out: [String] = []
        var weekRuns: [Double]?, weekClosed: [Int]?
        let pieces = Self.pieces(ctx.intervals, switches: l.switches, until: ctx.now)
        if let n = pieces.firstIndex(where: { $0.id == last.id }), pieces[n].piece.unbroken {
            out.append(Celebration.unbroken)
            let all = pieces.map(\.piece)
            let run = Celebration.run(endingAt: n, all)
            // Every run that ended before this one began: earlier today, and the week before.
            var start = n
            while start > 0, all[start - 1].unbroken { start -= 1 }
            let today = Celebration.bestRun(Array(all[..<start]))
            let before = try weekBefore(d).map(\.bestRunS)
            let week = before.max() ?? 0
            if Celebration.isBestWeek(run: run, earlier: max(today, week)) {
                out.append(Celebration.bestWeek)
                weekRuns = before + [run]
            }
        }
        if closedAt != nil {
            out.append(Celebration.closed)
            if last.endedBy == "task_done", let closedToday {
                let before = try weekBefore(d).map(\.closed)
                if Celebration.isMostClosed(closedToday: closedToday, earlier: before) {
                    out.append(Celebration.mostClosedWeek)
                    weekClosed = before + [closedToday]
                }
            }
        }
        return (out, weekRuns, weekClosed)
    }

    /// The next interval is the last one again: its mode, its length and, while it is
    /// not done, its task, on a later Day too. The task is its open line in the Day,
    /// or its name when the Day has no line for it yet. A task that is done gives way
    /// to the task of the session in front, and then to no task.
    ///
    /// Sessions first (`usable` set): the next interval is on the session or group the
    /// person last worked in, while it is open; else on the last interval's, while that
    /// is open; else on none. Nothing is carried from an earlier Day.
    func prepDefaults(openLines: Set<String>, active: String?, day d: DayRow?, usable: Set<String>? = nil,
                      units: Set<String> = []) throws -> Flow.PrepDefaults {
        let last = try store.rows("SELECT * FROM interval ORDER BY id DESC LIMIT 1").compactMap(Self.interval).first
        var line: String?, name: String?, at: Double?
        if let usable {
            line = active.flatMap { usable.contains($0) && units.contains($0) ? $0 : nil }
                ?? last?.line.flatMap { usable.contains($0) ? $0 : nil }
            return Flow.PrepDefaults(line: line.map(DayExport.shortId), mode: last?.mode ?? .timebox, plannedS: last?.plannedS ?? 1500,
                                     presetsS: Self.presetsS)
        }
        if let lastLine = last?.line {
            if openLines.contains(lastLine) {
                line = lastLine
            } else if let id = try taskOfLine(lastLine), let rec = try task(id), rec.doneAt == nil {
                let today = try d.map { try store.rows("SELECT id FROM line WHERE day_id = ? AND task_id = ? ORDER BY n DESC",
                                                       [.text($0.id), .int(id)]).compactMap { $0["id"] as? String } } ?? []
                if let open = today.first(where: openLines.contains) {
                    line = open
                } else if today.isEmpty, rec.kind == .named, let n = rec.name, !n.isEmpty {
                    name = n
                    at = last?.start
                }
            }
        }
        if line == nil, name == nil { line = active.flatMap { openLines.contains($0) ? $0 : nil } }
        return Flow.PrepDefaults(line: line.map(DayExport.shortId), mode: last?.mode ?? .timebox, plannedS: last?.plannedS ?? 1500,
                                 presetsS: Self.presetsS, task: name, taskAt: at)
    }

    /// How far back Preparation's field finds a chat by its typed prompts.
    static let earlierChatReachS: Double = 14 * 86_400

    /// The app a chat runs in, by bundle ID: the host the registry last saw it in
    /// (the Claude desktop app, Rex, a terminal), Codex for a Codex thread, else the app
    /// last in front while the chat was; nil when none is known. The three are read for
    /// every chat once per half minute; a chat new within it is read on its own. `t` is the
    /// moment of asking and never a moment in the past: another half minute reads the
    /// whole focus record again (backlog 187).
    func chatApp(_ sid: String, at t: Double) throws -> String? {
        let bucket = Int(t / 30)
        if chatApps?.bucket != bucket {
            // Later rows overwrite earlier ones, so each chat keeps its latest; the host
            // wins over Codex, and both over the app in front.
            var apps: [String: String] = [:]
            for r in try store.rows("""
                SELECT session_id, bundle_id FROM focus WHERE session_id IS NOT NULL AND bundle_id IS NOT NULL ORDER BY at
                """) {
                if let sid = r["session_id"] as? String, let b = r["bundle_id"] as? String { apps[sid] = b }
            }
            for r in try store.rows("SELECT id FROM session WHERE tool = ?", [.text(CodexSource.tool)]) {
                if let sid = r["id"] as? String { apps[sid] = CodexDrafts.bundleId }
            }
            var hosts: [String: String] = [:]
            for r in try store.rows("SELECT session_id, host_bundle FROM registry WHERE host_bundle IS NOT NULL ORDER BY seen_at") {
                if let sid = r["session_id"] as? String, let b = r["host_bundle"] as? String { hosts[sid] = b }
            }
            apps.merge(hosts) { _, host in host }
            chatApps = (bucket, apps)
        }
        if let hit = chatApps?.apps[sid] { return hit.isEmpty ? nil : hit }
        let app = try readChatApp(sid) ?? ""
        chatApps?.apps[sid] = app
        return app.isEmpty ? nil : app
    }

    /// One chat's app, from the same sources in the same order as `chatApp`.
    func readChatApp(_ sid: String) throws -> String? {
        if let host = try store.rows("""
            SELECT host_bundle FROM registry WHERE session_id = ? AND host_bundle IS NOT NULL ORDER BY seen_at DESC LIMIT 1
            """, [.text(sid)]).first?["host_bundle"] as? String { return host }
        if try !store.rows("SELECT 1 FROM session WHERE id = ? AND tool = ?", [.text(sid), .text(CodexSource.tool)]).isEmpty {
            return CodexDrafts.bundleId
        }
        return try store.rows("""
            SELECT bundle_id FROM focus WHERE session_id = ? AND bundle_id IS NOT NULL ORDER BY at DESC LIMIT 1
            """, [.text(sid)]).first?["bundle_id"] as? String
    }

    /// Tasks and chats from earlier Days that the Day `day` has no line for, most
    /// recent first: named tasks still open, and chats with a typed prompt in the last
    /// two weeks that no task holds. `known` are the sessions the Day already lists.
    ///
    /// Sessions first: a name is a manual session (it holds no session) or a group
    /// (two or more), and says which; a name that holds one session is left out,
    /// since the chat itself is found. Every chat is found, whichever task holds it.
    func earlier(day: String?, now t: Double, known: Set<String>, sessions: Bool = false) throws -> [Flow.Earlier] {
        var out: [Flow.Earlier] = []
        for r in try store.rows("""
            SELECT t.name AS name,
                   (SELECT count(*) FROM task_source s WHERE s.task_id = t.id AND s.kind = 'session') AS members,
                   max(coalesce((SELECT max(i.start_at) FROM interval i WHERE i.line_id = l.id), l.created_at)) AS at
            FROM task t JOIN line l ON l.task_id = t.id
            WHERE t.kind = 'named' AND t.done_at IS NULL AND t.name IS NOT NULL AND t.name <> '' AND l.name_source <> 'calendar'
            GROUP BY t.id HAVING sum(CASE WHEN l.day_id = ? THEN 1 ELSE 0 END) = 0
            ORDER BY at DESC LIMIT 40
            """, [.text(day ?? "")]) {
            guard let name = r["name"] as? String, let at = Self.t(r["at"]) else { continue }
            let members = r["members"] as? Int ?? 0
            if sessions, members == 1 { continue }
            out.append(.init(kind: "named", name: name, at: at, members: sessions ? members : nil))
        }
        // The prompt table is scanned for this, so the chats are kept for half a minute. The
        // field finds a chat by name, so the list reaches well past what a screen shows
        // (two weeks can hold well over a hundred chats).
        let bucket = Int(t / 30)
        if earlierChats?.day != day || earlierChats?.bucket != bucket {
            var chats: [Flow.Earlier] = []
            for r in try store.rows("""
                SELECT s.id AS id, s.title AS title, max(p.ts) AS at FROM prompt p JOIN session s ON s.id = p.session_id
                LEFT JOIN task_source x ON x.kind = 'session' AND x.key = s.id
                LEFT JOIN task t ON t.id = x.task_id
                WHERE p.kind = 'human' AND (p.actor IS NULL OR p.actor <> 'bot') AND p.ts >= ? AND s.title IS NOT NULL AND s.title <> ''
                AND (? = 1 OR t.id IS NULL OR (t.kind = 'session' AND t.done_at IS NULL))
                GROUP BY s.id ORDER BY at DESC LIMIT 250
                """, [.text(Self.iso(t - Self.earlierChatReachS)), .int(sessions ? 1 : 0)]) {
                guard let id = r["id"] as? String, let title = r["title"] as? String, let at = Self.t(r["at"]) else { continue }
                chats.append(.init(kind: "session", name: title, session: id, at: at, app: try chatApp(id, at: t)))
            }
            earlierChats = (day, bucket, chats)
        }
        out += (earlierChats?.chats ?? []).filter { !known.contains($0.session ?? "") }
        return out.sorted { $0.at > $1.at }
    }

    /// The flow with no Day open: Home before anything, with whatever balance the last
    /// Day leaves at `now`.
    public func emptyFlow(now: Date) throws -> Flow {
        let t = now.timeIntervalSince1970
        let settings = try Settings.load(paths)
        let rest = settings.policy.rest
        var due = 0.0
        if let prev = try days().last(where: { $0.openedAt < now }) {
            let ctx = try flowContext(prev, now: prev.releasedAt ?? prev.releaseAt)
            due = Rhythm.carry(closing: ctx.due, closedAt: ctx.now, opensAt: t)
        }
        return Flow(moment: .home, homeVariant: .firstOpen,
                    rest: .init(dueS: due, strongS: rest.strongS, stepS: rest.stepS, strong: due >= rest.strongS, ratio: rest.ratio,
                                strongAt: due >= rest.strongS ? nil : t + (rest.strongS - due) * rest.ratio),
                    dayLine: [], tasks: [], prep: try prepDefaults(openLines: [], active: nil, day: nil),
                    bots: .init(running: 0, peakToday: 0, peakAt: nil),
                    finish: .init(at: nil, mode: nil, proposed: settings.policy.endOfDay.defaultFinish, overrunS: 0, needsSetting: true),
                    today: .init(screenS: 0, awayS: 0, restTakenS: 0, extraRestS: 0, intervalS: 0, intervals: 0,
                                 longestStretchS: 0, switches: 0, dayStart: t),
                    earlier: try earlier(day: nil, now: t, known: [], sessions: settings.policy.unit == .sessions),
                    unit: settings.policy.unit.rawValue)
    }

    // MARK: Writes

    func insertBreak(_ d: DayRow, kind: Flow.BreakKind, at t: Double, due: Double) throws {
        try store.run("""
            INSERT INTO rest_break(day_id, start_at, planned_end_at, strict, cover, origin, kind, due_at_start_s)
            VALUES (?,?,?,?,?,?,?,?)
            """, [.text(d.id), .text(Self.iso(t)), .text(Self.iso(t + max(0, due))), .int(0),
                  .int(1), .text("flow"), .text(kind.rawValue), .double(max(0, due))])
    }

    func endInterval(_ iv: IntervalRecord, at t: Double, by why: String) throws {
        try store.run("UPDATE interval SET end_at = ?, ended_by = ? WHERE id = ? AND end_at IS NULL",
                      [.text(Self.iso(max(iv.start, t))), .text(why), .int(iv.id)])
    }

    /// A Timebox's committed break, for whatever is due at `t`; one of zero length is skipped.
    func committedBreak(_ d: DayRow, at t: Date) throws {
        let due = try flowContext(d, now: t).due
        if due >= 1 { try insertBreak(d, kind: .committed, at: t.timeIntervalSince1970, due: due) }
    }

    func refuseWhileAsked(_ ctx: FlowContext) throws {
        if ctx.question != nil { throw BookError.invalid("answer the presence question first") }
    }

    /// Starts an interval now. The task is optional: an open line (`line`), a name
    /// that opens one (`task`), or a chat (`session`), which gets a line in the Day and
    /// becomes a task under its title. Refused while an interval or a break runs. A
    /// running meeting ends here. `from` starts it earlier, as Start on the offer for a
    /// new chat does from the chat's opening (backlog 132): never before the Day opened
    /// or the last interval or break ended, and never after `t`.
    @discardableResult
    public func startInterval(mode: Flow.Mode, minutes: Double, line ref: String? = nil, task: String? = nil,
                              session: String? = nil, coordination: Bool = false, at t: Date = Date(), from: Date? = nil,
                              origin: String = "manual") throws -> IntervalRecord {
        guard minutes.isFinite, minutes > 0, minutes <= 24 * 60 else { throw BookError.invalid("an interval needs a length in minutes") }
        let name = task?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if [ref != nil, !name.isEmpty, session != nil].filter({ $0 }).count > 1 {
            throw BookError.invalid("an interval takes a line, a new task or a session, not two of them")
        }
        if coordination, ref != nil || !name.isEmpty || session != nil { throw BookError.invalid("coordination runs on no session of its own") }
        let d = try writableDay(at: t)
        let ctx = try flowContext(d, now: t)
        if ctx.running != nil { throw BookError.invalid("an interval is running") }
        if ctx.breakNow != nil { throw BookError.invalid("a break is running") }
        let st = try stop(d, ledger: try ledger(d, now: t), now: t)
        if st.locked { throw BookError.invalid("the Day is locked") }
        if st.stoppedAt != nil { throw BookError.invalid("the day is stopped; Work some more first") }
        if Self.finishAsked(st, ctx) { throw BookError.invalid("the finish has come; stop for today or take more time first") }
        if let m = try runningMeetings(day: d.id, at: t.timeIntervalSince1970).last, try meetingAsk(m, at: t.timeIntervalSince1970).call {
            throw BookError.invalid("you are in a call; end the meeting first")
        }
        var line: String?
        // The session picked, kept with the start: a group's interval goes by its name
        // until the person works in another of the group's sessions (issue 185).
        var picked: String?
        if let ref {
            var id = try resolveLine(ref, day: d.id)
            // A session's own line emptied by a grouping: the interval runs on the line its
            // session belongs to now, its group (backlog 134).
            if let now = try emptiedLines(d)[id] {
                picked = try lineTasks(day: d.id)[id]?.session
                id = now
            }
            // A manual session closed today takes an interval again: it reopens (backlog 141).
            let st = try state(day: d.id)
            let manual = sessionsFirst(d) ? try manualLines(d) : []
            guard st.isOpen(id) || (st.status[id] == .done && manual.contains(id)) else { throw BookError.lineNotOpen(ref) }
            line = id
        }
        return try store.transaction {
            if let line { try reopenManual(line: line, day: d, at: t) }
            if let session {
                let sid = try knownSession(session)
                line = try chatLine(sid, day: d.id, at: t)
                picked = sid
            }
            try endMeetings(d, at: t, origin: "meeting_interval", except: line)
            if let line {
                // A chat picked for an interval becomes a task under the task unit; under
                // sessions it stays the session it is.
                if !sessionsFirst(d) { try promote(line: line, at: t) }
                try append(day: d.id, at: t, kind: .select, line: line, session: picked, origin: "manual")
            } else if !name.isEmpty {
                let id = try typedLine(name: name, day: d.id, at: t)
                try append(day: d.id, at: t, kind: .select, line: id, origin: "manual")
                line = id
            }
            var start = t
            if let from {
                let floor = (ctx.intervals.compactMap(\.end) + ctx.breaks.compactMap(\.end))
                    .reduce(d.openedAt.timeIntervalSince1970, max)
                start = Date(timeIntervalSince1970: min(t.timeIntervalSince1970, max(floor, from.timeIntervalSince1970)))
            }
            try store.run("INSERT INTO interval(day_id, line_id, mode, planned_s, start_at, origin) VALUES (?,?,?,?,?,?)",
                          [.text(d.id), .text(line), .text(mode.rawValue), .double(minutes * 60), .text(Clock.iso(start)),
                           .text(coordination ? Self.coordinationOrigin : origin)])
            return try intervals(day: d.id).last { $0.end == nil }!
        }
    }

    /// The session an interval stands under: of the ones on its line's list, the one in
    /// front last inside it; when none was, the one it was picked on, or the first.
    static func shownSession(line: String, unit: ListedUnit?, span: Span, slices: [DayLedger.Interval], picked: String?) -> String? {
        let listed = unit?.sessions.map(\.session) ?? []
        return slices.last { s in s.line == line && s.end > span.start && s.start < span.end && s.session.map(listed.contains) ?? false }?.session
            ?? picked.flatMap { listed.contains($0) ? $0 : nil } ?? listed.first
    }

    private func shownSession(_ iv: IntervalRecord, day d: DayRow, at t: Date) throws -> String? {
        let now = t.timeIntervalSince1970
        let l = try ledger(d, now: t)
        guard var line = iv.line else { return nil }
        let emptied = try emptiedLines(d)
        var hops = 0
        while let into = l.lines.first(where: { $0.id == line })?.mergedInto ?? emptied[line], hops < 32 { line = into; hops += 1 }
        let unit = try listedUnits(d, ledger: l, until: now).first { $0.line == line }
        return Self.shownSession(line: line, unit: unit, span: Span(iv.start, max(iv.start, now)),
                                 slices: l.intervals.sorted { $0.start < $1.start }, picked: try pickedSession(iv))
    }

    /// Task done (`done`) or End. Task done marks the task's line done. A Timebox
    /// ends into its committed break.
    public func finishInterval(done: Bool, at t: Date = Date()) throws {
        let d = try writableDay(at: t)
        let ctx = try flowContext(d, now: t)
        guard let iv = ctx.running else { throw BookError.invalid("no interval is running") }
        try refuseWhileAsked(ctx)
        // Read before the interval ends: the session it stands under as the person sees it.
        let shown = done && sessionsFirst(d) && !iv.coordination ? try shownSession(iv, day: d, at: t) : nil
        try store.transaction {
            try endInterval(iv, at: t.timeIntervalSince1970, by: done ? "task_done" : "end")
            if done, let line = iv.line, sessionsFirst(d) {
                // Sessions first: Done closes the session the interval stands under, or its
                // manual session. Sessions linked to it stay open, and the stack steps down
                // with the last of them. A coordination interval from before those rules
                // were retired has nothing to close.
                if let shown {
                    try recordClose(session: shown, day: d.id, at: t.timeIntervalSince1970, how: .done)
                } else {
                    try closeUnit(line: line, day: d, at: t, how: .done)
                }
            } else if done, let line = iv.line, try state(day: d.id).isOpen(line) {
                try append(day: d.id, at: t, kind: .done, line: line, origin: "manual")
                try markTaskDone(line: line, at: t)
            }
            if iv.mode == .timebox { try committedBreak(d, at: t) }
        }
    }

    /// "Start break now" during a Timebox's grace.
    public func graceNow(at t: Date = Date()) throws {
        let d = try writableDay(at: t)
        let ctx = try flowContext(d, now: t)
        guard let iv = ctx.running, iv.graceUntil != nil else { throw BookError.invalid("no grace is running") }
        try refuseWhileAsked(ctx)
        try store.transaction {
            try endInterval(iv, at: t.timeIntervalSince1970, by: "limit")
            try committedBreak(d, at: t)
        }
    }

    /// A running Sprint becomes a Timebox: it ends `minutes` from now, or at its target
    /// while the target is still ahead (`target`). The interval keeps its start, its
    /// task and its time so far, and from here it follows the Timebox's rules.
    @discardableResult
    public func makeTimebox(minutes: Double? = nil, target: Bool = false, at t: Date = Date()) throws -> IntervalRecord {
        try tighten(from: .sprint, minutes: minutes, target: target, at: t)
    }

    /// A running Timebox ends sooner: `minutes` from now, before its own end. A later
    /// end is refused, and so is an end at or before now, which End gives.
    @discardableResult
    public func endSooner(minutes: Double, at t: Date = Date()) throws -> IntervalRecord {
        try tighten(from: .timebox, minutes: minutes, target: false, at: t)
    }

    /// Where a Timebox's length before its last `interval sooner` is kept, so that one
    /// shortening can be taken back.
    static func soonerKey(_ interval: Int) -> String { "sooner_undo/\(interval)" }

    /// The length a running Timebox had before it was last shortened, while that end
    /// can still be put back: not at its limit, and longer than its length now.
    func shortenedFrom(_ iv: IntervalRecord) throws -> Double? {
        guard iv.mode == .timebox, iv.end == nil, iv.graceUntil == nil else { return nil }
        guard let v = try store.rows("SELECT value FROM meta WHERE key = ?", [.text(Self.soonerKey(iv.id))]).first?["value"] as? String,
              let was = Double(v), was > iv.plannedS + 0.5 else { return nil }
        return was
    }

    /// Undo of the last `interval sooner`: the Timebox gets back the end it had before.
    /// This is the one way an end moves later, and only to the length the user had
    /// already committed to; `interval sooner` still refuses any later end.
    @discardableResult
    public func restoreEnd(at t: Date = Date()) throws -> IntervalRecord {
        let d = try writableDay(at: t)
        let ctx = try flowContext(d, now: t)
        guard let iv = ctx.running else { throw BookError.invalid("no interval is running") }
        try refuseWhileAsked(ctx)
        guard let was = try shortenedFrom(iv) else { throw BookError.invalid("the Timebox has no shortening to take back") }
        try store.transaction {
            try store.run("UPDATE interval SET planned_s = ? WHERE id = ? AND end_at IS NULL", [.double(was), .int(iv.id)])
            try store.run("DELETE FROM meta WHERE key = ?", [.text(Self.soonerKey(iv.id))])
        }
        return try intervals(day: d.id).first { $0.id == iv.id }!
    }

    /// A running interval's commitment gets firmer and never looser.
    private func tighten(from mode: Flow.Mode, minutes: Double?, target: Bool, at t: Date) throws -> IntervalRecord {
        let d = try writableDay(at: t)
        let ctx = try flowContext(d, now: t)
        guard let iv = ctx.running else { throw BookError.invalid("no interval is running") }
        try refuseWhileAsked(ctx)
        guard iv.mode == mode else {
            throw BookError.invalid(mode == .sprint
                ? "the interval is a Timebox already; `interval sooner` moves its end earlier"
                : "an interval with no box has no end to move; `interval timebox` makes it a Timebox")
        }
        if iv.graceUntil != nil { throw BookError.invalid("the Timebox is at its limit") }
        let elapsed = max(0, t.timeIntervalSince1970 - iv.start)
        let planned: Double
        if target {
            guard iv.plannedS > elapsed + 1 else { throw BookError.invalid("the target has passed; give the minutes from now") }
            planned = iv.plannedS
        } else {
            guard let minutes, minutes.isFinite, minutes > 0, minutes <= 24 * 60 else {
                throw BookError.invalid("the new end is a number of minutes from now; End stops the interval now")
            }
            planned = elapsed + minutes * 60
        }
        if mode == .timebox, planned > iv.plannedS - 0.5 {
            throw BookError.invalid("a Timebox can end sooner, never later")
        }
        try store.transaction {
            // A Timebox shortened keeps the length it had, for one Undo; a Sprint made a
            // Timebox has no earlier end to go back to.
            if mode == .timebox {
                try store.run("INSERT OR REPLACE INTO meta(key, value) VALUES (?, ?)", [.text(Self.soonerKey(iv.id)), .text("\(iv.plannedS)")])
            } else {
                try store.run("DELETE FROM meta WHERE key = ?", [.text(Self.soonerKey(iv.id))])
            }
            try store.run("UPDATE interval SET mode = 'timebox', planned_s = ? WHERE id = ? AND end_at IS NULL",
                          [.double(planned), .int(iv.id)])
        }
        return try intervals(day: d.id).first { $0.id == iv.id }!
    }

    /// Answers the presence question about `gap`: "still here" (`leftAt` nil) makes the
    /// gap screen time; "left at T" ends the interval at T, and a Timebox then starts
    /// its committed break for whatever is still due.
    public func answerPresence(gap id: String, leftAt: Date? = nil, at t: Date = Date()) throws {
        let d = try writableDay(at: t)
        let ctx = try flowContext(d, now: t)
        guard let iv = ctx.running, let g = ctx.question, g.id == id else {
            throw BookError.invalid("no open question about that gap")
        }
        var left: Double?
        if let leftAt {
            let b = Rhythm.leftBounds(g)
            let v = leftAt.timeIntervalSince1970
            guard v >= b.earliest - 0.5, v <= b.latest + 0.5 else {
                throw BookError.invalid("left at must lie between \(Self.iso(b.earliest)) and \(Self.iso(b.latest))")
            }
            left = min(max(v, b.earliest), b.latest)
        }
        try store.transaction {
            try store.run("""
                INSERT INTO presence_answer(gap_id, day_id, gap_start, gap_end, answer, left_at, at, origin) VALUES (?,?,?,?,?,?,?,?)
                """, [.text(g.id), .text(d.id), .text(Self.iso(g.span.start)), .text(Self.iso(g.span.end)),
                      .text(left == nil ? "here" : "left"), .text(left.map(Self.iso)), .text(Clock.iso(t)), .text("manual")])
            if let left {
                try endInterval(iv, at: left, by: "departure")
                if iv.mode == .timebox { try committedBreak(d, at: t) }
            }
        }
    }

    /// Take a break. Recovery by default; `commit` locks in the full balance. In a
    /// Timebox it does what End does: it ends the Timebox into its committed break
    /// (18 December 2026; before, it was refused until the strong nudge). It ends a
    /// running Sprint, and a running meeting.
    @discardableResult
    public func takeRest(commit: Bool, at t: Date = Date()) throws -> FlowBreak {
        let d = try writableDay(at: t)
        let ctx = try flowContext(d, now: t)
        if ctx.breakNow != nil { throw BookError.invalid("a break is already running") }
        if try stop(d, ledger: try ledger(d, now: t), now: t).locked { throw BookError.invalid("the Day is locked") }
        try refuseWhileAsked(ctx)
        var kind: Flow.BreakKind = commit ? .committed : .recovery
        let due = ctx.due
        // With nothing due yet there is nothing to commit to: the break is a plain one.
        if let iv = ctx.running, iv.mode == .timebox { kind = due >= 1 ? .committed : .recovery }
        if kind == .committed && due < 1 { throw BookError.invalid("no rest is due; there is nothing to commit to") }
        return try store.transaction {
            try endMeetings(d, at: t, origin: "meeting_break")
            if let iv = ctx.running { try endInterval(iv, at: t.timeIntervalSince1970, by: "break") }
            try insertBreak(d, kind: kind, at: t.timeIntervalSince1970, due: due < 1 ? 0 : due)
            return try flowBreaks(day: d.id).last { $0.end == nil }!
        }
    }

    /// Ends the running break: End break on a recovery break, the way out on a
    /// committed one (when the setting offers it). What is still due stays due.
    public func endRest(wayOut: Bool, at t: Date = Date()) throws {
        let d = try writableDay(at: t)
        let ctx = try flowContext(d, now: t)
        guard let b = ctx.breakNow else { throw BookError.invalid("no break is running") }
        let now = t.timeIntervalSince1970
        if !b.openEnded && now >= b.plannedEnd {
            try store.run("UPDATE rest_break SET end_at = ?, ended_by = 'timer' WHERE id = ?", [.text(Self.iso(b.plannedEnd)), .int(b.id)])
            return
        }
        if b.kind == .committed {
            guard wayOut else { throw BookError.invalid("a committed break ends at its countdown or through the way out") }
            guard ctx.rest.wayOut else { throw BookError.invalid("the way out is switched off") }
            try store.run("UPDATE rest_break SET end_at = ?, ended_by = 'way_out', way_out = 1 WHERE id = ?",
                          [.text(Self.iso(now)), .int(b.id)])
        } else {
            try store.run("UPDATE rest_break SET end_at = ?, ended_by = 'user' WHERE id = ?", [.text(Self.iso(now)), .int(b.id)])
        }
        // Ending a break early is a choice to keep going: with the balance still at the
        // nudge's level, the next nudge comes a step higher instead of at once.
        if ctx.due >= ctx.nudgeLevel {
            try store.run("INSERT INTO nudge_answer(day_id, at, due_s) VALUES (?,?,?)", [.text(d.id), .text(Clock.iso(t)), .double(ctx.due)])
        }
    }

    /// Continue, the answer to "End your break?".
    public func continueRest(at t: Date = Date()) throws {
        let d = try writableDay(at: t)
        guard let b = try flowBreaks(day: d.id).last(where: { $0.end == nil }), b.kind == .recovery else {
            throw BookError.invalid("no recovery break is running")
        }
        try store.run("UPDATE rest_break SET continue_at = ? WHERE id = ?", [.text(Clock.iso(t)), .int(b.id)])
    }

    /// Keep going, the answer to the strong nudge: the next one comes a step higher.
    public func keepGoingPastNudge(at t: Date = Date()) throws {
        let d = try writableDay(at: t)
        let ctx = try flowContext(d, now: t)
        guard ctx.nudgeRaised else { throw BookError.invalid("no nudge is raised") }
        try store.run("INSERT INTO nudge_answer(day_id, at, due_s) VALUES (?,?,?)", [.text(d.id), .text(Clock.iso(t)), .double(ctx.due)])
    }

    /// The island was opened: Home is no longer the Day's first open.
    public func flowOpened(at t: Date = Date()) throws {
        guard let d = try currentDay(), d.openedAt <= t, t < d.releaseAt else { return }
        if try store.rows("SELECT 1 FROM flow_open WHERE day_id = ? LIMIT 1", [.text(d.id)]).isEmpty {
            try store.run("INSERT INTO flow_open(day_id, at) VALUES (?,?)", [.text(d.id), .text(Clock.iso(t))])
        }
    }

    // MARK: Skydive during a break

    /// Skydive moved the pointer or typed within `Agent.quietS`.
    func agentWorking(at t: Double) throws -> Bool {
        try !store.rows("SELECT 1 FROM presence_span WHERE end_at > ? AND start_at <= ? AND kind = 'agent' LIMIT 1",
                        [.text(Self.iso(t - Agent.quietS)), .text(Self.iso(t))]).isEmpty
    }

    /// A break, committed or not, leaves the screen uncovered while Skydive works, which
    /// needs to see it, or once the cover was given up to it.
    func uncovered(_ b: FlowBreak, at t: Double) throws -> Bool {
        guard agentRuns else { return false }
        if try agentWorking(at: t) { return true }
        return try !store.rows("SELECT 1 FROM meta WHERE key = 'agent_break' AND value = ?", [.text(String(b.id))]).isEmpty
    }

    /// The cover lifts so Skydive can work; the break runs on.
    public func yieldCover(at t: Date = Date()) throws {
        let d = try writableDay(at: t)
        guard let b = try flowBreaks(day: d.id).last(where: { $0.end == nil }) else {
            throw BookError.invalid("no break is running")
        }
        guard agentRuns else { throw BookError.invalid("\(Agent.name) is not running") }
        try store.run("INSERT OR REPLACE INTO meta(key, value) VALUES ('agent_break', ?)", [.text(String(b.id))])
    }

    /// An uncovered committed break: the person's own input, past the first moments, adds
    /// up, and breaks it. A break that is not committed asks instead, as under its cover.
    public func tickOpenBreak(now: Date, touching: Bool) throws {
        guard let d = try currentDay(), d.openedAt <= now, now < d.releaseAt,
              let b = try flowBreaks(day: d.id).last(where: { $0.end == nil }), b.kind == .committed else { touched = nil; return }
        if touched?.id != b.id { touched = (b.id, 0) }
        let t = now.timeIntervalSince1970
        guard touching, t >= b.start + Agent.settleS, try uncovered(b, at: t) else { return }
        touched?.seconds += 1
        if (touched?.seconds ?? 0) >= Agent.breakingS {
            try store.run("UPDATE rest_break SET end_at = ?, ended_by = 'broken' WHERE id = ?", [.text(Self.iso(t)), .int(b.id)])
            touched = nil
        }
    }

    // MARK: Timed transitions

    /// The host's once-a-second step on the open Day: a break ends at its planned end
    /// (an open-ended one on the first input after a minute); a closed lid ends a running
    /// interval; a Timebox at its limit
    /// starts its grace, or ends at the last input when nobody is there; the grace's
    /// end starts the committed break.
    public func tickFlow(now: Date) throws {
        guard let d = try currentDay(), d.openedAt <= now, now < d.releaseAt else { return }
        let ctx = try flowContext(d, now: now)
        let t = ctx.now
        if let b = ctx.breakNow {
            if b.openEnded {
                if let input = ctx.spans.firstInput(after: b.start + 60), input <= t {
                    try store.run("UPDATE rest_break SET end_at = ?, ended_by = 'input' WHERE id = ?", [.text(Self.iso(input)), .int(b.id)])
                }
            } else if t >= b.plannedEnd {
                try store.run("UPDATE rest_break SET end_at = ?, ended_by = 'timer' WHERE id = ?", [.text(Self.iso(b.plannedEnd)), .int(b.id)])
            }
            return
        }
        // A hard stop's lock ends a running interval at the lock, with no question after
        // it: nobody works on through a locked screen (backlog 096).
        if let iv = ctx.running {
            let st = try stop(d, ledger: try ledger(d, now: now), now: now)
            if st.locked, let at = st.lockedSpans.last?.start ?? st.lockAt {
                try endInterval(iv, at: at, by: "hard_stop")
                return
            }
        }
        // A closed lid, sleep, or a screen lock of half a minute ends a running interval
        // where it began, as a departure, with no question on the return; a Timebox
        // takes its committed break for what is still due (backlog 073).
        if let iv = ctx.running, let at = Rhythm.lidDeparture(start: iv.start, now: t, blocks: ctx.lid, screen: ctx.spans.screen,
                                                               presentS: d.policy.presentSeconds) {
            try store.transaction {
                try endInterval(iv, at: at, by: "departure")
                if iv.mode == .timebox { try committedBreak(d, at: now) }
            }
            return
        }
        guard let iv = ctx.running, iv.mode == .timebox else { return }
        switch Rhythm.timeboxStep(now: t, start: iv.start, plannedS: iv.plannedS, graceUntil: iv.graceUntil, graceS: ctx.rest.graceS,
                                  ongoingGapStart: ctx.spans.ongoing?.span.start, questionOpen: ctx.question != nil) {
        case .none:
            break
        case .grace(let until):
            if until <= t {
                try store.transaction {
                    try endInterval(iv, at: t, by: "limit")
                    try committedBreak(d, at: now)
                }
            } else {
                try store.run("UPDATE interval SET grace_until = ? WHERE id = ?", [.text(Self.iso(until)), .int(iv.id)])
            }
        case .departure(let at):
            try store.transaction {
                try endInterval(iv, at: at, by: "departure")
                try committedBreak(d, at: now)
            }
        case .end:
            try store.transaction {
                try endInterval(iv, at: t, by: "limit")
                try committedBreak(d, at: now)
            }
        }
    }

    /// At a Day's release: an open presence question resolves as left at the gap's
    /// start, a running interval ends, and a running break ends. Called inside the
    /// release's transaction, before the Day is marked released.
    @discardableResult
    func releaseFlow(_ d: DayRow) throws -> IntervalRecord? {
        let at = d.releaseAt.timeIntervalSince1970
        let ctx = try flowContext(d, now: d.releaseAt)
        var released: IntervalRecord?
        if let iv = ctx.running {
            if let g = ctx.spans.unanswered.first {
                let left = max(g.span.start, iv.start)
                try store.run("""
                    INSERT OR IGNORE INTO presence_answer(gap_id, day_id, gap_start, gap_end, answer, left_at, at, origin)
                    VALUES (?,?,?,?,?,?,?,?)
                    """, [.text(g.id), .text(d.id), .text(Self.iso(g.span.start)), .text(Self.iso(g.span.end)), .text("left"),
                          .text(Self.iso(left)), .text(Self.iso(at)), .text("release")])
                try endInterval(iv, at: left, by: "departure")
            } else {
                try endInterval(iv, at: at, by: "release")
                released = iv
            }
        }
        if let b = ctx.breakNow {
            let timer = !b.openEnded && b.plannedEnd <= at
            try store.run("UPDATE rest_break SET end_at = ?, ended_by = ? WHERE id = ?",
                          [.text(Self.iso(timer ? b.plannedEnd : at)), .text(timer ? "timer" : "release"), .int(b.id)])
        }
        return released
    }

    /// An interval the release ended carries on into the next Day (Tim, 23 November,
    /// backlog 103): from the release instant, on the same task, in the same mode, for
    /// the rest of its planned length, so it ends when it would have. The part before
    /// the release stays in the released Day. Not carried: an interval already past its
    /// planned end at the release (a Sprint over its target, a Timebox in its grace), and
    /// one whose planned end passed before the release was processed (the collector was
    /// down across it).
    func carryOver(_ iv: IntervalRecord, from d: DayRow, now: Date) throws {
        let at = d.releaseAt
        let left = iv.plannedS - (at.timeIntervalSince1970 - iv.start)
        guard left > 0, iv.graceUntil == nil, at.timeIntervalSince1970 + left > now.timeIntervalSince1970 else { return }
        // The session it stood under goes along, so a group's interval keeps its name.
        let shown = sessionsFirst(d) && !iv.coordination ? try shownSession(iv, day: d, at: at) : nil
        guard let next = try ensureDay(at: at, cause: "carry") else { return }
        try store.transaction {
            var line: String?
            if let old = iv.line, let task = try taskOfLine(old) {
                line = try ensureLine(task: task, day: next.id, at: at)
                try append(day: next.id, at: at, kind: .select, line: line, session: shown, origin: "carry")
            }
            try store.run("INSERT INTO interval(day_id, line_id, mode, planned_s, start_at, origin) VALUES (?,?,?,?,?,?)",
                          [.text(next.id), .text(line), .text(iv.mode.rawValue), .double(left), .text(Clock.iso(at)), .text("carry")])
        }
    }

    // MARK: Settings

    /// The settings the Settings window shows, as `settings.json` has them now.
    public func settingsGet() throws -> [String: Any] {
        let s = try Settings.load(paths)
        let eod = s.policy.endOfDay
        return ["rest.grace_s": s.policy.rest.graceS, "rest.way_out": s.policy.rest.wayOut,
                "end_of_day.default_finish": eod.defaultFinish, "calendar.enabled": s.calendarEnabled,
                "end_of_day.default_kind": eod.usualApplies ? eod.defaultMode.rawValue : "none",
                "day.release": String(format: "%02d:%02d", s.policy.releaseHour, s.policy.releaseMinute),
                "time_blocks.ledger": s.timeBlocksLedger?.path ?? "",
                "calendar.hard_stop": s.hardStopCalendar ?? "",
                "calendar.hard_stop_problem": try hardStopProblem() ?? ""]
    }

    /// A true or false setting as JSON, the CLI's words, or a number.
    static func flag(_ value: Any) -> Bool? {
        if let v = value as? Bool { return v }
        if let s = value as? String { return ["true", "yes", "on", "1"].contains(s) ? true : ["false", "no", "off", "0"].contains(s) ? false : nil }
        return (value as? Int).map { $0 != 0 }
    }

    /// Writes one setting to `settings.json`, after checking the whole file still
    /// reads. The grace length and the way out apply at once; the default finish, its kind, and the
    /// release (when the Day ends, the day starts, and a hard stop's lock lifts) apply
    /// from the next Day, since a Day freezes its policy when it opens.
    @discardableResult
    public func settingsSet(key: String, value: Any) throws -> [String: Any] {
        var obj: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: paths.settings.path) {
            guard let o = try JSONSerialization.jsonObject(with: Data(contentsOf: paths.settings)) as? [String: Any] else {
                throw BookError.settings("settings.json is not an object")
            }
            obj = o
        }
        var policy = obj["policy"] as? [String: Any] ?? [:]
        switch key {
        case "rest.grace_s":
            guard let v = value as? Double ?? (value as? Int).map(Double.init) ?? (value as? String).flatMap(Double.init),
                  v.isFinite, v >= 0, v <= 600 else { throw BookError.settings("rest.grace_s is 0 to 600 seconds") }
            var rest = policy["rest"] as? [String: Any] ?? [:]
            rest["grace_s"] = v
            policy["rest"] = rest
        case "rest.way_out":
            guard let b = Self.flag(value) else { throw BookError.settings("rest.way_out is true or false") }
            var rest = policy["rest"] as? [String: Any] ?? [:]
            rest["way_out"] = b
            policy["rest"] = rest
        case "end_of_day.default_finish":
            guard let v = value as? String, EndOfDay.parseClock(v) != nil else {
                throw BookError.settings("end_of_day.default_finish is HH:MM")
            }
            var eod = policy["end_of_day"] as? [String: Any] ?? [:]
            eod["default_finish"] = v
            policy["end_of_day"] = eod
        case "end_of_day.default_kind":
            // The usual finish's kind (backlog 139): none, a soft stop, or a hard stop.
            guard let v = value as? String, ["none", "soft", "hard"].contains(v) else {
                throw BookError.settings("end_of_day.default_kind is none, soft or hard")
            }
            var eod = policy["end_of_day"] as? [String: Any] ?? [:]
            eod["usual_applies"] = v != "none"
            if v != "none" { eod["default_mode"] = v }
            policy["end_of_day"] = eod
        case "day.release":
            guard let v = value as? String, let secs = EndOfDay.parseClock(v) else {
                throw BookError.settings("day.release is HH:MM")
            }
            policy["release_hour"] = Int(secs) / 3600
            policy["release_minute"] = (Int(secs) % 3600) / 60
        case "calendar.enabled":
            guard let b = Self.flag(value) else { throw BookError.settings("calendar.enabled is true or false") }
            var calendar = obj["calendar"] as? [String: Any] ?? [:]
            calendar["enabled"] = b
            obj["calendar"] = calendar
        case "calendar.hard_stop":
            // The calendar a confirmed hard stop goes on (backlog 154); empty puts it on none.
            guard let v = value as? String else { throw BookError.settings("calendar.hard_stop is a calendar identifier, or empty") }
            var calendar = obj["calendar"] as? [String: Any] ?? [:]
            calendar["hard_stop"] = v
            obj["calendar"] = calendar
        case "time_blocks.ledger":
            // The ledger the collector imports by itself (backlog 063); an empty value turns that off.
            guard let v = value as? String else { throw BookError.settings("time_blocks.ledger is a path, or empty") }
            var tb = obj["time_blocks"] as? [String: Any] ?? [:]
            tb["ledger"] = v
            obj["time_blocks"] = tb
        default:
            throw BookError.settings("unknown setting \(key); the keys are rest.grace_s, rest.way_out, end_of_day.default_finish, end_of_day.default_kind, day.release, calendar.enabled, calendar.hard_stop, time_blocks.ledger")
        }
        obj["policy"] = policy
        // The whole policy must still read before anything is written.
        try JSONDecoder().decode(DayPolicy.self, from: JSONSerialization.data(withJSONObject: policy)).validate()
        let data = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: paths.settings, options: .atomic)
        return try settingsGet()
    }
}
