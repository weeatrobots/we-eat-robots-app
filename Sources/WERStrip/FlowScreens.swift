import CoreGraphics
import Foundation
import WERCore

/// What the island shows for a payload under the interval model. `waiting` is a
/// collector that sends no `flow` (it predates the model, or is not answering yet).
public enum IslandMoment: Sendable, Equatable {
    case waiting, home, running, grace, presence, nudge, finish, recoveryBreak, committedBreak, lock

    public init(_ p: StripPayload?) {
        guard let flow = p?.flow else { self = .waiting; return }
        switch flow.moment {
        case .home: self = .home
        case .running: self = .running
        case .grace: self = .grace
        case .presence: self = .presence
        case .nudge: self = .nudge
        case .finish: self = .finish
        case .recoveryBreak: self = .recoveryBreak
        case .committedBreak: self = .committedBreak
        case .lock: self = .lock
        }
    }
}

/// Why the island opens by itself, and how long it then stays open.
public struct IslandTrigger: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case presence, nudge, grace, finish, hardStop, softStop, backFromBreak, firstOpen, meeting, meetingOver }

    public var kind: Kind
    /// Tells one occurrence from the next: a new id opens the island again.
    public var id: String
    /// The notice stands beside a running interval's view (backlog 137): the island
    /// opens for it, a click outside closes it, and the notice waits until it is answered.
    public var beside = false

    public init(kind: Kind, id: String, beside: Bool = false) {
        self.kind = kind
        self.id = id
        self.beside = beside
    }

    /// A question or a countdown: the island stays open until the moment has passed.
    /// Rest due and the finish question beside a running interval do not hold it.
    public var holdsOpen: Bool {
        switch kind {
        case .presence, .grace: return true
        case .nudge, .finish: return !beside
        case .hardStop, .softStop, .backFromBreak, .firstOpen, .meeting, .meetingOver: return false
        }
    }

    /// Shown on the user's next activity at the computer, never while they are away.
    public var waitsForActivity: Bool { !holdsOpen }

    /// The trigger a payload carries, if any. The island opens when this changes to
    /// a trigger it has not just shown.
    public static func of(_ p: StripPayload?) -> IslandTrigger? {
        guard let p, let flow = p.flow else { return nil }
        // A hard stop's last minutes open the island once, wherever the day stands,
        // unless a question of the moment is up; a soft stop's do too, with the lighter
        // page (backlog 139). Both wait for activity and never take the keyboard.
        let hard: IslandTrigger? = flow.finish.warning ? IslandTrigger(kind: .hardStop, id: "hard-\(Int(flow.finish.lockAt ?? 0))")
            : flow.finish.softWarning ? IslandTrigger(kind: .softStop, id: "soft-\(Int(flow.finish.at ?? 0))") : nil
        let running = flow.interval.map { $0.end == nil } ?? false
        // A meeting asks once when its call stopped, and once past its calendar end; one
        // that begins during an interval says so beside it.
        let meeting: IslandTrigger? = flow.meeting.flatMap { m in
            if let ask = m.ask { return IslandTrigger(kind: .meetingOver, id: "meeting-\(m.line)-\(ask)-\(Int(m.end))") }
            return running ? IslandTrigger(kind: .meeting, id: "meeting-\(m.line)", beside: true) : nil
        }
        switch flow.moment {
        case .presence:
            return IslandTrigger(kind: .presence, id: flow.presence?.gapId ?? "presence")
        case .grace:
            return IslandTrigger(kind: .grace, id: "grace-\(flow.interval?.id ?? 0)")
        case .nudge:
            return IslandTrigger(kind: .nudge, id: "nudge-\(flow.interval?.id ?? 0)", beside: running)
        case .finish:
            // Each new finish asks again: the id carries the finish's own instant.
            return IslandTrigger(kind: .finish, id: "finish-\(Int(flow.finish.at ?? 0))", beside: running)
        case .home:
            if let meeting { return hard ?? meeting }
            switch flow.homeVariant {
            case .backFromBreak: return hard ?? IslandTrigger(kind: .backFromBreak, id: "back-\(flow.lastBreak?.id ?? 0)")
            case .firstOpen: return hard ?? IslandTrigger(kind: .firstOpen, id: "first-\(p.day?.id ?? "")")
            case .plain, .afterInterval, .done: return hard
            }
        case .running:
            return hard ?? meeting
        // Both kinds of break cover the screen, and the cover asks; the island stays shut.
        case .recoveryBreak, .committedBreak, .lock:
            return nil
        }
    }
}

/// A break's countdown reaching zero, seen across two payloads: the sound's cue.
public enum BreakEnd {
    public static func reachedZero(from old: StripPayload?, to new: StripPayload?) -> Bool {
        guard let b = old?.flow?.breakNow, let oldNow = old?.now, let new else { return false }
        // An open-ended break (nothing due) has no countdown.
        guard b.plannedEnd > b.start, oldNow < b.plannedEnd else { return false }
        if let still = new.flow?.breakNow, still.id == b.id { return new.now >= b.plannedEnd }
        if let done = new.flow?.lastBreak, done.id == b.id { return done.endedBy == "timer" }
        return false
    }
}

/// The numbers the island prints.
public enum FlowFmt {
    /// Whole minutes, rounded down: 15.9 minutes due reads "15".
    public static func minutes(_ seconds: Double) -> Int { Int((max(0, seconds) / 60).rounded(.down)) }

    /// Elapsed time: "11:40", "1:02:03".
    public static func elapsed(_ seconds: Double) -> String { Fmt.dur((max(0, seconds)).rounded(.down) / 60) }

    /// Time left: rounded up, so a countdown shows its full length at the start and
    /// "0:00" only when it is over.
    public static func left(_ seconds: Double) -> String { Fmt.dur((max(0, seconds)).rounded(.up) / 60) }

    /// A short length for a branch or a task's total: "45s" under a minute, "2m", "1h 05m".
    public static func short(_ seconds: Double) -> String {
        let s = max(0, seconds)
        if s < 60 { return "\(Int(s.rounded()))s" }
        let m = Int((s / 60).rounded())
        return m >= 60 ? "\(m / 60)h \(Fmt.pad(m % 60))m" : "\(m)m"
    }

    /// A length in words: "25 min", "1 h 30 min".
    public static func length(_ seconds: Double) -> String {
        let m = Int((max(0, seconds) / 60).rounded())
        if m < 60 { return "\(m) min" }
        return m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) min"
    }

    public static func clock(_ t: Double, tz: String?) -> String { Screens.clock(t, tz: tz) }

    /// Clock labels without a leading zero on the hour, as on the day line: "9:00".
    public static func hourLabel(_ t: Double, tz: String?) -> String {
        let s = Screens.clock(t, tz: tz)
        return s.hasPrefix("0") ? String(s.dropFirst()) : s
    }
}

/// The interval's main line: where an instant sits along its width. A Timebox runs
/// from its start to its fixed end. A Sprint keeps its target at four fifths of the
/// width and runs past it, the scale stretching once it would reach the edge.
public struct IntervalAxis: Sendable, Equatable {
    public var start: Double
    public var span: Double
    public var width: Double
    /// The fixed end (Timebox) or the target (Sprint).
    public var planned: Double

    /// `spanS` sets the line's scale in place of the interval's own: a Sprint about to
    /// become a Timebox shows the lengths it can take.
    public init(interval i: Flow.IntervalNow, now: Double, width: Double, spanS: Double? = nil) {
        start = i.start
        self.width = width
        planned = i.start + i.plannedS
        if let spanS, spanS > 0 { span = spanS; return }
        let elapsed = max(0, (i.end ?? now) - i.start)
        switch i.mode {
        // A running Timebox keeps its fixed scale through the wrap-up countdown, so the
        // line does not shrink while it counts down; an ended one fills the width to its end.
        case .timebox: span = i.end != nil ? max(i.plannedS, elapsed, 1) : max(i.plannedS, 1)
        // An ended Sprint fills the width to its end; a running one leaves room ahead.
        case .sprint: span = i.end != nil ? max(i.plannedS, elapsed, 1) : max(i.plannedS / 0.8, elapsed / 0.96, 1)
        }
    }

    public func x(_ t: Double) -> Double { min(1, max(0, (t - start) / span)) * width }
    public var plannedX: Double { x(planned) }
}

/// A running interval's line along the island's bottom edge, from wall to wall. The
/// right wall is a Timebox's end or a Sprint's target. A Sprint that runs past its
/// target keeps one line that rescales as it runs on (backlog 094): the target slides
/// left, the planned part rises one storey, the time past it runs on at the line's
/// own height, and room opens on the right, up to a fifth of the width.
public struct EdgeAxis: Sendable, Equatable {
    public var mode: Flow.Mode
    public var start: Double
    /// The planned length: the Timebox's end or the Sprint's target.
    public var span: Double
    public var width: Double
    /// Where the line stops: now, or the interval's end.
    public var stop: Double

    /// A stretch of time on the line; storey 1 is the planned part of a Sprint past its target.
    public struct Piece: Sendable, Equatable {
        public var x: Double
        public var width: Double
        public var storey: Int
    }

    /// The closed island (backlog 111): the width stays the plan past a Sprint's
    /// target. The planned part fills it a storey taller, and the time over is drawn
    /// outside the island (`OverLine`), so nothing rescales.
    public var overOutside = false

    public init(interval i: Flow.IntervalNow, now: Double, width: Double, overOutside: Bool = false) {
        mode = i.mode
        start = i.start
        span = max(i.plannedS, 1)
        self.width = width
        stop = max(i.start, i.end ?? now)
        self.overOutside = overOutside
    }

    /// The share of the time past the target that opens as room on the right.
    static let room = 0.25

    private var elapsed: Double { stop - start }
    /// A Sprint has run past its target. A Timebox holds at its wall through the wrap-up.
    public var past: Bool { mode == .sprint && elapsed > span }
    /// The seconds the width stands for: the planned length, or, past a Sprint's target,
    /// the time so far and some room.
    public var scale: Double { past && !overOutside ? elapsed + Self.room * (elapsed - span) : span }
    /// 1 while a Sprint runs past its target, else 0.
    public var storey: Int { past ? 1 : 0 }
    /// Where the line's front sits.
    public var frontX: Double { min(1, elapsed / scale) * width }
    /// Where the end or the target sits: the right wall until a Sprint runs past it.
    public var targetX: Double { min(1, span / scale) * width }
    /// The fixed end or the target has been reached.
    public var reached: Bool { elapsed >= span }

    /// The stretch from `a` to `b`, cut at the line's stop and, past a Sprint's target, split there.
    public func pieces(_ a: Double, _ b: Double) -> [Piece] {
        let from = max(0, a - start), to = min(b, stop) - start
        guard to > from else { return [] }
        func x(_ e: Double) -> Double { min(1, e / scale) * width }
        guard past else {
            let x0 = x(from), x1 = x(to)
            return x1 > x0 ? [Piece(x: x0, width: x1 - x0, storey: 0)] : []
        }
        var out: [Piece] = []
        if from < span { out.append(Piece(x: x(from), width: x(min(to, span)) - x(from), storey: 1)) }
        if to > span, !overOutside { out.append(Piece(x: x(max(from, span)), width: x(to) - x(max(from, span)), storey: 0)) }
        return out
    }
}

/// The compact island under the interval model: the notch with one wing to its left
/// for the robot, a second to its right only when the timer preference is on, and,
/// while an interval or break runs, a strip under the notch for the progress line.
/// Time that went to other tasks during the interval adds one thin lane per task
/// under that line, so switching shows without opening the island.
public enum CompactIsland {
    /// The lanes under the progress line: at most this many, each this thick, this far apart.
    public static let maxLanes = 3
    public static let laneThickness: Double = 3
    public static let laneGap: Double = 3

    public static let wing: Double = 34
    public static let timerWing: Double = 56
    /// The progress line sits inside the notch's width by this much at each end.
    public static let lineInset: Double = 18
    public static let lineThickness: Double = 4
    public static let lineTop: Double = 2
    public static let lineBottom: Double = 4
    public static let markHeight: Double = 7
    /// Home's handle: a short bar just under the notch.
    public static let handleWidth: Double = 44
    public static let handleThickness: Double = 4
    public static let handleGap: Double = 5
    public static let robotHeight: Double = 16
    /// How far the robot's head sits below the middle of its artwork, as a share of its
    /// height: the antenna makes the artwork taller. Whatever lines up with the robot
    /// lines up with its head (backlog 109).
    public static let headDropShare: Double = 0.136
    public static var headDrop: Double { robotHeight * headDropShare }

    /// The room rest's cup takes right of the face from half full on (backlog 104): the
    /// space beside the notch grows by this much, and shrinks back when the break is
    /// taken. With no face, the cup has a short wing of its own.
    public static let restWing: Double = 22
    public static let restWingAlone: Double = 30
    public static let restMark: Double = 14

    public static func width(_ s: ScreenInfo, timer: Bool, rest: Bool = false) -> Double {
        Island2Layout.notchWidth(s) + wing + (timer ? timerWing : 0) + (rest ? (timer ? restWing : restWingAlone) : 0)
    }

    public static func height(_ s: ScreenInfo, line: Bool, lanes: Int = 0) -> Double {
        Island2Layout.headroom(s) + (line ? lineTop + lineThickness + lineBottom + Double(lanes) * (laneThickness + laneGap) : 0)
    }

    /// The top of lane `i` (from 0), from the island's top edge.
    public static func laneTop(_ s: ScreenInfo, _ i: Int) -> Double {
        Island2Layout.headroom(s) + lineTop + lineThickness + laneGap + Double(i) * (laneThickness + laneGap)
    }

    public static func lineWidth(_ s: ScreenInfo) -> Double { Island2Layout.notchWidth(s) - 2 * lineInset }

    // Sessions first: the offer, a third collapsed state a little wider and taller
    // than the collapsed interval, centred under the notch.

    /// The offer's width, the same with its choice open.
    public static let offerWidth: Double = 440
    /// Its row of the session, the mode and length, Start and the cross.
    public static let offerRow: Double = 44
    /// With the choice open: the row of the kind, the length and the end, and the length's line.
    public static let offerChoiceRow: Double = 34
    public static let offerLineRow: Double = 62
    public static let offerBottom: Double = 4
    public static let offerSide: Double = 16

    public static func offerHeight(_ s: ScreenInfo, open: Bool) -> Double {
        Island2Layout.headroom(s) + offerRow + (open ? offerChoiceRow + offerLineRow : 0) + offerBottom
    }

    /// AppKit coordinates, centred on the notch.
    public static func offerRect(_ s: ScreenInfo, open: Bool) -> CGRect {
        let w = offerWidth, h = offerHeight(s, open: open)
        return CGRect(x: IslandLayout.centerX(s) - w / 2, y: IslandLayout.top(s) - h, width: w, height: h)
    }

    // A close (backlog 125): for a moment a row of paper hangs from the collapsed island,
    // whose strip keeps the robot and the interval's line.

    public static let closeWidth: Double = 388
    public static let closeRow: Double = 44

    /// The target's row (backlog 143) is the close's row, a little wider for its button.
    public static let targetWidth: Double = 340

    /// AppKit coordinates, centred on the notch.
    public static func targetRect(_ s: ScreenInfo) -> CGRect {
        let h = height(s, line: true) + closeRow
        return CGRect(x: IslandLayout.centerX(s) - targetWidth / 2, y: IslandLayout.top(s) - h, width: targetWidth, height: h)
    }

    /// AppKit coordinates, centred on the notch.
    public static func closeRect(_ s: ScreenInfo) -> CGRect {
        let h = height(s, line: true) + closeRow
        return CGRect(x: IslandLayout.centerX(s) - closeWidth / 2, y: IslandLayout.top(s) - h, width: closeWidth, height: h)
    }

    /// AppKit coordinates. The wing sits left of the notch, so the capsule is off the
    /// notch's centre.
    public static func rect(_ s: ScreenInfo, line: Bool, timer: Bool, lanes: Int = 0, rest: Bool = false) -> CGRect {
        let w = width(s, timer: timer, rest: rest), h = height(s, line: line, lanes: lanes)
        let left = s.notchGap.map { s.frame.minX + $0.lowerBound - wing } ?? IslandLayout.centerX(s) - w / 2
        return CGRect(x: left, y: IslandLayout.top(s) - h, width: w, height: h)
    }
}

extension IslandLayout {
    /// The grown island's bottom corners under the interval model (the Round 2 boards).
    public static let flowRadius: Double = 26

    /// A moment's width on a screen: its own, or the screen's less a margin.
    public static func flowWidth(_ s: ScreenInfo, wanted: Double) -> Double {
        min(wanted, s.frame.width - 48)
    }

    /// The grown island at a moment's width, with its content under the headroom.
    public static func expandedRect(_ s: ScreenInfo, width: Double, contentHeight: Double) -> CGRect {
        let h = headroom(s) + contentHeight
        return CGRect(x: centerX(s) - width / 2, y: top(s) - h, width: width, height: h)
    }
}

/// Where the pointer is near the collapsed island: under the menu bar, within the
/// island's x range plus a margin and within a radius below it. There the lanes fold
/// back into the one line, so the island is out of the way of what is under it.
public enum ApproachZone {
    public static let margin: Double = 24
    public static let radius: Double = 40

    /// AppKit coordinates.
    public static func contains(_ p: CGPoint, island: CGRect, screen: ScreenInfo) -> Bool {
        let menuBottom = screen.frame.maxY - screen.menuBarInset
        return p.y < menuBottom
            && p.y >= island.minY - radius
            && p.x >= island.minX - margin
            && p.x <= island.maxX + margin
    }
}

/// Fold, hold, unfold: the lanes fold at once when the pointer enters the zone and
/// come back only after it has stayed out for the hold, so moving about under the
/// island does not make them flicker.
public struct FoldState: Sendable {
    public enum Action: Sendable, Equatable {
        case none
        case fold
        case scheduleUnfold(TimeInterval)
        case cancelUnfold
        case unfold
    }

    public let hold: TimeInterval
    public private(set) var folded = false
    private var unfoldPending = false

    public init(hold: TimeInterval) {
        self.hold = hold
    }

    public mutating func pointer(inZone: Bool) -> Action {
        if inZone {
            if unfoldPending {
                unfoldPending = false
                return .cancelUnfold
            }
            if !folded {
                folded = true
                return .fold
            }
            return .none
        }
        if folded && !unfoldPending {
            unfoldPending = true
            return .scheduleUnfold(hold)
        }
        return .none
    }

    public mutating func holdElapsed() -> Action {
        guard unfoldPending else { return .none }
        unfoldPending = false
        folded = false
        return .unfold
    }
}

/// The day's line in as few pieces as it has kinds: screen time outside an interval is
/// one kind, on a session or not, and joins across a gap too short to be a rest.
public enum DayStripPlan {
    public static let gapS: Double = 180

    public static func pieces(_ line: [Flow.DaySegment]) -> [Flow.DaySegment] {
        var out: [Flow.DaySegment] = []
        for var s in line where s.kind != .away {
            if s.kind == .task { s.kind = .screen }
            if s.kind == .screen, let last = out.last, last.kind == .screen, s.start - last.end < gapS {
                out[out.count - 1].end = max(last.end, s.end)
            } else { out.append(s) }
        }
        return out
    }
}
