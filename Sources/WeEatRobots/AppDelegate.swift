import AppKit
import Observation
import WERCore
import WERStrip

/// One island per screen; hover to expand from the notch, a click outside to close
/// (or the pointer leaving, by a setting); the collapsed island's lanes folding away
/// as the pointer nears; three global shortcuts; a 1 Hz poll of the collector; the island
/// opening by itself for a question, a countdown or a return; the covers, the break's
/// sound, and the windows.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model: StripModel
    private var strips: [UInt32: ScreenStrip] = [:]
    /// How long the pointer rests on the notch before the island opens, and, where
    /// the pointer leaving closes it, how long it may be outside before that.
    private static let openDwell: TimeInterval = 0.3
    private static let closeGrace: TimeInterval = 0.4
    /// The open island closes when the pointer leaves it. Off (the default), it stays
    /// until a click lands outside it or Control-Option-E closes it.
    private var closesOnPointerOut: Bool { UserDefaults.standard.bool(forKey: ShellDefaults.closeOnPointerOut) }
    /// An island started from the keyboard closes by itself at this instant.
    private var closeAt: Date?
    private var foldStates: [UInt32: FoldState] = [:]
    private var unfoldTimers: [UInt32: DispatchWorkItem] = [:]
    private var dwell = HoverDwell(dwell: AppDelegate.openDwell)
    private var dwellTimer: DispatchWorkItem?
    private var closeTimer: DispatchWorkItem?
    private lazy var shortcuts = GlobalShortcuts(onAction: { [weak self] in self?.shortcut($0) },
                                                 onLengthStep: { [weak self] in self?.stepLength($0) })
    private var monitors: [Any] = []
    private var signalSources: [DispatchSourceSignal] = []
    private var timer: Timer?
    // Opening by itself.
    private var lastTrigger: IslandTrigger?
    /// A question or countdown the island stays open for, until the moment has passed.
    private var heldOpen: IslandTrigger?
    /// A return or the Day's first open: shown at the next pointer movement.
    private var waitingForActivity: IslandTrigger?
    /// The gap the island last opened for on a return (`RobotPlan.sleepingGap`).
    private var openedForGap: String?
    /// Opened without the pointer in it: it stays until the pointer has been in it, a
    /// click lands elsewhere, or this instant.
    private var awaitingEntry: Date?
    private var soundPayload: StripPayload?
    /// The target's row folds away at this instant, unless the pointer is on it (backlog 143).
    private var targetUntil: Date?
    private var overFoldStates: [UInt32: FoldState] = [:]
    private var overUnfoldTimers: [UInt32: DispatchWorkItem] = [:]
    private lazy var windows = WindowController()
    private lazy var covers = CoverController(model: model, actions: actions)
    private lazy var launcher = CollectorLauncher(paths: Paths.fromEnvironment())
    // Shell: Settings (which holds capture's state), the first run, the Dock.
    private lazy var settings = SettingsWindowController(launcher: launcher, socketPath: model.socketPath)
    private lazy var onboarding = OnboardingController(paths: Paths.fromEnvironment(), launcher: launcher, strip: model,
                                                       openIsland: { [weak self] in self?.openIsland() })
    private lazy var actions = StripActions(
        send: { [weak self] in self?.model.send($0) },
        sendThen: { [weak self] request, then in self?.model.send(request, then: then) },
        ask: { [weak self] title, initial, validate, done in self?.windows.ask(title, initial, validate, done) },
        openControl: { [weak self] in self?.showCapture() },
        openSettings: { [weak self] in self?.showSettingsPage() },
        settingsParts: { [weak self] in self?.settings.parts },
        wrapUpLeft: { UserDefaults.standard.set($0, forKey: ShellDefaults.wrapUpSeen) },
        breakKind: { UserDefaults.standard.set($0, forKey: ShellDefaults.breakCommitted) },
        started: { [weak self] in self?.intervalStarted() },
        closeIsland: { [weak self] in self?.closeIsland() },
        openIsland: { [weak self] in self?.openIsland() },
        endBreak: { [weak self] id in self?.endBreakOnCover(id) },
        continueBreak: { [weak self] id in self?.continueBreakOnCover(id) })

    init(model: StripModel) {
        self.model = model
    }

    /// Opened by the login item: read from the launch event, which is gone by the time
    /// launching finishes.
    private var launchedAtLogin = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        let event = NSAppleEventManager.shared().currentAppleEvent
        launchedAtLogin = event?.eventID == AEEventID(kAEOpenApplication)
            && event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Log.line("start pid \(getpid()) socket \(model.socketPath)")
        ShellDefaults.register()
        startUsage()
        installMainMenu()
        launcher.ensure()
        // The control window opens by itself when capture needs a decision or failed.
        withObservationTracking({ _ = launcher.state }, onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.launcherChanged() } }
        })
        rebuild(reason: "launch")
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuild(reason: "screen parameters changed") }
        }
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
            MainActor.assumeIsolated { self?.pointerMoved() }
        } as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            MainActor.assumeIsolated { self?.pointerMoved() }
            return event
        } as Any)
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            MainActor.assumeIsolated {
                UsageTracker.shared.note(.clickAway)
                self?.clickedElsewhere()
            }
        } as Any)
        // A click in one of the app's own windows is a click outside the island too.
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            let inIsland = event.window is StripPanel
            MainActor.assumeIsolated {
                UsageTracker.shared.click(event)
                if !inIsland { self?.clickedElsewhere() }
            }
            return event
        } as Any)
        // Keys typed in the app's own windows, for the usage log: which input a command
        // came from. Other apps' keys never reach a local monitor.
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let escape = event.keyCode == 53
            MainActor.assumeIsolated { UsageTracker.shared.note(escape ? .escape : .key) }
            return event
        } as Any)
        model.poll()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        shortcuts.register()
        for action in shortcuts.refused { UsageTracker.shared.shortcutRefused(Self.usageId(action)) }
        watchPreparation()
        onSignal(SIGUSR1) { $0.toggleMainScreen() }
        watchFrontmostApp()
        watchIslandForFocusReturn()
        // UI checks only: USR2 stands in for a Dock click (activation, then reopen).
        if ProcessInfo.processInfo.environment["WER_DEV_SIGNALS"] == "1" {
            onSignal(SIGUSR2) { delegate in
                NSApp.activate()
                _ = delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
            }
        }
        onboarding.showIfNew()
        onSignal(SIGTERM) { $0.stop("SIGTERM") }
        onSignal(SIGINT) { $0.stop("SIGINT") }
    }

    private func launcherChanged() {
        switch launcher.state {
        case .failed, .offerReplace: if !onboarding.isUp { showCapture() }
        default: break
        }
        withObservationTracking({ _ = launcher.state }, onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.launcherChanged() } }
        })
    }

    /// What capture needs: a page of the first run until that is over, then capture's own window.
    private func showCapture() {
        if onboarding.active { onboarding.show(at: .capture) } else { settings.show() }
    }

    // MARK: Shell (Dock, menus, reopening)

    /// A Dock click, or opening the app again while it runs, opens the island on the
    /// screen with the pointer. Capture's state lives in Settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        UsageTracker.shared.note(.dock)
        openedFromDock = true
        openIsland()
        return false
    }

    /// The app that was in front before this one. A Dock click makes this app the
    /// active one; when the island it opened closes again and none of the app's own
    /// windows is up, the keys go back to that app.
    private var previousAppPid: pid_t?
    private var openedFromDock = false

    private func watchFrontmostApp() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didDeactivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated {
                if let pid, pid != getpid() { self?.previousAppPid = pid }
            }
        }
    }

    private func watchIslandForFocusReturn() {
        withObservationTracking({ _ = model.expandedScreen }, onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.returnFocusIfIslandClosed()
                    self?.watchIslandForFocusReturn()
                }
            }
        })
    }

    private func returnFocusIfIslandClosed() {
        guard openedFromDock, model.expandedScreen == nil else { return }
        openedFromDock = false
        let ownWindowUp = NSApp.windows.contains { $0.isVisible && !($0 is NSPanel) && $0.styleMask.contains(.titled) }
        guard NSApp.isActive, !ownWindowUp, let pid = previousAppPid else { return }
        NSRunningApplication(processIdentifier: pid)?.activate()
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(menuItem("Settings…", #selector(showSettings), key: ""))
        UsageTracker.shared.dockMenu = menu
        return menu
    }

    @objc func showSettings() {
        UsageTracker.shared.menuChose("menu.settings")
        showSettingsPage()
    }

    /// Settings lies on the open island; with nothing captured yet, capture's own window opens.
    private func showSettingsPage() {
        guard model.payload?.flow != nil, !covers.isCovering else { return showCapture() }
        openIsland(stays: Self.keyboardStay)
        model.ui.page = .settings
    }
    @objc func showOnboarding() {
        UsageTracker.shared.menuChose("menu.welcome")
        onboarding.show(at: .opening)
    }

    // MARK: Usage log

    private func startUsage() {
        let usage = UsageTracker.shared
        usage.islandRect = { [weak self] in
            guard let self, let id = self.model.expandedScreen else { return nil }
            return self.strips[id]?.openRect
        }
        usage.islandHasKeys = { [weak self] in
            guard let self, let id = self.model.expandedScreen else { return false }
            return self.strips[id]?.panel.isKeyWindow ?? false
        }
        usage.start(paths: Paths.fromEnvironment(), model: model, launchedAtLogin: launchedAtLogin)
    }

    static func usageId(_ action: GlobalShortcuts.Action) -> String {
        switch action {
        case .interval: return "next_interval"
        case .island: return "island"
        case .rest: return "break"
        }
    }

    private func menuItem(_ title: String, _ action: Selector, key: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    /// The menu bar while the app is in front: Settings on ⌘, and the standard Quit,
    /// which leaves capture running (Settings holds "Stop capture and quit").
    private func installMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let app = NSMenu(title: "We Eat Robots")
        app.addItem(menuItem("Welcome to We Eat Robots", #selector(showOnboarding), key: ""))
        app.addItem(.separator())
        app.addItem(menuItem("Settings…", #selector(showSettings), key: ","))
        app.addItem(.separator())
        app.addItem(NSMenuItem(title: "Hide We Eat Robots", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"))
        app.addItem(NSMenuItem(title: "Quit We Eat Robots", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appItem.submenu = app
        main.addItem(appItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        edit.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        edit.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        edit.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editItem.submenu = edit
        main.addItem(editItem)
        let windowItem = NSMenuItem()
        let window = NSMenu(title: "Window")
        window.addItem(NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        window.addItem(NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        windowItem.submenu = window
        main.addItem(windowItem)
        NSApp.mainMenu = main
        NSApp.windowsMenu = window
    }

    func applicationWillTerminate(_ notification: Notification) {
        UsageTracker.shared.stopped(signal: false)
        covers.tearDown()
        Log.line("stop (terminate)")
    }

    /// Teardown: covers down and presentation options back before exit, so a stopped
    /// app never leaves the Mac held.
    private func stop(_ why: String) {
        UsageTracker.shared.stopped(signal: true)
        covers.tearDown()
        Log.line("stop (\(why))")
        exit(0)
    }

    private var ticks = 0

    private func tick() {
        ticks += 1
        if ticks % 2 == 0 { launcher.probe() }
        model.poll()
        covers.refresh()
        followFlow()
        onboarding.tick()
        for s in strips.values { s.refresh() }
        UsageTracker.shared.sync()
    }

    // MARK: Opening by itself

    /// Follows the payload: the sound when a break's countdown reaches zero, the
    /// island's page, and the triggers that open the island without a hover.
    private func followFlow() {
        let p = model.payload
        if BreakEnd.reachedZero(from: soundPayload, to: p),
           UserDefaults.standard.object(forKey: "breakEndSound") as? Bool ?? true {
            NSSound(named: "Glass")?.play()
            Log.line("sound: a break's countdown reached zero")
        }
        if let m = TargetPlan.reached(from: soundPayload, to: p) { targetReached(m) }
        if let id = TargetPlan.timeboxReached(from: soundPayload, to: p) {
            playTargetSound()
            Log.line("target: Timebox \(id) reached its limit")
        }
        followTargetRow(p)
        soundPayload = p
        model.ui.collapsedFace = ShellDefaults.collapsedFace
        model.ui.breakCommitted = UserDefaults.standard.bool(forKey: ShellDefaults.breakCommitted)
        model.ui.wrapUpSeen = UserDefaults.standard.object(forKey: ShellDefaults.wrapUpSeen) as? Int
        // The setup belongs to Home: any other moment takes the island back. A stop's
        // last minutes go with them, and Settings gives way to a question or a break.
        if model.ui.page == .preparation, IslandMoment(p) != .home { model.ui.leave() }
        if model.ui.page == .settings, ![.home, .running].contains(baseMoment(p)) { model.ui.page = .moment }
        if model.ui.page == .hardStop, p?.flow?.finish.ahead != true { model.ui.page = .moment }
        followSetup(p)
        if ticks % 2 == 0 { followAgentBar(p) }

        let trigger = IslandTrigger.of(p)
        if trigger != lastTrigger {
            lastTrigger = trigger
            waitingForActivity = nil
            // The first run ends on the island; Home does not open over it by itself.
            if let t = trigger, !covers.isCovering, !(t.kind == .firstOpen && onboarding.isUp),
               !([.hardStop, .softStop].contains(t.kind) && model.ui.hardStopSeen == Self.aheadKey(p?.flow?.finish)) {
                if t.waitsForActivity {
                    waitingForActivity = t
                    Log.line("island: \(t.kind) waits for activity")
                } else {
                    heldOpen = t
                    Log.line("island: opens for \(t.kind), held until it passes")
                    openIsland()
                }
            }
        }
        if let held = heldOpen, trigger != held {
            // Answered or passed. Where the pointer leaving closes the island, it
            // closes now unless the pointer is in it; otherwise it waits for a click.
            heldOpen = nil
            if closesOnPointerOut { closeIfPointerOutside() }
        }
        if let deadline = awaitingEntry, Date() > deadline {
            awaitingEntry = nil
            if closesOnPointerOut { closeIfPointerOutside() }
        }
        if let at = closeAt, Date() > at {
            closeAt = nil
            closeIfPointerOutside()
        }
    }

    /// Home's setup is loaded as Home comes up, and an offer reaches it: with the pointer
    /// off the island, the island folds so the offer stands under the notch; with the
    /// pointer on it, the offered session is picked.
    private func followSetup(_ p: StripPayload?) {
        guard let f = p?.flow, FlowIsland.setsUp(model) else { setupFor = nil; return }
        let key = "\(f.lastInterval?.id ?? 0)-\(f.lastBreak?.id ?? 0)"
        if setupFor != key {
            setupFor = key
            if model.ui.prepNewTask.isEmpty { model.ui.load(f.prep) }
        }
        guard let o = OfferPlan.shown(p), o.at != offerSeen else { return }
        offerSeen = o.at
        guard islandIsOpen, let s = model.expandedScreen.flatMap({ strips[$0] }) else { return }
        if s.isTyping { return }
        if s.keepsExpanded(at: NSEvent.mouseLocation) {
            model.ui.prepLine = o.line
            model.ui.prepKind = o.mode == .timebox ? .timebox : .interval
            model.ui.prepMinutes = max(5, (o.plannedS / 60).rounded())
        } else if heldOpen == nil {
            Log.line("island: folds for an offer")
            awaitingEntry = nil
            cancelClose()
            apply(dwell.force(expand: nil))
        }
    }
    private var setupFor: String?
    private var offerSeen: Double?

    // MARK: Skydive's bar

    /// Where the drawn notch stands on each screen while Skydive's bar has its place.
    private var aside: [UInt32: Double] = [:]

    /// Skydive's bar stands at the top center, where a screen with no notch of its own
    /// has the island: while the bar is up, the island stands left of it.
    private func followAgentBar(_ p: StripPayload?) {
        guard !islandIsOpen else { return }
        var next: [UInt32: Double] = [:]
        if p?.flow?.agent != nil {
            let bars = AgentBar.frames()
            for screen in NSScreen.screens where screen.safeAreaInsets.top == 0 {
                if let x = AgentBar.aside(bars: bars, screen: screen.frame, island: 340) { next[screen.displayID] = x }
            }
        }
        guard next != aside else { return }
        aside = next
        rebuild(reason: "Skydive's bar")
    }

    /// An interval with no box reached its target (backlog 143): a sound, and, with the
    /// island closed, its row under the notch for ten seconds. It asks nothing and takes
    /// no keyboard; the interval runs on.
    private func targetReached(_ m: TargetMoment) {
        playTargetSound()
        Log.line("target: interval \(m.interval) reached its \(Int(m.plannedS / 60)) min")
        guard model.expandedScreen == nil, !covers.isCovering else { return }
        model.ui.targetMoment = m
        targetUntil = Date().addingTimeInterval(TargetPlan.showS)
    }

    /// The sound at an interval's target or a Timebox's limit, unless Settings turned it off.
    private func playTargetSound() {
        guard UserDefaults.standard.bool(forKey: ShellDefaults.targetSound) else { return }
        let name = UserDefaults.standard.string(forKey: ShellDefaults.targetSoundName) ?? "Purr"
        NSSound(named: name)?.play()
    }

    /// The target's row folds away after its ten seconds, later while the pointer is on
    /// it, and at once when the interval ends, the island opens, or a cover comes up.
    private func followTargetRow(_ p: StripPayload?) {
        guard let m = model.ui.targetMoment else { return }
        let point = NSEvent.mouseLocation
        let onRow = strips.values.contains { $0.showsTarget && $0.compactIsland.contains(point) }
        let over = targetUntil.map { Date() > $0 } ?? true
        if !TargetPlan.holds(m, in: p) || model.expandedScreen != nil || covers.isCovering || (over && !onRow) {
            model.ui.targetMoment = nil
            targetUntil = nil
            // The pointer may rest where the row was: the island under it is click-through again.
            for s in strips.values { s.pointerMoved(point) }
        }
    }

    /// The moment the island's main view draws on the screen it is open on, or would open on.
    private func baseMoment(_ p: StripPayload?) -> IslandMoment {
        let strip = model.expandedScreen.flatMap { strips[$0] } ?? NSScreen.main.flatMap { strips[$0.displayID] } ?? strips.values.first
        return NoticePlan.base(p, fits: strip.map { NoticePlan.fits($0.info, focused: Double(WER.focused)) } ?? false)
    }

    /// Opens the island on the screen with the pointer, without a hover: the Dock
    /// icon, a question, a return. It takes no keyboard focus. It stays until a click
    /// lands elsewhere; a question holds it until it is answered. Where the pointer
    /// leaving closes the island, one opened away from the pointer also closes once
    /// the pointer has been in it and left, or after `seconds`.
    /// Which finish's last minutes were shown: a hard stop's lock, else the finish.
    static func aheadKey(_ f: Flow.Finish?) -> Double? { f?.lockAt ?? f?.at }

    func openIsland(stays seconds: TimeInterval = 20) {
        let point = NSEvent.mouseLocation
        let target = strips.values.first { $0.info.frame.contains(point) }
            ?? NSScreen.main.flatMap { strips[$0.displayID] } ?? strips.values.first
        guard let s = target else { return }
        awaitingEntry = s.keepsExpanded(at: point) ? nil : Date().addingTimeInterval(seconds)
        cancelClose()
        apply(dwell.force(expand: s.id))
    }

    // MARK: Shortcuts

    /// An island opened from the keyboard stays until the same key closes it or a
    /// click lands elsewhere.
    private static let keyboardStay: TimeInterval = 3600

    private var islandIsOpen: Bool { if case .expanded = dwell.phase { return true } else { return false } }

    private func shortcut(_ action: GlobalShortcuts.Action) {
        UsageTracker.shared.shortcut(Self.usageId(action)) { runShortcut(action) }
    }

    private func runShortcut(_ action: GlobalShortcuts.Action) {
        Log.line("shortcut: \(action.keys)")
        guard !covers.isCovering else { return }
        let flow = model.payload?.flow
        switch action {
        case .island:
            if islandIsOpen {
                // A question holds the island open until it is answered.
                guard heldOpen == nil else { return }
                awaitingEntry = nil
                cancelClose()
                apply(dwell.force(expand: nil))
            } else {
                openIsland(stays: Self.keyboardStay)
            }
        case .interval:
            // Sessions first: while the offer shows under the notch, the keys start it.
            if let offer = OfferPlan.shown(model.payload),
               ShortcutRoute.interval(offerShown: true, islandOpen: islandIsOpen) == .startOffer {
                actions.startOffer(offer, choice: OfferPlan.Choice.of(offer, kept: model.ui.offerChoice))
                return
            }
            guard let flow, IslandMoment(model.payload) == .home else {
                openIsland(stays: Self.keyboardStay)
                return
            }
            if flow.homeVariant == .done {
                // The day is stopped: the island opens on "Done for today".
                openIsland(stays: Self.keyboardStay)
            } else if islandIsOpen, FlowIsland.setsUp(model) {
                // The second press starts what the setup shows, as Return in its field does.
                actions.startPreparedSessions(model.ui, flow: flow, now: model.payload?.now ?? Date().timeIntervalSince1970,
                                              tz: model.payload?.day?.tz)
            } else {
                // The setup opens with the cursor in its field: the island takes
                // the keyboard until Start, Escape, or its close.
                openIsland(stays: Self.keyboardStay)
                model.ui.openPreparation(flow.prep)
            }
        case .rest:
            guard let flow else { return }
            switch flow.moment {
            case .home, .running, .nudge:
                // As the island's own Break: a Timebox's is committed, any other follows the lock.
                actions.restTake(commit: flow.interval?.mode == .timebox || model.ui.breakCommitted)
                openIsland(stays: 6)
            case .grace:
                actions.graceNow()
            case .presence, .finish, .recoveryBreak, .committedBreak, .lock:
                openIsland(stays: Self.keyboardStay)
            }
        }
    }

    /// An interval started from the island: the keyboard goes back to the app in front
    /// at once, and the island closes shortly unless the pointer is in it.
    private func intervalStarted() {
        for s in strips.values { s.releaseKeys() }
        awaitingEntry = nil
        closeAt = Date().addingTimeInterval(3)
    }

    private func endBreakOnCover(_ id: Int) { covers.endBreak(id) }
    private func continueBreakOnCover(_ id: Int) { covers.continueBreak(id) }

    /// Escape in the task field: the island closes, unless a question holds it.
    private func closeIsland() {
        guard heldOpen == nil, islandIsOpen else { return }
        awaitingEntry = nil
        cancelClose()
        apply(dwell.force(expand: nil))
    }

    /// Control-Option-Left and Right hold only while Preparation is open in the island.
    /// Sessions first: they hold too while the offer shows, and step its length.
    private func watchPreparation() {
        let open = model.expandedScreen != nil && FlowIsland.setsUp(model)
        let route = ShortcutRoute.length(offerShown: OfferPlan.shown(model.payload) != nil, islandOpen: model.expandedScreen != nil,
                                         preparationOpen: open, endDraft: model.ui.endDraft != nil)
        shortcuts.lengthKeys(route != .none)
        withObservationTracking({ _ = model.expandedScreen; _ = model.ui.page; _ = model.payload; _ = model.ui.endDraft }, onChange: {
            [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.watchPreparation() } }
        })
    }

    /// Steps Preparation's length to the previous or next suggested length.
    private func stepLength(_ step: GlobalShortcuts.LengthStep) {
        UsageTracker.shared.shortcut(step == .longer ? "length.longer" : "length.shorter") { runStepLength(step) }
    }

    private func runStepLength(_ step: GlobalShortcuts.LengthStep) {
        if let offer = OfferPlan.shown(model.payload),
           ShortcutRoute.length(offerShown: true, islandOpen: islandIsOpen, preparationOpen: false) == .offer {
            let c = OfferPlan.Choice.of(offer, kept: model.ui.offerChoice).stepped(offer, up: step == .longer)
            model.ui.offerChoice = c
            Log.line("shortcut: \(step.keys) offer length \(Int(c.minutes)) min")
            return
        }
        // A running interval's end is being set: the keys step its handle from stop to stop (backlog 140).
        if let i = model.payload?.flow?.interval, i.end == nil, model.ui.endDraftFor == i.id, let draft = model.ui.endDraft, islandIsOpen {
            let elapsed = max(0, Date().timeIntervalSince1970 - i.start)
            let stops = EndPlan.choices(mode: i.mode, elapsedS: elapsed, plannedS: i.plannedS, reachS: model.ui.endReach)
            let next = LengthStops.step(draft, stops: stops, up: step == .longer)
            if i.mode == .sprint, let reach = EndPlan.grown(lengthS: next, choices: stops) { model.ui.endReach = reach }
            model.ui.endDraft = i.mode == .timebox && abs(next - i.plannedS) < 0.5 ? nil : next
            Log.line("shortcut: \(step.keys) end \(Int(next / 60)) min")
            return
        }
        guard islandIsOpen, FlowIsland.setsUp(model), let presets = model.payload?.flow?.prep.presetsS else { return }
        let next = LengthStep.step(model.ui.prepMinutes * 60, presetsS: presets, up: step == .longer)
        model.ui.prepMinutes = (next / 60).rounded()
        Log.line("shortcut: \(step.keys) length \(Int(model.ui.prepMinutes)) min")
    }

    /// The island stays open whatever the pointer does: it closes on a click, a
    /// question is up, it was opened away from the pointer, or the task field is
    /// being typed in.
    private func staysOpen(_ s: ScreenStrip) -> Bool {
        !closesOnPointerOut || heldOpen != nil || awaitingEntry != nil || s.isTyping
    }

    private func closeIfPointerOutside() {
        guard heldOpen == nil, case .expanded(let id) = dwell.phase, let s = strips[id] else { return }
        if !s.keepsExpanded(at: NSEvent.mouseLocation), !s.isTyping { apply(dwell.exited(screen: id)) }
    }

    /// The pointer left the open island: it closes after a short pause, and stays if
    /// the pointer is back by then, so brushing its edge never shuts it.
    private func closeSoon(_ id: UInt32) {
        guard closeTimer == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.closeTimer = nil
                guard let s = self.strips[id], !s.keepsExpanded(at: NSEvent.mouseLocation), !self.staysOpen(s) else { return }
                UsageTracker.shared.note(.pointerOut)
                self.apply(self.dwell.exited(screen: id))
            }
        }
        closeTimer = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.closeGrace, execute: item)
    }

    private func cancelClose() {
        closeTimer?.cancel()
        closeTimer = nil
    }

    /// A click outside the island closes it, unless a question holds it open.
    private func clickedElsewhere() {
        guard heldOpen == nil, case .expanded(let id) = dwell.phase, let s = strips[id] else { return }
        if !s.keepsExpanded(at: NSEvent.mouseLocation) {
            awaitingEntry = nil
            cancelClose()
            apply(dwell.exited(screen: id))
        }
    }

    private func rebuild(reason: String) {
        for s in strips.values { s.close() }
        strips.removeAll()
        model.expandedScreen = nil
        model.foldedScreens.removeAll()
        unfoldTimers.values.forEach { $0.cancel() }
        unfoldTimers.removeAll()
        foldStates.removeAll()
        model.overFoldedScreens.removeAll()
        overUnfoldTimers.values.forEach { $0.cancel() }
        overUnfoldTimers.removeAll()
        overFoldStates.removeAll()
        closeAt = nil
        awaitingEntry = nil
        // A question in progress opens again on the rebuilt islands.
        lastTrigger = nil
        heldOpen = nil
        dwell = HoverDwell(dwell: Self.openDwell)
        dwellTimer?.cancel()
        cancelClose()
        for screen in NSScreen.screens {
            let s = ScreenStrip(screen: screen, aside: aside[screen.displayID], model: model, actions: actions) { [weak self] id in self?.trackingExited(id) }
            strips[s.id] = s
            Log.line("screen \(s.id): notch \(screen.safeAreaInsets.top > 0 ? "real" : "virtual"), island \(s.compactIsland)")
        }
        Log.line("islands rebuilt (\(reason)): \(strips.count) screen(s)")
        if covers.isCovering { covers.tearDown(); covers.refresh() }
    }

    // MARK: Hover

    private func pointerMoved() {
        let point = NSEvent.mouseLocation
        // The pointer moved, so the user is here: show what waited for their return.
        if let t = waitingForActivity {
            waitingForActivity = nil
            if !covers.isCovering {
                Log.line("island: opens for \(t.kind) on activity")
                if t.kind == .hardStop || t.kind == .softStop {
                    model.ui.page = .hardStop
                    model.ui.hardStopSeen = Self.aheadKey(model.payload?.flow?.finish)
                }
                openIsland()
            }
        }
        // Back from a gap while the robot sleeps: the island opens at once, and the
        // presence question fills it as soon as the collector sees the return.
        if let gap = RobotPlan.sleepingGap(model.payload?.flow), gap != openedForGap,
           !islandIsOpen, !covers.isCovering {
            openedForGap = gap
            Log.line("island: opens on the return from a gap")
            openIsland()
        }
        for s in strips.values {
            s.pointerMoved(point)
            var state = foldStates[s.id] ?? FoldState(hold: 0.5)
            let action = state.pointer(inZone: s.inApproachZone(point))
            foldStates[s.id] = state
            applyFold(action, screen: s.id)
            // The line past its target pulls back the same way (backlog 111).
            var over = overFoldStates[s.id] ?? FoldState(hold: 0.5)
            let overAction = over.pointer(inZone: s.inOverZone(point))
            overFoldStates[s.id] = over
            applyOverFold(overAction, screen: s.id)
        }
        if case .expanded(let id) = dwell.phase, let s = strips[id] {
            if s.keepsExpanded(at: point) {
                awaitingEntry = nil
                cancelClose()
            } else if !staysOpen(s) {
                closeSoon(id)
            }
            return
        }
        let zone = strips.values.first { $0.hotZone.contains(point) }?.id
        apply(dwell.moved(zone: zone, at: ProcessInfo.processInfo.systemUptime))
    }

    private func trackingExited(_ id: UInt32) {
        if let s = strips[id], s.keepsExpanded(at: NSEvent.mouseLocation) || staysOpen(s) { return }
        closeSoon(id)
    }

    private func apply(_ action: HoverDwell.Action) {
        switch action {
        case .none: break
        case .cancelTimer:
            dwellTimer?.cancel()
            dwellTimer = nil
            UsageTracker.shared.hoverEnded(unfolded: false)
        case .startTimer(let delay):
            UsageTracker.shared.hoverBegan()
            dwellTimer?.cancel()
            let item = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let zone = self.strips.values.first { $0.hotZone.contains(NSEvent.mouseLocation) }?.id
                    self.apply(self.dwell.timerFired(zone: zone, at: ProcessInfo.processInfo.systemUptime))
                }
            }
            dwellTimer = item
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        case .expand(let id):
            guard let s = strips[id] else { return }
            for other in strips.values where other.id != id && other.isExpanded { other.collapse() }
            model.expandedScreen = id
            s.expand()
            UsageTracker.shared.hoverEnded(unfolded: true)
            UsageTracker.shared.sync()
            // "Start of the day" stays until Tim dismisses it, starts an interval, or takes
            // a break (backlog 097): opening the island no longer ends it.
        case .collapse(let id):
            strips[id]?.collapse()
            if model.expandedScreen == id { model.expandedScreen = nil }
            awaitingEntry = nil
            closeAt = nil
            model.ui.reset()
            if model.ui.page == .hardStop { model.ui.page = .moment }
            setupFor = nil
            UsageTracker.shared.sync()
            Log.line("island: closed")
        }
    }

    /// The collapsed island's lanes fold as the pointer nears and come back once it
    /// has been away for the hold.
    private func applyFold(_ action: FoldState.Action, screen id: UInt32) {
        switch action {
        case .none: break
        case .fold: model.foldedScreens.insert(id)
        case .scheduleUnfold(let hold):
            unfoldTimers[id]?.cancel()
            let item = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, var state = self.foldStates[id] else { return }
                    let a = state.holdElapsed()
                    self.foldStates[id] = state
                    self.applyFold(a, screen: id)
                }
            }
            unfoldTimers[id] = item
            DispatchQueue.main.asyncAfter(deadline: .now() + hold, execute: item)
        case .cancelUnfold:
            unfoldTimers[id]?.cancel()
            unfoldTimers[id] = nil
        case .unfold:
            unfoldTimers[id]?.cancel()
            unfoldTimers[id] = nil
            model.foldedScreens.remove(id)
        }
    }

    /// The line past its target pulls back at once as the pointer nears and comes out
    /// again once it has been away for the hold.
    private func applyOverFold(_ action: FoldState.Action, screen id: UInt32) {
        switch action {
        case .none: break
        case .fold: model.overFoldedScreens.insert(id)
        case .scheduleUnfold(let hold):
            overUnfoldTimers[id]?.cancel()
            let item = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, var state = self.overFoldStates[id] else { return }
                    let a = state.holdElapsed()
                    self.overFoldStates[id] = state
                    self.applyOverFold(a, screen: id)
                }
            }
            overUnfoldTimers[id] = item
            DispatchQueue.main.asyncAfter(deadline: .now() + hold, execute: item)
        case .cancelUnfold:
            overUnfoldTimers[id]?.cancel()
            overUnfoldTimers[id] = nil
        case .unfold:
            overUnfoldTimers[id]?.cancel()
            overUnfoldTimers[id] = nil
            model.overFoldedScreens.remove(id)
        }
    }

    /// USR1: expand or collapse the main screen's island without a pointer (UI checks).
    private func toggleMainScreen() {
        guard let main = NSScreen.main?.displayID, strips[main] != nil else { return }
        if strips[main]?.isExpanded == true {
            awaitingEntry = nil
            cancelClose()
            apply(dwell.force(expand: nil))
        } else {
            openIsland()
        }
    }

    private func onSignal(_ number: Int32, _ handler: @escaping @MainActor (AppDelegate) -> Void) {
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                handler(self)
            }
        }
        source.resume()
        signalSources.append(source)
    }
}
