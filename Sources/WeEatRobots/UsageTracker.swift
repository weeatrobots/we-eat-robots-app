import AppKit
import WERCore
import WERStrip

/// The app's side of the usage log (backlog 089): it turns clicks, shortcuts, hovers,
/// commands and what is on screen into the events of `WERCore.UsageEvent` and
/// writes them to `usage/` beside the store. It reads WER's own windows and island
/// only, and never keeps a label, a name or typed text: a control is written by its
/// registry id or as `unlisted`.
///
/// Silent unless `start` ran: stills, checks and the sample player never record.
/// Settings turns it off (`usageLog`); `WER_USAGE=off` keeps it off for a run.
@MainActor
final class UsageTracker {
    static let shared = UsageTracker()
    static let defaultsKey = "usageLog"

    private(set) var isOn = false
    private var started = false
    private var log: UsageLog?
    private var dir: URL?
    private var context = UsageContext(run: UUID().uuidString.lowercased(), version: "dev", build: "dev", moment: "waiting")
    private weak var model: StripModel?

    /// The open island's rectangle and whether it has the keys, from the app delegate.
    var islandRect: () -> NSRect? = { nil }
    var islandHasKeys: () -> Bool = { false }

    // MARK: Inputs

    enum Input: String { case click, clickAway = "click_away", key, escape, shortcut, hover, menu, dock, pointerOut = "pointer_out" }
    private var lastInput: (input: Input, at: TimeInterval)?
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func note(_ input: Input) { lastInput = (input, now) }

    private func recent(within s: TimeInterval = 1) -> Input? {
        guard let l = lastInput, now - l.at <= s else { return nil }
        return l.input
    }

    // MARK: Start and stop

    /// Opens the log beside the store, prunes old days and records the start.
    func start(paths: Paths, model: StripModel, launchedAtLogin: Bool) {
        self.model = model
        let env = ProcessInfo.processInfo.environment
        guard !started, env["WER_USAGE"] != "off", env["WER_ISLAND_SAMPLES"]?.isEmpty ?? true else { return }
        started = true
        UserDefaults.standard.register(defaults: [Self.defaultsKey: true])
        let info = Bundle.main.infoDictionary
        context.version = (info?["CFBundleShortVersionString"] as? String) ?? "dev"
        context.build = ((info?["CFBundleVersion"] as? String) ?? "dev").lowercased()
        let dir = paths.base.appendingPathComponent("usage")
        self.dir = dir
        log = UsageLog(sinks: [LocalFileSink(dir: dir)])
        settingValues = Self.readSettings()
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { UsageTracker.shared.defaultsChanged() }
        }
        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { n in
            let menu = (n.object as AnyObject?).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                let isDock = menu != nil && menu == UsageTracker.shared.dockMenu.map(ObjectIdentifier.init)
                UsageTracker.shared.menuTracking(isDock ? "menu.dock" : "menu.app")
            }
        }
        NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { UsageTracker.shared.menuTracking(nil) }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil,
                                                          queue: .main) { _ in
            MainActor.assumeIsolated { UsageTracker.shared.poweringOff = true }
        }
        guard UserDefaults.standard.bool(forKey: Self.defaultsKey) else {
            Log.line("usage: log off in Settings")
            return
        }
        turnOn(paused: false, launchedAtLogin: launchedAtLogin)
    }

    private func turnOn(paused: Bool, launchedAtLogin: Bool = false) {
        guard let dir else { return }
        isOn = true
        visible = [:]
        lastSync = now
        let deleted = UsageLog.prune(dir)
        if paused {
            write(.usagePaused, ["on": true])
            return
        }
        let last = UsageLog.lastRecord(in: dir)
        let how: String = launchedAtLogin ? "login"
            : (last.map { ($0["event"] as? String) != UsageEvent.appStopped.rawValue
                && ($0["event"] as? String) != UsageEvent.usagePaused.rawValue } ?? false) ? "after_crash" : "user"
        let v = ProcessInfo.processInfo.operatingSystemVersion
        write(.appStarted, ["how": .id(how), "os": .id("\(v.majorVersion).\(v.minorVersion)"), "screens": .int(NSScreen.screens.count)])
        Log.line("usage: logging to \(dir.path) (run \(context.run.prefix(8)))" + (deleted.isEmpty ? "" : ", \(deleted.count) old day(s) deleted"))
    }

    private var poweringOff = false

    /// The app is stopping: what is on screen closes, then the stop.
    func stopped(signal: Bool) {
        guard isOn else { return }
        for id in visible.keys.sorted() { hide(id, via: "app") }
        write(.appStopped, ["how": .id(signal ? "signal" : poweringOff ? "shutdown" : "quit")])
    }

    // MARK: Writing

    private func write(_ event: UsageEvent, _ props: [String: UsageValue]) {
        guard isOn, let log else { return }
        context.moment = Self.snake(String(describing: IslandMoment(model?.payload)))
        log.append(event, props, context: context)
    }

    static func snake(_ s: String) -> String {
        s.unicodeScalars.reduce(into: "") { out, c in
            if CharacterSet.uppercaseLetters.contains(c) { out += "_" + String(c).lowercased() } else { out.unicodeScalars.append(c) }
        }
    }

    // MARK: Surfaces

    private struct Shown {
        var since: TimeInterval
        var via: String
        var pointerS = 0.0
        var keyS = 0.0
    }

    private struct Probe {
        var pointer = false
        var keys = false
    }

    private var visible: [String: Shown] = [:]
    private var lastSync: TimeInterval = 0
    private var openMenu: String?
    weak var dockMenu: NSMenu?

    private func menuTracking(_ id: String?) {
        if let id {
            note(.menu)
            lastMenu = id
        }
        openMenu = id
        sync()
    }

    /// The surface a window belongs to, or nil for one the log does not follow.
    func surface(of window: NSWindow?) -> String? {
        guard let w = window else { return nil }
        if w is StripPanel { return islandSurface() }
        if w is CoverWindow || w is RecoveryCoverPanel {
            return IslandMoment(model?.payload) == .lock ? "cover.lock" : "cover.rest"
        }
        if w is KeyPanel { return "window.prompt" }
        if let raw = w.identifier?.rawValue, raw.hasPrefix("usage:") { return String(raw.dropFirst(6)) }
        return nil
    }

    private func islandSurface() -> String {
        UsageRegistry.islandSurface(moment: String(describing: IslandMoment(model?.payload)),
                                    page: String(describing: model?.ui.page ?? .moment))
    }

    private func probes() -> [String: Probe] {
        var out: [String: Probe] = [:]
        let mouse = NSEvent.mouseLocation
        if let model, model.expandedScreen != nil {
            out[islandSurface()] = Probe(pointer: islandRect()?.contains(mouse) ?? false, keys: islandHasKeys())
        } else if OfferPlan.shown(model?.payload) != nil {
            out["island.offer"] = Probe()
        }
        for w in NSApp.windows where w.isVisible && !(w is StripPanel) {
            guard let id = surface(of: w) else { continue }
            var p = out[id] ?? Probe()
            p.pointer = p.pointer || NSMouseInRect(mouse, w.frame, false)
            p.keys = p.keys || w.isKeyWindow
            out[id] = p
        }
        if let openMenu { out[openMenu] = Probe(pointer: true, keys: true) }
        return out
    }

    /// Follows what is on screen: time with the pointer and the keys, surfaces shown and
    /// hidden, the island's question, and the collector's problem. Called once a second
    /// and right after the island opens or closes.
    func sync() {
        guard isOn else { return }
        let t = now
        let dt = max(0, min(5, t - lastSync))
        lastSync = t
        let current = probes()
        for (id, p) in current where visible[id] != nil {
            if p.pointer { visible[id]!.pointerS += dt }
            if p.keys { visible[id]!.keyS += dt }
        }
        for id in visible.keys.sorted() where current[id] == nil { hide(id, via: hiddenVia()) }
        for id in current.keys.sorted() where visible[id] == nil {
            let via = shownVia()
            visible[id] = Shown(since: t, via: via)
            write(.surfaceShown, ["surface": .id(id), "via": .id(via)])
        }
        followAsk()
        followProblem()
    }

    private func hide(_ id: String, via: String) {
        guard let s = visible.removeValue(forKey: id) else { return }
        write(.surfaceHidden, ["surface": .id(id), "via": .id(via), "opened": .id(s.via), "shown_s": .number(now - s.since),
                               "pointer_s": .number(s.pointerS), "key_s": .number(s.keyS)])
    }

    private func shownVia() -> String {
        switch recent() {
        case .click: return "click"
        case .shortcut: return "shortcut"
        case .menu: return "menu"
        case .dock: return "dock"
        case .hover: return "hover"
        case .key, .escape: return "key"
        case .clickAway, .pointerOut, nil: return "app"
        }
    }

    private func hiddenVia() -> String {
        switch recent() {
        case .click: return "control"
        case .clickAway: return "click_away"
        case .escape: return "escape"
        case .shortcut: return "shortcut"
        case .pointerOut: return "pointer_out"
        case .key: return "key"
        case .menu: return "menu"
        case .dock, .hover, nil: return "app"
        }
    }

    // MARK: Hover

    private var hoverSince: TimeInterval?

    /// The pointer came to rest on the notch: the dwell timer runs.
    func hoverBegan() { if hoverSince == nil { hoverSince = now } }

    /// The dwell ended: the island unfolded, or the pointer left first.
    func hoverEnded(unfolded: Bool) {
        guard let since = hoverSince else { return }
        hoverSince = nil
        if unfolded { note(.hover) }
        write(.islandHover, ["unfolded": .bool(unfolded), "stayed_ms": .int(Int((now - since) * 1000))])
    }

    // MARK: Clicks and commands

    private struct Pending {
        var click: UsageClickRule.Click
        var at: TimeInterval
        var signature: String
        var command: String?
    }

    private var pending: Pending?
    private var recentClicks: [(x: Double, y: Double, t: TimeInterval)] = []

    private static let actionableRoles: Set<NSAccessibility.Role> = [
        .button, .checkBox, .radioButton, .popUpButton, .menuButton, .textField, .textArea, .slider, .link,
        .disclosureTriangle, .incrementor, .comboBox, .menuItem, .menuBarItem, .colorWell, NSAccessibility.Role(rawValue: "AXDateTimeArea"),
    ]

    /// A mouse-down in one of the app's own windows. Outside WER the app sees nothing.
    func click(_ event: NSEvent) {
        note(.click)
        guard isOn, let window = event.window, let surface = surface(of: window) else { return }
        if let p = pending { resolve(p) }
        let point = window.convertPoint(toScreen: event.locationInWindow)
        let t = now
        let hit = Self.element(in: window, at: point)
        let frame = surface.hasPrefix("island.") ? (islandRect() ?? window.frame) : window.frame
        recentClicks.removeAll { t - $0.t > UsageClickRule.repeatTime }
        var click = UsageClickRule.Click(
            surface: surface,
            x: UsageClickRule.tenth(point.x - frame.minX, of: frame.width),
            y: UsageClickRule.tenth(frame.maxY - point.y, of: frame.height),
            role: hit.role, actionable: hit.actionable, control: hit.control,
            repeats: UsageClickRule.repeats(at: (point.x, point.y), time: t, earlier: recentClicks))
        recentClicks.append((point.x, point.y, t))
        if !hit.actionable { click.near = Self.nearest(in: window, around: point) }
        let p = Pending(click: click, at: t, signature: signature())
        pending = p
        DispatchQueue.main.asyncAfter(deadline: .now() + UsageClickRule.window) {
            MainActor.assumeIsolated {
                if let current = UsageTracker.shared.pending, current.at == p.at { UsageTracker.shared.resolve(current) }
            }
        }
    }

    private func resolve(_ p: Pending) {
        pending = nil
        let (event, props) = UsageClickRule.resolve(p.click, command: p.command, changed: signature() != p.signature)
        write(event, props)
        sync()
    }

    /// What a click can change without a command: the island's page and form, and the
    /// surfaces on screen. Compared in memory only, never written.
    private func signature() -> String {
        var parts = probes().keys.sorted()
        if let ui = model?.ui { parts += Mirror(reflecting: ui).children.map { "\($0.label ?? ""):\($0.value)" } }
        return parts.joined(separator: "|")
    }

    private struct Hit {
        var role: String?
        var actionable = false
        var control: String?
    }

    /// The accessibility element under a point in one of the app's windows, and the first
    /// actionable one among it and its parents.
    private static func element(in window: NSWindow, at point: NSPoint) -> Hit {
        var node: AnyObject? = window.accessibilityHitTest(point) as AnyObject?
        let role = node.flatMap(roleId)
        for _ in 0..<6 {
            guard let n = node else { break }
            if let r = n.accessibilityRole?() ?? nil, actionableRoles.contains(r) {
                let label = (n.accessibilityLabel?() ?? nil) ?? (n.accessibilityTitle?() ?? nil)
                let id = UsageRegistry.control(identifier: n.accessibilityIdentifier?(), label: label)
                return Hit(role: roleId(n), actionable: true, control: id)
            }
            if n === window { break }
            node = (n.accessibilityParent?() ?? nil) as AnyObject?
        }
        return Hit(role: role)
    }

    private static func roleId(_ e: AnyObject) -> String? {
        guard let r = (e.accessibilityRole?() ?? nil)?.rawValue else { return nil }
        let id = (r.hasPrefix("AX") ? String(r.dropFirst(2)) : r).lowercased()
        return UsageValue.isIdShaped(id) ? id : nil
    }

    /// The nearest control within 24 points of a click on nothing.
    private static func nearest(in window: NSWindow, around p: NSPoint) -> String? {
        for d in [12.0, UsageClickRule.nearDistance] {
            for (dx, dy) in [(1.0, 0.0), (-1, 0), (0, 1), (0, -1), (0.7, 0.7), (-0.7, 0.7), (0.7, -0.7), (-0.7, -0.7)] {
                let hit = element(in: window, at: NSPoint(x: p.x + dx * d, y: p.y + dy * d))
                if hit.actionable { return hit.control ?? "unlisted" }
            }
        }
        return nil
    }

    private var shortcutCommand: String?
    private var inShortcut = false

    /// A command on its way to the collector: it answers the click before it, is what a
    /// shortcut did, or (after a key in a WER window) a control used from the keyboard.
    /// The app's own housekeeping commands are not recorded.
    func command(_ request: [String: Any]) {
        guard isOn, let id = UsageRegistry.command(request) else { return }
        if ask != nil, askAnswer == nil { askAnswer = id }
        if inShortcut {
            if shortcutCommand == nil { shortcutCommand = id }
        } else if pending != nil {
            if pending?.command == nil { pending?.command = id }
        } else if let input = recent(), input == .key || input == .escape {
            write(.controlUsed, ["surface": .id(frontSurface() ?? "unknown"), "control": "keyboard", "input": "key",
                                 "command": .id(id)])
        }
    }

    private func frontSurface() -> String? {
        if let model, model.expandedScreen != nil { return islandSurface() }
        return surface(of: NSApp.keyWindow)
    }

    // MARK: Shortcuts

    /// Runs a shortcut's handler and records what it did: a command, the island or
    /// Preparation opening or closing, or nothing.
    func shortcut(_ id: String, _ handler: () -> Void) {
        note(.shortcut)
        guard isOn else { return handler() }
        let before = signature()
        let wasOpen = model?.expandedScreen != nil
        let setupBefore = model?.ui.prepFocus ?? 0
        inShortcut = true
        shortcutCommand = nil
        handler()
        inShortcut = false
        let isOpen = model?.expandedScreen != nil
        let preparation = (model?.ui.prepFocus ?? 0) > setupBefore
        let did: String
        if let c = shortcutCommand { did = c }
        else if !wasOpen && isOpen { did = preparation ? "prepare.open" : "island.open" }
        else if wasOpen && !isOpen { did = "island.close" }
        else if preparation { did = "prepare.open" }
        else if signature() != before { did = "changed" }
        else { did = "nothing" }
        write(.shortcutUsed, ["shortcut": .id(id), "did": .id(did)])
        sync()
    }

    func shortcutRefused(_ id: String) { write(.shortcutRefused, ["shortcut": .id(id)]) }

    // MARK: Menus

    private var lastMenu = "menu.app"

    /// A menu item was chosen: the menu it was in is the surface.
    func menuChose(_ control: String) {
        write(.controlUsed, ["surface": .id(lastMenu), "control": .id(control), "input": "menu"])
    }

    // MARK: Fields

    /// The task field started an interval, from its rows as they stood.
    func fieldCommitted(rows: [TaskSearch.Row], ui: IslandUI, field: String) {
        let empty = ui.prepNewTask.trimmingCharacters(in: .whitespaces).isEmpty
        let row = rows.indices.contains(ui.prepMatch) ? rows[ui.prepMatch] : rows.first
        var picked = false
        if let row, case .new = row.target {} else if row != nil { picked = true }
        fieldCommitted(field, empty: empty, picked: picked, position: rows.indices.contains(ui.prepMatch) ? ui.prepMatch : 0)
    }

    /// The task field started an interval: empty, or a row of its matches picked, or a
    /// new name typed. Never the text.
    func fieldCommitted(_ field: String, empty: Bool, picked: Bool, position: Int) {
        var p: [String: UsageValue] = ["field": .id(field), "empty": .bool(empty)]
        if !empty {
            p["how"] = .id(picked ? "picked" : "typed")
            p["position"] = .int(position)
        }
        write(.fieldCommitted, p)
    }

    // MARK: The island's questions

    private var ask: (kind: String, id: String, since: TimeInterval)?
    private var askAnswer: String?

    private func followAsk() {
        // Questions only: what waits for Tim's return (back from a break, the start of
        // the day, a hard stop's warning) is a notice, not a question.
        let trigger = IslandTrigger.of(model?.payload).flatMap { $0.holdsOpen ? $0 : nil }
        let key = trigger.map { (Self.snake(String(describing: $0.kind)), $0.id) }
        if let a = ask, key?.0 != a.kind || key?.1 != a.id {
            let how: String
            if let answer = askAnswer {
                how = answer.hasSuffix("dismiss") || answer == "offer.dismiss" ? "dismissed" : "answered"
            } else {
                how = recent(within: 2) == .escape ? "dismissed" : "expired"
            }
            var p: [String: UsageValue] = ["ask": .id(a.kind), "how": .id(how), "waited_s": .number(now - a.since)]
            if let answer = askAnswer { p["answer"] = .id(answer) }
            write(.askClosed, p)
            ask = nil
            askAnswer = nil
        }
        if ask == nil, let key { ask = (key.0, key.1, now) }
    }

    // MARK: Problems

    private var problem: String?

    private func followProblem() {
        let current = model?.problem
        defer { problem = current }
        guard let current, current != problem else { return }
        let code = current.hasPrefix("collector reply unreadable") ? "collector_unreadable"
            : current.hasPrefix("collector") ? "collector_unreachable" : "command_refused"
        if code == "collector_unreachable", problem?.hasPrefix("collector") == true { return }
        write(.appProblem, ["code": .id(code)])
    }

    // MARK: Settings

    /// The island's switches kept in the app's defaults, by their setting ids.
    private static let defaultsSettings: [(key: String, id: String)] = [
        (ShellDefaults.closeOnPointerOut, "close_on_pointer_out"),
        (ShellDefaults.askBeforeDone, "ask_before_done"),
        (ShellDefaults.breakEndSound, "break_end_sound"),
        (ShellDefaults.targetSound, "target_sound"),
    ]
    private var settingValues: [String: Bool] = [:]
    /// What stands beside the notch: a setting of three values, recorded by its name.
    private var faceValue = ShellDefaults.collapsedFace
    private var usageWanted: Bool?

    private static func readSettings() -> [String: Bool] {
        Dictionary(uniqueKeysWithValues: defaultsSettings.map { ($0.key, UserDefaults.standard.bool(forKey: $0.key)) })
    }

    private func defaultsChanged() {
        let wanted = UserDefaults.standard.bool(forKey: Self.defaultsKey)
        if usageWanted == nil { usageWanted = isOn }
        if wanted != usageWanted {
            usageWanted = wanted
            if wanted { turnOn(paused: true) } else {
                write(.usagePaused, ["on": false])
                for id in visible.keys { visible[id] = nil }
                isOn = false
                Log.line("usage: log turned off")
            }
        }
        let values = Self.readSettings()
        for s in Self.defaultsSettings where values[s.key] != settingValues[s.key] {
            write(.settingChanged, ["setting": .id(s.id), "value": .bool(values[s.key] ?? false)])
        }
        settingValues = values
        let face = ShellDefaults.collapsedFace
        if face != faceValue {
            faceValue = face
            write(.settingChanged, ["setting": .id("collapsed_face"), "value": .id(face.rawValue)])
        }
    }

    /// A setting the collector keeps, or the login item: switches and numbers keep their
    /// value; anything else (a time, a name) is recorded as changed only.
    func setting(_ key: String, _ value: Any) {
        var p: [String: UsageValue] = ["setting": .id(key)]
        if let b = value as? Bool { p["value"] = .bool(b) }
        else if let i = value as? Int { p["value"] = .int(i) }
        else if let d = value as? Double { p["value"] = .number(d) }
        write(.settingChanged, p)
    }
}
