import Foundation
import WERCore
import WERStrip

/// Sample payloads for every screen of the island, on an invented Thursday, 19 November
/// 2026 in Bangkok. The sessions, their apps, joins and closes are made up; the stack,
/// the list and the rows are worked out from them, so every sample of the day agrees
/// with the others. `WeEatRobots --render <name> <out.png>` draws each without a
/// collector; nothing here reaches a store.
@MainActor
enum FlowSamples {
    struct Sample {
        var payload: StripPayload
        /// The island as the still shows it.
        var expanded = true
        var page: IslandUI.Page = .moment
        /// What stands beside the notch.
        var face: CompactFace? = nil
        /// The pointer near the line past its target: the line pulled back to its stub (backlog 111).
        var pulled = false
        var configure: (@MainActor (IslandUI) -> Void)?
    }

    static let names = [
        "home", "home-rest", "home-strong", "home-first", "home-search", "home-timebox", "home-coordination", "home-linked", "home-finish",
        "home-finish-hard", "home-undo", "home-ended", "home-ended-closed", "home-ended-linked", "home-back", "home-done-ask", "home-picked", "home-stretch", "home-outside", "home-done", "settings",
        "running", "running-past", "running-asleep", "running-tobox", "timebox", "timebox-drag", "timebox-undo", "coordination",
        "grace", "presence", "nudge", "recovery", "recovery-ask", "recovery-open", "uncovered", "uncovered-warn", "uncovered-recovery", "finish",
        "meeting", "meeting-over", "meeting-ended",
        "notice-rest", "notice-finish", "notice-hard", "notice-soft", "notice-meeting",
        "cover-committed", "cover-committed-agent", "cover-recovery", "cover-recovery-ask", "cover-lock", "cover-lock-waiting",
        "closed-home", "closed-outside", "closed-running", "closed-asleep", "closed-timer", "closed-rest", "closed-strong", "closed-meeting",
        "closed-meeting-over", "closed-uncovered", "closed-uncovered-warn", "closed-session", "closed-session-settled",
        "offer", "offer-open", "offer-timebox", "target-row", "target-row-strong",
        "over-before", "over-2", "over-8", "over-25", "over-far", "over-pulled", "over-lanes", "waiting",
    ]

    static let tz = "Asia/Bangkok"

    static func rest(_ dueS: Double, now: Double) -> Flow.Rest {
        let strong = 1200.0
        return .init(dueS: dueS, strongS: strong, stepS: 600, strong: dueS >= strong, ratio: 5,
                     strongAt: dueS >= strong ? nil : now + (strong - dueS) * 5)
    }

    /// A payload around a flow: the empty payload with the sample Day filled in.
    static func payload(_ flow: Flow, now: Double) -> StripPayload {
        let empty = StripPayload.empty(now: now, settings: .init(breaks: BreakPolicy(), enforcement: "dev",
                                                                  reportStart: "09:00", reportEnd: "18:00"))
        var p = empty
        // `DayInfo` has no public initializer, so the Day goes in through the payload's own coding.
        if var obj = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(empty))) as? [String: Any] {
            obj["day"] = ["id": "2026-11-19", "tz": tz, "opened_at": v(7, 15), "release_at": v(30, 0), "midnight": midnight19]
            if let data = try? JSONSerialization.data(withJSONObject: obj),
               let decoded = try? JSONDecoder().decode(StripPayload.self, from: data) {
                p = decoded
            }
        }
        p.flow = flow
        return p
    }

    static let midnight19: Double = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: tz)!
        return cal.date(from: DateComponents(year: 2026, month: 11, day: 19))!.timeIntervalSince1970
    }()

    static func v(_ h: Int, _ m: Int, _ s: Int = 0) -> Double { midnight19 + Double(h * 3600 + m * 60 + s) }

    private static let claude = "com.anthropic.claudefordesktop"
    private static let codex = "com.openai.codex"
    private static let rex = "com.superlogical.rex"
    private static let ghostty = "com.mitchellh.ghostty"

    // MARK: The day's sessions

    struct MemberSpec {
        var session: String
        var title: String
        var app: String
        var join: Double
        var close: Double? = nil
        var minutes: Double
    }

    struct UnitSpec {
        var id: String
        var name: String
        var app: String?
        var join: Double
        var close: Double? = nil
        /// Stretches in front: (start, minutes).
        var front: [(Double, Double)]
        var members: [MemberSpec] = []
        /// `session`, `group`, or `manual`: a name made by hand that holds no chat,
        /// which the list shows as a session.
        var unit = "session"
    }

    static var units19: [UnitSpec] {
        [
            UnitSpec(id: "L1", name: "Tide desk", app: claude, join: v(7, 22),
                     front: [(v(7, 22), 6), (v(7, 35), 10), (v(8, 10), 5), (v(9, 0), 8), (v(10, 5), 6), (v(11, 0), 4), (v(13, 10), 5),
                             (v(15, 5), 10), (v(16, 10), 6), (v(17, 5), 8), (v(19, 0), 4)],
                     members: [MemberSpec(session: "s-desk", title: "Tide desk", app: claude, join: v(7, 22), minutes: 46),
                               MemberSpec(session: "s-hosts", title: "Build and deploy review", app: claude, join: v(7, 58),
                                          close: v(11, 0), minutes: 14),
                               MemberSpec(session: "s-lines", title: "Tide chart line designs (044)", app: claude, join: v(15, 10),
                                          close: v(18, 30), minutes: 16),
                               MemberSpec(session: "s-icons", title: "Moon icons beside port names (081)", app: claude, join: v(16, 10),
                                          close: v(18, 28), minutes: 1)],
                     unit: "group"),
            UnitSpec(id: "L2", name: "Harbor data conference notes", app: claude, join: v(7, 40),
                     front: [(v(7, 40), 3), (v(8, 15), 2), (v(10, 20), 4)]),
            UnitSpec(id: "L3", name: "Tide station data import kickoff", app: claude, join: v(7, 28),
                     front: [(v(7, 28), 4), (v(18, 30), 10), (v(19, 35), 5)]),
            UnitSpec(id: "L4", name: "Tide app subscription model", app: claude, join: v(8, 20), front: [(v(8, 20), 4)]),
            UnitSpec(id: "L5", name: "Launch blog post exploration", app: claude, join: v(8, 28),
                     front: [(v(8, 28), 2), (v(11, 35), 25)],
                     members: [MemberSpec(session: "s-outline", title: "Outline the launch post around the high tide alerts", app: claude,
                                          join: v(8, 28), minutes: 18),
                               MemberSpec(session: "s-chart", title: "Chart tide errors before and after the fix", app: claude,
                                          join: v(11, 20), minutes: 5)],
                     unit: "group"),
            UnitSpec(id: "L6", name: "Inbox and calendar triage", app: claude, join: v(9, 55), close: v(12, 45),
                     front: [(v(10, 0), 5), (v(10, 30), 3)]),
            UnitSpec(id: "L7", name: "Acme marina widget", app: ghostty, join: v(9, 5), close: v(14, 3), front: [(v(9, 5), 1)]),
            UnitSpec(id: "L8", name: "Marina widget Acme", app: codex, join: v(9, 30), close: v(14, 5),
                     front: [(v(9, 30), 2), (v(13, 40), 2)]),
            UnitSpec(id: "L9", name: "Assess offline map caching options", app: codex, join: v(9, 32), front: [(v(9, 32), 1)]),
            UnitSpec(id: "L10", name: "Server reachability check", app: claude, join: v(9, 35), close: v(12, 50),
                     front: [(v(9, 35), 2), (v(12, 0), 1), (v(12, 48), 2)]),
            UnitSpec(id: "L11", name: "App store review digest, weekly", app: codex, join: v(13, 0), front: [(v(13, 0), 2)]),
            UnitSpec(id: "L12", name: "Issue and release status", app: codex, join: v(13, 10), front: [(v(13, 10), 1)]),
            UnitSpec(id: "L13", name: "Upload station files and repair the time zones", app: codex, join: v(13, 45), close: v(16, 24),
                     front: [(v(13, 45), 1), (v(13, 50), 1)]),
            UnitSpec(id: "L14", name: "October release retrospective", app: rex, join: v(13, 41), close: v(16, 36),
                     front: [(v(13, 42), 4), (v(13, 48), 3), (v(13, 55), 3), (v(15, 10), 3)]),
            UnitSpec(id: "L15", name: "Widget screen review and improvements", app: claude, join: v(13, 52),
                     front: [(v(13, 52), 2), (v(13, 57), 1)]),
            UnitSpec(id: "L16", name: "Release notes and blog draft", app: claude, join: v(15, 0), close: v(16, 47),
                     front: [(v(15, 0), 12)]),
            UnitSpec(id: "L17", name: "Tide model research and accuracy claims", app: rex, join: v(16, 30),
                     front: [(v(16, 30), 5), (v(18, 18), 33)]),
            UnitSpec(id: "L18", name: "Analytics clean-up", app: codex, join: v(18, 30), front: [(v(18, 30), 2)]),
            UnitSpec(id: "L19", name: "Bug report template improvements", app: claude, join: v(18, 40), front: [(v(18, 40), 2)]),
            UnitSpec(id: "L20", name: "Review onboarding copy", app: codex, join: v(19, 20), front: [(v(19, 20), 3)]),
            UnitSpec(id: "L21", name: "Prepare tomorrow's beta build", app: codex, join: v(19, 50), close: v(20, 30),
                     front: [(v(19, 50), 6)]),
            UnitSpec(id: "L22", name: "Check invoice status", app: codex, join: v(20, 35), front: []),
            UnitSpec(id: "L30", name: "Daily ritual", app: nil, join: v(7, 30), front: [(v(7, 30), 25)], unit: "manual"),
            UnitSpec(id: "L31", name: "Planning and clean-up", app: nil, join: v(19, 30), front: [(v(19, 30), 25)], unit: "manual"),
        ]
    }

    /// Today's rows at `now`: what had joined, closed as it stood, the time cut to now.
    static func rows19(now: Double) -> [Flow.TaskRow] {
        units19.filter { $0.join <= now }.map { u in
            let spans = u.front.filter { $0.0 < now }.map { Span($0.0, min(now, $0.0 + $0.1 * 60)) }
            let total = spans.reduce(0) { $0 + $1.end - $1.start }
            let closed = u.close.flatMap { $0 <= now ? $0 : nil }
            let members: [Flow.Member] = u.members.isEmpty
                ? (u.unit == "session" ? [.init(session: "s-\(u.id)", title: u.name, totalS: total, open: true, app: u.app,
                                                 joinedAt: u.join, closedAt: closed)] : [])
                : u.members.filter { $0.join <= now }.map { m in
                    .init(session: m.session, title: m.title, totalS: m.minutes * 60 * min(1, total / max(1, total)), open: true,
                          app: m.app, joinedAt: m.join, closedAt: m.close.flatMap { $0 <= now ? $0 : nil })
                }
            let isUnit = u.unit == "session" || u.unit == "group" || u.unit == "manual"
            return Flow.TaskRow(id: u.id, name: u.name, emoji: "", totalS: total, done: false, busy: false, sessions: members.count,
                                spans: spans, busySpans: [], kind: u.unit == "session" ? "session" : "named", open: closed == nil,
                                members: members, app: u.unit == "session" ? u.app : nil, unit: u.unit == "manual" ? "session" : u.unit,
                                joinedAt: isUnit ? u.join : nil, closedAt: isUnit ? closed : nil,
                                openSpans: isUnit ? [Span(u.join, closed ?? now)] : nil)
        }
    }

    /// The stack the rows make: a step up at each join, down at each close.
    static func stack(_ rows: [Flow.TaskRow], now: Double) -> Flow.Stack {
        let units = rows.filter(SessionList.isUnit)
        var events: [(Double, Int)] = units.compactMap { r in r.joinedAt.map { ($0, 1) } }
            + units.compactMap { r in r.closedAt.map { ($0, -1) } }
        events.sort { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }
        var n = 0, peak = 0, peakAt: Double?
        var steps: [Flow.Stack.Step] = []
        for (t, d) in events where t <= now {
            n += d
            if let last = steps.last, last.at == t { steps[steps.count - 1].open = n } else { steps.append(.init(at: t, open: n)) }
            if n > peak { peak = n; peakAt = t }
        }
        return .init(steps: steps, open: n, peak: peak, peakAt: peakAt, started: units.count,
                     closed: units.filter { $0.closedAt != nil }.count)
    }

    // MARK: The day line

    static let intervals19: [(Double, Double, Flow.Mode)] = [
        (v(7, 30), v(7, 55), .sprint), (v(8, 5), v(8, 30), .timebox), (v(8, 40), v(9, 20), .sprint), (v(9, 30), v(9, 55), .timebox),
        (v(10, 0), v(10, 35), .sprint), (v(10, 45), v(11, 20), .sprint), (v(11, 35), v(12, 5), .timebox), (v(12, 10), v(12, 24), .sprint),
        (v(13, 0), v(13, 25), .sprint), (v(13, 41), v(14, 6), .sprint), (v(14, 20), v(14, 45), .timebox), (v(15, 0), v(15, 40), .sprint),
        (v(15, 50), v(16, 15), .sprint), (v(16, 25), v(16, 45), .sprint), (v(17, 0), v(17, 40), .sprint), (v(18, 18), v(18, 58), .sprint),
        (v(19, 30), v(19, 55), .timebox), (v(20, 5), v(20, 30), .sprint),
    ]

    static let rests19: [(Double, Double)] = [
        (v(7, 55), v(8, 3)), (v(9, 20), v(9, 28)), (v(10, 35), v(10, 43)), (v(11, 20), v(11, 33)), (v(12, 24), v(12, 29)),
        (v(14, 6), v(14, 18)), (v(15, 40), v(15, 48)), (v(16, 45), v(16, 48)), (v(17, 40), v(17, 52)), (v(18, 58), v(19, 10)),
        (v(19, 55), v(20, 3)),
    ]

    /// The day line to `now`: intervals and rests, screen time between them, from 7:15.
    static func dayLine19(now: Double, shift: Double = 0) -> [Flow.DaySegment] {
        var marks: [Flow.DaySegment] = intervals19.map { .init(start: $0.0, end: $0.1, kind: .interval, mode: $0.2) }
            + rests19.map { .init(start: $0.0, end: $0.1, kind: .rest, cleared: 1) }
        marks.sort { $0.start < $1.start }
        var out: [Flow.DaySegment] = []
        var at = v(7, 15)
        for m in marks where m.start < now {
            if m.start > at { out.append(.init(start: at, end: m.start, kind: .screen)) }
            var cut = m
            cut.end = min(m.end, now)
            out.append(cut)
            at = cut.end
        }
        if now > at { out.append(.init(start: at, end: now, kind: .screen)) }
        return out.map { var s = $0; s.start += shift; s.end += shift; return s }
    }

    /// A flow at `now` on 19 November, counted in sessions.
    static func flow19(_ moment: Flow.Moment, now: Double, dueS: Double, variant: Flow.HomeVariant = .plain,
                       prepLine: String? = "L5") -> Flow {
        let rows = rows19(now: now)
        let line = dayLine19(now: now)
        let screen = line.filter { $0.kind != .rest && $0.kind != .away }.reduce(0) { $0 + $1.end - $1.start }
        let inIntervals = line.filter { $0.kind == .interval }.reduce(0) { $0 + $1.end - $1.start }
        let count = line.filter { $0.kind == .interval }.count
        var f = Flow(moment: moment, homeVariant: variant, rest: rest(dueS, now: now), dayLine: line, tasks: rows,
                     prep: .init(line: prepLine, mode: .sprint, plannedS: 600, presetsS: [600, 900, 1500, 2700, 3000, 3600, 5400]),
                     bots: .init(running: 0, peakToday: 3, peakAt: v(13, 50)),
                     finish: .init(at: v(20, 0), mode: "soft", proposed: nil, overrunS: max(0, now - v(20, 0)), needsSetting: false),
                     today: .init(screenS: screen, awayS: 40 * 60, restTakenS: 70 * 60, extraRestS: 0, intervalS: inIntervals,
                                  intervals: count, longestStretchS: 52 * 60, switches: 30, dayStart: v(7, 15),
                                  intervalScreenS: inIntervals * 0.92, botStartedS: 3 * 3600, botAloneS: 2 * 3600),
                     unit: "sessions", stack: stack(rows, now: now))
        f.earlier = [
            .init(kind: "named", name: "Daily ritual", at: v(7, 30) - 86_400, members: 0),
            .init(kind: "named", name: "Planning and clean-up", at: v(19, 30) - 86_400, members: 0),
            .init(kind: "named", name: "Launch post draft", at: v(10, 5) - 86_400, members: 2),
            .init(kind: "session", name: "Quarterly tide model design review", session: "s-model-review", at: v(16, 40) - 2 * 86_400, app: claude),
            .init(kind: "session", name: "Launch outline, first pass", session: "s-launch-outline", at: v(11, 5) - 3 * 86_400, app: claude),
        ]
        // Every block of the day opens (backlog 182): its ended intervals, each with two
        // visits elsewhere, and its stretches of work outside an interval.
        let names: [(String, String, String?)] = [("L1", "Tide desk", claude), ("L2", "Harbor data conference notes", claude),
                                                  ("L3", "Tide station data import kickoff", claude)]
        f.intervals = line.filter { $0.kind == .interval && $0.end < now - 1 }.enumerated().map { n, s in
            let own = names[n % names.count], other = names[(n + 1) % names.count], length = s.end - s.start
            return interval19(id: 100 + n, mode: s.mode ?? .sprint, line: own.0, name: own.1, app: own.2, start: s.start, plannedS: length,
                              elapsed: length, ended: true,
                              lanes: [SessionLane(line: other.0, name: other.1, session: "s-" + other.0, app: other.2,
                                                  spans: [(length * 0.3, length * 0.3 + 70), (length * 0.7, length * 0.7 + 40)])])
        }
        f.stretches = line.filter { ($0.kind == .screen || $0.kind == .task) && $0.end - $0.start >= 240 }.map { s in
            let length = s.end - s.start
            return Flow.Stretch(start: s.start, end: s.end, seconds: length * 0.85, rows: [
                Flow.Lane(line: "L1", name: "Tide desk", kind: "session", session: "s-desk", totalS: length * 0.6,
                          spans: [Span(s.start, s.start + length * 0.4), Span(s.start + length * 0.55, s.start + length * 0.75)], app: claude),
                Flow.Lane(line: "L18", name: "Analytics clean-up", kind: "session", session: "s-L18", totalS: length * 0.25,
                          spans: [Span(s.start + length * 0.75, s.end)], app: codex),
            ])
        }
        return f
    }

    // MARK: Intervals

    struct SessionLane {
        var line: String
        var name: String
        var session: String?
        var app: String?
        /// Seconds from the interval's start.
        var spans: [(Double, Double)]
        var live = false
    }

    /// An interval on a session or group, `elapsed` seconds on, with the other
    /// sessions' stretches; the switches count each move from one to another.
    static func interval19(id: Int, mode: Flow.Mode, line: String?, name: String?, app: String?, start: Double, plannedS: Double,
                           elapsed: Double, ended: Bool = false, endedBy: String? = nil, lanes: [SessionLane] = [],
                           members: [Flow.Member]? = nil, coordination: Bool? = nil, closedAt: Double? = nil) -> Flow.IntervalNow {
        let cuts = lanes.flatMap { l in l.spans.map { (a: $0.0, b: $0.1, line: l.line) } }.sorted { $0.a < $1.a }
        var segments: [Flow.Segment] = []
        var at = 0.0
        var switches = 0
        for c in cuts {
            if c.a > at { segments.append(.init(start: start + at, end: start + c.a, kind: .main)) }
            switches += c.a > at ? 2 : 1
            segments.append(.init(start: start + c.a, end: start + c.b, kind: .branch, line: c.line))
            at = c.b
        }
        if elapsed > at { segments.append(.init(start: start + at, end: start + elapsed, kind: .main)) } else if !cuts.isEmpty { switches -= 1 }
        let elsewhere = cuts.reduce(0) { $0 + $1.b - $1.a }
        let flowLanes = lanes.map { l in
            Flow.Lane(line: l.line, name: l.name, kind: "session", session: l.session, totalS: l.spans.reduce(0) { $0 + $1.1 - $1.0 },
                      spans: l.spans.map { Span(start + $0.0, start + $0.1) }, live: l.live, app: l.app)
        }
        return .init(id: id, mode: mode, line: line, name: name, emoji: "", start: start, plannedS: plannedS,
                     end: ended ? start + elapsed : nil, endedBy: ended ? (endedBy ?? "end") : nil, onTaskS: elapsed - elsewhere,
                     elsewhereS: elsewhere, segments: segments, branches: [], lanes: flowLanes,
                     switches: coordination == true ? nil : switches, members: members, coordination: coordination,
                     closedAt: closedAt, app: app)
    }

    /// An interval of 25 minutes on the launch draft with the island closed, `overS`
    /// seconds past its target (before it, where negative).
    private static func overSample(overS: Double, plannedS: Double = 1500, dueS: Double = 6 * 60) -> Sample {
        let start = v(13, 0), now = start + plannedS + overS
        var f = flow19(.running, now: now, dueS: dueS)
        f.interval = interval19(id: 33, mode: .sprint, line: "L2", name: "Launch draft and outline", app: claude, start: start,
                                plannedS: plannedS, elapsed: now - start)
        f.prep.line = "L2"
        return Sample(payload: payload(f, now: now), expanded: false, face: .ring)
    }

    private static func runningSample() -> Sample {
        // A Sprint of 15 minutes on the October release retrospective, 17 minutes in.
        let start = v(13, 41), now = v(13, 58)
        var f = flow19(.running, now: now, dueS: 8 * 60)
        f.interval = interval19(id: 31, mode: .sprint, line: "L14", name: "October release retrospective", app: rex, start: start,
                                plannedS: 900, elapsed: now - start, lanes: [
                                    SessionLane(line: "L1", name: "Tide desk", session: "s-desk", app: claude,
                                                spans: [(5, 20), (230, 330), (520, 525), (840, 880)]),
                                    SessionLane(line: "L15", name: "Widget screen review and improvements", session: "s-L15", app: claude,
                                                spans: [(520, 560), (640, 645), (750, 820), (870, 880), (960, 965)]),
                                    SessionLane(line: "L13", name: "Upload station files and repair the time zones", session: "s-L13",
                                                app: codex, spans: [(0, 5), (75, 110), (900, 935)]),
                                ])
        f.prep.line = "L14"
        return Sample(payload: payload(f, now: now))
    }

    /// A Sprint of 15 minutes, 11:46 in, after Timebox was pressed: the end's handle at its target.
    private static func sprintToTimeboxSample() -> Sample {
        let start = v(13, 41), now = v(13, 52, 46)
        var f = flow19(.running, now: now, dueS: 8 * 60)
        f.interval = interval19(id: 31, mode: .sprint, line: "L14", name: "October release retrospective", app: rex, start: start,
                                plannedS: 900, elapsed: now - start, lanes: [
                                    SessionLane(line: "L1", name: "Tide desk", session: "s-desk", app: claude,
                                                spans: [(5, 20), (230, 330), (520, 525)]),
                                    SessionLane(line: "L15", name: "Widget screen review and improvements", session: "s-L15", app: claude,
                                                spans: [(540, 580), (640, 650)]),
                                ])
        f.prep.line = "L14"
        return Sample(payload: payload(f, now: now), configure: { ui in ui.endDraftFor = 31; ui.endDraft = 900 })
    }

    /// A Timebox of 25 minutes on the launch draft, 5:23 in: the handle at its end, or
    /// dragged to 15 minutes with Set and Cancel in the row.
    private static func timeboxSample(shorten: Bool, shortened: Bool = false) -> Sample {
        let start = v(13, 0), now = v(13, 5, 23)
        var f = flow19(.running, now: now, dueS: 4 * 60)
        f.interval = interval19(id: 29, mode: .timebox, line: "L2", name: "Launch draft and outline", app: claude, start: start,
                                plannedS: shortened ? 900 : 1500, elapsed: now - start, lanes: [])
        // After the release: the Timebox is 15 minutes, and its 25 can be put back.
        if shortened { f.interval?.shortenedFromS = 1500 }
        f.prep.line = "L2"
        return Sample(payload: payload(f, now: now), configure: { ui in if shorten { ui.endDraftFor = 29; ui.endDraft = 900 } })
    }

    /// Home after the interval of 18:18 on the tide model research, ended at 18:58: just
    /// finished, or met on coming back from the break that followed it.
    private static func reviewSample(done: Bool, back: Bool = false, configure: (@MainActor (IslandUI) -> Void)? = nil) -> Sample {
        let start = v(18, 18), end = v(18, 58), now = back ? end + 8 * 60 + 20 : end + 20
        var f = flow19(.home, now: now, dueS: back ? 0 : 8 * 60, variant: back ? .backFromBreak : .afterInterval, prepLine: "L17")
        if back {
            f.lastBreak = .init(id: 9, kind: .recovery, start: end + 10, end: end + 8 * 60 + 10, dueAtStartS: 8 * 60, dueAfterS: 0,
                                extraS: 0, endedBy: "timer")
        }
        if done, let i = f.tasks.firstIndex(where: { $0.id == "L17" }) {
            f.tasks[i].closedAt = end
            f.tasks[i].openSpans = [Span(f.tasks[i].joinedAt ?? start, end)]
            f.stack = stack(f.tasks, now: now)
            f.prep.line = nil
        }
        f.lastInterval = interval19(id: 41, mode: .sprint, line: "L17", name: "Tide model research and accuracy claims", app: rex,
                                    start: start, plannedS: 1500, elapsed: end - start, ended: true, endedBy: done ? "task_done" : "end",
                                    lanes: [
                                        SessionLane(line: "L3", name: "Tide station data import kickoff", session: "s-L3", app: claude,
                                                    spans: [(1200, 1230), (1760, 1790), (1840, 1865), (1900, 1903), (2030, 2130)]),
                                        SessionLane(line: "L1", name: "Tide desk", session: "s-desk", app: claude,
                                                    spans: [(990, 1005), (1020, 1023), (1050, 1077)]),
                                        SessionLane(line: "L18", name: "Analytics clean-up", session: "s-L18", app: codex,
                                                    spans: [(1030, 1033), (1060, 1102)]),
                                        SessionLane(line: "L19", name: "Bug report template improvements", session: "s-L19",
                                                    app: claude, spans: [(1095, 1135)]),
                                        SessionLane(line: "L11", name: "App store review digest, weekly", session: "s-L11", app: codex,
                                                    spans: [(1240, 1270)]),
                                        SessionLane(line: "L12", name: "Issue and release status", session: "s-L12", app: codex,
                                                    spans: [(1500, 1524)]),
                                    ],
                                    closedAt: done ? end : nil)
        f.lastInterval?.tags = done ? [Celebration.closed] : []
        f.intervals = (f.intervals ?? []).filter { $0.start < start - 1 } + [f.lastInterval].compactMap { $0 }
        f.stretches = f.stretches?.filter { $0.end <= start }
        return Sample(payload: payload(f, now: now), configure: configure)
    }

    /// A session closed a moment ago (backlog 125): the closed island's row, as it opens
    /// or as it stands before it closes, over a running Timebox or at Home.
    private static func closeRowSample(settled: Bool, running: Bool = true) -> Sample {
        var sample = running ? timeboxSample(shorten: false) : Sample(payload: payload(flow19(.home, now: v(13, 5), dueS: 0), now: v(13, 5)))
        sample.expanded = false
        sample.face = .ring
        sample.configure = { ui in
            ui.closeMoment = CloseMoment(line: "L15", name: "Widget screen review and improvements", app: claude, openBefore: 11,
                                         open: 10, settled: settled)
        }
        return sample
    }

    private static func offerSample(open: Bool, mode: Flow.Mode = .sprint, dueS: Double = 0) -> Sample {
        let now = v(9, 55, 20)
        var f = flow19(.home, now: now, dueS: dueS)
        f.offer = .init(line: "L6", session: "s-L6", name: "Inbox and calendar triage", app: claude, mode: .sprint, plannedS: 1500,
                        presetsS: [600, 900, 1500, 2700, 3600, 5400], at: v(9, 55), until: v(9, 55) + 35)
        let o = f.offer!
        return Sample(payload: payload(f, now: now), expanded: false, configure: { ui in
            if open { ui.offerChoice = OfferPlan.Choice(at: o.at, mode: mode, minutes: 25, open: true) }
        })
    }

    /// The payload with the hard stop's state as the collector sends it: the lock up since `since`.
    private static func locked(_ p: StripPayload, since: Double, unlockAsked: Double?) -> StripPayload {
        guard var obj = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(p))) as? [String: Any] else { return p }
        var pending: [[String: Any]] = []
        if let asked = unlockAsked { pending = [["kind": "unlock", "requested_at": asked, "applies_at": asked + 900]] }
        obj["stop"] = ["needs_prompt": false, "mode": "hard", "planned_finish": since, "finish": since, "warn_at": since - 600,
                       "lock_at": since, "warning": false, "locked": true, "locked_spans": [["start": since, "end": p.now]],
                       "pending": pending, "unlocks": [], "overrun_s": 0, "present_while_locked_s": 0]
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              let out = try? JSONDecoder().decode(StripPayload.self, from: data) else { return p }
        return out
    }

    /// Home at 16:49, with no interval running.
    private static func homeSample(dueS: Double = 4 * 60, _ configure: (@MainActor (IslandUI) -> Void)? = nil) -> Sample {
        let now = v(16, 49)
        var f = flow19(.home, now: now, dueS: dueS, prepLine: "L17")
        f.prep.plannedS = 1500
        f.later = [.init(name: "Customer call", start: v(17, 30), end: v(18, 15))]
        return Sample(payload: payload(f, now: now), configure: configure)
    }

    /// The team sync of 14:00 on the calendar until 14:30.
    private static func meetingSample(at now: Double, ask: String? = nil) -> Sample {
        var f = flow19(.home, now: now, dueS: 6 * 60, prepLine: "L1")
        var m = Flow.MeetingNow(line: "L40", name: "Team sync", start: v(14, 0), end: v(14, 30))
        m.ask = ask
        m.call = ask == nil
        f.meeting = m
        return Sample(payload: payload(f, now: now))
    }

    /// A break of 8 minutes from 14:06, `s` seconds in.
    private static func breakSample(_ kind: Flow.BreakKind, s: Double, uncovered: Bool? = nil, broken: Double? = nil,
                                    ask: Bool = false, open: Bool = false, agent: Bool = false) -> Sample {
        let start = v(14, 6), now = start + s
        var f = flow19(kind == .committed ? .committedBreak : .recoveryBreak, now: now, dueS: open ? 0 : max(0, 480 - s))
        f.breakNow = .init(id: 4, kind: kind, start: start, plannedEnd: open ? start : start + 480, wayOut: kind == .committed, endAsk: ask,
                           dueAtStartS: open ? 0 : 480)
        f.breakNow?.uncovered = uncovered
        f.breakNow?.broken = broken
        if agent { f.agent = .init(name: "Skydive", working: true) }
        return Sample(payload: payload(f, now: now))
    }

    private static func closed(_ s: Sample?, face: CompactFace = .ring) -> Sample? {
        guard var s else { return nil }
        s.expanded = false
        s.face = face
        return s
    }

    /// The running interval with its moment and flow changed.
    private static func changed(_ s: Sample, _ change: (inout Flow, Double) -> Void) -> Sample {
        var s = s
        guard var f = s.payload.flow else { return s }
        change(&f, s.payload.now)
        s.payload.flow = f
        return s
    }

    static func sample(_ name: String) -> Sample? {
        switch name {
        case "home": return homeSample()
        case "home-rest": return homeSample(dueS: 14 * 60)
        case "home-strong": return homeSample(dueS: 24 * 60)
        case "home-search": return homeSample { $0.prepNewTask = "launch" }
        case "home-timebox": return homeSample { $0.prepKind = .timebox }
        case "home-coordination": return homeSample { $0.prepKind = .coordination }
        case "home-linked": return homeSample { $0.prepLine = "L1"; $0.prepHover = "L2" }
        case "home-finish": return homeSample { $0.finishDraft = 20 * 60; $0.finishKind = "soft" }
        case "home-finish-hard":
            return changed(homeSample { $0.finishDraft = 19 * 60 }) { f, _ in
                f.finish = .init(at: v(19, 30), mode: "hard", proposed: nil, overrunS: 0, needsSetting: false, lockAt: v(19, 30))
                f.finish.tight = true
            }
        case "home-undo":
            return changed(homeSample()) { f, now in
                f.finish = .init(at: v(19, 30), mode: "hard", proposed: nil, overrunS: 0, needsSetting: false, lockAt: v(19, 30))
                f.finish.tight = true
                f.finish.undoUntil = now + 6
            }
        case "home-first":
            let now = v(6, 40) + 86_400
            var f = flow19(.home, now: now, dueS: 0, variant: .firstOpen, prepLine: nil)
            f.dayLine = [.init(start: now - 60, end: now, kind: .screen)]
            f.today = .init(screenS: 60, awayS: 0, restTakenS: 0, extraRestS: 0, intervalS: 0, intervals: 0, longestStretchS: 60,
                            switches: 0, dayStart: now - 60)
            f.finish = .init(at: v(20, 0) + 86_400, mode: "soft", proposed: nil, overrunS: 0, needsSetting: false, usual: true)
            f.later = [.init(name: "Team sync", start: v(10, 0) + 86_400, end: v(10, 30) + 86_400)]
            return Sample(payload: payload(f, now: now))
        case "home-ended": return reviewSample(done: false)
        case "home-ended-closed": return reviewSample(done: true)
        case "home-ended-linked":
            // Ended with the check on one of two linked sessions; one touched session was closed since.
            return changed(reviewSample(done: false)) { f, _ in
                guard var i = f.lastInterval, let end = i.end else { return }
                i.session = "s-station-import"
                i.members = [.init(session: "s-station-import", title: i.name ?? "", totalS: 1500, open: true, app: rex, joinedAt: i.start, closedAt: end),
                             .init(session: "s-terms", title: "Tide model source list", totalS: 412, open: true, app: claude, joinedAt: i.start)]
                f.lastInterval = i
                if let k = f.tasks.firstIndex(where: { $0.id == "L3" }) { f.tasks[k].closedAt = end + 10 }
            }
        case "home-back": return reviewSample(done: false, back: true)
        case "home-done-ask":
            return homeSample { $0.prepHover = "L15"; $0.doneAsk = .init(line: "L15", session: nil, name: "Widget screen review and improvements") }
        case "home-picked": return homeSample { $0.dayPick = DayBlocks.id(interval: 104) }
        case "home-stretch":
            var s = homeSample()
            let stretch = s.payload.flow?.stretches?.last
            s.configure = { $0.dayPick = stretch.map { DayBlocks.of($0).id } }
            return s
        case "home-outside", "closed-outside":
            // Nine minutes at the screen in Tide desk with no interval running.
            let now = v(14, 13)
            var f = flow19(.home, now: now, dueS: 2 * 60, prepLine: "L1")
            f.prep.plannedS = 900
            f.outside = .init(line: "L1", name: "Tide desk", app: claude, since: v(14, 4), seconds: 9 * 60)
            let s = Sample(payload: payload(f, now: now))
            return name == "home-outside" ? s : closed(s)
        case "home-done":
            let now = v(20, 42)
            return Sample(payload: payload(flow19(.home, now: now, dueS: 0, variant: .done), now: now))
        case "settings":
            var s = homeSample()
            s.page = .settings
            return s
        case "running": return changed(runningSample()) { f, _ in f.interval?.plannedS = 1500 }
        case "running-past": return runningSample()
        case "running-asleep", "closed-asleep":
            // Three minutes after the last key: the gap waits for its answer.
            let s = changed(runningSample()) { f, now in
                guard var i = f.interval, let last = i.segments.indices.last else { return }
                i.segments[last].end = now - 180
                i.segments.append(.init(start: now - 180, end: now, kind: .pending))
                f.interval = i
            }
            return name == "running-asleep" ? s : closed(s)
        case "running-tobox": return sprintToTimeboxSample()
        case "timebox": return timeboxSample(shorten: false)
        case "timebox-drag": return timeboxSample(shorten: true)
        case "timebox-undo": return timeboxSample(shorten: false, shortened: true)
        case "coordination":
            return changed(runningSample()) { f, _ in
                f.interval?.coordination = true
                f.interval?.line = nil
                f.interval?.name = nil
                f.interval?.app = nil
                f.interval?.switches = nil
                f.interval?.plannedS = 1500
            }
        case "grace":
            let start = v(13, 0), now = start + 1512
            var f = flow19(.grace, now: now, dueS: 11 * 60)
            f.interval = interval19(id: 29, mode: .timebox, line: "L2", name: "Launch draft and outline", app: claude, start: start,
                                    plannedS: 1500, elapsed: 1512)
            f.interval?.graceUntil = start + 1545
            return Sample(payload: payload(f, now: now))
        case "presence":
            return changed(timeboxSample(shorten: false)) { f, now in
                f.moment = .presence
                f.presence = .init(gapId: "g-1", from: now - 300, to: now, earliestLeft: now - 300, latestLeft: now - 60)
            }
        case "nudge": return changed(homeSample(dueS: 21 * 60)) { f, _ in f.moment = .nudge }
        case "recovery", "cover-recovery": return breakSample(.recovery, s: 190)
        case "recovery-ask", "cover-recovery-ask": return breakSample(.recovery, s: 190, ask: true)
        case "recovery-open": return breakSample(.recovery, s: 190, open: true)
        case "uncovered": return breakSample(.committed, s: 130, uncovered: true, broken: 0, agent: true)
        case "uncovered-recovery": return breakSample(.recovery, s: 130, uncovered: true, broken: 0, agent: true)
        case "uncovered-warn": return breakSample(.committed, s: 130, uncovered: true, broken: 0.6, agent: true)
        case "closed-uncovered": return closed(sample("uncovered"))
        case "closed-uncovered-warn": return closed(sample("uncovered-warn"))
        case "cover-committed": return breakSample(.committed, s: 130)
        case "cover-committed-agent": return breakSample(.committed, s: 130, agent: true)
        case "finish":
            return changed(homeSample()) { f, now in
                f.moment = .finish
                f.finish = .init(at: now - 20, mode: "soft", proposed: nil, overrunS: 20, needsSetting: false)
            }
        case "meeting": return meetingSample(at: v(14, 18))
        case "meeting-over": return meetingSample(at: v(14, 34), ask: "over")
        case "meeting-ended": return meetingSample(at: v(14, 24), ask: "ended")
        case "closed-meeting": return closed(sample("meeting"))
        case "closed-meeting-over": return closed(sample("meeting-over"))
        case "notice-rest":
            return changed(runningSample()) { f, now in f.moment = .nudge; f.rest = rest(20 * 60 + 40, now: now) }
        case "notice-finish":
            return changed(runningSample()) { f, now in
                f.moment = .finish
                f.finish = .init(at: now - 240, mode: "soft", proposed: nil, overrunS: 240, needsSetting: false)
            }
        case "notice-meeting":
            return changed(runningSample()) { f, now in
                var m = Flow.MeetingNow(line: "L40", name: "Team sync", start: now - 60, end: now + 1740)
                m.call = true
                f.meeting = m
            }
        case "notice-hard", "notice-soft":
            // A stop's last minutes beside the Timebox that would run past it.
            let hard = name == "notice-hard"
            var s = changed(timeboxSample(shorten: false)) { f, now in
                f.finish = .init(at: now + 9 * 60, mode: hard ? "hard" : "soft", proposed: nil, overrunS: 0, needsSetting: false,
                                 lockAt: hard ? now + 9 * 60 : nil, warning: hard, softWarning: !hard)
            }
            s.configure = { $0.page = .hardStop }
            return s
        case "cover-lock", "cover-lock-waiting":
            let now = v(20, 12)
            var f = flow19(.lock, now: now, dueS: 0)
            f.finish = .init(at: v(20, 0), mode: "hard", proposed: nil, overrunS: 720, needsSetting: false, lockAt: v(20, 0))
            return Sample(payload: locked(payload(f, now: now), since: v(20, 0), unlockAsked: name == "cover-lock" ? nil : now - 300))
        case "closed-home": return closed(homeSample(dueS: 0))
        case "closed-running": return closed(sample("running"))
        case "closed-timer": return closed(sample("running"), face: .timer)
        case "closed-rest": return closed(overSample(overS: -7 * 60, dueS: 12 * 60), face: .rest)
        case "closed-strong": return closed(overSample(overS: -7 * 60, dueS: 21 * 60))
        case "closed-session": return closeRowSample(settled: false)
        case "closed-session-settled": return closeRowSample(settled: true)
        case "offer": return offerSample(open: false)
        case "offer-open": return offerSample(open: true)
        case "offer-timebox": return offerSample(open: true, mode: .timebox, dueS: 9 * 60)
        case "target-row", "target-row-strong":
            // Three seconds after the 25 minutes: the row, with End, or with Break once rest is strong.
            var s = overSample(overS: 3, dueS: name == "target-row" ? 6 * 60 : 24 * 60)
            s.configure = { $0.targetMoment = TargetMoment(interval: 33, plannedS: 1500) }
            return s
        case "over-before": return overSample(overS: -7 * 60)
        case "over-2": return overSample(overS: 2 * 60)
        case "over-8": return overSample(overS: 8 * 60)
        case "over-25": return overSample(overS: 25 * 60)
        case "over-far": return overSample(overS: 60 * 60, plannedS: 600)
        case "over-pulled":
            var s = overSample(overS: 25 * 60)
            s.pulled = true
            return s
        case "over-lanes": return closed(runningSample())
        case "waiting":
            var s = homeSample()
            s.payload.flow = nil
            return s
        default: return nil
        }
    }
}
