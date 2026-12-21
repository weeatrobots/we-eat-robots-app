import Foundation
import WERCore

/// What Preparation's field finds: the tasks and chats of today, and those of earlier
/// Days the open Day has no line for. Kept pure, so the ranking is tested without a view.
public enum TaskSearch {
    public struct Row: Sendable, Equatable, Identifiable {
        /// What Start starts when the row is picked.
        public enum Target: Sendable, Equatable {
            /// A line of the open Day; `done` needs reopening first.
            case line(String, done: Bool)
            /// A task from an earlier Day, by its name.
            case task(String)
            /// A chat with no line in the open Day.
            case session(String)
            /// The typed text as a new task.
            case new(String)
        }

        public var target: Target
        /// `named`, `session`, or `new`.
        public var kind: String
        public var name: String
        /// Where the row comes from: "today · 33m", "open chat", "yesterday", "14 Nov".
        public var note: String
        public var id: String
        /// A chat's app, by bundle ID; nil for a task or when unknown.
        public var app: String?

        public init(target: Target, kind: String, name: String, note: String, id: String, app: String? = nil) {
            self.target = target; self.kind = kind; self.name = name; self.note = note; self.id = id; self.app = app
        }
    }

    /// The list holds at least this many tasks while earlier ones can fill it.
    public static let filledTo = 5

    /// The Earlier rows under today's tree: open tasks from earlier Days, most recent
    /// first, until the list holds five tasks.
    public static func earlierRows(_ flow: Flow, now: Double, tz: String?) -> [Row] {
        let open = flow.tasks.filter { $0.kind == "named" && !$0.done }.count
        return (flow.earlier ?? []).filter { $0.kind == "named" }.prefix(max(0, filledTo - open)).map {
            Row(target: .task($0.name), kind: "named", name: $0.name, note: dayNote($0.at, now: now, tz: tz), id: "earlier/\($0.name)")
        }
    }

    /// The rows for a typed query: names that start with it, then names that contain
    /// it, each by most recent use, and last the typed text as a new task unless a
    /// task of that name is among them.
    public static func matches(_ query: String, flow: Flow, now: Double, tz: String?, limit: Int = 7) -> [Row] {
        let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let q = fold(typed)
        guard !q.isEmpty else { return [] }
        var candidates: [(row: Row, recency: Double)] = []
        for t in flow.tasks {
            let last = t.spans.last?.end ?? flow.today.dayStart
            let time = FlowFmt.short(t.totalS)
            if t.kind == "named" {
                candidates.append((Row(target: .line(t.id, done: t.done), kind: "named", name: t.name,
                                       note: t.done ? "done today · \(time)" : "today · \(time)", id: t.id), last))
            } else if !t.done {
                candidates.append((Row(target: .line(t.id, done: false), kind: "session", name: t.name,
                                       note: t.open ? "open chat · \(time)" : "chat · today", id: t.id,
                                       app: t.app ?? t.members.first?.app), last))
            }
        }
        // An open chat with no prompt today ranks under what was worked on today and over earlier days.
        for m in flow.idle {
            candidates.append((Row(target: .session(m.session), kind: "session", name: m.title, note: "open chat",
                                   id: "idle/\(m.session)", app: m.app), flow.today.dayStart))
        }
        for e in flow.earlier ?? [] {
            let day = dayNote(e.at, now: now, tz: tz)
            if e.kind == "named" {
                candidates.append((Row(target: .task(e.name), kind: "named", name: e.name, note: day, id: "earlier/\(e.name)"), e.at))
            } else if let s = e.session {
                candidates.append((Row(target: .session(s), kind: "session", name: e.name, note: "chat · \(day)", id: "chat/\(s)",
                                       app: e.app), e.at))
            }
        }
        let starts = candidates.filter { fold($0.row.name).hasPrefix(q) }.sorted { $0.recency > $1.recency }
        let holds = candidates.filter { !fold($0.row.name).hasPrefix(q) && fold($0.row.name).contains(q) }
            .sorted { $0.recency > $1.recency }
        var rows = (starts + holds).prefix(limit).map(\.row)
        let named = candidates.contains { $0.row.kind == "named" && fold($0.row.name) == q && $0.row.target != .line($0.row.id, done: true) }
        if !named {
            rows.append(Row(target: .new(typed), kind: "new", name: "New task \"\(typed)\"", note: "", id: "new"))
        }
        return rows
    }

    /// What a click on a row asks for: the row's task in today's list, picked, with
    /// nothing started.
    public enum Pick: Sendable, Equatable {
        /// An open line of the Day: it is picked as it stands.
        case line(String)
        /// A task done today: it opens again.
        case reopen(String)
        /// A task from an earlier Day, or the typed text: a task of that name joins the Day.
        case add(name: String)
        /// A chat with no line in the Day: it joins as a task under its title.
        case addChat(session: String)
    }

    public static func pick(_ row: Row) -> Pick {
        switch row.target {
        case .line(let id, let done): return done ? .reopen(id) : .line(id)
        case .task(let name), .new(let name): return .add(name: name)
        case .session(let id): return .addChat(session: id)
        }
    }

    /// Add beside the field shows while the text finds no task and no chat. With one
    /// found, the list's last row adds the text as a new task.
    public static func offersAdd(_ query: String, rows: [Row]) -> Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !rows.contains { $0.kind != "new" }
    }

    /// The day an instant lies on, as the lists name it: "today", "yesterday", or "14 Nov".
    public static func dayNote(_ at: Double, now: Double, tz: String?) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz.flatMap(TimeZone.init(identifier:)) ?? .current
        let a = cal.startOfDay(for: Date(timeIntervalSince1970: at)), b = cal.startOfDay(for: Date(timeIntervalSince1970: now))
        let days = cal.dateComponents([.day], from: a, to: b).day ?? 0
        if days <= 0 { return "today" }
        if days == 1 { return "yesterday" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = cal.timeZone
        f.dateFormat = "d MMM"
        return f.string(from: Date(timeIntervalSince1970: at))
    }

    /// Case and accents aside.
    public static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).trimmingCharacters(in: .whitespaces)
    }
}

/// The rest a planned interval leads to, for Preparation: what is due now, what the
/// interval adds at one rest second per `ratio` screen seconds, and the lengths at
/// which the interval, or the interval and its break, end as a meeting starts.
public enum RestAhead {
    public static func addedS(minutes: Double, ratio: Double) -> Double { ratio > 0 ? minutes * 60 / ratio : 0 }

    /// The break a length leads to: what is due now and what the length adds.
    public static func breakS(minutes: Double, dueS: Double, ratio: Double) -> Double {
        max(0, dueS) + addedS(minutes: minutes, ratio: ratio)
    }

    /// The length, in minutes from now, whose break ends when the meeting starts:
    /// `L + (due + L / ratio) = until`.
    public static func fitsWithBreak(untilS: Double, dueS: Double, ratio: Double) -> Double? {
        guard ratio > 0 else { return nil }
        let l = (untilS - dueS) * ratio / (ratio + 1) / 60
        return l >= 1 ? l.rounded(.down) : nil
    }

    /// The extra stops of the length's handle while a meeting is ahead, in whole minutes.
    public static func meetingStops(meetingStart: Double?, now: Double, dueS: Double, ratio: Double, range: ClosedRange<Double>) -> [Double] {
        guard let start = meetingStart, start > now else { return [] }
        let until = start - now
        return [(until / 60).rounded(.down), fitsWithBreak(untilS: until, dueS: dueS, ratio: ratio)]
            .compactMap { $0 }.filter { range.contains($0) }
    }
}

extension Flow {
    /// The app of the chat `session`, by bundle ID, wherever the payload lists the chat:
    /// today's tasks, the open chats, the lanes, the earlier chats. For the views that
    /// name a chat without its row (an assignment's line, a dragged chat).
    public func app(ofSession session: String) -> String? {
        if let m = (tasks.flatMap(\.members) + idle).first(where: { $0.session == session && $0.app != nil }) { return m.app }
        let lanes = [interval, lastInterval].compactMap { $0 }.flatMap(\.lanes)
        if let l = lanes.first(where: { $0.session == session && $0.app != nil }) { return l.app }
        return earlier?.first { $0.session == session && $0.app != nil }?.app
    }
}
