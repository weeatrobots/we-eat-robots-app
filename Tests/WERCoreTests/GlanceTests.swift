import Foundation
import Testing
@testable import WERCore

// A visit to another line under 15 seconds is a glance: no switch, no branch, no lane
// (backlog 116, 23 November).
struct Glances {
    private func sw(_ at: Double, _ from: String?, _ to: String?) -> DayLedger.Switch {
        DayLedger.Switch(at: at, from: from, to: to, cause: "focus")
    }

    @Test func aFourteenSecondVisitAndTheWayBackAreNoSwitches() {
        let kept = Ledger.withoutGlances([sw(100, "A", "X"), sw(114, "X", "A")], until: 1000)
        #expect(kept.isEmpty)
    }

    @Test func aFifteenSecondVisitIsTwoSwitches() {
        let kept = Ledger.withoutGlances([sw(100, "A", "X"), sw(115, "X", "A")], until: 1000)
        #expect(kept == [sw(100, "A", "X"), sw(115, "X", "A")])
    }

    @Test func aGlanceBetweenTwoLinesLeavesOneSwitchFromTheFirstToTheSecond() {
        let kept = Ledger.withoutGlances([sw(100, "A", "X"), sw(105, "X", "B")], until: 1000)
        #expect(kept == [sw(105, "A", "B")])
    }

    @Test func theLastStayCountsUpToNow() {
        #expect(Ledger.withoutGlances([sw(100, "A", "X")], until: 110).isEmpty)
        #expect(Ledger.withoutGlances([sw(100, "A", "X")], until: 120) == [sw(100, "A", "X")])
    }

    @Test func timeWithNoLineIsNeverAGlance() {
        let kept = Ledger.withoutGlances([sw(100, "A", nil), sw(105, nil, "A")], until: 1000)
        #expect(kept == [sw(100, "A", nil), sw(105, nil, "A")])
    }
}

// A glance is a segment of its own in the interval (backlog 117, 24 November): it
// carries the app in front, names its session only from a chat an app shows, takes its
// seconds off the focus, and ends "Unbroken".

private let bangkok = TimeZone(identifier: "Asia/Bangkok")!
private func at(_ s: String) -> Date { Clock.parse("2026-10-03T\(s).000Z")! }
private func secs(_ s: String) -> Double { at(s).timeIntervalSince1970 }
private let claude = DesktopShown.bundleId
private let codex = CodexDrafts.bundleId

private func book(_ env: TestEnv) throws -> DayBook {
    let b = try DayBook(store: env.store, paths: env.paths, now: Clock.parse("2026-10-01T00:00:00Z")!)
    b.timeZone = { bangkok }
    return b
}

private func typing(_ b: DayBook, _ a: String, _ e: String) throws {
    var t = at(a)
    while t <= at(e) {
        try b.recordSample(now: t, idleAny: 0, idleKey: 0, locked: false, displayAsleep: false)
        t = t.addingTimeInterval(30)
    }
}

/// A session with a prompt the person typed into it, in front from that instant.
private func prompt(_ env: TestEnv, _ b: DayBook, _ session: String, title: String, at t: String) throws {
    try env.store.run("""
        INSERT OR IGNORE INTO session(id, config_dir, cwd, entrypoint, title, title_source, first_seen, provenance)
        VALUES (?,?,?,'cli',?,'hook',?,'hook')
        """, [.text(session), .text(env.personal.path), .text(env.repo.path), .text(title), .text(Clock.iso(at(t)))])
    try env.store.run("INSERT INTO prompt(uuid, session_id, ts, kind, provenance) VALUES (?,?,?,'human','hook')",
                      [.text(UUID().uuidString), .text(session), .text(Clock.iso(at(t)))])
    try b.handlePrompts { _ in [] }
    try b.recordFocus(at: at(t), bundleId: claude, session: session, resolution: FocusResolution.latestPrompt)
}

/// A Timebox on "Tutorial outline" from 03:02, with "Inbox" a session of its own beside it.
private func timebox(_ env: TestEnv) throws -> DayBook {
    let b = try book(env)
    try typing(b, "03:00:00", "03:40:00")
    try prompt(env, b, "main", title: "Tutorial outline", at: "03:00:00")
    try prompt(env, b, "other", title: "Inbox", at: "03:01:00")
    try b.recordFocus(at: at("03:02:00"), bundleId: claude, session: "main", resolution: FocusResolution.desktopShown)
    try b.startInterval(mode: .timebox, minutes: 25, line: "L1", at: at("03:02:00"))
    return b
}

private func flow(_ b: DayBook, _ t: String) throws -> Flow { try #require(try b.strip(now: at(t)).flow) }
private func glances(_ i: Flow.IntervalNow) -> [Flow.Segment] { i.segments.filter { $0.kind == .glance } }

struct GlanceSegments {
    @Test func aTwelveSecondLookAtAShownChatIsAGlanceWithItsSession() throws {
        let env = try TestEnv()
        let b = try timebox(env)
        try b.recordFocus(at: at("03:10:00"), bundleId: claude, session: "other", resolution: FocusResolution.desktopShown)
        try b.recordFocus(at: at("03:10:12"), bundleId: claude, session: "main", resolution: FocusResolution.desktopShown)
        let iv = try #require(try flow(b, "03:16:00").interval)
        let g = try #require(glances(iv).first)
        #expect(glances(iv).count == 1 && abs(g.start - secs("03:10:00")) < 0.01 && abs(g.end - secs("03:10:12")) < 0.01)
        #expect(g.app == claude && g.name == "Inbox" && g.session == "other" && g.line == "L2")
        // No switch, no branch, no lane; its seconds are off the focus.
        #expect(iv.switches == 0 && iv.lanes.isEmpty && iv.branches.isEmpty)
        #expect(abs(iv.elsewhereS - 12) < 0.01 && abs(iv.onTaskS - (14 * 60 - 12)) < 0.01)
        // The line's own pieces leave the glance out, and all of it adds up to the interval.
        #expect(iv.segments.filter { $0.kind == .main }.count == 2)
        #expect(abs(iv.segments.reduce(0) { $0 + $1.end - $1.start } - 14 * 60) < 0.01)
    }

    @Test func aChatNamedFromItsDraftIsKnownByItsAppOnly() throws {
        let env = try TestEnv()
        let b = try timebox(env)
        try b.recordFocus(at: at("03:10:00"), bundleId: codex, session: "other", resolution: FocusResolution.codexDraft)
        try b.recordFocus(at: at("03:10:10"), bundleId: claude, session: "main", resolution: FocusResolution.desktopShown)
        let iv = try #require(try flow(b, "03:16:00").interval)
        let g = try #require(glances(iv).first)
        #expect(g.app == codex && g.name == nil && g.session == nil)
        #expect(abs(iv.elsewhereS - 10) < 0.01 && iv.switches == 0)
    }

    @Test func fifteenSecondsIsASwitchWithALaneAndNoGlance() throws {
        let env = try TestEnv()
        let b = try timebox(env)
        try b.recordFocus(at: at("03:10:00"), bundleId: claude, session: "other", resolution: FocusResolution.desktopShown)
        try b.recordFocus(at: at("03:10:15"), bundleId: claude, session: "main", resolution: FocusResolution.desktopShown)
        let iv = try #require(try flow(b, "03:16:00").interval)
        #expect(glances(iv).isEmpty && iv.lanes.map(\.name) == ["Inbox"] && iv.switches == 2)
        #expect(abs(iv.elsewhereS - 15) < 0.01)
    }

    @Test func aGroupedSessionsGlancesAreFocus() throws {
        let env = try TestEnv()
        let b = try timebox(env)
        try b.recordFocus(at: at("03:10:00"), bundleId: claude, session: "other", resolution: FocusResolution.desktopShown)
        try b.recordFocus(at: at("03:10:12"), bundleId: claude, session: "main", resolution: FocusResolution.desktopShown)
        #expect(glances(try #require(try flow(b, "03:16:00").interval)).count == 1)
        _ = try b.assign(session: "other", to: "L1", at: at("03:16:30"))
        let iv = try #require(try flow(b, "03:17:00").interval)
        #expect(glances(iv).isEmpty && iv.elsewhereS == 0 && abs(iv.onTaskS - 15 * 60) < 0.01)
        // And the interval is unbroken once it has ended.
        try b.finishInterval(done: false, at: at("03:20:00"))
        #expect(try flow(b, "03:20:30").lastInterval?.tags == [Celebration.unbroken])
    }

    @Test func aGlanceEndsUnbroken() throws {
        let env = try TestEnv()
        let b = try timebox(env)
        try b.recordFocus(at: at("03:10:00"), bundleId: claude, session: "other", resolution: FocusResolution.desktopShown)
        try b.recordFocus(at: at("03:10:12"), bundleId: claude, session: "main", resolution: FocusResolution.desktopShown)
        try b.finishInterval(done: false, at: at("03:20:00"))
        let last = try #require(try flow(b, "03:20:30").lastInterval)
        #expect(last.tags == [] && last.switches == 0 && glances(last).count == 1)
    }
}
