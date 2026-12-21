import Foundation

/// What the app celebrates (the design batch's choice 5): an interval with no switch,
/// the longest such run of the week, a session closed with Done, the most sessions
/// closed in a week, and a day stopped on time. Never more hours, more intervals, more
/// sessions started, or days in a row.
public enum Celebration {
    /// The tags, as the payload carries them.
    public static let unbroken = "unbroken"
    public static let bestWeek = "best_week"
    public static let closed = "closed"
    public static let mostClosedWeek = "most_closed_week"
    public static let onTime = "on_time"

    /// An interval of this length or more with no switch is unbroken.
    public static let unbrokenS: Double = 600

    /// An interval with this share of its time on its session, or more, is marked as
    /// high focus in its wrap-up (backlog 122). It is the
    /// one place the threshold lives. The interval also has to be `unbrokenS` long, so a
    /// two-minute interval earns nothing. "Unbroken" and the week's best keep their own
    /// rule: no switch and no glance at all.
    public static let highFocus: Double = 0.9

    /// Whether an interval of `lengthS` with `share` of its time on its session is high focus.
    public static func isHighFocus(share: Double, lengthS: Double) -> Bool { lengthS >= unbrokenS && share >= highFocus }

    /// An ended interval, in the order the intervals ran: its length, and whether it
    /// stayed on its session with no switch.
    public struct Piece: Sendable, Equatable {
        public var lengthS: Double
        public var unbroken: Bool
        public init(lengthS: Double, unbroken: Bool) { self.lengthS = lengthS; self.unbroken = unbroken }
    }

    /// The run of unbroken intervals that ends with the interval at `index`: their
    /// lengths added up; 0 when that interval is not unbroken.
    public static func run(endingAt index: Int, _ pieces: [Piece]) -> Double {
        guard pieces.indices.contains(index) else { return 0 }
        var total = 0.0
        var i = index
        while i >= 0, pieces[i].unbroken {
            total += pieces[i].lengthS
            i -= 1
        }
        return total
    }

    /// The longest run among the pieces; 0 with none.
    public static func bestRun(_ pieces: [Piece]) -> Double {
        pieces.indices.map { run(endingAt: $0, pieces) }.max() ?? 0
    }

    /// The longest run of the week: this run beats every run before it, today and on
    /// the six days before. With no earlier run there is nothing to beat, and no tag.
    public static func isBestWeek(run: Double, earlier: Double) -> Bool { earlier > 0 && run > earlier + 0.5 }

    /// The most sessions closed in a week: this close takes today past the most of any
    /// of the six days before. It shows once, at the close that passes it.
    public static func isMostClosed(closedToday: Int, earlier: [Int]) -> Bool {
        guard let most = earlier.max(), most >= 1 else { return false }
        return closedToday == most + 1
    }

    /// The day stopped at or before its finish: a finish was set, and under a minute
    /// of time at the computer followed it.
    public static func isOnTime(finish: Double?, overrunS: Double) -> Bool { finish != nil && overrunS < 60 }
}
