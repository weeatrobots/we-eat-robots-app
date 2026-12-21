import Foundation

/// One way to set a length (backlog 140): the stops a length control's handle takes,
/// wherever the control stands (Preparation, the offer, a running interval's line). A
/// length is always the interval's total, from its start, and a stop falls every five
/// minutes; the presets are the stops that carry their number.
public enum LengthStops {
    /// Minutes between two stops.
    public static let stepMin: Double = 5
    /// The lengths a control offers before an interval runs, in minutes.
    public static let range: ClosedRange<Double> = 5...120

    /// Every stop in the range, in minutes: the fives, and the extra stops inside the
    /// range (the lengths that end as a meeting starts).
    public static func stops(_ range: ClosedRange<Double> = range, extra: [Double] = []) -> [Double] {
        var out: [Double] = []
        var v = (range.lowerBound / stepMin).rounded(.up) * stepMin
        while v <= range.upperBound + 0.001 {
            out.append(v)
            v += stepMin
        }
        for e in extra where range.contains(e) && !out.contains(where: { abs($0 - e) < 0.5 }) { out.append(e) }
        return out.sorted()
    }

    /// The stop nearest a length the pointer names; nil with no stop.
    public static func snap(_ raw: Double, to stops: [Double]) -> Double? {
        stops.min { abs($0 - raw) < abs($1 - raw) }
    }

    /// The next stop below (`up` false) or above a length; the length itself where there is none.
    public static func step(_ current: Double, stops: [Double], up: Bool) -> Double {
        let sorted = stops.sorted()
        if up { return sorted.first(where: { $0 > current + 0.5 }) ?? current }
        return sorted.last(where: { $0 < current - 0.5 }) ?? current
    }
}
