import AppKit
import WERCore
import WERStrip
import SwiftUI

// The target's moment and the line past it (backlogs 143 and 111,
// docs/plans/2026-11-26-island-design-pass.md). At the instant an interval with no box
// reaches its target, the closed island is a row for a few seconds, with a sound. Then
// the line leaves the island on the right and grows with the time over.

// MARK: The target's row

/// The target's row: for ten seconds a row of paper hangs from the closed island. The
/// strip's robot nods once over the full line; on the paper a check and the plan's
/// minutes, and at the right the rest due behind its cup and End, which ends the
/// interval at the mark. Once rest is strong, Break stands in End's place, in pink.
/// A click anywhere else on the row opens the running view. It needs no click: it folds
/// away and the interval runs on.
struct TargetRow: View {
    let moment: TargetMoment
    let state: CompactState
    let screen: ScreenInfo
    let now: Double
    let flow: Flow?
    let ui: IslandUI
    let actions: StripActions

    @Environment(\.renderMode) private var mode
    @State private var nod: Double = 0

    var body: some View {
        let strong = flow?.rest.strong ?? false
        SlipRow(state: state, screen: screen, now: now, width: CompactIsland.targetWidth) {
            Artwork.robotWhite.view(height: CompactIsland.robotHeight).rotationEffect(.degrees(nod), anchor: .bottom)
        } content: {
            CheckIcon(color: Paper.ink)
            Text("\(Int((moment.plannedS / 60).rounded())) min").font(WER.words(13, .semibold)).foregroundStyle(Paper.ink)
                .capMiddle(Faces.sans(.semibold), 13).padding(.leading, 10)
            Spacer(minLength: 8)
            if let rest = flow?.rest, strong || rest.dueS >= 60 { RestFigureSmall(rest: rest, ink: Paper.ink) }
            if strong {
                Button("Break") {
                    ui.targetMoment = nil
                    actions.restTake(commit: ui.breakCommitted)
                }
                .buttonStyle(.paper(.rest, small: true))
                .help(ui.breakCommitted ? "End the interval here and take a committed break" : "End the interval here and take a break")
                .accessibilityIdentifier("usage:target.break")
                .padding(.leading, 12)
            } else {
                Button("End") {
                    ui.targetMoment = nil
                    actions.endInterval()
                }
                .buttonStyle(.paper(small: true))
                .help("End the interval at its target; the session stays open")
                .accessibilityIdentifier("usage:target.end")
                .padding(.leading, 12)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            ui.targetMoment = nil
            actions.openIsland()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Target reached")
        .onAppear {
            guard mode == .live else { return }
            withAnimation(.easeOut(duration: 0.16)) { nod = 14 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                withAnimation(.spring(duration: 0.35, bounce: 0.4)) { nod = 0 }
            }
        }
    }
}

// MARK: The line past its target

/// The time past the target, outside the closed island (backlog 111): a black sleeve
/// under the menu bar, the island's lower edge stretched to the right, with the line
/// running on in it at the island's own scale. A white mark stands at the island's
/// edge, where the target is. Near the pointer, and under an open island, it pulls
/// back to a stub. The sleeve starts under the island's rounded corner and carries the
/// island's own line across it, so the two read as one.
struct OverTail: View {
    let interval: Flow.IntervalNow
    let now: Double
    /// The closed island's width, which stands for the plan, and the room right of it.
    let islandWidth: Double
    let room: Double
    /// Pulled back to its stub: the pointer is near, or the island is open.
    let pulled: Bool

    @Environment(\.renderMode) private var mode

    /// How far the sleeve reaches left under the island's corner.
    static let overlap = IslandLayout.compactRadius
    /// The sleeve past the line's front.
    static let lead: Double = 6

    var body: some View {
        let target = interval.start + interval.plannedS
        let over = OverLine(plannedS: interval.plannedS, overS: now - target, islandWidth: islandWidth,
                            room: room - Self.lead)
        let shown = pulled ? min(OverLine.stub, over.length) : over.length
        let h = OverLine.sleeve, t = EdgeMiniLine.thickness, lap = Self.overlap
        ZStack(alignment: .topLeading) {
            UnevenRoundedRectangle(bottomTrailingRadius: 7).fill(Color.black)
                .frame(width: lap + shown + Self.lead, height: h)
            // The island's own line under its corner: the plan, a storey taller.
            Rectangle().fill(WER.interval)
                .place(x: 0, y: h - t - EdgeMiniLine.rises[1], width: lap, height: t + EdgeMiniLine.rises[1])
            // The time over, in the colors it has inside: yellow on the session, grey elsewhere.
            ZStack(alignment: .topLeading) {
                ForEach(interval.segments.indices, id: \.self) { n in
                    let seg = interval.segments[n]
                    let a = over.x(max(seg.start, target) - target), b = over.x(min(seg.end, now) - target)
                    if seg.end > target, b > a {
                        switch seg.kind {
                        case .main, .glance: Rectangle().fill(WER.interval).place(x: a, y: 0, width: b - a, height: t)
                        case .branch: Rectangle().fill(WER.ink3).place(x: a, y: 0, width: b - a, height: t)
                        case .pending:
                            IdleOutline(round: false, line: 1.5)
                                .stroke(WER.interval, style: StrokeStyle(lineWidth: 1.5, lineCap: .butt, lineJoin: .round))
                                .place(x: a, y: 0, width: max(2, b - a), height: t)
                        case .away: EmptyView()
                        }
                    }
                }
                // Folded at the screen's edge: a notch at each plan's length over.
                ForEach(over.notches, id: \.self) { x in
                    Rectangle().fill(Color.black).place(x: x - 0.75, y: 0, width: 1.5, height: t)
                }
            }
            .frame(width: max(0, over.length), height: t, alignment: .topLeading)
            .mask(alignment: .leading) {
                UnevenRoundedRectangle(bottomTrailingRadius: t / 2, topTrailingRadius: t / 2).frame(width: shown, height: t)
            }
            .offset(x: lap, y: h - t)
            // The target, at the island's edge.
            Rectangle().fill(Color.white).place(x: lap - 1, y: 0, width: 2, height: h)
        }
        .frame(width: lap + max(shown, over.length) + Self.lead, height: h, alignment: .topLeading)
        .animation(mode == .live ? .spring(duration: 0.3, bounce: 0.1) : nil, value: pulled)
        .accessibilityHidden(true)
    }
}

/// What the tail's window draws for one screen: the line past its target right of the
/// closed island, when there is one. The window starts at the notch's right edge and
/// runs to the screen's; it lets every click through.
struct OverTailRoot: View {
    let model: StripModel
    let screenID: UInt32
    let screen: ScreenInfo

    @Environment(\.renderMode) private var mode

    /// The window's height: the sleeve, and the lanes the island can grow by.
    static var height: Double {
        OverLine.sleeve + Double(CompactIsland.maxLanes) * (CompactIsland.laneThickness + CompactIsland.laneGap) + 4
    }

    /// Where the window's left edge stands on the screen (AppKit x): the notch's right edge.
    static func left(_ s: ScreenInfo) -> Double { IslandLayout.centerX(s) + Island2Layout.notchWidth(s) / 2 }

    var body: some View {
        let state = CompactState(model.payload, face: model.ui.collapsedFace, folded: model.foldedScreens.contains(screenID),
                                 offerChoice: model.ui.offerChoice, closed: model.ui.closeMoment, 
                                 target: model.ui.targetMoment)
        let island = state.rect(screen)
        let expanded = model.expandedScreen == screenID
        Clocked(payloadNow: model.payload?.now) { now in
            if case .interval(let i) = state.line, state.closed == nil, state.target == nil, OverLine.applies(i, now: now) {
                OverTail(interval: i, now: now, islandWidth: island.width, room: screen.frame.maxX - island.maxX - 8,
                         pulled: expanded || model.overFoldedScreens.contains(screenID))
                    .offset(x: island.maxX - Self.left(screen) - OverTail.overlap,
                            y: island.height - Island2Layout.headroom(screen) - OverLine.sleeve)
                    .opacity(expanded ? 0 : 1)
                    .animation(mode == .live ? IslandMotion.grow : nil, value: island.height)
                    .animation(mode == .live ? IslandMotion.grow : nil, value: island.width)
                    .animation(mode == .live ? .easeOut(duration: 0.15) : nil, value: expanded)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .environment(\.colorScheme, .dark)
        .allowsHitTesting(false)
    }
}
