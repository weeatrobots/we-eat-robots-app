import AppKit
import WERCore
import WERStrip

/// `WER_HOME=<empty folder> WeEatRobots --onboarding-check`: the first run against a
/// real collector and the plugin's own hook, which no still can show. It starts in a
/// home with nothing set up, does what a new person would, and reads each page's state
/// on the way. Claude Code's folder is an invented one inside that home. The window
/// shows for some ten seconds, and the collector it started is stopped at the end.
@MainActor
enum OnboardingCheck {
    static func run(paths: Paths) -> Bool {
        let env = ProcessInfo.processInfo.environment
        guard !(env["WER_HOME"] ?? "").isEmpty, Scope.read(paths.scope) == .missing else {
            print("FAIL WER_HOME must name a folder with no scope.json in it")
            return false
        }
        setenv("WER_SHOW_FIRST", "1", 1)
        var ok = true
        func check(_ name: String, _ pass: Bool, _ detail: String = "") {
            print("\(pass ? "ok  " : "FAIL") \(name)\(detail.isEmpty ? "" : " (\(detail))")")
            if !pass { ok = false }
        }
        let strip = StripModel(socketPath: paths.socket.path)
        let launcher = CollectorLauncher(paths: paths)
        var opened = 0
        let onboarding = OnboardingController(paths: paths, launcher: launcher, strip: strip, openIsland: { opened += 1 })
        let m = onboarding.model
        /// The app's own tick, until the condition holds or ten seconds are gone.
        func until(_ holds: () -> Bool) -> Bool {
            for _ in 0..<50 {
                if holds() { return true }
                strip.poll()
                onboarding.tick()
                RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            }
            return holds()
        }
        func need() -> String { "\(m.checklist.need.map { "\($0)" } ?? "none")" }
        func reply(_ request: [String: Any]) -> [String: Any] {
            (try? StripModel.request(paths.socket.path, request)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        }
        defer {
            if let e = launcher.stopCapture() { print("FAIL the collector was not stopped: \(e)") }
            onboarding.model.close()
        }

        launcher.ensure()
        onboarding.showIfNew()
        let claude = paths.base.appendingPathComponent(".claude")
        check("someone new gets the opening", onboarding.isUp && m.step == .opening)
        _ = until { if case .failed = launcher.state { true } else { false } }
        check("with nothing set up, it asks for the folder first", m.checklist.need == .allow([claude.path]), need())
        m.go(.finish)
        check("the finish waits for capture", !m.checklist.running)

        m.go(.capture)
        m.allow()
        check("Allow starts the collector, and the plugin is next", until { m.checklist.need == .installPlugin([claude.path]) }, need())
        check("the first run is not over yet", !OnboardingPlan.setUp(m.checklist))

        do {
            try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
            try Data(#"{"enabledPlugins": {"\#(ClaudeSetup.pluginID)": true}}"#.utf8).write(to: claude.appendingPathComponent("settings.json"))
        } catch { check("the invented profile is written", false, "\(error)") }
        check("the plugin is seen as soon as it is on", until { m.checklist.need == .openSession }, need())

        check("the hook ran", hook(paths, claude))
        check("a session's first event settles capture", until { m.checklist.works }, need())

        let later = Date().addingTimeInterval(2 * 3600)
        let c = Calendar.current.dateComponents([.hour, .minute], from: later)
        let time = String(format: "%02d:%02d", c.hour ?? 0, (c.minute ?? 0) / 15 * 15)
        m.go(.finish)
        m.pick(kind: "soft")
        m.pick(time: time)
        _ = until { m.flow != nil }
        let today = m.finishToday(now: Date().timeIntervalSince1970)
        m.setFinish()
        check("Set finish leads to the first interval", until { m.step == .interval }, m.problem ?? "")
        check("the usual finish is saved", ShellSettings.value(ShellSettings.finishKey, in: reply(["cmd": "settings", "action": "get"])) as? String == time, time)
        if today != nil { check("today has it too", until { m.flow?.finish.settled == true && m.flow?.finish.mode == "soft" }) }

        m.start()
        check("Start starts an interval", until { OnboardingPlan.started(m.flow) }, m.problem ?? "")
        check("and leads to the island", until { opened == 1 && !onboarding.isUp })
        check("the first run is over", !onboarding.active)
        return ok
    }

    /// The plugin's hook, as Claude Code runs it, for a session that starts and gets a prompt.
    private static func hook(_ paths: Paths, _ claude: URL) -> Bool {
        let script = Bundle.main.executableURL?.resolvingSymlinksInPath().pathComponents ?? []
        guard let build = script.firstIndex(of: ".build") else { return false }
        let repo = script[..<build].joined(separator: "/").replacingOccurrences(of: "//", with: "/")
        let work = paths.base.appendingPathComponent("tide-app")
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        for event in ["SessionStart", "UserPromptSubmit"] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            p.arguments = [repo + "/plugin/we-eat-robots/hooks/capture.py"]
            p.environment = ["PATH": "/usr/bin:/bin", "HOME": paths.base.path, "WER_HOME": paths.base.path,
                             "CLAUDE_CONFIG_DIR": claude.path, "CLAUDE_CODE_ENTRYPOINT": "cli"]
            let input = Pipe()
            p.standardInput = input
            guard let payload = try? JSONSerialization.data(withJSONObject: ["hook_event_name": event, "session_id": "onboarding-check",
                                                                             "cwd": work.path, "source": "startup"]),
                  (try? p.run()) != nil else { return false }
            input.fileHandleForWriting.write(payload)
            try? input.fileHandleForWriting.close()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else { return false }
        }
        return true
    }
}
