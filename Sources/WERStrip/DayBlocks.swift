import Foundation
import WERCore

/// What a block of the day opens to on Home (backlog 182): one bar from its start to
/// its end with every session's pieces in the order they happened, and a key of the
/// sessions. An interval's own session is the focus (yellow) and the others are not
/// (black); a coordination interval has no other sessions, so all of them are the
/// focus; work outside an interval has no focus at all. Time in no session stays empty.
public struct Breakdown: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case interval, coordination, outside }

    public struct Row: Sendable, Equatable, Identifiable {
        /// The session's or group's line (`L3`); the interval's own line for its focus.
        public var id: String
        public var name: String
        public var app: String?
        public var session: String?
        public var totalS: Double
        public var focus: Bool
        public var spans: [Span]
    }

    /// `i12` for an interval, `o` and its start for work outside one.
    public var id: String
    public var kind: Kind
    public var name: String
    public var app: String?
    public var start: Double
    public var end: Double
    public var rows: [Row]
    /// Time inside it in no session, for the key's last row; 0 for a normal interval,
    /// whose time outside other sessions counts on its own.
    public var emptyS: Double
    /// The interval it draws; nil for work outside one.
    public var interval: Int?

    public var lengthS: Double { max(0, end - start) }

    /// The key holds at most this many sessions.
    public static let mostRows = 6
}

public enum DayBlocks {
    public static func id(interval: Int) -> String { "i\(interval)" }

    public static func of(_ i: Flow.IntervalNow, now: Double) -> Breakdown {
        let end = i.end ?? now
        let lanes = i.lanes.filter { $0.totalS >= LanePlan.floorS }
        let others = lanes.map { l in
            Breakdown.Row(id: l.line, name: l.name, app: l.app, session: l.session, totalS: l.totalS, focus: i.coordination == true, spans: l.spans)
        }
        if i.coordination == true {
            let away = i.segments.filter { $0.kind == .away || $0.kind == .pending }.reduce(0) { $0 + ($1.end - $1.start) }
            let inside = others.reduce(0) { $0 + $1.totalS }
            return Breakdown(id: id(interval: i.id), kind: .coordination, name: "Coordination", app: nil, start: i.start, end: end,
                             rows: others, emptyS: max(0, end - i.start - away - inside), interval: i.id)
        }
        let own = i.segments.filter { $0.kind == .main || $0.kind == .glance }.map { Span($0.start, min($0.end, end)) }
        let main = Breakdown.Row(id: i.line ?? "", name: i.name ?? "No session", app: i.app ?? i.members?.first(where: { $0.app != nil })?.app,
                                 session: i.session, totalS: i.onTaskS, focus: true, spans: own)
        return Breakdown(id: id(interval: i.id), kind: .interval, name: main.name, app: main.app, start: i.start, end: end,
                         rows: [main] + others, emptyS: 0, interval: i.id)
    }

    public static func of(_ s: Flow.Stretch) -> Breakdown {
        let rows = s.rows.filter { $0.totalS >= LanePlan.floorS }.map { l in
            Breakdown.Row(id: l.line, name: l.name, app: l.app, session: l.session, totalS: l.totalS, focus: false, spans: l.spans)
        }
        return Breakdown(id: "o\(Int(s.start))", kind: .outside, name: "Outside an interval", app: nil, start: s.start, end: s.end,
                         rows: rows, emptyS: max(0, s.end - s.start - s.seconds), interval: nil)
    }

    /// Every block of the day that opens, oldest first.
    public static func all(_ f: Flow, now: Double) -> [Breakdown] {
        var out = (f.intervals ?? []).map { of($0, now: now) }
        // An older collector sends only the last interval.
        if f.intervals == nil, let last = f.lastInterval, last.end != nil { out.append(of(last, now: now)) }
        out += (f.stretches ?? []).map(of)
        return out.sorted { $0.start < $1.start }
    }

    /// The block under an instant of the day line. A thin block still takes a click
    /// within `slopS` of it, and of two the nearer wins.
    public static func hit(_ blocks: [Breakdown], at t: Double, slopS: Double) -> Breakdown? {
        func distance(_ b: Breakdown) -> Double { t < b.start ? b.start - t : (t > b.end ? t - b.end : 0) }
        return blocks.filter { distance($0) <= slopS }.min { distance($0) < distance($1) }
    }

    /// The block Home shows open: the one picked on the day line, else the interval
    /// that just ended until it was put away.
    public static func open(_ blocks: [Breakdown], picked: String?, ended: Flow.IntervalNow?) -> Breakdown? {
        if let picked { return blocks.first { $0.id == picked } }
        return ended.flatMap { e in blocks.first { $0.interval == e.id } }
    }

    /// Units of some rows each, dealt over two columns so the columns stay even: each
    /// goes to the shorter one, the left on a tie. Single rows then read across.
    public static func columns(_ heights: [Int]) -> (left: [Int], right: [Int]) {
        var left: [Int] = [], right: [Int] = []
        var l = 0, r = 0
        for (i, h) in heights.enumerated() {
            if l <= r { left.append(i); l += h } else { right.append(i); r += h }
        }
        return (left, right)
    }
}

/// The hours under the day line: every hour has a tick, and the labels take the
/// smallest whole step that leaves them room.
public enum DayHours {
    public static func step(spanS: Double, width: Double, labelWidth: Double, gap: Double = 22) -> Int {
        let perHour = width / max(1, spanS / 3600)
        for step in [1, 2, 3, 4, 6] where perHour * Double(step) >= labelWidth + gap { return step }
        return 12
    }

    /// The hours that carry a label: whole multiples of the step on the local clock.
    public static func labelled(_ hours: [Double], step: Int, tzOffset: Double) -> [Double] {
        hours.filter { Int((($0 + tzOffset) / 3600).rounded()) % step == 0 }
    }
}
