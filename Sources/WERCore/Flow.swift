import Foundation

/// What the island and the Today window draw at one moment under the interval model:
/// the moment the collector names, the rest balance, the running interval, the
/// question or break in progress, and the Day so far. The contract between the engine
/// and the screens (docs/plans/2026-11-15-we-eat-robots-v1.md, "Payload contract").
/// Times are seconds since 1970; lengths are seconds.
public struct Flow: Sendable, Codable, Equatable {
    public enum Moment: String, Sendable, Codable {
        case lock, presence, grace, nudge, running, home
        /// A soft stop's finish has come: stop for today, or more time.
        case finish
        case committedBreak = "committed_break"
        case recoveryBreak = "recovery_break"
    }

    public enum HomeVariant: String, Sendable, Codable {
        case plain
        case firstOpen = "first_open"
        case afterInterval = "after_interval"
        case backFromBreak = "back_from_break"
        /// The day is stopped: "Done for today".
        case done
    }

    public enum Mode: String, Sendable, Codable { case timebox, sprint }

    public struct Rest: Sendable, Codable, Equatable {
        /// The balance now.
        public var dueS: Double
        /// The strong threshold and the step between repeated nudges.
        public var strongS: Double
        public var stepS: Double
        public var strong: Bool
        /// Screen seconds per rest second.
        public var ratio: Double
        /// When the balance reaches `strongS` if screen time continues from now; nil once strong.
        public var strongAt: Double?

        public init(dueS: Double, strongS: Double, stepS: Double, strong: Bool, ratio: Double, strongAt: Double?) {
            self.dueS = dueS; self.strongS = strongS; self.stepS = stepS; self.strong = strong
            self.ratio = ratio; self.strongAt = strongAt
        }

        enum CodingKeys: String, CodingKey {
            case strong, ratio
            case dueS = "due_s", strongS = "strong_s", stepS = "step_s", strongAt = "strong_at"
        }
    }

    public struct Segment: Sendable, Codable, Equatable {
        public enum Kind: String, Sendable, Codable { case main, branch, pending, away, glance }
        public var start: Double
        public var end: Double
        public var kind: Kind
        /// The other task's id on a branch.
        public var line: String?
        /// A glance (backlog 117): the app in front, by bundle ID; the session's name only
        /// where the app shows which chat it is (`Ledger.glanceNames`); and its id where
        /// that session is one of its own, which the glance can group with the focus.
        public var app: String?
        public var name: String?
        public var session: String?

        public init(start: Double, end: Double, kind: Kind, line: String? = nil, app: String? = nil, name: String? = nil,
                    session: String? = nil) {
            self.start = start; self.end = end; self.kind = kind; self.line = line
            self.app = app; self.name = name; self.session = session
        }
    }

    public struct Branch: Sendable, Codable, Equatable {
        public var line: String
        public var name: String
        public var emoji: String
        public var start: Double
        public var end: Double

        public init(line: String, name: String, emoji: String, start: Double, end: Double) {
            self.line = line; self.name = name; self.emoji = emoji; self.start = start; self.end = end
        }
    }

    /// Another task that took time inside an interval: one lane per task, in the order
    /// the tasks first took time. A session nobody assigned has a lane of its own.
    public struct Lane: Sendable, Codable, Equatable {
        /// The task's line (`L3`).
        public var line: String
        public var name: String
        /// `named`, or `session` for an unassigned session.
        public var kind: String
        /// The unassigned session, which the review can assign to the interval's task.
        public var session: String?
        public var totalS: Double
        public var spans: [Span]
        /// The interval's time is going to this task now.
        public var live: Bool
        /// The unassigned session's app, by bundle ID (`com.openai.codex`); nil when unknown.
        public var app: String?

        public init(line: String, name: String, kind: String, session: String? = nil, totalS: Double, spans: [Span], live: Bool = false,
                    app: String? = nil) {
            self.line = line; self.name = name; self.kind = kind; self.session = session; self.totalS = totalS
            self.spans = spans; self.live = live; self.app = app
        }

        enum CodingKeys: String, CodingKey { case line, name, kind, session, spans, live, app; case totalS = "total_s" }
    }

    public struct IntervalNow: Sendable, Codable, Equatable {
        public var id: Int
        public var mode: Mode
        /// The task's id (`L3`), name and emoji; nil for an interval without a task.
        public var line: String?
        public var name: String?
        public var emoji: String?
        public var start: Double
        public var plannedS: Double
        /// Nil while it runs.
        public var end: Double?
        /// `limit`, `task_done`, `end`, `departure`, `break`, `release`.
        public var endedBy: String?
        /// Set during a Timebox's grace: when the committed break starts.
        public var graceUntil: Double?
        /// Screen time on the interval's task, and on other tasks, so far.
        public var onTaskS: Double
        public var elsewhereS: Double
        /// In time order, covering the start to now or the end.
        public var segments: [Segment]
        public var branches: [Branch]
        /// The branches by task, for the open island's lanes.
        public var lanes: [Lane]
        /// Sessions first. How often the time moved from one session or group to
        /// another inside the interval; nil under the task unit.
        public var switches: Int? = nil
        /// The sessions of the interval's focus with the time each was in front inside
        /// the interval: a group's sessions, or the sessions touched in an old
        /// coordination interval. One entry for a single session; none for a manual
        /// session that holds no chat.
        public var members: [Member]? = nil
        /// The interval is an old coordination interval: one started on a name holding
        /// no session before those rules were retired (backlog 141). Never set for a
        /// later interval: a name made by hand is then a manual session, which runs as
        /// any session does.
        public var coordination: Bool? = nil
        /// The interval's session or group is closed now, and when.
        public var closedAt: Double? = nil
        /// The focus's app, by bundle ID, when it is one session.
        public var app: String? = nil
        /// The session the interval stands under: its only one, or of linked ones the one
        /// worked in last. Closing the interval's session closes this one. Nil for a manual session.
        public var session: String? = nil
        /// A running Timebox that was shortened: the length it had before, while
        /// `interval restore` can put that end back. Nil from a collector that predates it.
        public var shortenedFromS: Double? = nil
        /// What the ended interval earned a tag for (`Celebration`): `unbroken`,
        /// `best_week`, `closed`, `most_closed_week`. Nil from a collector that predates it.
        public var tags: [String]? = nil
        /// The week behind the week's two tags, drawn as bars in the wrap-up (backlog
        /// 122): each earlier day's longest unbroken run with this interval's run last,
        /// and each earlier day's closes with today's last. Each is sent only with its tag.
        public var weekRunsS: [Double]? = nil
        public var weekClosed: [Int]? = nil

        public init(id: Int, mode: Mode, line: String?, name: String?, emoji: String?, start: Double, plannedS: Double,
                    end: Double? = nil, endedBy: String? = nil, graceUntil: Double? = nil, onTaskS: Double,
                    elsewhereS: Double, segments: [Segment], branches: [Branch], lanes: [Lane] = [], switches: Int? = nil,
                    members: [Member]? = nil, coordination: Bool? = nil, closedAt: Double? = nil, app: String? = nil,
                    shortenedFromS: Double? = nil, tags: [String]? = nil) {
            self.id = id; self.mode = mode; self.line = line; self.name = name; self.emoji = emoji; self.start = start
            self.plannedS = plannedS; self.end = end; self.endedBy = endedBy; self.graceUntil = graceUntil
            self.onTaskS = onTaskS; self.elsewhereS = elsewhereS; self.segments = segments; self.branches = branches
            self.lanes = lanes; self.switches = switches; self.members = members; self.coordination = coordination
            self.closedAt = closedAt; self.app = app; self.shortenedFromS = shortenedFromS; self.tags = tags
        }

        enum CodingKeys: String, CodingKey {
            case id, mode, line, name, emoji, start, end, segments, branches, lanes, switches, members, coordination, app, session, tags
            case plannedS = "planned_s", endedBy = "ended_by", graceUntil = "grace_until"
            case onTaskS = "on_task_s", elsewhereS = "elsewhere_s", closedAt = "closed_at"
            case shortenedFromS = "shortened_from_s", weekRunsS = "week_runs_s", weekClosed = "week_closed"
        }
    }

    public struct PresenceQuestion: Sendable, Codable, Equatable {
        public var gapId: String
        /// The last input before the gap and the first after it.
        public var from: Double
        public var to: Double
        /// The bounds of "I left at".
        public var earliestLeft: Double
        public var latestLeft: Double

        public init(gapId: String, from: Double, to: Double, earliestLeft: Double, latestLeft: Double) {
            self.gapId = gapId; self.from = from; self.to = to; self.earliestLeft = earliestLeft; self.latestLeft = latestLeft
        }

        enum CodingKeys: String, CodingKey {
            case from, to
            case gapId = "gap_id", earliestLeft = "earliest_left", latestLeft = "latest_left"
        }
    }

    public enum BreakKind: String, Sendable, Codable { case recovery, committed }

    public struct BreakNow: Sendable, Codable, Equatable {
        public var id: Int
        public var kind: BreakKind
        public var start: Double
        /// Equal to `start` for an open-ended break with nothing due.
        public var plannedEnd: Double
        /// The committed break's cover offers the way out.
        public var wayOut: Bool
        /// Input during a recovery break: the island asks "End your break?".
        public var endAsk: Bool
        public var dueAtStartS: Double
        /// A committed break with Skydive at work: nothing covers the screen, and the
        /// person's own input breaks it; `broken` is how far that has come, 0 to 1.
        public var uncovered: Bool? = nil
        public var broken: Double? = nil

        public init(id: Int, kind: BreakKind, start: Double, plannedEnd: Double, wayOut: Bool, endAsk: Bool, dueAtStartS: Double) {
            self.id = id; self.kind = kind; self.start = start; self.plannedEnd = plannedEnd; self.wayOut = wayOut
            self.endAsk = endAsk; self.dueAtStartS = dueAtStartS
        }

        enum CodingKeys: String, CodingKey {
            case id, kind, start, uncovered, broken
            case plannedEnd = "planned_end", wayOut = "way_out", endAsk = "end_ask", dueAtStartS = "due_at_start_s"
        }
    }

    public struct BreakDone: Sendable, Codable, Equatable {
        public var id: Int
        public var kind: BreakKind
        public var start: Double
        public var end: Double
        public var dueAtStartS: Double
        /// Still due when it ended; zero means fully recharged.
        public var dueAfterS: Double
        public var extraS: Double
        /// `timer`, `user`, `way_out`, `input`, `release`.
        public var endedBy: String

        public init(id: Int, kind: BreakKind, start: Double, end: Double, dueAtStartS: Double, dueAfterS: Double,
                    extraS: Double, endedBy: String) {
            self.id = id; self.kind = kind; self.start = start; self.end = end; self.dueAtStartS = dueAtStartS
            self.dueAfterS = dueAfterS; self.extraS = extraS; self.endedBy = endedBy
        }

        enum CodingKeys: String, CodingKey {
            case id, kind, start, end
            case dueAtStartS = "due_at_start_s", dueAfterS = "due_after_s", extraS = "extra_s", endedBy = "ended_by"
        }
    }

    public struct DaySegment: Sendable, Codable, Equatable {
        /// `task` is time on a task outside an interval.
        public enum Kind: String, Sendable, Codable { case interval, rest, meeting, screen, away, task }
        public var start: Double
        public var end: Double
        public var kind: Kind
        /// On a rest: the share of the balance it repaid, 0 to 1.
        public var cleared: Double?
        /// On an interval.
        public var mode: Mode?

        public init(start: Double, end: Double, kind: Kind, cleared: Double? = nil, mode: Mode? = nil) {
            self.start = start; self.end = end; self.kind = kind; self.cleared = cleared; self.mode = mode
        }
    }

    /// A session inside a task, or an unassigned one.
    public struct Member: Sendable, Codable, Equatable {
        public var session: String
        public var title: String
        /// The time it was in front on its task today.
        public var totalS: Double
        /// Its process is alive: the session is open in Claude.
        public var open: Bool
        /// The app the session runs in, by bundle ID; nil when unknown.
        public var app: String?
        /// Sessions first. When the session joined the Day's list (the person's first
        /// prompt in it that Day, or the moment it was picked); nil while it has not.
        public var joinedAt: Double? = nil
        /// When it was closed, while it is: archived or ended in its app, or closed here.
        public var closedAt: Double? = nil

        public init(session: String, title: String, totalS: Double, open: Bool, app: String? = nil, joinedAt: Double? = nil,
                    closedAt: Double? = nil) {
            self.session = session; self.title = title; self.totalS = totalS; self.open = open; self.app = app
            self.joinedAt = joinedAt; self.closedAt = closedAt
        }

        enum CodingKeys: String, CodingKey {
            case session, title, open, app
            case totalS = "total_s", joinedAt = "joined_at", closedAt = "closed_at"
        }
    }

    public struct TaskRow: Sendable, Codable, Equatable {
        /// `L3`, as the CLI names it.
        public var id: String
        public var name: String
        public var emoji: String
        public var totalS: Double
        public var done: Bool
        /// A session on the task has a turn in progress now.
        public var busy: Bool
        public var sessions: Int
        /// When the task was worked on, and when its sessions had a turn in progress.
        public var spans: [Span]
        public var busySpans: [Span]
        /// `named`, or `session` for an unassigned session under its own title.
        public var kind: String
        /// An unassigned session's process is alive; always true for a named task.
        public var open: Bool
        /// The sessions inside the task, with the time each was in front.
        public var members: [Member]
        /// An unassigned session's app, by bundle ID; nil for a named task or when unknown.
        public var app: String?
        /// Sessions first: what the row is. `session` (a manual session included: a
        /// name made by hand that holds no chat), `group` (two or more sessions that
        /// count as one focus), `coordination` (an old coordination activity, whose
        /// every interval started before those rules were retired), or `other` (a
        /// meeting or a logged block). Nil under the task unit.
        public var unit: String? = nil
        /// When the session or group joined the Day's list; nil for a row that is no unit.
        public var joinedAt: Double? = nil
        /// When it was closed, while every one of its sessions on the list is closed.
        public var closedAt: Double? = nil
        /// When it was open on the list: from joining to closing, again from a later prompt.
        public var openSpans: [Span]? = nil

        public init(id: String, name: String, emoji: String, totalS: Double, done: Bool, busy: Bool, sessions: Int,
                    spans: [Span], busySpans: [Span], kind: String = "named", open: Bool = true, members: [Member] = [],
                    app: String? = nil, unit: String? = nil, joinedAt: Double? = nil, closedAt: Double? = nil,
                    openSpans: [Span]? = nil) {
            self.id = id; self.name = name; self.emoji = emoji; self.totalS = totalS; self.done = done; self.busy = busy
            self.sessions = sessions; self.spans = spans; self.busySpans = busySpans
            self.kind = kind; self.open = open; self.members = members; self.app = app
            self.unit = unit; self.joinedAt = joinedAt; self.closedAt = closedAt; self.openSpans = openSpans
        }

        enum CodingKeys: String, CodingKey {
            case id, name, emoji, done, busy, sessions, spans, kind, open, members, app, unit
            case totalS = "total_s", busySpans = "busy_spans", joinedAt = "joined_at", closedAt = "closed_at"
            case openSpans = "open_spans"
        }
    }

    /// Sessions first: how many sessions and groups on the Day's list are open, through
    /// the Day. A group counts once.
    public struct Stack: Sendable, Codable, Equatable {
        public struct Step: Sendable, Codable, Equatable {
            public var at: Double
            public var open: Int
            public init(at: Double, open: Int) { self.at = at; self.open = open }
        }
        /// Each change of the count, in time order.
        public var steps: [Step]
        public var open: Int
        /// The most open at once, and when that was first reached.
        public var peak: Int
        public var peakAt: Double?
        /// Sessions and groups that joined the list, and those closed now.
        public var started: Int
        public var closed: Int

        public init(steps: [Step], open: Int, peak: Int, peakAt: Double?, started: Int, closed: Int) {
            self.steps = steps; self.open = open; self.peak = peak; self.peakAt = peakAt
            self.started = started; self.closed = closed
        }

        enum CodingKeys: String, CodingKey { case steps, open, peak, started, closed; case peakAt = "peak_at" }
    }

    /// Sessions first: the interval the collapsed island offers on a session that just
    /// joined the Day's list. Start starts it now.
    public struct Offer: Sendable, Codable, Equatable {
        /// The session's line (`L3`), which `interval start` takes; nil while the
        /// session is not on the Day's list yet, when `interval start` takes the session.
        public var line: String?
        public var session: String?
        public var name: String
        /// The session's app, by bundle ID; nil when unknown.
        public var app: String?
        public var mode: Mode
        public var plannedS: Double
        public var presetsS: [Double]
        /// When the session came to the front, and when the offer folds away.
        public var at: Double
        public var until: Double
        /// For a new desktop chat, when it opened (its process start, no earlier than the
        /// last interval or break): Start begins the interval there, so the briefing
        /// falls inside it (backlog 132). Nil otherwise.
        public var from: Double? = nil

        public init(line: String?, session: String?, name: String, app: String?, mode: Mode, plannedS: Double,
                    presetsS: [Double], at: Double, until: Double) {
            self.line = line; self.session = session; self.name = name; self.app = app; self.mode = mode
            self.plannedS = plannedS; self.presetsS = presetsS; self.at = at; self.until = until
        }

        enum CodingKeys: String, CodingKey {
            case line, session, name, app, mode, at, until, from
            case plannedS = "planned_s", presetsS = "presets_s"
        }
    }

    /// The next interval as Home names it and Start starts it: the last interval's
    /// task, mode and length. The task is a line of the open Day, or, for a task last
    /// worked on an earlier Day, its name and when that was.
    public struct PrepDefaults: Sendable, Codable, Equatable {
        public var line: String?
        public var mode: Mode
        public var plannedS: Double
        public var presetsS: [Double]
        /// The task's name when it has no line in the open Day.
        public var task: String?
        /// When that task's last interval started.
        public var taskAt: Double?

        public init(line: String?, mode: Mode, plannedS: Double, presetsS: [Double], task: String? = nil, taskAt: Double? = nil) {
            self.line = line; self.mode = mode; self.plannedS = plannedS; self.presetsS = presetsS
            self.task = task; self.taskAt = taskAt
        }

        enum CodingKeys: String, CodingKey {
            case line, mode, task
            case plannedS = "planned_s", presetsS = "presets_s", taskAt = "task_at"
        }
    }

    /// A task or a chat from an earlier Day that the open Day has no line for: what
    /// Preparation's field can find. A task is still open; a chat is one the user
    /// typed a prompt in during the last two weeks and no task holds.
    public struct Earlier: Sendable, Codable, Equatable {
        /// `named`, or `session` for a chat.
        public var kind: String
        public var name: String
        /// The chat's session id.
        public var session: String?
        /// When it was last worked on or typed in.
        public var at: Double
        /// The chat's app, by bundle ID; nil when unknown.
        public var app: String? = nil
        /// Sessions first, on a name: the sessions it holds. None makes it a manual
        /// session, two or more a group.
        public var members: Int? = nil

        public init(kind: String, name: String, session: String? = nil, at: Double, app: String? = nil, members: Int? = nil) {
            self.kind = kind; self.name = name; self.session = session; self.at = at; self.app = app; self.members = members
        }
    }

    /// A calendar meeting that has not started, within the two hours ahead.
    public struct MeetingAhead: Sendable, Codable, Equatable {
        public var name: String
        public var start: Double
        public var end: Double

        public init(name: String, start: Double, end: Double) {
            self.name = name; self.start = start; self.end = end
        }
    }

    public struct Bots: Sendable, Codable, Equatable {
        /// Sessions with a turn in progress now, and the most at once today.
        public var running: Int
        public var peakToday: Int
        public var peakAt: Double?

        public init(running: Int, peakToday: Int, peakAt: Double?) {
            self.running = running; self.peakToday = peakToday; self.peakAt = peakAt
        }

        enum CodingKeys: String, CodingKey {
            case running
            case peakToday = "peak_today", peakAt = "peak_at"
        }
    }

    public struct Finish: Sendable, Codable, Equatable {
        public var at: Double?
        /// `soft`, `hard`, or `none` (no stop for this Day, set by hand; backlog 145).
        public var mode: String?
        /// `HH:MM` proposed while the Day has no finish (it opened after its usual one).
        public var proposed: String?
        public var overrunS: Double
        public var needsSetting: Bool
        /// The finish is the usual one from Settings; nothing set it by hand today.
        public var usual: Bool
        /// How often "more time" moved the finish.
        public var moved: Int
        /// When the day was stopped, while it is.
        public var stoppedAt: Double?
        /// A hard stop: when its lock comes, and whether its last minutes have begun.
        public var lockAt: Double?
        public var warning: Bool
        /// A later finish or a switch to soft that waits to apply: the finish it brings, and when.
        public var pendingFinish: Double?
        public var pendingAt: Double?
        /// The reminder to set today's finish was dismissed (backlog 138).
        public var dismissed: Bool
        /// A soft stop's last minutes before its finish (backlog 139).
        public var softWarning: Bool
        /// The kind the finish bar opens on while it differs from `mode`: `hard`, where
        /// Settings name a hard default that holds only once confirmed (backlog 149).
        public var proposedMode: String? = nil
        /// A confirmed hard stop under the rule that it only moves earlier (backlog 149).
        public var tight = false
        /// Until when the hard stop just confirmed can be withdrawn (backlog 145).
        public var undoUntil: Double? = nil
        /// The meeting the usual finish moved to the end of (backlog 130).
        public var after: String? = nil

        public init(at: Double?, mode: String?, proposed: String?, overrunS: Double, needsSetting: Bool, usual: Bool = false,
                    moved: Int = 0, stoppedAt: Double? = nil, lockAt: Double? = nil, warning: Bool = false,
                    pendingFinish: Double? = nil, pendingAt: Double? = nil, dismissed: Bool = false, softWarning: Bool = false) {
            self.at = at; self.mode = mode; self.proposed = proposed; self.overrunS = overrunS; self.needsSetting = needsSetting
            self.usual = usual; self.moved = moved; self.stoppedAt = stoppedAt; self.lockAt = lockAt; self.warning = warning
            self.pendingFinish = pendingFinish; self.pendingAt = pendingAt
            self.dismissed = dismissed; self.softWarning = softWarning
        }

        /// The Day's finish is settled (backlog 138): set by hand, soft or hard, or the
        /// reminder dismissed. Until then the flag stands in the island's top row.
        public var settled: Bool { dismissed || mode == "none" || (at != nil && !usual) }

        /// The finish's last minutes have begun, a hard stop's or a soft stop's.
        public var ahead: Bool { warning || softWarning }

        enum CodingKeys: String, CodingKey {
            case at, mode, proposed, usual, moved, warning, dismissed
            case overrunS = "overrun_s", needsSetting = "needs_setting", stoppedAt = "stopped_at", lockAt = "lock_at"
            case pendingFinish = "pending_finish", pendingAt = "pending_at", softWarning = "soft_warning"
            case proposedMode = "proposed_mode", tight, undoUntil = "undo_until", after
        }

        /// A payload from a collector that predates the newer fields reads with their defaults.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            at = try c.decodeIfPresent(Double.self, forKey: .at)
            mode = try c.decodeIfPresent(String.self, forKey: .mode)
            proposed = try c.decodeIfPresent(String.self, forKey: .proposed)
            overrunS = try c.decodeIfPresent(Double.self, forKey: .overrunS) ?? 0
            needsSetting = try c.decodeIfPresent(Bool.self, forKey: .needsSetting) ?? false
            usual = try c.decodeIfPresent(Bool.self, forKey: .usual) ?? false
            moved = try c.decodeIfPresent(Int.self, forKey: .moved) ?? 0
            stoppedAt = try c.decodeIfPresent(Double.self, forKey: .stoppedAt)
            lockAt = try c.decodeIfPresent(Double.self, forKey: .lockAt)
            warning = try c.decodeIfPresent(Bool.self, forKey: .warning) ?? false
            pendingFinish = try c.decodeIfPresent(Double.self, forKey: .pendingFinish)
            pendingAt = try c.decodeIfPresent(Double.self, forKey: .pendingAt)
            dismissed = try c.decodeIfPresent(Bool.self, forKey: .dismissed) ?? false
            softWarning = try c.decodeIfPresent(Bool.self, forKey: .softWarning) ?? false
            proposedMode = try c.decodeIfPresent(String.self, forKey: .proposedMode)
            tight = try c.decodeIfPresent(Bool.self, forKey: .tight) ?? false
            undoUntil = try c.decodeIfPresent(Double.self, forKey: .undoUntil)
            after = try c.decodeIfPresent(String.self, forKey: .after)
        }
    }

    public struct TodayTotals: Sendable, Codable, Equatable {
        public var screenS: Double
        public var awayS: Double
        public var restTakenS: Double
        public var extraRestS: Double
        public var intervalS: Double
        public var intervals: Int
        public var longestStretchS: Double
        public var switches: Int
        /// The Day's first screen instant.
        public var dayStart: Double
        /// Screen time inside intervals, and time on tasks outside them.
        public var intervalScreenS: Double
        public var outsideTaskS: Double
        /// Bot time: the turns in progress, added up over the chats (two bots through
        /// one hour are two hours). Split by who started the turn: the person, or
        /// something else (a schedule, another agent, a script). Nil from a collector
        /// that predates the split.
        public var botStartedS: Double? = nil
        public var botAloneS: Double? = nil
        /// Sessions first: the intervals' time on their own session or group, and the
        /// time that went to another inside them, added up over the Day. The day's share
        /// "on it" is the first over the sum. Nil under the task unit, and from a
        /// collector that predates it.
        public var onFocusS: Double? = nil
        public var offFocusS: Double? = nil

        public init(screenS: Double, awayS: Double, restTakenS: Double, extraRestS: Double, intervalS: Double, intervals: Int,
                    longestStretchS: Double, switches: Int, dayStart: Double, intervalScreenS: Double = 0, outsideTaskS: Double = 0,
                    botStartedS: Double? = nil, botAloneS: Double? = nil) {
            self.screenS = screenS; self.awayS = awayS; self.restTakenS = restTakenS; self.extraRestS = extraRestS
            self.intervalS = intervalS; self.intervals = intervals; self.longestStretchS = longestStretchS
            self.switches = switches; self.dayStart = dayStart
            self.intervalScreenS = intervalScreenS; self.outsideTaskS = outsideTaskS
            self.botStartedS = botStartedS; self.botAloneS = botAloneS
        }

        enum CodingKeys: String, CodingKey {
            case intervals, switches
            case screenS = "screen_s", awayS = "away_s", restTakenS = "rest_taken_s", extraRestS = "extra_rest_s"
            case intervalS = "interval_s", longestStretchS = "longest_stretch_s", dayStart = "day_start"
            case intervalScreenS = "interval_screen_s", outsideTaskS = "outside_task_s"
            case botStartedS = "bot_started_s", botAloneS = "bot_alone_s"
            case onFocusS = "on_focus_s", offFocusS = "off_focus_s"
        }
    }

    /// The calendar meeting running now: its line (`L3`), its title, and its event's
    /// start and end. It runs until Meeting done, the next interval or break, or `end`.
    public struct MeetingNow: Sendable, Codable, Equatable {
        public var line: String
        public var name: String
        public var start: Double
        public var end: Double

        /// The call is on now: a call app runs the microphone.
        public var call: Bool? = nil
        /// What the island asks: `ended` once the call stopped before the calendar's end,
        /// `over` once the calendar's end has passed. Nil while the meeting simply runs.
        public var ask: String? = nil

        public init(line: String, name: String, start: Double, end: Double) {
            self.line = line; self.name = name; self.start = start; self.end = end
        }
    }

    /// Skydive, which works with the Mac's own pointer.
    public struct AgentNow: Sendable, Codable, Equatable {
        public var name: String
        /// It moved the pointer or typed within `Agent.quietS`.
        public var working: Bool
        public init(name: String, working: Bool) { self.name = name; self.working = working }
    }

    /// The Day before, for the start of the day: its line and four totals.
    public struct Yesterday: Sendable, Codable, Equatable {
        public var dayLine: [DaySegment]
        public var intervals: Int
        public var intervalS: Double
        public var screenS: Double
        public var restS: Double
        /// The Day's first and last screen instants.
        public var dayStart: Double
        public var finishedAt: Double
        /// That Day's stack of open sessions; nil for a Day counted in tasks.
        public var stack: Stack? = nil
        /// What that Day earned a tag for (`Celebration`): `on_time`. Nil from a
        /// collector that predates it.
        public var tags: [String]? = nil
        /// That Day's figures for its tiles (backlog 121): its intervals' time on their
        /// own sessions and off them, its switches, and the rest still due at its end.
        /// Nil for a Day counted in tasks, and from a collector that predates them.
        public var onFocusS: Double? = nil
        public var offFocusS: Double? = nil
        public var switches: Int? = nil
        public var restDueS: Double? = nil
        /// Where that Day's finish stood at its end, and its kind (backlog 139); nil
        /// for a Day with no finish, and from a collector that predates them.
        public var finish: Double? = nil
        public var finishMode: String? = nil

        public init(dayLine: [DaySegment], intervals: Int, intervalS: Double, screenS: Double, restS: Double,
                    dayStart: Double, finishedAt: Double, stack: Stack? = nil) {
            self.dayLine = dayLine; self.intervals = intervals; self.intervalS = intervalS; self.screenS = screenS
            self.restS = restS; self.dayStart = dayStart; self.finishedAt = finishedAt; self.stack = stack
        }

        enum CodingKeys: String, CodingKey {
            case intervals, stack, tags, switches, finish
            case finishMode = "finish_mode"
            case dayLine = "day_line", intervalS = "interval_s", screenS = "screen_s", restS = "rest_s"
            case dayStart = "day_start", finishedAt = "finished_at"
            case onFocusS = "on_focus_s", offFocusS = "off_focus_s", restDueS = "rest_due_s"
        }
    }

    /// The last assignment while it can be taken back, for the island's confirmation
    /// line: the session's title, the task and its line, and the session's folder,
    /// which a rule can cover.
    public struct Assigned: Sendable, Codable, Equatable {
        public var session: String
        public var title: String
        public var line: String
        public var task: String
        public var folder: String?
        /// The folder rule was added with this assignment.
        public var folderRule: Bool
        /// A task was merged into `task`; `title` is the merged task's name and `session` is empty.
        public var merged: Bool

        public init(session: String, title: String, line: String, task: String, folder: String?, folderRule: Bool,
                    merged: Bool = false) {
            self.session = session; self.title = title; self.line = line; self.task = task
            self.folder = folder; self.folderRule = folderRule; self.merged = merged
        }

        enum CodingKeys: String, CodingKey { case session, title, line, task, folder, merged; case folderRule = "folder_rule" }
    }

    public var moment: Moment
    public var homeVariant: HomeVariant
    public var rest: Rest
    /// The running interval: set for running, grace, presence, and a nudge inside an interval.
    public var interval: IntervalNow?
    /// The Day's latest ended interval, for Home after an interval.
    public var lastInterval: IntervalNow?
    public var presence: PresenceQuestion?
    public var breakNow: BreakNow?
    /// The Day's latest ended break, for Home back from a break.
    public var lastBreak: BreakDone?
    public var dayLine: [DaySegment]
    public var tasks: [TaskRow]
    public var prep: PrepDefaults
    public var bots: Bots
    public var finish: Finish
    public var today: TodayTotals
    /// Open sessions nobody assigned that have no prompt today.
    public var idle: [Member]
    public var assigned: Assigned?
    public var yesterday: Yesterday?
    /// The meeting running now, if one is; nil from a collector that predates it.
    public var meeting: MeetingNow? = nil
    /// Tasks and chats from earlier Days, most recent first; nil from a collector that predates them.
    public var earlier: [Earlier]? = nil
    /// Calendar meetings ahead, soonest first.
    public var ahead: [MeetingAhead]? = nil
    /// What the Day counts in: `sessions` or `tasks`; nil from a collector that predates it.
    public var unit: String? = nil
    /// Sessions first: the stack of open sessions through the Day.
    public var stack: Stack? = nil
    /// Sessions first: the interval offered on a session that just joined the list.
    public var offer: Offer? = nil

    /// Work outside an interval (backlog 071): screen time that counts on a session or
    /// group while no interval and no break runs, once the offer has folded away.
    public struct Outside: Sendable, Codable, Equatable {
        /// The row of the session or group in front.
        public var line: String
        public var name: String
        /// Its app, by bundle ID, when it is known.
        public var app: String?
        /// When this stretch of work outside an interval began.
        public var since: Double
        /// The screen time counted in it so far.
        public var seconds: Double

        public init(line: String, name: String, app: String? = nil, since: Double, seconds: Double) {
            self.line = line; self.name = name; self.app = app; self.since = since; self.seconds = seconds
        }
    }

    /// Sessions first: the work outside an interval going on now. Nil while there is
    /// none, and from a collector that predates it.
    public var outside: Outside? = nil
    /// Skydive while it runs; nil otherwise.
    public var agent: AgentNow? = nil

    /// Prompts sent from the phone (backlog 080), as one stretch: the phone prompts in
    /// one session that lie ten minutes or less apart, from the first prompt to the end
    /// of the last reply. They add no screen time and show in Analytics only.
    public struct PhoneStretch: Sendable, Codable, Equatable {
        /// The row of the session or group it went to, when the Day lists it.
        public var line: String?
        public var start: Double
        public var end: Double
        public var prompts: Int
        /// How many of its prompts fell inside a break or after the day's finish.
        public var offHours: Int

        public init(line: String?, start: Double, end: Double, prompts: Int, offHours: Int) {
            self.line = line; self.start = start; self.end = end; self.prompts = prompts; self.offHours = offHours
        }

        enum CodingKeys: String, CodingKey {
            case line, start, end, prompts
            case offHours = "off_hours"
        }
    }

    /// A stretch of work outside an interval: screen time on sessions with no interval,
    /// break, or meeting on, with pauses under the presence gap (backlog 182). `rows`
    /// holds each session's or group's pieces inside it, in the order they first took time.
    public struct Stretch: Sendable, Codable, Equatable {
        public var start: Double
        public var end: Double
        /// The screen time on sessions inside it.
        public var seconds: Double
        public var rows: [Lane]

        public init(start: Double, end: Double, seconds: Double, rows: [Lane]) {
            self.start = start; self.end = end; self.seconds = seconds; self.rows = rows
        }
    }

    /// Sessions first: the Day's ended intervals, oldest first, each as the home screen
    /// opens it from the day line (backlog 182). Nil from a collector that predates them.
    public var intervals: [IntervalNow]? = nil
    /// Sessions first: the Day's stretches of work outside an interval, oldest first.
    public var stretches: [Stretch]? = nil

    /// The Day's stretches of prompts from the phone, in order. Nil from a collector
    /// that predates them.
    public var phone: [PhoneStretch]? = nil

    /// Calendar meetings of the rest of the Day that have not started, soonest first,
    /// for the day lines (backlog 135). Nil from a collector that predates them.
    public var later: [MeetingAhead]? = nil

    /// Calendar meetings of the Day that have started, for their names on today's line
    /// at the Day's first open (backlog 147). Nil from a collector that predates them.
    public var met: [MeetingAhead]? = nil

    public init(moment: Moment, homeVariant: HomeVariant, rest: Rest, interval: IntervalNow? = nil,
                lastInterval: IntervalNow? = nil, presence: PresenceQuestion? = nil, breakNow: BreakNow? = nil,
                lastBreak: BreakDone? = nil, dayLine: [DaySegment], tasks: [TaskRow], prep: PrepDefaults, bots: Bots,
                finish: Finish, today: TodayTotals, idle: [Member] = [], assigned: Assigned? = nil, yesterday: Yesterday? = nil,
                meeting: MeetingNow? = nil, earlier: [Earlier]? = nil, ahead: [MeetingAhead]? = nil, unit: String? = nil,
                stack: Stack? = nil, offer: Offer? = nil) {
        self.moment = moment; self.homeVariant = homeVariant; self.rest = rest; self.interval = interval
        self.lastInterval = lastInterval; self.presence = presence; self.breakNow = breakNow; self.lastBreak = lastBreak
        self.dayLine = dayLine; self.tasks = tasks; self.prep = prep; self.bots = bots; self.finish = finish; self.today = today
        self.idle = idle; self.assigned = assigned; self.yesterday = yesterday; self.meeting = meeting
        self.earlier = earlier; self.ahead = ahead; self.unit = unit; self.stack = stack; self.offer = offer
    }

    enum CodingKeys: String, CodingKey {
        case moment, rest, interval, presence, tasks, prep, bots, finish, today, idle, assigned, yesterday, meeting
        case earlier, ahead, unit, stack, offer, outside, phone, later, met, agent, intervals, stretches
        case homeVariant = "home_variant", lastInterval = "last_interval", breakNow = "break_now", lastBreak = "last_break"
        case dayLine = "day_line"
    }
}
