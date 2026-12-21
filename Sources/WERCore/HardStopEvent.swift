import Foundation

/// A confirmed hard stop as an event on a calendar Tim picks (backlog 154): one event a
/// Day, titled `title`, from the finish to the next day's start. The collector writes it
/// through EventKit and reconciles it each pass with what `step` decides; the Day's
/// record of the event lives in `meta`, so a restart or a missed pass heals itself.
public enum HardStopEvent {
    public static let title = "🤖 Hard stop"
    /// How often the collector reconciles the event.
    public static let intervalS: Double = 15

    /// The app's event for one Day: where it is, and whether Tim deleted it by hand,
    /// after which it is not written again that Day.
    public struct Record: Codable, Equatable, Sendable {
        public var calendar: String
        public var eventId: String
        public var start: Double
        public var end: Double
        public var gone = false

        public init(calendar: String, eventId: String, start: Double, end: Double, gone: Bool = false) {
            self.calendar = calendar; self.eventId = eventId; self.start = start; self.end = end; self.gone = gone
        }
    }

    /// What the Day asks for.
    public enum Want: Equatable, Sendable {
        /// No hard stop: no event.
        case none
        /// A hard stop just confirmed or moved, while its Undo runs: leave the event as it is.
        case hold
        case span(Span)
    }

    /// The app's event as the calendar has it now.
    public struct Found: Equatable, Sendable {
        public var id: String
        public var span: Span
        public init(id: String, span: Span) { self.id = id; self.span = span }
    }

    public enum Action: Equatable, Sendable {
        case nothing
        case create(calendar: String, span: Span)
        case move(id: String, span: Span)
        /// Remove the app's event and forget it; a missing event is only forgotten.
        case delete(id: String)
        /// The event is no longer on the calendar: Tim deleted it.
        case markGone
        /// The event is there under another identifier: remember that one.
        case adopt(Found)
    }

    /// One pass: `selected` is the calendar picked in Settings (nil: none), `found` the
    /// app's event looked up by its stored identifier, or by its title on the calendar
    /// when nothing is stored or the identifier no longer finds it.
    public static func step(selected: String?, want: Want, stored: Record?, found: Found?) -> Action {
        if want == .hold { return .nothing }
        if stored?.gone == true { return .nothing }
        let alive = stored.map { !$0.gone } ?? false
        guard let calendar = selected else { return alive ? .delete(id: stored!.eventId) : .nothing }
        if let s = stored, alive, s.calendar != calendar { return .delete(id: s.eventId) }
        guard case .span(let span) = want else { return alive ? .delete(id: stored!.eventId) : .nothing }
        guard let s = stored else { return found.map { .adopt($0) } ?? .create(calendar: calendar, span: span) }
        guard let f = found else { return .markGone }
        if f.id != s.eventId { return .adopt(f) }
        if abs(f.span.start - span.start) > 0.5 || abs(f.span.end - span.end) > 0.5 { return .move(id: f.id, span: span) }
        return .nothing
    }
}

extension DayBook {
    static func hardStopKey(_ day: String) -> String { "hard_stop_event/\(day)" }
    static let hardStopProblemKey = "hard_stop_event_problem"

    public func hardStopRecord(day: String) throws -> HardStopEvent.Record? {
        guard let v = (try store.rows("SELECT value FROM meta WHERE key = ?", [.text(Self.hardStopKey(day))])).first?["value"] as? String
        else { return nil }
        return try? JSONDecoder().decode(HardStopEvent.Record.self, from: Data(v.utf8))
    }

    public func saveHardStopRecord(_ r: HardStopEvent.Record?, day: String) throws {
        guard let r else { try store.run("DELETE FROM meta WHERE key = ?", [.text(Self.hardStopKey(day))]); return }
        try store.run("INSERT OR REPLACE INTO meta(key, value) VALUES (?, ?)",
                      [.text(Self.hardStopKey(day)), .text(String(decoding: try JSONEncoder().encode(r), as: UTF8.self))])
    }

    /// Every event identifier the app wrote for a hard stop, so the meeting reader skips them.
    public func hardStopEventIds() throws -> Set<String> {
        Set(try store.rows("SELECT value FROM meta WHERE key LIKE 'hard_stop_event/%'").compactMap { r in
            (r["value"] as? String).flatMap { try? JSONDecoder().decode(HardStopEvent.Record.self, from: Data($0.utf8)) }?.eventId
        })
    }

    /// Why the last pass could not write the event; nil once a pass succeeds. Settings shows it.
    public func hardStopProblem() throws -> String? {
        (try store.rows("SELECT value FROM meta WHERE key = ?", [.text(Self.hardStopProblemKey)])).first?["value"] as? String
    }

    public func setHardStopProblem(_ p: String?) throws {
        guard let p else { try store.run("DELETE FROM meta WHERE key = ?", [.text(Self.hardStopProblemKey)]); return }
        try store.run("INSERT OR REPLACE INTO meta(key, value) VALUES (?, ?)", [.text(Self.hardStopProblemKey), .text(p)])
    }

    /// What the Day asks of the calendar at `now`: its hard stop from the finish to the
    /// next day's start, nothing while Undo can still withdraw it, or no event.
    public func hardStopWant(_ d: DayRow, now: Date) throws -> HardStopEvent.Want {
        let st = try stop(d, ledger: try ledger(d, now: now), now: now)
        guard st.mode == .hard, let f = st.finish else { return .none }
        if let until = st.undoUntil, now.timeIntervalSince1970 <= until { return .hold }
        let end = (d.releasedAt ?? d.releaseAt).timeIntervalSince1970
        return f < end ? .span(Span(f, end)) : .none
    }
}
