import Foundation

/// How rest is earned and when it is called for, under the interval model
/// (docs/plans/2026-11-15-we-eat-robots-v1.md, "Engine rules"). The accounting values
/// freeze with a Day's policy; the grace length and the way out are preferences and
/// are read live from `settings.json`, never from a Day's frozen copy.
public struct RestPolicy: Sendable, Equatable, Codable {
    /// Screen seconds per rest second.
    public var ratio: Double = 5
    /// The screen time whose rest is the strong threshold (100 minutes).
    public var strongWorkS: Double = 6000
    /// The balance added between repeated nudges.
    public var stepS: Double = 600
    /// Live: a Timebox's wrap-up time at its limit.
    public var graceS: Double = 45
    /// Live: a committed break's cover offers the way out.
    public var wayOut = true

    /// The balance at which the nudge turns strong.
    public var strongS: Double { strongWorkS / ratio }

    enum CodingKeys: String, CodingKey {
        case ratio
        case strongWorkS = "strong_work_s", stepS = "step_s", graceS = "grace_s", wayOut = "way_out"
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var p = RestPolicy()
        p.ratio = try c.decodeIfPresent(Double.self, forKey: .ratio) ?? p.ratio
        p.strongWorkS = try c.decodeIfPresent(Double.self, forKey: .strongWorkS) ?? p.strongWorkS
        p.stepS = try c.decodeIfPresent(Double.self, forKey: .stepS) ?? p.stepS
        p.graceS = try c.decodeIfPresent(Double.self, forKey: .graceS) ?? p.graceS
        p.wayOut = try c.decodeIfPresent(Bool.self, forKey: .wayOut) ?? p.wayOut
        self = p
    }

    func validate() throws {
        func fail(_ m: String) throws -> Never { throw DayPolicy.InvalidPolicy(description: "policy: rest: \(m)") }
        for (n, v) in [("ratio", ratio), ("strong_work_s", strongWorkS), ("step_s", stepS)] where !(v.isFinite && v > 0) {
            try fail("\(n) must be a positive number")
        }
        if !(graceS.isFinite && graceS >= 0 && graceS <= 600) { try fail("grace_s must be 0 to 600 seconds") }
    }
}

/// The interval model's pure rules: no store, no clock.
public enum Rhythm {
    /// A stretch without input of the present threshold or more: from the last input
    /// before it to the first after it, or to the window's end while it lasts.
    public struct Gap: Sendable, Equatable {
        public var span: Span
        /// New input has ended it.
        public var ended: Bool

        public init(span: Span, ended: Bool) { self.span = span; self.ended = ended }

        /// Stable once the gap exists: its start in milliseconds.
        public var id: String { String(Int((span.start * 1000).rounded())) }
    }

    /// The answer to a gap's presence question.
    public struct Answer: Sendable, Equatable {
        public var gapStart: Double
        public var gapEnd: Double
        /// "Still here"; otherwise "left at `leftAt`".
        public var here: Bool
        public var leftAt: Double?

        public init(gapStart: Double, gapEnd: Double, here: Bool, leftAt: Double? = nil) {
            self.gapStart = gapStart; self.gapEnd = gapEnd; self.here = here; self.leftAt = leftAt
        }
    }

    public struct Input: Sendable {
        /// The Day's open to now (or to its release).
        public var window: Span
        /// Input as the sampler stored it; a span can be a single instant.
        public var input: [Span]
        public var key: [Span]
        public var wakes: [Double]
        /// The screen lock, display sleep and the hard stop's lock.
        public var blocked: [Span]
        public var breaks: [Span]
        /// The running interval, from its start to the window's end.
        public var running: Span?
        public var answers: [Answer]
        public var presentS: Double
        /// Some app running the microphone: presence like input, for screen time and
        /// gaps only. It is no input for the questions and break ends that wait on one.
        public var mic: [Span]
        /// The meetings as they ran (start to end, or to the instant one ended early):
        /// screen time in full, at the computer or not (backlog 115).
        public var meetings: [Span]

        public init(window: Span, input: [Span], key: [Span] = [], wakes: [Double] = [], blocked: [Span] = [],
                    breaks: [Span] = [], running: Span? = nil, answers: [Answer] = [], presentS: Double = 120,
                    mic: [Span] = [], meetings: [Span] = []) {
            self.window = window; self.input = input; self.key = key; self.wakes = wakes; self.blocked = blocked
            self.breaks = breaks; self.running = running; self.answers = answers; self.presentS = presentS
            self.mic = mic; self.meetings = meetings
        }
    }

    public struct Spans: Sendable, Equatable {
        /// Time at the computer: it earns rest.
        public var screen: SpanSet
        /// Unanswered gaps inside the running interval: they neither earn nor repay.
        public var pending: SpanSet
        /// Breaks and everything else in the window: it repays.
        public var rest: SpanSet
        public var gaps: [Gap]
        /// The unanswered gaps that overlap the running interval, in time order.
        public var unanswered: [Gap]
        /// The input that counts (pointer input between a wake and its first key is left out), in time order.
        public var inputs: [Span]

        /// The presence question: the first unanswered gap that new input has ended.
        public var question: Gap? { unanswered.first { $0.ended } }
        /// The gap still lasting at the window's end, if any.
        public var ongoing: Gap? { gaps.last.flatMap { $0.ended ? nil : $0 } }
        /// The latest instant with input. The spans are in order of their starts, so the
        /// latest end can belong to a long span that started before a later, shorter one
        /// (an interval's start counts as an input of no length).
        public var lastInput: Double? { inputs.map(\.end).max() }

        /// The first input at or after `t`.
        public func firstInput(after t: Double) -> Double? {
            for s in inputs where s.end >= t { return max(s.start, t) }
            return nil
        }
    }

    /// Screen, pending and rest spans of a window.
    ///
    /// Input spans join when the gap between them is under the threshold; a gap of the
    /// threshold or more is not screen time from the last input on. The microphone in
    /// use joins them as input does, unmasked by a wake. The window's start counts as
    /// an input (a Day opens on one), and so does its end while the last input is
    /// closer than the threshold. Gaps answered "still here" are screen time
    /// in full, gaps answered "left at T" up to T. A meeting is screen time for its
    /// whole span, through the screen lock and display sleep (a meeting away from the
    /// Mac). Breaks are never screen time, nor are the screen lock, display sleep and the
    /// hard stop's lock outside a meeting.
    public static func spans(_ i: Input) -> Spans {
        let w = i.window
        // Pointer input after a wake does not count until the first key.
        let keyStarts = i.key.map(\.start).sorted()
        let masked = i.wakes.map { wake in Span(wake, keyStarts.first { $0 >= wake } ?? .infinity) }
        var inputs: [Span] = []
        for s in i.input {
            var pieces = [Span(max(s.start, w.start - i.presentS), min(s.end, w.end))]
            if pieces[0].end < pieces[0].start { continue }
            for m in masked {
                pieces = pieces.flatMap { p -> [Span] in
                    if p.end == p.start { return m.start <= p.start && p.start < m.end ? [] : [p] }
                    guard m.end > p.start && m.start < p.end else { return [p] }
                    return [Span(p.start, min(p.end, m.start)), Span(max(p.start, m.end), p.end)].filter { $0.end > $0.start }
                }
            }
            inputs += pieces
        }
        inputs.sort { $0.start != $1.start ? $0.start < $1.start : $0.end < $1.end }
        let mic = i.mic.map { Span(max($0.start, w.start - i.presentS), min($0.end, w.end)) }.filter { $0.end >= $0.start }
        let present = (inputs + mic).sorted { $0.start != $1.start ? $0.start < $1.start : $0.end < $1.end }

        // Blocks of joined input, seeded with the window's start.
        var blocks: [Span] = [Span(w.start, w.start)]
        for s in present where s.end >= w.start {
            let start = max(s.start, w.start)
            if start - blocks[blocks.count - 1].end < i.presentS {
                blocks[blocks.count - 1].end = max(blocks[blocks.count - 1].end, s.end)
            } else {
                blocks.append(Span(start, s.end))
            }
        }
        var gaps: [Gap] = []
        for (a, b) in zip(blocks, blocks.dropFirst()) { gaps.append(Gap(span: Span(a.end, b.start), ended: true)) }
        if w.end - blocks[blocks.count - 1].end < i.presentS {
            blocks[blocks.count - 1].end = max(blocks[blocks.count - 1].end, w.end)
        } else {
            gaps.append(Gap(span: Span(blocks[blocks.count - 1].end, w.end), ended: false))
        }

        var screen = blocks
        var pending: [Span] = []
        var unanswered: [Gap] = []
        for g in gaps {
            if let a = i.answers.first(where: { abs($0.gapStart - g.span.start) < 0.5 }) {
                screen.append(Span(g.span.start, a.here ? g.span.end : min(g.span.end, max(g.span.start, a.leftAt ?? g.span.start))))
            } else if let r = i.running, g.span.end > r.start, g.span.start < r.end {
                unanswered.append(g)
                pending.append(Span(max(g.span.start, r.start), g.span.end))
            }
        }
        let breaks = SpanSet(i.breaks)
        let screenSet = SpanSet(screen).subtract(SpanSet(i.blocked)).union(SpanSet(i.meetings)).subtract(breaks).clipped(to: w)
        let pendingSet = SpanSet(pending).subtract(breaks).subtract(screenSet).clipped(to: w)
        let rest = SpanSet([w]).subtract(screenSet).subtract(pendingSet)
        return Spans(screen: screenSet, pending: pendingSet, rest: rest, gaps: gaps, unanswered: unanswered,
                     inputs: inputs.filter { $0.end >= w.start })
    }

    // MARK: Balance

    /// The balance at one instant; between two points it moves in a straight line.
    public struct Point: Sendable, Equatable {
        public var t: Double
        public var due: Double

        public init(t: Double, due: Double) { self.t = t; self.due = due }
    }

    /// The balance over a window: `+dt / ratio` on screen spans, `-dt` on rest spans,
    /// flat on pending ones, never below zero.
    public static func timeline(carry: Double, spans: Spans, window: Span, ratio: Double) -> [Point] {
        var segments: [(span: Span, earns: Bool)] = spans.screen.spans.map { ($0, true) } + spans.rest.spans.map { ($0, false) }
        segments.sort { $0.span.start < $1.span.start }
        var due = max(0, carry)
        var points = [Point(t: window.start, due: due)]
        func add(_ t: Double) { if t > points[points.count - 1].t { points.append(Point(t: t, due: due)) } }
        for s in segments {
            add(s.span.start)
            if s.earns {
                due += s.span.length / ratio
            } else if due >= s.span.length {
                due -= s.span.length
            } else {
                let zeroAt = s.span.start + due
                due = 0
                add(zeroAt)
            }
            add(s.span.end)
        }
        add(window.end)
        return points
    }

    /// The balance at `t`, read off a timeline.
    public static func due(_ points: [Point], at t: Double) -> Double {
        guard let first = points.first, let last = points.last else { return 0 }
        if t <= first.t { return first.due }
        if t >= last.t { return last.due }
        var lo = 0, hi = points.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if points[mid].t <= t { lo = mid } else { hi = mid }
        }
        let a = points[lo], b = points[hi]
        guard b.t > a.t else { return b.due }
        return a.due + (b.due - a.due) * (t - a.t) / (b.t - a.t)
    }

    /// What a Day opens with: the previous Day's closing balance less the time between
    /// its last instant and the new Day's open.
    public static func carry(closing: Double, closedAt: Double, opensAt: Double) -> Double {
        max(0, closing - max(0, opensAt - closedAt))
    }

    // MARK: Nudge

    /// A Keep going: when, and the balance it was given at.
    public struct NudgeAnswer: Sendable, Equatable {
        public var at: Double
        public var dueS: Double

        public init(at: Double, dueS: Double) { self.at = at; self.dueS = dueS }
    }

    /// The balance at which the nudge is raised: the strong threshold, or the balance
    /// of the last Keep going plus the step. A balance back under the threshold after
    /// an answer voids it.
    public static func nudgeLevel(points: [Point], answers: [NudgeAnswer], strongS: Double, stepS: Double) -> Double {
        let lastUnder = points.last { $0.due < strongS }?.t ?? -.infinity
        guard let a = answers.filter({ $0.at >= lastUnder }).max(by: { $0.at < $1.at }) else { return strongS }
        return max(strongS, a.dueS + stepS)
    }

    // MARK: Presence

    /// The bounds of "I left at": the gap's start, and one minute before its end.
    public static func leftBounds(_ gap: Gap) -> (earliest: Double, latest: Double) {
        (gap.span.start, max(gap.span.start, gap.span.end - 60))
    }

    // MARK: A closed lid

    /// How long a lid close, sleep, or screen lock lasts before it ends the interval; a
    /// return within it carries on as if nothing happened (backlog 073).
    public static let lidGraceS: Double = 30
    /// Pieces of one closing (a lock, the sleep, the lock screen after the wake) lie a
    /// sample or two apart: closer than this, they are one.
    static let lidJoinS: Double = 3.5

    /// Where a running interval ends because the lid closed, the Mac slept, or the
    /// screen locked (backlog 073): the first such stretch after the interval's start
    /// that has lasted `graceS` by `now` ends it at the stretch's start. A stretch that
    /// comes after a presence gap (a lock macOS makes by itself after idle time) ends it
    /// at the last presence before the gap instead, as a departure does. `blocks` are
    /// the lock, display sleep, and system sleep spans; `screen` is the screen time.
    public static func lidDeparture(start: Double, now: Double, blocks: [Span], screen: SpanSet, presentS: Double,
                                    graceS: Double = lidGraceS) -> Double? {
        var joined: [Span] = []
        for b in blocks.sorted(by: { $0.start < $1.start }) where b.end > b.start {
            if let last = joined.last, b.start - last.end < lidJoinS {
                joined[joined.count - 1].end = max(last.end, b.end)
            } else {
                joined.append(b)
            }
        }
        for b in joined where b.end > start {
            let from = max(b.start, start)
            guard min(b.end, now) - from >= graceS else { continue }
            let last = screen.spans.filter { $0.start < from }.map { min($0.end, from) }.max() ?? start
            return from - last >= presentS ? max(start, last) : from
        }
        return nil
    }

    // MARK: Timebox

    public enum TimeboxStep: Sendable, Equatable {
        case none
        /// The limit arrived: the grace runs until this instant.
        case grace(until: Double)
        /// The limit arrived during a gap: the interval ends at the last input.
        case departure(at: Double)
        /// The grace is over: the interval ends and its committed break starts.
        case end
    }

    /// What a running Timebox does at `now`. A presence question holds the limit back:
    /// the interval keeps counting until the answer.
    public static func timeboxStep(now: Double, start: Double, plannedS: Double, graceUntil: Double?, graceS: Double,
                                   ongoingGapStart: Double?, questionOpen: Bool) -> TimeboxStep {
        if let g = graceUntil { return now >= g ? .end : .none }
        let limit = start + plannedS
        guard now >= limit, !questionOpen else { return .none }
        if let gap = ongoingGapStart { return .departure(at: max(start, gap)) }
        // A limit first seen late (the collector was down, the Mac asleep) still gets its grace.
        return .grace(until: (now - limit <= 2 ? limit : now) + graceS)
    }

    // MARK: Breaks

    /// Rest beyond a break's planned end: to the first input after it, capped at one
    /// hour. An open-ended break (nothing was due) is extra in full; a break ended
    /// before its planned end has none.
    public static func extraRest(start: Double, plannedEnd: Double, end: Double?, firstInputAfterPlanned: Double?,
                                 now: Double) -> Double {
        if plannedEnd <= start + 0.5 { return min(3600, max(0, (end ?? now) - start)) }
        if let e = end, e < plannedEnd - 0.5 { return 0 }
        guard now > plannedEnd else { return 0 }
        return min(3600, max(0, (firstInputAfterPlanned ?? now) - plannedEnd))
    }

    /// A recovery break asks "End your break?" on input more than 5 s after its start;
    /// Continue clears the question for `quietAfterContinueS`, enough for the click's own
    /// follow-through (backlog 091).
    public static func endAsk(start: Double, continueAt: Double?, lastInput: Double?) -> Bool {
        guard let l = lastInput else { return false }
        return l > max(start + 5, (continueAt ?? -.infinity) + quietAfterContinueS)
    }

    /// How long Continue break keeps "End your break?" away.
    public static let quietAfterContinueS: Double = 3

    // MARK: Moment

    public struct MomentInput: Sendable {
        public var locked = false
        public var breakKind: Flow.BreakKind?
        public var question = false
        public var grace = false
        public var nudge = false
        /// A soft stop's finish has come and waits for its answer.
        public var finish = false
        /// The day is stopped.
        public var stopped = false
        public var running = false
        /// When the Day's latest interval and break ended.
        public var lastIntervalEnd: Double?
        public var lastBreakEnd: Double?
        /// The island was opened this Day.
        public var opened = false

        public init() {}
    }

    /// The one moment a payload names, first match wins, and Home's variant.
    public static func moment(_ i: MomentInput) -> (moment: Flow.Moment, variant: Flow.HomeVariant) {
        let variant: Flow.HomeVariant
        if i.stopped {
            variant = .done
        } else if let b = i.lastBreakEnd, b >= (i.lastIntervalEnd ?? -.infinity) {
            variant = .backFromBreak
        } else if i.lastIntervalEnd != nil {
            variant = .afterInterval
        } else {
            variant = i.opened ? .plain : .firstOpen
        }
        let moment: Flow.Moment
        if i.locked { moment = .lock }
        else if i.breakKind == .committed { moment = .committedBreak }
        else if i.question { moment = .presence }
        else if i.grace { moment = .grace }
        else if i.breakKind == .recovery { moment = .recoveryBreak }
        else if i.finish { moment = .finish }
        else if i.nudge { moment = .nudge }
        else if i.running { moment = .running }
        else { moment = .home }
        return (moment, variant)
    }

    // MARK: Bots

    /// The most turns in progress at once, and when that count was first reached.
    public static func peak(_ spans: [Span]) -> (count: Int, at: Double?) {
        var events: [(t: Double, d: Int)] = []
        for s in spans where s.end > s.start { events.append((s.start, 1)); events.append((s.end, -1)) }
        events.sort { $0.t != $1.t ? $0.t < $1.t : $0.d < $1.d }
        var n = 0, best = 0
        var at: Double?
        for e in events {
            n += e.d
            if n > best { best = n; at = e.t }
        }
        return (best, at)
    }
}
