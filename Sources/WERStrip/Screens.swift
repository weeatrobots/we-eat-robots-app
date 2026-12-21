import Foundation
import Observation
import WERCore

/// What covers every screen right now, decided from the payload alone, so a
/// restarted app shows the same thing.
public struct CoverState: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case none, breakCover, recoveryCover, lock }

    public var kind: Kind
    public var title: String
    public var subtitle: String
    /// The big countdown and its caption ("9:40", "of 10:00"; "12:41", "until unlock").
    public var countdown: String?
    public var caption: String?
    /// The day's two numbers on the lock: active today, minutes past the finish.
    public var figures: [(value: String, label: String)]
    /// What the one control says and does.
    public var action: String?
    /// Seconds the control must be held (a strict break's friction); 0 is a click.
    public var holdS: Double
    /// The lines under the control.
    public var footer: [String]

    public static func == (a: CoverState, b: CoverState) -> Bool {
        a.kind == b.kind && a.title == b.title && a.subtitle == b.subtitle && a.countdown == b.countdown
            && a.caption == b.caption && a.action == b.action && a.holdS == b.holdS && a.footer == b.footer
            && a.figures.map(\.value) == b.figures.map(\.value) && a.figures.map(\.label) == b.figures.map(\.label)
    }

    public static let none = CoverState(kind: .none, title: "", subtitle: "", countdown: nil, caption: nil, figures: [],
                                        action: nil, holdS: 0, footer: [])
}

/// How a cover holds the Mac: `dev` (always escapable, nothing system-wide) or
/// `full` (the concept's cover; needs Tim's go before it is used).
public struct CoverHold: Sendable, Equatable {
    public var hideDock: Bool
    public var hideMenuBar: Bool
    public var disableProcessSwitching: Bool
    /// Never set: Force Quit always works.
    public var disableForceQuit: Bool
    /// Escape hides the cover for this run of the app; the stored state is untouched.
    public var escapeHides: Bool

    /// A committed break holds nothing system-wide and Escape does not hide it: its
    /// one exit is the way out on the cover.
    public static let committedBreak = CoverHold(hideDock: false, hideMenuBar: false, disableProcessSwitching: false,
                                                 disableForceQuit: false, escapeHides: false)

    public static func of(enforcement: String) -> CoverHold {
        enforcement == "full"
            ? CoverHold(hideDock: true, hideMenuBar: true, disableProcessSwitching: true, disableForceQuit: false, escapeHides: false)
            : CoverHold(hideDock: false, hideMenuBar: false, disableProcessSwitching: false, disableForceQuit: false, escapeHides: true)
    }
}

/// The cover's decisions that do not depend on drawing, kept pure so the controller's
/// behaviour is tested without putting a cover on a screen.
public enum CoverPlan {
    public enum Escape: Sendable, Equatable {
        /// Dev enforcement: hide the covers for a while; the stored break or lock is untouched.
        case hide
        /// Full enforcement on the lock with a wait running: cancel the wait, keep the lock.
        case cancelWait
        case none
    }

    /// Escape never ends or hides a committed break: its one exit is the way out. On
    /// the lock, Escape hides under dev enforcement; under full enforcement it cancels
    /// a pending unlock (A3 screen 12) and does nothing else.
    public static func escape(kind: CoverState.Kind, hold: CoverHold, unlockPending: Bool) -> Escape {
        guard kind == .lock else { return .none }
        if hold.escapeHides { return .hide }
        return kind == .lock && unlockPending ? .cancelWait : .none
    }

    // MARK: The recovery break's cover

    /// What the app itself saw on the recovery break's cover: the last key or click that
    /// reached it, and Continue break pressed on it. The cover asks on these with no
    /// answer from the collector.
    public struct RecoveryInput: Sendable, Equatable {
        public var id: Int
        public var lastInput: Double?
        public var continuedAt: Double?

        public init(id: Int, lastInput: Double? = nil, continuedAt: Double? = nil) {
            self.id = id; self.lastInput = lastInput; self.continuedAt = continuedAt
        }
    }

    /// "End your break?" is up when the collector raised it, or when a key or click
    /// reached the cover of this break, by the collector's own rule: later than five
    /// seconds after the start, and later than three after Continue break.
    public static func recoveryAsks(collectorAsks: Bool, breakId: Int, start: Double, seen: RecoveryInput?) -> Bool {
        if collectorAsks { return true }
        guard let seen, seen.id == breakId else { return false }
        return Rhythm.endAsk(start: start, continueAt: seen.continuedAt, lastInput: seen.lastInput)
    }

    public enum RecoveryKey: Sendable, Equatable { case escape, enter, other }
    public enum RecoveryStep: Sendable, Equatable { case ask, endBreak, continueBreak }

    /// A key on the recovery break's cover. With the question up, Escape ends the break
    /// and Return continues it; every other key, and any key before the question, counts
    /// as input that asks.
    public static func recoveryKey(_ key: RecoveryKey, asking: Bool) -> RecoveryStep {
        guard asking else { return .ask }
        switch key {
        case .escape: return .endBreak
        case .enter: return .continueBreak
        case .other: return .ask
        }
    }

    /// A break's cover comes down at its planned end by the app's own clock, with
    /// `slack` seconds for the collector to end the break first. A break with nothing
    /// due has no planned end.
    public static func pastPlannedEnd(start: Double, plannedEnd: Double, now: Double, slack: Double = 2) -> Bool {
        plannedEnd - start >= 1 && now >= plannedEnd + slack
    }

    /// The covers are rebuilt when what they show changes or how they hold changes,
    /// so a change of enforcement in either direction restores or applies the
    /// system-wide options.
    public static func needsRebuild(shown: (CoverState.Kind, CoverHold?), wanted: (CoverState.Kind, CoverHold)) -> Bool {
        if shown.0 != wanted.0 { return true }
        return wanted.0 != .none && shown.1 != wanted.1
    }

    /// What every cover says about the collector when its state may be out of date: the
    /// last error, and the age of the state shown. Nil while the state is fresh and
    /// nothing failed. The cover stays as it was; nothing is unlocked or ended.
    public static func notice(problem: String?, payloadAt: Double?, now: Double, staleAfter: Double = 3) -> String? {
        var parts: [String] = []
        if let problem { parts.append(problem) }
        if let at = payloadAt, now - at > staleAfter {
            parts.append("showing the state from \(Int((now - at).rounded())) s ago")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

public enum Screens {
    static func clock(_ t: Double, tz: String?, seconds: Bool = false) -> String {
        let f = DateFormatter()
        f.dateFormat = seconds ? "HH:mm:ss" : "HH:mm"
        f.timeZone = tz.flatMap(TimeZone.init(identifier:)) ?? .current
        return f.string(from: Date(timeIntervalSince1970: t))
    }

    static func words(_ n: Int) -> String {
        ["no", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
         "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty"]
            .indices.contains(n) ? ["no", "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine", "Ten",
                                    "Eleven", "Twelve", "Thirteen", "Fourteen", "Fifteen", "Sixteen", "Seventeen",
                                    "Eighteen", "Nineteen", "Twenty"][n] : "\(n)"
    }

    static func ordinal(_ n: Int) -> String {
        let suffix = (11...13).contains(n % 100) ? "th" : [1: "st", 2: "nd", 3: "rd"][n % 10] ?? "th"
        return "\(n)\(suffix)"
    }

    /// The lock (a hard stop at its finish) wins over a break. Both kinds of break
    /// cover the screens: the committed one holds, the recovery one asks on input.
    public static func cover(_ p: StripPayload) -> CoverState {
        let tz = p.day?.tz
        if let s = p.stop, s.locked {
            var c = CoverState.none
            c.kind = .lock
            c.title = "That's the day."
            let release = p.day.map { clock($0.releaseAt, tz: tz) } ?? "06:00"
            let since = s.lockedSpans.last?.start ?? s.lockAt ?? s.finish
            let intervals = p.flow?.today.intervals ?? 0
            c.figures = [("\(intervals)", intervals == 1 ? "interval" : "intervals"),
                         (FlowFmt.short(p.flow?.today.screenS ?? p.totals.activeS), "at the screen"),
                         ("locked since", since.map { clock($0, tz: tz) } ?? "the finish")]
            let lifts = "Opens at \(release)"
            if let w = s.pending.first(where: { $0.kind == "unlock" }) {
                c.countdown = FlowFmt.left(w.appliesAt - p.now)
                c.caption = "until unlock"
                c.action = "Unlocking…"
                c.footer = [lifts] + (p.settings.enforcement == "full" ? ["Escape cancels"] : [])
            } else {
                c.action = "Unlock"
                c.footer = [lifts]
            }
            return c
        }
        // The committed break covers every screen and holds, unless Skydive needs them:
        // then the island counts it down and the hand at the Mac breaks it.
        if let flow = p.flow, flow.moment == .committedBreak, let b = flow.breakNow, b.uncovered != true {
            var c = CoverState.none
            c.kind = .breakCover
            c.countdown = FlowFmt.left(b.plannedEnd - p.now)
            c.action = b.wayOut ? "Way out" : nil
            c.holdS = 2
            return c
        }
        // A break that is not committed leaves the screens to Skydive the same way.
        if let flow = p.flow, flow.moment == .recoveryBreak, let b = flow.breakNow, b.uncovered != true {
            var c = CoverState.none
            c.kind = .recoveryCover
            let open = b.plannedEnd <= b.start + 0.5
            c.title = b.endAsk ? "End your break?" : ""
            c.countdown = open ? FlowFmt.elapsed(p.now - b.start) : FlowFmt.left(b.plannedEnd - p.now)
            c.action = "End break"
            return c
        }
        return .none
    }
}

/// The review on screen: its Day and the run picked in it. The picker writes it and
/// Enter and Escape read it, so the answer is recorded for the run shown, on its Day.
@Observable
public final class ReviewSelection: @unchecked Sendable {
    public var day: String
    public var run: Int

    public init(day: String, run: Int) {
        self.day = day
        self.run = run
    }

    public func request(kept: Bool) -> [String: Any] {
        ["cmd": "review", "run": run, "outcome": kept ? "kept" : "skipped", "day": day]
    }
}
