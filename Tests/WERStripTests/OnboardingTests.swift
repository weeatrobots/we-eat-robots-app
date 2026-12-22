import Foundation
import Testing
@testable import WERCore
@testable import WERStrip

private let usual = "/Users/sample/.claude", work = "/Users/sample/.claude-work"

private func facts(scope: Scope.Reading = .folders([usual]), collector: CaptureFacts.Collector = .running,
                   plugins: [String: ClaudeSetup.PluginState] = [usual: .on], seen: SessionsSeen? = nil) -> CaptureChecklist {
    CaptureChecklist(CaptureFacts(scope: scope, found: [usual, work], collector: collector, plugins: plugins, seen: seen))
}

@Suite struct CaptureChecklistTests {
    @Test func theFirstThingMissingIsTheOneToActOn() {
        let failed = CaptureFacts.Collector.failed("No readable scope")
        #expect(facts(scope: .missing, collector: failed, plugins: [:]).need == .allow([usual, work]))
        #expect(facts(scope: .unreadable, collector: failed, plugins: [:]).need == .repairScope)
        #expect(facts(collector: .checking, plugins: [usual: .missing]).need == .wait)
        #expect(facts(collector: failed, plugins: [usual: .missing]).need == .startCollector("No readable scope"))
        #expect(facts(collector: .otherBuild).need == .replaceCollector)
        #expect(facts(plugins: [usual: .missing]).need == .installPlugin([usual]))
        #expect(facts(plugins: [usual: .off]).need == .enablePlugin([usual]))
        #expect(facts().need == .openSession)
    }

    @Test func theStepsBeforeTheOpenOneAreMet() {
        let c = facts(plugins: [usual: .missing])
        #expect(CaptureChecklist.Step.allCases.map(c.met) == [true, true, false, false])
        #expect(!c.works && c.running)
        #expect(!facts(collector: .failed("gone")).running)
    }

    @Test func onePluginThatIsOnIsEnough() {
        let two = Scope.Reading.folders([usual, work])
        #expect(facts(scope: two, plugins: [usual: .missing, work: .on]).need == .openSession)
        #expect(facts(scope: two, plugins: [usual: .missing, work: .off]).need == .enablePlugin([work]))
        #expect(facts(scope: two, plugins: [usual: .missing, work: .missing]).need == .installPlugin([usual, work]))
    }

    @Test func aSessionHeardThroughThePluginSettlesEveryStep() {
        // Claude Code's own files may say otherwise, as with a plugin loaded for one session.
        let c = facts(plugins: [usual: .missing], seen: SessionsSeen(hooked: 1, name: "Tide chart"))
        #expect(c.works && c.need == nil)
        #expect(CaptureChecklist.Step.allCases.allSatisfy(c.met))
        // Not while the collector is down: what it saw before says nothing about now.
        #expect(!facts(collector: .failed("gone"), seen: SessionsSeen(hooked: 1)).works)
    }

    @Test func sessionsOpenWithoutAnEventNeedTheirPluginReloaded() {
        #expect(facts(seen: SessionsSeen(hooked: 0, silent: 2)).need == .reload(2))
        #expect(facts(seen: SessionsSeen(hooked: 0)).need == .openSession)
    }

    @Test func theStatusReplyTellsHeardSessionsFromSilentOnes() {
        let live: [[String: Any]] = [
            ["pid": 1, "evidence": "registry_only", "title": "Old session", "headless": 0],
            ["pid": 2, "evidence": "hooks", "title": "Tide chart", "headless": 0],
            ["pid": 3, "evidence": "registry_only", "title": "A bot's own", "headless": 1],
            ["pid": 4, "evidence": "registry_only", "title": NSNull(), "headless": NSNull()],
        ]
        #expect(SessionsSeen(status: ["live": live, "today": ["sessions": 1]]) == SessionsSeen(hooked: 1, name: "Tide chart", silent: 2))
        // One that was heard and has closed since still proves that capture works.
        #expect(SessionsSeen(status: ["live": [[String: Any]](), "today": ["sessions": 3]]) == SessionsSeen(hooked: 3))
        #expect(SessionsSeen(status: ["error": "no"]) == nil)
    }
}

@Suite struct OnboardingPlanTests {
    @Test func itOpensOnlyForSomeoneNewUntilItIsDone() {
        #expect(OnboardingPlan.opens(done: false, begun: false, usedBefore: false))
        #expect(!OnboardingPlan.opens(done: true, begun: true, usedBefore: false))
        // Someone from an older build, whose settings live under another name.
        #expect(!OnboardingPlan.opens(done: false, begun: false, usedBefore: true))
        // Begun and left before capture worked: a day of use later it still opens.
        #expect(OnboardingPlan.opens(done: false, begun: true, usedBefore: true))
    }

    @Test func theFirstRunIsOverOnceNothingIsLeftToSetUp() {
        #expect(OnboardingPlan.setUp(facts()) && OnboardingPlan.setUp(facts(seen: SessionsSeen(hooked: 0, silent: 1))))
        #expect(OnboardingPlan.setUp(facts(seen: SessionsSeen(hooked: 1))))
        #expect(!OnboardingPlan.setUp(facts(plugins: [usual: .missing])))
        #expect(!OnboardingPlan.setUp(facts(scope: .missing)) && !OnboardingPlan.setUp(facts(collector: .checking)))
    }

    @Test func aHomeWithAnEndedDayWasInUse() throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fs-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: base) }
        let paths = Paths(base: base)
        #expect(!OnboardingPlan.usedBefore(paths))
        try FileManager.default.createDirectory(at: paths.exports, withIntermediateDirectories: true)
        #expect(!OnboardingPlan.usedBefore(paths))
        try Data("{}".utf8).write(to: paths.exports.appendingPathComponent("2026-11-19.json"))
        #expect(OnboardingPlan.usedBefore(paths))
    }

    @Test func thePagesFollowEachOther() {
        #expect(OnboardingStep.opening.back == nil && OnboardingStep.interval.next == nil)
        #expect(OnboardingStep.capture.back == .loop && OnboardingStep.capture.next == .finish)
    }
}

@Suite struct UsualFinishTests {
    private let open = Flow.Finish(at: 18 * 3600, mode: "soft", proposed: nil, overrunS: 0, needsSetting: false, usual: true)
    private func today(_ u: UsualFinish, _ f: Flow.Finish?, atHour h: Double) -> String? {
        u.today(f, now: h * 3600, tzOffset: 0, release: "06:00").map { "\($0.mode) \($0.time ?? "-")" }
    }

    @Test func theChoiceGoesToSettingsAndAGoneFinishKeepsNoTime() {
        #expect(UsualFinish(kind: "soft", time: "17:30").settings.map(\.value) == ["soft", "17:30"])
        #expect(UsualFinish(kind: "none", time: "17:30").settings.map(\.key) == ["end_of_day.default_kind"])
    }

    @Test func itHoldsTodayTooAndAHardStopOnlyAsksToday() {
        #expect(today(.init(kind: "soft", time: "17:30"), open, atHour: 10) == "soft 17:30")
        #expect(today(.init(kind: "hard", time: "17:30"), open, atHour: 10) == "soft 17:30")
        #expect(today(.init(kind: "none", time: "17:30"), open, atHour: 10) == "none -")
    }

    @Test func aTimeThatHasPassedStartsTomorrow() {
        #expect(today(.init(kind: "soft", time: "17:30"), open, atHour: 19) == nil)
        // At one in the morning the Day is still yesterday's: its 17:30 has passed, its 02:00 has not.
        #expect(today(.init(kind: "soft", time: "17:30"), open, atHour: 1) == nil)
        #expect(today(.init(kind: "soft", time: "02:00"), open, atHour: 1) == "soft 02:00")
        #expect(today(.init(kind: "soft", time: "02:00"), open, atHour: 20) == "soft 02:00")
    }

    @Test func aFinishSetByHandOrWaitingToBeConfirmedIsLeftAlone() {
        let picked = UsualFinish(kind: "soft", time: "17:30")
        var byHand = open; byHand.usual = false
        var hard = open; hard.proposedMode = "hard"
        #expect(today(picked, byHand, atHour: 10) == nil)
        #expect(today(picked, hard, atHour: 10) == nil)
        #expect(today(picked, nil, atHour: 10) == nil)
    }
}
