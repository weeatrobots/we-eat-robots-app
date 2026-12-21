import Foundation
import Testing
@testable import WERCore
@testable import WERStrip

// Backlog 081: the rows the island draws for a chat carry the chat's app from the payload.

private let botGhostty = "com.example.terminal.bot"
private let codex = "com.openai.codex"
private let claude = "com.anthropic.claudefordesktop"
private let rex = "com.superlogical.rex"

private func day() -> Flow {
    Flow(moment: .home, homeVariant: .plain,
         rest: .init(dueS: 0, strongS: 1200, stepS: 600, strong: false, ratio: 5, strongAt: nil),
         dayLine: [],
         tasks: [
             .init(id: "L1", name: "Acme marina widget", emoji: "", totalS: 840, done: false, busy: false, sessions: 1,
                   spans: [Span(1000, 1840)], busySpans: [], kind: "session",
                   members: [.init(session: "s-acme", title: "Acme marina widget", totalS: 840, open: true, app: botGhostty)],
                   app: botGhostty),
             .init(id: "L2", name: "Acme research", emoji: "", totalS: 600, done: false, busy: false, sessions: 1,
                   spans: [Span(500, 1100)], busySpans: [],
                   members: [.init(session: "s-desk", title: "Desk", totalS: 600, open: true, app: claude)]),
         ],
         prep: .init(line: nil, mode: .timebox, plannedS: 1500, presetsS: [600, 1500]),
         bots: .init(running: 0, peakToday: 0, peakAt: nil),
         finish: .init(at: nil, mode: nil, proposed: nil, overrunS: 0, needsSetting: false),
         today: .init(screenS: 0, awayS: 0, restTakenS: 0, extraRestS: 0, intervalS: 0, intervals: 0, longestStretchS: 0,
                      switches: 0, dayStart: 0),
         idle: [.init(session: "s-riff", title: "Acme riff", totalS: 0, open: true, app: rex)],
         earlier: [.init(kind: "session", name: "Marina widget Acme", session: "s-codex", at: -86_400, app: codex),
                   .init(kind: "session", name: "Acme notes", session: "s-blind", at: -90_000)])
}

struct ChatAppRows {
    @Test func searchRowsCarryEachChatsApp() {
        let rows = TaskSearch.matches("acme", flow: day(), now: 2000, tz: "Asia/Bangkok")
        let apps = Dictionary(uniqueKeysWithValues: rows.map { ($0.name, $0.app) })
        #expect(apps["Acme marina widget"] == botGhostty)       // today's chat
        #expect(apps["Acme riff"] == rex)                       // an open chat with no prompt today
        #expect(apps["Marina widget Acme"] == codex)           // an earlier day's chat
        #expect(apps["Acme notes"] == .some(nil))               // a chat whose app is unknown keeps the mark
        #expect(apps["Acme research"] == .some(nil))            // a named task has no app
        #expect(rows.last?.kind == "new" && rows.last?.app == nil)
    }

    @Test func laneRowsCarryTheirApp() {
        let lanes = [
            Flow.Lane(line: "L1", name: "Acme marina widget", kind: "session", session: "s-acme", totalS: 60, spans: [Span(0, 60)],
                      app: botGhostty),
            Flow.Lane(line: "L2", name: "Acme research", kind: "named", totalS: 60, spans: [Span(60, 120)]),
        ]
        #expect(LanePlan.rows(lanes).map(\.app) == [botGhostty, nil])
        // Past five rows the fifth holds the rest and stands for no one chat.
        let many = (1...7).map { Flow.Lane(line: "L\($0)", name: "C\($0)", kind: "session", session: "s\($0)", totalS: 60,
                                           spans: [Span(Double($0) * 60, Double($0) * 60 + 60)], app: codex) }
        let rows = LanePlan.rows(many)
        #expect(rows.prefix(4).allSatisfy { $0.app == codex } && rows[4].app == nil)
    }

    /// An assignment's line and a dragged chat find the app by the chat's session.
    @Test func theFlowFindsAChatsAppBySession() {
        var f = day()
        f.interval = Flow.IntervalNow(id: 1, mode: .sprint, line: "L2", name: "Acme research", emoji: "", start: 0, plannedS: 600,
                                      onTaskS: 0, elsewhereS: 0, segments: [], branches: [],
                                      lanes: [.init(line: "L9", name: "Lane chat", kind: "session", session: "s-lane", totalS: 30,
                                                    spans: [], app: claude)])
        #expect(f.app(ofSession: "s-acme") == botGhostty)
        #expect(f.app(ofSession: "s-desk") == claude)
        #expect(f.app(ofSession: "s-riff") == rex)
        #expect(f.app(ofSession: "s-codex") == codex)
        #expect(f.app(ofSession: "s-lane") == claude)
        #expect(f.app(ofSession: "s-blind") == nil && f.app(ofSession: "nobody") == nil)
    }
}
