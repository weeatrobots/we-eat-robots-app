import CoreGraphics
import Foundation
import WERCore

/// A notice beside the running view (backlog 137): while an interval runs, rest due,
/// the finish question, and a stop's last minutes no longer take the island. The
/// running view stays as it is and the notice stands in a panel on its right, so the
/// session, the time in, and the line stay in sight while the notice is answered.
public enum NoticePlan {
    public enum Kind: String, Sendable, Equatable { case rest, finish, hardStop, softStop, meeting }

    /// The panel's width, added to the right of the running view.
    public static let panelWidth: Double = 272
    /// The room the panel keeps from the screen's right edge.
    public static let margin: Double = 24

    /// The notice that stands beside the running view for a flow. `aheadPage`: the
    /// island is on the page of a stop's last minutes, which lies over the moment.
    /// Outside an interval there is no running view to keep, and the notice has the
    /// island to itself as before.
    /// `meetingSeen`: the meeting whose notice was answered with Not now.
    public static func kind(_ f: Flow?, aheadPage: Bool, meetingSeen: String? = nil) -> Kind? {
        guard let f, let i = f.interval, i.end == nil else { return nil }
        switch f.moment {
        case .running, .nudge:
            if aheadPage, f.finish.warning { return .hardStop }
            if aheadPage, f.finish.softWarning { return .softStop }
            if f.moment == .nudge { return .rest }
            return f.meeting.map { $0.line != meetingSeen && $0.ask == nil } == true ? .meeting : nil
        case .finish:
            return .finish
        case .home, .grace, .presence, .recoveryBreak, .committedBreak, .lock:
            return nil
        }
    }

    /// The screen has room for the panel right of the running view, which keeps its
    /// place under the notch. Where it has not, the notice takes the island as before.
    public static func fits(_ s: ScreenInfo, focused: Double) -> Bool {
        IslandLayout.centerX(s) + focused / 2 + panelWidth + margin <= s.frame.maxX
    }

    /// The moment the island's main view draws: the running view while a rest notice
    /// or the finish question stands beside it.
    public static func base(_ p: StripPayload?, fits: Bool) -> IslandMoment {
        let m = IslandMoment(p)
        guard fits, m == .nudge || m == .finish, let i = p?.flow?.interval, i.end == nil else { return m }
        return .running
    }
}

/// Rest's mark, a cup (backlog 104): it fills as rest comes due and is full at the
/// strong threshold, when the notice comes; past that, steam rises from it. Beside the
/// notch it stands right of the face the setting shows from half full on, so the
/// notice does not come out of nowhere, or alone through the whole interval where the
/// setting asks for it.
public enum RestMarkPlan {
    /// The share of the strong threshold from which the cup shows beside the face: 10 of 20 minutes.
    public static let showShare: Double = 0.5

    /// How full the cup is: the rest due over the strong threshold; above 1 past it.
    public static func level(_ r: Flow.Rest) -> Double { r.strongS > 0 ? max(0, r.dueS / r.strongS) : 0 }

    /// The cup stands right of the face: an interval runs, the face is not the cup
    /// itself, and the cup is half full or more.
    public static func besideFace(_ f: Flow, face: CompactFace) -> Bool {
        guard face != .rest, let i = f.interval, i.end == nil else { return false }
        return level(f.rest) >= showShare
    }

    /// The wisps of steam over a cup past full: one from a fifth over (24 of 20 minutes), two from a half over (30).
    public static func wisps(_ level: Double) -> Int { level >= 1.5 ? 2 : level >= 1.2 ? 1 : 0 }
}

/// An interval with no box has just reached its target (backlog 143): the closed
/// island's row for a few seconds, with a sound. A signal, not a notice: it tells and
/// leaves, and the interval runs on.
public struct TargetMoment: Sendable, Equatable {
    /// The interval it belongs to, and its planned length.
    public var interval: Int
    public var plannedS: Double

    public init(interval: Int, plannedS: Double) {
        self.interval = interval
        self.plannedS = plannedS
    }
}

public enum TargetPlan {
    /// How long the row stays (Tim's choice 18); it stays longer while the pointer is on it.
    public static let showS: Double = 10
    /// A payload this long after the target is too late for the signal: the Mac slept,
    /// or the app came up in the middle of an interval already past its target.
    public static let lateS: Double = 30

    /// The target reached between two payloads of the same Day: an interval with no box,
    /// still running, that was before its target in the old one and is at or past it
    /// in the new one. A Timebox has no such moment (its end is "Timebox done"), and
    /// neither has a question, a wrap-up, or the finish.
    public static func reached(from old: StripPayload?, to new: StripPayload?) -> TargetMoment? {
        guard let old, let new, old.day?.id == new.day?.id, let a = old.flow?.interval, let f = new.flow, let b = f.interval,
              a.id == b.id, b.mode == .sprint, b.end == nil, f.moment == .running || f.moment == .nudge else { return nil }
        // The target as it stands now: a plan changed in between is judged by the new one.
        let target = b.start + b.plannedS
        guard old.now < target, new.now >= target, new.now - target <= lateS else { return nil }
        return TargetMoment(interval: b.id, plannedS: b.plannedS)
    }

    /// A Timebox reaching its limit between two payloads of the same Day: the old one
    /// was not in its grace, the new one is (backlog 157). The island opens for "Timebox
    /// done" either way; this is the cue for the same sound a target plays, for when
    /// nobody is looking at the top of the screen. A grace first seen without an old
    /// payload (the app came up during it) gets no sound.
    public static func timeboxReached(from old: StripPayload?, to new: StripPayload?) -> Int? {
        guard let old, let new, old.day?.id == new.day?.id, let f = new.flow, f.moment == .grace,
              let b = f.interval, b.mode == .timebox else { return nil }
        if old.flow?.moment == .grace, old.flow?.interval?.id == b.id { return nil }
        return b.id
    }

    /// The row still belongs to what the payload shows: the same interval, running.
    public static func holds(_ m: TargetMoment, in p: StripPayload?) -> Bool {
        guard let f = p?.flow, let i = f.interval else { return false }
        return i.id == m.interval && i.end == nil && i.mode == .sprint && (f.moment == .running || f.moment == .nudge)
    }
}

/// Past its target, an interval's line leaves the closed island (backlog 111). The
/// island's width stands for the plan; the time over runs on outside, to the right, at
/// the same scale, as far as the screen's edge. There it folds: the scale shrinks so
/// the whole time over still fits, and a notch marks each plan's length.
public struct OverLine: Sendable, Equatable {
    /// The planned length and the time past it, in seconds.
    public var plannedS: Double
    public var overS: Double
    /// The island's width, which is the plan's length, and the room right of it.
    public var islandWidth: Double
    public var room: Double

    public init(plannedS: Double, overS: Double, islandWidth: Double, room: Double) {
        self.plannedS = max(1, plannedS)
        self.overS = max(0, overS)
        self.islandWidth = islandWidth
        self.room = max(0, room)
    }

    /// The line outside the island at the island's own scale.
    private var natural: Double { overS / plannedS * islandWidth }
    /// It has reached the screen's edge and changed its scale to fit.
    public var folded: Bool { natural > room }
    public var length: Double { min(natural, room) }
    /// Points per second outside the island.
    public var scale: Double { folded ? room / max(1, overS) : islandWidth / plannedS }

    /// Where an instant `seconds` past the target sits, from the island's edge.
    public func x(_ seconds: Double) -> Double { min(length, max(0, seconds) * scale) }

    /// Once folded: where each whole plan's length over falls.
    public var notches: [Double] {
        guard folded else { return [] }
        var out: [Double] = []
        var n = 1.0
        while n * plannedS < overS, out.count < 60 {
            out.append(n * plannedS * scale)
            n += 1
        }
        return out
    }

    /// What stays out while the line is pulled back near the pointer or under an open island.
    public static let stub: Double = 4
    /// How tall the sleeve is that the line runs on, under the menu bar.
    public static let sleeve: Double = 10

    /// The interval's line leaves the island: a running interval with no box, past its target.
    public static func applies(_ i: Flow.IntervalNow?, now: Double) -> Bool {
        guard let i, i.mode == .sprint, i.end == nil else { return false }
        return now - i.start > i.plannedS
    }
}
