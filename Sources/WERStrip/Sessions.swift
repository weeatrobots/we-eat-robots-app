import Foundation
import WERCore

// Sessions first (docs/plans/2026-11-20-sessions-first-proposal.md): the pure rules the
// screens follow when a Day counts in sessions. Kept apart from the views so each is
// tested without one.

extension Flow {
    /// The Day counts in sessions: the screens show sessions, groups and the stack.
    public var countsSessions: Bool { unit == "sessions" }
}

/// The sessions and groups of the Day's list, as Preparation and the Today window show them.
public enum SessionList {
    /// A row that is a session (a manual one included) or a group, not a meeting or a
    /// coordination activity from before those rules were retired (backlog 141).
    public static func isUnit(_ r: Flow.TaskRow) -> Bool { r.unit == "session" || r.unit == "group" }

    /// When the row was last in front: the end of its last span, else when it joined.
    public static func lastWorked(_ r: Flow.TaskRow) -> Double { r.spans.map(\.end).max() ?? r.joinedAt ?? 0 }

    /// Today's open sessions and groups, the one last worked in on top.
    public static func open(_ f: Flow) -> [Flow.TaskRow] {
        f.tasks.enumerated().filter { isUnit($0.element) && $0.element.closedAt == nil }
            .sorted { a, b in
                let la = lastWorked(a.element), lb = lastWorked(b.element)
                return la != lb ? la > lb : a.offset < b.offset
            }
            .map(\.element)
    }

    /// Today's closed sessions and groups, in the order they closed.
    public static func closed(_ f: Flow) -> [Flow.TaskRow] {
        f.tasks.filter { isUnit($0) && $0.closedAt != nil }.sorted { ($0.closedAt ?? 0) < ($1.closedAt ?? 0) }
    }

    /// The sessions and groups in the order they joined the Day.
    public static func joinedOrder(_ f: Flow) -> [Flow.TaskRow] {
        f.tasks.enumerated().filter { isUnit($0.element) }
            .sorted { a, b in
                let ja = a.element.joinedAt ?? .infinity, jb = b.element.joinedAt ?? .infinity
                return ja != jb ? ja < jb : a.offset < b.offset
            }
            .map(\.element)
    }

    /// The rows that are no unit: old coordination activities and other blocks.
    public static func others(_ f: Flow) -> [Flow.TaskRow] {
        f.tasks.filter { $0.unit == "coordination" || $0.unit == "other" }
    }

    /// A group's sessions that joined the Day's list.
    public static func joinedMembers(_ r: Flow.TaskRow) -> [Flow.Member] { r.members.filter { $0.joinedAt != nil } }

    /// The app a row shows: its own, else its first session's.
    public static func app(_ r: Flow.TaskRow) -> String? { r.app ?? r.members.first(where: { $0.app != nil })?.app }

    /// The names "No session yet" offers: an old coordination activity of today, then
    /// the names used before that hold no session, each once. Picked, a name starts a
    /// manual session; today's manual sessions stand in WIP.
    public static func manualNames(_ f: Flow) -> [String] {
        var seen = Set(f.tasks.filter(isUnit).map { TaskSearch.fold($0.name) }), out: [String] = []
        let names = f.tasks.filter { $0.unit == "coordination" }.map(\.name)
            + (f.earlier ?? []).filter { $0.kind == "named" && $0.members == 0 }.map(\.name)
        for n in names where seen.insert(TaskSearch.fold(n)).inserted { out.append(n) }
        return out
    }

    /// What a drag in the list picks up.
    public enum Dragged: Sendable, Equatable {
        /// A session row of its own (`line`), or a session inside the group `group`.
        case session(String, line: String?, group: String?)
        /// A group, by its line.
        case group(String)
    }

    /// What a drop does: the command it sends, or nothing.
    public enum Drop: Sendable, Equatable {
        case none
        /// `group add`: the session joins the session or group on `onto`.
        case add(session: String, onto: String)
        /// `group join`: the group on `line` joins the group on `onto`.
        case join(line: String, onto: String)
        /// `group remove`: the session leaves its group.
        case remove(session: String)
    }

    /// A session dropped on another session or a group makes or grows a group; a group
    /// dropped on a group joins them; a session dragged out of its group leaves it.
    /// `target` is the row under the pointer (its line, and whether it is a group); nil
    /// is the list outside any row.
    public static func drop(_ d: Dragged, onto target: (line: String, group: Bool)?) -> Drop {
        switch d {
        case .session(let s, let line, let group):
            guard let t = target else { return group != nil ? .remove(session: s) : .none }
            if t.line == line || t.line == group { return .none }
            return .add(session: s, onto: t.line)
        case .group(let g):
            guard let t = target, t.group, t.line != g else { return .none }
            return .join(line: g, onto: t.line)
        }
    }
}

/// What Preparation's field finds under the sessions unit: today's sessions, manual
/// sessions and groups, the sessions inside today's groups, every session of the last two weeks, the groups by name, the
/// manual sessions used before, and last the typed text as a new manual session.
public enum SessionSearch {
    public static func matches(_ query: String, flow: Flow, now: Double, tz: String?, limit: Int = 7) -> [TaskSearch.Row] {
        let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let q = TaskSearch.fold(typed)
        guard !q.isEmpty else { return [] }
        var candidates: [(row: TaskSearch.Row, recency: Double)] = []
        for t in flow.tasks {
            let time = FlowFmt.short(t.totalS)
            if SessionList.isUnit(t) {
                candidates.append((TaskSearch.Row(target: .line(t.id, done: false), kind: "session", name: t.name,
                                                  note: t.closedAt == nil ? "today · \(time)" : "closed · \(time)", id: t.id,
                                                  app: SessionList.app(t)), SessionList.lastWorked(t)))
                // A group's sessions are found by their own names; an interval on one runs on
                // its group, which the note names (backlog 172).
                if t.unit == "group" {
                    for m in t.members where !m.title.isEmpty {
                        candidates.append((TaskSearch.Row(target: .line(t.id, done: false), kind: "session", name: m.title,
                                                          note: "in \(t.name)", id: "chat/\(m.session)", app: m.app),
                                           m.joinedAt ?? t.joinedAt ?? 0))
                    }
                }
            } else if t.unit == "coordination" {
                candidates.append((TaskSearch.Row(target: .line(t.id, done: false), kind: "manual", name: t.name,
                                                  note: "today · \(time)", id: t.id), t.spans.last?.end ?? flow.today.dayStart))
            }
        }
        for e in flow.earlier ?? [] {
            let day = TaskSearch.dayNote(e.at, now: now, tz: tz)
            if e.kind == "session", let s = e.session {
                candidates.append((TaskSearch.Row(target: .session(s), kind: "session", name: e.name, note: day, id: "chat/\(s)",
                                                  app: e.app), e.at))
            } else if e.kind == "named", let m = e.members, m >= 2 {
                candidates.append((TaskSearch.Row(target: .task(e.name), kind: "session", name: e.name, note: "\(m) sessions · \(day)",
                                                  id: "earlier/\(e.name)"), e.at))
            } else if e.kind == "named", e.members == 0 {
                candidates.append((TaskSearch.Row(target: .task(e.name), kind: "manual", name: e.name, note: day,
                                                  id: "earlier/\(e.name)"), e.at))
            }
        }
        let starts = candidates.filter { TaskSearch.fold($0.row.name).hasPrefix(q) }.sorted { $0.recency > $1.recency }
        let holds = candidates.filter { !TaskSearch.fold($0.row.name).hasPrefix(q) && TaskSearch.fold($0.row.name).contains(q) }
            .sorted { $0.recency > $1.recency }
        var rows = (starts + holds).prefix(limit).map(\.row)
        if !candidates.contains(where: { $0.row.kind == "manual" && TaskSearch.fold($0.row.name) == q }) {
            rows.append(TaskSearch.Row(target: .new(typed), kind: "new", name: "New manual session: \(typed)", note: "", id: "new"))
        }
        return rows
    }
}

/// The share of an interval's time on its focus, in whole percent; nil before any time.
public enum IntervalFigures {
    public static func share(_ i: Flow.IntervalNow) -> Int? {
        let total = i.onTaskS + i.elsewhereS
        return total > 0 ? percent(i.onTaskS / total) : nil
    }

    /// A share of 0 to 1 in whole percent. A share under 1 that rounds to 100 reads 99,
    /// so a glance is never invisible in the figure (backlog 117).
    public static func percent(_ share: Double) -> Int {
        let p = Int((min(1, max(0, share)) * 100).rounded())
        return p == 100 && share < 1 ? 99 : p
    }

    /// The interval's glances: looks at another session under `Ledger.glanceS`, in order.
    public static func glances(_ i: Flow.IntervalNow) -> [Flow.Segment] { i.segments.filter { $0.kind == .glance } }
}

/// The interval the collapsed island offers on a session that just joined the list.
public enum OfferPlan {
    /// The offer the collapsed island shows for a payload: with no interval running, at
    /// Home or while rest is due, on a Day that is not stopped, until it folds back.
    public static func shown(_ p: StripPayload?) -> Flow.Offer? {
        guard let p, let f = p.flow, f.countsSessions, let o = f.offer, f.moment == .home || f.moment == .nudge,
              f.interval.map({ $0.end != nil }) ?? true, f.homeVariant != .done, p.now < o.until else { return nil }
        return o
    }

    /// The offer's mode, length and whether its choice is open, as the person has set
    /// them; a new offer starts from its own mode and length.
    public struct Choice: Sendable, Equatable {
        /// The offer this belongs to, by when its session joined.
        public var at: Double
        public var mode: Flow.Mode
        public var minutes: Double
        public var open: Bool

        public init(at: Double, mode: Flow.Mode, minutes: Double, open: Bool = false) {
            self.at = at; self.mode = mode; self.minutes = minutes; self.open = open
        }

        public static func of(_ offer: Flow.Offer, kept: Choice?) -> Choice {
            if let kept, kept.at == offer.at { return kept }
            return Choice(at: offer.at, mode: offer.mode, minutes: max(1, (offer.plannedS / 60).rounded()))
        }

        /// The next shorter or longer preset, as Preparation's keys step it.
        public func stepped(_ offer: Flow.Offer, up: Bool) -> Choice {
            var c = self
            c.minutes = (LengthStep.step(minutes * 60, presetsS: offer.presetsS, up: up) / 60).rounded()
            return c
        }
    }
}

/// Where the global keys go. While the offer shows, Control-Option-S starts it and the
/// length keys step its length; otherwise they do what they did before.
public enum ShortcutRoute {
    public enum Interval: Sendable, Equatable { case startOffer, usual }
    public enum Length: Sendable, Equatable { case offer, preparation, runningEnd, none }

    public static func interval(offerShown: Bool, islandOpen: Bool) -> Interval {
        offerShown && !islandOpen ? .startOffer : .usual
    }

    /// `endDraft`: a running interval's end is being set on its line (backlog 140), so
    /// the keys step its handle from stop to stop.
    public static func length(offerShown: Bool, islandOpen: Bool, preparationOpen: Bool, endDraft: Bool = false) -> Length {
        if offerShown && !islandOpen { return .offer }
        if islandOpen && preparationOpen { return .preparation }
        return islandOpen && endDraft ? .runningEnd : .none
    }
}
