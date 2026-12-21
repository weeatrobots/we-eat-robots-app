import Foundation
import WERCore

/// The day line on Home: the whole day, from the whole hour at or before the Day's
/// start to the finish (extended to now once now is past it), with a mark at every
/// hour. Yesterday's line sits on the same clock scale by time of day.
public struct WholeDayAxis: Sendable, Equatable {
    public var start: Double
    public var end: Double
    public var width: Double
    /// Seconds east of UTC at the Day, for whole local hours.
    public var tzOffset: Double

    /// `finish` is the set finish, else the proposed one; nil leaves the line ending
    /// an hour past now. `yesterday` holds instants of the day before (its start, its
    /// end, its finish) that the axis must also span, moved onto today's clock, so the
    /// morning screen's two lines share one hour scale (backlog 135).
    public init(dayStart: Double, now: Double, finish: Double?, tzOffset: Double, width: Double, yesterday: [Double] = []) {
        self.width = width
        self.tzOffset = tzOffset
        let moved = yesterday.map { $0 + 86_400 }
        let first = ([dayStart, now] + moved).min()!
        start = ((first + tzOffset) / 3600).rounded(.down) * 3600 - tzOffset
        let last = ([finish ?? (now + 3600), now] + moved).max()!
        end = max(last, start + 3600)
    }

    /// The instants of yesterday a shared axis spans: its start, its end, and its finish.
    public static func span(of y: Flow.Yesterday?) -> [Double] {
        guard let y else { return [] }
        return [y.dayStart, y.finishedAt] + (y.finish.map { [$0] } ?? [])
    }

    public func x(_ t: Double) -> Double { min(1, max(0, (t - start) / (end - start))) * width }

    /// Every whole local hour from the start to the end, both included.
    public var hours: [Double] {
        var out: [Double] = []
        var t = ((start + tzOffset) / 3600).rounded(.up) * 3600 - tzOffset
        while t <= end + 0.5 {
            out.append(t)
            t += 3600
        }
        return out
    }

    /// Local noon of the Day the axis starts on.
    public var noon: Double {
        ((start + tzOffset) / 86_400).rounded(.down) * 86_400 + 12 * 3600 - tzOffset
    }

    /// An instant of the day before, moved onto this axis by its time of day.
    public func xYesterday(_ t: Double) -> Double { x(t + 86_400) }

    /// The proposed finish ("20:00") on the local day that holds `now`.
    public static func proposedFinish(_ hhmm: String?, now: Double, tzOffset: Double) -> Double? {
        guard let hhmm, let minutes = Fmt.parseClock(hhmm) else { return nil }
        let midnight = ((now + tzOffset) / 86_400).rounded(.down) * 86_400 - tzOffset
        return midnight + minutes * 60
    }
}

/// Labels along a line that must not touch: each is placed at its anchor, kept
/// inside the line's width, and hidden when it would run into a label of higher
/// priority (a lower number) within the gap.
public enum LabelLayout {
    public enum Anchor: Sendable, Equatable { case leading, center, trailing }

    public struct Item: Sendable, Equatable {
        public var x: Double
        public var width: Double
        public var anchor: Anchor
        public var priority: Int

        public init(x: Double, width: Double, anchor: Anchor, priority: Int) {
            self.x = x; self.width = width; self.anchor = anchor; self.priority = priority
        }
    }

    /// Each item's left edge, or nil where it hides; in the items' own order.
    public static func place(_ items: [Item], width: Double, gap: Double = 8) -> [Double?] {
        var out = [Double?](repeating: nil, count: items.count)
        var kept: [(Double, Double)] = []
        for i in items.indices.sorted(by: { items[$0].priority < items[$1].priority }) {
            let it = items[i]
            var left: Double
            switch it.anchor {
            case .leading: left = it.x
            case .center: left = it.x - it.width / 2
            case .trailing: left = it.x - it.width
            }
            left = min(max(left, 0), max(0, width - it.width))
            let right = left + it.width
            if kept.contains(where: { left < $0.1 + gap && right > $0.0 - gap }) { continue }
            kept.append((left, right))
            out[i] = left
        }
        return out
    }
}

/// The open island's lanes under the interval's line: one per other task that took
/// at least 15 seconds, in the order they first took time, at most five rows with the
/// fifth holding the rest; three greys by order, repeating.
public enum LanePlan {
    public struct Row: Sendable, Equatable {
        public var line: String
        public var name: String
        public var kind: String
        public var session: String?
        public var totalS: Double
        public var spans: [Span]
        public var live: Bool
        /// The grey, as `0xRRGGBB`.
        public var grey: UInt32
        /// An unassigned session's app, by bundle ID.
        public var app: String? = nil
    }

    public static let floorS: Double = 15
    public static let maxRows = 5
    public static let greys: [UInt32] = [0xD1D1D6, 0x98989F, 0x6E6E76]

    public static func grey(_ index: Int) -> UInt32 { greys[index % greys.count] }

    /// `sessions` names the merged fifth row after sessions rather than tasks.
    public static func rows(_ lanes: [Flow.Lane], sessions: Bool = false) -> [Row] {
        let shown = lanes.filter { $0.totalS >= floorS }
        var rows = shown.map { l in
            Row(line: l.line, name: l.name, kind: l.kind, session: l.session, totalS: l.totalS, spans: l.spans, live: l.live, grey: 0,
                app: l.app)
        }
        if rows.count > maxRows {
            let rest = rows[(maxRows - 1)...]
            let merged = Row(line: "", name: sessions ? "\(rest.count) more sessions" : "\(rest.count) other tasks", kind: "named", session: nil,
                             totalS: rest.reduce(0) { $0 + $1.totalS },
                             spans: rest.flatMap(\.spans).sorted { $0.start < $1.start },
                             live: rest.contains(where: \.live), grey: 0)
            rows = Array(rows[..<(maxRows - 1)]) + [merged]
        }
        for i in rows.indices { rows[i].grey = grey(i) }
        return rows
    }
}

/// Preparation's length shortcut: the previous or next suggested length.
public enum LengthStep {
    /// The preset just below (`up` false) or just above the current length, in
    /// seconds; the current length where there is none.
    public static func step(_ currentS: Double, presetsS: [Double], up: Bool) -> Double {
        let sorted = presetsS.sorted()
        if up { return sorted.first(where: { $0 > currentS + 0.5 }) ?? currentS }
        return sorted.last(where: { $0 < currentS - 0.5 }) ?? currentS
    }
}
