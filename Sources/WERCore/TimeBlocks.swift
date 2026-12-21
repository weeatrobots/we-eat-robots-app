import Foundation

/// One block of the time-block ledger (backlog 063): a meeting, a sports
/// activity, or another activity, with the times it actually ran. The ledger is a
/// JSON file with a `blocks` array, written by another tool; the app reads it and
/// never writes to it.
public struct TimeBlock: Sendable, Equatable {
    public enum Kind: String, Sendable { case meeting, sports, other }

    public var id: String
    public var kind: Kind
    public var name: String
    public var start: Double
    public var end: Double
    /// Unconfirmed rows wait until the ledger marks them confirmed.
    public var confirmed: Bool

    public init(id: String, kind: Kind, name: String, start: Double, end: Double, confirmed: Bool = true) {
        self.id = id; self.kind = kind; self.name = name; self.start = start; self.end = end; self.confirmed = confirmed
    }

    public var span: Span { Span(start, end) }
    /// The prefix of every origin the import records.
    public static let originPrefix = "ledger:"
    /// What the import records as each row's origin.
    public var origin: String { "\(TimeBlock.originPrefix)\(id)" }

    public struct ParseError: Error, CustomStringConvertible {
        public var description: String
    }

    /// The ledger's blocks, `{"blocks": [...]}`. A row that does not read (a missing
    /// field, an unknown kind or status, a time without its offset, an end not after
    /// its start, an id used twice) fails the whole read, with the row named.
    public static func parse(_ data: Data) throws -> [TimeBlock] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = obj["blocks"] as? [[String: Any]] else {
            throw ParseError(description: "the ledger does not hold {\"blocks\": [...]}")
        }
        return try parse(rows)
    }

    public static func parse(_ rows: [[String: Any]]) throws -> [TimeBlock] {
        var seen: Set<String> = []
        return try rows.enumerated().map { i, r in
            let id = r["id"] as? String ?? ""
            func fail(_ m: String) -> ParseError { ParseError(description: "block \(id.isEmpty ? "#\(i + 1)" : id): \(m)") }
            guard !id.isEmpty else { throw fail("no id") }
            guard seen.insert(id).inserted else { throw fail("the id is used twice") }
            guard let kind = (r["kind"] as? String).flatMap(Kind.init(rawValue:)) else { throw fail("kind is meeting, sports, or other") }
            let name = (r["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { throw fail("no name") }
            guard let start = instant(r["start"]), let end = instant(r["end"]) else {
                throw fail("start and end are ISO times with their offset")
            }
            guard end > start else { throw fail("the end is not after the start") }
            let status = r["status"] as? String ?? ""
            guard ["confirmed", "unconfirmed"].contains(status) else { throw fail("status is confirmed or unconfirmed") }
            return TimeBlock(id: id, kind: kind, name: name, start: start, end: end, confirmed: status == "confirmed")
        }
    }

    /// An ISO time that names its offset (`Z` or `+07:00`); a time without one is refused.
    static func instant(_ v: Any?) -> Double? {
        guard let s = v as? String, s.count > 19 else { return nil }
        let tail = s.dropFirst(19)
        guard tail.contains("Z") || tail.contains("+") || tail.contains("-") else { return nil }
        return Clock.parse(s)?.timeIntervalSince1970
    }
}

/// What the import did, or would do, with one block.
public struct BlockImport: Sendable, Equatable {
    public enum Action: String, Sendable {
        /// Written for the first time.
        case imported
        /// The id came back with new times or a new name: what the earlier import wrote is replaced.
        case replaced
        /// Imported before with the same times.
        case skipped
        /// Unconfirmed in the ledger.
        case waits
        /// No Day of the store holds its time, or it has not ended yet.
        case outside
        /// The replacement would undo a line the import opened; left as it was.
        case refused
    }

    public var id: String
    public var action: Action
    public var day: String?
    public var detail: String

    public init(id: String, action: Action, day: String?, detail: String) {
        self.id = id; self.action = action; self.day = day; self.detail = detail
    }
}

/// `wer import blocks`: the ledger's time blocks as the app's records (backlog 063).
/// A meeting that overlaps a calendar meeting of its Day corrects that meeting's start
/// and end; one with no match becomes a meeting of its own, on a line the import opens.
/// Each block goes to the Day of the date it happened on (backlog 152).
/// Sports and other blocks become rest under their own names (`manual_block`, kinds
/// `sports` and `other`, on no line). Each row records `ledger:<id>` as its origin, and
/// `time_block` keeps what each block wrote, so a block whose id comes back with new
/// times replaces it. Past Days take their blocks: the import is no `addManual`, which
/// keeps to the open Day.
extension DayBook {
    struct ImportedBlock {
        var id: String
        var kind: String
        var name: String
        var start: Double
        var end: Double
        var day: String
        var eventId: String?
        var eventStart: Double?
        var eventEnd: Double?
        var line: String?
    }

    func importedBlocks() throws -> [String: ImportedBlock] {
        var out: [String: ImportedBlock] = [:]
        for r in try store.rows("SELECT * FROM time_block") {
            guard let id = r["id"] as? String, let s = Self.t(r["start_at"]), let e = Self.t(r["end_at"]),
                  let day = r["day_id"] as? String else { continue }
            out[id] = ImportedBlock(id: id, kind: r["kind"] as? String ?? "", name: r["name"] as? String ?? "", start: s, end: e,
                                    day: day, eventId: r["event_id"] as? String, eventStart: Self.t(r["event_start"]),
                                    eventEnd: Self.t(r["event_end"]), line: r["line_id"] as? String)
        }
        return out
    }

    /// The calendar events whose times an imported block holds: their span is the
    /// block's, whatever their line did.
    func actualMeetings(day: String) throws -> Set<String> {
        Set(try store.rows("SELECT event_id FROM time_block WHERE day_id = ? AND event_id IS NOT NULL", [.text(day)])
            .compactMap { $0["event_id"] as? String })
    }

    /// Imports `blocks`; with `dryRun`, works it all out and writes nothing.
    @discardableResult
    public func importBlocks(_ blocks: [TimeBlock], dryRun: Bool = false, at t: Date = Date()) throws -> [BlockImport] {
        struct DryRun: Error { var report: [BlockImport] }
        do {
            return try store.transaction {
                let report = try writeBlocks(blocks, at: t)
                if dryRun { throw DryRun(report: report) }
                return report
            }
        } catch let d as DryRun {
            return d.report
        }
    }

    private func writeBlocks(_ blocks: [TimeBlock], at t: Date) throws -> [BlockImport] {
        let now = t.timeIntervalSince1970
        let days = try self.days()
        var done = try importedBlocks()
        var report: [BlockImport] = []
        var changed: [DayRow] = []
        for b in blocks.sorted(by: { $0.start != $1.start ? $0.start < $1.start : $0.id < $1.id }) {
            guard b.confirmed else {
                report.append(.init(id: b.id, action: .waits, day: done[b.id]?.day, detail: "unconfirmed"))
                continue
            }
            let earlier = done[b.id]
            // The Day of the date it happened on (backlog 152): the Day whose date, midnight
            // to midnight in its zone, holds most of the block's time. Only a block that
            // crosses midnight has two dates to choose from.
            let held = days.compactMap { d -> (DayRow, Double)? in
                guard let date = Self.dateSpan(d) else { return nil }
                let o = SpanSet([date]).intersect(SpanSet([b.span])).total
                return o > 0 ? (d, o) : nil
            }.max { $0.1 < $1.1 }?.0
            if let e = earlier, e.kind == b.kind.rawValue, e.name == b.name, abs(e.start - b.start) < 0.5, abs(e.end - b.end) < 0.5,
               e.day == held?.id {
                report.append(.init(id: b.id, action: .skipped, day: e.day, detail: "imported before"))
                continue
            }
            guard b.end <= now + 0.5 else {
                report.append(.init(id: b.id, action: .outside, day: nil, detail: "it has not ended yet"))
                continue
            }
            if let e = earlier, e.line != nil, e.kind != b.kind.rawValue || e.day != held?.id {
                report.append(.init(id: b.id, action: .refused, day: e.day,
                                    detail: "the import opened line \(e.line.map(DayExport.shortId) ?? "?") for it; a new kind or Day is the desk's to settle"))
                continue
            }
            if let e = earlier { try undo(e) }
            guard let d = held else {
                if earlier != nil { try store.run("DELETE FROM time_block WHERE id = ?", [.text(b.id)]); done[b.id] = nil }
                report.append(.init(id: b.id, action: .outside, day: nil, detail: "no Day for the date it happened on"))
                continue
            }
            let claimed = Set(done.values.filter { $0.id != b.id }.compactMap(\.eventId))
            var rec = ImportedBlock(id: b.id, kind: b.kind.rawValue, name: b.name, start: b.start, end: b.end, day: d.id,
                                    line: earlier?.line)
            var detail: String
            switch b.kind {
            case .sports, .other:
                try store.run("""
                    INSERT INTO manual_block(day_id, line_id, name, kind, start_at, end_at, origin, recorded_at) VALUES (?,?,?,?,?,?,?,?)
                    """, [.text(d.id), .text(nil), .text(b.name), .text(b.kind.rawValue), .text(Self.iso(b.start)), .text(Self.iso(b.end)),
                          .text(b.origin), .text(Clock.iso(t))])
                detail = "rest, \(b.kind.rawValue)"
            case .meeting:
                let match = try meetings(day: d.id)
                    .filter { !$0.event.id.hasPrefix(TimeBlock.originPrefix) && !claimed.contains($0.event.id) }
                    .map { ($0, SpanSet([Span($0.event.start, $0.event.end)]).intersect(SpanSet([b.span])).total) }
                    .filter { $0.1 > 0 }
                    .max { $0.1 < $1.1 }?.0
                // An earlier import's correction is undone above, so the row holds the calendar's times.
                if let m = match {
                    rec.eventId = m.event.id
                    rec.eventStart = m.event.start
                    rec.eventEnd = m.event.end
                    try store.run("UPDATE meeting SET start_at = ?, end_at = ? WHERE day_id = ? AND event_id = ?",
                                  [.text(Self.iso(b.start)), .text(Self.iso(b.end)), .text(d.id), .text(m.event.id)])
                    detail = "corrects \"\(m.event.title)\" (\(Self.clockRange(m.event.start, m.event.end, d))) to \(Self.clockRange(b.start, b.end, d))"
                    if m.line == nil && rec.line == nil {
                        rec.line = try openMeetingLine(d, name: m.event.title, block: b)
                        try store.run("UPDATE meeting SET line_id = ? WHERE day_id = ? AND event_id = ?",
                                      [.text(rec.line), .text(d.id), .text(m.event.id)])
                    } else if m.line == nil {
                        try store.run("UPDATE meeting SET line_id = ? WHERE day_id = ? AND event_id = ?",
                                      [.text(rec.line), .text(d.id), .text(m.event.id)])
                    }
                } else {
                    rec.eventId = b.origin
                    if rec.line == nil { rec.line = try openMeetingLine(d, name: b.name, block: b) }
                    try store.run("""
                        INSERT OR REPLACE INTO meeting(event_id, day_id, line_id, title, start_at, end_at, source) VALUES (?,?,?,?,?,?,?)
                        """, [.text(b.origin), .text(d.id), .text(rec.line), .text(b.name), .text(Self.iso(b.start)),
                              .text(Self.iso(b.end)), .text("ledger")])
                    detail = "a meeting of its own, \(Self.clockRange(b.start, b.end, d))"
                }
                if let l = rec.line, l != earlier?.line { detail += ", on line \(DayExport.shortId(l))" }
            }
            try store.run("""
                INSERT OR REPLACE INTO time_block(id, kind, name, start_at, end_at, day_id, event_id, event_start, event_end, line_id, imported_at)
                VALUES (?,?,?,?,?,?,?,?,?,?,?)
                """, [.text(rec.id), .text(rec.kind), .text(rec.name), .text(Self.iso(rec.start)), .text(Self.iso(rec.end)),
                      .text(rec.day), .text(rec.eventId), .text(rec.eventStart.map(Self.iso)), .text(rec.eventEnd.map(Self.iso)),
                      .text(rec.line), .text(Clock.iso(t))])
            done[b.id] = rec
            let outside = b.end - b.start - SpanSet([b.span]).intersect(SpanSet([window(d, now: t)])).total
            if outside >= 1 { detail += "; \(Int(outside.rounded()) / 60) min of it lie outside the Day" }
            report.append(.init(id: b.id, action: earlier == nil ? .imported : .replaced, day: d.id, detail: detail))
            changed.append(d)
            if let e = earlier, let old = days.first(where: { $0.id == e.day }) { changed.append(old) }
        }
        // The balance each later Day opened with follows the corrected Days; the start of
        // the day's picture of yesterday is built again.
        if let first = changed.min(by: { $0.openedAt < $1.openedAt }) {
            for d in days where d.openedAt > first.openedAt {
                try store.run("DELETE FROM meta WHERE key = ?", [.text("rest_carry/\(d.id)")])
            }
            yesterdayCache = nil
        }
        return report
    }

    /// Takes back what an earlier import of the block wrote, keeping a line it opened.
    private func undo(_ e: ImportedBlock) throws {
        try store.run("DELETE FROM manual_block WHERE origin = ?", [.text("\(TimeBlock.originPrefix)\(e.id)")])
        if let ev = e.eventId {
            if ev.hasPrefix(TimeBlock.originPrefix) {
                if e.line == nil { try store.run("DELETE FROM meeting WHERE event_id = ?", [.text(ev)]) }
            } else if let s = e.eventStart, let en = e.eventEnd {
                try store.run("UPDATE meeting SET start_at = ?, end_at = ? WHERE day_id = ? AND event_id = ?",
                              [.text(Self.iso(s)), .text(Self.iso(en)), .text(e.day), .text(ev)])
                if let l = e.line {
                    try store.run("UPDATE meeting SET line_id = NULL WHERE day_id = ? AND event_id = ? AND line_id = ?",
                                  [.text(e.day), .text(ev), .text(l)])
                }
            }
        }
        try store.run("DELETE FROM time_block WHERE id = ?", [.text(e.id)])
    }

    /// A meeting line for a block, opened at its start and done at its end, as the
    /// calendar's meetings are.
    private func openMeetingLine(_ d: DayRow, name: String, block b: TimeBlock) throws -> String {
        let line = try newLine(day: d.id, at: Date(timeIntervalSince1970: max(b.start, d.openedAt.timeIntervalSince1970)),
                               name: name, source: "calendar", session: nil)
        try append(day: d.id, at: Date(timeIntervalSince1970: max(b.start, d.openedAt.timeIntervalSince1970)), kind: .open,
                   line: line, origin: b.origin)
        try append(day: d.id, at: Date(timeIntervalSince1970: b.end), kind: .done, line: line, origin: b.origin)
        return line
    }

    /// A Day's date, midnight to midnight in its zone, from its label (`YYYY-MM-DD`).
    static func dateSpan(_ d: DayRow) -> Span? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = d.tz
        let p = d.label.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3, let start = cal.date(from: DateComponents(year: p[0], month: p[1], day: p[2])),
              let end = cal.date(byAdding: .day, value: 1, to: start) else { return nil }
        return Span(start.timeIntervalSince1970, end.timeIntervalSince1970)
    }

    static func clockRange(_ a: Double, _ b: Double, _ d: DayRow) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        f.timeZone = d.tz
        return "\(f.string(from: Date(timeIntervalSince1970: a)))-\(f.string(from: Date(timeIntervalSince1970: b)))"
    }
}
