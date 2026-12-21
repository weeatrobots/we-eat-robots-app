import Foundation

/// A calendar event as the meeting rule reads it: id, title, times and whether it is
/// a meeting (a conference link). Attendee lists are never kept.
public struct CalendarEvent: Sendable, Equatable, Codable {
    public var id: String
    public var title: String
    public var start: Double
    public var end: Double
    public var hasAttendees: Bool
    public var hasConferenceLink: Bool

    public init(id: String, title: String, start: Double, end: Double, hasAttendees: Bool, hasConferenceLink: Bool) {
        self.id = id; self.title = title; self.start = start; self.end = end
        self.hasAttendees = hasAttendees; self.hasConferenceLink = hasConferenceLink
    }

    enum CodingKeys: String, CodingKey {
        case id, title, start, end
        case hasAttendees = "has_attendees", hasConferenceLink = "has_conference_link"
    }

    /// Only a call is a meeting: an event with a conference link. A shared event with no
    /// call has attendees too, so attendees alone say nothing.
    public var isMeeting: Bool { hasConferenceLink && end > start }

    /// Hosts of the conference links the calendar reader recognises in an event's URL,
    /// location or notes. The text is read for this test only and never stored.
    public static let conferenceHosts = ["zoom.us", "meet.google.com", "teams.microsoft.com", "teams.live.com",
                                         "webex.com", "whereby.com", "around.co", "facetime.apple.com"]

    public static func hasConferenceLink(_ texts: [String?]) -> Bool {
        texts.compactMap { $0?.lowercased() }.contains { t in conferenceHosts.contains { t.contains($0) } }
    }
}

/// Meetings, block reassignment and manual blocks: corrections applied at read time
/// on top of the stored observations, which never change.
extension DayBook {
    func corrections(_ d: DayRow) throws -> LedgerCorrections {
        var c = LedgerCorrections()
        for r in try store.rows("SELECT * FROM reassign WHERE day_id = ? ORDER BY seq", [.text(d.id)]) {
            guard let s = Self.t(r["start_at"]), let e = Self.t(r["end_at"]), let to = r["to_line"] as? String else { continue }
            c.reassign.append(.init(span: Span(s, e), to: to))
        }
        for r in try store.rows("SELECT * FROM manual_block WHERE day_id = ? AND kind = 'work' AND line_id IS NOT NULL ORDER BY id",
                                [.text(d.id)]) {
            guard let s = Self.t(r["start_at"]), let e = Self.t(r["end_at"]), let l = r["line_id"] as? String else { continue }
            c.manual.append(.init(span: Span(s, e), line: l))
        }
        for m in try meetings(day: d.id) {
            if let l = m.line { c.meetings.append(.init(line: l, event: Span(m.event.start, m.event.end), actual: m.actual)) }
        }
        c.sessionLine = try sessionLines(d)
        return c
    }

    public struct MeetingRow: Sendable, Equatable {
        public var event: CalendarEvent
        public var line: String?
        /// An imported time block holds the times the meeting ran (backlog 063).
        public var actual = false
        /// The meeting is held at the screen: its event has a conference link (backlog
        /// 170). A row from before the rule, and a block imported with no event, count too.
        public var atScreen = true
    }

    public func meetings(day: String) throws -> [MeetingRow] {
        let actual = try actualMeetings(day: day)
        return try store.rows("SELECT * FROM meeting WHERE day_id = ? ORDER BY start_at", [.text(day)]).compactMap { r in
            guard let id = r["event_id"] as? String, let s = Self.t(r["start_at"]), let e = Self.t(r["end_at"]) else { return nil }
            return MeetingRow(event: CalendarEvent(id: id, title: r["title"] as? String ?? "", start: s, end: e,
                                                   hasAttendees: true, hasConferenceLink: (r["conference"] as? Int ?? 0) != 0),
                              line: r["line_id"] as? String, actual: actual.contains(id),
                              atScreen: (r["conference"] as? Int).map { $0 != 0 } ?? true)
        }
    }

    /// Meetings for break deferral: each event and the spans its line was active.
    func meetingWindows(_ d: DayRow, ledger l: DayLedger) throws -> [MeetingWindow] {
        try meetings(day: d.id).compactMap { m in
            guard let line = m.line else { return nil }
            return MeetingWindow(event: Span(m.event.start, m.event.end),
                                 active: l.intervals.filter { $0.line == line }.map { Span($0.start, $0.end) })
        }
    }

    // MARK: Meetings

    /// Takes the calendar's events for the open Day: meetings that start before the
    /// Day's release and end after its open are kept (title, id, times); a meeting not
    /// yet started follows the calendar's changes. A meeting goes when its event leaves
    /// the calendar, started or not: an event deleted from the calendar is a meeting
    /// that did not happen (backlog 115). A started one keeps its times otherwise, and
    /// its line, if still open, is marked done there. The read covers the whole Day
    /// (`CalendarReader`), so an event missing from it is gone.
    public func ingestEvents(_ events: [CalendarEvent], source: String, now: Date = Date()) throws {
        guard let d = try currentDay() else { return }
        let open = d.openedAt.timeIntervalSince1970, release = d.releaseAt.timeIntervalSince1970
        let wanted = events.filter { $0.isMeeting && $0.start < release && $0.end > open }
        let known = Dictionary(uniqueKeysWithValues: try meetings(day: d.id).map { ($0.event.id, $0) })
        try store.transaction {
            for e in wanted {
                if let k = known[e.id], k.line != nil {
                    // A started meeting keeps its times; whether it has a link follows the calendar.
                    try store.run("UPDATE meeting SET conference = ? WHERE day_id = ? AND event_id = ?",
                                  [.int(e.hasConferenceLink ? 1 : 0), .text(d.id), .text(e.id)])
                    continue
                }
                try store.run("""
                    INSERT OR REPLACE INTO meeting(event_id, day_id, line_id, title, start_at, end_at, source, conference)
                    VALUES (?,?,NULL,?,?,?,?,?)
                    """, [.text(e.id), .text(d.id), .text(e.title), .text(Self.iso(e.start)), .text(Self.iso(e.end)), .text(source),
                          .int(e.hasConferenceLink ? 1 : 0)])
            }
            let ids = Set(wanted.map(\.id))
            let st = try state(day: d.id)
            for (id, k) in known where !ids.contains(id) {
                if let line = k.line, st.isOpen(line) {
                    try append(day: d.id, at: now, kind: .done, line: line, origin: "meeting_removed")
                }
                try store.run("DELETE FROM meeting WHERE day_id = ? AND event_id = ?", [.text(d.id), .text(id)])
            }
        }
    }

    /// Opens a meeting line at its event's start (or the Day's open, if later) and
    /// marks it done at the event's end, each at its own instant once it has passed.
    /// A meeting that ended early (`endMeetings`) is done already and stays as it ended.
    public func tickMeetings(now: Date) throws {
        guard let d = try currentDay() else { return }
        let t = now.timeIntervalSince1970
        for m in try meetings(day: d.id) {
            if m.line == nil, m.event.start <= t, m.event.end > d.openedAt.timeIntervalSince1970 {
                let at = Date(timeIntervalSince1970: max(m.event.start, d.openedAt.timeIntervalSince1970))
                try store.transaction {
                    let line = try newLine(day: d.id, at: at, name: m.event.title, source: "calendar", session: nil)
                    try append(day: d.id, at: at, kind: .open, line: line, origin: "calendar")
                    try store.run("UPDATE meeting SET line_id = ? WHERE day_id = ? AND event_id = ?",
                                  [.text(line), .text(d.id), .text(m.event.id)])
                }
            }
        }
        let st = try state(day: d.id)
        for m in try meetings(day: d.id) {
            guard let line = m.line, st.isOpen(line) else { continue }
            if m.actual {
                if m.event.end <= t {
                    try append(day: d.id, at: Date(timeIntervalSince1970: m.event.end), kind: .done, line: line, origin: "meeting_end")
                }
                continue
            }
            let call = try meetingCall(m, at: t)
            // A call that goes on during an interval is the meeting: the interval ends where it began.
            if let c = call, c.on, t - c.start >= Self.callS, let iv = try intervals(day: d.id).last(where: { $0.end == nil }),
               iv.line != line {
                try endInterval(iv, at: max(iv.start, c.start, m.event.start), by: "meeting")
            }
            if let c = call, c.on {
                // The call runs past the calendar's end: so does the meeting.
                if t >= m.event.end - 2 { try moveEnd(m, to: t + 60, day: d.id) }
                continue
            }
            guard t >= m.event.end else { continue }
            // With an interval running, nobody is asked: the meeting ends with its event.
            if try intervals(day: d.id).contains(where: { $0.end == nil && $0.line != line }) {
                try append(day: d.id, at: Date(timeIntervalSince1970: m.event.end), kind: .done, line: line, origin: "meeting_end")
            } else if let c = call, try !stillHolds(m, after: c.end), t - c.end >= Self.callQuietS {
                try append(day: d.id, at: Date(timeIntervalSince1970: min(m.event.end, c.end)), kind: .done, line: line, origin: "meeting_end")
            } else if t >= m.event.end + Self.overS {
                try append(day: d.id, at: Date(timeIntervalSince1970: m.event.end), kind: .done, line: line, origin: "meeting_end")
            }
        }
    }

    /// A call this long is one, a microphone free this long has left it, and a meeting
    /// past its calendar end nobody answers for ends there after this long.
    static let callS: Double = 20
    static let callQuietS: Double = 60
    static let overS: Double = 600

    /// The call inside a meeting: from five minutes before its event on, the stretch of a
    /// call app running the microphone, its pauses under a minute joined.
    func meetingCall(_ m: MeetingRow, at t: Double) throws -> (start: Double, end: Double, on: Bool)? {
        let from = m.event.start - 300
        var call: (start: Double, end: Double)?
        for r in try store.rows("SELECT start_at, end_at FROM presence_span WHERE kind = 'call' AND end_at >= ? AND start_at <= ? ORDER BY start_at",
                                [.text(Self.iso(from)), .text(Self.iso(t))]) {
            guard let s = Self.t(r["start_at"]), let e = Self.t(r["end_at"]) else { continue }
            if let c = call, s - c.end < Self.callQuietS { call = (c.start, max(c.end, e)) }
            // A later, shorter stretch is no call of its own: a few words dictated in a browser.
            else if call == nil || e - s >= Self.callS { call = (s, e) }
        }
        guard let c = call, c.end - c.start >= Self.callS else { return nil }
        return (c.start, c.end, t - c.end < 5)
    }

    /// "Still in it" was pressed after the call had stopped at `end`.
    func stillHolds(_ m: MeetingRow, after end: Double) throws -> Bool {
        try (store.rows("SELECT value FROM meta WHERE key = ?", [.text("meeting_still/\(m.event.id)")]).first?["value"] as? String)
            .flatMap(Clock.parse).map { $0.timeIntervalSince1970 >= end } ?? false
    }

    func moveEnd(_ m: MeetingRow, to end: Double, day: String) throws {
        try store.run("UPDATE meeting SET end_at = ? WHERE day_id = ? AND event_id = ?", [.text(Self.iso(end)), .text(day), .text(m.event.id)])
    }

    /// The meetings running at `t`: the line is open, which past the calendar's end it
    /// stays until the question about it is answered or lapses.
    func runningMeetings(day: String, at t: Double) throws -> [MeetingRow] {
        let st = try state(day: day)
        return try meetings(day: day).filter { $0.event.start <= t && t < $0.event.end + ($0.actual ? 0 : Self.overS) && st.isOpen($0.line) }
    }

    /// What to ask about a running meeting: nothing while its call is on, and for a
    /// minute after it.
    func meetingAsk(_ m: MeetingRow, at t: Double) throws -> (ask: String?, call: Bool) {
        let c = try meetingCall(m, at: t)
        if let c, c.on { return (nil, true) }
        if t >= m.event.end { return ("over", false) }
        if let c, t - c.end >= Self.callQuietS, try !stillHolds(m, after: c.end) { return ("ended", false) }
        return (nil, false)
    }

    /// Ends every meeting running at `t` there: its line is marked done, which is where
    /// the ledger ends the meeting, and never past the calendar's end, where nobody said
    /// it went on. The early ends call this: an interval's start (`meeting_interval`;
    /// `except` keeps a meeting whose own line the interval is on), a break Tim takes
    /// (`meeting_break`), and Meeting done (`meeting_done`). Returns the lines it ended.
    @discardableResult
    func endMeetings(_ d: DayRow, at t: Date, origin: String, except: String? = nil) throws -> [String] {
        var out: [String] = []
        for m in try runningMeetings(day: d.id, at: t.timeIntervalSince1970) {
            guard let line = m.line, line != except else { continue }
            try append(day: d.id, at: min(t, Date(timeIntervalSince1970: m.event.end)), kind: .done, line: line, origin: origin)
            out.append(line)
        }
        return out
    }

    /// Meeting done: the running meeting ends now, past its calendar end too; a call
    /// that stopped before ends it where it stopped. Refused when none runs.
    public func meetingDone(at t: Date = Date()) throws {
        let d = try writableDay(at: t), now = t.timeIntervalSince1970
        try store.transaction {
            let running = try runningMeetings(day: d.id, at: now)
            guard !running.isEmpty else { throw BookError.invalid("no meeting is running") }
            for m in running {
                guard let line = m.line else { continue }
                var end = now
                if let c = try meetingCall(m, at: now), !c.on, try !stillHolds(m, after: c.end) { end = max(m.event.start, c.end) }
                if end > m.event.end { try moveEnd(m, to: end, day: d.id) }
                try append(day: d.id, at: Date(timeIntervalSince1970: end), kind: .done, line: line, origin: "meeting_done")
            }
        }
    }

    /// Still in the meeting: the question goes, and past the calendar's end the meeting
    /// runs fifteen minutes more before it is asked again.
    public func meetingStill(at t: Date = Date()) throws {
        let d = try writableDay(at: t), now = t.timeIntervalSince1970
        guard let m = try runningMeetings(day: d.id, at: now).last else { throw BookError.invalid("no meeting is running") }
        try store.transaction {
            try store.run("INSERT OR REPLACE INTO meta(key, value) VALUES (?, ?)", [.text("meeting_still/\(m.event.id)"), .text(Clock.iso(t))])
            if now >= m.event.end - 60 { try moveEnd(m, to: now + 900, day: d.id) }
        }
    }

    /// A meeting that began during an interval takes over: the interval ends now.
    public func meetingStart(at t: Date = Date()) throws {
        let d = try writableDay(at: t), now = t.timeIntervalSince1970
        guard try !runningMeetings(day: d.id, at: now).isEmpty else { throw BookError.invalid("no meeting is running") }
        guard let iv = try intervals(day: d.id).last(where: { $0.end == nil }) else { return }
        try endInterval(iv, at: now, by: "meeting")
    }

    // MARK: Reassignment

    /// Moves the active time inside `[from, to)` to a line of the open Day, including
    /// a line that opened after the block. Appended as a correction; the observations
    /// stay as they are. A span in a released Day fails: released Days are frozen.
    public func reassign(from: Date, to: Date, line ref: String, at t: Date = Date()) throws -> DayLedger {
        guard to > from else { throw BookError.invalid("a block needs an end after its start") }
        if let d = try day(containing: from), d.releasedAt != nil { throw BookError.frozen(d.id) }
        let d = try writableDay(at: t)
        guard from >= d.openedAt, to <= t else {
            throw BookError.invalid("the block must lie inside the open Day \(d.id), up to now")
        }
        let line = try resolveLine(ref, day: d.id)
        try store.run("INSERT INTO reassign(day_id, start_at, end_at, to_line, at, origin) VALUES (?,?,?,?,?,?)",
                      [.text(d.id), .text(Clock.iso(from)), .text(Clock.iso(to)), .text(line), .text(Clock.iso(t)),
                       .text("manual")])
        return try ledger(d, now: t)
    }

    // MARK: Manual blocks

    /// `wer add`: logs work (on the open line of that name, or a new line open for
    /// the block) or sports (rest, on no line) between two instants of the open Day. A
    /// work block over time already active on a line is refused, so nothing counts twice.
    @discardableResult
    public func addManual(name: String, from: Date, to: Date, kind: String, at t: Date = Date()) throws -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw BookError.invalid("a block needs a name") }
        guard ["work", "sports"].contains(kind) else { throw BookError.invalid("kind is work or sports") }
        guard to > from else { throw BookError.invalid("a block needs an end after its start") }
        if let d = try day(containing: from), d.releasedAt != nil { throw BookError.frozen(d.id) }
        let d = try writableDay(at: t)
        guard from >= d.openedAt, to <= t else {
            throw BookError.invalid("the block must lie inside the open Day \(d.id), up to now")
        }
        var line: String?
        if kind == "work" {
            let l = try ledger(d, now: t)
            let taken = SpanSet(l.intervals.map { Span($0.start, $0.end) })
            let block = SpanSet([Span(from.timeIntervalSince1970, to.timeIntervalSince1970)])
            if taken.intersect(block).total > 0 {
                throw BookError.invalid("the block overlaps time already active on a line")
            }
            let p = try presence(d, now: t)
            if SpanSet(p.breaks + p.locked + p.dayLocked).intersect(block).total > 0 {
                throw BookError.invalid("the block overlaps a break or a lock, which count as rest")
            }
            let st = try state(day: d.id)
            let names = try lineNames(day: d.id, ledger: l)
            let key = Averages.nameKey(trimmed)
            if let existing = st.openLines.first(where: { Averages.nameKey(names[$0]?.name ?? "") == key }) {
                line = existing
            } else {
                line = try store.transaction {
                    let id = try newLine(day: d.id, at: from, name: trimmed, source: "manual", session: nil)
                    try append(day: d.id, at: from, kind: .open, line: id, origin: "manual_add")
                    try append(day: d.id, at: to, kind: .done, line: id, origin: "manual_add")
                    return id
                }
            }
        }
        try store.run("""
            INSERT INTO manual_block(day_id, line_id, name, kind, start_at, end_at, origin, recorded_at) VALUES (?,?,?,?,?,?,?,?)
            """, [.text(d.id), .text(line), .text(trimmed), .text(kind), .text(Clock.iso(from)), .text(Clock.iso(to)),
                  .text("manual"), .text(Clock.iso(t))])
        return line
    }

    /// Sports blocks of a Day, for the Today report (rest, on no line).
    public func sportsBlocks(day: String) throws -> [(name: String, span: Span)] {
        try store.rows("SELECT * FROM manual_block WHERE day_id = ? AND kind = 'sports' ORDER BY start_at", [.text(day)])
            .compactMap { r in
                guard let s = Self.t(r["start_at"]), let e = Self.t(r["end_at"]) else { return nil }
                return (r["name"] as? String ?? "", Span(s, e))
            }
    }
}

/// What the calendar reader does on a tick, decided apart from EventKit so each case is
/// tested: off, not authorized (it never asks), waiting for its next read, no open Day,
/// a failure reading the Day, or a read. A configured calendar that is not found fails
/// the read with the missing ids named, before anything is queried or ingested, so a
/// partial result never replaces the meetings; with none configured every calendar is
/// read, and no calendar at all fails too, since an empty list is never passed on.
public enum CalendarPlan {
    public enum Step: Equatable {
        case report(String)
        /// Not due yet; nothing to say.
        case wait
        case read(dayId: String, calendars: [String])
    }

    public static func step(enabled: Bool, authorized: Bool, authorization: String, lastRead: Date?, now: Date,
                            interval: TimeInterval = 60, day: Result<DayBook.DayRow?, Error>,
                            configured: [String], available: [String]) -> Step {
        guard enabled else { return .report("calendar: off (settings calendar.enabled is false)") }
        guard authorized else {
            return .report("calendar: enabled but not authorized (\(authorization)); the grant is the person's call, nothing is asked")
        }
        if let last = lastRead, now.timeIntervalSince(last) < interval { return .wait }
        switch day {
        case .failure(let e): return .report("calendar: cannot read the open Day: \(e)")
        case .success(nil): return .report("calendar: no open Day")
        case .success(let d?):
            let missing = configured.filter { !available.contains($0) }
            if !missing.isEmpty {
                return .report("calendar: configured calendar(s) not found: \(missing.joined(separator: ", ")); nothing read")
            }
            let use = configured.isEmpty ? available : configured
            if use.isEmpty { return .report("calendar: no calendars available; nothing read") }
            return .read(dayId: d.id, calendars: use)
        }
    }
}
