import Foundation

/// A goal as stored: on a line, or a focus goal for the whole Day (no line).
public struct GoalRecord: Sendable, Equatable, Codable {
    public enum Kind: String, Sendable, Codable {
        /// Finish the line under the target (active time); equal is not under.
        case beat
        /// Work on the line at least the target (active time).
        case reach
        /// One focus stretch of at least the target, on the line or, without one, the Day.
        case focus
    }

    public var id: Int
    public var line: String?
    public var kind: Kind
    public var targetS: Double
    public var setAt: Double

    enum CodingKeys: String, CodingKey { case id, line, kind; case targetS = "target_s", setAt = "set_at" }

    public init(id: Int, line: String?, kind: Kind, targetS: Double, setAt: Double) {
        self.id = id; self.line = line; self.kind = kind; self.targetS = targetS; self.setAt = setAt
    }
}

public struct GoalStatus: Sendable, Equatable, Codable {
    public var kind: GoalRecord.Kind
    public var targetS: Double
    /// Active time for beat and reach; the longest stretch for focus.
    public var progressS: Double
    /// The target less the progress; negative once past it.
    public var leftS: Double
    /// Beat: decided at done (nil while the line is open). Reach and focus: met once reached.
    public var met: Bool?
    /// A goal to beat already past its target.
    public var over: Bool

    enum CodingKeys: String, CodingKey {
        case kind, met, over
        case targetS = "target_s", progressS = "progress_s", leftS = "left_s"
    }
}

public enum Goals {
    /// A goal's standing. `activeS` is the line's active time; `stretches` are the
    /// focus stretches that count (the line's, or the Day's for a Day focus goal).
    public static func status(_ g: GoalRecord, activeS: Double, lineState: String?, stretches: [DayLedger.Stretch])
        -> GoalStatus {
        switch g.kind {
        case .beat:
            // Done under the target: equal is not under, and once active reaches the
            // target the goal can no longer be met.
            let done = lineState == "done"
            return GoalStatus(kind: .beat, targetS: g.targetS, progressS: activeS, leftS: g.targetS - activeS,
                              met: done ? activeS < g.targetS : (activeS >= g.targetS ? false : nil),
                              over: activeS > g.targetS)
        case .reach:
            return GoalStatus(kind: .reach, targetS: g.targetS, progressS: activeS, leftS: g.targetS - activeS,
                              met: activeS >= g.targetS, over: false)
        case .focus:
            let best = stretches.map(\.activeS).max() ?? 0
            return GoalStatus(kind: .focus, targetS: g.targetS, progressS: best, leftS: g.targetS - best,
                              met: best >= g.targetS, over: false)
        }
    }
}

/// Recurring tasks: a line whose name matches earlier lines shows their average.
public enum Averages {
    /// The name as matched: emoji and surrounding space dropped, case folded, inner
    /// whitespace collapsed. "🌅 Daily  ritual" and "daily ritual" match.
    public static func nameKey(_ name: String) -> String {
        let words = LineGlyph.split(name).name.lowercased().split(whereSeparator: \.isWhitespace)
        return words.joined(separator: " ")
    }

    public struct Summary: Sendable, Equatable, Codable {
        public var line: String
        public var nameKey: String
        public var state: String
        public var openedAt: Double
        public var closedAt: Double?
        public var activeS: Double
        public var elapsedS: Double

        public init(line: String, nameKey: String, state: String, openedAt: Double, closedAt: Double?, activeS: Double,
                    elapsedS: Double) {
            self.line = line; self.nameKey = nameKey; self.state = state; self.openedAt = openedAt
            self.closedAt = closedAt; self.activeS = activeS; self.elapsedS = elapsedS
        }
    }

    public struct Average: Sendable, Equatable, Codable {
        public var activeS: Double
        public var elapsedS: Double
        public var count: Int
        /// The most recent earlier line's active time.
        public var lastActiveS: Double

        enum CodingKeys: String, CodingKey {
            case count
            case activeS = "active_s", elapsedS = "elapsed_s", lastActiveS = "last_active_s"
        }
    }

    /// The average of earlier lines with the same name that were marked done before
    /// this one opened; nil when there are none.
    public static func average(key: String, before t: Double, excluding line: String, _ all: [Summary]) -> Average? {
        let earlier = all.filter { $0.nameKey == key && $0.state == "done" && $0.line != line && ($0.closedAt ?? .infinity) <= t }
            .sorted { ($0.closedAt ?? 0) < ($1.closedAt ?? 0) }
        guard !earlier.isEmpty else { return nil }
        let n = Double(earlier.count)
        return Average(activeS: earlier.reduce(0) { $0 + $1.activeS } / n, elapsedS: earlier.reduce(0) { $0 + $1.elapsedS } / n,
                       count: earlier.count, lastActiveS: earlier.last!.activeS)
    }
}

/// The emoji a lane shows: the one a typed name starts with, else a fixed glyph for
/// how the line opened. No AI picks it.
public enum LineGlyph {
    public static func split(_ name: String) -> (emoji: String?, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first, isEmoji(first) else { return (nil, trimmed) }
        return (String(first), String(trimmed.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func isEmoji(_ c: Character) -> Bool {
        guard let s = c.unicodeScalars.first else { return false }
        return s.properties.isEmojiPresentation || (s.properties.isEmoji && c.unicodeScalars.count > 1)
    }

    /// For a line's name and how it was named (`typed`, `session_title`, `working_directory`, `calendar`, ...).
    public static func glyph(name: String, source: String) -> (emoji: String, name: String) {
        let (e, n) = split(name)
        if let e { return (e, n.isEmpty ? name : n) }
        switch source {
        case "calendar": return ("📞", n)
        case "typed", "manual": return ("✏️", n)
        default: return ("💬", n)
        }
    }
}
