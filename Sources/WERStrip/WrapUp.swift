import Foundation
import WERCore

/// The wrap-up of the interval that just ended, under the sessions unit
/// (docs/plans/2026-11-21-design-batch-proposal.md, option B): which interval it
/// shows, its figures, and its tags. The views only draw.
public enum WrapUpPlan {
    /// The interval whose wrap-up the island opens to: the one just ended, or, back
    /// from a break, the one before the break, until its wrap-up was left (`seen` is
    /// that interval's id). A Day counted in tasks has no wrap-up, and neither has the
    /// Day's first open.
    public static func interval(_ f: Flow, firstOpen: Bool, seen: Int?) -> Flow.IntervalNow? {
        guard f.countsSessions, f.moment == .home, !firstOpen, let i = f.lastInterval, i.end != nil, i.id != seen else { return nil }
        switch f.homeVariant {
        case .afterInterval, .backFromBreak: return i
        case .plain, .firstOpen, .done: return nil
        }
    }

    /// Another session of the interval that just ended, with its own check to close it.
    public struct Other: Sendable, Equatable {
        public var line: String
        /// Nil for a manual session, which closes by its line.
        public var session: String?
        public var name: String
        public var app: String?
        /// Its time in the interval; nil when it had none of its own.
        public var totalS: Double?
        public var closed: Bool
    }

    /// When the session the interval stood under was closed. Sessions linked to it can
    /// still be open.
    public static func mainClosedAt(_ i: Flow.IntervalNow) -> Double? {
        guard let s = i.session, let m = i.members?.first(where: { $0.session == s }) else { return i.closedAt }
        return m.closedAt
    }

    /// The interval's other sessions that were open when it ended: the linked ones, then
    /// the ones touched. One closed since stays in its place, so no check moves under the pointer.
    public static func others(_ f: Flow, _ i: Flow.IntervalNow) -> [Other] {
        guard i.coordination != true, let end = i.end, let line = i.line else { return [] }
        func add(_ closedAt: Double?, _ o: Other) -> [Other] { closedAt.map { $0 >= end } ?? true ? [o] : [] }
        var out = (i.members ?? []).filter { $0.session != i.session && $0.joinedAt != nil }.flatMap { m in
            add(m.closedAt, Other(line: line, session: m.session, name: m.title, app: m.app, totalS: m.totalS >= 1 ? m.totalS : nil,
                                  closed: m.closedAt != nil))
        }
        for l in i.lanes where l.totalS >= LanePlan.floorS {
            guard let r = f.tasks.first(where: { $0.id == l.line }), r.unit == "session" || r.unit == "group" else { continue }
            let members = SessionList.joinedMembers(r)
            if members.count > 1 {
                out += members.flatMap { m in
                    add(m.closedAt, Other(line: r.id, session: m.session, name: m.title, app: m.app, totalS: nil, closed: m.closedAt != nil))
                }
            } else {
                out += add(r.closedAt, Other(line: r.id, session: members.first?.session, name: l.name, app: l.app ?? SessionList.app(r),
                                             totalS: l.totalS, closed: r.closedAt != nil))
            }
        }
        return out
    }

    /// The row of figures under the name.
    public struct Figures: Sendable, Equatable {
        /// The share of the interval's time on its session, 0 to 1; nil for an old
        /// coordination interval or one with no time counted.
        public var share: Double?
        public var onS: Double
        public var lengthS: Double
        public var plannedS: Double
        /// The time past the plan, when it is a minute or more.
        public var overS: Double?
        public var switches: Int
        /// The looks at another session too short to be a switch.
        public var glances: Int
        /// The sessions that took time: the interval's own and one per lane.
        public var sessions: Int
    }

    public static func figures(_ i: Flow.IntervalNow, now: Double) -> Figures {
        let length = (i.end ?? now) - i.start
        let total = i.onTaskS + i.elsewhereS
        let over = length - i.plannedS
        let lanes = i.lanes.filter { $0.totalS >= LanePlan.floorS }.count
        return Figures(share: i.coordination == true || total <= 0 ? nil : i.onTaskS / total, onS: i.onTaskS, lengthS: length,
                       plannedS: i.plannedS, overS: over >= 60 ? over : nil, switches: i.switches ?? 0,
                       glances: i.coordination == true ? 0 : IntervalFigures.glances(i).count,
                       sessions: i.coordination == true ? (i.members?.count ?? 0) : lanes + (i.line == nil ? 0 : 1))
    }

    /// What the engine says the interval earned (`Celebration`). The wrap-up draws them
    /// as marks on its figures (`marks`), never as labels.
    public enum Tag: String, Sendable, Equatable {
        case unbroken = "UNBROKEN"
        case bestWeek = "BEST THIS WEEK"
        case closed = "CLOSED"
        case mostClosedWeek = "MOST CLOSED THIS WEEK"

        /// The tag for one of the payload's names (`Celebration`); nil for a name this build does not know.
        public init?(payload: String) {
            switch payload {
            case Celebration.unbroken: self = .unbroken
            case Celebration.bestWeek: self = .bestWeek
            case Celebration.closed: self = .closed
            case Celebration.mostClosedWeek: self = .mostClosedWeek
            default: return nil
            }
        }
    }

    /// An interval of this length or more with no switch and no glance earns "Unbroken".
    public static let unbrokenS: Double = Celebration.unbrokenS

    /// The tags the engine gave the interval; from a collector that predates them, the
    /// two the interval's own figures can tell.
    public static func tags(_ i: Flow.IntervalNow) -> [Tag] {
        if let given = i.tags { return i.coordination == true ? [] : given.compactMap(Tag.init(payload:)) }
        var out: [Tag] = []
        let length = (i.end ?? i.start) - i.start
        let lanes = i.lanes.filter { $0.totalS >= LanePlan.floorS }
        if i.coordination != true, i.line != nil, length >= unbrokenS, (i.switches ?? 0) == 0, lanes.isEmpty,
           IntervalFigures.glances(i).isEmpty { out.append(.unbroken) }
        if i.closedAt != nil { out.append(.closed) }
        return out
    }

    /// What the wrap-up marks on its figures (backlog 122): a reward is a mark on the
    /// figure it is about, shown in the moment and kept nowhere.
    public struct Marks: Sendable, Equatable {
        /// The share stands on the yellow: high focus (`Celebration.highFocus`).
        public var highFocus = false
        /// The week's longest unbroken runs as bars, this interval's last: "best this week".
        public var weekRunsS: [Double]? = nil
        /// The session was closed: a quiet check stands where Done stood.
        public var closed = false
        /// The week's closes as bars, today's last: "most closed this week".
        public var weekClosed: [Int]? = nil

        public init(highFocus: Bool = false, weekRunsS: [Double]? = nil, closed: Bool = false, weekClosed: [Int]? = nil) {
            self.highFocus = highFocus; self.weekRunsS = weekRunsS; self.closed = closed; self.weekClosed = weekClosed
        }
    }

    public static func marks(_ i: Flow.IntervalNow, now: Double) -> Marks {
        guard i.coordination != true else { return Marks() }
        let g = figures(i, now: now)
        let given = tags(i)
        return Marks(highFocus: i.line != nil && g.share.map { Celebration.isHighFocus(share: $0, lengthS: g.lengthS) } == true,
                     weekRunsS: given.contains(.bestWeek) ? i.weekRunsS : nil,
                     closed: i.closedAt != nil,
                     weekClosed: given.contains(.mostClosedWeek) ? i.weekClosed : nil)
    }

    /// The break after a Sprint has two kinds, picked inside the one button; any other
    /// break from the wrap-up is a recovery break.
    public static func breakHasKinds(_ i: Flow.IntervalNow, dueS: Double) -> Bool { i.mode == .sprint && dueS >= 60 }

    /// The lane a drag picks up, as Preparation's list names it: a session of its own,
    /// or a group by its line. The merged last row holds several and cannot be dragged.
    public static func dragged(_ r: LanePlan.Row) -> SessionList.Dragged? {
        guard !r.line.isEmpty else { return nil }
        if let s = r.session { return .session(s, line: r.line, group: nil) }
        return .group(r.line)
    }

    /// What a lane dropped onto another lane does, by Preparation's rules.
    public static func drop(_ from: LanePlan.Row, onto: LanePlan.Row?) -> SessionList.Drop {
        guard let d = dragged(from) else { return .none }
        guard let t = onto, !t.line.isEmpty else { return .none }
        return SessionList.drop(d, onto: (line: t.line, group: t.session == nil))
    }
}

/// The focus ring: full at 100% on the session, emptying as time goes elsewhere, and
/// fading from the kit's yellow to its grey, which it reaches at half.
public enum FocusRing {
    /// The yellow (`0xE8F21F`) and the grey it fades to (`0x6E6E76`).
    public static let yellow: (r: Double, g: Double, b: Double) = (232, 242, 31)
    public static let grey: (r: Double, g: Double, b: Double) = (110, 110, 118)

    /// How far the color has gone to grey, 0 to 1, for a share of 0 to 1.
    public static func fade(_ share: Double) -> Double { min(1, max(0, (1 - share) / 0.5)) }

    /// The ring's color as `0xRRGGBB`.
    public static func color(_ share: Double) -> UInt32 {
        let k = fade(share)
        let mix = { (a: Double, b: Double) in UInt32((a + (b - a) * k).rounded()) }
        return mix(yellow.r, grey.r) << 16 | mix(yellow.g, grey.g) << 8 | mix(yellow.b, grey.b)
    }
}

/// What stands beside the notch, in the collapsed island's right wing, while an
/// interval runs: nothing, the timer, the focus ring, or rest's cup (a setting; the
/// ring is the default).
public enum CompactFace: String, Sendable, CaseIterable {
    case nothing, timer, ring, rest

    public enum Shown: Sendable, Equatable {
        case nothing
        case timer
        /// The share of the interval's time on its session, 0 to 1.
        case ring(Double)
        /// Rest's cup at its level (`RestMarkPlan.level`), from empty (backlog 104).
        case rest(Double)
    }

    /// The timer shows while an interval or a break runs. The ring shows while an
    /// interval on a session runs and has time counted; an old coordination interval
    /// has no one session, and a break has no share.
    public static func shown(_ preference: CompactFace, flow f: Flow?) -> Shown {
        guard let f else { return .nothing }
        let onBreak = f.breakNow != nil && (f.moment == .recoveryBreak || f.moment == .committedBreak)
        switch preference {
        case .nothing: return .nothing
        case .timer: return onBreak || f.interval != nil ? .timer : .nothing
        case .rest: return !onBreak && f.interval != nil ? .rest(RestMarkPlan.level(f.rest)) : .nothing
        case .ring:
            guard !onBreak, let i = f.interval, i.coordination != true, i.line != nil else { return .nothing }
            let total = i.onTaskS + i.elsewhereS
            return total > 0 ? .ring(i.onTaskS / total) : .ring(1)
        }
    }
}

/// The end of a running interval as a handle on its line (backlog 055): a Timebox is
/// shortened by moving its end left, and a Sprint becomes a Timebox at an end set the
/// same way. The handle snaps to total lengths five minutes apart, and both changes
/// are drafts until Set (backlog 140).
public enum EndPlan {
    public static let stepS: Double = 300
    /// An end has to lie at least this far ahead of now.
    public static let aheadS: Double = 60

    /// The total lengths a running Timebox can be shortened to: every five minutes that
    /// lies a minute or more ahead and before its own end. Empty when none is left.
    public static func shorter(elapsedS: Double, plannedS: Double) -> [Double] {
        var out: [Double] = []
        var v = ((elapsedS + aheadS) / stepS).rounded(.up) * stepS
        while v < plannedS - 0.5 {
            out.append(v)
            v += stepS
        }
        return out
    }

    /// How far past the later of its target and now the line of ends reaches: four stops.
    public static let reachS: Double = 4 * stepS

    /// The total lengths a running Sprint can take as a Timebox: every five minutes a
    /// minute or more ahead, to twenty minutes past the later of its target and now
    /// (backlog 140), or to `reachS` where the handle was let go at the line's end and
    /// the line grew; and the target itself while it is ahead.
    public static func timebox(elapsedS: Double, plannedS: Double, reachS: Double = 0) -> [Double] {
        var out: [Double] = []
        var v = ((elapsedS + aheadS) / stepS).rounded(.up) * stepS
        let last = max((max(plannedS, elapsedS + aheadS) / stepS).rounded(.up) * stepS + Self.reachS, reachS)
        while v <= last + 0.5 {
            out.append(v)
            v += stepS
        }
        if plannedS >= elapsedS + aheadS, !out.contains(where: { abs($0 - plannedS) < 0.5 }) { out.append(plannedS) }
        return out.sorted()
    }

    /// The stops a running interval's end can take while it is being set: a Timebox's
    /// shorter lengths and its own, a Sprint's lengths as a Timebox.
    public static func choices(mode: Flow.Mode, elapsedS: Double, plannedS: Double, reachS: Double = 0) -> [Double] {
        switch mode {
        case .timebox:
            let shorter = shorter(elapsedS: elapsedS, plannedS: plannedS)
            return shorter.isEmpty ? [] : shorter + [plannedS]
        case .sprint:
            return timebox(elapsedS: elapsedS, plannedS: plannedS, reachS: reachS)
        }
    }

    /// Where the handle stands when a Sprint is first made a Timebox: its target while
    /// that is ahead, else the next five-minute length.
    public static func initial(elapsedS: Double, plannedS: Double) -> Double {
        if plannedS >= elapsedS + aheadS { return plannedS }
        return ((elapsedS + aheadS) / stepS).rounded(.up) * stepS
    }

    /// The choice nearest a length the pointer names; nil with no choice.
    public static func snap(_ lengthS: Double, to choices: [Double]) -> Double? {
        choices.min { abs($0 - lengthS) < abs($1 - lengthS) }
    }

    /// Where the line of ends reaches once the handle was let go on its last stop:
    /// four stops further, so a longer end can be picked; nil while it need not grow.
    public static func grown(lengthS: Double, choices: [Double]) -> Double? {
        guard let last = choices.last, lengthS >= last - 0.5 else { return nil }
        return last + reachS
    }

    /// The minutes from now a command needs for a total length.
    public static func minutesFromNow(lengthS: Double, elapsedS: Double) -> Double { (lengthS - elapsedS) / 60 }
}

/// The collapsed island's robot (backlog 101).
public enum RobotPlan {
    /// The robot is asleep while an interval runs and a gap with no activity waits for
    /// its answer: from two minutes with no key, pointer, or microphone, until the
    /// presence question is answered.
    public static func asleep(_ f: Flow?) -> Bool {
        guard let f, let i = f.interval, i.end == nil else { return false }
        if f.moment == .presence { return true }
        return i.segments.max { $0.end < $1.end }?.kind == .pending
    }

    /// The gap the robot sleeps on, while it has no question yet: the island opens on
    /// the first pointer movement in it, once per gap, so the question that follows a
    /// second later lands in an open island (Tim, 1 December). Nil while the robot is
    /// awake or the question is already up, which opens the island by itself.
    public static func sleepingGap(_ f: Flow?) -> String? {
        guard let f, f.moment != .presence, let i = f.interval, i.end == nil,
              let last = i.segments.max(by: { $0.end < $1.end }), last.kind == .pending else { return nil }
        return "\(i.id)-\(Int((last.start * 1000).rounded()))"
    }
}

/// Work outside an interval on the collapsed island (backlog 071).
public enum OutsidePlan {
    /// The length the island's width stands for: the Sprint the island would start, so
    /// the outline reads as the interval that was not started. Past that length it
    /// rescales, as a Sprint's line does past its target, leaving a fifth of the width.
    public static func scaleS(seconds: Double, plannedS: Double) -> Double {
        let planned = plannedS > 0 ? plannedS : 900
        return seconds <= planned ? planned : seconds / 0.8
    }
}
