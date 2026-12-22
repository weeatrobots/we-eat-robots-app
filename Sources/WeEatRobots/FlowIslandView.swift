import AppKit
import WERCore
import WERStrip
import SwiftUI

/// Everything a moment's view reads: the flow, the instant, the content's width.
@MainActor
struct FlowContext {
    let flow: Flow
    let now: Double
    let tz: String?
    /// The width between the island's side paddings.
    let width: CGFloat
    let headroom: CGFloat
    let notchWidth: CGFloat
    let ui: IslandUI
    let actions: StripActions
    let problem: String?
    /// The open Day's id.
    var day: String? = nil
    /// The notice standing in the panel beside the running view (backlog 137).
    var notice: NoticePlan.Kind? = nil

    func clock(_ t: Double) -> String { FlowFmt.clock(t, tz: tz) }

    var firstOpen: Bool { flow.homeVariant == .firstOpen }

    var tzOffset: Double {
        Double((tz.flatMap(TimeZone.init(identifier:)) ?? .current).secondsFromGMT(for: Date(timeIntervalSince1970: now)))
    }
}

/// The open island: the black strip beside the notch and the sheet of paper under it,
/// with the moment's screen. A notice stands in a panel on the sheet's right.
struct FlowIsland: View {
    let model: StripModel
    let screen: ScreenInfo
    let actions: StripActions

    static let sidePad: CGFloat = 32
    static let bottomPad: CGFloat = 26

    var body: some View {
        Clocked(payloadNow: model.payload?.now) { now in content(now: now) }
            .frame(width: Self.width(model: model, screen: screen), alignment: .topLeading)
    }

    @ViewBuilder private func content(now: Double) -> some View {
        let headroom = CGFloat(IslandLayout.headroom(screen))
        let notch = CGFloat(Island2Layout.notchWidth(screen))
        let notice = Self.notice(model: model, screen: screen)
        let main = CGFloat(IslandLayout.flowWidth(screen, wanted: Double(WER.focused)))
        if let flow = model.payload?.flow {
            let c = FlowContext(flow: flow, now: now, tz: model.payload?.day?.tz, width: main - 2 * Self.sidePad,
                                headroom: headroom, notchWidth: notch, ui: model.ui, actions: actions, problem: model.problem,
                                day: model.payload?.day?.id, notice: notice)
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    Strip(c: c, rest: notice != .rest && Self.base(model: model, screen: screen) != .nudge && !Self.showsHome(model: model, screen: screen))
                        .environment(\.colorScheme, .dark)
                    VStack(alignment: .leading, spacing: 0) { moment(c) }
                        .padding(.top, 20)
                }
                .padding(.horizontal, Self.sidePad).padding(.bottom, Self.bottomPad)
                .frame(width: main, alignment: .topLeading)
                if let notice { NoticePanel(c: c, kind: notice) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.colorScheme, .light)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                TopRow(headroom: headroom, notchWidth: notch) { EmptyView() } trailing: { EmptyView() }
                Text(model.problem ?? "Waiting for capture").font(Paper.name).foregroundStyle(Paper.ink).lineLimit(3).padding(.top, 22)
                Button("Set up capture") { actions.openControl() }.buttonStyle(.paper(.primary)).padding(.top, 18)
            }
            .padding(.horizontal, Self.sidePad).padding(.bottom, Self.bottomPad)
            .frame(width: main, alignment: .topLeading)
        }
    }

    @ViewBuilder private func moment(_ c: FlowContext) -> some View {
        let f = c.flow, page = model.ui.page
        let m = Self.base(model: model, screen: screen)
        let open = [.home, .running, .nudge].contains(m)
        if page == .settings, open {
            SettingsPage(c: c)
        } else if page == .hardStop, f.finish.ahead, open, c.notice == nil {
            AheadScreen(c: c, hard: f.finish.warning)
        } else {
            switch m {
            case .home where f.homeVariant == .done: DoneScreen(c: c)
            case .home:
                if let meeting = f.meeting, page != .preparation { MeetingScreen(c: c, meeting: meeting) } else { HomeScreen(c: c) }
            case .running: if let i = f.interval { RunningScreen(c: c, interval: i) }
            case .grace: if let i = f.interval { GraceScreen(c: c, interval: i) }
            case .presence: if let q = f.presence { PresenceScreen(c: c, question: q) }
            case .nudge: NudgeScreen(c: c)
            case .finish: FinishScreen(c: c)
            case .recoveryBreak, .committedBreak: if let b = f.breakNow { BreakScreen(c: c, now: b) }
            case .lock: Headline(name: "Done for today") { Artwork.robotBlack.view(height: 24) }
            case .waiting: EmptyView()
            }
        }
        if let problem = model.problem {
            HStack(spacing: 8) {
                Dot(color: Paper.ink)
                Text(problem).font(WER.words(12, .medium)).foregroundStyle(Paper.ink).lineLimit(2).capMiddle(Faces.sans(.medium), 12)
            }
            .padding(.top, 14)
        }
    }

    /// Home is what the sheet shows: its Break button says what is due, so the strip does not.
    static func showsHome(model: StripModel, screen: ScreenInfo) -> Bool {
        guard let f = model.payload?.flow, base(model: model, screen: screen) == .home, f.homeVariant != .done else { return false }
        return model.ui.page == .preparation || model.ui.page == .moment && f.meeting == nil
    }

    /// The notice that stands in a panel beside the running view (backlog 137).
    static func notice(model: StripModel, screen: ScreenInfo) -> NoticePlan.Kind? {
        guard model.ui.page != .settings, NoticePlan.fits(screen, focused: Double(WER.focused)) else { return nil }
        return NoticePlan.kind(model.payload?.flow, aheadPage: model.ui.page == .hardStop, meetingSeen: model.ui.meetingSeen)
    }

    /// The moment the island's main view draws: the running view while a notice stands beside it.
    static func base(model: StripModel, screen: ScreenInfo) -> IslandMoment {
        NoticePlan.base(model.payload, fits: NoticePlan.fits(screen, focused: Double(WER.focused)))
    }

    /// The next interval can be set and started on the open island.
    static func setsUp(_ model: StripModel) -> Bool {
        guard let f = model.payload?.flow, f.moment == .home, f.homeVariant != .done else { return false }
        return model.ui.page == .preparation || model.ui.page == .moment && f.meeting == nil
    }

    /// How far right of the notch's center the open island's own center lies: half the
    /// panel's width while a notice is out, since the island grows to the right only.
    static func shift(model: StripModel, screen: ScreenInfo) -> CGFloat {
        notice(model: model, screen: screen) != nil ? NoticePanel.width / 2 : 0
    }

    /// One width for every moment; a notice's panel adds its own.
    static func width(model: StripModel, screen: ScreenInfo) -> CGFloat {
        CGFloat(IslandLayout.flowWidth(screen, wanted: Double(WER.focused)))
            + (notice(model: model, screen: screen) != nil ? NoticePanel.width : 0)
    }

    /// What decides the content's height: measured again only when this changes.
    static func layoutKey(model: StripModel) -> String {
        guard let f = model.payload?.flow else { return "waiting-\(model.problem ?? "")" }
        let ui = model.ui, now = model.payload?.now ?? 0
        let lanes = { (i: Flow.IntervalNow?) in "\(i.map { LanePlan.rows($0.lanes, sessions: true).count } ?? -1)" }
        let list = SessionList.open(f).map { "\(SessionList.joinedMembers($0).filter { $0.closedAt == nil }.count)" }.joined(separator: ",")
        let matches = SessionSearch.matches(ui.prepNewTask, flow: f, now: now, tz: model.payload?.day?.tz).count
        let block = HomeScreen.openBlock(f, ui: ui, now: now, firstOpen: f.homeVariant == .firstOpen)
        let opened = block.map { "\($0.id):\($0.rows.count):\($0.emptyS >= 60)" } ?? ""
        return [f.moment.rawValue, f.homeVariant.rawValue, "\(ui.page)", "\(f.interval?.id ?? 0)", lanes(f.interval),
                "\(f.interval?.coordination == true)", "\(f.lastInterval?.id ?? 0)", lanes(f.lastInterval), opened, "\(ui.doneAsk != nil)", list, "\(matches)",
                "\(f.breakNow.map { $0.plannedEnd <= $0.start } ?? false)", "\(f.meeting?.line ?? "")\(ui.meetingSeen ?? "")\(f.meeting?.ask ?? "")",
                "\(ui.finishDraft != nil)", "\(f.finish.undoUntil.map { $0 > now } ?? false)", "\(f.finish.settled)", "\(f.finish.warning)",
                "\(f.finish.softWarning)", "\(ui.wrapUpSeen ?? 0)", "\(ui.endDraft != nil)", "\(ui.settingsStamp)", "\(model.problem != nil)"]
            .joined(separator: "|")
    }

    /// The content's height under the headroom.
    /// The probe sends nothing: of `actions` it keeps only what the content reads.
    static func height(model: StripModel, screen: ScreenInfo, actions: StripActions = .none) -> Double {
        var quiet = StripActions.none
        quiet.settingsParts = actions.settingsParts
        let probe = NSHostingView(rootView: FlowIsland(model: model, screen: screen, actions: quiet)
            .environment(\.renderMode, .still))
        return max(0, ceil(probe.fittingSize.height) - IslandLayout.headroom(screen))
    }
}

/// Hands its content the instant to draw: the payload's in a still, the clock's in
/// the live island, refreshed each second so a timer never waits for the next poll.
struct Clocked<Content: View>: View {
    let payloadNow: Double?
    @ViewBuilder let content: (Double) -> Content
    @Environment(\.renderMode) private var mode

    var body: some View {
        switch mode {
        case .still:
            content(payloadNow ?? Date().timeIntervalSince1970)
        case .live:
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                content(max(payloadNow ?? 0, ctx.date.timeIntervalSince1970))
            }
        }
    }
}

// MARK: Type helpers

/// The kit's fonts by PostScript name, for measuring and for capital heights.
enum Faces {
    static func sans(_ weight: Font.Weight = .regular) -> String { Fonts.postScriptName("IBMPlexSans", weight) }
    static func mono(_ weight: Font.Weight = .regular) -> String { Fonts.postScriptName("IBMPlexMono", weight) }

    static func capHeight(_ ps: String, _ size: CGFloat) -> CGFloat {
        NSFont(name: ps, size: size)?.capHeight ?? size * 0.7
    }

    static func width(_ s: String, _ ps: String, _ size: CGFloat) -> Double {
        let font = NSFont(name: ps, size: size) ?? .systemFont(ofSize: size)
        return Double(ceil((s as NSString).size(withAttributes: [.font: font]).width))
    }
}

extension View {
    /// A marker beside text in a first-baseline row: its center sits on the center of
    /// the text's capitals.
    func onCaps(_ ps: String, _ size: CGFloat) -> some View {
        let cap = Faces.capHeight(ps, size)
        return alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + cap / 2 }
    }

    /// Text centered in its row by its capitals rather than its line box.
    func capCentered(_ ps: String, _ size: CGFloat) -> some View {
        offset(y: CapCenter.offset(postScriptName: ps, size: size))
    }

    /// Text set on its capitals' middle wherever its container centers it: the middle
    /// the container sees is the baseline less half the capital height, read from the
    /// text's own layout, so the rounding of its line box plays no part.
    func capMiddle(_ ps: String, _ size: CGFloat) -> some View {
        let cap = Faces.capHeight(ps, size)
        return alignmentGuide(VerticalAlignment.center) { $0[.firstTextBaseline] - cap / 2 }
    }

    /// Drawn at (x, y) inside a top-leading ZStack at its own size.
    func at(x: Double, y: Double) -> some View {
        fixedSize().offset(x: x, y: y)
    }
}

// MARK: The row beside the notch

/// The island's first row sits in the menu bar's band, one slot either side of the
/// notch: the white robot in the top left corner with the moment's label beside it,
/// and the icon menu on the right. Under the pointer the robot brings out the
/// one-line name, which covers the label; where `home` is given, a click on the
/// robot goes Home.
struct TopRow<Leading: View, Trailing: View>: View {
    let headroom: CGFloat
    let notchWidth: CGFloat
    var ui: IslandUI? = nil
    var home: (() -> Void)? = nil
    /// The moment's own reason for the happy robot: a wrap-up with high focus.
    var happy = false
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing

    static var robotHeight: CGFloat { 20 }
    static var nameHeight: CGFloat { 13 }
    static var robotWidth: CGFloat { robotHeight * 37.9 / 50.9 }
    static var nameWidth: CGFloat { nameHeight * 407.37 / 55.99 }
    /// The robot's head sits below the middle of its artwork: the antenna makes it taller.
    static var headDrop: CGFloat { robotHeight * CompactIsland.headDropShare }

    var body: some View {
        let hover = ui?.robotHover ?? false
        HStack(spacing: 0) {
            HStack(spacing: 10) {
                robot
                ZStack(alignment: .leading) {
                    // Beside the robot, on its head rather than its antenna (backlog 109).
                    HStack(spacing: 7) { leading() }
                        .offset(y: Self.headDrop)
                        .opacity(hover ? 0 : 1)
                    Artwork.nameHighlightDark.view(height: Self.nameHeight)
                        .offset(x: hover ? 0 : -Self.nameWidth - 12)
                        .frame(width: Self.nameWidth, height: Self.nameHeight, alignment: .leading)
                        .clipped()
                        .offset(y: Self.headDrop)
                        .opacity(hover ? 1 : 0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(!hover)
                }
                .animation(.easeOut(duration: 0.18), value: hover)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Color.clear.frame(width: notchWidth, height: 1)
            HStack(spacing: 2) { trailing() }.offset(y: Self.headDrop).frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(height: headroom)
    }

    @ViewBuilder private var robot: some View {
        // Something was just earned (a close, or high focus): the happy robot, in yellow (backlog 125).
        let art = (happy || ui?.closeMoment != nil ? Artwork.robotHappyYellow : Artwork.robotWhite).view(height: Self.robotHeight)
            .frame(width: Self.robotWidth, height: Self.robotHeight)
            .contentShape(Rectangle())
            .onHover { inside in ui?.robotHover = inside }
            .accessibilityLabel("We Eat Robots")
        if let home {
            Button(action: home) { art }.buttonStyle(.plain).help("Home")
        } else {
            art
        }
    }
}

/// One icon of the island's menu.
struct IconButton: View {
    let symbol: String
    let help: String
    /// The icon's page is the one open: it is drawn a step brighter.
    var on = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: on ? .semibold : .regular)).foregroundStyle(on ? WER.ink : WER.ink2)
                .frame(width: 28, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// A small dot before a top-row label; `live` breathes while capture runs.
struct Dot: View {
    let color: Color
    var size: CGFloat = 6
    var live = false

    var body: some View {
        Group {
            if live { NowLine(color: color) } else { Rectangle().fill(color) }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}

/// The kind's icon (backlog 119): a dashed box for a Timebox (a fixed end), a stopwatch
/// for an interval with no box (it runs until it is stopped).
struct ModeIcon: View {
    let mode: Flow.Mode
    var color: Color = WER.ink3
    var scale: CGFloat = 1

    var body: some View {
        switch mode {
        case .timebox:
            Canvas { ctx, size in
                let s = scale
                let r = CGRect(x: 0.5 * s, y: 0.5 * s, width: size.width - s, height: size.height - s)
                ctx.stroke(Path(roundedRect: r, cornerRadius: 2 * s), with: .color(color),
                           style: StrokeStyle(lineWidth: s, dash: [2.5 * s, 1.5 * s]))
            }
            .frame(width: 14 * scale, height: 9 * scale)
        case .sprint:
            StopwatchIcon(color: color, scale: scale)
        }
    }
}

/// A stopwatch: its case with a hand, the crown on top, and the button beside it.
struct StopwatchIcon: View {
    var color: Color = WER.ink3
    var scale: CGFloat = 1

    var body: some View {
        Canvas { ctx, size in
            let s = scale
            let c = CGPoint(x: size.width / 2, y: 7.6 * s)
            let r = 4.9 * s
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(color), lineWidth: 1.4 * s)
            var p = Path()
            p.move(to: CGPoint(x: c.x - 1.8 * s, y: 0.8 * s)); p.addLine(to: CGPoint(x: c.x + 1.8 * s, y: 0.8 * s))
            p.move(to: CGPoint(x: c.x, y: 0.8 * s)); p.addLine(to: CGPoint(x: c.x, y: c.y - r))
            p.move(to: CGPoint(x: c.x + 4.1 * s, y: 3.2 * s)); p.addLine(to: CGPoint(x: c.x + 5.2 * s, y: 2.1 * s))
            p.move(to: c); p.addLine(to: CGPoint(x: c.x + 1.9 * s, y: c.y - 2.4 * s))
            ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 1.4 * s, lineCap: .round))
        }
        .frame(width: 12 * scale, height: 13 * scale)
    }
}

// MARK: The day line
