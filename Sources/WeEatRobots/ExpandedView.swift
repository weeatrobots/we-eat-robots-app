import AppKit
import WERCore
import WERStrip
import SwiftUI

/// What the screens can ask the collector to do. Each call goes over the socket and
/// the next payload shows the result; nothing is changed in the app itself.
@MainActor
struct StripActions {
    var send: (_ request: [String: Any]) -> Void
    /// A command whose reply the screen needs: `then` gets it when the command succeeded.
    var sendThen: (_ request: [String: Any], _ then: @escaping @MainActor @Sendable ([String: Any]) -> Void) -> Void = { _, _ in }
    /// A text prompt; `validate` returns an error to show, and the prompt stays open until it passes.
    var ask: (_ title: String, _ initial: String, _ validate: @escaping (String) -> String?,
              _ done: @escaping (String) -> Void) -> Void
    /// The app's window: capture's state, quit, stop capture.
    var openControl: () -> Void = {}
    /// The Settings window.
    var openSettings: () -> Void = {}
    /// The settings' store and the capture launcher, for Settings as a page of the island.
    var settingsParts: () -> (store: ShellSettings, launcher: CollectorLauncher?)? = { nil }
    /// The wrap-up of this interval was left with Today: the app keeps its id.
    var wrapUpLeft: (_ interval: Int) -> Void = { _ in }
    /// The break button's kind was picked: the app keeps it for the next break.
    var breakKind: (_ committed: Bool) -> Void = { _ in }
    /// An interval was started from the island: the keys go back to the app in front,
    /// and the island closes shortly unless the pointer is in it.
    var started: () -> Void = {}
    /// Closes the open island (Escape in the task field).
    var closeIsland: () -> Void = {}
    /// Opens the island on the screen with the pointer (a click on the target's row).
    var openIsland: () -> Void = {}
    /// End break on the recovery break's cover: the cover lifts at once, before the collector answers.
    var endBreak: (_ id: Int) -> Void = { _ in }
    /// Continue break on the recovery break's cover: the question goes at once.
    var continueBreak: (_ id: Int) -> Void = { _ in }

    func select(_ line: String) { send(["cmd": "line", "action": "select", "line": line]) }
    func done(_ line: String) { send(["cmd": "line", "action": "done", "line": line]) }
    func merge(_ line: String, into: String) { send(["cmd": "line", "action": "merge", "line": line, "into": into]) }
    func unlink(_ sessions: [String]) { send(["cmd": "line", "action": "split", "sessions": sessions]) }
    func open(_ name: String) { send(["cmd": "line", "action": "open", "name": name]) }
    func rename(_ line: String, current: String) {
        ask("Rename \(line)", current, { $0.trimmingCharacters(in: .whitespaces).isEmpty ? "A line needs a name." : nil }) {
            send(["cmd": "line", "action": "rename", "line": line, "name": $0])
        }
    }
    func goal(_ line: String?, _ kind: String, minutes: Double) {
        var r: [String: Any] = ["cmd": "goal", "action": "set", "kind": kind, "minutes": minutes]
        if let line { r["line"] = line }
        send(r)
    }
    func customGoal(_ line: String?, _ kind: String) {
        ask("Goal in minutes", "30", Self.minutesError) { goal(line, kind, minutes: Double($0)!) }
    }
    func clearGoal(_ line: String?) {
        var r: [String: Any] = ["cmd": "goal", "action": "clear"]
        if let line { r["line"] = line }
        send(r)
    }
    func takeBreak() { send(["cmd": "break", "action": "take"]) }
    func keepGoing() { send(["cmd": "break", "action": "keep"]) }
    func endBreak(confirm: Bool) { send(["cmd": "break", "action": "end", "confirm": confirm]) }
    func setStop(mode: String?, finish: String?) {
        var r: [String: Any] = ["cmd": "stop", "action": "set"]
        if let mode { r["mode"] = mode }
        if let finish { r["finish"] = finish }
        send(r)
    }
    func unlock() { send(["cmd": "stop", "action": "unlock"]) }
    /// Escape during an unlock's wait: the wait is dropped and the lock stays.
    func cancelWait() { send(["cmd": "stop", "action": "cancel"]) }
    /// Undo on the finish bar: withdraws the hard stop just confirmed.
    func undoStop() { send(["cmd": "stop", "action": "undo"]) }
    /// A review's answer names its Day, so it never lands on a later Day's run.
    func review(_ run: Int, day: String?, kept: Bool) {
        var r: [String: Any] = ["cmd": "review", "run": run, "outcome": kept ? "kept" : "skipped"]
        if let day { r["day"] = day }
        send(r)
    }
    func moveBlock(from: Double, to: Double, line: String) {
        send(["cmd": "block", "from": iso(from), "to": iso(to), "line": line])
    }

    private func iso(_ t: Double) -> String {
        Date(timeIntervalSince1970: t).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    /// Minutes as a goal takes them: a finite number above zero.
    static func minutesError(_ s: String) -> String? {
        guard let m = Double(s.trimmingCharacters(in: .whitespaces)), m.isFinite, m > 0 else {
            return "Enter a number of minutes above zero."
        }
        return nil
    }


    // MARK: The interval model

    /// `line` is an open task's id; `task` a name that opens one; neither starts an
    /// interval without a task.
    func startInterval(mode: String, minutes: Double, line: String?, task: String?) {
        var r: [String: Any] = ["cmd": "interval", "action": "start", "mode": mode, "minutes": minutes]
        if let line { r["line"] = line }
        if let task, !task.trimmingCharacters(in: .whitespaces).isEmpty { r["task"] = task.trimmingCharacters(in: .whitespaces) }
        send(r)
    }
    func taskDone() { send(["cmd": "interval", "action": "done"]) }
    func endInterval() { send(["cmd": "interval", "action": "end"]) }
    /// Start break now, during a Timebox's grace.
    func graceNow() { send(["cmd": "interval", "action": "grace_now"]) }
    func presenceHere(_ gap: String) { send(["cmd": "presence", "action": "here", "gap": gap]) }
    func presenceLeft(_ gap: String, at: Double) { send(["cmd": "presence", "action": "left", "gap": gap, "at": iso(at)]) }
    func restTake(commit: Bool) { send(["cmd": "rest", "action": "take", "commit": commit]) }
    func restEnd(wayOut: Bool) { send(["cmd": "rest", "action": "end", "way_out": wayOut]) }
    /// The answers to "End your break?" and to the strong nudge.
    func restContinue() { send(["cmd": "rest", "action": "continue"]) }
    func restKeep() { send(["cmd": "rest", "action": "keep"]) }
    /// A running Sprint becomes a Timebox, ending `minutes` from now or at its target;
    /// a running Timebox ends sooner.
    func makeTimebox(minutes: Double?) {
        var r: [String: Any] = ["cmd": "interval", "action": "timebox"]
        if let minutes { r["minutes"] = minutes } else { r["target"] = true }
        send(r)
    }
    func endSooner(minutes: Double) { send(["cmd": "interval", "action": "sooner", "minutes": minutes]) }
    /// Undo of the last shortening: the Timebox gets back the end it had before.
    func restoreEnd() { send(["cmd": "interval", "action": "restore"]) }
    /// The answers at the finish: more time on a soft stop, Stop for today, and Work
    /// some more after it; Lock now during a hard stop's last minutes.
    func stopMore(minutes: Double) { send(["cmd": "stop", "action": "more", "minutes": minutes]) }
    func stopForToday() { send(["cmd": "stop", "action": "done"]) }
    func resumeDay(minutes: Double) { send(["cmd": "stop", "action": "resume", "minutes": minutes]) }
    func lockNow() { send(["cmd": "stop", "action": "lock"]) }
    /// The reminder to set today's finish is dismissed: the flag leaves the top row (backlog 138).
    func dismissFinish() { send(["cmd": "stop", "action": "dismiss"]) }
    /// The running meeting ends now; it runs on past its end; the interval gives way to it.
    func meetingDone() { send(["cmd": "meeting", "action": "done"]) }
    func meetingStill() { send(["cmd": "meeting", "action": "still"]) }
    func meetingStart() { send(["cmd": "meeting", "action": "start"]) }
    /// A committed break's cover lifts so Skydive can work; the break runs on.
    func restYield() { send(["cmd": "rest", "action": "yield"]) }
    /// The island was opened; clears the Day's first-open state.
    func flowOpened() { send(["cmd": "flow", "action": "opened"]) }

    // MARK: Tasks and sessions

    /// A click on one of the field's rows: the row's task or chat joins today's list,
    /// picked, and the field clears. Nothing starts.
    func pick(_ row: TaskSearch.Row, ui: IslandUI) {
        let picked: @MainActor @Sendable (String) -> Void = { line in
            ui.prepLine = line
            ui.prepEarlier = nil
            ui.prepNewTask = ""
        }
        let joined: @MainActor @Sendable ([String: Any]) -> Void = { reply in
            if let line = reply["line"] as? String { picked(line) }
        }
        switch TaskSearch.pick(row) {
        case .line(let id): picked(id)
        case .reopen(let id): sendThen(["cmd": "line", "action": "reopen", "line": id]) { _ in picked(id) }
        case .add(let name): sendThen(["cmd": "task", "action": "new", "name": name], joined)
        case .addChat(let session): sendThen(["cmd": "task", "action": "new", "session": session], joined)
        }
    }
    /// Puts a session in the task on `line`; `folder` also adds the rule for its folder.
    func assign(session: String, line: String, folder: Bool = false) {
        send(["cmd": "task", "action": "assign", "session": session, "line": line, "folder": folder])
    }
    /// Merges the task on `line` into the task on `into`.
    func mergeTask(line: String, into: String) { send(["cmd": "task", "action": "merge", "line": line, "into": into]) }
    /// Brings a task done today back to the open tasks.
    func reopen(_ line: String) { send(["cmd": "line", "action": "reopen", "line": line]) }
    func unassign(session: String) { send(["cmd": "task", "action": "unassign", "session": session]) }
    /// Takes the last assignment back.
    func undoAssign() { send(["cmd": "task", "action": "undo"]) }
    /// The confirmation was seen: the last assignment can no longer be undone from the island.
    func settleAssign() { send(["cmd": "task", "action": "settle"]) }

    // MARK: Sessions first

    /// Close in We Eat Robots: the session or group on `line` leaves the stack.
    func closeSession(line: String) { send(["cmd": "session", "action": "close", "line": line]) }
    /// One session by its id: those linked to it stay open.
    func closeSession(id: String) { send(["cmd": "session", "action": "close", "session": id]) }
    /// A session joins the session or group on `onto`, which becomes or grows a group.
    func groupAdd(session: String, onto: String) { send(["cmd": "group", "action": "add", "session": session, "onto": onto]) }
    /// A session leaves its group.
    func groupRemove(session: String) { send(["cmd": "group", "action": "remove", "session": session]) }
    /// The group on `line` joins the group on `onto`.
    func groupJoin(line: String, onto: String) { send(["cmd": "group", "action": "join", "line": line, "onto": onto]) }
    /// The cross on the offered interval.
    func dismissOffer() { send(["cmd": "offer", "action": "dismiss"]) }
    /// Start on the offer: the interval begins now, on the offered session.
    func startOffer(_ offer: Flow.Offer, choice: OfferPlan.Choice) {
        var req: [String: Any] = ["cmd": "interval", "action": "start", "mode": choice.mode.rawValue, "minutes": choice.minutes]
        if let line = offer.line { req["line"] = line } else if let session = offer.session { req["session"] = session } else { return }
        // A new chat's interval starts when the chat opened, so its briefing is inside it (backlog 132).
        if let from = offer.from { req["from"] = Clock.iso(Date(timeIntervalSince1970: from)) }
        send(req)
        started()
    }

    /// Starts what Preparation shows under the sessions unit. With text in the field,
    /// the picked match: a session or group of today, a session or group from an
    /// earlier Day, or a name, which starts a manual session. With the field
    /// empty, the picked row; else "No session yet" with its name, or with none.
    func startPreparedSessions(_ ui: IslandUI, flow: Flow, now: Double, tz: String?) {
        if ui.prepKind == .coordination {
            send(["cmd": "interval", "action": "start", "mode": "sprint", "minutes": ui.prepMinutes, "coordination": true])
            ui.leave()
            started()
            return
        }
        let mode = ui.prepMode.rawValue, minutes = ui.prepMinutes
        let rows = SessionSearch.matches(ui.prepNewTask, flow: flow, now: now, tz: tz)
        UsageTracker.shared.fieldCommitted(rows: rows, ui: ui, field: "session")
        if let row = rows.indices.contains(ui.prepMatch) ? rows[ui.prepMatch] : rows.first {
            switch row.target {
            case .line(let id, _): startInterval(mode: mode, minutes: minutes, line: id, task: nil)
            case .task(let name), .new(let name): startInterval(mode: mode, minutes: minutes, line: nil, task: name)
            case .session(let id): send(["cmd": "interval", "action": "start", "mode": mode, "minutes": minutes, "session": id])
            }
        } else {
            startInterval(mode: mode, minutes: minutes, line: ui.prepLine, task: ui.prepLine == nil ? ui.prepEarlier : nil)
        }
        ui.leave()
        started()
    }

    /// A click on one of the field's rows under the sessions unit: the row is picked and
    /// the field clears. A name with no session becomes "No session yet"'s name.
    func pickSession(_ row: TaskSearch.Row, ui: IslandUI) {
        switch row.target {
        case .line(let id, _):
            ui.prepLine = id; ui.prepEarlier = nil; ui.prepNewTask = ""
        case .task(let name) where row.kind == "manual", .new(let name):
            ui.prepLine = nil; ui.prepEarlier = name; ui.prepNewTask = ""
        case .task, .session:
            pick(row, ui: ui)
        }
    }

    static let none = StripActions(send: { _ in }, ask: { _, _, _, _ in }, openControl: {})
}
