import AppKit
import WERCore
import WERStrip
import SwiftUI

/// A full-screen cover window: one per screen at screen-saver level, above everything,
/// on every Space. It can become key so its control and Escape work.
final class CoverWindow: NSWindow {
    var onEscape: (() -> Void)?

    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = true
        backgroundColor = .black
        isReleasedWhenClosed = false
        animationBehavior = .none
        setFrame(screen.frame, display: false)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func cancelOperation(_ sender: Any?) { onEscape?() }
}

/// The recovery break's cover: a panel that takes the keys without making this app
/// the active one, as the open island does. A key reaches the cover whatever app is
/// in front, and the keys go back to that app when the cover leaves the screen.
final class RecoveryCoverPanel: NSPanel {
    /// A key, a press of a pointer button, or a move of the pointer on this cover,
    /// before anything else sees it. Returns true when the cover has dealt with the event.
    var onInput: ((NSEvent) -> Bool)?

    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = true
        backgroundColor = .black
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        // A move of the pointer asks at once, as a key or a click does (backlog 091).
        acceptsMouseMovedEvents = true
        setFrame(screen.frame, display: false)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .mouseMoved:
            if onInput?(event) == true { return }
        default: break
        }
        super.sendEvent(event)
    }
}

/// The recovery cover's content: a click acts at once, on a cover that is not the key window too.
final class RecoveryCoverHost<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Shows the cover the payload asks for on every screen, and takes it down when the
/// payload no longer does. A committed break's cover holds nothing system-wide; its
/// one exit is the way out. A recovery break's cover never holds: it takes the keys
/// while it is up, asks on a key or a click that reaches it, lifts on End break, and
/// lifts at the break's planned end, each with no answer from the collector. The
/// lock's cover holds as the enforcement says: under
/// `dev` a control hides it for this run of the app; under `full` the Dock and menu
/// bar hide and process switching is off (Force Quit always works).
@MainActor
final class CoverController {
    private var windows: [NSWindow] = []
    private var shown: CoverState.Kind = .none
    private var appliedHold: CoverHold?
    private var hold: CoverHold?
    /// The recovery break ended on its cover: the cover is down from that press on,
    /// and End break is sent again until the collector has ended the break.
    private var endedBreak: (id: Int, sentAt: Date)?
    /// Checks left on whether the recovery break's cover has the keys.
    private var keyChecks = 0
    private let model: StripModel
    private let actions: StripActions

    init(model: StripModel, actions: StripActions) {
        self.model = model
        self.actions = actions
    }

    var isCovering: Bool { shown != .none }
    /// One of the covers is the key window: keys reach it.
    var hasKeys: Bool { windows.contains { $0.isKeyWindow } }
    /// The covers on screen, for the cover check.
    var surfaces: [NSWindow] { windows }

    /// Follows the payload; a change of what is shown or of how it holds rebuilds the
    /// covers, so moving between full and dev enforcement restores or applies the
    /// system-wide options. A collector that stops answering leaves the lock up, with
    /// its notice; a break's cover still comes down at the break's planned end.
    func refresh() {
        guard let p = model.payload else { return }
        var state = Screens.cover(p)
        if state.kind == .lock, let until = model.coversHiddenUntil, Date() < until { state = .none }
        let breakNow = p.flow?.breakNow
        if let seen = model.recoverySeen, seen.id != breakNow?.id { model.recoverySeen = nil }
        if state.kind == .recoveryCover || state.kind == .breakCover, let b = breakNow,
           CoverPlan.pastPlannedEnd(start: b.start, plannedEnd: b.plannedEnd, now: Date().timeIntervalSince1970) {
            state = .none
        }
        if let ended = endedBreak {
            if state.kind == .recoveryCover, p.flow?.breakNow?.id == ended.id {
                state = .none
                if Date().timeIntervalSince(ended.sentAt) > 2 {
                    actions.restEnd(wayOut: false)
                    endedBreak = (ended.id, Date())
                }
            } else {
                endedBreak = nil
            }
        }
        // A break's cover holds nothing system-wide; the lock holds as the enforcement says.
        let wanted = state.kind == .lock ? CoverHold.of(enforcement: p.settings.enforcement) : CoverHold.committedBreak
        if CoverPlan.needsRebuild(shown: (shown, hold), wanted: (state.kind, wanted)) {
            tearDown()
            if state.kind != .none { build(kind: state.kind, hold: wanted) }
            shown = state.kind
            hold = state.kind == .none ? nil : wanted
            Log.line("cover: \(state.kind)\(state.kind == .lock ? " hold \(p.settings.enforcement)" : "")")
            keyChecks = state.kind == .recoveryCover ? 3 : 0
        } else if shown == .recoveryCover, keyChecks > 0 {
            // The recovery break's cover takes the keys as it goes up; this says whether it did.
            keyChecks -= 1
            if hasKeys {
                Log.line("cover: recoveryCover has the keys")
                keyChecks = 0
            } else {
                keyWindow()?.makeKey()
                if keyChecks == 0 {
                    Log.line("cover: recoveryCover did not get the keys; in front: "
                             + (NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "nothing"))
                }
            }
        }
    }

    /// The cover on the screen the pointer is on.
    private func keyWindow() -> NSWindow? {
        let pointer = NSEvent.mouseLocation
        return windows.first { NSMouseInRect(pointer, $0.frame, false) } ?? windows.first
    }

    /// A key or a pointer button on the recovery break's cover. The cover deals with
    /// every key itself; a click goes on to the button under it.
    private func input(_ event: NSEvent) -> Bool {
        guard shown == .recoveryCover, let b = model.payload?.flow?.breakNow else { return false }
        let now = Date().timeIntervalSince1970
        var seen = model.recoverySeen.flatMap { $0.id == b.id ? $0 : nil } ?? CoverPlan.RecoveryInput(id: b.id)
        guard event.type == .keyDown else {
            // A moving pointer sends many events; a quarter second apart is enough.
            if event.type == .mouseMoved, let last = seen.lastInput, now - last < 0.25 { return false }
            seen.lastInput = now
            model.recoverySeen = seen
            return false
        }
        // Command keys stay the system's and the menu's.
        if event.modifierFlags.contains(.command) { return false }
        let asking = CoverPlan.recoveryAsks(collectorAsks: b.endAsk, breakId: b.id, start: b.start, seen: seen)
        let key: CoverPlan.RecoveryKey = event.keyCode == 53 ? .escape : [36, 76].contains(event.keyCode) ? .enter : .other
        switch CoverPlan.recoveryKey(key, asking: asking) {
        case .ask:
            seen.lastInput = now
            model.recoverySeen = seen
        case .endBreak:
            endBreak(b.id)
        case .continueBreak:
            continueBreak(b.id)
        }
        return true
    }

    /// Continue break on the recovery break's cover: the question goes at once, and the
    /// collector is told.
    func continueBreak(_ id: Int) {
        var seen = model.recoverySeen.flatMap { $0.id == id ? $0 : nil } ?? CoverPlan.RecoveryInput(id: id)
        seen.continuedAt = Date().timeIntervalSince1970
        model.recoverySeen = seen
        actions.restContinue()
    }

    private func build(kind: CoverState.Kind, hold: CoverHold) {
        for screen in NSScreen.screens {
            let view = CoverView(model: model, actions: actions, hold: hold, screen: screen.stripInfo)
            let w: NSWindow
            if kind == .recoveryCover {
                let panel = RecoveryCoverPanel(screen: screen)
                panel.contentView = RecoveryCoverHost(rootView: view)
                panel.onInput = { [weak self] in self?.input($0) ?? false }
                w = panel
            } else {
                let window = CoverWindow(screen: screen)
                window.backgroundColor = NSColor(WER.yellow)
                window.contentView = NSHostingView(rootView: view)
                window.onEscape = { [weak self] in self?.escape() }
                w = window
            }
            w.orderFrontRegardless()
            windows.append(w)
        }
        if hold.hideDock || hold.hideMenuBar || hold.disableProcessSwitching {
            var o: NSApplication.PresentationOptions = []
            if hold.hideDock { o.insert(.hideDock) }
            if hold.hideMenuBar { o.insert(.hideMenuBar) }
            if hold.disableProcessSwitching { o.insert(.disableProcessSwitching) }
            NSApp.activate()
            NSApp.presentationOptions = o
        }
        appliedHold = hold
        if kind == .recoveryCover { keyWindow()?.makeKey() } else { windows.first?.makeKey() }
    }

    /// Escape does nothing on a committed break. On the lock: under dev enforcement it
    /// hides the cover for five minutes, the same reversible path as the Hide control;
    /// under full it cancels a pending unlock and keeps the lock (A3 screen 12).
    private func escape() {
        guard let hold else { return }
        let pending = model.payload?.stop?.pending.contains(where: { $0.kind == "unlock" }) == true
        switch CoverPlan.escape(kind: shown, hold: hold, unlockPending: pending) {
        case .hide:
            model.coversHiddenUntil = Date().addingTimeInterval(300)
            refresh()
        case .cancelWait: actions.cancelWait()
        case .none: break
        }
    }

    /// End break on the recovery break's cover: down at once, whatever the collector
    /// does. The covers close after the key or click that asked for it has returned.
    func endBreak(_ id: Int) {
        endedBreak = (id, Date())
        actions.restEnd(wayOut: false)
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.refresh() } }
    }

    func tearDown() {
        for w in windows { w.orderOut(nil); w.close() }
        windows.removeAll()
        if appliedHold.map({ $0.hideDock || $0.hideMenuBar || $0.disableProcessSwitching }) == true {
            NSApp.presentationOptions = []
        }
        appliedHold = nil
        hold = nil
        shown = .none
    }
}

/// What a cover shows: the committed break on rest's pink, the recovery break
/// on the island's black, or the day's lock on yellow.
struct CoverView: View {
    let model: StripModel
    let actions: StripActions
    let hold: CoverHold
    /// The screen the cover is on, for the island under its notch.
    var screen: ScreenInfo? = nil

    var body: some View {
        let state = model.payload.map(Screens.cover) ?? .none
        switch state.kind {
        case .breakCover: BreakCover(model: model, actions: actions, screen: screen)
        case .recoveryCover: RecoveryCover(model: model, actions: actions, screen: screen)
        case .lock, .none: DayLockCover(model: model, actions: actions, hold: hold, state: state)
        }
    }
}

/// The committed break: a loud surface the mark owns. Rest's pink, the notch grown
/// into a black island with the name, the black robot as drawn, the countdown over its
/// bar, a way for Skydive to go on working, and, unless the setting removes it, a way
/// out that takes a two-second hold.
struct BreakCover: View {
    let model: StripModel
    let actions: StripActions
    var screen: ScreenInfo? = nil
    @Environment(\.renderMode) private var mode

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let robot = min(h * 0.36, w * 0.24)
            ZStack(alignment: .topLeading) {
                WER.rest
                // The notch grown into the island, holding the name, so a passer-by who
                // sees the robot can read whose it is.
                NameIsland(screen: screen, coverWidth: w)
                Artwork.robotBlack.view(height: robot)
                    .position(x: w / 3, y: h / 2)
                Clocked(payloadNow: model.payload?.now) { now in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(countdown(now)).font(WER.figure(96, .regular)).foregroundStyle(WER.black)
                            .lineLimit(1).fixedSize()
                        if let b = model.payload?.flow?.breakNow { CoverBar(now: b, at: now, ink: WER.black, fill: WER.black) }
                    }
                    .frame(width: w * 0.42, height: h, alignment: .leading)
                    .offset(x: w * 0.5)
                }
                VStack(spacing: 10) {
                    HStack(alignment: .top, spacing: 12) {
                        if let agent = model.payload?.flow?.agent {
                            Button("Let \(agent.name) work") { actions.restYield() }.buttonStyle(CoverButtonStyle(fill: true, onYellow: true))
                                .help("The break runs on and the screen opens; your own hand breaks it")
                                .accessibilityIdentifier("usage:break.yield")
                        }
                        if model.payload?.flow?.breakNow?.wayOut == true {
                            WayOut { actions.restEnd(wayOut: true) }
                        }
                    }
                    // A still's payload is as old as its sample; only the live cover says so.
                    if let notice = CoverPlan.notice(problem: model.problem, payloadAt: mode == .still ? nil : model.payload?.now,
                                                     now: Date().timeIntervalSince1970) {
                        Text(notice).font(WER.words(12)).foregroundStyle(WER.black.opacity(0.7)).lineLimit(1)
                    }
                }
                .frame(width: w)
                .position(x: w / 2, y: h - 72)
            }
        }
        .environment(\.colorScheme, .light)
    }

    private func countdown(_ now: Double) -> String {
        guard let b = model.payload?.flow?.breakNow else { return "0:00" }
        return FlowFmt.left(b.plannedEnd - now)
    }
}

/// The notch grown down into a black island in the island's own shape, holding the
/// kit's name for dark surfaces (white, ROBOTS on yellow). Centered on the notch, or on
/// the screen's middle when there is none.
struct NameIsland: View {
    let screen: ScreenInfo?
    let coverWidth: CGFloat
    /// Black with the dark-surface name on the committed break's yellow; white with the
    /// light-surface name, inverted, on the recovery break's black.
    var inverted = false

    static let nameHeight: CGFloat = 34
    static let side: CGFloat = 40
    static let below: CGFloat = 22

    var body: some View {
        let headroom = CGFloat(screen.map(IslandLayout.headroom) ?? 0)
        let top = max(headroom, 16)
        let centerX = screen.map { CGFloat(IslandLayout.centerX($0) - $0.frame.minX) } ?? coverWidth / 2
        let nameWidth = Self.nameHeight * 407.37 / 55.99
        let notch = CGFloat(screen.map(Island2Layout.notchWidth) ?? 0)
        let ear = CGFloat(IslandLayout.ear)
        let width = max(nameWidth + 2 * Self.side, notch + 2 * Self.side) + 2 * ear
        let height = top + Self.nameHeight + Self.below
        ZStack(alignment: .top) {
            NotchShape(bottomRadius: IslandLayout.flowRadius, ear: ear).fill(inverted ? Color.white : WER.black)
            (inverted ? Artwork.nameHighlight : Artwork.nameHighlightDark).view(height: Self.nameHeight).padding(.top, top)
        }
        .frame(width: width, height: height)
        .position(x: centerX, y: height / 2)
    }
}

/// The committed break's deliberate way out: a small control that ends the break only
/// after it has been held for two seconds, filling while it is held.
struct WayOut: View {
    let action: () -> Void
    @State private var holding = false

    static let hold: Double = 2

    var body: some View {
        let shift = CapCenter.offset(postScriptName: Fonts.postScriptName("IBMPlexSans", .semibold), size: 13)
        VStack(spacing: 8) {
            Text("Way out")
                .font(WER.words(13, .semibold))
                .foregroundStyle(WER.black)
                .offset(y: shift)
                .frame(width: 112, height: 44)
                .background(alignment: .leading) {
                    Rectangle().fill(WER.black.opacity(0.22))
                        .frame(width: holding ? 112 : 0)
                        .animation(holding ? .linear(duration: Self.hold) : .easeOut(duration: 0.15), value: holding)
                }
                .clipShape(Rectangle())
                .overlay(Rectangle().strokeBorder(WER.black, lineWidth: 1.5))
                .contentShape(Rectangle())
                .onLongPressGesture(minimumDuration: Self.hold, maximumDistance: 60, pressing: { holding = $0 }, perform: action)
        }
    }
}

/// The lock's unlock control, as the committed break's way out is drawn: an outline
/// on the yellow that fills while its wait runs.
struct UnlockPill: View {
    let label: String
    let width: CGFloat
    let done: Double

    var body: some View {
        Text(label)
            .font(WER.words(13, .semibold)).foregroundStyle(WER.black)
            .capMiddle(Faces.sans(.semibold), 13)
            .frame(width: width, height: 32)
            .background(alignment: .leading) { Rectangle().fill(WER.black.opacity(0.22)).frame(width: width * done) }
            .clipShape(Rectangle())
            .overlay(Rectangle().strokeBorder(WER.black, lineWidth: 1.5))
            .contentShape(Rectangle())
    }
}

/// A break's countdown as a bar: what has gone, filled.
struct CoverBar: View {
    let now: Flow.BreakNow
    let at: Double
    let ink: Color
    let fill: Color

    var body: some View {
        let share = min(1, max(0, (at - now.start) / max(1, now.plannedEnd - now.start)))
        Rectangle().strokeBorder(ink, lineWidth: 3)
            .background(alignment: .leading) { Rectangle().fill(fill).frame(width: 360 * share) }
            .frame(width: 360, height: 26)
    }
}

/// A cover's button: an outline, or the cover's one filled answer. On the black cover
/// the fill is rest's pink; on a colored cover it is black.
struct CoverButtonStyle: ButtonStyle {
    var fill = false
    var onYellow = false

    func makeBody(configuration: Configuration) -> some View {
        let ink: Color = onYellow ? WER.black : WER.ink
        let ground: Color = !fill ? .clear : onYellow ? WER.black : WER.rest
        let text: Color = !fill ? ink : onYellow ? WER.ink : WER.black
        return configuration.label
            .font(WER.words(15, .semibold)).foregroundStyle(text).lineLimit(1).fixedSize()
            .capMiddle(Faces.sans(.semibold), 15)
            .padding(.horizontal, 22).frame(height: 44)
            .background(Rectangle().fill(ground))
            .overlay(Rectangle().strokeBorder(fill ? .clear : ink, lineWidth: 1.5))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Rectangle())
    }
}

/// The recovery break's cover: the island's black and white on every display, the
/// notch grown into a white island with the name, and the countdown of what is due. Input asks whether to end the break; End break lifts
/// the cover and leaves the rest due, and Continue break keeps it.
struct RecoveryCover: View {
    let model: StripModel
    let actions: StripActions
    /// The screen the cover is on, for the island under its notch.
    var screen: ScreenInfo? = nil
    @Environment(\.renderMode) private var mode

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let robot = min(h * 0.36, w * 0.24)
            ZStack(alignment: .topLeading) {
                WER.ground
                // The committed break's name island, inverted for the black ground.
                NameIsland(screen: screen, coverWidth: w, inverted: true)
                Artwork.robotWhite.view(height: robot).position(x: w / 3, y: h / 2)
                Clocked(payloadNow: model.payload?.now) { now in
                    words(now: now)
                        .frame(width: w * 0.42, height: h, alignment: .leading)
                        .offset(x: w * 0.5)
                }
                VStack(spacing: 10) {
                    if let agent = model.payload?.flow?.agent {
                        Button("Let \(agent.name) work") { actions.restYield() }.buttonStyle(CoverButtonStyle())
                            .help("The break runs on and the screen opens")
                            .accessibilityIdentifier("usage:break.yield")
                    }
                    if let notice = CoverPlan.notice(problem: model.problem, payloadAt: mode == .still ? nil : model.payload?.now,
                                                     now: Date().timeIntervalSince1970) {
                        Text(notice).font(WER.words(12)).foregroundStyle(WER.ink3).lineLimit(1)
                    }
                }
                .frame(width: w)
                .position(x: w / 2, y: h - 72)
            }
        }
        .environment(\.colorScheme, .dark)
    }

    /// The collector's question, or a key or click the cover took itself.
    private func asking(_ b: Flow.BreakNow) -> Bool {
        CoverPlan.recoveryAsks(collectorAsks: b.endAsk, breakId: b.id, start: b.start, seen: model.recoverySeen)
    }

    @ViewBuilder private func words(now: Double) -> some View {
        if let b = model.payload?.flow?.breakNow {
            let open = b.plannedEnd - b.start < 1
            let left = max(0, b.plannedEnd - now)
            VStack(alignment: .leading, spacing: 10) {
                Text(open ? FlowFmt.elapsed(now - b.start) : FlowFmt.left(left))
                    .font(WER.figure(96, .regular)).foregroundStyle(WER.ink).lineLimit(1).fixedSize()
                if !open { CoverBar(now: b, at: now, ink: WER.ink, fill: WER.rest) }
                if asking(b) {
                    Text("End your break?").font(WER.words(22, .semibold)).foregroundStyle(WER.ink).padding(.top, 14)
                    HStack(spacing: 10) {
                        Button("End break") { actions.endBreak(b.id) }.buttonStyle(CoverButtonStyle())
                        Button("Continue break") { actions.continueBreak(b.id) }.buttonStyle(CoverButtonStyle(fill: true))
                            .keyboardShortcut(.defaultAction)
                    }
                    .padding(.top, 6)
                }
            }
        }
    }
}

/// The hard stop's lock in the brand's loud register, beside the committed break's
/// cover: yellow, the black robot, the day's figures, and an unlock that waits with
/// the lock up.
struct DayLockCover: View {
    let model: StripModel
    let actions: StripActions
    let hold: CoverHold
    let state: CoverState
    @Environment(\.renderMode) private var mode

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let robot = min(h * 0.36, w * 0.24)
            ZStack(alignment: .topLeading) {
                WER.yellow
                Artwork.robotBlack.view(height: robot).position(x: w / 3, y: h / 2)
                VStack(alignment: .leading, spacing: 12) {
                    Text(state.title).font(WER.words(64, .bold)).foregroundStyle(WER.black).lineLimit(1).fixedSize()
                    if !state.figures.isEmpty {
                        Text(state.figures.map { "\($0.value) \($0.label)" }.joined(separator: " · "))
                            .font(WER.words(15)).foregroundStyle(WER.black.opacity(0.7))
                    }
                }
                .frame(width: w * 0.46, height: h, alignment: .leading)
                .offset(x: w * 0.5)
                VStack(spacing: 8) {
                    Clocked(payloadNow: model.payload?.now) { now in unlock(now: now) }
                    ForEach(state.footer, id: \.self) { Text($0) }
                    if let notice = CoverPlan.notice(problem: model.problem, payloadAt: mode == .still ? nil : model.payload?.now,
                                                     now: Date().timeIntervalSince1970) {
                        Text(notice).lineLimit(1)
                    }
                }
                .font(WER.words(12)).foregroundStyle(WER.black.opacity(0.7))
                .frame(width: w)
                .position(x: w / 2, y: h - 84)
                if hold.escapeHides {
                    Button("Hide for 5 min") {
                        model.coversHiddenUntil = Date().addingTimeInterval(300)
                    }
                    .buttonStyle(CoverButtonStyle(onYellow: true))
                    .position(x: w - 220, y: h - 56)
                }
            }
        }
        .environment(\.colorScheme, .light)
    }

    /// Unlock, or the wait it started: the button fills while the lock stays up.
    private func unlock(now: Double) -> some View {
        let wait = model.payload?.stop?.pending.first { $0.kind == "unlock" }
        let done = wait.map { w in min(1, max(0, (now - w.requestedAt) / max(1, w.appliesAt - w.requestedAt))) } ?? 0
        return Button { if wait == nil { actions.unlock() } } label: {
            UnlockPill(label: wait.map { "Unlocking in \(FlowFmt.left($0.appliesAt - now))" } ?? "Unlock in 15 min",
                       width: wait == nil ? 160 : 196, done: done)
        }
        .buttonStyle(.plain)
    }
}
