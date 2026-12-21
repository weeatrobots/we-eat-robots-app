import Foundation
import Testing
@testable import WERCore

struct CollectorLaunchPlan {
    let v = CollectorVersion(protocol: CollectorVersion.currentProtocol, build: "aaa", exe: "/A/bin/wer-capture",
                             pid: 42, startedAt: "2026-10-03T12:00:00Z", home: "/H")

    @Test func aRunningCollectorOfTheSameBuildIsReused() {
        #expect(LaunchPlan.decide(.running(v), bundledBuild: "aaa", socket: "/H/capture.sock", scopeProblem: nil) == .reuse(v))
    }

    @Test func anotherBuildOrProtocolIsOfferedForReplacementNeverStoppedSilently() {
        #expect(LaunchPlan.decide(.running(v), bundledBuild: "bbb", socket: "/H/capture.sock", scopeProblem: nil) == .offerReplace(v))
        var old = v
        old.protocol = 1
        #expect(LaunchPlan.decide(.running(old), bundledBuild: "aaa", socket: "/H/capture.sock", scopeProblem: nil) == .offerReplace(old))
    }

    @Test func aCollectorFromBeforeTheVersionCommandIsRefusedWithAMessage() {
        guard case .error(let m) = LaunchPlan.decide(.older, bundledBuild: "aaa", socket: "/H/capture.sock", scopeProblem: nil)
        else { Issue.record("expected an error"); return }
        #expect(m.contains("/H/capture.sock") && m.contains("Stop it"))
    }

    @Test func nothingRunningStartsTheCarriedCollectorUnlessTheScopeIsMissing() {
        #expect(LaunchPlan.decide(.none, bundledBuild: "aaa", socket: "/H/capture.sock", scopeProblem: nil) == .start)
        #expect(LaunchPlan.decide(.none, bundledBuild: "aaa", socket: "/H/capture.sock", scopeProblem: "no scope")
                == .error("no scope"))
    }

    @Test func theBuildIsTheExecutablesHash() throws {
        let f = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("build-\(UUID().uuidString)")
        try Data("abc".utf8).write(to: f)
        defer { try? FileManager.default.removeItem(at: f) }
        #expect(try CollectorVersion.build(of: f.path) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    @Test func aShutdownStopsOnlyTheCollectorItNames() {
        #expect(v.mismatch(v.expectation) == nil)
        var stale = v.expectation
        stale["pid"] = 41
        #expect(v.mismatch(stale)?.contains("pid 42, not 41") == true)
        stale = v.expectation
        stale["started_at"] = "2026-10-03T11:00:00Z"
        #expect(v.mismatch(stale) != nil)
        stale = v.expectation
        stale["build"] = "bbb"
        #expect(v.mismatch(stale) != nil)
        #expect(v.mismatch([:])?.contains("must name") == true)              // an unbound shutdown is refused
    }

    /// A request as the socket decodes it.
    func wire(_ json: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
    }

    @Test func aMalformedShutdownIsRefusedWhateverTheTypes() {
        let ok = #""build":"aaa","pid":42,"started_at":"2026-10-03T12:00:00Z","home":"/H""#
        #expect(v.mismatch(wire("{\(ok)}")) == nil)
        #expect(v.mismatch(wire(#"{"build":"aaa","pid":42.0,"started_at":"2026-10-03T12:00:00Z","home":"/H"}"#)) == nil)
        let bad = [
            #"{"build":123,"pid":"not-a-pid","started_at":[],"home":123}"#,
            #"{"build":"aaa","pid":true,"started_at":"2026-10-03T12:00:00Z","home":"/H"}"#,
            #"{"build":"aaa","pid":42.5,"started_at":"2026-10-03T12:00:00Z","home":"/H"}"#,
            #"{"build":"aaa","pid":0,"started_at":"2026-10-03T12:00:00Z","home":"/H"}"#,
            #"{"build":"aaa","pid":-42,"started_at":"2026-10-03T12:00:00Z","home":"/H"}"#,
            #"{"build":"aaa","pid":null,"started_at":"2026-10-03T12:00:00Z","home":"/H"}"#,
            #"{"build":"aaa","pid":"42","started_at":"2026-10-03T12:00:00Z","home":"/H"}"#,
            #"{"build":"","pid":42,"started_at":"2026-10-03T12:00:00Z","home":"/H"}"#,
            #"{"build":"aaa","pid":42,"started_at":null,"home":"/H"}"#,
            #"{"build":"aaa","pid":42,"started_at":"2026-10-03T12:00:00Z"}"#,
            #"{"build":"aaa","pid":42,"started_at":"2026-10-03T12:00:00Z","home":""}"#,
            #"{"build":"aaa","pid":42,"started_at":"2026-10-03T12:00:00Z","home":"/other"}"#,
            #"{"build":"aaa","pid":1e300,"started_at":"2026-10-03T12:00:00Z","home":"/H"}"#,
        ]
        for json in bad { #expect(v.mismatch(wire(json)) != nil, "accepted \(json)") }
        // Swift values as the app sends them: a Bool is not a pid
        var b = v.expectation
        b["pid"] = true
        #expect(v.mismatch(b) != nil)
    }

    @Test func afterSpawnOnlyTheAppsOwnBuildCountsAsStarted() {
        #expect(LaunchPlan.afterSpawn(.none, bundledBuild: "aaa", socket: "/s") == nil)
        #expect(LaunchPlan.afterSpawn(.running(v), bundledBuild: "aaa", socket: "/s") == .reuse(v))
        #expect(LaunchPlan.afterSpawn(.running(v), bundledBuild: "bbb", socket: "/s") == .offerReplace(v))
        guard case .error? = LaunchPlan.afterSpawn(.older, bundledBuild: "aaa", socket: "/s") else {
            Issue.record("an older collector answering after the spawn is an error"); return
        }
    }

    @Test func laterChecksReportWhatAnswersNowAndNeverAssumeRunning() {
        #expect(LaunchPlan.health(was: v, now: .running(v), bundledBuild: "aaa") == .same)
        #expect(LaunchPlan.health(was: v, now: .none, bundledBuild: "aaa") == .gone)
        #expect(LaunchPlan.health(was: v, now: .older, bundledBuild: "aaa") == .older)
        var again = v
        again.pid = 43
        #expect(LaunchPlan.health(was: v, now: .running(again), bundledBuild: "aaa") == .restarted(again))
        var other = again
        other.build = "ccc"
        #expect(LaunchPlan.health(was: v, now: .running(other), bundledBuild: "aaa") == .otherBuild(other))
    }
}
