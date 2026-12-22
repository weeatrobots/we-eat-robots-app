import Foundation

/// Every surface, control and command id the usage log knows, in one list, so the
/// report can show what was never used as well as what was. Surfaces are named by
/// what they are for, not what a screen is called today: a redesign keeps an id as long
/// as the surface does the same job.
///
/// A control is known by its accessibility identifier or its fixed label. A label that
/// is not listed here (a row named after a session, a button whose title holds a time)
/// is recorded as `unlisted`, never as its text. `UsageTests` fail when a fixed label
/// in the app's code is missing from `labels`, or a command it sends from `commands`.
public enum UsageRegistry {
    public static let surfaces: [String] = [
        "island.waiting",   // before the Day opens
        "island.between",   // Home, between intervals
        "island.prepare",   // Preparation for the next interval
        "island.during",    // the running interval
        "island.ask",       // wrap-up countdown, presence question, rest nudge, finish question, hard stop
        "island.rest",      // the island during a break
        "island.lock",      // the island while the day is locked
        "island.offer",     // the offer under the notch (sessions first)
        "island.day",       // Analytics as a page of the island
        "island.settings",  // Settings as a page of the island
        "cover.rest",       // recovery break and committed break
        "cover.lock",       // the day's lock
        "window.day",       // the Today window
        "window.settings",
        "window.welcome",   // the first run
        "window.prompt",    // a one-line text prompt (rename, goal)
        "menu.dock",
        "menu.app",
    ]

    /// The island's surface for a moment (`IslandMoment`'s case) and an island page.
    public static func islandSurface(moment: String, page: String) -> String {
        if page == "preparation" { return "island.prepare" }
        if page == "hardStop" { return "island.ask" }
        if page == "analytics", moment == "home" || moment == "running" { return "island.day" }
        if page == "settings", moment == "home" || moment == "running" { return "island.settings" }
        switch moment {
        case "home": return "island.between"
        case "running": return "island.during"
        case "grace", "presence", "nudge", "finish": return "island.ask"
        case "recoveryBreak", "committedBreak": return "island.rest"
        case "lock": return "island.lock"
        default: return "island.waiting"
        }
    }

    /// Fixed labels (a button's title, a switch's title, or the help of an icon button)
    /// and their control ids.
    public static let labels: [String: String] = [
        // The island and the covers.
        "Start": "start",
        // The sheet (the overhaul of 17 December 2026).
        "Capture": "capture.open",
        "Capture needs a look": "capture.open",
        "Close": "session.close",
        "Don't ask again": "session.done_ask",
        "Back to the day": "day.close",
        "Close the details": "day.close",
        "Close session": "session.close",
        "End and close the session": "task.done",
        "End the interval; the session stays open": "interval.end",
        "End meeting": "meeting.done",
        "Still in it": "meeting.still",
        "Join": "meeting.start",
        "End the interval; the meeting takes over": "meeting.start",
        "Finish": "today.finish",
        "Set finish": "finish.confirm",
        "Move": "finish.move",
        "Hide for 5 min": "cover.hide",
        "Takes the first session you work in": "interval.no_session",
        "The break runs on and the screen opens; your own hand breaks it": "break.yield",
        "The break runs on and the screen opens": "break.yield",
        "Unlink": "group.remove",
        "End": "interval.end",
        "Done": "task.done",
        "Task done": "task.done",
        "Take a break": "break.take",
        "Start break now": "break.now",
        "Commit to full break": "break.commit",
        "End break": "break.end",
        "Continue break": "break.continue",
        "Continue": "continue",
        "Keep going": "keep_going",
        "Work some more": "day.more",
        "Stop for today": "day.stop",
        "Lock now": "day.lock",
        "Move the finish": "finish.move",
        "Confirm": "finish.confirm",
        "Take the hard stop back": "finish.undo",
        "No stop today: click to set one": "finish.open",
        "Hide the cover for 5 min (dev mode, Escape)": "cover.hide",
        "Meeting done": "meeting.done",
        "End the meeting now": "meeting.done",
        "Not now": "answer.not_now",
        "Cancel": "cancel",
        "OK": "ok",
        "Add": "task.add",
        "Add it to the list without starting, so a session can be dragged onto it": "task.add",
        "A minute earlier": "time.earlier",
        "A minute later": "time.later",
        "An interval on no session: with a name it makes a manual session": "interval.no_session",
        "Back to the open tasks": "tasks.back",
        "Change the mode or the length": "interval.change",
        "Change the session, the mode, or the length": "offer.change",
        "Change the task, the mode, or the length": "prepare.change",
        "Close it in We Eat Robots: it leaves the stack": "session.close",
        "Closed today. Pick it to work in it again.": "session.closed_row",
        "Done today": "task.done_row",
        "Done today. Pick it to work on it again.": "task.done_row",
        "Home": "home",
        "Rename the group": "group.rename",
        "Return in the task field, or Control-Option-S from any app, starts the interval; Control-Option-Left and Right step the length": "start",
        "Show the last interval's review": "review.last",
        "A bot is running on this task": "bot.badge",
        "Session": "field.session",
        "Task": "field.task",
        "We Eat Robots": "robot",
        // Settings and the capture window.
        "Close the island when the pointer leaves it": "setting.close_on_pointer_out",
        "Beside the notch in an interval": "setting.collapsed_face",
        "Open Analytics and Settings in windows": "setting.pages_in_windows",
        "Open in a window": "analytics.window",
        "The day before": "analytics.day.back",
        "The day after": "analytics.day.forward",
        "Back to today": "analytics.day.today",
        "Drag out of the group to take it out, or onto another row": "analytics.row.drag",
        "Drag onto another row to group the two": "analytics.row.drag",
        "Analytics": "menu.today",
        "Play a sound when a break ends": "setting.break_end_sound",
        "Play a sound at an interval's target": "setting.target_sound",
        "Set the offer's length on a line (trial)": "setting.offer_length_line",
        "Offer a way out of a committed break": "setting.way_out",
        "Show meetings from my calendar": "setting.calendar",
        "Open We Eat Robots at login": "setting.login_item",
        "Keep a usage log on this Mac": "setting.usage_log",
        "Usual finish time": "setting.finish",
        // The usual finish's kind (backlog 139), in the finish bar's three names (backlog 145).
        "Usual finish": "setting.default_kind",
        "No stop": "setting.default_kind",
        "Soft stop": "setting.default_kind",
        "Hard stop": "setting.default_kind",
        "The day starts at": "setting.day_release",
        "Start capture": "capture.start",
        "Stop capture and quit": "capture.stop_quit",
        "Quit app, keep capture": "app.quit_keep",
        "Replace it with this app's collector": "capture.replace",
        // The wrap-up (option B of the design batch): its buttons carry these ids as
        // `usage:` identifiers, since "Today" and "Next" are short and shared.
        "Leave the wrap-up for the day": "wrapup.today",
        "Next": "next",
        "Next interval": "next",
        "Break": "break.take",
        // The end's handle on a running interval's line (backlog 055).
        "Make it a Timebox": "interval.timebox.open",
        "Set": "interval.end.set",
        // Today, the island's screen between intervals.
        "More of today": "today.more",
        "Change today's finish": "today.finish",
        "Next interval on this session": "next",
        "Every session and every figure of the day": "menu.today",
        "Timebox": "mode.timebox",
        // One interval (backlog 119): the kind is picked in the Start button's menu. An
        // interval with no box keeps the control id it had as a Sprint.
        "Interval": "mode.sprint",
        "Interval or Timebox: pick the kind of interval": "start.kind",
        "Change the kind or the length": "offer.change",
        // Rest's mark beside the notch, in the notice's panel, and on the target's row (backlogs 104, 137, 143).
        "Rest due": "rest.mark",
        // The target's row under the notch (backlog 143).
        "Target reached": "target.row",
        "End the interval at its target; the session stays open": "target.end",
        // One way to set a length (backlog 140).
        "Click or drag to set the length": "offer.length",
        "Recovery or committed: pick the kind of break": "break.kind",
        "Recovery break": "break.kind.recovery",
        "Committed break": "break.kind.committed",
        "Drag onto another lane to group the two": "lane.drag",
        "Group with the interval's session": "group.add",
        // The wrap-up's line and the day's tiles (backlog 121, 123): what each figure is, under the pointer.
        "Time on the interval's session": "wrapup.figure",
        "Time on other sessions": "wrapup.figure",
        "The share of screen time inside intervals": "today.tile",
        "Rest taken, against rest earned": "today.tile",
        "Sessions closed, and sessions in progress": "today.tile",
        // A glance over an interval's line (backlog 117): its icon opens it (`usage:glance.open`).
        "Open the glance": "glance.open",
        "Close the glance": "glance.close",
        // Menus.
        "Today": "menu.today",
        "Settings…": "menu.settings",
        "Welcome to We Eat Robots": "menu.welcome",
        // The first run's window.
        "Fine-tune yourself": "welcome.begin",
        "A day: an interval, rest, an interval, rest, and the finish": "welcome.day",
        "Back": "welcome.back",
        "Skip for now": "welcome.skip",
        "Allow": "capture.allow",
        "Copy": "capture.copy",
        "Copied": "capture.copy",
        "Try again": "capture.start",
        "Replace it": "capture.replace",
        "Set up capture": "capture.open",
        "Go without": "finish.confirm",
        "Open the island": "welcome.island",
    ]

    /// Accessibility identifiers and their control ids, for controls with no fixed label.
    /// SwiftUI gives an icon button its symbol's name.
    public static let identifiers: [String: String] = [
        "xmark": "close",
        "chevron.down": "disclosure",
        "chevron.right": "disclosure",
        "chevron.left": "back",
    ]

    /// The collector commands the app sends, as `cmd.action` (or `cmd`).
    public static let commands: Set<String> = [
        "interval.start", "interval.done", "interval.end", "interval.grace_now", "interval.timebox", "interval.sooner", "interval.restore",
        "presence.here", "presence.left",
        "rest.take", "rest.end", "rest.continue", "rest.keep",
        "break.take", "break.keep", "break.end",
        "stop.more", "stop.done", "stop.resume", "stop.lock", "stop.set", "stop.undo", "stop.unlock", "stop.cancel", "stop.dismiss",
        "meeting.done", "meeting.still", "meeting.start", "rest.yield", "flow.opened",
        "line.reopen", "line.select", "line.done", "line.merge", "line.split", "line.open", "line.rename",
        "task.new", "task.assign", "task.merge", "task.unassign", "task.undo", "task.settle",
        "session.close", "group.add", "group.remove", "group.join", "group.rename",
        "offer.dismiss", "goal.set", "goal.clear", "settings.set", "review", "block", "shutdown",
    ]

    /// Commands that are the app's own housekeeping, never a control: not recorded.
    public static let quietCommands: Set<String> = ["strip", "days", "version", "ping", "status", "settings.get"]

    /// Every control id a label or identifier can resolve to.
    public static var controls: Set<String> { Set(labels.values).union(identifiers.values) }

    /// The id of a control under the pointer: its identifier first, then its label.
    public static func control(identifier: String?, label: String?) -> String? {
        if let identifier, let id = identifiers[identifier] { return id }
        if let identifier, identifier.hasPrefix("usage:"), UsageValue.isIdShaped(String(identifier.dropFirst(6))) {
            return String(identifier.dropFirst(6))
        }
        if let label, let id = labels[label] { return id }
        return nil
    }

    /// A command's id: `cmd.action`, or `cmd` alone; nil for housekeeping; `command.other`
    /// for one not listed.
    public static func command(_ request: [String: Any]) -> String? {
        guard let cmd = request["cmd"] as? String else { return nil }
        let id = (request["action"] as? String).map { "\(cmd).\($0)" } ?? cmd
        if quietCommands.contains(id) || quietCommands.contains(cmd) && request["action"] == nil { return nil }
        return commands.contains(id) ? id : "command.other"
    }
}
