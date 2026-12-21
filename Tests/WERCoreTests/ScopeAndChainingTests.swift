import Foundation
import Testing
@testable import WERCore

struct ScopeRules {
    @Test func wholeComponentsOnly() throws {
        let env = try TestEnv()
        #expect(env.scope.isDenied(env.deny.appendingPathComponent("repo").path))
        #expect(!env.scope.isDenied(env.deny.path + "Other"))
        #expect(env.scope.isDenied(env.deny.path.replacingOccurrences(of: "Private", with: "PRIVATE")))
    }

    @Test func symlinkAliasIsDenied() throws {
        let env = try TestEnv()
        #expect(env.scope.isDenied(env.alias.appendingPathComponent("repo").path))
    }

    @Test func missingWorkingDirectoryIsUnprovable() throws {
        let env = try TestEnv()
        #expect(env.scope.dropReason(configDir: env.personal.path, cwd: nil, transcriptPath: nil) == .pathUnknown)
        #expect(env.scope.dropReason(configDir: env.personal.path, cwd: "", transcriptPath: nil) == .pathUnknown)
    }

    @Test func configFolderMustBeAllowed() throws {
        let env = try TestEnv()
        #expect(env.scope.dropReason(configDir: env.work.path, cwd: env.repo.path, transcriptPath: nil) == .configDir)
        #expect(env.scope.dropReason(configDir: env.personal.path, cwd: env.repo.path, transcriptPath: nil) == nil)
    }

    @Test func encodedDeniedProjectFolderIsRefused() throws {
        let env = try TestEnv()
        let t = env.transcriptPath("s", cwd: env.deny.appendingPathComponent("repo"))
        #expect(env.scope.dropReason(configDir: env.personal.path, cwd: env.repo.path, transcriptPath: t.path) == .denyPath)
    }

    /// macOS withholds the environment of Apple's own binaries from sysctl, so the
    /// probe is a non-system interpreter; `claude` is not a system binary either.
    static let nonSystemPython = ["/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12",
                                  "/opt/homebrew/bin/python3"].first { FileManager.default.isExecutableFile(atPath: $0) }

    @Test(.enabled(if: nonSystemPython != nil))
    func registryReadsConfigFolderFromProcessEnvironment() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ScopeRules.nonSystemPython!)
        p.arguments = ["-c", "import time; time.sleep(5)"]
        p.environment = ["CLAUDE_CONFIG_DIR": "/tmp/some-config", "PATH": "/bin"]
        try p.run()
        defer { p.terminate() }
        Thread.sleep(forTimeInterval: 0.3)
        #expect(Registry.configDir(pid: Int(p.processIdentifier)) == .set("/tmp/some-config"))
        #expect(Registry.configDir(pid: Int(getpid())) != .set("/tmp/some-config"))
    }
}

private func ev(_ ts: String, _ kind: String, _ sid: String, pid: Int?, source: String? = nil, reason: String? = nil,
                agent: String? = nil, start: String? = nil) -> ChainEvent {
    ChainEvent(ts: "2026-10-03T10:00:\(ts)Z", kind: kind, sessionId: sid, pid: pid, source: source, reason: reason,
               agentId: agent, processStart: start)
}

struct ChainingRules {
    @Test func compactClearAndInProcessResumeShareOneTrail() {
        let t = Chaining.trails([
            ev("01.000", "SessionStart", "A", pid: 1, source: "startup"),
            ev("02.000", "SessionStart", "A", pid: 1, source: "compact"),
            ev("03.000", "SessionEnd", "A", pid: 1, reason: "clear"),
            ev("03.004", "SessionStart", "B", pid: 1, source: "clear"),
            ev("04.000", "SessionStart", "C", pid: 1, source: "resume"),   // tie: end sorts first
            ev("04.000", "SessionEnd", "B", pid: 1, reason: "resume"),
        ], forkParents: [:])
        #expect(t.count == 1)
        #expect(t[0].sessions == ["A", "B", "C"])
        #expect(t[0].links.map(\.type) == ["startup", "compact", "clear", "resume_in_process"])
    }

    @Test func resumeInNewProcessJoinsBySessionId() {
        let t = Chaining.trails([
            ev("01.000", "SessionStart", "A", pid: 1, source: "startup"),
            ev("02.000", "SessionEnd", "A", pid: 1, reason: "other"),
            ev("03.000", "SessionStart", "A", pid: 2, source: "resume"),
        ], forkParents: [:])
        #expect(t.count == 1)
        #expect(t[0].links.last == Link(type: "resume", session: "A", pid: 2, priorPid: 1))
    }

    @Test func forkJoinsItsParent() {
        let t = Chaining.trails([
            ev("01.000", "SessionStart", "A", pid: 1, source: "startup"),
            ev("05.000", "SessionStart", "F", pid: 2, source: "fork"),
        ], forkParents: ["F": "A"])
        #expect(t.count == 1)
        #expect(t[0].links.last == Link(type: "fork", from: "A", to: "F", pid: 2))
    }

    @Test func reusedPidAfterExitStartsANewTrail() {
        let t = Chaining.trails([
            ev("01.000", "SessionStart", "A", pid: 7, source: "startup"),
            ev("02.000", "SessionEnd", "A", pid: 7, reason: "prompt_input_exit"),
            ev("09.000", "SessionStart", "X", pid: 7, source: "startup"),
            ev("10.000", "UserPromptSubmit", "X", pid: 7),
        ], forkParents: [:])
        #expect(t.count == 2)
        #expect(Set(t.map(\.sessions)) == [["A"], ["X"]])
    }

    @Test func reusedPidWithoutEndIsSplitByProcessStart() {
        let t = Chaining.trails([
            ev("01.000", "SessionStart", "A", pid: 7, source: "startup", start: "Sat Oct  3 09:00:00 2026"),
            ev("09.000", "SessionStart", "X", pid: 7, source: "resume", start: "Sat Oct  3 10:00:00 2026"),
        ], forkParents: [:])
        #expect(t.count == 2)
    }

    @Test func clearKeepsTheTrailWhenStartTimesMatch() {
        let s = "Sat Oct  3 09:00:00 2026"
        let t = Chaining.trails([
            ev("01.000", "SessionStart", "A", pid: 7, source: "startup", start: s),
            ev("02.000", "SessionEnd", "A", pid: 7, reason: "clear", start: s),
            ev("02.001", "SessionStart", "B", pid: 7, source: "clear", start: s),
        ], forkParents: [:])
        #expect(t.count == 1)
        #expect(t[0].sessions == ["A", "B"])
    }

    @Test func subagentEventsTakeNoPart() {
        let t = Chaining.trails([
            ev("01.000", "SessionStart", "A", pid: 1, source: "startup"),
            ev("02.000", "PostToolUse", "Z", pid: 9, agent: "agent-1"),
        ], forkParents: [:])
        #expect(t.count == 1)
        #expect(t[0].sessions == ["A"])
    }
}
