import Foundation

/// The accounting rules a Day is computed under. A Day freezes its policy and time
/// zone when it opens, so a later settings change never rewrites a Day.
public struct DayPolicy: Sendable, Equatable, Codable {
    /// Input within this many seconds is Present (concept: 2 minutes in v1).
    public var presentSeconds: Double = 120
    /// Computed beside the main threshold (concept: 60 seconds logged beside it).
    public var presentSecondsAlt: Double = 60
    /// Absence longer than this ends a focus stretch (concept: 40 minutes).
    public var stretchAbsenceSeconds: Double = 40 * 60
    /// Local release time that closes the Day (concept: 06:00).
    public var releaseHour: Int = 6
    public var releaseMinute: Int = 0
    /// How a Day opened between midnight and release is labelled; Tim's open call.
    public var dayLabel: DayLabel = .openDate
    /// How the session in front of a host is found.
    public var resolution: String = FocusResolution.latestPrompt
    public var breaks = BreakPolicy()
    public var endOfDay = EndOfDayPolicy()
    /// The interval model's rest accounting (ratio, strong threshold, nudge step).
    public var rest = RestPolicy()
    /// Which task screen time counts toward. A Day stored before the field existed
    /// decodes as `focus`, so its numbers stay as they were.
    public var attribution: Attribution = .lastVisit
    /// Whose a typed prompt is. A Day stored before the field existed decodes as
    /// `record`, so its lines and numbers stay as they were.
    public var actors: Actors = .front
    /// What a Day counts in and its screens list: tasks, or sessions and groups of
    /// sessions (docs/plans/2026-11-20-sessions-first-proposal.md). A Day stored before
    /// the field existed decodes as `tasks`, so it reads as it did.
    public var unit: Unit = .sessions

    public enum Unit: String, Sendable, Codable {
        /// Named tasks hold sessions; a chat picked for an interval becomes a task.
        case tasks
        /// A session is the unit; sessions that belong together are a group; a name
        /// made by hand that holds no session is a manual session.
        case sessions
    }

    public enum Actors: String, Sendable, Codable {
        /// Every prompt the tool's record calls typed is the person's (the rule until
        /// schema 8).
        case record
        /// A typed prompt is the person's only when its chat was in front of them with
        /// input (`PromptActor`); one from the phone is theirs away from the Mac.
        case front
    }

    public enum Attribution: String, Sendable, Codable {
        /// The line of the session in front, kept through apps that host no session.
        case focus
        /// The running interval's task, unless a prompt typed in the interval says otherwise.
        case intervalFirst = "interval_first"
        /// As `interval_first`, and once a visit to another task's session counts, apps
        /// that host no session stay on that task until a session comes to the front
        /// again or the person is away longer than `stretch_absence_s` (backlog 127).
        case lastVisit = "last_visit"

        /// The interval's task is the default inside an interval (`interval_first` and
        /// `last_visit`), rather than the line of the session in front (`focus`).
        public var intervalTaskFirst: Bool { self != .focus }
    }

    public enum DayLabel: String, Sendable, Codable {
        /// The local date at open (the concept's wording); a second Day on a date gets a suffix.
        case openDate = "open_date"
        /// Instants before release belong to the previous date's Day.
        case releaseWindow = "release_window"
    }

    enum CodingKeys: String, CodingKey {
        case presentSeconds = "present_s", presentSecondsAlt = "present_s_alt"
        case stretchAbsenceSeconds = "stretch_absence_s", releaseHour = "release_hour"
        case releaseMinute = "release_minute", dayLabel = "day_label", resolution
        case breaks, endOfDay = "end_of_day", rest, attribution, actors, unit
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = DayPolicy()
        presentSeconds = try c.decodeIfPresent(Double.self, forKey: .presentSeconds) ?? d.presentSeconds
        presentSecondsAlt = try c.decodeIfPresent(Double.self, forKey: .presentSecondsAlt) ?? d.presentSecondsAlt
        stretchAbsenceSeconds = try c.decodeIfPresent(Double.self, forKey: .stretchAbsenceSeconds) ?? d.stretchAbsenceSeconds
        releaseHour = try c.decodeIfPresent(Int.self, forKey: .releaseHour) ?? d.releaseHour
        releaseMinute = try c.decodeIfPresent(Int.self, forKey: .releaseMinute) ?? d.releaseMinute
        dayLabel = try c.decodeIfPresent(DayLabel.self, forKey: .dayLabel) ?? d.dayLabel
        resolution = try c.decodeIfPresent(String.self, forKey: .resolution) ?? d.resolution
        breaks = try c.decodeIfPresent(BreakPolicy.self, forKey: .breaks) ?? d.breaks
        endOfDay = try c.decodeIfPresent(EndOfDayPolicy.self, forKey: .endOfDay) ?? d.endOfDay
        rest = try c.decodeIfPresent(RestPolicy.self, forKey: .rest) ?? d.rest
        attribution = try c.decodeIfPresent(Attribution.self, forKey: .attribution) ?? .focus
        actors = try c.decodeIfPresent(Actors.self, forKey: .actors) ?? .record
        unit = try c.decodeIfPresent(Unit.self, forKey: .unit) ?? .tasks
    }

    public struct InvalidPolicy: Error, CustomStringConvertible, Equatable {
        public let description: String
    }

    /// Fails with the offending setting named, before any Day uses the policy.
    public func validate() throws {
        func fail(_ m: String) throws -> Never { throw InvalidPolicy(description: "policy: \(m)") }
        if !(0...23).contains(releaseHour) { try fail("release_hour must be 0 to 23, got \(releaseHour)") }
        if !(0...59).contains(releaseMinute) { try fail("release_minute must be 0 to 59, got \(releaseMinute)") }
        for (name, v) in [("present_s", presentSeconds), ("present_s_alt", presentSecondsAlt),
                          ("stretch_absence_s", stretchAbsenceSeconds)] where !(v.isFinite && v > 0) {
            try fail("\(name) must be a positive number of seconds, got \(v)")
        }
        if resolution == FocusResolution.ghosttyFocus {
            try fail("resolution ghostty_focus is not available: the collector has no Ghostty probe (only the title "
                     + "matcher exists, and it needs the person's Automation decision); use latest_prompt")
        }
        if resolution != FocusResolution.latestPrompt {
            try fail("resolution must be latest_prompt, got \(resolution)")
        }
        try breaks.validate()
        try endOfDay.validate()
        try rest.validate()
    }

    func calendar(_ tz: TimeZone) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        return cal
    }

    /// The first release instant strictly after `t`.
    public func release(after t: Date, tz: TimeZone) throws -> Date {
        try validate()
        let comps = DateComponents(hour: releaseHour, minute: releaseMinute, second: 0)
        guard let d = calendar(tz).nextDate(after: t, matching: comps, matchingPolicy: .nextTime) else {
            throw InvalidPolicy(description: "policy: no release time after \(t) in \(tz.identifier)")
        }
        return d
    }

    /// The last release instant at or before `t`.
    public func release(atOrBefore t: Date, tz: TimeZone) throws -> Date {
        let comps = DateComponents(hour: releaseHour, minute: releaseMinute, second: 0)
        let next = try release(after: t, tz: tz)
        guard let d = calendar(tz).nextDate(after: next.addingTimeInterval(-1), matching: comps, matchingPolicy: .nextTime,
                                            direction: .backward) else {
            throw InvalidPolicy(description: "policy: no release time before \(t) in \(tz.identifier)")
        }
        return d
    }

    /// The local date (YYYY-MM-DD) a Day opened at `t` is labelled with, before any suffix.
    public func label(openedAt t: Date, tz: TimeZone) throws -> String {
        let cal = calendar(tz)
        var day = t
        if dayLabel == .releaseWindow {
            guard let d = cal.date(byAdding: .day, value: -1, to: try release(after: t, tz: tz)) else {
                throw InvalidPolicy(description: "policy: cannot label a Day opened at \(t)")
            }
            day = d
        }
        let c = cal.dateComponents([.year, .month, .day], from: day)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

/// How the session in front was found, carried on every active interval.
public enum FocusResolution {
    /// The session with the latest human prompt among the frontmost host's sessions.
    /// Approximate: a tab switch without a prompt is not seen.
    public static let latestPrompt = "latest_prompt"
    /// Ghostty's focused terminal, matched to a session. Reserved: the collector has no
    /// probe yet (it needs the Automation grant, Tim's call), so a policy naming it is
    /// rejected.
    public static let ghosttyFocus = "ghostty_focus"
    /// The chat the Claude desktop app shows, read from the app's chat files
    /// (`DesktopShown`). Its session is nil when the chat shown is no in-scope session.
    public static let desktopShown = "desktop_shown"
    /// Rex's focused block, matched to the chat that runs in it (`RexShown`). Its
    /// session is nil when the block holds no in-scope chat.
    public static let rexFocus = "rex_focus"
    /// The terminal tab a hardware key went to (`TerminalInput`).
    public static let ttyInput = "tty_input"
    /// The Codex thread whose draft changed (`CodexDrafts`).
    public static let codexDraft = "codex_draft"
    /// An app the person gave to the bots is in front (`bot_apps`): no session, and the
    /// time counts toward no task.
    public static let botApp = "bot_app"
    /// The resolutions that name the chat from the moment the person went to it, so a
    /// visit to it can be counted from there once a prompt follows.
    public static let namesChat: Set<String> = [desktopShown, rexFocus, ttyInput, codexDraft]
    /// The frontmost app hosts no in-scope session.
    public static let nonSessionApp = "non_session_app"
    /// A line picked by hand (a row in the strip, or `wer line select`). It
    /// activates no tab or window, so it never claims to be the session in front.
    public static let manualSelection = "manual_selection"

    /// The session in front of the desktop app, from the chat it shows: that chat's
    /// session when the host runs it or the store knows it in scope, else none (a chat
    /// outside the scope, or one never captured, takes no time).
    public static func shownSession(_ shown: String, frontmost: String?, hosted: [(session: String, host: String?)],
                                    known: Bool) -> (session: String?, resolution: String) {
        let mine = hosted.contains { $0.session == shown && $0.host != nil && $0.host == frontmost }
        return (mine || known ? shown : nil, desktopShown)
    }

    /// The session in front of `frontmost`: among the live in-scope sessions it hosts,
    /// the one with the latest human prompt, with no time window. A host whose sessions
    /// have no human prompt yet gives no session (`latest_prompt`, nothing to attach).
    public static func latestPromptSession(frontmost: String?, hosted: [(session: String, host: String?)],
                                           lastHumanPrompt: [String: String]) -> (session: String?, resolution: String) {
        let mine = hosted.filter { $0.host != nil && $0.host == frontmost }.map(\.session)
        guard frontmost != nil, !mine.isEmpty else { return (nil, nonSessionApp) }
        let best = mine.compactMap { s in lastHumanPrompt[s].map { (s, $0) } }
            .max { $0.1 != $1.1 ? $0.1 < $1.1 : $0.0 > $1.0 }
        return (best?.0, latestPrompt)
    }
}
