import Foundation

/// Telling the person's hand from an agent's (Skydive). Skydive drives the Mac with
/// posted events, which reset every idle clock macOS gives out; the counters of the
/// physical keyboard, trackpad and mouse do not move for them. While Skydive runs,
/// those counters say when the person last touched the Mac, and input they did not see
/// is Skydive's. While it does not run, the usual clocks stand: a remote screen or an
/// unknown device would otherwise look like nobody.
public struct HumanInput: Sendable {
    /// How much older than the usual clock the hardware's must be for an input to be posted.
    static let marginS: Double = 2.5
    /// Readings before the hardware's counts mean anything: a device's age is known from its first change.
    static let warmUp = 5

    public struct Reading: Equatable, Sendable {
        public var idleAny: Double
        public var idleKey: Double
        /// An agent posted input just now.
        public var posted: Bool
    }

    var seen = 0
    public init() {}

    /// `hardware` is nil when the devices cannot be read.
    public mutating func read(idleAny: Double, idleKey: Double, hardware: (any: Double, key: Double)?, agentRuns: Bool) -> Reading {
        guard agentRuns, let h = hardware else {
            seen = 0
            return Reading(idleAny: idleAny, idleKey: idleKey, posted: false)
        }
        seen += 1
        guard seen > Self.warmUp else { return Reading(idleAny: idleAny, idleKey: idleKey, posted: false) }
        return Reading(idleAny: max(idleAny, h.any), idleKey: max(idleKey, h.key), posted: idleAny < 1.5 && h.any > idleAny + Self.marginS)
    }
}

/// Skydive, the one agent known to work with the Mac's own pointer.
public enum Agent {
    public static let name = "Skydive"
    public static let process = "Skydive"
    /// It counts as at work this long after its last input: it thinks between steps.
    public static let quietS: Double = 300
    /// What the person may still do at the Mac as an uncovered committed break starts,
    /// and how many seconds of their own input after that break it.
    public static let settleS: Double = 15
    public static let breakingS: Double = 8
}

/// Apps a call is held in. One of them running the microphone, while a calendar
/// meeting is on, is the call.
public enum CallApps {
    static let prefixes = ["us.zoom.", "com.microsoft.teams", "com.apple.FaceTime", "com.tinyspeck.slackmacgap",
                           "company.thebrowser.", "com.google.Chrome", "com.apple.Safari", "com.apple.WebKit", "org.mozilla.",
                           "com.microsoft.edgemac", "com.brave."]
    public static func inCall(_ apps: [String]) -> Bool { apps.contains { a in prefixes.contains { a.hasPrefix($0) } } }
}
