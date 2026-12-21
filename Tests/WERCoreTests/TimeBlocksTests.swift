import Foundation
import Testing
@testable import WERCore

// Backlog 063: `wer import blocks` reads the time-block ledger.

private let bangkok = TimeZone(identifier: "Asia/Bangkok")!
/// 2026-10-03 and 2026-10-04 in UTC; a Day releases at 23:00 UTC (06:00 in Bangkok).
private func at(_ s: String, day: Int = 3) -> Date { Clock.parse("2026-10-0\(day)T\(s).000Z")! }
private func secs(_ s: String, day: Int = 3) -> Double { at(s, day: day).timeIntervalSince1970 }
private let early = Clock.parse("2026-10-01T00:00:00Z")!

private func book(_ env: TestEnv) throws -> DayBook {
    let b = try DayBook(store: env.store, paths: env.paths, now: early)
    b.timeZone = { bangkok }
    return b
}

private func typing(_ b: DayBook, _ a: String, _ e: String, day: Int = 3) throws {
    var t = at(a, day: day)
    while t <= at(e, day: day) {
        try b.recordSample(now: t, idleAny: 0, idleKey: 0, locked: false, displayAsleep: false)
        t = t.addingTimeInterval(30)
    }
}

private func block(_ id: String, _ kind: TimeBlock.Kind, _ name: String, _ from: String, _ to: String, day: Int = 3,
                   confirmed: Bool = true) -> TimeBlock {
    TimeBlock(id: id, kind: kind, name: name, start: secs(from, day: day), end: secs(to, day: day), confirmed: confirmed)
}

/// A released Day on 3 October with a calendar meeting 05:00-05:30, then the next Day open.
private func pastDay(_ env: TestEnv) throws -> DayBook {
    let b = try book(env)
    try typing(b, "03:00:00", "04:00:00")
    try b.ingestEvents([CalendarEvent(id: "ev1", title: "Weekly sync", start: secs("05:00:00"), end: secs("05:30:00"),
                                      hasAttendees: true, hasConferenceLink: true)], source: "test", now: at("04:00:00"))
    try b.tickMeetings(now: at("05:00:00"))
    try b.tickMeetings(now: at("05:30:00"))
    try typing(b, "05:30:00", "06:00:00")
    try b.releaseDue(now: at("23:00:01"))
    try typing(b, "02:00:00", "03:00:00", day: 4)
    return b
}

struct TimeBlockParse {
    @Test func theLedgerReadsWithItsOffsets() throws {
        let data = Data("""
            {"blocks": [{"id": "blk_example_call-with-a-client", "kind": "meeting", "name": "Call with a client",
              "start": "2026-11-17T20:30:00+07:00", "end": "2026-11-17T21:00:00+07:00", "status": "confirmed",
              "source": "manual entry", "ref": null, "recorded_at": "2026-11-18T14:30:00+07:00"},
             {"id": "b2", "kind": "other", "name": "Lunch out", "start": "2026-11-17T12:50:00+07:00",
              "end": "2026-11-17T13:50:00+07:00", "status": "unconfirmed"}]}
            """.utf8)
        let blocks = try TimeBlock.parse(data)
        #expect(blocks.count == 2)
        #expect(blocks[0].kind == .meeting && blocks[0].start == Clock.parse("2026-11-17T13:30:00Z")!.timeIntervalSince1970)
        #expect(blocks[0].origin == "ledger:blk_example_call-with-a-client" && blocks[0].confirmed && !blocks[1].confirmed)
    }

    @Test func aRowThatDoesNotReadFailsTheRead() {
        func rows(_ r: [String: Any]) -> [[String: Any]] {
            [["id": "a", "kind": "sports", "name": "Run", "start": "2026-11-17T06:00:00+07:00",
              "end": "2026-11-17T06:45:00+07:00", "status": "confirmed"].merging(r) { _, n in n }]
        }
        #expect(throws: TimeBlock.ParseError.self) { try TimeBlock.parse(rows(["start": "2026-11-17T06:00:00"])) }
        #expect(throws: TimeBlock.ParseError.self) { try TimeBlock.parse(rows(["kind": "nap"])) }
        #expect(throws: TimeBlock.ParseError.self) { try TimeBlock.parse(rows(["status": "maybe"])) }
        #expect(throws: TimeBlock.ParseError.self) { try TimeBlock.parse(rows(["end": "2026-11-17T05:00:00+07:00"])) }
        #expect(throws: TimeBlock.ParseError.self) { try TimeBlock.parse(rows([:]) + rows([:])) }
        #expect(throws: TimeBlock.ParseError.self) { try TimeBlock.parse(Data("[]".utf8)) }
    }
}

struct TimeBlockImport {
    /// A meeting block corrects the calendar meeting it overlaps on a released Day, and
    /// that Day's rest and day line take the block's times.
    @Test func aMeetingBlockCorrectsTheCalendarMeetingOfAPastDay() throws {
        let env = try TestEnv()
        let b = try pastDay(env)
        let r = try b.importBlocks([block("m1", .meeting, "Client sync", "05:03:00", "05:41:00")], at: at("04:00:00", day: 4))
        #expect(r.map(\.action) == [.imported] && r.first?.day == "2026-10-03")
        let m = try #require(try b.meetings(day: "2026-10-03").first)
        #expect(m.event.start == secs("05:03:00") && m.event.end == secs("05:41:00") && m.actual && m.event.id == "ev1")
        // The span runs to the block's end, past the line's done at the calendar's 05:30.
        let d = try #require(try b.day(id: "2026-10-03"))
        #expect(try b.meetingSpans(d) == [Span(secs("05:03:00"), secs("05:41:00"))])
        let l = try b.ledger(d, now: d.releasedAt!)
        #expect(l.meetings.first?.start == secs("05:03:00") && l.meetings.first?.end == secs("05:41:00"))
        let f = try #require(try b.strip(day: "2026-10-03").flow)
        #expect(f.dayLine.contains { $0.kind == .meeting && $0.start == secs("05:03:00") && $0.end == secs("05:41:00") })
        #expect(env.count("SELECT count(*) FROM time_block WHERE event_start = '\(Clock.iso(at("05:00:00")))'") == 1)
    }

    @Test func aMeetingWithNoMatchBecomesAMeetingOfItsOwn() throws {
        let env = try TestEnv()
        let b = try pastDay(env)
        let r = try b.importBlocks([block("m2", .meeting, "Supplier call", "08:00:00", "08:30:00")], at: at("04:00:00", day: 4))
        #expect(r.first?.action == .imported)
        let m = try #require(try b.meetings(day: "2026-10-03").first { $0.event.id == "ledger:m2" })
        let line = try #require(m.line)
        #expect(m.event.title == "Supplier call" && m.actual)
        #expect(env.count("SELECT count(*) FROM line_action WHERE line_id = '\(line)' AND origin = 'ledger:m2'") == 2)
        let d = try #require(try b.day(id: "2026-10-03"))
        #expect(try b.meetingSpans(d).contains(Span(secs("08:00:00"), secs("08:30:00"))))
        // Screen time in full: half an hour earns six minutes of rest.
        let f = try #require(try b.strip(day: "2026-10-03").flow)
        #expect(f.dayLine.contains { $0.kind == .meeting && $0.start == secs("08:00:00") })
    }

    /// Sports and other blocks are rest under their own names, on no line.
    @Test func theCollectorImportsTheLedgerWhenItChangesAndSaysWhenItIsMissing() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "04:00:00")
        let ledger = env.root.appendingPathComponent("ledger.json")
        func write(_ end: String, stamp: Date) throws {
            try Data("""
                {"blocks": [{"id": "s1", "kind": "sports", "name": "Easy run", "start": "2026-10-03T03:10:00Z",
                  "end": "2026-10-03T\(end)Z", "status": "confirmed"}]}
                """.utf8).write(to: ledger)
            try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: ledger.path)
        }
        try write("03:40:00", stamp: at("03:50:00"))
        let runner = DayRunner(collector: env.collector, book: b)
        func tick(_ t: Date) -> [String] {
            runner.tick(.init(now: t, idleAny: 0, idleKey: 0, locked: false, displayAsleep: false, frontmost: nil))
        }
        // No ledger set: nothing is read.
        #expect(tick(at("04:00:00")).isEmpty)
        #expect(env.count("SELECT count(*) FROM manual_block WHERE origin = 'ledger:s1'") == 0)
        try b.settingsSet(key: "time_blocks.ledger", value: ledger.path)
        #expect(tick(at("04:00:05")).isEmpty)
        #expect(env.count("SELECT count(*) FROM manual_block WHERE origin = 'ledger:s1'") == 1)
        // A new end in the file replaces the block at the next tick.
        try write("03:45:00", stamp: at("04:00:07"))
        #expect(tick(at("04:00:10")).isEmpty)
        #expect(env.count("SELECT count(*) FROM manual_block WHERE origin = 'ledger:s1' AND end_at LIKE '%03:45:00%'") == 1)
        // A ledger that is gone is an error, not a quiet skip.
        try FileManager.default.removeItem(at: ledger)
        #expect(tick(at("04:00:15")).contains { $0.contains("time_blocks.ledger") })
    }

    @Test func sportsAndOtherBlocksAreRestOnTheirDay() throws {
        let env = try TestEnv()
        let b = try pastDay(env)
        let d = try #require(try b.day(id: "2026-10-03"))
        try b.importBlocks([block("s1", .sports, "Easy run", "10:00:00", "10:45:00"),
                            block("o1", .other, "Lunch out", "12:00:00", "13:00:00")], at: at("04:00:00", day: 4))
        #expect(env.count("SELECT count(*) FROM manual_block WHERE kind = 'sports' AND origin = 'ledger:s1' AND line_id IS NULL") == 1)
        #expect(env.count("SELECT count(*) FROM manual_block WHERE kind = 'other' AND name = 'Lunch out'") == 1)
        let p = try b.presence(d, now: d.releasedAt!)
        #expect(p.breaks.contains(Span(secs("10:00:00"), secs("10:45:00"))) && p.breaks.contains(Span(secs("12:00:00"), secs("13:00:00"))))
        let f = try #require(try b.strip(day: "2026-10-03").flow)
        #expect(f.dayLine.contains { $0.kind == .rest && $0.start == secs("10:00:00") && $0.end == secs("10:45:00") })
    }

    @Test func aBlockWithInputUnderItRepaysInsteadOfEarning() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "05:00:00")
        let d = try #require(try b.currentDay())
        let owed = try b.flowContext(d, now: at("05:00:00")).due
        try b.importBlocks([block("s2", .sports, "Ride", "04:00:00", "04:30:00")], at: at("05:00:00"))
        let after = try b.flowContext(d, now: at("05:00:00")).due
        // Half an hour no longer earns 360 s and repays 1800 s instead, down to the floor of what came after.
        #expect(owed - after > 300)
    }

    @Test func unconfirmedBlocksWaitAndAnImportedOneIsSkipped() throws {
        let env = try TestEnv()
        let b = try pastDay(env)
        let blocks = [block("s1", .sports, "Easy run", "10:00:00", "10:45:00"),
                      block("u1", .other, "Lunch out", "12:00:00", "13:00:00", confirmed: false)]
        #expect(try b.importBlocks(blocks, at: at("04:00:00", day: 4)).map(\.action) == [.imported, .waits])
        #expect(try b.importBlocks(blocks, at: at("04:01:00", day: 4)).map(\.action) == [.skipped, .waits])
        #expect(env.count("SELECT count(*) FROM manual_block") == 1)
    }

    /// An id that comes back with new times replaces what the earlier import wrote.
    @Test func newTimesReplaceTheEarlierImport() throws {
        let env = try TestEnv()
        let b = try pastDay(env)
        try b.importBlocks([block("s1", .sports, "Easy run", "10:00:00", "10:45:00"),
                            block("m1", .meeting, "Sync", "05:03:00", "05:41:00")], at: at("04:00:00", day: 4))
        let r = try b.importBlocks([block("s1", .sports, "Easy run", "10:00:00", "10:41:00"),
                                    block("m1", .meeting, "Sync", "05:02:00", "05:35:00")], at: at("04:05:00", day: 4))
        #expect(r.map(\.action) == [.replaced, .replaced])
        #expect(env.count("SELECT count(*) FROM manual_block WHERE origin = 'ledger:s1' AND end_at = '\(Clock.iso(at("10:41:00")))'") == 1)
        #expect(env.count("SELECT count(*) FROM manual_block") == 1)
        let m = try #require(try b.meetings(day: "2026-10-03").first)
        #expect(m.event.start == secs("05:02:00") && m.event.end == secs("05:35:00"))
        // The calendar's own times stay on record for a later correction.
        #expect(env.count("SELECT count(*) FROM time_block WHERE id = 'm1' AND event_start = '\(Clock.iso(at("05:00:00")))'") == 1)
    }

    @Test func aDryRunWritesNothing() throws {
        let env = try TestEnv()
        let b = try pastDay(env)
        let r = try b.importBlocks([block("s1", .sports, "Easy run", "10:00:00", "10:45:00"),
                                    block("m1", .meeting, "Sync", "05:03:00", "05:41:00")], dryRun: true, at: at("04:00:00", day: 4))
        #expect(r.map(\.action) == [.imported, .imported])
        #expect(env.count("SELECT count(*) FROM manual_block") == 0 && env.count("SELECT count(*) FROM time_block") == 0)
        #expect(try b.meetings(day: "2026-10-03").first?.event.start == secs("05:00:00"))
    }

    /// Two meeting blocks that touch two events each find the one each overlaps most.
    @Test func eachMeetingBlockTakesTheEventItOverlapsMost() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:10:00")
        try b.ingestEvents([CalendarEvent(id: "client", title: "Client call", start: secs("04:00:00"), end: secs("04:30:00"),
                                          hasAttendees: true, hasConferenceLink: true),
                            CalendarEvent(id: "review", title: "Design review", start: secs("04:30:00"), end: secs("04:55:00"),
                                          hasAttendees: true, hasConferenceLink: true)], source: "test", now: at("03:10:00"))
        try b.tickMeetings(now: at("04:00:00"))
        try b.tickMeetings(now: at("04:30:00"))
        try b.tickMeetings(now: at("04:55:00"))
        try typing(b, "04:55:00", "05:30:00")
        try b.importBlocks([block("c", .meeting, "Client call", "04:03:00", "04:31:00"),
                            block("r", .meeting, "Design review", "04:31:00", "04:45:00")], at: at("05:30:00"))
        let ms = Dictionary(uniqueKeysWithValues: try b.meetings(day: "2026-10-03").map { ($0.event.id, $0.event) })
        #expect(ms["client"]?.start == secs("04:03:00") && ms["client"]?.end == secs("04:31:00"))
        #expect(ms["review"]?.start == secs("04:31:00") && ms["review"]?.end == secs("04:45:00"))
    }

    @Test func aBlockGoesToTheDayOfItsDateAndOneNotEndedIsOutside() throws {
        let env = try TestEnv()
        let b = try pastDay(env)
        // 06:10-06:40 in Bangkok on 4 October, before that Day opened at 09:00 and after
        // 3 October's Day released at 06:00: the date it happened on is 4 October (152).
        let r = try b.importBlocks([block("x", .sports, "Run", "23:10:00", "23:40:00"),
                                    block("y", .sports, "Run", "03:30:00", "05:00:00", day: 4)], at: at("04:00:00", day: 4))
        #expect(r.map(\.action) == [.imported, .outside])
        #expect(r.first?.day == "2026-10-04")
        #expect(env.count("SELECT count(*) FROM manual_block WHERE origin = 'ledger:x' AND day_id = '2026-10-04'") == 1)
    }

    @Test func aRunThatStartsInThePreviousDaysWindowStillGoesToItsDate() throws {
        let env = try TestEnv()
        let b = try pastDay(env)
        // 05:40-06:20 in Bangkok on 4 October: 20 minutes lie in 3 October's window, which
        // ran to 06:00, and none in 4 October's, which opened at 09:00. The date decides.
        let r = try b.importBlocks([block("run", .sports, "Run", "22:40:00", "23:20:00")], at: at("04:00:00", day: 4))
        #expect(r.first?.action == .imported && r.first?.day == "2026-10-04")
    }

    @Test func aBlockImportedOnTheWrongDayMovesToItsDate() throws {
        let env = try TestEnv()
        let b = try pastDay(env)
        // As the earlier rule wrote it: on 3 October.
        try env.store.run("""
            INSERT INTO time_block(id, kind, name, start_at, end_at, day_id, imported_at) VALUES ('run','sports','Run',?,?,'2026-10-03',?)
            """, [.text(Clock.iso(at("22:40:00"))), .text(Clock.iso(at("23:20:00"))), .text(Clock.iso(at("23:30:00")))])
        try env.store.run("""
            INSERT INTO manual_block(day_id, line_id, name, kind, start_at, end_at, origin, recorded_at) VALUES ('2026-10-03',NULL,'Run','sports',?,?,'ledger:run',?)
            """, [.text(Clock.iso(at("22:40:00"))), .text(Clock.iso(at("23:20:00"))), .text(Clock.iso(at("23:30:00")))])
        let r = try b.importBlocks([block("run", .sports, "Run", "22:40:00", "23:20:00")], at: at("04:00:00", day: 4))
        #expect(r.first?.action == .replaced && r.first?.day == "2026-10-04")
        #expect(env.count("SELECT count(*) FROM manual_block WHERE origin = 'ledger:run'") == 1)
        #expect(env.count("SELECT count(*) FROM manual_block WHERE origin = 'ledger:run' AND day_id = '2026-10-04'") == 1)
    }
}
