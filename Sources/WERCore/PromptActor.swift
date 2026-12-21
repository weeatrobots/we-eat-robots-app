import Foundation

/// Whose a typed prompt is (docs/plans/2026-11-19-hosts-and-bots.md, "A turn is Tim's
/// when its chat was in front of him"). The tool's own record decides first, before a
/// prompt reaches this rule: only a record the tool calls typed by a person is stored
/// as a human prompt. Of those, one from the phone is the person's away from the Mac,
/// and every other counts as theirs only when its chat was in front of them with
/// input. Bots type too: an agent that starts a chat in a terminal, or drives one,
/// leaves the same typed record a person does.
public enum PromptActor {
    /// The person, at this Mac.
    public static let own = "own"
    /// The person, from another device: the chat stays theirs and takes no time here.
    public static let remote = "remote"
    public static let bot = "bot"

    /// How far back from a prompt its chat may have been in front. Scored on a recorded
    /// store: at 10 s every prompt an agent typed came out a bot's and nearly all of the
    /// rest the person's; at 30 s an agent's prompt slipped through.
    public static let windowSeconds = 10.0
    /// A prompt is judged once it is this old, so the focus observed up to its moment
    /// is in the store (the desktop app writes a click one to three seconds late).
    public static let graceSeconds = 5.0
    /// The furthest a queued prompt looks back for the moment it was typed.
    public static let queuedReachSeconds = 30.0 * 60

    /// How a host's chat in front was found, where the source knows the chat shown: a
    /// prompt into another chat of that host was not typed by the person looking at it.
    /// Typing in a terminal tab and a Codex draft name a chat without ruling the
    /// others out, since dictated text reaches a tab with no key.
    static let exclusive: Set<String> = [FocusResolution.desktopShown, FocusResolution.rexFocus]

    /// The verdict on a prompt recorded at `t` in `session`, whose host app is `host`.
    /// `focus` holds the observations up to `t`, in time order, starting at or before
    /// `from`; `input` the spans with keyboard, pointer or microphone in use. `from`
    /// is where the look back starts: the window before `t`, or for a queued prompt
    /// the start of the turn it waited behind.
    public static func judge(at t: Double, session: String, host: String?, via: String?, botApps: Set<String>,
                             from: Double, focus: [FocusObservation], input: SpanSet) -> String {
        if let host, botApps.contains(host) { return bot }
        if via == "remote" { return remote }
        guard let host else { return bot }
        var inFront = false
        for (i, f) in focus.enumerated() where f.at <= t {
            let until = i + 1 < focus.count ? focus[i + 1].at : .infinity
            guard until > from, f.bundleId == host else { continue }
            if f.session == session || f.session == nil || !exclusive.contains(f.resolution) { inFront = true; break }
        }
        // The key that sends a prompt lands a moment before the record's own time.
        let touched = !input.clipped(to: Span(from, t + 1)).spans.isEmpty
        return inFront && touched ? own : bot
    }
}

extension DayBook {
    /// A prompt from before this instant is never judged: it is the person's, as it was
    /// when it was taken in. The schema 8 migration stores the instant.
    public var actorSince: Date {
        get {
            if let cached = actorSinceCache { return cached }
            let s = (try? store.rows("SELECT value FROM meta WHERE key = 'actor_since'"))?.first?["value"] as? String
            let d = s.flatMap(Clock.parse) ?? .distantPast
            actorSinceCache = d
            return d
        }
        set {
            actorSinceCache = newValue
            store.tryRun("INSERT OR REPLACE INTO meta(key, value) VALUES ('actor_since', ?)", [.text(Clock.iso(newValue))])
        }
    }

    /// SQL over a prompt aliased `p`: the prompts that count as typed by the person at
    /// this Mac under the rule, for the session in front and the ledger.
    func ownPrompts(_ rule: DayPolicy.Actors) -> (sql: String, args: [Store.Value]) {
        switch rule {
        case .record:
            // The earlier rule knew Claude Code's chats only, and took the record's word.
            return ("p.kind = 'human' AND NOT EXISTS (SELECT 1 FROM session t WHERE t.id = p.session_id AND t.tool IS NOT NULL)", [])
        case .front:
            return ("p.kind = 'human' AND (p.actor = 'own' OR (p.actor IS NULL AND p.ts < ?))", [.text(Clock.iso(actorSince))])
        }
    }

    /// SQL: the session `id` holds typed prompts and every one of them was a bot's, so
    /// the chat is no chat of the person's to assign.
    static func botOnly(_ id: String) -> String {
        """
        (EXISTS (SELECT 1 FROM prompt b WHERE b.session_id = \(id) AND b.kind = 'human' AND b.actor = 'bot')
         AND NOT EXISTS (SELECT 1 FROM prompt b WHERE b.session_id = \(id) AND b.kind = 'human' AND (b.actor IS NULL OR b.actor <> 'bot')))
        """
    }

    /// The host app of a session at `t`: the registry row that was live then, else its
    /// latest; a Codex thread's host is the Codex app.
    func hostBundle(of session: String, at t: String) throws -> String? {
        if (try store.rows("SELECT tool FROM session WHERE id = ?", [.text(session)]).first?["tool"] as? String) == CodexSource.tool {
            return CodexDrafts.bundleId
        }
        let rows = try store.rows("""
            SELECT host_bundle FROM registry WHERE session_id = ? AND host_bundle IS NOT NULL
            ORDER BY (seen_at <= ? AND (gone_at IS NULL OR gone_at >= ?)) DESC, seen_at DESC LIMIT 1
            """, [.text(session), .text(t), .text(t)])
        return rows.first?["host_bundle"] as? String
    }

    /// Judges the typed prompts that wait for a verdict and are old enough to have one
    /// (`PromptActor.graceSeconds`), from the focus and presence stored around each.
    public func judgePrompts(now: Date, botApps: Set<String>) throws {
        let pending = try store.rows("""
            SELECT uuid, session_id, ts, via FROM prompt
            WHERE kind = 'human' AND actor IS NULL AND ts >= ? AND ts <= ? ORDER BY ts
            """, [.text(Clock.iso(actorSince)), .text(Clock.iso(now.addingTimeInterval(-PromptActor.graceSeconds)))])
        for p in pending {
            guard let uuid = p["uuid"] as? String, let sid = p["session_id"] as? String, let ts = p["ts"] as? String,
                  let t = Clock.parse(ts)?.timeIntervalSince1970 else { continue }
            let via = p["via"] as? String
            var from = t - PromptActor.windowSeconds
            if via == "queued" {
                // Typed while the agent was busy: it may have been typed any time since
                // the turn it waited behind began.
                let before = try store.rows("SELECT max(ts) AS ts FROM prompt WHERE session_id = ? AND ts < ?", [.text(sid), .text(ts)])
                    .first?["ts"] as? String
                let turn = before.flatMap(Clock.parse)?.timeIntervalSince1970 ?? 0
                from = min(from, max(turn, t - PromptActor.queuedReachSeconds))
            }
            let fromIso = Clock.iso(Date(timeIntervalSince1970: from))
            let rows = try store.rows("SELECT * FROM focus WHERE at <= ? ORDER BY at DESC, id DESC LIMIT 1", [.text(fromIso)])
                + store.rows("SELECT * FROM focus WHERE at > ? AND at <= ? ORDER BY at, id", [.text(fromIso), .text(ts)])
            let focus = rows.compactMap { r -> FocusObservation? in
                guard let at = (r["at"] as? String).flatMap(Clock.parse) else { return nil }
                return FocusObservation(at: at.timeIntervalSince1970, bundleId: r["bundle_id"] as? String,
                                        session: r["session_id"] as? String, resolution: r["resolution"] as? String ?? "")
            }
            let untilIso = Clock.iso(Date(timeIntervalSince1970: t + 1))
            let input = try store.rows("""
                SELECT start_at, end_at FROM presence_span WHERE kind IN ('input', 'key', 'mic') AND end_at >= ? AND start_at <= ?
                """, [.text(fromIso), .text(untilIso)]).compactMap { r -> Span? in
                guard let s = (r["start_at"] as? String).flatMap(Clock.parse), let e = (r["end_at"] as? String).flatMap(Clock.parse)
                else { return nil }
                // A single input point is a span of no length; it still is input.
                return Span(s.timeIntervalSince1970, max(e.timeIntervalSince1970, s.timeIntervalSince1970 + 0.001))
            }
            let verdict = PromptActor.judge(at: t, session: sid, host: try hostBundle(of: sid, at: ts), via: via, botApps: botApps,
                                            from: from, focus: focus, input: SpanSet(input))
            try store.run("UPDATE prompt SET actor = ? WHERE uuid = ?", [.text(verdict), .text(uuid)])
        }
    }
}
