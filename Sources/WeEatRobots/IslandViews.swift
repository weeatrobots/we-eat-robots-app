import AppKit
import WERCore
import WERStrip
import SwiftUI

/// The system's own motion, as SwiftUI's spring presets express it: the island
/// grows and settles like the Dynamic Island (a short spring with a little bounce),
/// and its content fades in once the shape has settled. From the prototype.
enum IslandMotion {
    static let grow = Animation.spring(duration: 0.4, bounce: 0.18)
    static let contentDelay: TimeInterval = 0.24
    static let contentIn = Animation.easeOut(duration: 0.15)
    static let contentOut = Animation.easeIn(duration: 0.1)
}

/// The outline of the island in the notch's own shape language: a square top
/// against the screen's edge, small outward fillets ("ears") where it meets that
/// edge, straight walls, and continuous bottom corners.
struct NotchShape: Shape {
    var bottomRadius: Double
    var ear: Double

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(bottomRadius, ear) }
        set { bottomRadius = newValue.first; ear = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let e = min(ear, rect.width / 4, rect.height / 2)
        let body = CGRect(x: rect.minX + e, y: rect.minY, width: max(0, rect.width - 2 * e), height: rect.height)
        let r = min(bottomRadius, body.height / 2, body.width / 2)
        var path = UnevenRoundedRectangle(bottomLeadingRadius: r, bottomTrailingRadius: r, style: .continuous)
            .path(in: body)
        guard e > 0 else { return path }
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: body.minX, y: rect.minY + e), control: CGPoint(x: body.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: body.minX, y: rect.minY))
        path.closeSubpath()
        path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: body.maxX, y: rect.minY + e), control: CGPoint(x: body.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: body.maxX, y: rect.minY))
        path.closeSubpath()
        return path
    }
}

/// What the collapsed island shows for a payload: whether it carries the progress
/// line, and the timer when the preference asks for one.
@MainActor
struct CompactState {
    enum Line { case none, interval(Flow.IntervalNow), rest(Flow.BreakNow), meeting(Flow.MeetingNow) }

    var line: Line = .none
    var strong = false
    /// Home, and any moment without a line: the handle under the notch.
    var handle = true
    /// The right wing holds something: the timer or the focus ring.
    var timer: Bool
    /// What the right wing holds, by the preference and the moment.
    var face: CompactFace.Shown = .nothing
    /// One lane per other task the interval's time went to, in the order they first
    /// took it: the task's stretches of the interval.
    var lanes: [[Flow.Segment]] = []
    /// The pointer is near: the lanes are folded back into the one line.
    var folded = false
    /// Sessions first: the interval offered on a session that just joined the list, and
    /// whether its choice of mode and length is open. Only at Home, with no line.
    var offer: Flow.Offer?
    var offerOpen = false
    /// Work outside an interval (backlog 071): its time draws as the interval's line
    /// with no fill, at the scale of the Sprint that was not started.
    var outside: Flow.Outside?
    var outsideScaleS: Double = 900
    /// A session was just closed: for a moment the island is the close's row (backlog 125).
    var closed: CloseMoment?
    /// The interval just reached its target: for a few seconds the island is the target's row (backlog 143).
    var target: TargetMoment?
    /// Rest's cup stands right of the face: an interval runs and the cup is half full or
    /// more (backlog 104). The wing grows for it and shrinks back with the break.
    var rest = false
    /// How full the cup is.
    var restLevel: Double = 0

    init(_ p: StripPayload?, face preference: CompactFace, folded: Bool = false, offerChoice: OfferPlan.Choice? = nil,
         closed: CloseMoment? = nil, target: TargetMoment? = nil) {
        self.closed = closed
        if let target, TargetPlan.holds(target, in: p) { self.target = target }
        if let f = p?.flow {
            strong = f.rest.strong
            if let b = f.breakNow, f.moment == .recoveryBreak || f.moment == .committedBreak {
                line = .rest(b)
            } else if let i = f.interval {
                line = .interval(i)
                lanes = Self.lanes(i)
                rest = RestMarkPlan.besideFace(f, face: preference)
                restLevel = RestMarkPlan.level(f.rest)
            } else if f.moment == .home, f.homeVariant != .done, let m = f.meeting {
                line = .meeting(m)
                // The meeting's mark stands beside its time, in the cup's place.
                rest = true
            }
        }
        self.folded = folded
        if case .none = line { handle = true } else { handle = false; face = CompactFace.shown(preference, flow: p?.flow) }
        // A meeting always shows its time, and so does a break whose cover is up for Skydive.
        if case .meeting = line { face = .timer }
        if case .rest(let b) = line, b.uncovered == true { face = .timer }
        timer = face != .nothing
        if case .none = line, let o = OfferPlan.shown(p) {
            offer = o
            offerOpen = OfferPlan.Choice.of(o, kept: offerChoice).open
        }
        if case .none = line, offer == nil, let f = p?.flow, f.moment == .home, f.homeVariant != .done, let o = f.outside {
            outside = o
            outsideScaleS = OutsidePlan.scaleS(seconds: o.seconds, plannedS: f.prep.plannedS)
            handle = false
        }
    }

    /// A task earns a lane once it has taken this much of the interval.
    static let laneFloorS: Double = 15

    static func lanes(_ i: Flow.IntervalNow) -> [[Flow.Segment]] {
        var order: [String] = []
        var byTask: [String: [Flow.Segment]] = [:]
        for s in i.segments where s.kind == .branch {
            let task = s.line ?? ""
            if byTask[task] == nil { order.append(task) }
            byTask[task, default: []].append(s)
        }
        var out = order.compactMap { byTask[$0] }.filter { $0.reduce(0) { $0 + $1.end - $1.start } >= laneFloorS }
        // More tasks than lanes: the last lane holds the rest.
        if out.count > CompactIsland.maxLanes {
            let rest = out[(CompactIsland.maxLanes - 1)...].flatMap { $0 }.sorted { $0.start < $1.start }
            out = Array(out[..<(CompactIsland.maxLanes - 1)]) + [rest]
        }
        return out
    }

    var hasLine: Bool { if case .none = line { return outside != nil } else { return true } }
    var isMeeting: Bool { if case .meeting = line { return true } else { return false } }
    var shownLanes: Int { folded ? 0 : lanes.count }

    func rect(_ screen: ScreenInfo) -> CGRect {
        if closed != nil { return CompactIsland.closeRect(screen) }
        if target != nil { return CompactIsland.targetRect(screen) }
        if offer != nil { return CompactIsland.offerRect(screen, open: offerOpen) }
        return CompactIsland.rect(screen, line: hasLine, timer: timer, lanes: shownLanes, rest: rest)
    }

    /// How far down the island is the black strip when a slip of paper hangs from it; nil with none.
    func slipTop(_ screen: ScreenInfo) -> Double? {
        if closed != nil || target != nil { return CompactIsland.height(screen, line: true) }
        return offer != nil ? IslandLayout.headroom(screen) : nil
    }

    /// The island with every lane out, whatever the pointer does: what the fold is decided from.
    func fullRect(_ screen: ScreenInfo) -> CGRect {
        if closed != nil { return CompactIsland.closeRect(screen) }
        if target != nil { return CompactIsland.targetRect(screen) }
        if offer != nil { return CompactIsland.offerRect(screen, open: offerOpen) }
        return CompactIsland.rect(screen, line: hasLine, timer: timer, lanes: lanes.count, rest: rest)
    }
}

/// One object for every state. Collapsed: the notch with the robot in a wing to its
/// left and, while an interval or a break runs, the progress line under it, with a
/// lane per other task the time went to; at Home the robot alone, yellow once rest is
/// strong. Grown: the moment's view, all dark, its first row beside the notch. As it
/// grows the robot travels to the top left corner, onto the top row's robot.
struct IslandView: View {
    let model: StripModel
    let screen: ScreenInfo
    let expanded: Bool
    /// Height of the open content under the headroom, measured by the caller.
    let contentHeight: Double
    /// The pointer is near the collapsed island: its lanes are folded away.
    var folded = false
    /// How far right of the notch the open island is centered, as its window is placed;
    /// nil (a still) takes it from the payload.
    var openShift: Double? = nil
    let actions: StripActions

    @Environment(\.renderMode) private var mode
    @State private var contentShown: Bool
    /// Counts every open and close, so a fade-in scheduled by an open that has since
    /// closed again does nothing: `expanded` in that closure is the value it was made with.
    @State private var turn = 0
    /// The collapsed robot's nod, in degrees.
    @State private var nod: Double = 0

    init(model: StripModel, screen: ScreenInfo, expanded: Bool, contentHeight: Double, folded: Bool = false,
         openShift: Double? = nil, actions: StripActions) {
        self.model = model
        self.screen = screen
        self.expanded = expanded
        self.contentHeight = contentHeight
        self.folded = folded
        self.openShift = openShift
        self.actions = actions
        _contentShown = State(initialValue: expanded)
    }

    var body: some View {
        let state = CompactState(model.payload, face: model.ui.collapsedFace, folded: folded,
                                 offerChoice: model.ui.offerChoice, closed: model.ui.closeMoment,
                                 target: model.ui.targetMoment)
        let compact = state.rect(screen)
        let headroom = IslandLayout.headroom(screen)
        let openWidth = Double(FlowIsland.width(model: model, screen: screen))
        // With a notice's panel out, the open island grows to the right only (backlog 137).
        let openShift = self.openShift ?? Double(FlowIsland.shift(model: model, screen: screen))
        let w = expanded ? openWidth : compact.width
        let h = expanded ? headroom + contentHeight : compact.height
        let ear = IslandLayout.ear
        // The wing sits left of the notch, so the compact capsule is off the notch's centre.
        let compactShift = compact.midX - IslandLayout.centerX(screen)
        let shift = expanded ? openShift : compactShift
        ZStack(alignment: .top) {
            // Closed, the whole island is black; open, the strip beside the notch is, and the
            // sheet hangs from it. The offer and the rows hang from it the same way.
            Color.black.frame(height: expanded ? headroom : state.slipTop(screen) ?? h).frame(maxHeight: .infinity, alignment: .top)
            Sheet().frame(width: openWidth, height: contentHeight).offset(x: openShift, y: headroom).opacity(expanded ? 1 : 0)
            Clocked(payloadNow: model.payload?.now) { now in
                if let closed = state.closed {
                    CloseRow(moment: closed, state: state, screen: screen, now: now)
                } else if let target = state.target {
                    TargetRow(moment: target, state: state, screen: screen, now: now, flow: model.payload?.flow, ui: model.ui,
                              actions: actions)
                } else if let offer = state.offer, let rest = model.payload?.flow?.rest {
                    OfferView(offer: offer, rest: rest, ui: model.ui, actions: actions, now: now, tz: model.payload?.day?.tz,
                              screen: screen)
                } else {
                    CompactContent(state: state, screen: screen, now: now, tz: model.payload?.day?.tz)
                }
            }
            .offset(x: compactShift)
            .opacity(expanded ? 0 : 1)
            .allowsHitTesting(!expanded)
            FlowIsland(model: model, screen: screen, actions: actions)
                .offset(x: openShift)
                .opacity(contentShown ? 1 : 0)
                .allowsHitTesting(expanded)
            // The robot travels from its wing beside the notch to the top left corner,
            // growing to the top row's robot; it lands on that robot, which takes its
            // place as the content fades in. Closing runs it back. The robot stays white:
            // the yellow one no longer stands for strong rest (backlog 144), which the
            // screens between intervals say themselves. It still nods once as rest turns strong.
            let robotH = Double(TopRow<EmptyView, EmptyView>.robotHeight)
            let strongAtHome = !expanded && !state.hasLine && state.strong
            // While a gap in the interval waits for its answer, the collapsed robot is
            // asleep (backlog 101). Its artwork is wider by the z's: the head keeps its place.
            let asleep = !expanded && RobotPlan.asleep(model.payload?.flow)
            let zs = asleep ? CompactIsland.robotHeight * (61 - 37.9) / 50.9 / 2 : 0
            (asleep ? Artwork.robotAsleepWhite : Artwork.robotWhite).view(height: robotH)
                .rotationEffect(.degrees(nod), anchor: .bottom)
                .scaleEffect(expanded ? 1 : CompactIsland.robotHeight / robotH)
                .offset(x: expanded ? openShift - openWidth / 2 + FlowIsland.sidePad + Double(TopRow<EmptyView, EmptyView>.robotWidth) / 2
                                    : compactShift - compact.width / 2 + CompactIsland.wing / 2 + zs,
                        y: (headroom - robotH) / 2)
                // The close's row and the target's row draw the strip's robot themselves: it hops, or nods.
                .opacity(expanded && contentShown || !expanded && (state.closed != nil || state.target != nil) ? 0 : 1)
                .allowsHitTesting(false)
                .onChange(of: strongAtHome) { _, now in
                    guard now, mode == .live else { return }
                    withAnimation(.easeOut(duration: 0.16)) { nod = 14 }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                        withAnimation(.spring(duration: 0.35, bounce: 0.4)) { nod = 0 }
                    }
                }
        }
        .environment(\.colorScheme, .dark)
        .frame(width: max(w, openWidth) + 2 * abs(openShift) + 2 * IslandLayout.ear, height: max(h, headroom + contentHeight), alignment: .top)
        .mask(alignment: .top) {
            NotchShape(bottomRadius: expanded || state.slipTop(screen) != nil ? 0 : IslandLayout.compactRadius, ear: ear)
                .frame(width: w + 2 * ear, height: h)
                .offset(x: shift)
        }
        .animation(mode == .live ? IslandMotion.grow : nil, value: expanded)
        .animation(mode == .live ? IslandMotion.grow : nil, value: w)
        .animation(mode == .live ? IslandMotion.grow : nil, value: shift)
        .animation(mode == .live ? IslandMotion.grow : nil, value: h)
        .onChange(of: expanded) { _, now in
            turn += 1
            if now {
                let opened = turn
                DispatchQueue.main.asyncAfter(deadline: .now() + IslandMotion.contentDelay) {
                    if turn == opened { withAnimation(IslandMotion.contentIn) { contentShown = true } }
                }
            } else {
                withAnimation(IslandMotion.contentOut) { contentShown = false }
            }
        }
    }
}

/// A row that hangs from the closed island for a moment: the strip with its robot and
/// the interval's line, as the closed island has them, and one row of paper under it.
struct SlipRow<Robot: View, Content: View>: View {
    let state: CompactState
    let screen: ScreenInfo
    let now: Double
    let width: Double
    @ViewBuilder let robot: () -> Robot
    @ViewBuilder let content: () -> Content

    var body: some View {
        let headroom = IslandLayout.headroom(screen), top = CompactIsland.height(screen, line: true)
        ZStack(alignment: .topLeading) {
            Sheet(reach: 44).frame(width: width, height: CompactIsland.closeRow).offset(y: top)
            robot().frame(width: CompactIsland.wing, height: headroom)
            if case .interval(let i) = state.line {
                EdgeMiniLine(interval: i, strong: state.strong, width: width, now: now).offset(y: top - EdgeMiniLine.height)
            }
            HStack(spacing: 0) { content() }
                .lineLimit(1)
                .padding(.horizontal, CompactIsland.offerSide)
                .frame(width: width, height: CompactIsland.closeRow)
                .offset(y: top)
        }
        .frame(width: width, height: top + CompactIsland.closeRow, alignment: .topLeading)
    }
}

/// The close's row (backlog 125): the strip's robot turns yellow and hops over a few
/// thrown squares; on the paper a check and the session's name, which is crossed out as
/// the row settles, and at the right the work in progress stepping down. The row takes
/// no click and no key.
struct CloseRow: View {
    let moment: CloseMoment
    let state: CompactState
    let screen: ScreenInfo
    let now: Double

    @Environment(\.renderMode) private var mode
    @State private var hop: CGFloat = 0
    @State private var thrown = false

    var body: some View {
        let settled = moment.settled
        let still = mode == .still
        SlipRow(state: state, screen: screen, now: now, width: CompactIsland.closeWidth) {
            ZStack {
                Confetti().frame(width: 60, height: 30)
                    .scaleEffect(still || thrown ? 1 : 0.3)
                    .opacity(settled ? 0 : 1)
                Artwork.robotHappyYellow.view(height: CompactIsland.robotHeight)
                    .offset(y: still ? (settled ? 0 : -3) : hop)
            }
        } content: {
            CheckIcon(color: Paper.ink)
            Text(moment.name).font(WER.words(13, .semibold)).foregroundStyle(Paper.ink)
                .truncationMode(.tail)
                .strikethrough(settled, color: Paper.ink)
                .capMiddle(Faces.sans(.semibold), 13).padding(.leading, 10)
            Spacer(minLength: 12)
            HStack(alignment: .center, spacing: 6) {
                if !settled {
                    Text("\(moment.openBefore)").font(WER.figure(13, .semibold)).foregroundStyle(Paper.ink3)
                        .strikethrough(true, color: Paper.ink3).capMiddle(Faces.mono(.semibold), 13)
                }
                Text("\(moment.open)").font(WER.figure(13, .semibold)).foregroundStyle(Paper.ink).capMiddle(Faces.mono(.semibold), 13)
                Text("WIP").font(WER.figure(10, .medium)).tracking(0.8).foregroundStyle(Paper.ink3).capMiddle(Faces.mono(.medium), 10)
            }
            .fixedSize()
        }
        .animation(still ? nil : .easeOut(duration: 0.25), value: settled)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Closed \(moment.name). \(moment.open) in progress.")
        .onAppear {
            guard !still else { return }
            withAnimation(.easeOut(duration: 0.3)) { thrown = true }
            // Two small hops, and down.
            for (n, at) in [0.05, 0.4].enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + at) {
                    withAnimation(.easeOut(duration: 0.12)) { hop = n == 0 ? -5 : -3 }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.13) {
                        withAnimation(.spring(duration: 0.3, bounce: 0.5)) { hop = 0 }
                    }
                }
            }
        }
    }
}

/// A few squares of the kit's yellow and white, thrown from the robot.
struct Confetti: View {
    var body: some View {
        Canvas { ctx, size in
            let m = CGPoint(x: size.width / 2, y: size.height / 2)
            let bits: [(CGFloat, CGFloat, CGFloat, Bool, Double)] = [
                (-19, -3, 3.5, true, 20), (-14, 9, 2.5, false, -15), (-24, 6, 2, true, 40), (17, -5, 3, false, 30),
                (22, 5, 3.5, true, -25), (14, 11, 2, true, 10), (-9, -9, 2, false, 45), (9, -10, 2.5, true, -40),
            ]
            for (dx, dy, s, yellow, turn) in bits {
                var c = ctx
                c.translateBy(x: m.x + dx, y: m.y + dy)
                c.rotate(by: .degrees(turn))
                c.fill(Path(CGRect(x: -s / 2, y: -s / 2, width: s, height: s)), with: .color(yellow ? WER.yellow : WER.ink))
            }
        }
        .accessibilityHidden(true)
    }
}

/// The collapsed content: the robot in the left wing, the timer in a right wing when
/// the preference is on, and the progress line in a strip under the notch.
struct CompactContent: View {
    let state: CompactState
    let screen: ScreenInfo
    let now: Double
    let tz: String?

    var body: some View {
        let headroom = Island2Layout.headroom(screen)
        let width = CompactIsland.width(screen, timer: state.timer, rest: state.rest)
        let notch = Island2Layout.notchWidth(screen)
        ZStack(alignment: .topLeading) {
            if state.rest, !state.isMeeting {
                // Rest's cup, right of what the setting shows (backlog 104), on the
                // robot's head as the ring is.
                RestMark(size: CGFloat(CompactIsland.restMark), level: state.restLevel)
                    .frame(width: width - 8, height: headroom, alignment: .trailing)
                    .offset(y: CompactIsland.headDrop)
                    .help("Rest due")
            }
            if case .rest(let level) = state.face {
                // The cup as the face itself, through the whole interval from empty.
                RestMark(size: CGFloat(CompactIsland.restMark), level: level)
                    .frame(width: CompactIsland.timerWing - 8, height: headroom, alignment: .trailing)
                    .offset(x: CompactIsland.wing + notch, y: CompactIsland.headDrop)
                    .help("Rest due")
            } else if case .ring(let share) = state.face {
                // On the robot's head, not on its artwork with the antenna (backlog 109).
                FocusRingView(share: share)
                    .frame(width: CompactIsland.timerWing - 8, height: headroom, alignment: .trailing)
                    .offset(x: CompactIsland.wing + notch, y: CompactIsland.headDrop)
                    .help("\(IntervalFigures.percent(share))% of this interval on its session")
            } else if state.face == .timer, let text = timerText {
                // Beside the notch the island is part of the menu bar: its text is the system's.
                Text(text)
                    .font(.system(size: NSFont.menuBarFont(ofSize: 0).pointSize).monospacedDigit())
                    .foregroundStyle(restColor)
                    .lineLimit(1)
                    .frame(width: CompactIsland.timerWing - 8 + (state.isMeeting ? CompactIsland.restWing : 0), height: headroom, alignment: .trailing)
                    .offset(x: CompactIsland.wing + notch)
            }
            if case .interval(let i) = state.line {
                EdgeCompactContent(state: state, interval: i, screen: screen, now: now)
            } else if let o = state.outside {
                EdgeOutline(seconds: o.seconds, scaleS: state.outsideScaleS, width: width)
                    .offset(y: CompactIsland.height(screen, line: true) - EdgeMiniLine.thickness)
                    .help("\(FlowFmt.minutes(o.seconds)) min on \(o.name), outside an interval")
            } else if case .meeting(let m) = state.line {
                MeetingIcon(color: WER.ink, size: 13)
                    .frame(width: 22, height: headroom)
                    .offset(x: CompactIsland.wing + notch + 2, y: CompactIsland.headDrop / 2)
                MeetingLine(meeting: m, width: width, now: now)
                    .offset(y: CompactIsland.height(screen, line: true) - MeetingLine.height)
            } else if case .rest(let b) = state.line, b.uncovered == true {
                RestLine(now: b, width: width, at: now).offset(y: CompactIsland.height(screen, line: true) - RestLine.height)
            } else if state.hasLine {
                MiniLine(state: state, width: CompactIsland.lineWidth(screen), thickness: CompactIsland.lineThickness,
                         marks: true, now: now)
                    .offset(x: CompactIsland.wing + CompactIsland.lineInset, y: headroom + CompactIsland.lineTop - 2)
            }
        }
        .frame(width: width, height: CompactIsland.height(screen, line: state.hasLine, lanes: state.shownLanes), alignment: .topLeading)
    }

    private var timerText: String? {
        switch state.line {
        case .interval(let i):
            let elapsed = now - i.start
            if let g = i.graceUntil { return FlowFmt.left(g - now) }
            return i.mode == .timebox ? FlowFmt.left(i.plannedS - elapsed) : FlowFmt.elapsed(elapsed)
        case .rest(let b):
            return b.plannedEnd > b.start ? FlowFmt.left(b.plannedEnd - now) : FlowFmt.elapsed(now - b.start)
        case .meeting(let m):
            return FlowFmt.elapsed(now - m.start)
        case .none:
            return nil
        }
    }

    private var restColor: Color { if case .rest = state.line { return WER.rest } else { return Color(nsColor: .labelColor) } }
}

/// The progress line under the notch, with no numbers: the interval so far in yellow
/// with grey where time went elsewhere, a mark at its start and at its end or target;
/// what is still ahead breathes white once rest due is strong. During a break the line
/// fills white.
struct MiniLine: View {
    let state: CompactState
    let width: Double
    let thickness: Double
    let marks: Bool
    let now: Double

    var body: some View {
        let markH = marks ? CompactIsland.markHeight : thickness
        ZStack(alignment: .topLeading) {
            switch state.line {
            case .interval(let i):
                let axis = IntervalAxis(interval: i, now: now, width: width)
                let nowX = axis.x(now)
                RoundedRectangle(cornerRadius: thickness / 2).fill(WER.ink.opacity(0.22))
                    .place(x: 0, y: 2, width: width, height: thickness)
                if state.strong, width > nowX {
                    NowLine(color: WER.rest).clipShape(RoundedRectangle(cornerRadius: thickness / 2))
                        .place(x: nowX, y: 2, width: width - nowX, height: thickness)
                }
                ForEach(i.segments.indices, id: \.self) { n in
                    let seg = i.segments[n]
                    let x = axis.x(seg.start), w = axis.x(min(seg.end, now)) - x
                    switch seg.kind {
                    case .main, .glance: Rectangle().fill(WER.interval).place(x: x, y: 2, width: w, height: thickness)
                    case .branch: Rectangle().fill(WER.ink3).place(x: x, y: 2, width: w, height: thickness)
                    case .pending, .away: EmptyView()
                    }
                }
                if marks {
                    Rectangle().fill(WER.ink3).place(x: -1, y: 0, width: 1, height: markH)
                    Rectangle().fill(WER.ink3).place(x: min(axis.plannedX, width), y: 0, width: 1, height: markH)
                }
            case .rest(let b):
                let planned = b.plannedEnd - b.start
                let share = planned > 0 ? min(1, max(0, (now - b.start) / planned)) : 1
                RoundedRectangle(cornerRadius: thickness / 2).fill(WER.ink.opacity(0.22))
                    .place(x: 0, y: 2, width: width, height: thickness)
                RoundedRectangle(cornerRadius: thickness / 2).fill(WER.rest)
                    .place(x: 0, y: 2, width: width * share, height: thickness)
            case .meeting, .none:
                EmptyView()
            }
        }
        .frame(width: width, height: markH, alignment: .topLeading)
    }
}

/// A running meeting on the collapsed island: its hatch from wall to wall, over a track.
/// Asked whether it is over, the hatch is yellow.
struct MeetingLine: View {
    let meeting: Flow.MeetingNow
    let width: Double
    let now: Double
    static let height: Double = 7

    var body: some View {
        let share = min(1, max(0.02, (now - meeting.start) / max(60, meeting.end - meeting.start)))
        ZStack(alignment: .leading) {
            Rectangle().fill(WER.ink.opacity(0.2))
            Hatch(color: meeting.ask == nil ? WER.ink : WER.yellow, line: 2.5, period: 4).frame(width: width * share)
        }
        .frame(width: width, height: Self.height)
    }
}

/// A committed break with its cover lifted for Skydive: what has gone in pink.
/// The hand at the Mac eats into it from the right in yellow, and breaks it when full.
struct RestLine: View {
    let now: Flow.BreakNow
    let width: Double
    let at: Double
    static let height: Double = 7

    var body: some View {
        let gone = min(1, max(0, (at - now.start) / max(1, now.plannedEnd - now.start)))
        ZStack(alignment: .leading) {
            Rectangle().fill(WER.ink.opacity(0.2))
            Rectangle().fill(WER.rest).frame(width: width * gone)
            Rectangle().fill(WER.yellow).frame(width: width * min(1, now.broken ?? 0)).frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(width: width, height: Self.height)
    }
}
