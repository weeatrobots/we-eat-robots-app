import Foundation

/// One run of the strip app, as its check-ins show it: an instance id it picks at launch,
/// its first and last check-in. Timestamps only.
public struct AppCheckin: Sendable, Equatable {
    public var instance: String
    public var first: Double
    public var last: Double

    public init(instance: String, first: Double, last: Double) {
        self.instance = instance; self.first = first; self.last = last
    }
}

/// A gap between two runs of the strip app: the last check-in of one and the first of
/// the next. It proves only that no check-in arrived: a closed app, a stalled app and a
/// stopped collector all leave one. Its id is the reopening instance.
public struct CheckinGap: Sendable, Equatable, Codable {
    public var id: String
    public var lastCheckin: Double
    public var nextCheckin: Double

    public init(id: String, lastCheckin: Double, nextCheckin: Double) {
        self.id = id; self.lastCheckin = lastCheckin; self.nextCheckin = nextCheckin
    }

    enum CodingKeys: String, CodingKey { case id; case lastCheckin = "last_checkin", nextCheckin = "next_checkin" }

    /// The evidence stored beside a Yes: the two check-ins, cause unknown.
    public var evidence: String {
        "last app check-in \(Clock.iso(Date(timeIntervalSince1970: lastCheckin))); "
            + "next check-in \(Clock.iso(Date(timeIntervalSince1970: nextCheckin))); cause unknown"
    }
}

/// The answers recorded for gaps: `yes`, `no` (declined) or `dismissed` (Escape or
/// closed: no answer, not asked again). A question on screen with none is unanswered.
public struct LockAnswer: Sendable, Equatable, Codable {
    public var gap: CheckinGap
    public var answer: String
    public var at: Double
}
