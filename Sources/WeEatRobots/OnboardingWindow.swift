import AppKit
import Observation
import WERCore
import WERStrip
import SwiftUI

/// The first run's state: the page, what is known about capture, and the finish as
/// picked so far. What any of it means is decided in `WERStrip`; this reads the files
/// and the socket, and sends what the person chose.
@MainActor
@Observable
final class OnboardingModel {
    var step: OnboardingStep = .opening
    /// Capture as last read. The collector's part is the launcher's own state while there is one.
    private(set) var facts: CaptureFacts
    /// The config folders ticked for capture, before there is a scope.
    var ticked: Set<String>
    var finish = UsualFinish(kind: "soft", time: "18:00")
    /// When the Day starts (`HH:MM`), from the settings.
    private(set) var release = "06:00"
    /// Why the last button did nothing; shown on its page.
    private(set) var problem: String?
    /// The command just copied.
    private(set) var copied: String?
    private(set) var busy = false
    /// The Day as the island shows it.
    var flow: Flow? { strip?.payload?.flow ?? sampleFlow }

    let home: URL
    var close: () -> Void = {}
    var openIsland: () -> Void = {}

    private let paths: Paths
    private let launcher: CollectorLauncher?
    private let strip: StripModel?
    private var sampleFlow: Flow?
    private let queue = DispatchQueue(label: "we-eat-robots.onboarding")
    private var reading = false
    private var settingsRead = false
    private var finishTouched = false

    init(paths: Paths, home: URL, launcher: CollectorLauncher, strip: StripModel) {
        self.paths = paths; self.home = home; self.launcher = launcher; self.strip = strip
        let found = ClaudeSetup.profiles(home: home)
        facts = CaptureFacts(scope: Scope.read(paths.scope), found: found, collector: .checking)
        ticked = Set(found.prefix(1))
    }

    /// A still's state: nothing is read or sent.
    init(step: OnboardingStep, facts: CaptureFacts, home: URL, flow: Flow? = nil) {
        self.step = step; self.facts = facts; self.home = home
        paths = Paths(base: home); launcher = nil; strip = nil; sampleFlow = flow
        ticked = Set(facts.found.prefix(1))
    }

    var checklist: CaptureChecklist {
        var f = facts
        if let launcher {
            switch launcher.state {
            case .checking: f.collector = .checking
            case .running: f.collector = .running
            case .offerReplace: f.collector = .otherBuild
            case .failed(let why): f.collector = .failed(why)
            }
        }
        return CaptureChecklist(f)
    }

    /// The length the first interval gets: the one the island's setup would offer.
    var minutes: Int { max(5, Int(((flow?.prep.plannedS ?? 1500) / 60).rounded())) }

    /// What the picked finish does today; nil when it starts tomorrow, or today has its own.
    func finishToday(now: Double) -> (mode: String, time: String?)? {
        let tz = (strip?.payload?.day?.tz).flatMap(TimeZone.init(identifier:)) ?? .current
        return finish.today(flow?.finish, now: now, tzOffset: Double(tz.secondsFromGMT(for: Date(timeIntervalSince1970: now))), release: release)
    }

    // MARK: Reading

    /// Reads the scope, the plugin, and the sessions the collector has seen. Once a second while the window is up.
    func refresh() {
        guard let launcher, !reading else { return }
        reading = true
        let paths = paths, home = home
        let running = if case .running = launcher.state { true } else { false }
        let wantsSettings = running && !settingsRead
        queue.async {
            let scope = Scope.read(paths.scope)
            let found = ClaudeSetup.profiles(home: home)
            var plugins: [String: ClaudeSetup.PluginState] = [:]
            if case .folders(let dirs) = scope { for d in dirs { plugins[d] = ClaudeSetup.plugin(in: d) } }
            let status = running ? Self.reply(paths, ["cmd": "status"]).flatMap(SessionsSeen.init(status:)) : nil
            let settings = wantsSettings ? Self.reply(paths, ["cmd": "settings", "action": "get"]) : nil
            let kind = settings.flatMap { ShellSettings.value(ShellSettings.kindKey, in: $0) as? String }
            let time = settings.flatMap { ShellSettings.value(ShellSettings.finishKey, in: $0) as? String }
            let release = settings.flatMap { ShellSettings.value(ShellSettings.releaseKey, in: $0) as? String }
            let read = CaptureFacts(scope: scope, found: found, collector: .checking, plugins: plugins, seen: status)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.reading = false
                    if self.facts != read { self.facts = read }
                    guard let kind, let time else { return }
                    self.settingsRead = true
                    if let release { self.release = release }
                    if !self.finishTouched { self.finish = UsualFinish(kind: kind, time: time) }
                }
            }
        }
    }

    nonisolated private static func reply(_ paths: Paths, _ request: [String: Any]) -> [String: Any]? {
        (try? StripModel.request(paths.socket.path, request)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    // MARK: The buttons

    func go(_ to: OnboardingStep?) {
        guard let to else { return }
        problem = nil
        copied = nil
        step = to
    }

    func tick(_ folder: String) {
        if ticked.contains(folder) { ticked.remove(folder) } else { ticked.insert(folder) }
    }

    /// Allow: writes the first scope, with the ticked folders, and starts the collector.
    func allow() {
        do {
            try Scope.writeFirst(configDirs: facts.found.filter(ticked.contains), to: paths.scope)
            problem = nil
            facts.scope = Scope.read(paths.scope)
            launcher?.ensure()
        } catch {
            problem = "Not saved: \(error)"
        }
        refresh()
    }

    func startCapture() { launcher?.ensure() }

    func replaceCollector() {
        if case .offerReplace(let v) = launcher?.state { launcher?.ensure(replace: v) }
    }

    func copy(_ command: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        copied = command
    }

    func pick(kind: String) { finishTouched = true; finish.kind = kind }
    func pick(time: String) { finishTouched = true; finish.time = time }

    /// Set finish: every day from the settings, and today where it still can.
    func setFinish() {
        for s in finish.settings { UsageTracker.shared.setting(s.key, s.value) }
        var requests: [[String: Any]] = finish.settings.map { ["cmd": "settings", "action": "set", "key": $0.key, "value": $0.value] }
        if let today = finishToday(now: Date().timeIntervalSince1970) {
            var r: [String: Any] = ["cmd": "stop", "action": "set", "mode": today.mode]
            if let t = today.time { r["finish"] = t }
            requests.append(r)
        }
        send(requests) { $0.go(.interval) }
    }

    /// Start: the first interval, on the first session worked in, and the island that shows it.
    func start() {
        send([["cmd": "interval", "action": "start", "mode": "sprint", "minutes": Double(minutes)]]) {
            $0.close()
            $0.openIsland()
        }
    }

    /// Sends the requests in order, stopping at the first the collector refuses.
    private func send(_ requests: [[String: Any]], then: @escaping @MainActor @Sendable (OnboardingModel) -> Void) {
        guard strip != nil, !busy else { return }
        busy = true
        problem = nil
        for r in requests where r["cmd"] as? String != "settings" { UsageTracker.shared.command(r) }
        let path = paths.socket.path
        queue.async {
            let result = Result { for r in requests { _ = try StripModel.request(path, r) } }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.busy = false
                    self.strip?.poll()
                    switch result {
                    case .success: then(self)
                    case .failure(let e): self.problem = "Not saved: \(e)"
                    }
                }
            }
        }
    }
}

/// The first run's window: shown to someone new until capture is set up, and again
/// from the app's menu.
@MainActor
final class OnboardingController: NSObject, NSWindowDelegate {
    static let size = CGSize(width: 520, height: 640)
    let model: OnboardingModel
    /// The person is still in their first run: what capture needs shows here, not in capture's own window.
    private(set) var active: Bool
    private let stores: Bool
    private var window: NSWindow?

    /// A run in a throwaway home (`WER_HOME` set: dev runs and checks) shows it only with
    /// `WER_SHOW_FIRST=1`, so no check has a window take the keys. It keeps nothing in the
    /// defaults there, and looks for Claude Code's folders in that home, not in the real one.
    init(paths: Paths, launcher: CollectorLauncher, strip: StripModel, openIsland: @escaping () -> Void) {
        let env = ProcessInfo.processInfo.environment
        let throwaway = !(env["WER_HOME"] ?? "").isEmpty
        stores = !throwaway
        model = OnboardingModel(paths: paths, home: throwaway ? paths.base : FileManager.default.homeDirectoryForCurrentUser,
                                launcher: launcher, strip: strip)
        let d = UserDefaults.standard
        active = throwaway ? env["WER_SHOW_FIRST"] == "1"
            : OnboardingPlan.opens(done: d.bool(forKey: ShellDefaults.firstScreenShown), begun: d.bool(forKey: ShellDefaults.onboardingBegun),
                                   usedBefore: OnboardingPlan.usedBefore(paths))
        super.init()
        model.openIsland = openIsland
        model.close = { [weak self] in self?.window?.close() }
    }

    var isUp: Bool { window?.isVisible ?? false }

    /// At launch: someone new gets the opening, and someone who left before capture was
    /// set up gets the page that says what it still needs.
    func showIfNew() {
        guard active else { return }
        let begun = stores && UserDefaults.standard.bool(forKey: ShellDefaults.onboardingBegun)
        show(at: begun ? .capture : .opening)
    }

    func show(at step: OnboardingStep) {
        model.go(step)
        model.refresh()
        if stores, active { UserDefaults.standard.set(true, forKey: ShellDefaults.onboardingBegun) }
        let w = window ?? {
            let w = NSWindow(contentRect: CGRect(origin: .zero, size: Self.size),
                             styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = "We Eat Robots"
            w.identifier = NSUserInterfaceItemIdentifier("usage:window.welcome")
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            // Yellow and paper are light surfaces in either appearance.
            w.appearance = NSAppearance(named: .aqua)
            w.backgroundColor = NSColor(Paper.ground)
            w.contentView = NSHostingView(rootView: OnboardingView(m: model))
            w.delegate = self
            w.center()
            return w
        }()
        window = w
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
        w.orderFrontRegardless()
    }

    /// Once a second, with the app's own tick.
    func tick() { if isUp { model.refresh() } }

    /// Closing it, by a button or by the window's own, ends the first run once nothing is
    /// left to set up; before that it opens again at the next launch.
    func windowWillClose(_ notification: Notification) {
        guard active, OnboardingPlan.setUp(model.checklist) else { return }
        active = false
        if stores { UserDefaults.standard.set(true, forKey: ShellDefaults.firstScreenShown) }
    }
}
