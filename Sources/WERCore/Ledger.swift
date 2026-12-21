import Foundation

/// One change to the Day's lines, as stored in `line_action`. The writer (`DayBook`)
/// decides which line a session joins; the ledger only replays the decisions.
public struct LineAction: Sendable, Equatable {
    public enum Kind: String, Sendable, Codable {
        /// A line opens; `name` and `nameSource` say how it is named.
        case open
        /// A line closed by a merge opens again (a split moved sessions back to it).
        case reopen
        /// `session` joins `line` on a human prompt.
        case attach
        /// `session` moves to `other` (a split).
        case move
        /// The user marked `line` done.
        case done
        /// The user picked `line` by hand.
        case select
        /// `line` merges into `other`: its sessions move there and it closes.
        case merge
        /// The Day's release: every open line closes unfinished.
        case release
    }

    public var at: Double
    public var kind: Kind
    public var line: String?
    public var other: String?
    public var session: String?

    public init(at: Double, kind: Kind, line: String? = nil, other: String? = nil, session: String? = nil) {
        self.at = at; self.kind = kind; self.line = line; self.other = other; self.session = session
    }
}

/// The frontmost app and the session in front of it, recorded on every change.
public struct FocusObservation: Sendable, Equatable {
    public var at: Double
    public var bundleId: String?
    /// Nil when the frontmost app hosts no in-scope session.
    public var session: String?
    public var resolution: String

    public init(at: Double, bundleId: String?, session: String?, resolution: String) {
        self.at = at; self.bundleId = bundleId; self.session = session; self.resolution = resolution
    }
}

/// What the presence sampler recorded, read without any permission.
public struct PresenceObservations: Sendable, Equatable {
    /// Any keyboard or pointer input; points closer than 60 s are merged into one span.
    public var input: [Span] = []
    /// Keyboard input only, for the wake rule.
    public var key: [Span] = []
    /// System wakes: pointer input after one does not count until a key is pressed.
    public var wakes: [Double] = []
    public var locked: [Span] = []
    public var displaySleep: [Span] = []
    /// System sleep, from the announcement to the wake (backlog 073). Only the rule that
    /// a closed lid ends the interval reads it.
    public var sleep: [Span] = []
    /// Explicit breaks or pauses (phase 5 produces them); they count nothing.
    public var breaks: [Span] = []
    /// The hard stop's lock, from the stored stop actions: it counts nothing, like a
    /// break, whether or not its cover was on screen.
    public var dayLocked: [Span] = []
    /// A session turn in progress (from hooks).
    public var agent: [Span] = []
    /// Some app running the microphone, while the screen was unlocked and awake. It
    /// counts as presence like input; the wake rule, which is about the pointer, does
    /// not mask it.
    public var mic: [Span] = []

    public init(input: [Span] = [], key: [Span] = [], wakes: [Double] = [], locked: [Span] = [],
                displaySleep: [Span] = [], breaks: [Span] = [], agent: [Span] = [], mic: [Span] = []) {
        self.input = input; self.key = key; self.wakes = wakes; self.locked = locked
        self.displaySleep = displaySleep; self.breaks = breaks; self.agent = agent; self.mic = mic
    }
}

public struct LedgerInput: Sendable {
    /// The Day's open instant and the end of what is computed: the release, or now.
    public var window: Span
    public var policy: DayPolicy
    public var actions: [LineAction]
    public var focus: [FocusObservation]
    public var presence: PresenceObservations
    public var corrections: LedgerCorrections
    /// The Day's intervals with their task's line, for the `interval_first` attribution.
    public var intervals: [TaskInterval]
    /// The prompts a person typed, by session, for the `interval_first` attribution.
    public var prompts: [TypedPrompt]
    /// An interval's span (to the window's end while it runs) and its task's line, if it has one.
    public struct TaskInterval: Sendable, Equatable {
        public var span: Span
        public var line: String?
        /// A coordination interval from before the rules were retired (backlog 141): it
        /// takes all its time, whichever session is in front or prompted.
        public var coordination: Bool
        public init(span: Span, line: String?, coordination: Bool = false) {
            self.span = span; self.line = line; self.coordination = coordination
        }
    }

    public struct TypedPrompt: Sendable, Equatable {
        public var at: Double
        public var session: String
        public init(at: Double, session: String) { self.at = at; self.session = session }
    }

    public init(window: Span, policy: DayPolicy, actions: [LineAction], focus: [FocusObservation],
                presence: PresenceObservations, corrections: LedgerCorrections = .init(),
                intervals: [TaskInterval] = [], prompts: [TypedPrompt] = []) {
        self.window = window; self.policy = policy; self.actions = actions; self.focus = focus; self.presence = presence
        self.corrections = corrections; self.intervals = intervals; self.prompts = prompts
    }
}

/// What the user and the calendar add on top of the observations. Each is applied at
/// read time; stored observations never change.
public struct LedgerCorrections: Sendable, Equatable {
    /// A span of active time moved to another line of the Day (the run review's drag).
    public struct Reassign: Sendable, Equatable {
        public var span: Span
        public var to: String
        public init(span: Span, to: String) { self.span = span; self.to = to }
    }

    /// Work logged by hand (`wer add`): active and elapsed on its line.
    public struct Manual: Sendable, Equatable {
        public var span: Span
        public var line: String
        public init(span: Span, line: String) { self.span = span; self.line = line }
    }

    /// A meeting line and its calendar event. The event is the window the meeting is
    /// expected in; the meeting ends where its line was marked done (`Ledger.meetingSpan`).
    public struct Meeting: Sendable, Equatable {
        public var line: String
        public var event: Span
        /// The event's span is the time the meeting ran, from an imported time block
        /// (backlog 063): its line's early end does not cut it.
        public var actual: Bool
        public init(line: String, event: Span, actual: Bool = false) { self.line = line; self.event = event; self.actual = actual }
    }

    /// In the order they were made; a later one wins over an earlier one.
    public var reassign: [Reassign]
    public var manual: [Manual]
    public var meetings: [Meeting]
    /// The line of each assigned session's task in this Day. It wins over the line the
    /// session attached to, for the whole Day, so an assignment moves the session's
    /// time with it. Read under the `interval_first` attribution only.
    public var sessionLine: [String: String]

    public init(reassign: [Reassign] = [], manual: [Manual] = [], meetings: [Meeting] = [],
                sessionLine: [String: String] = [:]) {
        self.reassign = reassign; self.manual = manual; self.meetings = meetings; self.sessionLine = sessionLine
    }
}

/// Line state from replaying actions in order.
public struct LineState: Sendable {
    public enum Status: String, Sendable, Codable { case open, done, unfinished, merged }

    public private(set) var status: [String: Status] = [:]
    public private(set) var order: [String] = []
    /// The line each session is on now.
    public private(set) var sessionLine: [String: String] = [:]
    /// Line a session was merged away from, latest first, so a split can move it back.
    public private(set) var mergedFrom: [String: [String]] = [:]
    public private(set) var mergedInto: [String: String] = [:]
    /// Every session that has been on each line, in order.
    public private(set) var sessionsSeen: [String: [String]] = [:]
    public private(set) var openSpans: [String: [Span]] = [:]

    public init() {}

    public func isOpen(_ line: String?) -> Bool { line.map { status[$0] == .open } ?? false }

    public var openLines: [String] { order.filter { status[$0] == .open } }

    func lineOf(_ session: String?) -> String? { session.flatMap { sessionLine[$0] } }

    mutating func opened(_ line: String, at t: Double) {
        if status[line] == nil { order.append(line) }
        status[line] = .open
        openSpans[line, default: []].append(Span(t, .infinity))
    }

    mutating func closed(_ line: String, _ s: Status, at t: Double) {
        guard status[line] == .open else { return }
        status[line] = s
        if var spans = openSpans[line], !spans.isEmpty {
            spans[spans.count - 1].end = t
            openSpans[line] = spans
        }
    }

    mutating func put(_ session: String, on line: String) {
        sessionLine[session] = line
        if !(sessionsSeen[line] ?? []).contains(session) { sessionsSeen[line, default: []].append(session) }
    }

    /// Applies one action; actions that do not fit the state (a done on a closed line,
    /// an attach to a line that is not open) change nothing.
    public mutating func apply(_ a: LineAction) {
        switch a.kind {
        case .open:
            if let l = a.line, status[l] == nil { opened(l, at: a.at) }
        case .reopen:
            // A line closed by a merge, or marked done, opens again.
            if let l = a.line, status[l] == .merged || status[l] == .done { opened(l, at: a.at); mergedInto[l] = nil }
        case .attach, .move:
            let target = a.kind == .attach ? a.line : a.other
            if let s = a.session, let l = target, isOpen(l) {
                if a.kind == .move, let from = sessionLine[s], mergedFrom[s]?.first == l, from != l {
                    mergedFrom[s]?.removeFirst()
                }
                put(s, on: l)
            }
        case .done:
            if let l = a.line { closed(l, .done, at: a.at) }
        case .select:
            break
        case .merge:
            guard let from = a.line, let into = a.other, from != into, isOpen(from), isOpen(into) else { return }
            for (s, l) in sessionLine where l == from {
                put(s, on: into)
                mergedFrom[s, default: []].insert(from, at: 0)
            }
            closed(from, .merged, at: a.at)
            mergedInto[from] = into
        case .release:
            for l in openLines { closed(l, .unfinished, at: a.at) }
        }
    }
}

/// The Day's accounting, derived from its observations.
public struct DayLedger: Sendable, Codable {
    public struct LineResult: Sendable, Codable, Equatable {
        public var id: String
        public var state: String
        public var mergedInto: String?
        public var openSpans: [Span]
        public var sessions: [String]
        public var elapsedS: Double
        public var activeS: Double
        public var elapsedSAlt: Double
        public var activeSAlt: Double

        enum CodingKeys: String, CodingKey {
            case id, state, sessions
            case mergedInto = "merged_into", openSpans = "open_spans"
            case elapsedS = "elapsed_s", activeS = "active_s", elapsedSAlt = "elapsed_s_alt", activeSAlt = "active_s_alt"
        }
    }

    public struct Interval: Sendable, Codable, Equatable {
        public var line: String
        public var start: Double
        public var end: Double
        public var bundleId: String?
        /// How the active line was found: a `FocusResolution`, `manual_selection` (a line
        /// picked by hand from the strip or the CLI; no tab or window is activated), or
        /// `unchanged_in_non_session_app` / `unchanged_in_unattached_session`.
        public var resolution: String
        /// The line the interval was active on before a reassignment moved it.
        public var reassignedFrom: String?
        /// The session in front, when it is one of the line's, or the session a carried
        /// visit was to (`last_visit`); `interval_first` and `last_visit` only.
        public var session: String?

        enum CodingKeys: String, CodingKey {
            case line, start, end, resolution, session
            case bundleId = "bundle_id", reassignedFrom = "reassigned_from"
        }

        public init(line: String, start: Double, end: Double, bundleId: String?, resolution: String,
                    reassignedFrom: String? = nil, session: String? = nil) {
            self.line = line; self.start = start; self.end = end; self.bundleId = bundleId; self.resolution = resolution
            self.reassignedFrom = reassignedFrom; self.session = session
        }
    }

    /// A meeting's span (its event, up to an early end), how much of it was Present and
    /// how much of that on the meeting line, and the switches away from it.
    public struct MeetingResult: Sendable, Codable, Equatable {
        public var line: String
        public var start: Double
        /// The event's end, or the instant the meeting ended before it.
        public var end: Double
        public var presentS: Double
        public var activeS: Double
        /// activeS over presentS; nil with no Present time in the event.
        public var attention: Double?
        public var switches: [Excursion]

        enum CodingKeys: String, CodingKey {
            case line, start, end, attention, switches
            case presentS = "present_s", activeS = "active_s"
        }
    }

    public struct Switch: Sendable, Codable, Equatable {
        public var at: Double
        public var from: String?
        public var to: String?
        public var cause: String
    }

    public struct Stretch: Sendable, Codable, Equatable {
        public var line: String
        public var start: Double
        public var end: Double
        public var activeS: Double
        /// Why it ended: `switch`, `break`, `lock` (the hard stop), `absence`, or `open`
        /// (still running at the window's end).
        public var endedBy: String

        enum CodingKeys: String, CodingKey { case line, start, end; case activeS = "active_s", endedBy = "ended_by" }
    }

    public struct Excursion: Sendable, Codable, Equatable {
        public var from: String
        public var to: String
        public var start: Double
        public var end: Double
        public var activeS: Double

        enum CodingKeys: String, CodingKey { case from, to, start, end; case activeS = "active_s" }
    }

    public struct PresenceSegment: Sendable, Codable, Equatable {
        /// `present`, `agent`, `away`, or `break`.
        public var state: String
        /// For away: `idle`, `locked`, `display_sleep`.
        public var reason: String?
        public var start: Double
        public var end: Double
    }

    public struct Checks: Sendable, Codable, Equatable {
        public var overlappingIntervals: Int
        /// Seconds of any line's elapsed outside Present (Away, lock, sleep, break).
        public var excludedSecondsInElapsed: Double

        enum CodingKeys: String, CodingKey {
            case overlappingIntervals = "overlapping_intervals", excludedSecondsInElapsed = "excluded_s_in_elapsed"
        }
    }

    public var window: Span
    public var lines: [LineResult]
    public var intervals: [Interval]
    public var switches: [Switch]
    public var stretches: [Stretch]
    public var excursions: [Excursion]
    public var presence: [PresenceSegment]
    public var presentS: Double
    public var presentSAlt: Double
    public var meetings: [MeetingResult]
    public var checks: Checks

    enum CodingKeys: String, CodingKey {
        case window, lines, intervals, switches, stretches, excursions, presence, checks, meetings
        case presentS = "present_s", presentSAlt = "present_s_alt"
    }
}

public enum Ledger {
    static let handPick = FocusResolution.manualSelection

    /// Present time for a threshold: input and microphone spans widened by the
    /// threshold, without the pointer input that follows a wake until the first key,
    /// and without lock, display sleep and breaks.
    public static func present(_ p: PresenceObservations, threshold: Double, window: Span) -> SpanSet {
        var ignored: [Span] = []
        let keyStarts = p.key.map(\.start).sorted()
        for w in p.wakes {
            let firstKey = keyStarts.first { $0 >= w } ?? .infinity
            ignored.append(Span(w, firstKey))
        }
        // Widen first (an input span can be a single instant), then mask, so input from
        // before a wake cannot carry Present across it. The first key is itself input,
        // so Present resumes from it.
        let widened = SpanSet(p.input.map { Span($0.start, $0.end + threshold) })
        let mic = SpanSet(p.mic.map { Span($0.start, $0.end + threshold) })
        return widened.subtract(SpanSet(ignored)).union(mic).subtract(blocked(p)).clipped(to: window)
    }

    static func blocked(_ p: PresenceObservations) -> SpanSet {
        SpanSet(p.locked + p.displaySleep + p.breaks + p.dayLocked)
    }

    struct Segment { var span: Span; var line: String?; var bundleId: String?; var resolution: String; var session: String? = nil }

    public static func compute(_ input: LedgerInput) -> DayLedger {
        let w = input.window
        enum Ev { case action(LineAction), focus(FocusObservation) }
        let events: [(Double, Int, Int, Ev)] =
            input.actions.enumerated().map { ($1.at, 0, $0, Ev.action($1)) } +
            input.focus.enumerated().map { ($1.at, 1, $0, Ev.focus($1)) }
        let sorted = events.sorted { ($0.0, $0.1, $0.2) < ($1.0, $1.1, $1.2) }

        var st = LineState()
        var focus: FocusObservation?
        var active: String?
        var cause = "none"
        var focusLine: String?
        var focusSession: String?
        var segments: [Segment] = []
        var switches: [DayLedger.Switch] = []
        var cursor = w.start

        func label() -> String {
            guard let f = focus else { return "unknown_focus" }
            guard let s = f.session else {
                return f.resolution == FocusResolution.nonSessionApp ? "unchanged_in_non_session_app"
                    : "unchanged_in_unattached_session"
            }
            let fl = st.isOpen(st.lineOf(s)) ? st.lineOf(s) : nil
            if fl != nil && fl == active { return f.resolution }
            if cause == handPick { return handPick }
            if fl == nil { return "unchanged_in_unattached_session" }
            return cause
        }
        func flush(to t: Double) {
            let end = min(t, w.end)
            if end > cursor {
                segments.append(Segment(span: Span(cursor, end), line: active, bundleId: focus?.bundleId, resolution: label()))
                cursor = end
            }
        }
        func setActive(_ l: String?, _ c: String, at t: Double) {
            if l != active { switches.append(.init(at: t, from: active, to: l, cause: c)) }
            active = l
            cause = c
        }

        let meetingLines = Set(input.corrections.meetings.map(\.line))
        /// The line active when each meeting line opened, restored when it closes.
        var beforeMeeting: [String: String?] = [:]
        if input.policy.attribution.intervalTaskFirst {
            (st, segments, switches) = Ledger.intervalFirst(input, meetingLines: meetingLines)
        } else {
        for (t, _, _, ev) in sorted {
            if t > w.end { break }
            flush(to: max(t, w.start))
            var focusChanged = false
            switch ev {
            case .action(let a):
                let wasOpen = a.line.map { st.isOpen($0) } ?? false
                st.apply(a)
                if a.kind == .select, let l = a.line, st.isOpen(l) { setActive(l, handPick, at: t) }
                if a.kind == .merge, let from = a.line, active == from, let into = st.mergedInto[from] {
                    setActive(into, "merge", at: t)
                }
                // A meeting line is active from its event's start.
                if a.kind == .open, let l = a.line, meetingLines.contains(l), st.isOpen(l) {
                    beforeMeeting[l] = active
                    setActive(l, "meeting", at: t)
                }
                // At its end the line that was active before it is active again (concept:
                // Meeting line), also when another session's line was picked during it.
                if let l = a.line, meetingLines.contains(l), wasOpen, !st.isOpen(l) {
                    let back = beforeMeeting[l] ?? nil
                    setActive(back.flatMap { st.isOpen($0) ? $0 : nil }, "meeting_end", at: t)
                }
            case .focus(let f):
                focus = f
                focusChanged = true
            }
            // A change of the session in front, or of its line, makes that line active;
            // two sessions on one line are still a change of session.
            let fs = focus?.session
            let fl = st.isOpen(st.lineOf(fs)) ? st.lineOf(fs) : nil
            if fl != focusLine || (fs != focusSession && fs != nil) {
                if let fl, let f = focus { setActive(fl, f.resolution, at: t) }
            }
            // During a meeting, an app that hosts no session makes the meeting line active again.
            if focusChanged, fs == nil, let m = st.openLines.last(where: { meetingLines.contains($0) }) {
                setActive(m, "meeting", at: t)
            }
            focusLine = fl
            focusSession = fs
            if active != nil && !st.isOpen(active) { setActive(nil, "closed", at: t) }
        }
        flush(to: w.end)
        }

        let present = Ledger.present(input.presence, threshold: input.policy.presentSeconds, window: w)
        let presentAlt = Ledger.present(input.presence, threshold: input.policy.presentSecondsAlt, window: w)

        func intervals(_ presence: SpanSet) -> [DayLedger.Interval] {
            var out: [DayLedger.Interval] = []
            for seg in segments {
                guard let line = seg.line else { continue }
                for piece in presence.intersect(SpanSet([seg.span])).spans {
                    if var last = out.last, last.line == line, last.bundleId == seg.bundleId,
                       last.resolution == seg.resolution, last.session == seg.session, last.end == piece.start {
                        last.end = piece.end
                        out[out.count - 1] = last
                    } else {
                        out.append(.init(line: line, start: piece.start, end: piece.end, bundleId: seg.bundleId,
                                         resolution: seg.resolution, session: seg.session))
                    }
                }
            }
            return out
        }
        let c = input.corrections
        let known = Set(st.order)
        // Logged work can stand in for Away, never for a break or a lock.
        let rest = SpanSet(input.presence.breaks + input.presence.locked + input.presence.dayLocked)
        let ivs = corrected(intervals(present), c, lines: known, window: w, rest: rest)
        let ivsAlt = corrected(intervals(presentAlt), c, lines: known, window: w, rest: rest)
        let manual = SpanSet(ivs.filter { $0.resolution == manualAdd }.map { Span($0.start, $0.end) })

        /// The sessions on a line: those that attached to it, without the ones assigned
        /// to another line's task, with the ones assigned to this line's.
        func sessions(on id: String) -> [String] {
            let seen = st.sessionsSeen[id] ?? []
            guard input.policy.attribution.intervalTaskFirst, !c.sessionLine.isEmpty else { return seen }
            let kept = seen.filter { c.sessionLine[$0] == nil || c.sessionLine[$0] == id }
            return kept + c.sessionLine.filter { $0.value == id && !kept.contains($0.key) }.keys.sorted()
        }
        var lines: [DayLedger.LineResult] = []
        var excluded = 0.0
        for id in st.order {
            let open = SpanSet((st.openSpans[id] ?? []).map { Span($0.start, min($0.end, w.end)) }).clipped(to: w)
            // A line's elapsed also holds active time moved or logged onto it outside its
            // open spans, so active never exceeds elapsed.
            func elapsed(_ list: [DayLedger.Interval], _ pres: SpanSet) -> SpanSet {
                let mine = SpanSet(list.filter { $0.line == id }.map { Span($0.start, $0.end) })
                return open.intersect(pres).union(mine)
            }
            let e = elapsed(ivs, present)
            excluded += e.subtract(present).subtract(manual).total
            lines.append(.init(
                id: id, state: (st.status[id] ?? .open).rawValue, mergedInto: st.mergedInto[id], openSpans: open.spans,
                sessions: sessions(on: id), elapsedS: e.total,
                activeS: ivs.filter { $0.line == id }.reduce(0) { $0 + $1.end - $1.start },
                elapsedSAlt: elapsed(ivsAlt, presentAlt).total,
                activeSAlt: ivsAlt.filter { $0.line == id }.reduce(0) { $0 + $1.end - $1.start }))
        }
        var overlaps = 0
        let byStart = ivs.sorted { $0.start < $1.start }
        for (a, b) in zip(byStart, byStart.dropFirst()) where b.start < a.end { overlaps += 1 }
        excluded += SpanSet(ivs.map { Span($0.start, $0.end) }).subtract(present).subtract(manual).total
        let meetings = c.meetings.map { m -> DayLedger.MeetingResult in
            let ran = m.actual ? m.event
                : Ledger.meetingSpan(event: m.event, doneAt: st.status[m.line] == .done ? st.openSpans[m.line]?.last?.end : nil)
            let ev = Span(max(ran.start, w.start), min(ran.end, w.end))
            let pres = present.clipped(to: ev).total
            let act = SpanSet(ivs.filter { $0.line == m.line }.map { Span($0.start, $0.end) }).clipped(to: ev).total
            return .init(line: m.line, start: ran.start, end: ran.end, presentS: pres, activeS: act,
                         attention: pres > 0 ? act / pres : nil, switches: [])
        }

        let (stretches, excursions) = Ledger.stretches(ivs, switches: switches, breaks: SpanSet(input.presence.breaks),
                                                       locks: SpanSet(input.presence.dayLocked),
                                                       absence: input.policy.stretchAbsenceSeconds, windowEnd: w.end)
        // Meeting switches: each stretch on another line inside the meeting, until the
        // meeting line is active again.
        let withSwitches = meetings.map { m -> DayLedger.MeetingResult in
            var r = m
            r.switches = stretches.filter { $0.line != m.line && $0.start >= m.start && $0.start < m.end }
                .map { .init(from: m.line, to: $0.line, start: $0.start, end: $0.end, activeS: $0.activeS) }
            return r
        }
        return DayLedger(
            window: w, lines: lines, intervals: ivs, switches: switches.filter { $0.at <= w.end },
            stretches: stretches, excursions: excursions,
            presence: Ledger.timeline(input.presence, present: present, window: w),
            presentS: present.total, presentSAlt: presentAlt.total, meetings: withSwitches,
            checks: .init(overlappingIntervals: overlaps, excludedSecondsInElapsed: excluded))
    }

    /// A visit to another line shorter than this is a glance: no switch, no branch, no
    /// lane (backlog 116). It is a segment of its own in the interval, its time is off
    /// the focus, and it ends "Unbroken" (backlog 117).
    public static let glanceS: Double = 15

    /// What is left of a glance once time away is cut out of it shows from this length.
    public static let glanceFloorS: Double = 1
    /// Work outside an interval shows on the day line once it holds a minute of screen time (backlog 182).
    public static let stretchFloorS: Double = 60

    /// The focus signals that say which chat a glance looked at: the chat the app
    /// shows. A chat named from where a prompt, a key or a draft last went
    /// (`latest_prompt`, `tty_input`, `codex_draft`) is not sure for a look of a few
    /// seconds, so that glance is known by its app only.
    public static let glanceNames: Set<String> = [FocusResolution.desktopShown, FocusResolution.rexFocus]

    /// The switches with every glance taken out: a stay on a line shorter than
    /// `glanceS`, up to the next switch (or to `until` for the last), is dropped, and a
    /// switch that then changes nothing goes too. Stays with no line (`to` nil) are kept.
    public static func withoutGlances(_ switches: [DayLedger.Switch], until t: Double) -> [DayLedger.Switch] {
        let sorted = switches.sorted { $0.at < $1.at }
        var kept: [DayLedger.Switch] = []
        var current = sorted.first?.from
        for (i, s) in sorted.enumerated() {
            let next = i + 1 < sorted.count ? sorted[i + 1].at : t
            if s.to != nil, next - s.at < glanceS { continue }
            if s.to == current { continue }
            var k = s
            k.from = current
            kept.append(k)
            current = s.to
        }
        return kept
    }

    /// The span a meeting ran: its event, cut where its line was marked done before the
    /// event's end. A line still open, or closed any other way, leaves the event whole.
    public static func meetingSpan(event: Span, doneAt: Double?) -> Span {
        guard let t = doneAt, t < event.end else { return event }
        return Span(event.start, max(event.start, t))
    }

    /// Time on the task of the running interval, whatever app is in front.
    public static let intervalTask = "interval_task"
    /// Screen time outside an interval with no session's task in front.
    public static let noTask = "no_task"
    /// Time in an app that hosts no session, counted on the session last visited on
    /// purpose inside the interval (the `last_visit` attribution, backlog 127).
    public static let lastVisit = "last_visit"

    /// The `interval_first` attribution (docs/plans/2026-11-16-tasks-and-island-proposal.md,
    /// "Time attribution"). Inside an interval that has a task, time counts toward that
    /// task in any app; another task takes it only while the session in front is one of
    /// its sessions and a person typed a prompt into that session during the interval.
    /// When the desktop app's shown chat names the session in front (`desktop_shown`),
    /// the prompt must fall in the same visit to that chat, and the other task then takes
    /// the visit from the moment the chat was shown (from the interval's start at the
    /// earliest), so the time spent typing the prompt counts toward it; a visit without
    /// a prompt moves no time. Outside an interval, a task gets time only while one of
    /// its sessions is in front, and an app that hosts no session counts toward no task
    /// (a meeting line aside).
    ///
    /// Under `last_visit` (backlog 127), once a visit to another task's session counts,
    /// time in apps that host no session (`non_session_app`) stays on that session's task
    /// (`Ledger.lastVisit`) until another session, or a session host showing none, comes
    /// to the front, the person is away longer than `stretch_absence_s`, or the
    /// interval ends. That session coming back keeps the carry and its time, counted or
    /// not by itself. A bot app in front counts toward no task and leaves the carry as it was.
    static func intervalFirst(_ input: LedgerInput, meetingLines: Set<String>)
        -> (LineState, [Segment], [DayLedger.Switch]) {
        let w = input.window
        enum Ev { case action(LineAction), focus(FocusObservation), prompt(LedgerInput.TypedPrompt), bound, away }
        var events: [(Double, Int, Int, Ev)] =
            input.actions.enumerated().map { ($1.at, 0, $0, Ev.action($1)) } +
            input.focus.enumerated().map { ($1.at, 1, $0, Ev.focus($1)) } +
            input.prompts.enumerated().map { ($1.at, 2, $0, Ev.prompt($1)) }
        for (i, iv) in input.intervals.enumerated() {
            events.append((iv.span.start, 3, i, .bound))
            events.append((iv.span.end, 3, i, .bound))
        }
        let carries = input.policy.attribution == .lastVisit
        if carries {
            // Absence longer than `stretch_absence_s` (the length that ends a focus stretch)
            // ends the carry once it passes that length; a shorter gap in Present, such as
            // a video watched without input, keeps it.
            let present = Ledger.present(input.presence, threshold: input.policy.presentSeconds, window: w).spans
            for (i, s) in present.enumerated() {
                let back = i + 1 < present.count ? present[i + 1].start : w.end
                if back - s.end > input.policy.stretchAbsenceSeconds {
                    events.append((s.end + input.policy.stretchAbsenceSeconds, 4, i, .away))
                }
            }
        }
        events.sort { ($0.0, $0.1, $0.2) < ($1.0, $1.1, $1.2) }
        /// The session last visited on purpose in an interval (by index), under `last_visit`.
        var carry: (session: String, interval: Int)?

        var st = LineState()
        var focus: FocusObservation?
        var focusIndex: Int?
        var lastPrompt: [String: Double] = [:]
        var active: String?
        var cause = "none"
        var segments: [Segment] = []
        var switches: [DayLedger.Switch] = []
        var cursor = w.start
        let visits = Ledger.shownVisits(input.focus)
        // How long each focus observation stays in front: to the next observation of any app.
        var frontUntil: [Int: Double] = [:]
        let byTime = input.focus.indices.sorted { (input.focus[$0].at, $0) < (input.focus[$1].at, $1) }
        for (k, i) in byTime.enumerated() { frontUntil[i] = k + 1 < byTime.count ? input.focus[byTime[k + 1]].at : .infinity }
        var promptsOf: [String: [Double]] = [:]
        for p in input.prompts { promptsOf[p.session, default: []].append(p.at) }

        /// The open line a merged line's sessions moved to.
        func live(_ line: String) -> String {
            var l = line
            var hops = 0
            while let into = st.mergedInto[l], hops < 32 { l = into; hops += 1 }
            return l
        }
        let assigned = input.corrections.sessionLine
        /// The line a session's time counts on: its task's line when it is assigned (open,
        /// or not opened yet that Day), else the open line it attached to.
        func line(of session: String?) -> String? {
            guard let session else { return nil }
            if let l = assigned[session] { return st.status[l] == nil || st.isOpen(l) ? l : nil }
            return st.lineOf(session).flatMap { st.isOpen($0) ? $0 : nil }
        }
        func resolve(at t: Double) -> (String?, String, String?) {
            // An app the person gave to the bots: its time is nobody's task, in an
            // interval or out of one.
            if focus?.resolution == FocusResolution.botApp { return (nil, noTask, nil) }
            let session = focus?.session
            let front = line(of: session)
            if let k = input.intervals.firstIndex(where: { $0.span.start <= t && t < $0.span.end }),
               let task = input.intervals[k].line.map(live), st.isOpen(task) {
                let iv = input.intervals[k]
                if iv.coordination { return (task, intervalTask, session) }
                // The last visit holds through apps that host no session, and its own
                // session coming back stays on it; anything else ends it.
                if let c = carry, c.interval == k, let l = line(of: c.session), l != task {
                    if focus?.resolution == FocusResolution.nonSessionApp { return (l, lastVisit, c.session) }
                    if session == c.session { return (l, focus?.resolution ?? FocusResolution.desktopShown, c.session) }
                }
                carry = nil
                if let front, front != task, let s = session {
                    if let v = focusIndex.flatMap({ visits[$0] }) {
                        let from = max(v.start, iv.span.start), to = min(v.end, iv.span.end)
                        // A visit counts from its start once a prompt falls in it, or once it
                        // lasts `visitS`: reading there is working there (backlog 100).
                        let read = focusIndex.flatMap { i in frontUntil[i].map { min($0, to, w.end) - max(input.focus[i].at, from) } } ?? 0
                        if (promptsOf[s] ?? []).contains(where: { $0 >= from && $0 < to }) || read >= Ledger.visitS {
                            if carries { carry = (s, k) }
                            return (front, focus?.resolution ?? FocusResolution.desktopShown, s)
                        }
                    } else if let typed = lastPrompt[s], typed >= iv.span.start {
                        if carries { carry = (s, k) }
                        return (front, focus?.resolution ?? FocusResolution.latestPrompt, s)
                    }
                }
                return (task, intervalTask, front == task ? session : nil)
            }
            carry = nil
            if let front { return (front, focus?.resolution ?? FocusResolution.latestPrompt, session) }
            if let m = st.openLines.last(where: { meetingLines.contains($0) }) { return (m, "meeting", nil) }
            return (nil, noTask, nil)
        }
        var inFront: String?
        func flush(to t: Double) {
            let end = min(t, w.end)
            if end > cursor {
                segments.append(Segment(span: Span(cursor, end), line: active, bundleId: focus?.bundleId, resolution: cause,
                                        session: inFront))
                cursor = end
            }
        }
        for (t, _, i, ev) in events {
            if t > w.end { break }
            flush(to: max(t, w.start))
            switch ev {
            case .action(let a): st.apply(a)
            case .focus(let f): focus = f; focusIndex = i
            case .prompt(let p): lastPrompt[p.session] = max(lastPrompt[p.session] ?? p.at, p.at)
            case .bound: break
            case .away: carry = nil
            }
            let (line, why, session) = resolve(at: t)
            if line != active { switches.append(.init(at: t, from: active, to: line, cause: why)) }
            active = line
            cause = why
            inFront = session
        }
        flush(to: w.end)
        // A merged task's time counts on the task it merged into, for the whole Day.
        for i in segments.indices { if let l = segments[i].line { segments[i].line = live(l) } }
        return (st, segments, switches)
    }

    /// How long a visit to another session inside an interval lasts before it counts
    /// with no prompt in it (backlog 100).
    public static let visitS: Double = 10

    /// Visits to a chat the desktop app shows, by focus observation: from the observation
    /// where the shown chat became the session to the next observation of the same app
    /// that names another session or none. Another app coming to the front in between
    /// keeps the visit; coming back to the same chat continues it.
    static func shownVisits(_ focus: [FocusObservation]) -> [Int: Span] {
        var open: [String: (session: String, start: Double, members: [Int])] = [:]
        var out: [Int: Span] = [:]
        func close(_ bundle: String, at t: Double) {
            guard let v = open[bundle] else { return }
            for i in v.members { out[i] = Span(v.start, t) }
            open[bundle] = nil
        }
        let order = focus.indices.sorted { (focus[$0].at, $0) < (focus[$1].at, $1) }
        for i in order {
            let f = focus[i]
            guard let bundle = f.bundleId else { continue }
            if FocusResolution.namesChat.contains(f.resolution), let s = f.session {
                if open[bundle]?.session != s {
                    close(bundle, at: f.at)
                    open[bundle] = (s, f.at, [])
                }
                open[bundle]?.members.append(i)
            } else {
                close(bundle, at: f.at)
            }
        }
        for b in Array(open.keys) { close(b, at: .infinity) }
        return out
    }

    /// The resolution of active time logged by hand.
    public static let manualAdd = "manual_add"

    /// Applies the corrections to computed intervals: manual blocks fill only time no
    /// line was active in and that was no break, OS lock or hard-stop lock; reassignments then move the active pieces inside each span
    /// to their line, keeping bundle id and resolution and naming the line they came
    /// from. Corrections naming a line the Day does not have are ignored.
    static func corrected(_ ivs: [DayLedger.Interval], _ c: LedgerCorrections, lines: Set<String>, window: Span,
                          rest: SpanSet = SpanSet()) -> [DayLedger.Interval] {
        var out = ivs
        for m in c.manual where lines.contains(m.line) {
            let taken = SpanSet(out.map { Span($0.start, $0.end) }).union(rest)
            for piece in SpanSet([m.span]).clipped(to: window).subtract(taken).spans {
                out.append(.init(line: m.line, start: piece.start, end: piece.end, bundleId: nil, resolution: manualAdd))
            }
        }
        for r in c.reassign where lines.contains(r.to) {
            var next: [DayLedger.Interval] = []
            for iv in out {
                let a = max(iv.start, r.span.start), b = min(iv.end, r.span.end)
                guard b > a, iv.line != r.to else { next.append(iv); continue }
                if iv.start < a { var x = iv; x.end = a; next.append(x) }
                var moved = iv
                moved.start = a; moved.end = b
                let origin = iv.reassignedFrom ?? iv.line
                moved.reassignedFrom = origin == r.to ? nil : origin
                moved.line = r.to
                next.append(moved)
                if b < iv.end { var x = iv; x.start = b; next.append(x) }
            }
            out = next
        }
        return out.sorted { $0.start < $1.start }
    }

    /// Stretches from the active intervals: consecutive intervals on one line join
    /// unless the active line switched between them, a break lies between them, or the
    /// human was absent (not Present, agents busy or not) longer than the threshold.
    /// A stretch ends at the instant that ended it: the switch, the start of the break,
    /// or the moment absence passed the threshold; a stretch still running ends at its
    /// last active second.
    static func stretches(_ ivs: [DayLedger.Interval], switches: [DayLedger.Switch], breaks: SpanSet,
                          locks: SpanSet = SpanSet(), absence: Double, windowEnd: Double)
        -> ([DayLedger.Stretch], [DayLedger.Excursion]) {
        /// What ends a stretch whose last active second is `end`, before `next` (the
        /// next interval's start, or the window's end).
        func terminator(_ c: DayLedger.Stretch, before next: Double) -> (Double, String)? {
            var found: [(Double, String)] = []
            if let s = switches.first(where: { $0.at >= c.end && $0.at <= next && $0.at > c.start }) { found.append((s.at, "switch")) }
            if let b = breaks.intersect(SpanSet([Span(c.end, max(next, c.end + 0.001))])).spans.first {
                found.append((b.start, "break"))
            }
            // The hard stop's lock ends a stretch as a break does (concept: Focus stretch).
            if let l = locks.intersect(SpanSet([Span(c.end, max(next, c.end + 0.001))])).spans.first {
                found.append((l.start, "lock"))
            }
            if next - c.end > absence { found.append((c.end + absence, "absence")) }
            return found.min { $0.0 < $1.0 }
        }
        var out: [DayLedger.Stretch] = []
        var cur: DayLedger.Stretch?
        for iv in ivs {
            if var c = cur {
                if iv.line == c.line, terminator(c, before: iv.start) == nil {
                    c.end = iv.end
                    c.activeS += iv.end - iv.start
                    cur = c
                    continue
                }
                let (at, why) = terminator(c, before: iv.start) ?? (iv.start, "switch")
                c.end = at
                c.endedBy = why
                out.append(c)
            }
            cur = .init(line: iv.line, start: iv.start, end: iv.end, activeS: iv.end - iv.start, endedBy: "open")
        }
        if var c = cur {
            if let (at, why) = terminator(c, before: windowEnd) {
                c.end = at
                c.endedBy = why
            }
            out.append(c)
        }
        var excursions: [DayLedger.Excursion] = []
        if out.count >= 3 {
            for i in 1..<(out.count - 1) where out[i - 1].line == out[i + 1].line && out[i].line != out[i - 1].line
                && out[i - 1].endedBy == "switch" && out[i].endedBy == "switch" {
                excursions.append(.init(from: out[i - 1].line, to: out[i].line, start: out[i].start, end: out[i].end,
                                        activeS: out[i].activeS))
            }
        }
        return (out, excursions)
    }

    /// Present, agent, away (with its reason) and break segments across the window.
    static func timeline(_ p: PresenceObservations, present: SpanSet, window: Span) -> [DayLedger.PresenceSegment] {
        let breaks = SpanSet(p.breaks), locked = SpanSet(p.locked), sleep = SpanSet(p.displaySleep), agent = SpanSet(p.agent)
        let dayLocked = SpanSet(p.dayLocked)
        var cuts = Set([window.start, window.end])
        for set in [breaks, locked, sleep, agent, present, dayLocked] {
            for s in set.spans { cuts.insert(s.start); cuts.insert(s.end) }
        }
        let points = cuts.filter { $0 >= window.start && $0 <= window.end }.sorted()
        var out: [DayLedger.PresenceSegment] = []
        for (a, b) in zip(points, points.dropFirst()) where b > a {
            let mid = (a + b) / 2
            let state: String, reason: String?
            if breaks.contains(mid) { (state, reason) = ("break", nil) }
            else if dayLocked.contains(mid) { (state, reason) = ("away", "day_locked") }
            else if present.contains(mid) { (state, reason) = ("present", nil) }
            else if locked.contains(mid) { (state, reason) = ("away", "locked") }
            else if sleep.contains(mid) { (state, reason) = ("away", "display_sleep") }
            else if agent.contains(mid) { (state, reason) = ("agent", nil) }
            else { (state, reason) = ("away", "idle") }
            if var last = out.last, last.state == state, last.reason == reason, last.end == a {
                last.end = b
                out[out.count - 1] = last
            } else {
                out.append(.init(state: state, reason: reason, start: a, end: b))
            }
        }
        return out
    }
}
