import Foundation
import Testing
@testable import WERCore

// The usage log (backlog 089, docs/plans/2026-11-20-analytics-proposal.md): allowlists,
// the registry against the app's code, the missed-click rule, retention, the day cap and
// the report.

private let utc: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
}()
private func at(_ s: String) -> Date { Clock.parse(s)! }
private let ctx = UsageContext(run: "r1", version: "0.6", build: "abc123", moment: "home")

private func tempDir() throws -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("usage-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}

private func lines(_ url: URL) throws -> [[String: Any]] {
    try Data(contentsOf: url).split(separator: UInt8(ascii: "\n")).map {
        try JSONSerialization.jsonObject(with: Data($0)) as! [String: Any]
    }
}

/// The app's sources, for the registry checks.
private let appSources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("Sources/WeEatRobots")

private func sourceText() throws -> String {
    let names = try FileManager.default.contentsOfDirectory(atPath: appSources.path).filter { $0.hasSuffix(".swift") }
    return try names.map { try String(contentsOf: appSources.appendingPathComponent($0), encoding: .utf8) }.joined(separator: "\n")
}

private func captures(_ pattern: String, in text: String) throws -> [[String]] {
    let re = try NSRegularExpression(pattern: pattern)
    return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { m in
        (1..<m.numberOfRanges).map { i in Range(m.range(at: i), in: text).map { String(text[$0]) } ?? "" }
    }
}

@Suite struct UsageEventTests {
    @Test func noEventHoldsAKeyOutsideItsAllowlist() {
        for event in UsageEvent.allCases {
            let props: [String: UsageValue] = ["surface": "island.between", "text": "secret", "name": "My task", "title": 1]
            let o = UsageLog.record(event, props, context: ctx, at: at("2026-11-21T10:00:00.000Z"))
            for key in o.keys {
                #expect(UsageEvent.commonKeys.contains(key) || event.keys.contains(key), "\(event.rawValue) kept \(key)")
            }
            #expect(o["text"] == nil && o["name"] == nil && o["title"] == nil)
            #expect(event.keys.isDisjoint(with: UsageEvent.commonKeys))
        }
    }

    @Test func textThatIsNotAnIdIsRedacted() {
        let o = UsageLog.record(.controlUsed, ["surface": "island.between", "control": .id("Write the launch post"),
                                               "command": .id("interval.start")], context: ctx, at: Date())
        #expect(o["control"] as? String == "redacted")
        #expect(o["command"] as? String == "interval.start")
        #expect(o["surface"] as? String == "island.between")
        #expect(UsageValue.isIdShaped("26.2") && UsageValue.isIdShaped("after_crash") && UsageValue.isIdShaped("8d33ec6abc12"))
        #expect(!UsageValue.isIdShaped("") && !UsageValue.isIdShaped("Start") && !UsageValue.isIdShaped("a b")
                && !UsageValue.isIdShaped("/Users/example") && !UsageValue.isIdShaped(".hidden"))
    }

    @Test func aLineHasTheCommonFields() throws {
        let dir = try tempDir()
        let log = UsageLog(sinks: [LocalFileSink(dir: dir, calendar: utc)], calendar: utc)
        log.append(.surfaceShown, ["surface": "island.prepare", "via": "shortcut"], context: ctx, at: at("2026-11-21T10:00:00.250Z"))
        let o = try lines(dir.appendingPathComponent("2026-11-21.jsonl"))
        #expect(o.count == 1)
        #expect(o[0]["event"] as? String == "surface.shown")
        #expect(o[0]["run"] as? String == "r1" && o[0]["v"] as? String == "0.6" && o[0]["build"] as? String == "abc123")
        #expect(o[0]["moment"] as? String == "home")
        #expect((o[0]["t"] as? String)?.hasPrefix("2026-11-21T10:00:00.250") == true)
    }
}

@Suite struct UsageRegistryTests {
    @Test func idsAreIdShapedAndSurfacesUnique() {
        #expect(Set(UsageRegistry.surfaces).count == UsageRegistry.surfaces.count)
        for id in UsageRegistry.surfaces + Array(UsageRegistry.controls) + Array(UsageRegistry.commands) {
            #expect(UsageValue.isIdShaped(id), "\(id)")
        }
    }

    @Test func everyFixedLabelInTheAppIsListed() throws {
        let text = try sourceText()
        var labels = Set<String>()
        for kind in ["Button", "Toggle", "DatePicker"] {
            for c in try captures(#"\b"# + kind + #"\("([^"\\]+)""#, in: text) { labels.insert(c[0]) }
        }
        for c in try captures(#"\.help\("([^"\\]+)"\)"#, in: text) { labels.insert(c[0]) }
        for c in try captures(#"accessibilityLabel\("([^"\\]+)"\)"#, in: text) { labels.insert(c[0]) }
        #expect(labels.count > 40)
        let missing = labels.filter { UsageRegistry.labels[$0] == nil }.sorted()
        #expect(missing.isEmpty, "labels without a control id: \(missing)")
    }

    @Test func everyCommandTheAppSendsIsListed() throws {
        let text = try sourceText()
        let pairs = try captures(#""cmd": "([a-z_]+)"(?:, "action": "([a-z_]+)")?"#, in: text)
        #expect(pairs.count > 40)
        for p in pairs {
            let request: [String: Any] = p[1].isEmpty ? ["cmd": p[0]] : ["cmd": p[0], "action": p[1]]
            let id = UsageRegistry.command(request)
            #expect(id != "command.other", "\(request) is not in the registry")
        }
    }

    @Test func commandIds() {
        #expect(UsageRegistry.command(["cmd": "interval", "action": "start", "task": "Launch post"]) == "interval.start")
        #expect(UsageRegistry.command(["cmd": "review"]) == "review")
        #expect(UsageRegistry.command(["cmd": "strip"]) == nil)
        #expect(UsageRegistry.command(["cmd": "settings", "action": "get"]) == nil)
        #expect(UsageRegistry.command(["cmd": "settings", "action": "set", "key": "x"]) == "settings.set")
        #expect(UsageRegistry.command(["cmd": "new_thing", "action": "go"]) == "command.other")
        #expect(UsageRegistry.command(["action": "go"]) == nil)
    }

    @Test func controlsByIdentifierThenLabel() {
        #expect(UsageRegistry.control(identifier: "xmark", label: "Not now") == "close")
        #expect(UsageRegistry.control(identifier: nil, label: "Not now") == "answer.not_now")
        #expect(UsageRegistry.control(identifier: "usage:prepare.mode", label: nil) == "prepare.mode")
        #expect(UsageRegistry.control(identifier: "usage:Bad Id", label: nil) == nil)
        #expect(UsageRegistry.control(identifier: "", label: "Write the launch post") == nil)
    }

    @Test func islandSurfacesByMomentAndPage() {
        #expect(UsageRegistry.islandSurface(moment: "home", page: "moment") == "island.between")
        #expect(UsageRegistry.islandSurface(moment: "home", page: "preparation") == "island.prepare")
        #expect(UsageRegistry.islandSurface(moment: "running", page: "moment") == "island.during")
        #expect(UsageRegistry.islandSurface(moment: "running", page: "hardStop") == "island.ask")
        #expect(UsageRegistry.islandSurface(moment: "presence", page: "moment") == "island.ask")
        #expect(UsageRegistry.islandSurface(moment: "committedBreak", page: "moment") == "island.rest")
        #expect(UsageRegistry.islandSurface(moment: "lock", page: "moment") == "island.lock")
        #expect(UsageRegistry.islandSurface(moment: "waiting", page: "moment") == "island.waiting")
        for m in ["waiting", "home", "running", "grace", "presence", "nudge", "finish", "recoveryBreak", "committedBreak", "lock"] {
            #expect(UsageRegistry.surfaces.contains(UsageRegistry.islandSurface(moment: m, page: "moment")))
        }
    }
}

@Suite struct UsageClickRuleTests {
    private func click(actionable: Bool = false, control: String? = nil) -> UsageClickRule.Click {
        UsageClickRule.Click(surface: "island.between", x: 3, y: 7, role: "statictext", actionable: actionable,
                             control: control, near: "start", repeats: 2)
    }

    @Test func aControlUnderTheClickIsAUse() {
        let (e, p) = UsageClickRule.resolve(click(actionable: true, control: "break.take"), command: "rest.take", changed: false)
        #expect(e == .controlUsed)
        #expect(p["control"] == "break.take" && p["command"] == "rest.take" && p["input"] == "click")
    }

    @Test func aCommandOrAChangeAnswersAClickOnNoKnownControl() {
        let (e1, p1) = UsageClickRule.resolve(click(), command: "line.select", changed: false)
        #expect(e1 == .controlUsed && p1["control"] == "unlisted" && p1["command"] == "line.select")
        let (e2, p2) = UsageClickRule.resolve(click(), command: nil, changed: true)
        #expect(e2 == .controlUsed && p2["control"] == "unlisted" && p2["command"] == nil)
    }

    @Test func aClickNothingAnsweredIsMissed() {
        let (e, p) = UsageClickRule.resolve(click(), command: nil, changed: false)
        #expect(e == .clickMissed)
        #expect(p["x"] == 3 && p["y"] == 7 && p["near"] == "start" && p["repeats"] == 2 && p["control"] == nil)
    }

    @Test func tenthsAndRepeats() {
        #expect(UsageClickRule.tenth(0, of: 400) == 0)
        #expect(UsageClickRule.tenth(399, of: 400) == 9)
        #expect(UsageClickRule.tenth(400, of: 400) == 9)
        #expect(UsageClickRule.tenth(-5, of: 400) == 0)
        #expect(UsageClickRule.tenth(10, of: 0) == 0)
        let earlier: [(x: Double, y: Double, t: TimeInterval)] = [(100, 100, 9.2), (104, 103, 9.6), (300, 100, 9.8), (100, 100, 8.5)]
        #expect(UsageClickRule.repeats(at: (101, 101), time: 10, earlier: earlier) == 2)
    }
}

@Suite struct UsageFileTests {
    @Test func dayFilesOlderThan90DaysGo() throws {
        let dir = try tempDir()
        let now = at("2026-11-21T12:00:00.000Z")
        for back in [0, 89, 90, 91, 200] {
            let d = utc.date(byAdding: .day, value: -back, to: now)!
            try Data("{}\n".utf8).write(to: dir.appendingPathComponent(UsageLog.dayName(d, calendar: utc) + ".jsonl"))
        }
        try Data().write(to: dir.appendingPathComponent("notes.jsonl"))
        let deleted = UsageLog.prune(dir, keepingDays: 90, now: now, calendar: utc)
        #expect(deleted == ["2026-05-05.jsonl", "2026-08-22.jsonl"])
        let left = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        #expect(left == ["2026-08-23.jsonl", "2026-08-24.jsonl", "2026-11-21.jsonl", "notes.jsonl"])
    }

    @Test func aFullDayRecordsOneProblemAndStops() throws {
        let dir = try tempDir()
        let log = UsageLog(sinks: [LocalFileSink(dir: dir, maxBytes: 1200, calendar: utc)], calendar: utc)
        let t = at("2026-11-21T10:00:00.000Z")
        var written = 0
        for _ in 0..<30 where log.append(.islandHover, ["unfolded": true, "stayed_ms": 300], context: ctx, at: t) { written += 1 }
        let o = try lines(dir.appendingPathComponent("2026-11-21.jsonl"))
        #expect(written > 0 && written < 30)
        #expect(o.filter { $0["event"] as? String == "app.problem" }.count == 1)
        #expect(o.last?["code"] as? String == "log_full")
        // The next day has room again.
        #expect(log.append(.islandHover, ["unfolded": false], context: ctx, at: at("2026-11-22T10:00:00.000Z")))
    }

    @Test func theLastRecordTellsWhetherTheRunStopped() throws {
        let dir = try tempDir()
        #expect(UsageLog.lastRecord(in: dir) == nil)
        let log = UsageLog(sinks: [LocalFileSink(dir: dir, calendar: utc)], calendar: utc)
        log.append(.appStopped, ["how": "quit"], context: ctx, at: at("2026-11-20T10:00:00.000Z"))
        log.append(.appStarted, ["how": "user"], context: ctx, at: at("2026-11-21T09:00:00.000Z"))
        #expect(UsageLog.lastRecord(in: dir)?["event"] as? String == "app.started")
    }
}

@Suite struct UsageReportTests {
    @Test func theReportReadsTheSignals() throws {
        let dir = try tempDir()
        let log = UsageLog(sinks: [LocalFileSink(dir: dir, calendar: utc)], calendar: utc)
        func add(_ e: UsageEvent, _ p: [String: UsageValue], _ t: String, moment: String = "home", run: String = "r1") {
            log.append(e, p, context: UsageContext(run: run, version: "0.6", build: "abc", moment: moment), at: at(t))
        }
        add(.appStarted, ["how": "user"], "2026-11-20T09:00:00.000Z")
        add(.surfaceShown, ["surface": "island.between", "via": "hover"], "2026-11-20T09:01:00.000Z")
        add(.surfaceHidden, ["surface": "island.between", "via": "click_away", "opened": "hover", "shown_s": 0.6,
                             "pointer_s": 0.6, "key_s": 0], "2026-11-20T09:01:00.600Z")
        add(.surfaceShown, ["surface": "island.between", "via": "click"], "2026-11-20T09:02:00.000Z")
        add(.surfaceHidden, ["surface": "island.between", "via": "control", "opened": "click", "shown_s": 120,
                             "pointer_s": 60, "key_s": 30], "2026-11-20T09:04:00.000Z")
        add(.controlUsed, ["surface": "island.between", "control": "start", "input": "click", "command": "interval.start"],
            "2026-11-20T09:04:00.000Z")
        add(.controlUsed, ["surface": "island.prepare", "control": "unlisted", "input": "click"], "2026-11-20T09:05:00.000Z")
        add(.clickMissed, ["surface": "island.during", "x": 8, "y": 1, "repeats": 0], "2026-11-20T09:10:00.000Z")
        add(.clickMissed, ["surface": "island.during", "x": 8, "y": 1, "repeats": 2, "near": "interval.end"], "2026-11-20T09:10:00.500Z")
        add(.shortcutUsed, ["shortcut": "break", "did": "nothing"], "2026-11-20T09:11:00.000Z", moment: "lock")
        add(.shortcutUsed, ["shortcut": "next_interval", "did": "interval.start"], "2026-11-20T09:12:00.000Z")
        add(.askClosed, ["ask": "presence", "how": "answered", "answer": "presence.here", "waited_s": 4], "2026-11-21T10:00:00.000Z",
            run: "r2")
        add(.askClosed, ["ask": "presence", "how": "answered", "answer": "presence.here", "waited_s": 12], "2026-11-21T11:00:00.000Z",
            run: "r2")
        add(.askClosed, ["ask": "presence", "how": "expired", "waited_s": 60], "2026-11-21T12:00:00.000Z", run: "r2")
        add(.islandHover, ["unfolded": true, "stayed_ms": 310], "2026-11-21T12:01:00.000Z", run: "r2")
        add(.islandHover, ["unfolded": false, "stayed_ms": 120], "2026-11-21T12:02:00.000Z", run: "r2")
        add(.appStarted, ["how": "after_crash"], "2026-11-21T13:00:00.000Z", run: "r3")
        add(.appProblem, ["code": "collector_unreachable"], "2026-11-21T13:00:01.000Z", run: "r3")

        let records = UsageReport.load(dir, days: 2, now: at("2026-11-21T20:00:00.000Z"), calendar: utc)
        #expect(records.count == 18)
        let r = UsageReport.make(records, from: "2026-11-20", to: "2026-11-21")
        #expect(r.runs == 3 && r.crashes == 1)
        let between = r.surfaces.first { $0.id == "island.between" }
        #expect(between?.shown == 2 && between?.quickCloses == 1 && between?.pointerS == 60.6)
        #expect(r.surfacesNeverShown.contains("window.settings") && !r.surfacesNeverShown.contains("island.between"))
        #expect(r.controls["start"] == 1 && r.unlistedBySurface["island.prepare"] == 1)
        #expect(r.controlsNeverUsed.contains("break.take") && !r.controlsNeverUsed.contains("start"))
        #expect(r.commands["interval.start"] == 2)
        #expect(r.missed.count == 1 && r.missed[0].clicks == 2 && r.missed[0].maxRepeats == 3 && r.missed[0].near == "interval.end")
        #expect(r.shortcuts.first { $0.shortcut == "break" }?.nothingByMoment == ["lock": 1])
        let presence = r.asks.first { $0.ask == "presence" }
        #expect(presence?.answered == 2 && presence?.expired == 1 && presence?.medianWaitS == 12)
        #expect(r.hoverUnfolded == 1 && r.hoverLeft == 1)
        #expect(r.problems == ["collector_unreachable": 1])
        #expect(r.text().contains("island.during 8,1  2  3  interval.end"))
        #expect(r.html().contains("<title>WER Usage</title>"))
        let back = try JSONDecoder().decode(UsageReport.self, from: r.json())
        #expect(back.missed == r.missed)
    }

    @Test func anEmptyLogSaysSo() {
        let r = UsageReport.make([], from: "2026-11-21", to: "2026-11-21")
        #expect(r.text().contains("No events in these days."))
        #expect(r.surfacesNeverShown == UsageRegistry.surfaces)
    }
}
