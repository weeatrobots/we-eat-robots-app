import Foundation

/// How breaks fall due and how long they are; frozen with the Day's policy.
public struct BreakPolicy: Sendable, Equatable, Codable {
    /// `pomodoro` (25 minutes of work earn 5 of break, the default), `deep_rest`
    /// (45 and 15) or `custom` (the two lengths below as set).
    public var preset: String = "pomodoro"
    public var workS: Double = 25 * 60
    public var breakS: Double = 5 * 60
    /// Opt-in: the break starts on its own when it falls due, with the cover whatever
    /// `cover` says, and ending it early takes a confirmation.
    public var strict = false
    /// Opt-in: the run is a fixed interval of this many seconds from its start (a
    /// Pomodoro cycle), whatever the work in it; the break is `breakS`.
    public var fixedIntervalS: Double?
    /// A taken break covers every screen; off, it shows in the strip only.
    public var cover = true
    /// Absence longer than this resets the run (concept: 40 minutes).
    public var awayResetS: Double = 40 * 60
    /// The run review shows after the break (default) or before it.
    public var reviewAfterBreak = true

    enum CodingKeys: String, CodingKey {
        case preset, strict, cover
        case workS = "work_s", breakS = "break_s", fixedIntervalS = "fixed_interval_s", awayResetS = "away_reset_s"
        case reviewAfterBreak = "review_after_break"
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var p = BreakPolicy()
        p.preset = try c.decodeIfPresent(String.self, forKey: .preset) ?? p.preset
        switch p.preset {
        case "pomodoro": (p.workS, p.breakS) = (25 * 60, 5 * 60)
        case "deep_rest": (p.workS, p.breakS) = (45 * 60, 15 * 60)
        default: break
        }
        p.workS = try c.decodeIfPresent(Double.self, forKey: .workS) ?? p.workS
        p.breakS = try c.decodeIfPresent(Double.self, forKey: .breakS) ?? p.breakS
        p.strict = try c.decodeIfPresent(Bool.self, forKey: .strict) ?? p.strict
        p.fixedIntervalS = try c.decodeIfPresent(Double.self, forKey: .fixedIntervalS)
        p.cover = try c.decodeIfPresent(Bool.self, forKey: .cover) ?? p.cover
        p.awayResetS = try c.decodeIfPresent(Double.self, forKey: .awayResetS) ?? p.awayResetS
        p.reviewAfterBreak = try c.decodeIfPresent(Bool.self, forKey: .reviewAfterBreak) ?? p.reviewAfterBreak
        self = p
    }

    /// A preset's lengths must match its name; custom lengths go with `custom`.
    func validate() throws {
        func fail(_ m: String) throws -> Never { throw DayPolicy.InvalidPolicy(description: "policy: breaks: \(m)") }
        if !["pomodoro", "deep_rest", "custom"].contains(preset) { try fail("preset must be pomodoro, deep_rest or custom") }
        if preset == "pomodoro" && (workS, breakS) != (1500, 300) { try fail("pomodoro is 25/5; use preset custom") }
        if preset == "deep_rest" && (workS, breakS) != (2700, 900) { try fail("deep_rest is 45/15; use preset custom") }
        for (n, v) in [("work_s", workS), ("break_s", breakS), ("away_reset_s", awayResetS)] where !(v.isFinite && v > 0) {
            try fail("\(n) must be a positive number of seconds")
        }
        if let f = fixedIntervalS, !(f.isFinite && f > 0) { try fail("fixed_interval_s must be positive") }
    }

    /// Strict breaks cover the screens whatever the cover setting says.
    public var coverTakenBreaks: Bool { strict || cover }
}

/// A taken break as stored.
public struct BreakRecord: Sendable, Equatable, Codable {
    public var id: Int
    public var start: Double
    public var plannedEnd: Double
    /// Nil while the break runs.
    public var end: Double?
    public var strict: Bool
    public var cover: Bool
    /// `timer`, `user`, `release`.
    public var endedBy: String?

    public init(id: Int, start: Double, plannedEnd: Double, end: Double? = nil, strict: Bool = false, cover: Bool = true,
                endedBy: String? = nil) {
        self.id = id; self.start = start; self.plannedEnd = plannedEnd; self.end = end; self.strict = strict
        self.cover = cover; self.endedBy = endedBy
    }

    enum CodingKeys: String, CodingKey {
        case id, start, end, strict, cover
        case plannedEnd = "planned_end", endedBy = "ended_by"
    }

    /// The span the break covers at `now`.
    public func span(now: Double) -> Span { Span(start, end ?? max(start, now)) }
}

/// One run: the work since the last break (or the Day's open, or a reset by Away).
public struct RunResult: Sendable, Equatable, Codable {
    public var n: Int
    public var start: Double
    /// Where the run ended (a break started, or Away began that reset it); `now` for
    /// the current run.
    public var end: Double
    /// `break`, `away`, `paid` (Away paid the break in full), or `open` for the current run.
    public var endedBy: String
    /// Present seconds with a line active.
    public var workS: Double
    /// The instant the break fell due, if it has.
    public var dueAt: Double?
    /// The due point moved to the end of the meeting that was running at it.
    public var effectiveDueAt: Double?
    /// Short Away inside the run, which pays the break down.
    public var awayS: Double
    /// The break the run has earned so far.
    public var earnedS: Double
    /// Work after the due point.
    public var overrunS: Double
    public var keptGoing: Bool

    enum CodingKeys: String, CodingKey {
        case n, start, end
        case endedBy = "ended_by", workS = "work_s", dueAt = "due_at", effectiveDueAt = "effective_due_at"
        case awayS = "away_s", earnedS = "earned_s", overrunS = "overrun_s", keptGoing = "kept_going"
    }
}

/// The break state at one moment.
public struct RunNow: Sendable, Equatable, Codable {
    public enum State: String, Sendable, Codable {
        /// No run yet: nothing active since the Day opened, the last break, or a reset.
        case none
        case running
        /// The break fell due; flexible mode offers Keep going or Take a break.
        case due
        /// The break fell due during a meeting and waits for its end.
        case deferred
        /// Keep going was picked; the run continues past its due point.
        case overrun
        case onBreak = "on_break"
    }

    public var state: State
    public var run: RunResult?
    public var breakNow: BreakRecord?
    /// Work left until the break falls due (flexible), or time left in the interval.
    public var toBreakS: Double?
    /// The overheat ramp: 0 at the due point, 1 once the overrun equals a whole run.
    public var ramp: Double

    enum CodingKeys: String, CodingKey {
        case state, run, ramp
        case breakNow = "break_now", toBreakS = "to_break_s"
    }
}

/// A meeting as break deferral sees it: its event, and when its line was active.
public struct MeetingWindow: Sendable, Equatable {
    public var event: Span
    public var active: [Span]

    public init(event: Span, active: [Span]) { self.event = event; self.active = active }
}

public enum Runs {
    public struct Input: Sendable {
        public var window: Span
        public var now: Double
        /// Active intervals (Present, some line active), sorted and disjoint.
        public var active: [Span]
        public var present: SpanSet
        public var breaks: [BreakRecord]
        /// Meetings: a break due while a meeting line is the active line waits for its
        /// event to end. An event running at the due point with another line active
        /// defers nothing.
        public var meetings: [MeetingWindow]
        public var keepGoing: [Double]
        public var policy: BreakPolicy

        public init(window: Span, now: Double, active: [Span], present: SpanSet, breaks: [BreakRecord],
                    meetings: [MeetingWindow] = [], keepGoing: [Double] = [], policy: BreakPolicy) {
            self.window = window; self.now = now; self.active = active; self.present = present; self.breaks = breaks
            self.meetings = meetings; self.keepGoing = keepGoing; self.policy = policy
        }
    }

    public static func compute(_ i: Input) -> (runs: [RunResult], now: RunNow) {
        let now = min(i.now, i.window.end)
        let w = Span(i.window.start, now)
        let rest = SpanSet(i.breaks.map { $0.span(now: now) }).clipped(to: w)
        let absent = SpanSet([w]).subtract(i.present).subtract(rest)
        // A rest boundary: a break, or Away long enough to reset the run (the run ends
        // where the absence began).
        var bounds: [(span: Span, kind: String)] = rest.spans.map { ($0, "break") }
        // Exactly the threshold resets (concept: 40 minutes Away resets the run).
        for g in absent.spans where g.length >= i.policy.awayResetS { bounds.append((g, "away")) }
        bounds.sort { $0.span.start < $1.span.start }
        bounds.append((Span(.infinity, .infinity), "open"))
        let active = SpanSet(i.active)

        var runs: [RunResult] = []
        var cursor = w.start
        for b in bounds {
            let segEnd = min(b.span.start, now)
            // A run whose break Away paid in full ends there; the next starts at once.
            while segEnd > cursor, let first = active.clipped(to: Span(cursor, segEnd)).spans.first {
                let r = run(n: runs.count + 1, start: first.start, end: segEnd,
                            endedBy: b.kind == "open" || b.span.start >= now ? "open" : b.kind, i: i,
                            active: active, absent: absent)
                runs.append(r)
                guard r.endedBy == "paid" else { break }
                cursor = r.end
            }
            cursor = max(cursor, b.span.end)
            if cursor >= now { break }
        }

        let onBreak = i.breaks.first { $0.start <= now && ($0.end ?? .infinity) > now }
        var state = RunNow(state: .none, run: nil, breakNow: onBreak, toBreakS: nil, ramp: 0)
        if onBreak != nil {
            state.state = .onBreak
            state.run = runs.last
            return (runs, state)
        }
        guard let cur = runs.last, cur.endedBy == "open" else {
            state.toBreakS = i.policy.fixedIntervalS ?? i.policy.workS
            return (runs, state)
        }
        state.run = cur
        if let fixed = i.policy.fixedIntervalS {
            state.toBreakS = max(0, cur.start + fixed - now)
        } else {
            state.toBreakS = max(0, i.policy.workS - cur.workS)
        }
        if let due = cur.dueAt {
            let eff = cur.effectiveDueAt ?? due
            if now < eff { state.state = .deferred }
            else { state.state = cur.keptGoing ? .overrun : .due }
            state.ramp = min(1, cur.overrunS / (i.policy.fixedIntervalS ?? i.policy.workS))
        } else {
            state.state = .running
        }
        return (runs, state)
    }

    /// One run from `start` to at most `end`. The break falls due when the run's work
    /// reaches the work length (or the fixed interval ends); the earned break is the
    /// ratio's share of the work less the run's Away, minute for minute. When Away has
    /// paid the break in full by the due point, or pays it off during an overrun, the
    /// run ends there (`paid`): the rest is taken and no break follows.
    static func run(n: Int, start: Double, end: Double, endedBy: String, i: Input, active: SpanSet, absent: SpanSet)
        -> RunResult {
        let p = i.policy
        let worked = active.clipped(to: Span(start, end))
        var due: Double?
        if let fixed = p.fixedIntervalS {
            if start + fixed <= end { due = start + fixed }
        } else {
            var acc = 0.0
            for s in worked.spans {
                if acc + s.length >= p.workS { due = s.start + (p.workS - acc); break }
                acc += s.length
            }
        }
        func share(_ work: Double) -> Double { p.fixedIntervalS != nil ? p.breakS : work * p.breakS / p.workS }
        func earned(at t: Double) -> Double {
            let span = Span(start, t)
            return share(active.clipped(to: span).total) - absent.clipped(to: span).total
        }
        var runEnd = end, why = endedBy
        if let d = due {
            if earned(at: d) <= 0 {
                runEnd = d; why = "paid"
            } else {
                // Away after the due point pays down what the run has earned; the debt
                // is paid at the first instant the balance reaches zero.
                for a in absent.clipped(to: Span(d, end)).spans {
                    let before = earned(at: a.start)
                    if before - a.length <= 0 { runEnd = a.start + max(0, before); why = "paid"; break }
                }
            }
        }
        let span = Span(start, runEnd)
        var eff = due
        if why != "paid", let d = due,
           let m = i.meetings.first(where: { m in m.event.start <= d && d < m.event.end
               && m.active.contains { $0.start <= d && d <= $0.end } }) {
            eff = m.event.end
        }
        let work = worked.clipped(to: span).total
        let overrun = eff.map { e in e < runEnd ? worked.clipped(to: Span(e, runEnd)).total : 0 } ?? 0
        let kept = due.map { d in i.keepGoing.contains { $0 >= d && $0 <= runEnd } } ?? false
        return RunResult(n: n, start: start, end: runEnd, endedBy: why, workS: work, dueAt: due,
                         effectiveDueAt: eff == due ? nil : eff, awayS: absent.clipped(to: span).total,
                         earnedS: max(0, earned(at: runEnd)), overrunS: overrun, keptGoing: kept)
    }

    /// The length of a break taken now: what the run has earned, and nothing when
    /// Away has paid it (no minimum).
    public static func breakLength(_ state: RunNow, policy: BreakPolicy) -> Double {
        (state.run?.earnedS ?? 0).rounded()
    }
}
