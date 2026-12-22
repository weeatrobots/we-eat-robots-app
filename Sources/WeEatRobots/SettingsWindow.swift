import AppKit
import EventKit
import Observation
import WERCore
import WERStrip
import SwiftUI

/// The preferences the app keeps for itself, which the island reads.
enum ShellDefaults {
    /// What stands beside the notch while an interval runs: `nothing`, `timer`, `ring`
    /// (the focus ring, the default), or `rest` (rest's cup). It replaces the earlier `collapsedTimer` switch.
    static let collapsedFaceKey = "collapsedFace"
    static var collapsedFace: CompactFace {
        UserDefaults.standard.string(forKey: collapsedFaceKey).flatMap(CompactFace.init(rawValue:)) ?? .ring
    }
    /// A sound when a break's countdown ends.
    static let breakEndSound = "breakEndSound"
    /// The first run is over. It keeps the key of the single screen it replaced, so
    /// whoever saw that one is not taken for someone new.
    static let firstScreenShown = "firstScreenShown"
    /// The first run was opened, and capture was not set up yet when it was left.
    static let onboardingBegun = "onboardingBegun"
    /// The open island closes when the pointer leaves it; off, it closes on a click outside it.
    static let closeOnPointerOut = "closeOnPointerOut"
    /// The interval whose wrap-up was left with Today, by its id.
    static let wrapUpSeen = "wrapUpSeen"
    /// The one break button takes a committed break after an interval with no box; off, a recovery break.
    static let breakCommitted = "breakCommitted"
    /// A sound when an interval with no box reaches its target (backlog 143), and which
    /// of the system's sounds it is.
    static let targetSound = "targetSound"
    static let targetSoundName = "targetSoundName"
    /// Marking a session done asks first; "Don't ask again" on the question turns it off.
    static let askBeforeDone = "askBeforeDone"

    static func register() {
        UserDefaults.standard.register(defaults: [collapsedFaceKey: CompactFace.ring.rawValue, breakEndSound: true,
                                                  closeOnPointerOut: false, targetSound: true, askBeforeDone: true,
                                                  targetSoundName: "Purr"])
    }
}

/// The settings the collector holds, read and written over its socket
/// (`{"cmd": "settings", "action": "get"}` and `"set"` with `key` and `value`).
@MainActor
@Observable
final class ShellSettings {
    static let graceKey = "rest.grace_s"
    static let wayOutKey = "rest.way_out"
    static let finishKey = "end_of_day.default_finish"
    /// The usual finish's kind (backlog 139): `none`, `soft`, or `hard`.
    static let kindKey = "end_of_day.default_kind"
    static let calendarKey = "calendar.enabled"
    static let releaseKey = "day.release"
    /// The calendar a confirmed hard stop goes on, by identifier; empty puts it on none (backlog 154).
    static let hardStopKey = "calendar.hard_stop"
    static let hardStopProblemKey = "calendar.hard_stop_problem"

    let socketPath: String
    var graceS: Double = 45
    var wayOut = true
    /// `HH:MM`.
    var defaultFinish = "18:00"
    /// `none`, `soft`, or `hard`: the kind every day starts with; soft unless picked.
    var defaultKind = "soft"
    /// `HH:MM`: when the day starts, the last one ends, and a hard stop's lock lifts.
    var dayRelease = "06:00"
    var calendarEnabled = false
    var hardStopCalendar = ""
    /// Why the collector could not write the hard stop event; empty when it could.
    var hardStopProblem = ""
    /// macOS's answer for the app's calendar access, read when Settings opens and after asking.
    var calendarAccess = EKEventStore.authorizationStatus(for: .event)
    /// Why the collector's settings could not be read or written; shown, never hidden.
    private(set) var problem: String?
    private(set) var loaded = false
    private let queue = DispatchQueue(label: "we-eat-robots.settings")

    init(socketPath: String) { self.socketPath = socketPath }

    /// Reads the collector's settings. Until a read succeeds the views show no values,
    /// since the defaults above are not the settings; a failed read tries again every
    /// second for a minute, as the collector may still be starting after an install.
    func load() { load(attempt: 0) }

    private var retry: DispatchWorkItem?

    private func load(attempt: Int) {
        retry?.cancel()
        retry = nil
        let path = socketPath
        queue.async {
            let result = Result { try StripModel.request(path, ["cmd": "settings", "action": "get"]) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    switch result {
                    case .success(let data):
                        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                            self.problem = "The collector's settings reply is unreadable."
                            return
                        }
                        if let v = Self.value(Self.graceKey, in: obj) as? Double { self.graceS = v }
                        else if let v = Self.value(Self.graceKey, in: obj) as? Int { self.graceS = Double(v) }
                        if let v = Self.value(Self.wayOutKey, in: obj) as? Bool { self.wayOut = v }
                        if let v = Self.value(Self.finishKey, in: obj) as? String { self.defaultFinish = v }
                        if let v = Self.value(Self.kindKey, in: obj) as? String { self.defaultKind = v }
                        if let v = Self.value(Self.calendarKey, in: obj) as? Bool { self.calendarEnabled = v }
                        if let v = Self.value(Self.releaseKey, in: obj) as? String { self.dayRelease = v }
                        if let v = Self.value(Self.hardStopKey, in: obj) as? String { self.hardStopCalendar = v }
                        if let v = Self.value(Self.hardStopProblemKey, in: obj) as? String { self.hardStopProblem = v }
                        self.calendarAccess = EKEventStore.authorizationStatus(for: .event)
                        self.readCalendars()
                        self.loaded = true
                        self.problem = nil
                    case .failure(let e):
                        self.problem = "The collector keeps these settings and does not answer yet: \(e)"
                        guard attempt < 60 else { return }
                        let next = DispatchWorkItem { [weak self] in self?.load(attempt: attempt + 1) }
                        self.retry = next
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: next)
                    }
                }
            }
        }
    }

    /// The usual finish's kinds as Settings offer them, in order.
    static let kinds: [(value: String, title: String)] = [("none", "No stop"), ("soft", "Soft stop"), ("hard", "Hard stop")]

    /// The calendars a hard stop can go on: every one the app may write to, read when
    /// Settings load. `title` names the account too; `short` only where a name repeats.
    private(set) var writableCalendars: [(id: String, title: String, short: String)] = []

    private func readCalendars() {
        guard calendarAccess == .fullAccess else { writableCalendars = []; return }
        let all = EKEventStore().calendars(for: .event).filter(\.allowsContentModifications)
        let names = Dictionary(grouping: all, by: \.title)
        writableCalendars = all.map { c in
            let full = "\(c.title) (\(c.source.title))"
            return (id: c.calendarIdentifier, title: full, short: (names[c.title]?.count ?? 0) > 1 ? full : c.title)
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// The calendar after or before the picked one, with No calendar first.
    func stepHardStopCalendar(by n: Int) {
        let ids = [""] + writableCalendars.map(\.id)
        let i = ids.firstIndex(of: hardStopCalendar) ?? 0
        setHardStopCalendar(ids[((i + n) % ids.count + ids.count) % ids.count])
    }

    var hardStopCalendarName: String {
        hardStopCalendar.isEmpty ? "No calendar" : writableCalendars.first { $0.id == hardStopCalendar }?.short ?? "Not found"
    }

    func setHardStopCalendar(_ id: String) {
        hardStopCalendar = id
        set(Self.hardStopKey, id)
    }

    func setKind(_ v: String) {
        defaultKind = v
        set(Self.kindKey, v)
    }

    func set(_ key: String, _ value: Any) {
        UsageTracker.shared.setting(key, value)
        let path = socketPath
        queue.async {
            let result = Result { try StripModel.request(path, ["cmd": "settings", "action": "set", "key": key, "value": value]) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if case .failure(let e) = result { self.problem = "Not saved: \(e)" } else { self.problem = nil }
                }
            }
        }
    }

    /// Meetings from the calendar: on asks macOS for calendar access first, if it has not
    /// been asked, and turns the collector's reading on only once access is granted; off
    /// turns the reading off and leaves the access as it is.
    func setMeetings(_ on: Bool) {
        guard on else {
            calendarEnabled = false
            set(Self.calendarKey, false)
            return
        }
        Task { @MainActor in
            if EKEventStore.authorizationStatus(for: .event) == .notDetermined {
                _ = try? await EKEventStore().requestFullAccessToEvents()
            }
            calendarAccess = EKEventStore.authorizationStatus(for: .event)
            guard calendarAccess == .fullAccess else {
                calendarEnabled = false
                return
            }
            calendarEnabled = true
            set(Self.calendarKey, true)
        }
    }

    /// A key's value in the reply, whether the reply holds dotted keys or nested
    /// objects, at the top level or under `settings` or `policy`.
    nonisolated static func value(_ dotted: String, in reply: [String: Any]) -> Any? {
        let roots = [reply["settings"] as? [String: Any], reply, reply["policy"] as? [String: Any],
                     (reply["settings"] as? [String: Any])?["policy"] as? [String: Any]].compactMap { $0 }
        for root in roots {
            if let v = root[dotted] { return v }
            var node: Any? = root
            for part in dotted.split(separator: ".") { node = (node as? [String: Any])?[String(part)] }
            if let node { return node }
        }
        return nil
    }
}

/// Capture's own window, for when the collector needs a decision or failed.
struct SettingsView: View {
    let store: ShellSettings
    let launcher: CollectorLauncher
    var still = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CaptureStatusView(launcher: launcher)
            if let problem = store.problem { Text(problem).foregroundStyle(.orange) }
        }
        .padding(20)
        .frame(width: SettingsWindowController.size.width, alignment: .topLeading)
    }
}

@MainActor
final class SettingsWindowController {
    static let size = CGSize(width: 460, height: 190)
    private var window: NSWindow?
    private let store: ShellSettings
    private let launcher: CollectorLauncher
    /// The store and the launcher, for Settings drawn as a page of the island.
    var parts: (store: ShellSettings, launcher: CollectorLauncher?) { (store, launcher) }

    init(launcher: CollectorLauncher, socketPath: String) {
        self.launcher = launcher
        store = ShellSettings(socketPath: socketPath)
    }

    func show() {
        let w = window ?? {
            let w = NSWindow(contentRect: CGRect(origin: .zero, size: Self.size), styleMask: [.titled, .closable, .miniaturizable],
                             backing: .buffered, defer: false)
            w.title = "We Eat Robots capture"
            w.identifier = NSUserInterfaceItemIdentifier("usage:window.settings")
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: SettingsView(store: store, launcher: launcher))
            w.center()
            // A window left open since before the collector answered reads again when used.
            NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: w, queue: .main) { [store] _ in
                MainActor.assumeIsolated { store.load() }
            }
            return w
        }()
        window = w
        store.load()
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
        w.orderFrontRegardless()
    }
}
