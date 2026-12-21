import Foundation
import WERCore

/// How a line was opened, for the pill's glyph.
public enum LineSource: String, Sendable {
    case claude, manual, calendar

    public init(nameSource: String) {
        switch nameSource {
        case "calendar": self = .calendar
        case "typed", "manual": self = .manual
        default: self = .claude
        }
    }
}

/// Fractions (0...1) of the run axis; the views multiply by their width.
public struct AxisSpan: Sendable, Equatable {
    public var from: Double
    public var to: Double
    public init(_ from: Double, _ to: Double) {
        self.from = from
        self.to = to
    }
}

public struct Tick: Sendable, Equatable {
    public var fraction: Double
    public var label: String
}

/// The run axis: from the run's start to the break due point, or to now once
/// the run has gone past it.
public struct RunAxis: Sendable {
    public var start: DayMinute
    public var due: DayMinute
    public var end: DayMinute

    public init(start: DayMinute, due: DayMinute, now: DayMinute) {
        self.start = start
        self.due = max(due, start + 1)
        end = max(self.due, now)
    }

    public func fraction(_ minute: DayMinute) -> Double {
        min(1, max(0, (minute - start) / (end - start)))
    }

    /// Ten-minute ticks, leaving out any that would crowd the due label.
    public var ticks: [Tick] {
        var out: [Tick] = []
        var m = (start / 10).rounded(.up) * 10
        while m <= end {
            if abs(fraction(m) - fraction(due)) >= 0.055 { out.append(Tick(fraction: fraction(m), label: Fmt.clock(m))) }
            m += 10
        }
        return out
    }
}

/// The one context figure a lane may carry: its goal, or a meeting's attention.
public struct ContextFigure: Sendable, Equatable {
    public enum Tone: Sendable, Equatable { case plain, ok, over, meeting }
    public var text: String
    public var tone: Tone
}

public struct LaneSegment: Sendable, Equatable {
    public enum Style: Sendable, Equatable { case past, mine, meeting, meetingMine }
    public var span: AxisSpan
    public var style: Style
    /// The segment growing at now: the one the shimmer runs on.
    public var isLeadingEdge: Bool
}

public struct LaneSnapshot: Sendable, Identifiable {
    public var id: String
    public var name: String
    public var emoji: String
    public var source: LineSource
    public var isLive: Bool
    public var isStale: Bool
    public var isMeeting: Bool
    public var sessions: Int
    public var sessionIds: [String]
    public var hasGoal: Bool
    public var open: AxisSpan
    public var segments: [LaneSegment]
    public var remote: [AxisSpan]
    public var away: [AxisSpan]
    /// Active today, in the wing's format ("26:14").
    public var restCell: String
    /// Active today, in the expanded cell's format ("26:14", "1h 25m").
    public var cell: String
    /// Where a goal to beat falls, when it falls inside the run.
    public var goal: Double?
    /// Where the line opened, when it opened inside the run.
    public var emojiAt: Double?
    /// "16:14 stretch" on the live lane.
    public var stretch: String?
    public var context: ContextFigure?
    /// The average of earlier lines of the same name ("avg 40:00 · 3"), for the dashboard.
    public var average: String?
}

public struct RunSegment: Sendable, Equatable {
    public var lineID: String
    public var span: AxisSpan
    public var isLive: Bool
    /// Palette slot for a line other than the live one.
    public var tint: Int?
    public var isLeadingEdge: Bool
}

/// Everything the island, its expanded view and the dashboard draw at one moment.
public struct StripSnapshot: Sendable {
    public var now: DayMinute
    public var hasDay: Bool
    public var runLabel: String
    /// "14:46" and "to break", "3:10" and "past break", or the break's countdown.
    public var breakNumber: String
    public var breakWords: String
    public var runState: RunNow.State
    public var todayActive: String
    public var switches: Int
    public var nowFraction: Double
    public var nowLabel: String
    public var dueFraction: Double
    public var over: AxisSpan?
    /// The overheat ramp, 0 to 1, past the due point.
    public var ramp: Double
    public var ticks: [Tick]
    /// Open lines, in the order they opened.
    public var lanes: [LaneSnapshot]
    /// Lines done or closed today, for the dashboard.
    public var closed: [LaneSnapshot]
    public var coach: String?
    public var runSegments: [RunSegment]
    /// Where the planned finish falls on the run axis, and the overrun past it ("+25 past 18:00").
    public var finishFraction: Double?
    public var overrunLabel: String?

    public var hasLiveLane: Bool { lanes.contains { $0.isLive } }
    public var live: LaneSnapshot? { lanes.first { $0.isLive } }

    public init(_ p: StripPayload) {
        let mid = p.day?.midnight ?? Calendar.current.startOfDay(for: Date(timeIntervalSince1970: p.now)).timeIntervalSince1970
        func mm(_ t: Double) -> DayMinute { (t - mid) / 60 }
        let now = mm(p.now)
        self.now = now
        hasDay = p.day != nil
        let state = p.run?.state ?? .none
        runState = state
        let policy = p.settings.breaks
        let run = p.run?.run
        // The run the axis shows: the current one; on a break, the run it ended.
        var start = now, due = now + (p.run?.toBreakS ?? policy.workS) / 60
        if let r = run {
            start = mm(r.start)
            if let d = r.effectiveDueAt ?? r.dueAt { due = mm(d) }
            else if let fixed = policy.fixedIntervalS { due = mm(r.start + fixed) }
            else { due = now + (p.run?.toBreakS ?? 0) / 60 }
        }
        let axis = RunAxis(start: start, due: due, now: now)
        runLabel = state == .onBreak ? "Break" : run.map { "Run \($0.n)" } ?? "No run yet"
        switch state {
        case .onBreak:
            let left = max(0, (p.run?.breakNow?.plannedEnd ?? p.now) - p.now) / 60
            (breakNumber, breakWords) = (Fmt.dur(left), "of break")
        case .deferred:
            (breakNumber, breakWords) = (Fmt.dur(max(0, axis.due - now)), "after the meeting")
        case .due, .overrun:
            (breakNumber, breakWords) = (Fmt.dur(max(0, now - axis.due)), "past break")
        case .running, .none:
            (breakNumber, breakWords) = (Fmt.dur((p.run?.toBreakS ?? policy.workS) / 60), "to break")
        }
        todayActive = Fmt.big(p.totals.activeS / 60)
        switches = p.totals.switches
        nowFraction = axis.fraction(now)
        nowLabel = "NOW \(Fmt.clock(now))"
        dueFraction = axis.fraction(axis.due)
        over = now > axis.due && state != .onBreak ? AxisSpan(axis.fraction(axis.due), axis.fraction(now)) : nil
        ramp = p.run?.ramp ?? 0
        ticks = axis.ticks
        coach = p.coach
        if let f = p.stop?.finish, mm(f) >= axis.start, mm(f) <= axis.end { finishFraction = axis.fraction(mm(f)) }
        if let f = p.stop?.finish, p.now > f {
            overrunLabel = "+\(Int(((p.now - f) / 60).rounded(.down))) past \(Fmt.clock(mm(f)))"
        }

        // The barcode: every active stretch of the run, live line marked, others tinted
        // in the order they first appear.
        var raw: [(start: DayMinute, end: DayMinute, line: String)] = []
        for l in p.lines {
            for iv in l.intervals where mm(iv.end) > axis.start && mm(iv.start) < now {
                raw.append((max(mm(iv.start), axis.start), min(mm(iv.end), now), l.id))
            }
        }
        raw.sort { $0.start < $1.start }
        var slots: [String: Int] = [:]
        runSegments = raw.map { r in
            let live = r.line == p.active
            var slot: Int?
            if !live {
                if slots[r.line] == nil { slots[r.line] = slots.count }
                slot = slots[r.line]
            }
            return RunSegment(lineID: r.line, span: AxisSpan(axis.fraction(r.start), axis.fraction(r.end)), isLive: live,
                              tint: slot, isLeadingEdge: live && r.end >= now - 0.05)
        }

        let away = p.away.filter { mm($0.end) > axis.start && mm($0.start) < now }
            .map { AxisSpan(axis.fraction(mm($0.start)), axis.fraction(min(mm($0.end), now))) }
        func lane(_ l: StripPayload.Line) -> LaneSnapshot {
            let live = l.id == p.active && l.state == "open"
            let segments = l.intervals.filter { mm($0.end) > axis.start && mm($0.start) < now }.map { iv in
                LaneSegment(span: AxisSpan(axis.fraction(max(mm(iv.start), axis.start)), axis.fraction(min(mm(iv.end), now))),
                            style: l.isMeeting ? (live ? .meetingMine : .meeting) : (live ? .mine : .past),
                            isLeadingEdge: live && mm(iv.end) >= now - 0.05)
            }
            let lastActive = l.intervals.last.map { mm($0.end) } ?? mm(l.openedAt)
            var goalAt: Double?
            if live, let g = l.goal, g.kind == .beat, g.leftS > 0, now + g.leftS / 60 <= axis.end {
                goalAt = axis.fraction(now + g.leftS / 60)
            }
            let opened = mm(l.openedAt)
            return LaneSnapshot(
                id: l.id, name: l.name, emoji: l.emoji, source: LineSource(nameSource: l.nameSource), isLive: live,
                isStale: l.state == "open" && !live && now - lastActive > 60, isMeeting: l.isMeeting, sessions: l.sessions,
                sessionIds: l.sessionIds, hasGoal: l.goal != nil,
                open: AxisSpan(axis.fraction(max(opened, axis.start)), axis.fraction(min(l.closedAt.map(mm) ?? now, now))),
                segments: segments, remote: [], away: away,
                restCell: Fmt.dur(l.activeS / 60), cell: Fmt.big(l.activeS / 60), goal: goalAt,
                emojiAt: opened >= axis.start && opened <= axis.end ? axis.fraction(opened) : nil,
                stretch: live ? l.liveStretchS.map { "\(Fmt.dur($0 / 60)) stretch" } : nil,
                context: Self.context(l, live: live), average: l.average.map { "avg \(Fmt.dur($0.activeS / 60)) · \($0.count)" })
        }
        lanes = p.lines.filter { $0.state == "open" }.map(lane)
        closed = p.lines.filter { $0.state != "open" }.map(lane)
    }

    /// At most one figure: a meeting's attention, else the goal's standing, else, on
    /// the active line of a recurring task, the average of its earlier lines.
    static func context(_ l: StripPayload.Line, live: Bool = false) -> ContextFigure? {
        if l.isMeeting, let a = l.meeting?.attention {
            return ContextFigure(text: "\(Int((a * 100).rounded()))% attention", tone: .meeting)
        }
        guard let g = l.goal else {
            if live, let avg = l.average { return ContextFigure(text: "avg \(Fmt.dur(avg.activeS / 60))", tone: .plain) }
            return nil
        }
        let left = g.leftS / 60
        switch g.kind {
        case .beat:
            if l.state != "open" {
                return g.met == true ? ContextFigure(text: "\(Fmt.mins(left)) under goal", tone: .ok)
                    : ContextFigure(text: "\(Fmt.mins(max(0, -left))) over goal", tone: .over)
            }
            return left > 0 ? ContextFigure(text: "\(Fmt.mins(left)) to goal", tone: .plain)
                : ContextFigure(text: "\(Fmt.mins(-left)) over goal", tone: .over)
        case .reach:
            return left > 0 ? ContextFigure(text: "\(Fmt.mins(left)) to go", tone: .plain)
                : ContextFigure(text: "Goal reached", tone: .ok)
        case .focus:
            return left > 0 ? ContextFigure(text: "focus \(Fmt.mins(left)) to go", tone: .plain)
                : ContextFigure(text: "Focus goal met", tone: .ok)
        }
    }
}
