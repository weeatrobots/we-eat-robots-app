import Foundation
import Testing
@testable import WERCore

private let t0 = "2026-10-03T10:00:00.000Z"

private func human(_ uuid: String, _ ts: String, cwd: URL) -> [String: Any] {
    ["type": "user", "uuid": uuid, "timestamp": ts, "cwd": cwd.path, "turnOrigin": "human",
     "origin": ["kind": "human"], "message": ["content": "SECRET PROMPT"]]
}

struct CollectorIntake {
    @Test func storesAnInScopeEventOnceAcrossSocketAndSpoolReplay() throws {
        let env = try TestEnv()
        let line = env.line(["id": "e1", "ts": t0, "event": "SessionStart", "session_id": "S", "source": "startup"])
        #expect(env.collector.ingest(line: line, provenance: "hook") == .stored)
        #expect(env.collector.ingest(line: line, provenance: "spool") == .duplicate)
        #expect(env.count("SELECT count(*) FROM event") == 1)
    }

    @Test func dropsOutOfScopeBeforeStoringAndKeepsTheSessionDropped() throws {
        let env = try TestEnv()
        _ = env.collector.ingest(line: env.line(["ts": t0, "event": "SessionStart", "session_id": "W", "source": "startup"]),
                                 provenance: "hook")
        #expect(env.count("SELECT count(*) FROM event WHERE session_id = 'W'") == 1)
        let out = env.collector.ingest(line: env.line(["ts": t0, "event": "UserPromptSubmit", "session_id": "W",
                                                       "cwd": env.deny.appendingPathComponent("r").path,
                                                       "session_title": "Work title"]), provenance: "hook")
        #expect(out == .dropped("deny_path"))
        // the session is purged and stays out, even for a later personal-looking event
        #expect(env.count("SELECT count(*) FROM event WHERE session_id = 'W'") == 0)
        #expect(env.count("SELECT count(*) FROM session WHERE id = 'W'") == 0)
        #expect(env.collector.ingest(line: env.line(["ts": t0, "event": "Stop", "session_id": "W"]), provenance: "hook")
                == .dropped("deny_path"))
        #expect(env.count("SELECT count(*) FROM session WHERE title = 'Work title'") == 0)
    }

    @Test func missingWorkingDirectoryIsDroppedWithoutContent() throws {
        let env = try TestEnv()
        let obj: [String: Any] = ["id": "e2", "ts": t0, "event": "UserPromptSubmit", "session_id": "U",
                                  "config_dir": env.personal.path, "session_title": "Unknown"]
        let out = env.collector.ingest(line: try JSONSerialization.data(withJSONObject: obj), provenance: "spool")
        #expect(out == .dropped("path_unknown"))
        #expect(env.count("SELECT count(*) FROM event") == 0)
        #expect(env.count("SELECT count(*) FROM dropped WHERE session_id = 'U' AND reason = 'path_unknown'") == 1)
    }

    @Test func workConfigFolderIsDropped() throws {
        let env = try TestEnv()
        let out = env.collector.ingest(line: env.line(["ts": t0, "event": "SessionStart", "session_id": "K",
                                                       "config_dir": env.work.path]), provenance: "hook")
        #expect(out == .dropped("config_dir"))
        #expect(env.count("SELECT count(*) FROM event") == 0)
    }

    @Test func intakeReportsWhatBecameOfEachEvent() throws {
        let env = try TestEnv()
        let ok: [String: Any] = ["id": "i1", "ts": t0, "event": "SessionStart", "session_id": "S", "cwd": env.repo.path,
                                 "config_dir": env.personal.path]
        var denied = ok
        denied["id"] = "i2"; denied["session_id"] = "W"; denied["cwd"] = env.deny.path
        let out = env.collector.intake([ok, ok, denied, ["id": "i3"]], provenance: "shadow")
        #expect(out == ["i1": "duplicate", "i2": "dropped:deny_path", "i3": "invalid"])
        #expect(env.count("SELECT count(*) FROM event WHERE provenance = 'shadow'") == 1)
    }

    @Test func hookDropMarkerKeepsTheSessionOut() throws {
        let env = try TestEnv()
        _ = env.collector.ingest(line: try JSONSerialization.data(withJSONObject: [
            "v": 1, "id": "m", "ts": t0, "event": "_dropped", "reason": "deny_path", "session_id": "M"]), provenance: "hook")
        #expect(env.collector.ingest(line: env.line(["ts": t0, "event": "SessionStart", "session_id": "M"]), provenance: "hook")
                == .dropped("deny_path"))
    }
}

struct CollectorTranscripts {
    @Test func humanPromptsByProvenanceAndTaskNoticesAreNotHuman() throws {
        let env = try TestEnv()
        let t = env.transcriptPath("S", cwd: env.repo).path
        for (id, ts, kind) in [("a", "2026-10-03T10:00:00.000Z", "SessionStart"),
                               ("b", "2026-10-03T10:00:01.050Z", "UserPromptSubmit"),
                               ("c", "2026-10-03T10:00:30.050Z", "UserPromptSubmit")] {
            _ = env.collector.ingest(line: env.line(["id": id, "ts": ts, "event": kind, "session_id": "S",
                                                     "source": "startup", "transcript_path": t]), provenance: "hook")
        }
        try env.writeTranscript("S", cwd: env.repo, records: [
            human("p1", "2026-10-03T10:00:01.000Z", cwd: env.repo),                    // matched by hook b
            ["type": "user", "uuid": "n1", "timestamp": "2026-10-03T10:00:30.000Z", "cwd": env.repo.path,
             "turnOrigin": "task_notification", "origin": ["kind": "task-notification"]],   // hook c fired for it
            human("p2", "2026-10-03T10:01:00.000Z", cwd: env.repo),                    // no hook: backfill
            ["type": "user", "uuid": "r1", "timestamp": "2026-10-03T10:01:01.000Z", "cwd": env.repo.path,
             "message": ["content": [["type": "tool_result"]]]],
            ["type": "ai-title", "aiTitle": "Mine", "sessionId": "S"],
        ])
        env.collector.syncTranscripts()
        let rows = try env.store.rows("SELECT uuid, provenance FROM prompt WHERE kind = 'human' ORDER BY uuid")
        #expect(rows.map { "\($0["uuid"]!):\($0["provenance"]!)" } == ["p1:hook", "p2:backfill"])
        #expect(env.count("SELECT count(*) FROM prompt WHERE kind = 'task' AND claimed_event = 'c'") == 1)
        #expect(env.count("SELECT count(*) FROM session WHERE title = 'Mine'") == 1)
        let stored = try env.store.rows("SELECT * FROM event") + (try env.store.rows("SELECT * FROM prompt"))
        #expect(!"\(stored)".contains("SECRET"))
    }

    @Test func aRenameInTheChatsRecordBeatsTheHooksName() throws {
        let env = try TestEnv()
        // The hook carries the name the chat started with, on every event, even after a rename (backlog: rename gaps).
        let start = env.line(["id": "h1", "ts": "2026-10-03T10:00:00.000Z", "event": "SessionStart", "session_id": "R",
                              "source": "startup", "session_title": "First name"])
        _ = env.collector.ingest(line: start, provenance: "hook")
        #expect(try env.store.rows("SELECT title FROM session WHERE id = 'R'").first?["title"] as? String == "First name")
        try env.writeTranscript("R", cwd: env.repo, records: [
            human("r1", "2026-10-03T10:00:01.000Z", cwd: env.repo),
            ["type": "ai-title", "aiTitle": "Machine name", "sessionId": "R"],
            ["type": "custom-title", "customTitle": "Renamed", "sessionId": "R"],
            ["type": "ai-title", "aiTitle": "Later machine name", "sessionId": "R"],
        ])
        env.collector.syncTranscripts()
        #expect(try env.store.rows("SELECT title FROM session WHERE id = 'R'").first?["title"] as? String == "Renamed")
        _ = env.collector.ingest(line: env.line(["id": "h2", "ts": "2026-10-03T10:00:30.000Z", "event": "UserPromptSubmit",
                                                 "session_id": "R", "session_title": "First name"]), provenance: "hook")
        #expect(try env.store.rows("SELECT title FROM session WHERE id = 'R'").first?["title"] as? String == "Renamed")
    }

    @Test func aSpooledHookKeepsSpoolProvenance() throws {
        let env = try TestEnv()
        _ = env.collector.ingest(line: env.line(["id": "u", "ts": "2026-10-03T10:00:01.100Z", "event": "UserPromptSubmit",
                                                 "session_id": "S"]), provenance: "spool")
        try env.writeTranscript("S", cwd: env.repo, records: [human("p", "2026-10-03T10:00:01.000Z", cwd: env.repo)])
        env.collector.syncTranscripts(["S"])
        #expect(try env.store.rows("SELECT provenance FROM prompt WHERE uuid = 'p'").first?["provenance"] as? String == "spool")
    }

    @Test(arguments: [false, true])
    func aMissedHumanHookIsNotCreditedToANearbyTaskNotice(withPromptIds: Bool) throws {
        let env = try TestEnv()
        // Only the task notice's hook arrived; the human prompt's hook was lost.
        var event: [String: Any] = ["id": "t", "ts": "2026-10-03T10:00:11.050Z", "event": "UserPromptSubmit", "session_id": "S"]
        if withPromptIds { event["prompt_id"] = "turn-task" }
        _ = env.collector.ingest(line: env.line(event), provenance: "hook")
        var humanRec = human("h", "2026-10-03T10:00:10.000Z", cwd: env.repo)
        var notice: [String: Any] = ["type": "user", "uuid": "n", "timestamp": "2026-10-03T10:00:11.000Z", "cwd": env.repo.path,
                                     "turnOrigin": "task_notification", "origin": ["kind": "task-notification"]]
        if withPromptIds { humanRec["promptId"] = "turn-human"; notice["promptId"] = "turn-task" }
        try env.writeTranscript("S", cwd: env.repo, records: [humanRec, notice])
        env.collector.syncTranscripts(["S"])
        let provenance = try env.store.rows("SELECT provenance FROM prompt WHERE uuid = 'h'").first?["provenance"] as? String
        #expect(provenance == (withPromptIds ? "backfill" : "ambiguous"))
        #expect(env.count("SELECT count(*) FROM event WHERE claimed_by = 'h'") == 0)
    }

    @Test func headlessRunsStayOutOfTrails() throws {
        let env = try TestEnv()
        // H: only a headless run. X: typed earlier in pid 10, resumed headless by `claude -p --resume` in pid 20.
        for (sid, pid, ts, kind, source, reason) in [
            ("H", 50, "10:00:00.000", "SessionStart", "startup", ""), ("H", 50, "10:00:01.000", "UserPromptSubmit", "", ""),
            ("X", 10, "09:00:00.000", "SessionStart", "startup", ""), ("X", 10, "09:00:05.050", "UserPromptSubmit", "", ""),
            ("X", 10, "09:01:00.000", "SessionEnd", "", "prompt_input_exit"),
            ("X", 20, "11:00:00.000", "SessionStart", "resume", ""), ("X", 20, "11:00:00.300", "UserPromptSubmit", "", ""),
            ("X", 20, "11:00:09.000", "SessionEnd", "", "other"),
        ] as [(String, Int, String, String, String, String)] {
            var f: [String: Any] = ["ts": "2026-10-03T\(ts)Z", "event": kind, "session_id": sid, "claude_pid": pid]
            if !source.isEmpty { f["source"] = source }
            if !reason.isEmpty { f["reason"] = reason }
            _ = env.collector.ingest(line: env.line(f), provenance: "hook")
        }
        try env.writeTranscript("H", cwd: env.repo, records: [
            ["type": "user", "uuid": "h1", "timestamp": "2026-10-03T10:00:01.000Z", "cwd": env.repo.path, "turnOrigin": "sdk"]])
        try env.writeTranscript("X", cwd: env.repo, records: [
            human("x1", "2026-10-03T09:00:05.000Z", cwd: env.repo),
            ["type": "user", "uuid": "x2", "timestamp": "2026-10-03T11:00:00.300Z", "cwd": env.repo.path, "turnOrigin": "sdk"]])
        env.collector.syncTranscripts()
        let trails = Chaining.trails(env.collector.chainEvents(), forkParents: [:])
        #expect(trails.map(\.sessions) == [["X"]])
        #expect(trails.first?.pids == [10])
        #expect(env.collector.chainEvents().allSatisfy { $0.pid == 10 })
    }

    @Test func anOverlappingHeadlessProcessIsJudgedByItsOwnRun() throws {
        let env = try TestEnv()
        // pid 10 is the typed session; pid 20, `claude -p --resume X`, starts one second
        // after the typed prompt and finishes while pid 10 is still open.
        for (pid, start, ts, kind, source, reason, promptId) in [
            (10, "Sat Oct  3 09:00:00 2026", "09:00:00.000", "SessionStart", "startup", "", ""),
            (10, "Sat Oct  3 09:00:00 2026", "09:05:00.050", "UserPromptSubmit", "", "", "ph"),
            (20, "Sat Oct  3 09:05:01 2026", "09:05:01.000", "SessionStart", "resume", "", ""),
            (20, "Sat Oct  3 09:05:01 2026", "09:05:01.500", "UserPromptSubmit", "", "", "pq"),
            (20, "Sat Oct  3 09:05:01 2026", "09:05:04.000", "SessionEnd", "", "other", ""),
            (10, "Sat Oct  3 09:00:00 2026", "09:30:00.000", "SessionEnd", "", "prompt_input_exit", ""),
        ] as [(Int, String, String, String, String, String, String)] {
            var f: [String: Any] = ["ts": "2026-10-03T\(ts)Z", "event": kind, "session_id": "X", "claude_pid": pid,
                                    "claude_start": start]
            if !source.isEmpty { f["source"] = source }
            if !reason.isEmpty { f["reason"] = reason }
            if !promptId.isEmpty { f["prompt_id"] = promptId }
            _ = env.collector.ingest(line: env.line(f), provenance: "hook")
        }
        var typed = human("x1", "2026-10-03T09:05:00.000Z", cwd: env.repo)
        typed["promptId"] = "ph"
        try env.writeTranscript("X", cwd: env.repo, records: [
            typed,
            ["type": "user", "uuid": "x2", "timestamp": "2026-10-03T09:05:01.500Z", "cwd": env.repo.path,
             "turnOrigin": "sdk", "promptId": "pq"]])
        env.collector.syncTranscripts()
        let trails = Chaining.trails(env.collector.chainEvents(), forkParents: [:])
        #expect(trails.map(\.pids) == [[10]])
        #expect(env.collector.chainEvents().allSatisfy { $0.pid == 10 })
    }

    @Test func copiedHistoryInAChildWithoutItsParentIsHeldNotAttributed() throws {
        let env = try TestEnv()
        // Only the fork was captured (from the registry, say); its parent never was.
        _ = env.collector.ingest(line: env.line(["ts": Clock.iso(), "event": "Stop", "session_id": "F", "claude_pid": 2]),
                                 provenance: "hook")
        try env.writeTranscript("F", cwd: env.repo, records: [
            human("pp", "2026-10-01T10:00:01.000Z", cwd: env.repo),
            human("fp", Clock.iso(Date().addingTimeInterval(1)), cwd: env.repo)])
        env.collector.syncTranscripts(["F"])
        #expect(try env.store.rows("SELECT uuid FROM prompt WHERE kind = 'human'").compactMap { $0["uuid"] as? String } == ["fp"])
        #expect(env.count("SELECT count(*) FROM copied WHERE uuid = 'pp' AND session_id = 'F'") == 1)
        #expect((env.collector.status()["today"] as? [String: Any])?["copied_prompts_held"] as? Int == 1)
    }

    @Test(arguments: [true, false])
    func forkCopiesStayWithTheParentInEitherReadOrder(childFirst: Bool) throws {
        let env = try TestEnv()
        let pt = env.transcriptPath("P", cwd: env.repo).path
        let ct = env.transcriptPath("F", cwd: env.repo).path
        _ = env.collector.ingest(line: env.line(["ts": "2026-10-03T10:00:00.000Z", "event": "SessionStart", "session_id": "P",
                                                 "source": "startup", "claude_pid": 1, "transcript_path": pt]), provenance: "hook")
        _ = env.collector.ingest(line: env.line(["ts": "2026-10-03T10:05:00.000Z", "event": "SessionStart", "session_id": "F",
                                                 "source": "fork", "claude_pid": 2, "transcript_path": ct]), provenance: "hook")
        let parentPrompt = human("pp", "2026-10-03T10:00:01.000Z", cwd: env.repo)
        try env.writeTranscript("P", cwd: env.repo, records: [parentPrompt])
        var copy = parentPrompt
        copy["sessionId"] = "F"
        try env.writeTranscript("F", cwd: env.repo, records: [copy, human("fp", "2026-10-03T10:05:01.000Z", cwd: env.repo)])
        for sid in childFirst ? ["F", "P"] : ["P", "F"] { env.collector.syncTranscripts([sid]) }
        env.collector.syncTranscripts()
        let owners = try env.store.rows("SELECT uuid, session_id FROM prompt WHERE kind = 'human' ORDER BY uuid")
        #expect(owners.map { "\($0["uuid"]!):\($0["session_id"]!)" } == ["fp:F", "pp:P"])
        #expect(env.collector.forkParents() == ["F": "P"])
        let trails = Chaining.trails(env.collector.chainEvents(), forkParents: env.collector.forkParents())
        #expect(trails.count == 1)
    }

    @Test func forkCopiesStayWithTheParentWithoutARecordedForkStart() throws {
        let env = try TestEnv()
        // Capture began after the fork: no SessionStart(fork) is stored for F.
        _ = env.collector.ingest(line: env.line(["ts": "2026-10-03T10:00:00.000Z", "event": "SessionStart", "session_id": "P",
                                                 "source": "startup", "claude_pid": 1]), provenance: "hook")
        _ = env.collector.ingest(line: env.line(["ts": "2026-10-03T10:06:00.000Z", "event": "Stop", "session_id": "F",
                                                 "claude_pid": 2]), provenance: "hook")
        let parentPrompt = human("pp", "2026-10-03T10:00:01.000Z", cwd: env.repo)
        try env.writeTranscript("P", cwd: env.repo, records: [parentPrompt])
        Thread.sleep(forTimeInterval: 0.2)          // the fork's file is created later, as when it forks
        var copy = parentPrompt
        copy["sessionId"] = "F"
        try env.writeTranscript("F", cwd: env.repo, records: [copy, human("fp", "2026-10-03T10:05:59.000Z", cwd: env.repo)])
        env.collector.syncTranscripts(["F"])        // child first
        env.collector.syncTranscripts(["P"])
        let owners = try env.store.rows("SELECT uuid, session_id FROM prompt WHERE kind = 'human' ORDER BY uuid")
        #expect(owners.map { "\($0["uuid"]!):\($0["session_id"]!)" } == ["fp:F", "pp:P"])
    }

    @Test func aDeniedRecordInATrustedFolderDropsTheSession() throws {
        let env = try TestEnv()
        _ = env.collector.ingest(line: env.line(["ts": "2026-10-03T10:00:00.000Z", "event": "SessionStart", "session_id": "D",
                                                 "source": "startup"]), provenance: "hook")
        try env.writeTranscript("D", cwd: env.repo, records: [
            ["type": "custom-title", "customTitle": "Work title", "sessionId": "D"],
            human("w", "2026-10-03T10:00:01.000Z", cwd: env.deny.appendingPathComponent("r"))])
        env.collector.syncTranscripts()
        #expect(env.count("SELECT count(*) FROM prompt") == 0)
        #expect(env.count("SELECT count(*) FROM session WHERE title = 'Work title'") == 0)
        #expect(env.count("SELECT count(*) FROM dropped WHERE session_id = 'D'") == 1)
    }

    @Test func aliasEncodedTranscriptIntoDeniedFolderIsNeverOpened() throws {
        let env = try TestEnv()
        // The session's hook was refused while the collector was down, so no marker exists.
        // A later resume from a personal folder reaches intake with the old session id.
        let aliased = env.alias.appendingPathComponent("repo")
        try env.writeTranscript("A", cwd: aliased, records: [
            ["type": "custom-title", "customTitle": "Work title", "sessionId": "A"],
            human("w1", "2026-10-03T09:00:00.000Z", cwd: aliased),
        ])
        #expect(env.scope.allowsProjectFolder(env.projectFolder(for: aliased).lastPathComponent))   // the folder name alone passes
        let opened = env.recordOpens()
        _ = env.collector.ingest(line: env.line(["ts": "2026-10-03T10:00:00.000Z", "event": "SessionStart", "session_id": "A",
                                                 "source": "resume", "transcript_path": env.transcriptPath("A", cwd: aliased).path]),
                                 provenance: "hook")
        env.collector.syncTranscripts()
        env.collector.syncTranscripts(["A"])
        #expect(opened.paths.isEmpty)
        #expect(env.count("SELECT count(*) FROM prompt") == 0)
        #expect(env.count("SELECT count(*) FROM session WHERE title = 'Work title'") == 0)
    }
}

struct CollectorSpool {
    func waitExit(_ p: Process) { p.waitUntilExit() }

    @Test func writerHeldOpenAcrossRenameIsNotLost() throws {
        let env = try TestEnv()
        // One line already in the spool, so the drain renames a file the slow writer has open.
        _ = try env.runHook(["hook_event_name": "SessionStart", "session_id": "S", "cwd": env.repo.path, "source": "startup"])
            .waitUntilExit()
        let slow = try env.runHook(["hook_event_name": "Stop", "session_id": "S", "cwd": env.repo.path],
                                   extraEnv: ["WER_TEST_SPOOL_PAUSE": "1.5"])
        Thread.sleep(forTimeInterval: 0.4)               // the slow writer has opened the old file
        let first = env.collector.drainSpool()
        #expect(first.stored == 1)
        slow.waitUntilExit()                             // it resumes 1.1 s after the drain read and unlinked
        let second = env.collector.drainSpool()
        #expect(second.stored == 1)
        #expect(env.count("SELECT count(*) FROM event WHERE session_id = 'S'") == 2)
    }

    @Test func concurrentAppendsDuringDrainingAllArriveOnce() throws {
        let env = try TestEnv()
        var writers: [Process] = []
        for i in 0..<24 {
            writers.append(try env.runHook(["hook_event_name": "UserPromptSubmit", "session_id": "C\(i % 3)",
                                            "cwd": env.repo.path]))
            if i % 4 == 0 { env.collector.drainSpool() }
        }
        writers.forEach { $0.waitUntilExit() }
        env.collector.drainSpool()
        #expect(env.count("SELECT count(*) FROM event") == 24)
        #expect(env.count("SELECT count(DISTINCT id) FROM event") == 24)
        #expect(env.collector.spoolBacklog() == 0)
    }

    @Test func excludedEventsNeverReachTheSpool() throws {
        let env = try TestEnv()
        try env.runHook(["hook_event_name": "UserPromptSubmit", "session_id": "W", "cwd": env.alias.appendingPathComponent("r").path,
                         "session_title": "Work"]).waitUntilExit()
        try env.runHook(["hook_event_name": "UserPromptSubmit", "session_id": "K", "cwd": env.repo.path], configDir: env.work)
            .waitUntilExit()
        #expect(env.collector.spoolBacklog() == 0)
        #expect(!FileManager.default.fileExists(atPath: env.paths.spool.path))
    }

    @Test func failedStoreWritesAreKeptAndReported() throws {
        let env = try TestEnv()
        try env.runHook(["hook_event_name": "SessionStart", "session_id": "S", "cwd": env.repo.path]).waitUntilExit()
        try env.store.exec("DROP TABLE event")
        let result = env.collector.drainSpool()
        #expect(result.failed == 1)
        #expect(env.collector.failedSpoolLines() == 1)
    }
}

struct ForksWithoutHooks {
    /// With no hook event at all, a fork is matched to its parent by the records its
    /// transcript shares with the parent's, and its prompts count toward the parent's task.
    @Test func aForkIsRecognizedFromItsTranscriptAndJoinsItsParentsTask() throws {
        let env = try TestEnv()
        for sid in ["P", "F"] {
            try env.store.run("""
                INSERT INTO session(id, config_dir, cwd, entrypoint, first_seen, provenance) VALUES (?,?,?,'claude-desktop',?,'registry')
                """, [.text(sid), .text(env.personal.path), .text(env.repo.path), .text("2026-10-03T10:00:00.000Z")])
            env.collector.trustFolders(of: env.repo.path, session: sid)
        }
        let parentPrompt = human("pp", "2026-10-03T10:00:01.000Z", cwd: env.repo)
        try env.writeTranscript("P", cwd: env.repo, records: [parentPrompt])
        var copy = parentPrompt
        copy["sessionId"] = "F"
        try env.writeTranscript("F", cwd: env.repo, records: [copy, human("fp", "2026-10-03T10:05:59.000Z", cwd: env.repo)])
        try FileManager.default.setAttributes([.creationDate: Clock.parse("2026-10-03T10:05:00.000Z")!],
                                              ofItemAtPath: env.transcriptPath("F", cwd: env.repo).path)
        env.collector.syncTranscripts(["P"])
        env.collector.syncTranscripts(["F"])
        #expect(env.count("SELECT count(*) FROM event") == 0)
        #expect(env.collector.forkParents() == ["F": "P"])
        #expect(env.count("SELECT count(*) FROM copied WHERE session_id = 'F'") == 1)

        let book = try DayBook(store: env.store, paths: env.paths, now: Clock.parse("2026-10-01T00:00:00Z")!)
        book.timeZone = { TimeZone(identifier: "Asia/Bangkok")! }
        let runner = DayRunner(collector: env.collector, book: book)
        try runner.attachPending(now: Clock.parse("2026-10-03T10:06:00.000Z")!)
        let outcomes = try env.store.rows("SELECT uuid, outcome FROM day_prompt ORDER BY uuid")
        #expect(outcomes.map { "\($0["uuid"]!):\($0["outcome"]!)" } == ["fp:chained", "pp:opened"])
        #expect(try book.taskOfSession("F")?.task == book.taskOfSession("P")?.task)
        #expect(try book.taskOfSession("F")?.origin == "fork")
    }
}
