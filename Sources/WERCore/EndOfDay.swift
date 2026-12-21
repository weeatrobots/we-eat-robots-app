import Foundation

/// The end-of-day stop's lengths; frozen with the Day's policy.
public struct EndOfDayPolicy: Sendable, Equatable, Codable {
    /// Proposed at the first Day, local `HH:MM`; later Days propose the previous Day's finish.
    public var defaultFinish = "18:00"
    /// The kind of the usual finish, from Settings (backlog 139): soft unless picked.
    public var defaultMode: StopMode = .soft
    /// A hard stop warns this long before the finish (concept: 10 minutes); a soft stop
    /// gives its lighter warning as long before (backlog 139).
    public var warnS: Double = 600
    /// The lock comes up this long after the finish. Zero since the loop rhythm build:
    /// a hard stop locks at the finish itself. A Day opened before it keeps the ten
    /// minutes its frozen policy names.
    public var graceS: Double = 0
    /// A Day with no finish set by hand runs on `defaultFinish`, of the kind
    /// `defaultMode` names. False is Settings' "no usual finish". A Day stored before
    /// the field existed decodes as false, so it stays without one.
    public var usualApplies = true
    /// The wait, with the lock up, before an unlock applies (about 15 minutes). Under the
    /// earlier rule a later finish and a switch to soft waited as long.
    public var waitS: Double = 900
    /// A confirmed hard stop only moves earlier, and a hard default from Settings holds
    /// only once it is confirmed that Day (backlog 149). A Day stored before the field
    /// existed decodes as false and replays as it was recorded: its loosenings waited.
    public var tightenOnly = true
    /// A hard stop confirmed no longer ago than this can be withdrawn (backlog 145).
    public var undoS: Double = 10

    enum CodingKeys: String, CodingKey {
        case defaultFinish = "default_finish", defaultMode = "default_mode", warnS = "warn_s", graceS = "grace_s"
        case waitS = "wait_s", usualApplies = "usual_applies", tightenOnly = "tighten_only", undoS = "undo_s"
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var p = EndOfDayPolicy()
        p.defaultFinish = try c.decodeIfPresent(String.self, forKey: .defaultFinish) ?? p.defaultFinish
        p.defaultMode = try c.decodeIfPresent(StopMode.self, forKey: .defaultMode) ?? p.defaultMode
        p.warnS = try c.decodeIfPresent(Double.self, forKey: .warnS) ?? p.warnS
        p.graceS = try c.decodeIfPresent(Double.self, forKey: .graceS) ?? p.graceS
        p.waitS = try c.decodeIfPresent(Double.self, forKey: .waitS) ?? p.waitS
        p.usualApplies = try c.decodeIfPresent(Bool.self, forKey: .usualApplies) ?? false
        p.tightenOnly = try c.decodeIfPresent(Bool.self, forKey: .tightenOnly) ?? false
        p.undoS = try c.decodeIfPresent(Double.self, forKey: .undoS) ?? p.undoS
        self = p
    }

    func validate() throws {
        func fail(_ m: String) throws -> Never { throw DayPolicy.InvalidPolicy(description: "policy: end_of_day: \(m)") }
        if EndOfDay.parseClock(defaultFinish) == nil { try fail("default_finish must be HH:MM") }
        for (n, v) in [("warn_s", warnS), ("grace_s", graceS), ("wait_s", waitS), ("undo_s", undoS)] where !(v.isFinite && v >= 0) {
            try fail("\(n) must be zero or more seconds")
        }
    }
}

/// The kind of a Day's finish. `noStop` is a Day whose finish was taken off by hand
/// (backlog 145): no time, no question, no lock.
public enum StopMode: String, Sendable, Codable { case soft, hard, noStop = "none" }

/// One stored end-of-day action.
public struct StopAction: Sendable, Equatable {
    public enum Kind: String, Sendable, Codable {
        /// The answer to the finish prompt at Day open.
        case set
        /// A later change of finish time or mode.
        case change
        /// An unlock asked for while the lock is up; it applies after the wait.
        case unlockRequest = "unlock_request"
        /// Cancels a pending unlock or a pending change.
        case cancel
        /// Tim's explicit Yes to "did you force-quit it?", asked on reopening after a
        /// check-in gap inside the lock: an unlock at the answer, never earlier.
        case selfReportedForceQuit = "self_reported_force_quit"
        /// More time at a soft stop's question: the finish moves to `finish`, and the move is counted.
        case more
        /// Stop for today, and Work some more, which takes it back with a new finish.
        case stopped
        case resumed
        /// The reminder to set the Day's finish is dismissed (backlog 138): the flag
        /// leaves the island's top row, and the finish stays as it is. Written until
        /// 26 November 2026, when Confirm on the finish bar took its place.
        case dismissed
        /// Withdraws a hard stop confirmed no longer than `undo_s` ago (backlog 145).
        case undo
    }

    public var at: Double
    public var kind: Kind
    public var mode: StopMode?
    public var finish: Double?
    /// The evidence beside a self-reported Force Quit: the two check-ins around the gap.
    public var note: String?

    public init(at: Double, kind: Kind, mode: StopMode? = nil, finish: Double? = nil, note: String? = nil) {
        self.at = at; self.kind = kind; self.mode = mode; self.finish = finish; self.note = note
    }
}

public struct Unlock: Sendable, Equatable, Codable {
    public var at: Double
    /// `wait` (an unlock asked for and waited out), `finish_change` (a later finish or
    /// soft mode, waited out, that lifted the lock), or `force_quit` (Tim's own Yes on
    /// reopening). A strip app that stopped unlocks nothing by itself; the lock returns
    /// with it.
    public var method: String
    public var waitedS: Double
    /// `self_report` for a Force Quit Tim confirmed; nil for unlocks the app saw happen.
    public var provenance: String?
    /// For a self-reported Force Quit: the check-ins around the gap, cause unknown.
    public var evidence: String?

    public init(at: Double, method: String, waitedS: Double, provenance: String? = nil, evidence: String? = nil) {
        self.at = at; self.method = method; self.waitedS = waitedS; self.provenance = provenance; self.evidence = evidence
    }

    enum CodingKeys: String, CodingKey { case at, method, provenance, evidence; case waitedS = "waited_s" }
}

public struct StopState: Sendable, Equatable, Codable {
    public struct Pending: Sendable, Equatable, Codable {
        public var kind: String
        public var requestedAt: Double
        public var appliesAt: Double
        public var finish: Double?
        public var mode: StopMode?

        enum CodingKeys: String, CodingKey {
            case kind, finish, mode
            case requestedAt = "requested_at", appliesAt = "applies_at"
        }
    }

    /// No finish set yet for the Day: the strip asks.
    public var needsPrompt: Bool
    public var mode: StopMode?
    public var plannedFinish: Double?
    public var finish: Double?
    public var warnAt: Double?
    public var lockAt: Double?
    /// A hard stop's warning: from `warnAt` until the lock.
    public var warning: Bool
    public var locked: Bool
    public var lockedSpans: [Span]
    public var pending: [Pending]
    public var unlocks: [Unlock]
    /// Present time after the finish.
    public var overrunS: Double
    /// Present input inside locked spans: work done while the lock was up but not on
    /// screen (the app gone, for whatever reason). Reported here only; it counts
    /// toward no line's elapsed or active time.
    public var presentWhileLockedS: Double
    /// How often the finish moved through "more time". Not part of the coded state;
    /// the island reads it from `Flow.Finish`.
    public var moved = 0
    /// When the day was stopped, while it is.
    public var stoppedAt: Double? = nil
    /// The finish is the usual one from the Day's policy; nothing set it by hand.
    public var usual = false
    /// The reminder to set the finish was dismissed today (backlog 138).
    public var dismissed = false
    /// A soft stop's last minutes, from `warn_s` before the finish until it (backlog 139).
    public var softWarning = false
    /// Until when the hard stop just confirmed can be withdrawn (backlog 145).
    public var undoUntil: Double? = nil

    enum CodingKeys: String, CodingKey {
        case mode, finish, warning, locked, pending, unlocks
        case needsPrompt = "needs_prompt", plannedFinish = "planned_finish", warnAt = "warn_at", lockAt = "lock_at"
        case lockedSpans = "locked_spans", overrunS = "overrun_s", presentWhileLockedS = "present_while_locked_s"
    }
}

public enum EndOfDay {
    /// `HH:MM` as seconds after midnight.
    public static func parseClock(_ s: String) -> Double? {
        let p = s.split(separator: ":").map { Int($0) }
        guard p.count == 2, let h = p[0], let m = p[1], (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        return Double(h * 3600 + m * 60)
    }

    /// The stop at `now`, replayed from the Day's actions; nothing else holds it, so a
    /// restart or downtime of any process brings back the same lock. A hard stop locks
    /// at its finish plus the grace and stays locked until an unlock or the Day's end; after an
    /// unlock the lock does not come back that Day unless a later finish moves past it.
    /// A confirmed hard stop only moves earlier (`tighten_only`, backlog 149): a later
    /// finish, soft mode, no stop, and more time change nothing, and the only way out
    /// of the lock is the unlock with its wait. In a Day from before that rule,
    /// loosening a hard stop waits like an unlock; tightening applies at once.
    /// `release` is the Day's release: the lock never holds at or after it, though the
    /// locked spans before it stay in the record.
    /// `present` is the Day's Present time (the lock masked); `rawPresent`, when given,
    /// is Present before the lock's mask, for the worked-while-locked figure.
    public static func state(_ actions: [StopAction], policy p: EndOfDayPolicy, now: Double, windowEnd: Double,
                             release: Double, present: SpanSet, rawPresent: SpanSet? = nil) -> StopState {
        let end = min(now, windowEnd, release)
        var mode: StopMode?, planned: Double?, finish: Double?
        var pending: [StopState.Pending] = []
        var unlocks: [Unlock] = []
        var unlockedAt: Double?
        var lockedSpans: [Span] = []
        var cursor: Double?
        var moved = 0
        var stoppedAt: Double?
        /// The hard stop last confirmed or tightened, and the state it replaced.
        var undo: (at: Double, mode: StopMode?, finish: Double?, planned: Double?)?

        func lockAt() -> Double? { mode == .hard ? finish.map { $0 + p.graceS } : nil }
        /// Closes the stretch of time up to `t` under the current state.
        func advance(to t: Double) {
            defer { cursor = max(cursor ?? t, t) }
            guard let c = cursor, t > c, let l = lockAt(), unlockedAt == nil || (l > unlockedAt!) else { return }
            let s = max(c, l)
            if t > s {
                if let last = lockedSpans.last, last.end == s { lockedSpans[lockedSpans.count - 1].end = t }
                else { lockedSpans.append(Span(s, t)) }
            }
        }
        func isLocked(_ t: Double) -> Bool {
            guard let l = lockAt(), t >= l else { return false }
            return unlockedAt.map { l > $0 } ?? true
        }
        /// Applies pending items due by `t`, in order.
        func settle(until t: Double) {
            while let i = pending.indices.min(by: { pending[$0].appliesAt < pending[$1].appliesAt }),
                  pending[i].appliesAt <= t {
                let x = pending.remove(at: i)
                advance(to: x.appliesAt)
                if x.kind == "unlock" {
                    if isLocked(x.appliesAt) {
                        unlockedAt = x.appliesAt
                        unlocks.append(Unlock(at: x.appliesAt, method: "wait", waitedS: x.appliesAt - x.requestedAt))
                    }
                } else {
                    let wasLocked = isLocked(x.appliesAt)
                    if let m = x.mode { mode = m }
                    if let f = x.finish { finish = f }
                    // A waited change that lifts the lock is an unlock, and recorded as one.
                    if wasLocked && !isLocked(x.appliesAt) {
                        unlockedAt = x.appliesAt
                        unlocks.append(Unlock(at: x.appliesAt, method: "finish_change", waitedS: x.appliesAt - x.requestedAt))
                    }
                }
            }
        }

        for a in actions.sorted(by: { $0.at < $1.at }) where a.at <= end {
            settle(until: a.at)
            advance(to: a.at)
            switch a.kind {
            case .set where p.tightenOnly, .change where p.tightenOnly:
                let newMode = a.mode ?? mode ?? .soft
                let newFinish = newMode == .noStop ? nil : (a.finish ?? finish)
                if mode == .hard {
                    // Confirmed: the kind stays, and the finish only moves earlier.
                    guard newMode == .hard, let nf = newFinish, let f = finish, nf < f else { break }
                    undo = (a.at, mode, finish, planned)
                    finish = nf
                } else {
                    guard newMode == .noStop || newFinish != nil else { break }
                    undo = newMode == .hard ? (a.at, mode, finish, planned) : nil
                    if mode == nil { planned = newFinish }
                    mode = newMode
                    finish = newFinish
                }
            case .undo:
                if p.tightenOnly, mode == .hard, let u = undo, a.at - u.at <= p.undoS, !isLocked(a.at) {
                    mode = u.mode; finish = u.finish; planned = u.planned
                    undo = nil
                }
            case .set where mode == nil:
                mode = a.mode ?? p.defaultMode
                finish = a.finish
                planned = a.finish
            case .set, .change:
                let newMode = a.mode ?? mode ?? p.defaultMode
                let newFinish = a.finish ?? finish
                let loosens = mode == .hard && (newMode == .soft || (newFinish ?? 0) > (finish ?? 0))
                if mode == nil { planned = newFinish }
                if loosens {
                    pending.removeAll { $0.kind == "change" }
                    pending.append(.init(kind: "change", requestedAt: a.at, appliesAt: a.at + p.waitS,
                                         finish: newFinish, mode: newMode))
                } else {
                    // A tightening supersedes any extension still waiting.
                    pending.removeAll { $0.kind == "change" }
                    mode = newMode
                    finish = newFinish
                }
            case .more where mode == .hard:
                // Under a confirmed hard stop more time changes nothing. In a Day from
                // before that rule it is a later finish, and waits like one.
                if !p.tightenOnly {
                    pending.removeAll { $0.kind == "change" }
                    pending.append(.init(kind: "change", requestedAt: a.at, appliesAt: a.at + p.waitS, finish: a.finish, mode: mode))
                }
            case .more:
                // A soft stop's finish moves at once, and the move is counted.
                if mode != .noStop {
                    mode = mode ?? .soft
                    if let f = a.finish { finish = f; moved += 1 }
                }
            case .stopped:
                stoppedAt = a.at
            case .resumed:
                stoppedAt = nil
                if let f = a.finish, mode != .hard {
                    finish = f
                    // After a Day with no stop was stopped, the stretch worked on ends in a soft stop.
                    if mode == .noStop { mode = .soft }
                }
            case .unlockRequest:
                if isLocked(a.at), !pending.contains(where: { $0.kind == "unlock" }) {
                    pending.append(.init(kind: "unlock", requestedAt: a.at, appliesAt: a.at + p.waitS))
                }
            case .cancel:
                pending.removeAll()
            case .dismissed:
                break
            case .selfReportedForceQuit:
                // Asked and answered until 26 November 2026 (backlog 149); a stored answer still replays.
                // Lifts the lock from the answer on, and supersedes a running unlock wait,
                // so there is one unlock, not two.
                if isLocked(a.at) {
                    unlockedAt = a.at
                    unlocks.append(Unlock(at: a.at, method: "force_quit", waitedS: 0, provenance: "self_report",
                                          evidence: a.note))
                    pending.removeAll { $0.kind == "unlock" }
                }
            }
        }
        settle(until: end)
        advance(to: end)

        let lock = lockAt()
        let locked = now < release && isLocked(end)
        let warnAt = mode == .hard ? finish.map { $0 - p.warnS } : nil
        let warning = now < release && !locked && unlockedAt == nil && warnAt.map { end >= $0 } == true && lock.map { end < $0 } == true
        let overrun = finish.map { present.clipped(to: Span($0, windowEnd)).total } ?? 0
        let softWarning = now < release && mode == .soft && stoppedAt == nil
            && finish.map { end >= $0 - p.warnS && end < $0 } == true
        var out = StopState(needsPrompt: mode == nil, mode: mode, plannedFinish: planned, finish: finish, warnAt: warnAt,
                         lockAt: lock, warning: warning, locked: locked, lockedSpans: lockedSpans, pending: pending,
                         unlocks: unlocks, overrunS: overrun,
                         presentWhileLockedS: (rawPresent ?? present).intersect(SpanSet(lockedSpans)).total,
                         moved: moved, stoppedAt: stoppedAt)
        out.dismissed = actions.contains { $0.kind == .dismissed && $0.at <= end }
        out.softWarning = softWarning
        if let u = undo, mode == .hard, !locked, end <= u.at + p.undoS { out.undoUntil = u.at + p.undoS }
        return out
    }
}
