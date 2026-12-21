import Foundation
import Testing
@testable import WERCore

private let bangkok = TimeZone(identifier: "Asia/Bangkok")!
private func at(_ s: String) -> Date { Clock.parse("2026-10-03T\(s)Z")! }
private let early = Clock.parse("2026-10-01T00:00:00Z")!

private func human(_ uuid: String, _ ts: String, cwd: URL) -> [String: Any] {
    ["type": "user", "uuid": uuid, "timestamp": "2026-10-03T\(ts)Z", "cwd": cwd.path, "turnOrigin": "human",
     "origin": ["kind": "human"], "message": ["content": "SECRET PROMPT"]]
}

/// Feeds hook lines (session, pid, process start, time, event, source or reason) the
/// way the plugin sends them.
private func feed(_ env: TestEnv, _ rows: [(String, Int, String, String, String, String)], agent: String? = nil) {
    for (sid, pid, start, ts, kind, extra) in rows {
        var f: [String: Any] = ["ts": "2026-10-03T\(ts)Z", "event": kind, "session_id": sid, "claude_pid": pid,
                                "claude_start": start]
        if kind == "SessionStart" { f["source"] = extra }
        if kind == "SessionEnd" { f["reason"] = extra }
        if let agent { f["agent_id"] = agent }
        _ = env.collector.ingest(line: env.line(f), provenance: "hook")
    }
}

/// Writes a transcript whose file was created at `born` (the collector reads a prompt
/// dated before its file's creation as copied history).
private func transcript(_ env: TestEnv, _ sid: String, born: String = "02:00:00.000", _ records: [[String: Any]]) throws {
    try env.writeTranscript(sid, cwd: env.repo, records: records)
    try FileManager.default.setAttributes([.creationDate: at(born)], ofItemAtPath: env.transcriptPath(sid, cwd: env.repo).path)
}

private func book(_ env: TestEnv) throws -> DayBook {
    let b = try DayBook(store: env.store, paths: env.paths, now: early)
    b.timeZone = { bangkok }
    b.newDayAttribution = .focus
    return b
}

private func attach(_ env: TestEnv, _ b: DayBook) throws {
    env.collector.syncTranscripts()
    // as the host's periodic sweep does, read every known session's transcript again
    env.collector.syncTranscripts(Set(try env.store.rows("SELECT id FROM session").compactMap { $0["id"] as? String }))
    let mates = env.collector.trailMates(since: nil)
    try b.handlePrompts { mates[$0] ?? [] }
}

private func linesBySession(_ b: DayBook, _ day: String) throws -> [String: String] {
    try b.state(day: day).sessionLine.mapValues { String($0.split(separator: "/").last!) }
}

struct DayBookAttach {
    @Test func chainedSessionsShareALineAndOnlyHumanPromptsAttach() throws {
        let env = try TestEnv()
        feed(env, [
            ("A", 10, "s10", "03:00:00.000", "SessionStart", "startup"),
            ("A", 10, "s10", "03:00:05.050", "UserPromptSubmit", ""),
            ("A", 10, "s10", "03:10:00.000", "SessionEnd", "clear"),
            ("B", 10, "s10", "03:10:00.000", "SessionStart", "clear"),
            ("B", 10, "s10", "03:10:05.050", "UserPromptSubmit", ""),
            ("B", 10, "s10", "03:20:00.000", "SessionStart", "compact"),
            ("B", 10, "s10", "03:20:05.050", "UserPromptSubmit", ""),
            ("C", 30, "s30", "03:40:00.000", "SessionStart", "startup"),
            ("C", 30, "s30", "03:40:05.050", "UserPromptSubmit", ""),
            ("C", 30, "s30", "03:45:00.050", "UserPromptSubmit", ""),       // a task notice
            ("H", 40, "s40", "03:50:00.000", "SessionStart", "startup"),    // headless
            ("H", 40, "s40", "03:50:01.050", "UserPromptSubmit", ""),
        ])
        feed(env, [("C", 30, "s30", "03:41:00.000", "PostToolUse", "")], agent: "sub-1")
        try transcript(env, "A", [human("a1", "03:00:05.000", cwd: env.repo)])
        try transcript(env, "B", [human("b1", "03:10:05.000", cwd: env.repo),
                                                              human("b2", "03:20:05.000", cwd: env.repo)])
        try transcript(env, "C", [
            human("c1", "03:40:05.000", cwd: env.repo),
            ["type": "user", "uuid": "n1", "timestamp": "2026-10-03T03:45:00.000Z", "cwd": env.repo.path,
             "turnOrigin": "task_notification", "origin": ["kind": "task-notification"]]])
        try transcript(env, "H", [
            ["type": "user", "uuid": "h1", "timestamp": "2026-10-03T03:50:01.000Z", "cwd": env.repo.path, "turnOrigin": "sdk"]])
        let b = try book(env)
        try attach(env, b)
        let d = try #require(try b.currentDay())
        #expect(d.label == "2026-10-03")
        #expect(d.openedAt == at("03:00:05.000"))
        #expect(d.openedBy == "human_prompt")
        #expect(try linesBySession(b, d.id) == ["A": "L1", "B": "L1", "C": "L2"])
        let outcomes = try env.store.rows("SELECT uuid, outcome FROM day_prompt ORDER BY uuid")
            .map { "\($0["uuid"]!):\($0["outcome"]!)" }
        #expect(outcomes == ["a1:opened", "b1:chained", "b2:on_open_line", "c1:opened"])
    }

    @Test func aResumeInANewProcessAndAForkJoinTheirLine() throws {
        let env = try TestEnv()
        feed(env, [
            ("P", 1, "s1", "03:00:00.000", "SessionStart", "startup"),
            ("P", 1, "s1", "03:00:01.050", "UserPromptSubmit", ""),
            ("P", 1, "s1", "03:05:00.000", "SessionEnd", "prompt_input_exit"),
            ("P", 2, "s2", "03:30:00.000", "SessionStart", "resume"),
            ("P", 2, "s2", "03:30:01.050", "UserPromptSubmit", ""),
            ("F", 3, "s3", "03:40:00.000", "SessionStart", "fork"),
            ("F", 3, "s3", "03:40:01.050", "UserPromptSubmit", ""),
        ])
        let parentPrompt = human("pp", "03:00:01.000", cwd: env.repo)
        try transcript(env, "P", [parentPrompt, human("pr", "03:30:01.000", cwd: env.repo)])
        var copy = parentPrompt
        copy["sessionId"] = "F"
        try transcript(env, "F", born: "03:39:59.000", [copy, human("fp", "03:40:01.000", cwd: env.repo)])
        let b = try book(env)
        try attach(env, b)
        try attach(env, b)                         // the fork's parent is decided after its records are read
        let d = try #require(try b.currentDay())
        #expect(try linesBySession(b, d.id) == ["P": "L1", "F": "L1"])
    }

    @Test func aPromptAfterDoneOpensANewLineUnlessATrailMateIsOnAnOpenLine() throws {
        let env = try TestEnv()
        feed(env, [
            ("A", 10, "s10", "03:00:00.000", "SessionStart", "startup"),
            ("A", 10, "s10", "03:00:01.050", "UserPromptSubmit", ""),
        ])
        try transcript(env, "A", [human("a1", "03:00:01.000", cwd: env.repo)])
        let b = try book(env)
        try attach(env, b)
        let d = try #require(try b.currentDay())
        try b.done("L1", at: at("03:10:00.000"))
        feed(env, [("A", 10, "s10", "03:20:01.050", "UserPromptSubmit", "")])
        try transcript(env, "A", [human("a1", "03:00:01.000", cwd: env.repo),
                                                              human("a2", "03:20:01.000", cwd: env.repo)])
        try attach(env, b)
        #expect(try linesBySession(b, d.id) == ["A": "L2"])
        let st = try b.state(day: d.id)
        #expect(st.status["\(d.id)/L1"] == .done)
    }

    @Test func aLatePromptIsDecidedOnTheLinesAsTheyStoodAtItsTime() throws {
        let env = try TestEnv()
        feed(env, [("S", 10, "s10", "02:00:01.050", "UserPromptSubmit", "")])
        try transcript(env, "S", [human("s1", "02:00:01.000", cwd: env.repo)])
        let b = try book(env)
        try attach(env, b)
        let d = try #require(try b.currentDay())
        try b.done("L1", at: at("02:20:00.000"))
        // the 02:10 prompt's hook was lost; its transcript record is read at 02:30
        try transcript(env, "S", [human("s1", "02:00:01.000", cwd: env.repo), human("s2", "02:10:00.000", cwd: env.repo)])
        try attach(env, b)
        #expect(try env.store.rows("SELECT outcome FROM day_prompt WHERE uuid = 's2'").first?["outcome"] as? String == "on_open_line")
        #expect(env.count("SELECT count(*) FROM line") == 1)
        #expect(try b.state(day: d.id).status["\(d.id)/L1"] == .done)
    }

    @Test func aLateFirstPromptMovesTheAutomaticOpenBackAndKeepsItsIds() throws {
        let env = try TestEnv()
        feed(env, [("S", 10, "s10", "02:20:01.050", "UserPromptSubmit", "")])
        try transcript(env, "S", [human("s2", "02:20:01.000", cwd: env.repo)])
        let b = try book(env)
        try b.ensureDay(at: at("02:00:00.000"), cause: "input")
        try attach(env, b)
        let d = try #require(try b.currentDay())
        // read later, as when a session's records sit in two files after `/cd`
        try transcript(env, "S", [human("s2", "02:20:01.000", cwd: env.repo), human("s1", "02:10:00.000", cwd: env.repo)])
        try attach(env, b)
        #expect(try env.store.rows("SELECT outcome FROM day_prompt WHERE uuid = 's1'").first?["outcome"] as? String == "moved_earlier")
        #expect(env.count("SELECT count(*) FROM line") == 1)
        let l = try b.ledger(d, now: at("03:00:00.000"))
        #expect(l.lines.map(\.id) == ["\(d.id)/L1"])
        #expect(l.lines[0].openSpans.first?.start == at("02:10:00.000").timeIntervalSince1970)
    }

    @Test func aLatePromptThatWouldContradictLaterChainsIsHeldPending() throws {
        let env = try TestEnv()
        // S then T on one process (/clear); T's prompt was seen first and opened a line,
        // and a manual merge followed. S's earlier prompt arrives late.
        feed(env, [
            ("S", 10, "s10", "02:00:00.000", "SessionStart", "startup"),
            ("S", 10, "s10", "02:05:00.000", "SessionEnd", "clear"),
            ("T", 10, "s10", "02:05:00.000", "SessionStart", "clear"),
            ("T", 10, "s10", "02:06:00.050", "UserPromptSubmit", ""),
            ("S", 10, "s10", "02:01:00.050", "UserPromptSubmit", ""),
        ])
        try transcript(env, "T", [human("t1", "02:06:00.000", cwd: env.repo)])
        let b = try book(env)
        try attach(env, b)
        let d = try #require(try b.currentDay())
        try b.openLine(name: "Other", at: at("02:07:00.000"))
        try b.merge("L1", into: "L2", at: at("02:08:00.000"))
        try transcript(env, "S", [human("s1", "02:01:00.000", cwd: env.repo)])
        try attach(env, b)
        #expect(try env.store.rows("SELECT outcome FROM day_prompt WHERE uuid = 's1'").first?["outcome"] as? String
                == "pending_reconciliation")
        #expect(env.count("SELECT count(*) FROM line") == 2)
        let export = try DayExport.build(b, d, now: at("03:00:00.000"))
        #expect((export["pending_prompts"] as? [[String: Any]])?.first?["session"] as? String == "S")
        #expect((export["checks"] as? [String: Any])?["pending_prompts"] as? Int == 1)
    }

    @Test func aLatePromptIsHeldWhenATrailMatesLineWasOpenAtItsTime() throws {
        let env = try TestEnv()
        // M and S share a process (/clear). M opens L1 at 02:05, L1 is done at 02:15, S's
        // prompt at 02:20 opens L2; S's earlier prompt at 02:10 arrives late.
        feed(env, [
            ("M", 10, "s10", "02:00:00.000", "SessionStart", "startup"),
            ("M", 10, "s10", "02:05:00.050", "UserPromptSubmit", ""),
            ("M", 10, "s10", "02:08:00.000", "SessionEnd", "clear"),
            ("S", 10, "s10", "02:08:00.000", "SessionStart", "clear"),
            ("S", 10, "s10", "02:20:00.050", "UserPromptSubmit", ""),
        ])
        try transcript(env, "M", [human("m1", "02:05:00.000", cwd: env.repo)])
        let b = try book(env)
        try attach(env, b)
        try b.done("L1", at: at("02:15:00.000"))
        try transcript(env, "S", [human("s2", "02:20:00.000", cwd: env.repo)])
        try attach(env, b)
        let d = try #require(try b.currentDay())
        #expect(try linesBySession(b, d.id) == ["M": "L1", "S": "L2"])
        try transcript(env, "S", [human("s2", "02:20:00.000", cwd: env.repo), human("s1", "02:10:00.000", cwd: env.repo)])
        try attach(env, b)
        #expect(try env.store.rows("SELECT outcome FROM day_prompt WHERE uuid = 's1'").first?["outcome"] as? String
                == "pending_reconciliation")
        let l = try b.ledger(d, now: at("02:30:00.000"))
        #expect(l.lines.first { $0.id.hasSuffix("L2") }?.openSpans.first?.start == at("02:20:00.000").timeIntervalSince1970)
    }

    @Test func promptsBeforeTheFloorOpenNoDay() throws {
        let env = try TestEnv()
        feed(env, [("A", 10, "s10", "03:00:01.050", "UserPromptSubmit", "")])
        try transcript(env, "A", [human("a1", "03:00:01.000", cwd: env.repo)])
        let b = try DayBook(store: env.store, paths: env.paths, now: at("04:00:00.000"))
        try attach(env, b)
        #expect(try b.days().isEmpty)
    }
}

struct DayBookLifecycle {
    @Test func releaseClosesLinesUnfinishedAndTheExportIsWrittenOnce() throws {
        let env = try TestEnv()
        let b = try book(env)
        try b.ensureDay(at: at("03:00:00.000"), cause: "input")
        try b.openLine(name: "Writing", at: at("03:00:00.000"))
        try b.openLine(name: "Review", at: at("03:30:00.000"))
        try b.done("L2", at: at("04:00:00.000"))
        #expect(try b.releaseDue(now: at("22:59:59.000")).isEmpty)
        let released = try b.releaseDue(now: at("23:00:01.000"))
        #expect(released.map(\.id) == ["2026-10-03"])
        let st = try b.state(day: "2026-10-03")
        #expect(st.status["2026-10-03/L1"] == .unfinished)
        #expect(st.status["2026-10-03/L2"] == .done)
        let url = try DayExport.write(b, released[0], settings: Settings())
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let lines = try #require(json["lines"] as? [[String: Any]])
        #expect(lines.map { $0["name"] as? String } == ["Writing", "Review"])
        #expect(lines.map { $0["id"] as? String } == ["L1", "L2"])
        #expect((json["day"] as? [String: Any])?["tz"] as? String == "Asia/Bangkok")
        let bytes = try Data(contentsOf: url)
        // the receipt was lost after publishing: a retry keeps the file and records it
        try env.store.run("UPDATE day SET exported_at = NULL, export_path = NULL")
        #expect(try DayExport.unexported(b).map(\.id) == ["2026-10-03"])
        #expect(try DayExport.write(b, released[0], settings: Settings()) == url)
        #expect(try Data(contentsOf: url) == bytes)
        #expect(try DayExport.unexported(b).isEmpty)
        // a file that is not this Day's export is left as it is and reported
        try Data("{\"format\": 1, \"day\": {\"id\": \"other\"}}".utf8).write(to: url)
        try env.store.run("UPDATE day SET exported_at = NULL")
        #expect(throws: DayBook.BookError.self) { try DayExport.write(b, released[0], settings: Settings()) }
        #expect(String(decoding: try Data(contentsOf: url), as: UTF8.self).contains("other"))
        try Data("{trunc".utf8).write(to: url)
        #expect(throws: DayBook.BookError.self) { try DayExport.write(b, released[0], settings: Settings()) }
        #expect(try Data(contentsOf: url) == Data("{trunc".utf8))
        // a new Day opens after the release, empty
        let next = try #require(try b.ensureDay(at: at("23:30:00.000"), cause: "input"))
        #expect(next.id == "2026-10-04")
        #expect(try b.state(day: next.id).openLines.isEmpty)
    }

    @Test func aDayKeepsThePolicyItOpenedWith() throws {
        let env = try TestEnv()
        let b = try book(env)
        let first = try #require(try b.ensureDay(at: at("03:00:00.000"), cause: "input"))
        try Data("{\"policy\": {\"present_s\": 90}}".utf8).write(to: env.paths.settings)
        #expect(try b.day(id: first.id)?.policy.presentSeconds == 120)
        try b.releaseDue(now: at("23:00:01.000"))
        let second = try #require(try b.ensureDay(at: at("23:30:00.000"), cause: "input"))
        #expect(second.policy.presentSeconds == 90)
    }

    @Test func dayLabellingBeforeReleaseFollowsTheSetting() throws {
        for (setting, label) in [("open_date", "2026-10-04"), ("release_window", "2026-10-03")] {
            let env = try TestEnv()
            try Data("{\"policy\": {\"day_label\": \"\(setting)\"}}".utf8).write(to: env.paths.settings)
            let b = try book(env)
            // 02:00 on 10-04 in Bangkok
            let d = try #require(try b.ensureDay(at: at("19:00:00.000"), cause: "input"))
            #expect(d.label == label)
            #expect(d.releaseAt == at("23:00:00.000"))
        }
    }

    @Test func anEarlierSignalInTheSameWindowMovesTheOpeningBack() throws {
        let env = try TestEnv()
        let b = try book(env)
        try b.ensureDay(at: at("03:00:00.000"), cause: "input")
        let d = try #require(try b.ensureDay(at: at("02:50:00.000"), cause: "human_prompt"))
        #expect(d.openedAt == at("02:50:00.000"))
        #expect(try b.days().count == 1)
    }

    @Test func outOfRangeSettingsFailWithTheSettingNamed() throws {
        for (json, word) in [("{\"release_hour\": 24}", "release_hour"), ("{\"release_minute\": -1}", "release_minute"),
                             ("{\"present_s\": 0}", "present_s"), ("{\"stretch_absence_s\": -5}", "stretch_absence_s"),
                             ("{\"resolution\": \"guess\"}", "resolution"),
                             ("{\"resolution\": \"ghostty_focus\"}", "no Ghostty probe")] {
            let env = try TestEnv()
            try Data("{\"policy\": \(json)}".utf8).write(to: env.paths.settings)
            let b = try book(env)
            do {
                try b.ensureDay(at: at("03:00:00.000"), cause: "input")
                Issue.record("\(word) accepted")
            } catch {
                #expect("\(error)".contains(word))
            }
        }
    }

    @Test func aCorruptStoredDayStopsTheBookInsteadOfBeingSkipped() throws {
        let env = try TestEnv()
        let b = try book(env)
        try b.ensureDay(at: at("03:00:00.000"), cause: "input")
        try env.store.run("UPDATE day SET policy = 'not json'")
        #expect(throws: DayBook.BookError.self) { try b.ensureDay(at: at("04:00:00.000"), cause: "input") }
        #expect(throws: DayBook.BookError.self) { try b.releaseDue(now: at("23:30:00.000")) }
        #expect(env.count("SELECT count(*) FROM day") == 1)
        do { _ = try b.days() } catch { #expect("\(error)".contains("2026-10-03")) }
    }

    @Test func unreadableSettingsStopADayFromOpening() throws {
        let env = try TestEnv()
        try Data("not json".utf8).write(to: env.paths.settings)
        let b = try book(env)
        #expect(throws: (any Error).self) { try b.ensureDay(at: at("03:00:00.000"), cause: "input") }
    }
}

struct DayBookManual {
    @Test func manualOpenSelectsAndMergeAndSplitWorkThroughTheBook() throws {
        let env = try TestEnv()
        let b = try book(env)
        try b.ensureDay(at: at("03:00:00.000"), cause: "input")
        let d = try #require(try b.currentDay())
        try b.append(day: d.id, at: at("03:00:00.000"), kind: .open, line: "\(d.id)/L1", origin: "test")
        try env.store.run("INSERT INTO line(id, day_id, n, name, name_source, created_at) VALUES (?,?,1,'A','typed',?)",
                          [.text("\(d.id)/L1"), .text(d.id), .text(Clock.iso())])
        try b.append(day: d.id, at: at("03:00:00.000"), kind: .attach, line: "\(d.id)/L1", session: "sess-a", origin: "test")
        let l2 = try b.openLine(name: "B", at: at("03:10:00.000"))
        try b.append(day: d.id, at: at("03:10:00.000"), kind: .attach, line: l2, session: "sess-b", origin: "test")
        #expect(try b.actions(day: d.id).last { $0.kind == .select }?.line == l2)
        try b.merge("L2", into: "L1", at: at("03:20:00.000"))
        #expect(try linesBySession(b, d.id) == ["sess-a": "L1", "sess-b": "L1"])
        #expect(try b.split(sessions: ["sess-b"], at: at("03:30:00.000")) == [l2])
        #expect(try linesBySession(b, d.id) == ["sess-a": "L1", "sess-b": "L2"])
        #expect(try b.split(sessions: ["sess-a"], at: at("03:40:00.000")) == ["\(d.id)/L3"])
        #expect(throws: DayBook.BookError.unknownLine("L9")) { try b.select("L9") }
        #expect(throws: DayBook.BookError.unknownSession("nope")) { try b.split(sessions: ["nope"]) }
        #expect(throws: DayBook.BookError.self) { try b.merge("L1", into: "L1") }
    }
}

struct DayBookPresence {
    @Test func samplesBecomeSpansAndTheLedgerCountsThem() throws {
        let env = try TestEnv()
        let b = try book(env)
        let t0 = at("03:00:00.000")
        func sample(_ s: Double, idle: Double, key: Double? = nil, locked: Bool = false) throws {
            try b.recordSample(now: t0.addingTimeInterval(s), idleAny: idle, idleKey: key ?? idle, locked: locked,
                               displayAsleep: false)
        }
        try sample(0, idle: 0)                  // input opens the Day
        try sample(1, idle: 1)
        try sample(30, idle: 0)                 // joins the span (gap under 60 s)
        try sample(400, idle: 0)                // a new span
        for s in 401...460 { try sample(Double(s), idle: Double(s - 400), locked: true) }
        let d = try #require(try b.currentDay())
        #expect(d.openedBy == "input")
        let kinds = try env.store.rows("SELECT kind, count(*) AS n FROM presence_span GROUP BY kind ORDER BY kind")
            .map { "\($0["kind"]!):\($0["n"]!)" }
        #expect(kinds == ["input:2", "key:2", "locked:1"])
        let l = try b.ledger(d, now: t0.addingTimeInterval(1000))
        // 0-30 widened to 150; input at 400 widens to 520, less the lock from 400 to 460
        #expect(l.presentS == 150 + 60)
    }

    @Test func aWakeStartsFreshSpansAndPointerInputWaitsForAKey() throws {
        let env = try TestEnv()
        let b = try book(env)
        let t0 = at("03:00:00.000")
        try b.recordSample(now: t0, idleAny: 0, idleKey: 0, locked: false, displayAsleep: false)
        try b.recordWake(at: t0.addingTimeInterval(600))
        try b.recordSample(now: t0.addingTimeInterval(601), idleAny: 0, idleKey: 601, locked: false, displayAsleep: false)
        try b.recordSample(now: t0.addingTimeInterval(700), idleAny: 0, idleKey: 0, locked: false, displayAsleep: false)
        let d = try #require(try b.currentDay())
        let l = try b.ledger(d, now: t0.addingTimeInterval(900))
        #expect(l.presentS == 120 + 120)        // before the wake, and from the key at 700
    }

    @Test func pointerInputAfterAWakeOpensNoDayUntilAKey() throws {
        let env = try TestEnv()
        let b = try book(env)
        let w = at("03:00:00.000")
        try b.recordWake(at: w)
        try b.recordSample(now: w.addingTimeInterval(590), idleAny: 0, idleKey: 10_000, locked: false, displayAsleep: false)
        #expect(try b.days().isEmpty)
        // after a restart the wake still masks pointer input
        let restarted = try book(env)
        try restarted.recordSample(now: w.addingTimeInterval(595), idleAny: 0, idleKey: 10_000, locked: false, displayAsleep: false)
        #expect(try restarted.days().isEmpty)
        try restarted.recordSample(now: w.addingTimeInterval(700), idleAny: 0, idleKey: 0, locked: false, displayAsleep: false)
        #expect(try restarted.currentDay()?.openedAt == w.addingTimeInterval(700))
    }

    @Test func aRestartBetweenAWakeAndTheFirstKeyDoesNotJoinSpansAcrossTheWake() throws {
        let env = try TestEnv()
        let b = try book(env)
        let t0 = at("03:00:00.000")
        try b.recordSample(now: t0, idleAny: 0, idleKey: 0, locked: false, displayAsleep: false)
        try b.recordWake(at: t0.addingTimeInterval(10))
        let restarted = try book(env)
        try restarted.recordSample(now: t0.addingTimeInterval(11), idleAny: 11, idleKey: 11, locked: false, displayAsleep: false)
        try restarted.recordSample(now: t0.addingTimeInterval(20), idleAny: 0, idleKey: 0, locked: false, displayAsleep: false)
        let keys = try env.store.rows("SELECT start_at FROM presence_span WHERE kind = 'key' ORDER BY id").compactMap { $0["start_at"] as? String }
        #expect(keys.map(Clock.parse) == [t0, t0.addingTimeInterval(20)])
        let d = try #require(try restarted.currentDay())
        let l = try restarted.ledger(d, now: t0.addingTimeInterval(300))
        let present = SpanSet(l.presence.filter { $0.state == "present" }.map { Span($0.start, $0.end) })
        // before the wake, and again from the key at 20
        #expect(present.contains(t0.timeIntervalSince1970 + 5))
        #expect(!present.contains(t0.timeIntervalSince1970 + 15))
        #expect(present.contains(t0.timeIntervalSince1970 + 20))
        #expect(l.presentS == 10 + 120)
    }

    @Test func aWakeLongBeforeTheDayStillMasksPointerInput() throws {
        let env = try TestEnv()
        let b = try book(env)
        let w = at("03:00:00.000")
        try b.recordWake(at: w)
        try b.recordSample(now: w.addingTimeInterval(590), idleAny: 0, idleKey: 10_000, locked: false, displayAsleep: false)
        // a human prompt (from the phone, say) opens the Day at 600
        let d = try #require(try b.ensureDay(at: w.addingTimeInterval(600), cause: "human_prompt"))
        let l = try b.ledger(d, now: w.addingTimeInterval(900))
        #expect(l.presentS == 0)
    }

    @Test func aTurnRunningWhenTheDayOpensIsAgentTime() throws {
        let env = try TestEnv()
        feed(env, [
            ("A", 10, "s10", "01:55:00.000", "UserPromptSubmit", ""),
            ("A", 10, "s10", "02:05:00.000", "PostToolUse", ""),
            ("A", 10, "s10", "02:20:00.000", "Stop", ""),
        ])
        let b = try book(env)
        try b.recordSample(now: at("02:00:00.000"), idleAny: 0, idleKey: 0, locked: false, displayAsleep: false)
        let d = try #require(try b.currentDay())
        #expect(d.openedAt == at("02:00:00.000"))
        let l = try b.ledger(d, now: at("02:30:00.000"))
        let agent = l.presence.filter { $0.state == "agent" }
        #expect(agent.map { Date(timeIntervalSince1970: $0.start) } == [at("02:02:00.000")])
        #expect(agent.map { Date(timeIntervalSince1970: $0.end) } == [at("02:20:00.000")])
        #expect(l.presence.map(\.state) == ["present", "agent", "away"])
    }

    @Test func focusIsRecordedOnChangeOnly() throws {
        let env = try TestEnv()
        let b = try book(env)
        for (s, bundle, session) in [(0.0, "g", "a"), (1, "g", "a"), (2, "d", nil), (3, "g", "a")] as [(Double, String, String?)] {
            try b.recordFocus(at: at("03:00:00.000").addingTimeInterval(s), bundleId: bundle, session: session,
                              resolution: FocusResolution.latestPrompt)
        }
        #expect(env.count("SELECT count(*) FROM focus") == 3)
    }

    @Test func theSessionInFrontIsTheHostsLatestHumanPrompt() {
        let hosted: [(session: String, host: String?)] = [("a", "g"), ("b", "g"), ("c", "d"), ("x", nil)]
        let last = ["a": "2026-10-03T03:00:00Z", "b": "2026-10-03T03:05:00Z", "c": "2026-10-03T04:00:00Z"]
        #expect(FocusResolution.latestPromptSession(frontmost: "g", hosted: hosted, lastHumanPrompt: last) == ("b", "latest_prompt"))
        #expect(FocusResolution.latestPromptSession(frontmost: "browser", hosted: hosted, lastHumanPrompt: last)
                == (nil, "non_session_app"))
        #expect(FocusResolution.latestPromptSession(frontmost: "g", hosted: [("n", "g")], lastHumanPrompt: [:])
                == (nil, "latest_prompt"))
    }
}

struct StoreMigration {
    @Test func aPhaseTwoStoreGainsTheNewTablesAndKeepsItsRows() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("mig-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("store.sqlite")
        do {
            let old = try Store(url: url, readOnly: false)
            try old.exec("DROP TABLE registry; CREATE TABLE registry(pid INTEGER PRIMARY KEY, session_id TEXT NOT NULL, status TEXT, status_at INTEGER, entrypoint TEXT, kind TEXT, bridge INTEGER NOT NULL, seen_at TEXT NOT NULL, gone_at TEXT); PRAGMA user_version = 0;")
            for t in ["meta", "day", "line", "line_action", "day_prompt", "presence_span", "focus"] { try old.exec("DROP TABLE \(t)") }
            try old.run("INSERT INTO registry(pid, session_id, bridge, seen_at) VALUES (1, 'S', 0, 'x')")
            try old.run("INSERT INTO event(id, ts, kind, session_id, provenance, received_at) VALUES ('e','t','Stop','S','hook','r')")
        }
        let store = try Store(url: url)
        #expect((try store.rows("PRAGMA user_version")).first?["user_version"] as? Int == Store.schemaVersion)
        #expect(try store.rows("SELECT pid, host_bundle FROM registry").first?["pid"] as? Int == 1)
        #expect(try store.rows("SELECT count(*) AS n FROM event").first?["n"] as? Int == 1)
        #expect(try store.rows("SELECT count(*) AS n FROM day").first?["n"] as? Int == 0)
    }

    @Test func aPhaseFiveStoreWithoutTheNoteColumnGainsIt() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("mig-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("store.sqlite")
        do {
            let old = try Store(url: url, readOnly: false)
            try old.exec("""
                DROP TABLE stop_action; CREATE TABLE stop_action(seq INTEGER PRIMARY KEY AUTOINCREMENT, day_id TEXT NOT NULL,
                at TEXT NOT NULL, kind TEXT NOT NULL, mode TEXT, finish_at TEXT, origin TEXT NOT NULL, recorded_at TEXT NOT NULL);
                PRAGMA user_version = 3;
                """)
            try old.run("INSERT INTO stop_action(day_id, at, kind, origin, recorded_at) VALUES ('d', 't', 'set', 'manual', 'r')")
        }
        let store = try Store(url: url)
        #expect((try store.rows("PRAGMA user_version")).first?["user_version"] as? Int == Store.schemaVersion)
        #expect(try store.rows("PRAGMA table_info(stop_action)").contains { $0["name"] as? String == "note" })
        #expect(try store.rows("SELECT count(*) AS n FROM stop_action").first?["n"] as? Int == 1)
    }
}

struct DayRunnerTicks {
    @Test func theSessionInFrontFollowsTheHostsLatestPromptDatedAtThePrompt() throws {
        let env = try TestEnv()
        feed(env, [
            ("A", 10, "s10", "02:00:00.050", "UserPromptSubmit", ""),
            ("B", 20, "s20", "02:00:30.050", "UserPromptSubmit", ""),
        ])
        try transcript(env, "A", [human("a1", "02:00:00.000", cwd: env.repo)])
        try transcript(env, "B", [human("b1", "02:00:30.000", cwd: env.repo)])
        for (pid, sid) in [(10, "A"), (20, "B")] {
            try env.store.run("INSERT INTO registry(pid, session_id, bridge, seen_at, host_bundle) VALUES (?,?,0,'x','com.mitchellh.ghostty')",
                              [.int(pid), .text(sid)])
        }
        let b = try book(env)
        let runner = DayRunner(collector: env.collector, book: b)
        env.collector.syncTranscripts()
        func tick(_ t: String, front: String?) -> [String] {
            runner.tick(.init(now: at(t), idleAny: 0, idleKey: 0, locked: false, displayAsleep: false, frontmost: front))
        }
        #expect(tick("02:00:31.000", front: "com.mitchellh.ghostty").isEmpty)
        #expect(tick("02:00:32.000", front: "company.thebrowser.dia").isEmpty)
        // A is typed into again while the browser is in front: nothing changes until Ghostty is back
        try transcript(env, "A", [human("a1", "02:00:00.000", cwd: env.repo), human("a2", "02:01:00.000", cwd: env.repo)])
        env.collector.syncTranscripts(["A"])
        #expect(tick("02:01:01.000", front: "company.thebrowser.dia").isEmpty)
        #expect(tick("02:01:02.000", front: "com.mitchellh.ghostty").isEmpty)
        let focus = try env.store.rows("SELECT at, bundle_id, session_id, resolution FROM focus ORDER BY id")
        #expect(focus.map { $0["session_id"] as? String } == ["B", nil, "A"])
        #expect(focus.map { $0["resolution"] as? String } == ["latest_prompt", "non_session_app", "latest_prompt"])
        let d = try #require(try b.currentDay())
        let st = try b.state(day: d.id)
        #expect(st.openLines.count == 2)
        let ledger = try b.ledger(d, now: at("02:02:00.000"))
        #expect(ledger.switches.map { $0.to.map { String($0.split(separator: "/").last!) } } == ["L2", "L1"])
    }

    @Test func aPauseBetweenTicksIsNotTakenForAWake() throws {
        let env = try TestEnv()
        let b = try book(env)
        let runner = DayRunner(collector: env.collector, book: b)
        runner.tick(.init(now: at("02:00:00.000"), idleAny: 0, idleKey: 0, locked: false, displayAsleep: false, frontmost: nil))
        runner.tick(.init(now: at("02:05:00.000"), idleAny: 0, idleKey: 0, locked: false, displayAsleep: false, frontmost: nil))
        #expect(env.count("SELECT count(*) FROM presence_span WHERE kind = 'wake'") == 0)
        try runner.wake(at: at("02:06:00.000"))
        #expect(env.count("SELECT count(*) FROM presence_span WHERE kind = 'wake'") == 1)
    }

    @Test func aReusedPidDoesNotInheritAnotherSessionsHost() throws {
        let env = try TestEnv()
        func entry(_ sid: String) -> RegistryEntry {
            RegistryEntry(pid: 42, sessionId: sid, status: "idle", statusUpdatedAt: nil, entrypoint: "cli", kind: nil,
                          bridge: false, cwd: env.repo.path)
        }
        func host() -> String? { try? env.store.rows("SELECT host_bundle FROM registry WHERE pid = 42").first?["host_bundle"] as? String }
        env.collector.upsertRegistry(entry("A"), host: "com.mitchellh.ghostty", at: "t1")
        env.collector.upsertRegistry(entry("A"), host: nil, at: "t2")          // a failed read of the same live session
        #expect(host() == "com.mitchellh.ghostty")
        env.collector.upsertRegistry(entry("B"), host: nil, at: "t3")          // pid 42 reused by another session
        #expect(host() == nil)
        env.collector.upsertRegistry(entry("B"), host: "com.anthropic.claudefordesktop", at: "t4")
        try env.store.run("UPDATE registry SET gone_at = 't5' WHERE pid = 42")
        env.collector.upsertRegistry(entry("B"), host: nil, at: "t6")          // same id after the process was gone
        #expect(host() == nil)
    }

    @Test func lineCommandsAnswerWithErrorsNamed() throws {
        let env = try TestEnv()
        let runner = DayRunner(collector: env.collector, book: try book(env))
        let now = at("02:00:00.000")
        #expect(runner.command(["cmd": "line", "action": "open", "name": "Write"], now: now)["line"] as? String == "L1")
        #expect((runner.command(["cmd": "line", "action": "select", "line": "L7"], now: now)["error"] as? String)?.contains("L7") == true)
        #expect(runner.command(["cmd": "line", "action": "done"], now: now)["ok"] as? Bool == true)
        #expect((runner.command(["cmd": "line", "action": "done"], now: now)["error"] as? String) != nil)
        let day = runner.command(["cmd": "day"], now: now.addingTimeInterval(60))
        #expect((day["lines"] as? [[String: Any]])?.first?["state"] as? String == "done")
    }
}

struct GhosttyMapping {
    let candidates = [
        GhosttyMatcher.Candidate(session: "a", pid: 1, title: "We Eat Robots mapping A", cwd: "/tmp/r"),
        GhosttyMatcher.Candidate(session: "b", pid: 2, title: "Same title", cwd: "/tmp/r"),
        GhosttyMatcher.Candidate(session: "c", pid: 3, title: "Same title", cwd: "/tmp/s"),
    ]

    @Test func theTitleBehindTheStatusGlyphNamesTheSession() {
        var m = GhosttyMatcher()
        #expect(m.match(.init(id: "t1", title: "✳ We Eat Robots mapping A", workingDirectory: nil), among: candidates) == "a")
        #expect(m.match(.init(id: "t1", title: "🔔 ✳ We Eat Robots mapping A", workingDirectory: nil), among: candidates) == "a")
    }

    @Test func theDirectoryBreaksATieAndTheMapCoversAMissingTitle() {
        var m = GhosttyMatcher()
        #expect(m.match(.init(id: "t2", title: "✳ Same title", workingDirectory: nil), among: candidates) == nil)
        #expect(m.match(.init(id: "t2", title: "✳ Same title", workingDirectory: "/tmp/s"), among: candidates) == "c")
        // after /clear the tab has no title yet, and pid 3 now runs a new session
        let cleared = [GhosttyMatcher.Candidate(session: "c2", pid: 3, title: nil, cwd: "/tmp/s")] + candidates.dropLast()
        #expect(m.match(.init(id: "t2", title: "✳ Claude Code", workingDirectory: nil), among: cleared) == "c2")
        #expect(m.match(.init(id: "t9", title: "zsh", workingDirectory: nil), among: candidates) == nil)
    }
}
