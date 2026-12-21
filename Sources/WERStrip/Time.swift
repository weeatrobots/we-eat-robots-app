import Foundation

/// Minutes since local midnight. The fake day and the run axis work in this
/// unit, as the A3 mock does, so every number can be checked against it.
public typealias DayMinute = Double

/// A time of day in minutes: `at(10, 47, 14)` is 10:47:14.
public func at(_ hour: Int, _ minute: Int, _ second: Double = 0) -> DayMinute {
    Double(hour * 60 + minute) + second / 60
}

/// Length of the overlap of [a, b) and [c, d), never negative.
public func overlap(_ a: Double, _ b: Double, _ c: Double, _ d: Double) -> Double {
    max(0, min(b, d) - max(a, c))
}

/// The four number formats of the A3 mock (`clock`, `dur`, `big`, `mins`).
public enum Fmt {
    static func pad(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }

    private static func hms(_ minutes: Double) -> (h: Int, m: Int, s: Int) {
        let total = Int((minutes * 60).rounded())
        return (total / 3600, total % 3600 / 60, total % 60)
    }

    /// Clock time, floored: 10:47:14 is "10:47".
    public static func clock(_ minute: DayMinute) -> String {
        let whole = Int(minute.rounded(.down))
        return "\(pad(whole / 60)):\(pad(whole % 60))"
    }

    /// A duration with seconds: "14:46", "1:02:03".
    public static func dur(_ minutes: Double) -> String {
        let (h, m, s) = hms(minutes)
        return h > 0 ? "\(h):\(pad(m)):\(pad(s))" : "\(m):\(pad(s))"
    }

    /// The big cell number: "26:14" under an hour, "1h 25m" from an hour.
    public static func big(_ minutes: Double) -> String {
        let (h, m, s) = hms(minutes)
        return h > 0 ? "\(h)h \(pad(m))m" : "\(m):\(pad(s))"
    }

    /// Whole minutes for context figures: "14 min", "1h 29".
    public static func mins(_ minutes: Double) -> String {
        let m = Int(minutes.rounded())
        return m >= 60 ? "\(m / 60)h \(pad(m % 60))" : "\(m) min"
    }

    /// Parses "HH:MM" or "HH:MM:SS" into a day minute.
    public static func parseClock(_ text: String) -> DayMinute? {
        let parts = text.split(separator: ":").map { Int($0) }
        guard (2...3).contains(parts.count), parts.allSatisfy({ $0 != nil }) else { return nil }
        let h = parts[0]!, m = parts[1]!, s = parts.count == 3 ? parts[2]! : 0
        guard (0..<24).contains(h), (0..<60).contains(m), (0..<60).contains(s) else { return nil }
        return at(h, m, Double(s))
    }
}
