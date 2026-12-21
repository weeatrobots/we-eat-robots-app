import Foundation
import Testing
@testable import WERCore
@testable import WERStrip

// Sessions first: the pure rules the screens follow when a Day counts in sessions.

private func flow(_ tasks: [Flow.TaskRow], earlier: [Flow.Earlier]? = nil, unit: String? = "sessions", offer: Flow.Offer? = nil,
                  moment: Flow.Moment = .home, variant: Flow.HomeVariant = .plain) -> Flow {
    Flow(moment: moment, homeVariant: variant,
         rest: .init(dueS: 0, strongS: 1200, stepS: 600, strong: false, ratio: 5, strongAt: nil),
         dayLine: [], tasks: tasks, prep: .init(line: nil, mode: .sprint, plannedS: 600, presetsS: [600, 900, 1500]),
         bots: .init(running: 0, peakToday: 0, peakAt: nil),
         finish: .init(at: nil, mode: nil, proposed: nil, overrunS: 0, needsSetting: false),
         today: .init(screenS: 0, awayS: 0, restTakenS: 0, extraRestS: 0, intervalS: 0, intervals: 0, longestStretchS: 0, switches: 0,
                      dayStart: 0),
         earlier: earlier, unit: unit, offer: offer)
}

private func row(_ id: String, _ name: String, unit: String = "session", joined: Double = 0, closed: Double? = nil,
                 spans: [Span] = [], members: [Flow.Member] = []) -> Flow.TaskRow {
    .init(id: id, name: name, emoji: "", totalS: spans.reduce(0) { $0 + $1.end - $1.start }, done: false, busy: false,
          sessions: members.count, spans: spans, busySpans: [], kind: unit == "session" ? "session" : "named", members: members,
          unit: unit, joinedAt: unit == "session" || unit == "group" ? joined : nil, closedAt: closed)
}

private func payload(_ f: Flow, now: Double) -> StripPayload {
    var p = StripPayload.empty(now: now, settings: .init(breaks: BreakPolicy(), enforcement: "dev", reportStart: "09:00",
                                                         reportEnd: "18:00"))
    p.flow = f
    return p
}

@Suite struct SessionListTests {
    let members = [Flow.Member(session: "a", title: "A", totalS: 60, open: true, joinedAt: 10),
                   Flow.Member(session: "b", title: "B", totalS: 0, open: true, joinedAt: nil)]

    var day: Flow {
        flow([
            row("L1", "Desk", joined: 10, spans: [Span(10, 50)]),
            row("L2", "Tutorial", unit: "group", joined: 20, spans: [Span(20, 30), Span(90, 120)], members: members),
            row("L3", "Inbox", joined: 30, closed: 80, spans: [Span(30, 70)]),
            row("L4", "Daily ritual", unit: "coordination", spans: [Span(0, 25)]),
            row("L5", "Weekly sync", unit: "other"),
            row("L6", "Acme", joined: 5, closed: 60, spans: [Span(5, 8)]),
        ], earlier: [.init(kind: "named", name: "Planning", at: -100, members: 0),
                     .init(kind: "named", name: "daily ritual", at: -200, members: 0),
                     .init(kind: "named", name: "Old group", at: -300, members: 2),
                     .init(kind: "session", name: "Old tutorial chat", session: "s-old", at: -400)])
    }

    @Test func theOpenListHasTheLastWorkedInOnTop() {
        #expect(SessionList.open(day).map(\.id) == ["L2", "L1"])
    }

    @Test func closedOnesFoldInTheOrderTheyClosed() {
        #expect(SessionList.closed(day).map(\.id) == ["L6", "L3"])
    }

    @Test func theTodayWindowListsThemInTheOrderTheyJoinedThenTheOthers() {
        #expect(SessionList.joinedOrder(day).map(\.id) == ["L6", "L1", "L2", "L3"])
        #expect(SessionList.others(day).map(\.id) == ["L4", "L5"])
    }

    @Test func aGroupOpensToItsSessionsThatJoinedToday() {
        #expect(SessionList.joinedMembers(day.tasks[1]).map(\.session) == ["a"])
    }

    @Test func noSessionYetOffersAnOldActivityOfTodayThenTheNamesUsedBeforeEachOnce() {
        #expect(SessionList.manualNames(day) == ["Daily ritual", "Planning"])
    }

    /// A manual session of today (backlog 141) is a session row: in WIP, and not offered again by "No session yet".
    @Test func aManualSessionOfTodayStandsInWIP() {
        var f = day
        f.tasks[3] = row("L4", "Daily ritual", joined: 0, spans: [Span(0, 25)])
        #expect(SessionList.open(f).map(\.id) == ["L2", "L1", "L4"])
        #expect(SessionList.manualNames(f) == ["Planning"])
        #expect(SessionSearch.matches("daily", flow: f, now: 0, tz: "UTC").first?.target == .line("L4", done: false))
    }

    @Test func aSessionDroppedOnAnotherMakesAGroup() {
        #expect(SessionList.drop(.session("s1", line: "L1", group: nil), onto: ("L3", false)) == .add(session: "s1", onto: "L3"))
        #expect(SessionList.drop(.session("s1", line: "L1", group: nil), onto: ("L2", true)) == .add(session: "s1", onto: "L2"))
        // On itself, or outside any row, nothing.
        #expect(SessionList.drop(.session("s1", line: "L1", group: nil), onto: ("L1", false)) == .none)
        #expect(SessionList.drop(.session("s1", line: "L1", group: nil), onto: nil) == .none)
    }

    @Test func aGroupOntoAGroupJoinsThem() {
        #expect(SessionList.drop(.group("L2"), onto: ("L7", true)) == .join(line: "L2", onto: "L7"))
        #expect(SessionList.drop(.group("L2"), onto: ("L1", false)) == .none)
        #expect(SessionList.drop(.group("L2"), onto: ("L2", true)) == .none)
    }

    @Test func aSessionDraggedOutOfItsGroupLeavesIt() {
        #expect(SessionList.drop(.session("a", line: nil, group: "L2"), onto: nil) == .remove(session: "a"))
        #expect(SessionList.drop(.session("a", line: nil, group: "L2"), onto: ("L2", true)) == .none)
        #expect(SessionList.drop(.session("a", line: nil, group: "L2"), onto: ("L1", false)) == .add(session: "a", onto: "L1"))
    }

    @Test func theSearchFindsTodaysEarlierSessionsGroupsAndNamesAndOffersTheText() {
        let rows = SessionSearch.matches("tutorial", flow: day, now: 0, tz: "UTC")
        #expect(rows.map(\.name) == ["Tutorial", "Old tutorial chat", "New manual session: tutorial"])
        #expect(rows[0].target == .line("L2", done: false) && rows[1].target == .session("s-old") && rows[2].target == .new("tutorial"))
        #expect(SessionSearch.matches("old g", flow: day, now: 0, tz: "UTC").first?.target == .task("Old group"))
        // A name used before is found, and the text is not offered again under it.
        let ritual = SessionSearch.matches("daily ritual", flow: day, now: 0, tz: "UTC")
        #expect(ritual.allSatisfy { $0.kind == "manual" } && ritual.first?.target == .line("L4", done: false))
        #expect(SessionSearch.matches("  ", flow: day, now: 0, tz: "UTC").isEmpty)
    }

    /// Backlog 172: a session inside a group of today is found by its own name, joined
    /// today or not, and picks its group.
    @Test func theSearchFindsASessionInsideAGroupAndPicksTheGroup() {
        var f = day
        f.tasks[1].members = [Flow.Member(session: "a", title: "Low Tide, High Water", totalS: 0, open: true, joinedAt: nil)]
        let rows = SessionSearch.matches("low tide", flow: f, now: 0, tz: "UTC")
        #expect(rows.first?.name == "Low Tide, High Water" && rows.first?.target == .line("L2", done: false))
        #expect(rows.first?.note == "in Tutorial")
    }
}

@Suite struct IntervalFiguresTests {
    @Test func theShareIsTheTimeOnTheFocusOverAllTheIntervalsTime() {
        let i = Flow.IntervalNow(id: 1, mode: .timebox, line: "L1", name: "x", emoji: "", start: 0, plannedS: 1500, onTaskS: 1102,
                                 elsewhereS: 444, segments: [], branches: [])
        #expect(IntervalFigures.share(i) == 71)
        var none = i
        none.onTaskS = 0; none.elsewhereS = 0
        #expect(IntervalFigures.share(none) == nil)
    }

    @Test func lanesPastFiveAreNamedAsSessionsUnderTheSessionsUnit() {
        let lanes = (1...7).map { Flow.Lane(line: "L\($0)", name: "S\($0)", kind: "session", totalS: 60, spans: []) }
        #expect(LanePlan.rows(lanes, sessions: true).last?.name == "3 more sessions")
        #expect(LanePlan.rows(lanes).last?.name == "3 other tasks")
    }
}

@Suite struct OfferTests {
    let offer = Flow.Offer(line: "L6", session: "s6", name: "Inbox", app: nil, mode: .sprint, plannedS: 1500,
                           presetsS: [600, 900, 1500, 2700], at: 100, until: 135)

    @Test func itShowsAtHomeUnderTheSessionsUnitUntilItFoldsBack() {
        #expect(OfferPlan.shown(payload(flow([], offer: offer), now: 120)) == offer)
        #expect(OfferPlan.shown(payload(flow([], offer: offer), now: 135)) == nil)
        #expect(OfferPlan.shown(payload(flow([], unit: "tasks", offer: offer), now: 120)) == nil)
        #expect(OfferPlan.shown(payload(flow([], unit: nil, offer: offer), now: 120)) == nil)
        #expect(OfferPlan.shown(payload(flow([], offer: offer, moment: .running), now: 120)) == nil)
        #expect(OfferPlan.shown(payload(flow([], offer: offer, variant: .done), now: 120)) == nil)
        #expect(OfferPlan.shown(payload(flow([]), now: 120)) == nil)
        // Rest due asks with no interval running: the offer still shows; during an interval it does not.
        #expect(OfferPlan.shown(payload(flow([], offer: offer, moment: .nudge), now: 120)) == offer)
        var running = flow([], offer: offer, moment: .nudge)
        running.interval = .init(id: 1, mode: .sprint, line: "L1", name: "A", emoji: nil, start: 50, plannedS: 600, onTaskS: 0,
                                 elsewhereS: 0, segments: [], branches: [])
        #expect(OfferPlan.shown(payload(running, now: 120)) == nil)
    }

    @Test func theChoiceStartsFromTheOfferAndIsKeptForItOnly() {
        let fresh = OfferPlan.Choice.of(offer, kept: nil)
        #expect(fresh == .init(at: 100, mode: .sprint, minutes: 25, open: false))
        let changed = OfferPlan.Choice(at: 100, mode: .timebox, minutes: 45, open: true)
        #expect(OfferPlan.Choice.of(offer, kept: changed) == changed)
        var next = offer
        next.at = 200
        #expect(OfferPlan.Choice.of(next, kept: changed) == .init(at: 200, mode: .sprint, minutes: 25))
    }

    @Test func theLengthKeysStepThroughThePresets() {
        let c = OfferPlan.Choice.of(offer, kept: nil)
        #expect(c.stepped(offer, up: true).minutes == 45)
        #expect(c.stepped(offer, up: false).minutes == 15)
        #expect(c.stepped(offer, up: true).stepped(offer, up: true).minutes == 45)
    }

    @Test func theKeysGoToTheOfferWhileItShows() {
        #expect(ShortcutRoute.interval(offerShown: true, islandOpen: false) == .startOffer)
        #expect(ShortcutRoute.interval(offerShown: true, islandOpen: true) == .usual)
        #expect(ShortcutRoute.interval(offerShown: false, islandOpen: false) == .usual)
        #expect(ShortcutRoute.length(offerShown: true, islandOpen: false, preparationOpen: false) == .offer)
        #expect(ShortcutRoute.length(offerShown: false, islandOpen: true, preparationOpen: true) == .preparation)
        #expect(ShortcutRoute.length(offerShown: false, islandOpen: false, preparationOpen: false) == .none)
        #expect(ShortcutRoute.length(offerShown: false, islandOpen: true, preparationOpen: false) == .none)
        // A running interval's end being set takes the keys while the island is open (backlog 140).
        #expect(ShortcutRoute.length(offerShown: false, islandOpen: true, preparationOpen: false, endDraft: true) == .runningEnd)
        #expect(ShortcutRoute.length(offerShown: false, islandOpen: false, preparationOpen: false, endDraft: true) == .none)
    }

    @Test func theOfferIsALittleWiderAndTallerThanTheCollapsedInterval() {
        var s = ScreenInfo(frame: CGRect(x: 0, y: 0, width: 1512, height: 982), visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 949),
                           safeTop: 32, auxiliaryTopLeft: CGRect(x: 0, y: 950, width: 663.5, height: 32),
                           auxiliaryTopRight: CGRect(x: 848.5, y: 950, width: 663.5, height: 32))
        s.menuTextBottom = 8
        let interval = CompactIsland.rect(s, line: true, timer: false)
        let offer = CompactIsland.offerRect(s, open: false), open = CompactIsland.offerRect(s, open: true)
        #expect(offer.width > interval.width && offer.height > interval.height)
        #expect(open.width == offer.width && open.height > offer.height)
        #expect(abs(offer.midX - IslandLayout.centerX(s)) < 0.01 && offer.maxY == interval.maxY)
    }
}
