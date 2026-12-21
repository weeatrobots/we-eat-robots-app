import Foundation
import Testing
@testable import WERCore

private let bangkok = TimeZone(identifier: "Asia/Bangkok")!
/// UTC; Bangkok is seven hours ahead, so a Day releases at 23:00 UTC.
private func at(_ s: String, day: String = "2026-10-03") -> Date { Clock.parse("\(day)T\(s).000Z")! }
private func secs(_ s: String, day: String = "2026-10-03") -> Double { at(s, day: day).timeIntervalSince1970 }
private let early = Clock.parse("2026-10-01T00:00:00Z")!

private func book(_ env: TestEnv, settings: [String: Any]? = nil) throws -> DayBook {
    if let settings { try JSONSerialization.data(withJSONObject: settings).write(to: env.paths.settings) }
    let b = try DayBook(store: env.store, paths: env.paths, now: early)
    b.timeZone = { bangkok }
    // This suite tests rules of Days counted in tasks, which earlier Days keep.
    b.newDayUnit = .tasks
    return b
}

/// Input every 30 seconds from `a` to `e` (inclusive), as the sampler records it.
private func typing(_ b: DayBook, _ a: String, _ e: String, day: String = "2026-10-03") throws {
    var t = at(a, day: day)
    while t <= at(e, day: day) {
        try b.recordSample(now: t, idleAny: 0, idleKey: 0, locked: false, displayAsleep: false)
        t = t.addingTimeInterval(30)
    }
}

private func flow(_ b: DayBook, _ t: String, day: String = "2026-10-03") throws -> Flow {
    try #require(try b.strip(now: at(t, day: day)).flow)
}

/// A chat as the collector stores it, with one prompt the user typed.
private func chat(_ env: TestEnv, _ id: String, title: String, promptAt: Date, headless: Bool = false) throws {
    try env.store.run("""
        INSERT OR IGNORE INTO session(id, config_dir, cwd, entrypoint, title, title_source, headless, first_seen, provenance)
        VALUES (?,?,?,'claude-desktop',?,'hook',?,?,'hook')
        """, [.text(id), .text(env.personal.path), .text(env.repo.path), .text(title), .int(headless ? 1 : 0),
              .text(Clock.iso(promptAt))])
    try env.store.run("INSERT INTO prompt(uuid, session_id, ts, kind, provenance) VALUES (?,?,?,'human','hook')",
                      [.text(UUID().uuidString), .text(id), .text(Clock.iso(promptAt))])
}

/// Item 040: the next interval is the last one again, and earlier tasks and chats are one pick away.
struct NextInterval {
    @Test func theNextIntervalCarriesItsTaskToANewDay() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:20:00")
        try b.startInterval(mode: .sprint, minutes: 10, task: "Tutorial draft", at: at("03:05:00"))
        try b.finishInterval(done: false, at: at("03:15:00"))
        var f = try flow(b, "03:16:00")
        #expect(f.prep.line == "L1" && f.prep.task == nil && f.prep.mode == .sprint && f.prep.plannedS == 600)
        #expect(f.earlier == [])

        // The next morning the Day has no line for it: the default is its name.
        try b.releaseDue(now: at("23:00:01"))
        try typing(b, "01:00:00", "01:02:00", day: "2026-10-04")
        f = try flow(b, "01:02:00", day: "2026-10-04")
        #expect(f.tasks.isEmpty && f.prep.line == nil)
        #expect(f.prep.task == "Tutorial draft" && f.prep.taskAt == secs("03:05:00"))
        #expect(f.prep.mode == .sprint && f.prep.plannedS == 600)
        #expect(f.earlier?.map(\.name) == ["Tutorial draft"] && f.earlier?.first?.kind == "named")

        // Starting on the name continues the same task; it leaves the earlier list.
        try b.startInterval(mode: .sprint, minutes: 10, task: "Tutorial draft", at: at("01:02:30", day: "2026-10-04"))
        f = try flow(b, "01:03:00", day: "2026-10-04")
        #expect(f.interval?.name == "Tutorial draft" && f.prep.line == "L1" && f.prep.task == nil)
        #expect(f.earlier == [])
        #expect(env.count("SELECT count(*) FROM task WHERE kind = 'named'") == 1)
    }

    @Test func aTaskThatIsDoneGivesWay() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:20:00")
        try b.startInterval(mode: .timebox, minutes: 25, task: "Inbox", at: at("03:05:00"))
        try b.finishInterval(done: true, at: at("03:15:00"))
        try b.releaseDue(now: at("23:00:01"))
        try typing(b, "01:00:00", "01:02:00", day: "2026-10-04")
        let f = try flow(b, "01:02:00", day: "2026-10-04")
        #expect(f.prep.line == nil && f.prep.task == nil)
        #expect(f.prep.mode == .timebox && f.prep.plannedS == 1500)
        #expect(f.earlier == [])
    }

    @Test func aChatFromAnEarlierDayIsFoundAndStartsAnInterval() throws {
        let env = try TestEnv()
        let b = try book(env)
        try chat(env, "chat-recent", title: "Outline the essay", promptAt: at("09:00:00", day: "2026-09-28"), headless: true)
        try chat(env, "chat-old", title: "Old notes", promptAt: at("09:00:00", day: "2026-09-10"))
        try typing(b, "03:00:00", "03:05:00")
        var f = try flow(b, "03:05:00")
        #expect(f.earlier == [.init(kind: "session", name: "Outline the essay", session: "chat-recent",
                                    at: secs("09:00:00", day: "2026-09-28"))])

        // Picked for an interval, the chat gets a line in the Day and becomes a task under its title.
        let iv = try b.startInterval(mode: .sprint, minutes: 10, session: "chat-recent", at: at("03:05:30"))
        f = try flow(b, "03:06:00")
        #expect(iv.line != nil && f.interval?.name == "Outline the essay")
        #expect(f.tasks.first?.kind == "named" && f.earlier == [])
        #expect(throws: DayBook.BookError.self) {
            try b.startInterval(mode: .sprint, minutes: 10, task: "A", session: "chat-recent", at: at("03:07:00"))
        }
    }

    @Test func anOpenChatTheUserTypedInIsListedThoughMarkedHeadless() throws {
        let env = try TestEnv()
        let b = try book(env)
        try chat(env, "typed", title: "Typed in", promptAt: at("09:00:00", day: "2026-10-01"), headless: true)
        try env.store.run("""
            INSERT INTO session(id, config_dir, cwd, entrypoint, title, title_source, headless, first_seen, provenance)
            VALUES ('scripted', ?, ?, 'sdk-cli', 'Scripted', 'hook', 1, 'x', 'hook')
            """, [.text(env.personal.path), .text(env.repo.path)])
        for (pid, s) in [(1, "typed"), (2, "scripted")] {
            try env.store.run("INSERT INTO registry(pid, session_id, bridge, seen_at) VALUES (?,?,0,'x')", [.int(pid), .text(s)])
        }
        try typing(b, "03:00:00", "03:05:00")
        let f = try flow(b, "03:05:00")
        #expect(f.idle.map(\.session) == ["typed"])
        #expect(f.earlier == [])                       // the open chat is listed once, among the open ones
    }

    @Test func meetingsAheadComeWithinTwoHours() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:05:00")
        func event(_ id: String, _ a: String, _ e: String) -> CalendarEvent {
            .init(id: id, title: id, start: secs(a), end: secs(e), hasAttendees: true, hasConferenceLink: true)
        }
        try b.ingestEvents([event("Soon", "04:00:00", "04:30:00"), event("Late", "06:00:00", "06:30:00")], source: "test", now: at("03:05:00"))
        let f = try flow(b, "03:05:00")
        #expect(f.ahead == [.init(name: "Soon", start: secs("04:00:00"), end: secs("04:30:00"))])
    }
}

/// Item 058: a click on one of the field's rows puts its task in today's list with
/// nothing started.
struct PickedTasks {
    @Test func aTaskFromAnEarlierDayJoinsTodaysListWithNoInterval() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:20:00")
        try b.startInterval(mode: .sprint, minutes: 10, task: "Tide report check", at: at("03:05:00"))
        try b.finishInterval(done: false, at: at("03:15:00"))
        try b.releaseDue(now: at("23:00:01"))
        try typing(b, "01:00:00", "01:02:00", day: "2026-10-04")
        var f = try flow(b, "01:02:00", day: "2026-10-04")
        #expect(f.tasks.isEmpty && f.earlier?.map(\.name) == ["Tide report check"])

        // The click's command, as the island sends it: the task continues under a line of today.
        let runner = DayRunner(collector: env.collector, book: b)
        let reply = runner.command(["cmd": "task", "action": "new", "name": "Tide report check"], now: at("01:02:10", day: "2026-10-04"))
        #expect(reply["line"] as? String == "L1")
        f = try flow(b, "01:02:20", day: "2026-10-04")
        #expect(f.tasks.map(\.name) == ["Tide report check"] && f.tasks.first?.id == "L1")
        #expect(f.tasks.first?.kind == "named" && f.tasks.first?.done == false && f.tasks.first?.totalS == 0)
        #expect(f.interval == nil && f.moment == .home && f.earlier == [])
        #expect(env.count("SELECT count(*) FROM task WHERE kind = 'named'") == 1)
        #expect(env.count("SELECT count(*) FROM interval WHERE day_id = '2026-10-04'") == 0)

        // Start then runs on the line the click picked.
        try b.startInterval(mode: .sprint, minutes: 10, line: "L1", at: at("01:03:00", day: "2026-10-04"))
        #expect(try flow(b, "01:03:30", day: "2026-10-04").interval?.name == "Tide report check")
    }

    @Test func aChatJoinsTodaysListAsATaskUnderItsTitle() throws {
        let env = try TestEnv()
        let b = try book(env)
        try chat(env, "chat-station", title: "Station numbers for October", promptAt: at("09:00:00", day: "2026-09-28"))
        try typing(b, "03:00:00", "03:05:00")
        #expect(try flow(b, "03:05:00").earlier?.map(\.session) == ["chat-station"])

        let runner = DayRunner(collector: env.collector, book: b)
        let reply = runner.command(["cmd": "task", "action": "new", "session": "chat-station"], now: at("03:05:10"))
        #expect(reply["line"] as? String == "L1")
        let f = try flow(b, "03:05:20")
        #expect(f.tasks.map(\.name) == ["Station numbers for October"] && f.tasks.first?.kind == "named")
        #expect(f.tasks.first?.totalS == 0 && f.interval == nil && f.earlier == [])
        #expect(env.count("SELECT count(*) FROM interval") == 0)
        // A second click changes nothing, and a chat nobody knows is refused.
        #expect(runner.command(["cmd": "task", "action": "new", "session": "chat-station"], now: at("03:05:30"))["line"] as? String == "L1")
        #expect(try flow(b, "03:05:40").tasks.count == 1)
        #expect(runner.command(["cmd": "task", "action": "new", "session": "nobody"], now: at("03:05:50"))["error"] != nil)
    }

    @Test func anOpenChatWithNoPromptTodayLeavesTheUnassignedListWhenPicked() throws {
        let env = try TestEnv()
        let b = try book(env)
        try chat(env, "open-chat", title: "Sketch the tutorial intro", promptAt: at("09:00:00", day: "2026-10-01"))
        try env.store.run("INSERT INTO registry(pid, session_id, bridge, seen_at) VALUES (1,'open-chat',0,'x')")
        try typing(b, "03:00:00", "03:05:00")
        #expect(try flow(b, "03:05:00").idle.map(\.session) == ["open-chat"])
        _ = try b.addTask(session: "open-chat", at: at("03:05:10"))
        let f = try flow(b, "03:05:20")
        #expect(f.tasks.map(\.name) == ["Sketch the tutorial intro"] && f.tasks.first?.kind == "named")
        #expect(f.idle.isEmpty && f.interval == nil)
    }
}

/// Item 048: a running interval's commitment gets firmer and never looser.
struct Tighten {
    @Test func aSprintBecomesATimeboxEndingFromNow() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:30:00")
        try b.startInterval(mode: .sprint, minutes: 10, task: "App", at: at("03:00:00"))
        #expect(throws: DayBook.BookError.self) { try b.endSooner(minutes: 5, at: at("03:04:00")) }       // a Sprint has no end
        #expect(throws: DayBook.BookError.self) { try b.makeTimebox(minutes: 0, at: at("03:04:00")) }     // not at or before now

        // Past its target the Sprint takes an end from now; the target is no longer offered.
        #expect(throws: DayBook.BookError.self) { try b.makeTimebox(target: true, at: at("03:12:00")) }
        let iv = try b.makeTimebox(minutes: 5, at: at("03:12:00"))
        #expect(iv.mode == .timebox && iv.plannedS == 17 * 60 && iv.start == secs("03:00:00"))
        var f = try flow(b, "03:12:01")
        #expect(f.moment == .running && f.interval?.mode == .timebox && f.interval?.name == "App")
        #expect(throws: DayBook.BookError.self) { try b.makeTimebox(minutes: 5, at: at("03:13:00")) }     // a Timebox already

        // From the switch on it is a Timebox: the grace at the limit, then the committed break.
        try b.tickFlow(now: at("03:17:00"))
        #expect(try flow(b, "03:17:10").moment == .grace)
        try b.tickFlow(now: at("03:17:45"))
        f = try flow(b, "03:17:46")
        #expect(f.moment == .committedBreak && f.lastInterval?.endedBy == "limit")
    }

    @Test func aSprintTakesItsTargetWhileItIsAhead() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:10:00")
        try b.startInterval(mode: .sprint, minutes: 25, at: at("03:00:00"))
        let iv = try b.makeTimebox(target: true, at: at("03:07:00"))
        #expect(iv.mode == .timebox && iv.plannedS == 1500)
    }

    @Test func aTimeboxEndsSoonerNeverLater() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:30:00")
        try b.startInterval(mode: .timebox, minutes: 50, at: at("03:00:00"))
        #expect(throws: DayBook.BookError.self) { try b.endSooner(minutes: 45, at: at("03:10:00")) }      // 03:55, later than 03:50
        #expect(throws: DayBook.BookError.self) { try b.endSooner(minutes: 40, at: at("03:10:00")) }      // its own end
        #expect(throws: DayBook.BookError.self) { try b.endSooner(minutes: -1, at: at("03:10:00")) }
        let iv = try b.endSooner(minutes: 15, at: at("03:10:00"))
        #expect(iv.mode == .timebox && iv.plannedS == 25 * 60)
        try b.tickFlow(now: at("03:25:00"))
        #expect(try flow(b, "03:25:05").moment == .grace)
        #expect(throws: DayBook.BookError.self) { try b.endSooner(minutes: 1, at: at("03:25:10")) }       // at its limit
    }
}

/// Item 045: both kinds of break cover the screen; the recovery one asks on input.
struct BreakCovers {
    @Test func aRecoveryBreakIsStoredWithACoverAndEndsWithTheRestStillDue() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:50:00")                     // fifty minutes owe ten
        let br = try b.takeRest(commit: false, at: at("03:50:00"))
        #expect(br.kind == .recovery && abs(br.dueAtStartS - 600) < 0.01)
        #expect(env.count("SELECT cover FROM rest_break WHERE id = ?", [.int(br.id)]) == 1)
        var f = try flow(b, "03:50:04")
        #expect(f.moment == .recoveryBreak && f.breakNow?.endAsk == false)
        // Input after the first five seconds asks; Continue quiets it for three.
        try b.recordSample(now: at("03:52:00"), idleAny: 0, idleKey: 0, locked: false, displayAsleep: false)
        #expect(try flow(b, "03:52:01").breakNow?.endAsk == true)
        try b.continueRest(at: at("03:52:02"))
        #expect(try flow(b, "03:52:03").breakNow?.endAsk == false)
        // End break two and a half minutes in: the unpaid minutes stay due.
        try b.endRest(wayOut: false, at: at("03:52:30"))
        f = try flow(b, "03:52:30")
        #expect(f.moment == .home && f.homeVariant == .backFromBreak)
        #expect(abs(f.rest.dueS - 450) < 0.01)
    }

    /// Item 053: input that never pauses is one span from before the interval's start,
    /// and the interval's start is an input of no length after it. The question follows
    /// the latest input, whichever span holds it.
    @Test func inputWithoutAPauseAcrossTheBreaksStartStillAsks() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:40:00")
        try b.startInterval(mode: .sprint, minutes: 10, task: "App", at: at("03:40:10"))
        try typing(b, "03:40:30", "03:50:00")
        let br = try b.takeRest(commit: false, at: at("03:50:02"))
        #expect(try flow(b, "03:50:04").breakNow?.endAsk == false)   // the first five seconds
        try typing(b, "03:50:30", "03:51:00")                        // keys on the cover, no pause before them
        #expect(env.count("SELECT count(*) FROM presence_span WHERE kind = 'input'") == 1)
        let f = try flow(b, "03:51:01")
        #expect(f.moment == .recoveryBreak && f.breakNow?.id == br.id && f.breakNow?.endAsk == true)
        // Continue quiets it; the next key after fifteen seconds asks again.
        try b.continueRest(at: at("03:51:02"))
        #expect(try flow(b, "03:51:03").breakNow?.endAsk == false)
        try typing(b, "03:51:30", "03:51:30")
        #expect(try flow(b, "03:51:31").breakNow?.endAsk == true)
    }

    /// Item 053: with nobody at the computer the break never asks, and its planned end ends it.
    @Test func thePlannedEndEndsTheBreakWithNoInput() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:50:00")                     // fifty minutes owe ten
        let br = try b.takeRest(commit: false, at: at("03:50:00"))
        try b.tickFlow(now: at("03:59:59"))
        var f = try flow(b, "03:59:59")
        #expect(f.moment == .recoveryBreak && f.breakNow?.id == br.id && f.breakNow?.endAsk == false)
        try b.tickFlow(now: at("04:00:01"))
        f = try flow(b, "04:00:01")
        #expect(f.breakNow == nil && f.moment == .home)
        let row = try #require(try env.store.rows("SELECT end_at, ended_by FROM rest_break WHERE id = ?", [.int(br.id)]).first)
        #expect(row["ended_by"] as? String == "timer" && row["end_at"] as? String == Clock.iso(at("04:00:00")))
    }
}

/// Items 138 and 139: Settings hold the usual finish's kind; the flag asks until the
/// finish is set or dismissed; a soft stop warns ahead too.
struct FinishSettled {
    @Test func settingsHoldTheUsualFinishsKind() throws {
        let env = try TestEnv()
        let b = try book(env)
        // A settings file that names no kind is a soft stop: its finish time carries over as soft.
        #expect(try b.settingsGet()["end_of_day.default_kind"] as? String == "soft")
        try b.settingsSet(key: "end_of_day.default_kind", value: "hard")
        #expect(try b.settingsGet()["end_of_day.default_kind"] as? String == "hard")
        try b.settingsSet(key: "end_of_day.default_kind", value: "none")
        #expect(try b.settingsGet()["end_of_day.default_kind"] as? String == "none")
        try b.settingsSet(key: "end_of_day.default_kind", value: "soft")
        #expect(try b.settingsGet()["end_of_day.default_kind"] as? String == "soft")
        #expect(throws: DayBook.BookError.self) { try b.settingsSet(key: "end_of_day.default_kind", value: "strict") }
    }

    @Test func aHardDefaultHoldsOnlyOnceItIsConfirmedThatDay() throws {
        let env = try TestEnv()
        let b = try book(env, settings: ["policy": ["end_of_day": ["default_finish": "18:00", "default_mode": "hard"]]])
        try typing(b, "03:00:00", "03:05:00")
        var f = try flow(b, "03:05:00")
        // Until Confirm the Day runs as a soft stop at the usual time, and the bar proposes hard (backlog 149).
        #expect(f.finish.at == secs("11:00:00") && f.finish.mode == "soft" && f.finish.usual && f.finish.lockAt == nil)
        #expect(f.finish.proposedMode == "hard" && !f.finish.tight && !f.finish.settled)
        // The morning can still change it freely, with no wait.
        _ = try b.setStop(mode: .soft, finish: "19:00", at: at("03:06:00"))
        f = try flow(b, "03:06:01")
        #expect(f.finish.mode == "soft" && f.finish.at == secs("12:00:00") && f.finish.proposedMode == nil && f.finish.settled)
        // Confirm on a hard stop starts the enforcement.
        _ = try b.setStop(mode: .hard, finish: "18:00", at: at("03:07:00"))
        f = try flow(b, "03:07:01")
        #expect(f.finish.mode == "hard" && f.finish.tight && f.finish.lockAt == secs("11:00:00") && f.finish.undoUntil == secs("03:07:10"))
        #expect(try flow(b, "03:07:11").finish.undoUntil == nil)
    }

    @Test func aHardDefaultNeverConfirmedEndsTheDayOnASoftStop() throws {
        let env = try TestEnv()
        let b = try book(env, settings: ["policy": ["end_of_day": ["default_finish": "18:00", "default_mode": "hard"]]])
        try typing(b, "10:30:00", "11:00:30")
        let f = try flow(b, "11:00:30")
        #expect(f.moment == .finish && f.finish.mode == "soft")
    }

    @Test func noStopTakesTheFinishOffOneDay() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "10:30:00", "11:00:30")
        _ = try b.setStop(mode: .noStop, finish: "18:00", at: at("10:31:00"))
        var f = try flow(b, "11:00:30")
        // no time, no question, no lock, and the finish is settled
        #expect(f.finish.mode == "none" && f.finish.at == nil && f.finish.settled && !f.finish.needsSetting)
        #expect(f.moment == .home && f.finish.lockAt == nil && !f.finish.ahead)
        // a stop can still be set later that Day; a kind alone needs a time
        #expect(throws: DayBook.BookError.self) { try b.setStop(mode: .soft, finish: nil, at: at("11:01:00")) }
        _ = try b.setStop(mode: .soft, finish: "19:30", at: at("11:01:00"))
        f = try flow(b, "11:01:01")
        #expect(f.finish.mode == "soft" && f.finish.at == secs("12:30:00"))
        // the next Day starts on Settings again
        try b.releaseDue(now: at("23:00:01"))
        try typing(b, "03:00:00", "03:05:00", day: "2026-10-04")
        let next = try flow(b, "03:05:00", day: "2026-10-04")
        #expect(next.finish.mode == "soft" && next.finish.usual && next.finish.at == secs("11:00:00", day: "2026-10-04"))
    }

    @Test func aConfirmedHardStopRefusesEveryLooseningAndUndoTakesItBack() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:05:00")
        _ = try b.setStop(mode: .hard, finish: "18:00", at: at("03:06:00"))
        #expect(throws: DayBook.BookError.self) { try b.setStop(mode: nil, finish: "18:30", at: at("03:07:00")) }
        #expect(throws: DayBook.BookError.self) { try b.setStop(mode: .soft, finish: nil, at: at("03:07:00")) }
        #expect(throws: DayBook.BookError.self) { try b.setStop(mode: .noStop, finish: nil, at: at("03:07:00")) }
        #expect(throws: DayBook.BookError.self) { try b.setStop(mode: .hard, finish: nil, at: at("03:07:00")) }
        #expect(throws: DayBook.BookError.self) { try b.undoStop(at: at("03:07:00")) }          // ten seconds have gone
        // nothing was stored by the refusals, and nothing waits
        var f = try flow(b, "03:07:01")
        #expect(f.finish.at == secs("11:00:00") && f.finish.mode == "hard" && f.finish.pendingFinish == nil)
        // an earlier finish applies at once, and can be taken back within ten seconds
        _ = try b.setStop(mode: nil, finish: "17:00", at: at("03:08:00"))
        #expect(try flow(b, "03:08:01").finish.at == secs("10:00:00"))
        _ = try b.undoStop(at: at("03:08:05"))
        f = try flow(b, "03:08:06")
        #expect(f.finish.at == secs("11:00:00") && f.finish.mode == "hard" && f.finish.undoUntil == nil)
        // the first confirm, undone, leaves the Day as it was: the usual soft stop
        let other = try TestEnv()
        let c = try book(other)
        try typing(c, "03:00:00", "03:05:00")
        _ = try c.setStop(mode: .hard, finish: "17:00", at: at("03:06:00"))
        _ = try c.undoStop(at: at("03:06:04"))
        let g = try flow(c, "03:06:05")
        #expect(g.finish.mode == "soft" && g.finish.at == secs("11:00:00") && !g.finish.tight)
    }

    @Test func noDefaultLeavesTheDayWithoutAFinish() throws {
        let env = try TestEnv()
        let b = try book(env, settings: ["policy": ["end_of_day": ["default_finish": "18:00", "usual_applies": false]]])
        try typing(b, "03:00:00", "03:05:00")
        let f = try flow(b, "03:05:00")
        #expect(f.finish.at == nil && f.finish.needsSetting && !f.finish.settled)
    }

    @Test func theFlagAsksUntilTheFinishIsSetOrDismissed() throws {
        let env = try TestEnv()
        var b = try book(env)
        try typing(b, "03:00:00", "03:05:00")
        #expect(try !flow(b, "03:05:00").finish.settled)              // the usual soft stop
        _ = try b.setStop(mode: .soft, finish: "18:00", at: at("03:06:00"))
        #expect(try flow(b, "03:06:30").finish.settled)               // set by hand, the same time

        let env2 = try TestEnv()
        b = try book(env2)
        try typing(b, "03:00:00", "03:05:00")
        _ = try b.dismissFinish(at: at("03:06:00"))
        _ = try b.dismissFinish(at: at("03:07:00"))                   // once only
        let f = try flow(b, "03:07:30")
        #expect(f.finish.settled && f.finish.dismissed && f.finish.usual && f.finish.at == secs("11:00:00"))
        #expect(try env2.store.rows("SELECT * FROM stop_action WHERE kind = 'dismissed'").count == 1)
    }

    @Test func aSoftStopWarnsTenMinutesAhead() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "10:30:00", "10:49:30")
        #expect(try !flow(b, "10:49:30").finish.softWarning)
        try typing(b, "10:50:00", "10:55:00")
        var f = try flow(b, "10:55:00")
        #expect(f.finish.softWarning && !f.finish.warning && f.finish.ahead)
        // At the finish the question takes over from the warning.
        try typing(b, "10:55:30", "11:00:30")
        f = try flow(b, "11:00:30")
        #expect(!f.finish.softWarning)
    }

    @Test func yesterdayKeepsWhereItsFinishWas() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "11:20:00")                         // past the 18:00 finish
        try b.releaseDue(now: at("23:00:01"))
        try typing(b, "01:00:00", "01:05:00", day: "2026-10-04")
        let y = try #require(try flow(b, "01:05:00", day: "2026-10-04").yesterday)
        #expect(y.finish == secs("11:00:00") && y.finishMode == "soft" && y.finishedAt > y.finish!)
    }
}

/// Items 041 and 016: every Day has a finish, a soft stop asks, a hard stop locks at the finish.
struct FinishAsks {
    /// Bangkok 18:00 is 11:00 UTC: the usual finish of a Day opened that morning.
    @Test func aDayStartsOnTheUsualFinishAsASoftStop() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:05:00")
        var f = try flow(b, "03:05:00")
        #expect(f.finish.at == secs("11:00:00") && f.finish.mode == "soft" && f.finish.usual && !f.finish.needsSetting)
        #expect(f.finish.proposed == nil && f.finish.moved == 0 && f.finish.stoppedAt == nil && !f.finish.warning)
        // Setting it by hand replaces the usual one.
        _ = try b.setStop(mode: nil, finish: "17:30", at: at("03:06:00"))
        f = try flow(b, "03:06:30")
        #expect(f.finish.at == secs("10:30:00") && f.finish.mode == "soft" && !f.finish.usual)
        // A change here applies from the next Day: this Day keeps the finish it opened with.
        try b.settingsSet(key: "end_of_day.default_finish", value: "20:00")
        #expect(try flow(b, "03:07:00").finish.at == secs("10:30:00"))
    }

    @Test func aDayThatOpensAfterItsUsualFinishHasNone() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "13:00:00", "13:05:00")                     // 20:00 in Bangkok
        let f = try flow(b, "13:05:00")
        #expect(f.finish.at == nil && f.finish.needsSetting && f.finish.proposed == "18:00")
        #expect(f.moment == .home)
        #expect(throws: DayBook.BookError.self) { try b.setStop(mode: .hard, finish: nil, at: at("13:06:00")) }
    }

    @Test func aDayStoredBeforeTheRuleKeepsNoFinish() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:05:00")
        // The Day's frozen policy as an earlier build wrote it: no `usual_applies`.
        try env.store.run("UPDATE day SET policy = replace(policy, '\"usual_applies\":true', '\"legacy\":true')")
        let f = try flow(b, "03:05:00")
        #expect(f.finish.at == nil && f.finish.needsSetting)
    }

    @Test func aSoftStopAsksAndMoreTimeMovesTheFinish() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "10:30:00", "10:59:30")
        try b.startInterval(mode: .sprint, minutes: 10, task: "Late", at: at("10:40:00"))
        #expect(try flow(b, "10:59:30").moment == .running)
        #expect(throws: DayBook.BookError.self) { try b.stopMore(minutes: 15, at: at("10:59:30")) }   // the finish has not come

        // The finish comes while the user is away: the question waits for input.
        #expect(try flow(b, "11:00:10").moment == .running)
        try typing(b, "11:01:00", "11:01:30")
        var f = try flow(b, "11:01:30")
        #expect(f.moment == .finish && f.interval != nil && f.finish.moved == 0)
        #expect(throws: DayBook.BookError.self) { try b.startInterval(mode: .sprint, minutes: 5, at: at("11:01:31")) }

        // Thirty minutes more: the finish moves from now, the interval keeps running, and the question returns then.
        _ = try b.stopMore(minutes: 30, at: at("11:02:00"))
        f = try flow(b, "11:02:01")
        #expect(f.moment == .running && f.finish.at == secs("11:32:00") && f.finish.moved == 1 && !f.finish.usual)
        try typing(b, "11:02:30", "11:32:30")
        f = try flow(b, "11:32:30")
        #expect(f.moment == .finish && f.finish.moved == 1)

        // Stop for today ends the interval, with no break, and Home reads done.
        _ = try b.stopForToday(at: at("11:33:00"))
        f = try flow(b, "11:33:01")
        #expect(f.moment == .home && f.homeVariant == .done && f.finish.stoppedAt == secs("11:33:00"))
        #expect(f.interval == nil && f.lastInterval?.endedBy == "stop" && f.breakNow == nil)
        #expect(throws: DayBook.BookError.self) { try b.startInterval(mode: .sprint, minutes: 5, at: at("11:34:00")) }
        #expect(throws: DayBook.BookError.self) { try b.stopMore(minutes: 15, at: at("11:34:00")) }
        #expect(throws: DayBook.BookError.self) { try b.stopForToday(at: at("11:34:00")) }

        // Work some more: the day goes on to a finish of its own, and asks again there.
        _ = try b.resumeDay(minutes: 15, at: at("11:40:00"))
        f = try flow(b, "11:40:01")
        #expect(f.moment == .home && f.homeVariant != .done && f.finish.at == secs("11:55:00") && f.finish.stoppedAt == nil)
        try b.startInterval(mode: .sprint, minutes: 5, task: "Late", at: at("11:41:00"))
        try typing(b, "11:41:00", "11:55:30")
        #expect(try flow(b, "11:55:30").moment == .finish)
    }

    @Test func aTimeboxStoppedForTodayTakesNoCommittedBreak() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "10:30:00", "11:00:30")
        try b.startInterval(mode: .timebox, minutes: 45, at: at("10:50:00"))
        #expect(try flow(b, "11:00:30").moment == .finish)
        _ = try b.stopForToday(at: at("11:00:40"))
        let f = try flow(b, "11:00:41")
        #expect(f.moment == .home && f.homeVariant == .done && f.breakNow == nil && f.rest.dueS > 300)
    }

    @Test func aHardStopWarnsTenMinutesBeforeAndLocksAtTheFinish() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "10:30:00", "11:00:30")
        _ = try b.setStop(mode: .hard, finish: nil, at: at("10:31:00"))          // the usual time, as a hard stop
        var f = try flow(b, "10:49:00")
        #expect(f.finish.mode == "hard" && f.finish.at == secs("11:00:00") && f.finish.lockAt == secs("11:00:00"))
        #expect(!f.finish.warning && f.moment == .home)
        f = try flow(b, "10:50:00")
        #expect(f.finish.warning && f.moment == .home)                              // the warning is no moment of its own
        #expect(throws: DayBook.BookError.self) { try b.stopMore(minutes: 15, at: at("10:55:00")) }

        // A later finish is refused: a confirmed hard stop only moves earlier, and nothing waits (backlog 149).
        #expect(throws: DayBook.BookError.self) { try b.setStop(mode: nil, finish: "18:30", at: at("10:52:00")) }
        f = try flow(b, "10:52:01")
        #expect(f.finish.at == secs("11:00:00") && f.finish.pendingFinish == nil && f.finish.tight)

        // Lock now moves the finish to this instant, which applies at once.
        _ = try b.lockNow(at: at("10:56:00"))
        f = try flow(b, "10:56:01")
        #expect(f.moment == .lock && f.finish.at == secs("10:56:00"))
        #expect(throws: DayBook.BookError.self) { try b.lockNow(at: at("10:57:00")) }
    }

    @Test func theLockComesAtTheFinishItself() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "10:30:00", "11:00:30")
        _ = try b.setStop(mode: .hard, finish: "18:00", at: at("10:31:00"))
        #expect(try flow(b, "10:59:59").moment == .home)
        #expect(try flow(b, "11:00:00").moment == .lock)
    }
}
