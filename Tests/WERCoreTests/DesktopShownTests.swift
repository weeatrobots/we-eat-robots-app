import Foundation
import Testing
@testable import WERCore

// Backlog 046: the chat the Claude desktop app shows is the session in front of it
// (docs/plans/2026-11-17-desktop-chat-in-front-spike.md).

private let base = 1_791_097_200.0
private func s(_ seconds: Double) -> Double { base + seconds }
private let claude = DesktopShown.bundleId
private let browser = "company.thebrowser.dia"

/// A Day under `interval_first`, as in AttributionTests: times are seconds from the
/// interval under test, and the Day opens ten minutes before it.
private struct Day {
    var actions: [LineAction] = []
    var focus: [FocusObservation] = []
    var prompts: [LedgerInput.TypedPrompt] = []
    var intervals: [LedgerInput.TaskInterval] = []
    var end = 0.0
    var policy = DayPolicy.intervalFirstRule

    mutating func session(_ id: String, line: String, firstPrompt t: Double) {
        actions.append(.init(at: s(t), kind: .open, line: line))
        actions.append(.init(at: s(t), kind: .attach, line: line, session: id))
        prompts.append(.init(at: s(t), session: id))
    }
    mutating func prompt(_ id: String, at t: Double) { prompts.append(.init(at: s(t), session: id)) }
    /// The desktop app shows a chat; nil is a chat that is no in-scope session.
    mutating func shown(_ session: String?, at t: Double) {
        focus.append(.init(at: s(t), bundleId: claude, session: session, resolution: FocusResolution.desktopShown))
    }
    /// The same moment under the latest-prompt rule, as a Day before 046 recorded it.
    mutating func guessed(_ session: String, at t: Double) {
        focus.append(.init(at: s(t), bundleId: claude, session: session, resolution: FocusResolution.latestPrompt))
    }
    mutating func other(at t: Double) {
        focus.append(.init(at: s(t), bundleId: browser, session: nil, resolution: FocusResolution.nonSessionApp))
    }
    mutating func interval(_ line: String?, from a: Double, to b: Double) {
        intervals.append(.init(span: Span(s(a), s(b)), line: line))
        end = max(end, b)
    }

    func ledger() -> DayLedger {
        var presence = PresenceObservations()
        presence.input = [Span(s(-600), s(end))]
        return Ledger.compute(.init(window: Span(s(-600), s(end)), policy: policy, actions: actions, focus: focus,
                                    presence: presence, intervals: intervals, prompts: prompts))
    }
}

private extension DayLedger {
    func seconds(_ line: String, from a: Double, to b: Double) -> Double {
        let within = SpanSet(intervals.filter { $0.line == line }.map { Span($0.start, $0.end) }).clipped(to: Span(s(a), s(b)))
        return (within.total * 10).rounded() / 10
    }
}

struct ShownChatInsideAnInterval {
    /// The case: a prompt to another task's chat, then a click back into the chat of the
    /// Sprint's task with no prompt. The click returns the time to the task.
    @Test func aClickBackIntoTheTasksChatReturnsTheTimeToIt() {
        var d = Day()
        d.session("w", line: "App", firstPrompt: -500)
        d.session("t", line: "Tutorial", firstPrompt: -400)
        d.shown("w", at: -10)
        d.actions.append(.init(at: s(0), kind: .select, line: "App"))
        d.interval("App", from: 0, to: 600)
        d.shown("t", at: 100)
        d.prompt("t", at: 130)
        d.shown("w", at: 160)                           // clicked back, nothing typed
        let l = d.ledger()
        #expect(l.seconds("Tutorial", from: 0, to: 600) == 60)
        #expect(l.seconds("App", from: 0, to: 600) == 540)
    }

    /// The same moments under the latest-prompt rule: the tutorial keeps the time until the
    /// next prompt, as Days recorded before 046 compute.
    @Test func theLatestPromptRuleKeepsItsNumbers() {
        var d = Day()
        d.session("w", line: "App", firstPrompt: -500)
        d.session("t", line: "Tutorial", firstPrompt: -400)
        d.guessed("w", at: -10)
        d.actions.append(.init(at: s(0), kind: .select, line: "App"))
        d.interval("App", from: 0, to: 600)
        d.prompt("t", at: 130)
        d.guessed("t", at: 130)
        let l = d.ledger()
        #expect(l.seconds("Tutorial", from: 0, to: 600) == 470)
        #expect(l.seconds("App", from: 0, to: 600) == 130)
    }

    /// A prompt to a chat of another task counts from when that chat came to the front,
    /// so the minutes spent typing it count toward its task.
    @Test func aPromptCountsFromTheClickThatShowedTheChat() {
        var d = Day()
        d.session("w", line: "App", firstPrompt: -500)
        d.session("t", line: "Tutorial", firstPrompt: -400)
        d.actions.append(.init(at: s(0), kind: .select, line: "App"))
        d.interval("App", from: 0, to: 600)
        d.shown("w", at: 0)
        d.shown("t", at: 200)
        d.prompt("t", at: 380)                          // three minutes of typing
        d.shown("w", at: 400)
        let l = d.ledger()
        #expect(l.seconds("Tutorial", from: 0, to: 600) == 200)
        #expect(l.seconds("App", from: 0, to: 600) == 400)
        #expect(l.intervals.filter { $0.line == "Tutorial" }.allSatisfy { $0.resolution == FocusResolution.desktopShown })
    }

    /// A look at a chat of another task shorter than ten seconds moves no time; a visit
    /// that lasts ten seconds counts from its start, prompt or not (backlog 100).
    @Test func aShortLookMovesNoTimeAndAReadDoes() {
        var d = Day()
        d.session("w", line: "App", firstPrompt: -500)
        d.session("t", line: "Tutorial", firstPrompt: -400)
        d.actions.append(.init(at: s(0), kind: .select, line: "App"))
        d.interval("App", from: 0, to: 600)
        d.shown("t", at: 50)                            // a look of five seconds
        d.shown("w", at: 55)
        d.shown("t", at: 100)
        d.prompt("t", at: 110)
        d.shown("w", at: 150)
        d.shown("t", at: 300)                           // back again, reading, no prompt
        d.shown("w", at: 400)
        d.shown("t", at: 500)                           // passing through
        d.shown("w", at: 509)
        let l = d.ledger()
        #expect(l.seconds("Tutorial", from: 0, to: 600) == 150)
        #expect(l.seconds("App", from: 0, to: 600) == 450)
    }

    /// Another app in front keeps the visit: its time stays on the interval's task, and
    /// coming back to the same chat continues the stretch the prompt started.
    @Test func anotherAppInBetweenKeepsTheVisit() {
        var d = Day()
        d.session("w", line: "App", firstPrompt: -500)
        d.session("t", line: "Tutorial", firstPrompt: -400)
        d.actions.append(.init(at: s(0), kind: .select, line: "App"))
        d.interval("App", from: 0, to: 600)
        d.shown("t", at: 100)
        d.other(at: 150)
        d.shown("t", at: 250)
        d.prompt("t", at: 300)
        d.shown("w", at: 350)
        let l = d.ledger()
        #expect(l.seconds("Tutorial", from: 0, to: 600) == 150)  // 100 to 150, then 250 to 350
        #expect(l.seconds("App", from: 0, to: 600) == 450)
    }

    /// A chat shown before the interval counts from the interval's start at the
    /// earliest, and a prompt typed before the interval does not make a short look count.
    @Test func theVisitCountsFromTheIntervalsStartAtTheEarliest() {
        var d = Day()
        d.session("w", line: "App", firstPrompt: -500)
        d.session("t", line: "Tutorial", firstPrompt: -400)
        d.shown("t", at: -100)
        d.actions.append(.init(at: s(0), kind: .select, line: "App"))
        d.interval("App", from: 0, to: 600)
        d.shown("w", at: 100)
        d.shown("t", at: 200)
        d.prompt("t", at: 250)
        d.end = 600
        #expect(d.ledger().seconds("Tutorial", from: 0, to: 600) == 500)   // 0 to 100, then 200 to 600
        var short = Day()
        short.session("w", line: "App", firstPrompt: -500)
        short.session("t", line: "Tutorial", firstPrompt: -400)
        short.shown("t", at: -100)
        short.actions.append(.init(at: s(0), kind: .select, line: "App"))
        short.interval("App", from: 0, to: 600)
        short.shown("w", at: 5)
        short.end = 600
        var typedBefore = short
        typedBefore.prompt("t", at: -50)                // typed in the same visit, before the interval
        #expect(typedBefore.ledger().seconds("Tutorial", from: 0, to: 600) == 0)
        short.prompt("t", at: 3)
        #expect(short.ledger().seconds("Tutorial", from: 0, to: 600) == 5)
    }

    /// A chat that is no in-scope session leaves the time on the interval's task.
    @Test func aChatOutsideTheScopeTakesNothing() {
        var d = Day()
        d.session("w", line: "App", firstPrompt: -500)
        d.actions.append(.init(at: s(0), kind: .select, line: "App"))
        d.interval("App", from: 0, to: 600)
        d.shown(nil, at: 100)
        d.end = 800
        let l = d.ledger()
        #expect(l.seconds("App", from: 0, to: 600) == 600)
        #expect(l.seconds("App", from: 600, to: 800) == 0)
    }
}

struct ShownChatOutsideAnInterval {
    /// Outside an interval the chat shown takes the time from the click, prompt or not.
    @Test func theShownChatsTaskTakesTheTimeFromTheClick() {
        var d = Day()
        d.session("a", line: "A", firstPrompt: -600)
        d.session("b", line: "B", firstPrompt: -500)
        d.shown("a", at: -400)
        d.shown("b", at: -300)
        d.shown("a", at: -100)
        d.end = 0
        let l = d.ledger()
        #expect(l.seconds("A", from: -600, to: 0) == 200)
        #expect(l.seconds("B", from: -600, to: 0) == 200)
    }
}

struct ShownChatVisits {
    @Test func aVisitRunsUntilTheSameAppNamesAnotherChat() {
        let f: [FocusObservation] = [
            .init(at: 0, bundleId: claude, session: "a", resolution: FocusResolution.desktopShown),
            .init(at: 10, bundleId: browser, session: nil, resolution: FocusResolution.nonSessionApp),
            .init(at: 20, bundleId: claude, session: "a", resolution: FocusResolution.desktopShown),
            .init(at: 30, bundleId: claude, session: "b", resolution: FocusResolution.desktopShown),
            .init(at: 40, bundleId: claude, session: "b", resolution: FocusResolution.latestPrompt),
        ]
        let v = Ledger.shownVisits(f)
        #expect(v[0] == Span(0, 30))
        #expect(v[2] == Span(0, 30))
        #expect(v[3] == Span(30, 40))
        #expect(v[1] == nil && v[4] == nil)
    }
}

// MARK: The collector

private func at(_ t: String) -> Date { Clock.parse("2026-10-03T\(t)Z")! }

/// One chat file as the desktop app writes it: ids and times first, content after.
private func chatFile(_ dir: URL, local: String, cli: String, shownAt ms: Int?, padding: Int = 0) throws -> URL {
    let focused = ms.map(String.init) ?? "null"
    let filler = String(repeating: "x", count: padding)
    let json = #"{"sessionId":"local_\#(local)","cliSessionId":"\#(cli)","cwd":"/tmp/r","gitAnchors":[],"lastFocusedAt":\#(focused),"pendingSystemReminder":"\#(filler)","queuedSideSessionNotes":[{"cliSessionId":"nested","lastFocusedAt":9}]}"#
    let url = dir.appendingPathComponent("local_\(local).json")
    try Data(json.utf8).write(to: url)
    return url
}

struct DesktopChatFiles {
    func folder() throws -> (root: URL, chats: URL) {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ccs-\(UUID().uuidString.prefix(8))")
        let chats = root.appendingPathComponent("account/org")
        try FileManager.default.createDirectory(at: chats, withIntermediateDirectories: true)
        return (root, chats)
    }

    @Test func theLatestShownChatWinsWhateverFileWasWrittenLast() throws {
        let (root, chats) = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try chatFile(chats, local: "1", cli: "A", shownAt: 2_000)
        _ = try chatFile(chats, local: "2", cli: "B", shownAt: 3_000)
        _ = try chatFile(chats, local: "3", cli: "C", shownAt: nil)        // never shown, written last
        let d = DesktopShown(root: root)
        #expect(d.shown() == .init(session: "B", shownAt: Date(timeIntervalSince1970: 3)))
        _ = try chatFile(chats, local: "1", cli: "A", shownAt: 4_000)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)],
                                              ofItemAtPath: chats.appendingPathComponent("local_1.json").path)
        #expect(d.shown()?.session == "A")
        try FileManager.default.removeItem(at: chats.appendingPathComponent("local_1.json"))
        #expect(d.shown()?.session == "B")
    }

    @Test func noFolderOrNoShownChatGivesNoAnswer() throws {
        let (root, chats) = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(DesktopShown(root: root.appendingPathComponent("missing")).shown() == nil)
        _ = try chatFile(chats, local: "1", cli: "A", shownAt: nil)
        #expect(DesktopShown(root: root).shown() == nil)
    }

    /// The top-level keys are read from the head; nested copies and a value cut at the
    /// edge of what was read are never taken.
    @Test func onlyTheHeadIsReadAndOnlyWholeValuesCount() throws {
        let (root, chats) = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try chatFile(chats, local: "1", cli: "A", shownAt: 1_794_883_256_592, padding: 100_000)
        #expect(DesktopShown.read(url.path) == .init(session: "A", shownAt: Date(timeIntervalSince1970: 1_794_883_256.592)))
        let cut = Data(#"{"cliSessionId":"A","lastFocusedAt":17948"#.utf8)
        #expect(DesktopShown.parse(cut) == .incomplete)
        #expect(DesktopShown.parse(Data(#"{"cliSessionId":"A","lastFocusedAt":null,"x":1}"#.utf8)) == .never)
        // keys past the head limit are not looked for
        let late = chats.appendingPathComponent("local_late.json")
        try Data((#"{"pad":""# + String(repeating: "x", count: 20_000) + #"","cliSessionId":"A","lastFocusedAt":5}"#).utf8).write(to: late)
        #expect(DesktopShown.read(late.path) == nil)
    }
}

struct DesktopShownFocus {
    func setup() throws -> (TestEnv, DayBook, DayRunner) {
        let env = try TestEnv()
        for (pid, sid, host) in [(10, "A", claude), (20, "B", claude), (30, "G", "com.mitchellh.ghostty")] {
            try env.store.run("""
                INSERT INTO session(id, config_dir, cwd, entrypoint, first_seen, provenance) VALUES (?,?,?,'claude-desktop','x','registry')
                """, [.text(sid), .text(env.personal.path), .text(env.repo.path)])
            try env.store.run("INSERT INTO registry(pid, session_id, bridge, seen_at, host_bundle) VALUES (?,?,0,'x',?)",
                              [.int(pid), .text(sid), .text(host)])
        }
        try env.store.run("INSERT INTO prompt(uuid, session_id, ts, kind, provenance) VALUES ('b1','B',?,'human','hook')",
                          [.text(Clock.iso(at("02:00:00.000")))])
        let b = try DayBook(store: env.store, paths: env.paths, now: at("01:00:00.000"))
        b.timeZone = { TimeZone(identifier: "Asia/Bangkok")! }
        return (env, b, DayRunner(collector: env.collector, book: b))
    }

    func focusRows(_ env: TestEnv) throws -> [String] {
        try env.store.rows("SELECT at, bundle_id, session_id, resolution FROM focus ORDER BY id").map {
            "\(String(($0["at"] as? String ?? "").dropFirst(11).prefix(8))) \($0["session_id"] as? String ?? "-") \($0["resolution"] as? String ?? "")"
        }
    }

    /// The chat shown is the session in front, dated at the click; a chat the store does
    /// not know is no session; without an answer the latest prompt decides; other apps
    /// never ask the files.
    @Test func theShownChatIsTheSessionInFrontDatedAtTheClick() throws {
        let (env, _, runner) = try setup()
        var shown: DesktopShown.Chat? = .init(session: "A", shownAt: at("02:00:10.000"))
        var asked = 0
        runner.desktopShown = { asked += 1; return shown }
        try runner.recordFocus(frontmost: claude, now: at("02:00:11.000"))
        shown = .init(session: "B", shownAt: at("02:00:20.000"))
        try runner.recordFocus(frontmost: claude, now: at("02:00:23.000"))      // the file was written 3 s late
        shown = .init(session: "Z", shownAt: at("02:00:30.000"))
        try runner.recordFocus(frontmost: claude, now: at("02:00:31.000"))
        shown = nil
        try runner.recordFocus(frontmost: claude, now: at("02:00:40.000"))
        try runner.recordFocus(frontmost: "com.mitchellh.ghostty", now: at("02:00:50.000"))
        #expect(asked == 4)
        #expect(try focusRows(env) == [
            "02:00:11 A desktop_shown",       // Claude came to the front: dated now
            "02:00:20 B desktop_shown",
            "02:00:30 - desktop_shown",
            "02:00:40 B latest_prompt",
            "02:00:50 - latest_prompt",       // Ghostty's session has no prompt yet
        ])
    }

    /// The same chat named by the other rule is a new observation, so the ledger knows
    /// which rule each stretch of time came from.
    @Test func aChangeOfRuleAloneIsRecorded() throws {
        let (env, _, runner) = try setup()
        var shown: DesktopShown.Chat? = nil
        runner.desktopShown = { shown }
        try runner.recordFocus(frontmost: claude, now: at("02:00:11.000"))
        shown = .init(session: "B", shownAt: at("02:00:12.000"))
        try runner.recordFocus(frontmost: claude, now: at("02:00:13.000"))
        try runner.recordFocus(frontmost: claude, now: at("02:00:14.000"))
        #expect(try focusRows(env) == ["02:00:11 B latest_prompt", "02:00:12 B desktop_shown"])
    }
}
