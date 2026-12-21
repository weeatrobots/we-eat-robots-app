import Foundation

/// Everything the strip app draws at one moment, built by the collector and sent over
/// the socket (`{"cmd": "strip"}`). The app keeps no state of its own: a restarted app
/// shows the break, the lock or the pending wait where the store has them.
public struct StripPayload: Sendable, Codable, Equatable {
    public struct DayInfo: Sendable, Codable, Equatable {
        public var id: String
        public var tz: String
        public var openedAt: Double
        public var releaseAt: Double
        /// Local midnight of the date the Day opened on, for minute-of-day axes.
        public var midnight: Double

        enum CodingKeys: String, CodingKey {
            case id, tz, midnight
            case openedAt = "opened_at", releaseAt = "release_at"
        }
    }

    public struct Line: Sendable, Codable, Equatable {
        /// `L3`, as the CLI names it.
        public var id: String
        public var name: String
        public var emoji: String
        /// typed, session_title, working_directory, calendar, manual, none.
        public var nameSource: String
        public var state: String
        public var openedAt: Double
        public var closedAt: Double?
        public var intervals: [Span]
        /// The intervals of active time in apps that host no session, with their app,
        /// as the run review shows them.
        public var appBlocks: [AppBlock]
        public var activeS: Double
        public var elapsedS: Double
        /// The live focus stretch's active time, on the active line.
        public var liveStretchS: Double?
        public var goal: GoalStatus?
        public var average: Averages.Average?
        public var sessions: Int
        /// The session ids on the line now, for unlinking them.
        public var sessionIds: [String]
        public var isMeeting: Bool
        public var meeting: DayLedger.MeetingResult?

        enum CodingKeys: String, CodingKey {
            case id, name, emoji, state, intervals, goal, average, sessions, meeting
            case sessionIds = "session_ids"
            case nameSource = "name_source", openedAt = "opened_at", closedAt = "closed_at", appBlocks = "app_blocks"
            case activeS = "active_s", elapsedS = "elapsed_s", liveStretchS = "live_stretch_s", isMeeting = "is_meeting"
        }
    }

    public struct AppBlock: Sendable, Codable, Equatable {
        public var start: Double
        public var end: Double
        public var bundleId: String?
        public var reassignedFrom: String?

        enum CodingKeys: String, CodingKey { case start, end; case bundleId = "bundle_id", reassignedFrom = "reassigned_from" }
    }

    public struct Totals: Sendable, Codable, Equatable {
        public var activeS: Double
        public var presentS: Double
        public var switches: Int
        public var longestStretch: DayLedger.Stretch?
        /// Active time while an app that hosts no session was in front.
        public var nonSessionAppS: Double
        public var breaksS: Double
        public var breaksTaken: Int
        /// Runs whose due break was answered with Keep going.
        public var breaksSkipped: Int
        public var awayS: Double

        enum CodingKeys: String, CodingKey {
            case switches
            case activeS = "active_s", presentS = "present_s", longestStretch = "longest_stretch"
            case nonSessionAppS = "non_session_app_s", breaksS = "breaks_s", breaksTaken = "breaks_taken"
            case breaksSkipped = "breaks_skipped", awayS = "away_s"
        }
    }

    public struct Settings: Sendable, Codable, Equatable {
        public var breaks: BreakPolicy
        /// `dev` (covers always escapable) or `full`.
        public var enforcement: String
        public var reportStart: String
        public var reportEnd: String

        enum CodingKeys: String, CodingKey {
            case breaks, enforcement
            case reportStart = "report_start", reportEnd = "report_end"
        }

        public init(breaks: BreakPolicy, enforcement: String, reportStart: String, reportEnd: String) {
            self.breaks = breaks; self.enforcement = enforcement; self.reportStart = reportStart; self.reportEnd = reportEnd
        }
    }

    public var now: Double
    public var day: DayInfo?
    public var lines: [Line]
    /// The active line's id, if any, and what made it active.
    public var active: String?
    public var activeCause: String?
    public var breaks: [BreakRecord]
    public var away: [Span]
    public var runs: [RunResult]
    public var run: RunNow?
    public var stop: StopState?
    /// Proposed at the finish prompt: `HH:MM` and mode.
    public var proposedFinish: String?
    public var proposedMode: StopMode?
    public var unlocksThisWeek: Int
    /// The run whose review is waiting (after-break mode), if any.
    public var reviewDue: Int?
    public var dayGoal: GoalStatus?
    public var totals: Totals
    public var settings: Settings
    public var coach: String?
    /// The interval model's view of the moment; nil from a collector that predates it.
    public var flow: Flow? = nil

    enum CodingKeys: String, CodingKey {
        case now, day, lines, active, breaks, away, runs, run, stop, totals, settings, coach, flow
        case activeCause = "active_cause", proposedFinish = "proposed_finish", proposedMode = "proposed_mode"
        case unlocksThisWeek = "unlocks_this_week", reviewDue = "review_due", dayGoal = "day_goal"
    }

    public static func empty(now: Double, settings: Settings) -> StripPayload {
        StripPayload(now: now, day: nil, lines: [], active: nil, activeCause: nil, breaks: [], away: [], runs: [], run: nil,
                     stop: nil, proposedFinish: nil, proposedMode: nil, unlocksThisWeek: 0, reviewDue: nil, dayGoal: nil,
                     totals: .init(activeS: 0, presentS: 0, switches: 0, longestStretch: nil, nonSessionAppS: 0, breaksS: 0,
                                   breaksTaken: 0, breaksSkipped: 0, awayS: 0),
                     settings: settings, coach: nil)
    }
}

extension DayBook {
    /// The strip at `now`: the open Day, or an empty payload when none is open.
    public func strip(now: Date = Date()) throws -> StripPayload {
        let settings = try Settings.load(paths)
        guard let d = try currentDay(), d.openedAt <= now else {
            var empty = StripPayload.empty(now: now.timeIntervalSince1970, settings: .init(
                breaks: settings.policy.breaks, enforcement: settings.enforcement,
                reportStart: settings.reportStart, reportEnd: settings.reportEnd))
            empty.flow = try emptyFlow(now: now)
            return empty
        }
        return try strip(d, now: now, settings: settings)
    }

    /// A Day's payload by its id, for a look at an earlier day (the design batch's
    /// choice 18): a released Day as it stood at its release, the open Day as it is
    /// now. It only reads: a released Day is frozen, and every command that would
    /// change one is refused where it writes.
    public func strip(day id: String, now: Date = Date()) throws -> StripPayload {
        guard let d = try day(id: id) else { throw BookError.invalid("there is no Day \(id)") }
        guard let released = d.releasedAt else { return try strip(now: now) }
        return try strip(d, now: released, settings: try Settings.load(paths))
    }

    public func strip(_ d: DayRow, now: Date, settings: Settings) throws -> StripPayload {
        let l = try ledger(d, now: now)
        let t = l.window.end
        let names = try lineNames(day: d.id, ledger: l)
        let goals = try self.goals(day: d.id)
        let meetings = Dictionary(l.meetings.map { ($0.line, $0) }, uniquingKeysWith: { a, _ in a })
        try ensureSummaries()
        let earlier = try storedSummaries(excludingDay: d.id) + summaries(d, ledger: l)
        let active = l.switches.last?.to
        let st = try state(day: d.id)
        let sessionsNow = Dictionary(grouping: st.sessionLine.keys.sorted(), by: { st.sessionLine[$0]! })
        let live = l.stretches.last.flatMap { s in s.line == active && s.endedBy == "open" ? s : nil }

        let lines: [StripPayload.Line] = l.lines.filter { $0.state != "merged" }.map { x in
            let (emoji, name) = LineGlyph.glyph(name: names[x.id]?.name ?? "untitled", source: names[x.id]?.source ?? "none")
            let mine = l.intervals.filter { $0.line == x.id }
            let goal = goals.last { $0.line == x.id }.map {
                Goals.status($0, activeS: x.activeS, lineState: x.state, stretches: l.stretches.filter { $0.line == x.id })
            }
            let opened = x.openSpans.first?.start ?? l.window.start
            return StripPayload.Line(
                id: DayExport.shortId(x.id), name: name, emoji: emoji, nameSource: names[x.id]?.source ?? "none",
                state: x.state, openedAt: opened, closedAt: x.state == "open" ? nil : x.openSpans.last?.end,
                intervals: SpanSet(mine.map { Span($0.start, $0.end) }).spans,
                appBlocks: mine.filter { $0.resolution == "unchanged_in_non_session_app" || $0.reassignedFrom != nil }
                    .map { .init(start: $0.start, end: $0.end, bundleId: $0.bundleId,
                                 reassignedFrom: $0.reassignedFrom.map(DayExport.shortId)) },
                activeS: x.activeS, elapsedS: x.elapsedS, liveStretchS: live?.line == x.id ? live?.activeS : nil,
                goal: goal,
                average: Averages.average(key: Averages.nameKey(names[x.id]?.name ?? ""), before: opened, excluding: x.id, earlier),
                sessions: x.sessions.count, sessionIds: sessionsNow[x.id] ?? [], isMeeting: meetings[x.id] != nil,
                meeting: meetings[x.id])
        }

        let (runs, runNow) = try self.runs(d, ledger: l, now: now)
        let stop = try self.stop(d, ledger: l, now: now)
        let proposed = stop.needsPrompt ? try proposedFinish(d) : nil
        let reviews = try self.reviews(day: d.id)
        let breaks = try self.breaks(day: d.id)
        // The run review. After the break (the default): the run a finished break
        // ended, once the human is back (Present after the break's end). Before the
        // break (the setting): the current run once its flexible break falls due; a
        // strict break never waits for it, so strict breaks keep the after-break review.
        var reviewDue: Int?
        let bp = d.policy.breaks
        if bp.reviewAfterBreak || bp.strict {
            if runNow.state != .onBreak, let r = runs.last(where: { $0.endedBy == "break" }), reviews[r.n] == nil,
               let b = breaks.first(where: { $0.end != nil && abs($0.start - r.end) < 1 }), let end = b.end,
               l.presence.contains(where: { $0.state == "present" && $0.end > end }) {
                reviewDue = r.n
            }
        } else if let cur = runNow.run, [.due, .overrun].contains(runNow.state), reviews[cur.n] == nil {
            reviewDue = cur.n
        }
        let dayGoal = goals.last { $0.line == nil }.map {
            Goals.status($0, activeS: l.lines.reduce(0) { $0 + $1.activeS }, lineState: nil, stretches: l.stretches)
        }
        let away = l.presence.filter { $0.state == "away" }.map { Span($0.start, $0.end) }
        let totals = StripPayload.Totals(
            activeS: l.lines.reduce(0) { $0 + $1.activeS }, presentS: l.presentS,
            switches: l.switches.filter { $0.from != nil && $0.to != nil }.count,
            longestStretch: l.stretches.max { $0.activeS < $1.activeS },
            nonSessionAppS: l.intervals.filter { $0.resolution == "unchanged_in_non_session_app" }
                .reduce(0) { $0 + $1.end - $1.start },
            breaksS: SpanSet(breaks.map { $0.span(now: t) }).total, breaksTaken: breaks.count,
            breaksSkipped: runs.filter(\.keptGoing).count,
            awayS: SpanSet(away).total)
        let cal = d.policy.calendar(d.tz)
        return StripPayload(
            now: now.timeIntervalSince1970,
            day: .init(id: d.id, tz: d.tz.identifier, openedAt: d.openedAt.timeIntervalSince1970,
                       releaseAt: d.releaseAt.timeIntervalSince1970,
                       midnight: cal.startOfDay(for: d.openedAt).timeIntervalSince1970),
            lines: lines, active: active.map(DayExport.shortId), activeCause: l.switches.last?.cause,
            breaks: breaks, away: away, runs: runs, run: runNow, stop: stop,
            proposedFinish: proposed?.clock, proposedMode: proposed?.mode,
            unlocksThisWeek: try unlocksInWeek(until: now), reviewDue: reviewDue, dayGoal: dayGoal,
            totals: totals,
            settings: .init(breaks: d.policy.breaks, enforcement: settings.enforcement,
                            reportStart: settings.reportStart, reportEnd: settings.reportEnd),
            coach: Self.coach(lines: lines, active: active.map(DayExport.shortId)),
            flow: try flow(d, ledger: l, names: names, stop: stop, now: now))
    }

    /// One short rule-based remark, only when there is something to say.
    static func coach(lines: [StripPayload.Line], active: String?) -> String? {
        guard let a = lines.first(where: { $0.id == active }), let g = a.goal else { return nil }
        if g.kind == .beat && g.leftS > 0 { return "On pace for your goal." }
        if g.kind == .reach && g.met == true { return "Goal reached." }
        return nil
    }
}
