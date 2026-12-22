import Foundation
import WERCore

/// The first run's pages, in order. The opening is the cover; the four after it are counted.
public enum OnboardingStep: Int, Sendable, CaseIterable {
    case opening, loop, capture, finish, interval

    public var next: OnboardingStep? { OnboardingStep(rawValue: rawValue + 1) }
    public var back: OnboardingStep? { OnboardingStep(rawValue: rawValue - 1) }
}

/// The first run, decided without a window: whether it opens, what capture still
/// needs, and what the usual finish picked there becomes.
public enum OnboardingPlan {
    /// `done`: it was finished before, or put away with capture working. `begun`: it was
    /// opened and never finished. `usedBefore`: the home holds a Day that has ended,
    /// from a build that kept its settings elsewhere.
    public static func opens(done: Bool, begun: Bool, usedBefore: Bool) -> Bool {
        !done && (begun || !usedBefore)
    }

    /// Each Day that ends leaves its export, so a home with one has been in use.
    public static func usedBefore(_ paths: Paths) -> Bool {
        ((try? FileManager.default.contentsOfDirectory(atPath: paths.exports.path)) ?? []).contains { $0.hasSuffix(".json") }
    }

    /// Nothing is left to set up: the plugin is on, and a session shows by itself once
    /// it has a prompt.
    public static func setUp(_ c: CaptureChecklist) -> Bool {
        switch c.need {
        case nil, .openSession, .reload: return true
        default: return false
        }
    }

    /// An interval of today, running or ended: whoever started one is past the first run.
    public static func started(_ flow: Flow?) -> Bool { flow?.interval != nil || flow?.lastInterval != nil }
}

/// The sessions the collector sees, from its `status` reply: with the plugin's events,
/// or only as a running process that sent none.
public struct SessionsSeen: Sendable, Equatable {
    /// How many sent an event today, and the name of one that is open.
    public var hooked: Int
    public var name: String?
    /// Open now without a single event: started before the plugin was on.
    public var silent: Int

    public init(hooked: Int, name: String? = nil, silent: Int = 0) {
        self.hooked = hooked; self.name = name; self.silent = silent
    }

    /// Nil for a reply that is no status, such as a refusal.
    public init?(status: [String: Any]) {
        guard let live = status["live"] as? [[String: Any]], let today = status["today"] as? [String: Any] else { return nil }
        let open = live.filter { $0["headless"] as? Int != 1 }
        let heard = open.filter { $0["evidence"] as? String == "hooks" }
        hooked = max(today["sessions"] as? Int ?? 0, heard.count)
        name = heard.compactMap { $0["title"] as? String }.first { !$0.isEmpty }
        silent = open.count - heard.count
    }
}

/// What is known about capture at one moment.
public struct CaptureFacts: Sendable, Equatable {
    public enum Collector: Sendable, Equatable {
        case checking, running
        /// A collector of another build answers.
        case otherBuild
        case failed(String)
    }

    public var scope: Scope.Reading
    /// The config folders found on this Mac.
    public var found: [String]
    public var collector: Collector
    /// The plugin in each folder capture may read.
    public var plugins: [String: ClaudeSetup.PluginState]
    /// Nil until the collector has answered.
    public var seen: SessionsSeen?

    public init(scope: Scope.Reading, found: [String], collector: Collector, plugins: [String: ClaudeSetup.PluginState] = [:],
                seen: SessionsSeen? = nil) {
        self.scope = scope; self.found = found; self.collector = collector; self.plugins = plugins; self.seen = seen
    }
}

/// Capture as four checks in the order they depend on each other. The first one that
/// is not met is the one to act on; those after it wait.
public struct CaptureChecklist: Sendable, Equatable {
    public enum Step: Int, Sendable, CaseIterable { case folder, collector, plugin, session }

    public enum Need: Sendable, Equatable {
        /// Pick which of these folders capture may read.
        case allow([String])
        /// The scope file is there and cannot be read.
        case repairScope
        /// The collector is being looked for or started.
        case wait
        case replaceCollector
        case startCollector(String)
        /// The folders the plugin is missing from, or switched off in.
        case installPlugin([String])
        case enablePlugin([String])
        case openSession
        /// Sessions are open, and none has sent an event.
        case reload(Int)
    }

    public let step: Step?
    public let need: Need?
    /// The collector answers: the island works, with or without sessions.
    public let running: Bool

    /// A session was seen through the plugin, which proves every step before it.
    public var works: Bool { step == nil }

    public func met(_ s: Step) -> Bool { step.map { s.rawValue < $0.rawValue } ?? true }

    public init(_ f: CaptureFacts) {
        running = f.collector == .running
        func first() -> (Step, Need)? {
            switch f.scope {
            case .missing: return (.folder, .allow(f.found))
            case .unreadable: return (.folder, .repairScope)
            case .folders: break
            }
            switch f.collector {
            case .checking: return (.collector, .wait)
            case .otherBuild: return (.collector, .replaceCollector)
            case .failed(let why): return (.collector, .startCollector(why))
            case .running: break
            }
            // An event that arrived settles it, whatever Claude Code's own files say.
            if let seen = f.seen, seen.hooked > 0 { return nil }
            let on = f.plugins.values.contains(.on)
            let missing = f.plugins.filter { $0.value == .missing }.keys.sorted()
            let off = f.plugins.filter { $0.value == .off }.keys.sorted()
            // One folder with the plugin on is enough to see a session.
            if !on, !off.isEmpty { return (.plugin, .enablePlugin(off)) }
            if !on, !missing.isEmpty { return (.plugin, .installPlugin(missing)) }
            if let seen = f.seen, seen.silent > 0 { return (.session, .reload(seen.silent)) }
            return (.session, .openSession)
        }
        let open = first()
        step = open?.0
        need = open?.1
    }
}

/// The usual finish as the first run asks for it, and what it changes: Settings for
/// every day, and today where today still has none of its own.
public struct UsualFinish: Sendable, Equatable {
    /// `soft`, `hard`, or `none`.
    public var kind: String
    /// `HH:MM`.
    public var time: String

    public init(kind: String, time: String) { self.kind = kind; self.time = time }

    /// The settings to write, in order.
    public var settings: [(key: String, value: String)] {
        kind == "none" ? [("end_of_day.default_kind", kind)]
            : [("end_of_day.default_kind", kind), ("end_of_day.default_finish", time)]
    }

    /// Today's finish, since a Day keeps the rules it opened with. A hard stop starts
    /// tomorrow, once it is confirmed: today asks and never locks a screen on someone's
    /// first day. Nil where today's finish was set by hand or waits for its hard stop to
    /// be confirmed, and where the time has passed. `release` is the hour the Day starts
    /// (`HH:MM`), so one in the morning still belongs to the evening before.
    public func today(_ finish: Flow.Finish?, now: Double, tzOffset: Double, release: String) -> (mode: String, time: String?)? {
        guard let finish, !finish.settled, !finish.tight, finish.stoppedAt == nil, finish.proposedMode != "hard" else { return nil }
        if kind == "none" { return ("none", nil) }
        guard let at = EndOfDay.parseClock(time), let start = EndOfDay.parseClock(release) else { return nil }
        func since(_ clock: Double) -> Double { (clock - start + 2 * 86_400).truncatingRemainder(dividingBy: 86_400) }
        guard since(at) > since((now + tzOffset).truncatingRemainder(dividingBy: 86_400)) else { return nil }
        return ("soft", time)
    }
}
