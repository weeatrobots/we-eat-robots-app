import WERCore
import WERStrip
import SwiftUI

/// The running interval's line on the island's bottom edge, from wall to wall
/// (`EdgeAxis`). The right wall is a Timebox's end or a Sprint's target. Past its
/// target a Sprint's line rescales: the planned part rises a storey and the time past
/// it runs on at the line's height, with room on the right. The front of the line tells the mode: square in a Timebox, round
/// in a Sprint. The island's corners cut the line as they cut the island.
@MainActor
enum EdgeLine {
    /// How far each storey rises above the line.
    static func rise(_ storey: Int, of rises: [Double]) -> Double { rises[min(max(storey, 0), rises.count - 1)] }

    /// Whether piece `k` of segment `n` is the line's front in a Sprint, which is drawn
    /// round. The last segment is the front even when its end trails the clock: the
    /// live island's clock runs ahead of the payload between polls.
    static func roundFront(_ i: Flow.IntervalNow, segment n: Int, piece k: Int, of count: Int) -> Bool {
        i.mode == .sprint && n == i.segments.count - 1 && k == count - 1
    }

    /// One stretch of the line: square, or round at the front of a Sprint.
    @ViewBuilder
    static func piece(_ p: EdgeAxis.Piece, color: Color, round: Bool, bottom: Double, thickness: Double, rises: [Double]) -> some View {
        let h = thickness + rise(p.storey, of: rises)
        let r = round ? h / 2 : 0
        UnevenRoundedRectangle(bottomTrailingRadius: r, topTrailingRadius: r).fill(color)
            .place(x: p.x, y: bottom - h, width: p.width, height: h)
    }

    /// An unanswered gap (backlog 108): the line runs on as a yellow outline from the
    /// last input, open where it joins the line, until "still here" fills it or "I
    /// left" takes it away. Grey outlines stay for work outside an interval.
    @ViewBuilder
    static func idlePiece(_ p: EdgeAxis.Piece, round: Bool, bottom: Double, thickness: Double, rises: [Double]) -> some View {
        let h = thickness + rise(p.storey, of: rises)
        IdleOutline(round: round, line: 1.5).stroke(WER.interval, style: StrokeStyle(lineWidth: 1.5, lineCap: .butt, lineJoin: .round))
            .place(x: p.x, y: bottom - h, width: max(2, p.width), height: h)
    }
}

/// The top, the front and the bottom of a stretch, drawn inside its frame; the left
/// stays open so the outline runs on from the filled line.
struct IdleOutline: Shape {
    let round: Bool
    let line: Double

    func path(in rect: CGRect) -> Path {
        let i = line / 2
        let top = rect.minY + i, bottom = rect.maxY - i, right = rect.maxX - i
        let r = round ? min((bottom - top) / 2, max(0, right - rect.minX)) : min(1.5, max(0, right - rect.minX))
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: top))
        p.addLine(to: CGPoint(x: right - r, y: top))
        p.addQuadCurve(to: CGPoint(x: right, y: top + r), control: CGPoint(x: right, y: top))
        p.addLine(to: CGPoint(x: right, y: bottom - r))
        p.addQuadCurve(to: CGPoint(x: right - r, y: bottom), control: CGPoint(x: right, y: bottom))
        p.addLine(to: CGPoint(x: rect.minX, y: bottom))
        return p
    }
}

/// The collapsed island's line.
struct EdgeMiniLine: View {
    let interval: Flow.IntervalNow
    let strong: Bool
    let width: Double
    let now: Double

    static let thickness: Double = 5
    static let rises: [Double] = [0, 3, 5.5]
    static var height: Double { thickness + rises[rises.count - 1] }

    var body: some View {
        // Past a Sprint's target the width stays the plan: the time over runs on outside
        // the island (backlog 111).
        let axis = EdgeAxis(interval: interval, now: now, width: width, overOutside: true)
        let t = Self.thickness, bottom = Self.height
        ZStack(alignment: .topLeading) {
            Rectangle().fill(WER.ink.opacity(0.24)).place(x: 0, y: bottom - t, width: width, height: t)
            // Rest due is strong: what is still ahead on the line breathes white.
            if strong, width > axis.frontX {
                NowLine(color: WER.rest)
                    .place(x: axis.frontX, y: bottom - t, width: width - axis.frontX, height: t)
            }
            ForEach(interval.segments.indices, id: \.self) { n in
                let seg = interval.segments[n]
                if seg.kind == .main || seg.kind == .branch || seg.kind == .glance {
                    let ps = axis.pieces(seg.start, seg.end)
                    ForEach(ps.indices, id: \.self) { k in
                        EdgeLine.piece(ps[k], color: seg.kind == .branch ? WER.ink3 : WER.interval, round: EdgeLine.roundFront(interval, segment: n, piece: k, of: ps.count),
                                       bottom: bottom, thickness: t, rises: Self.rises)
                    }
                } else if seg.kind == .pending {
                    let ps = axis.pieces(seg.start, seg.end)
                    ForEach(ps.indices, id: \.self) { k in
                        EdgeLine.idlePiece(ps[k], round: EdgeLine.roundFront(interval, segment: n, piece: k, of: ps.count),
                                           bottom: bottom, thickness: t, rises: Self.rises)
                    }
                }
            }
            // A glance leaves the line whole: a dot over its moment (backlog 117).
            ForEach(interval.segments.indices, id: \.self) { n in
                let seg = interval.segments[n]
                if seg.kind == .glance, let p = axis.pieces(seg.start, seg.end).first {
                    GlanceDot(piece: p, bottom: bottom, thickness: t, rises: Self.rises, width: width)
                }
            }
        }
        .frame(width: width, height: bottom, alignment: .topLeading)
    }
}

/// One other task's stretches of the interval, in a lane over the line at its scale.
struct EdgeLane: View {
    let segments: [Flow.Segment]
    let axis: EdgeAxis

    var body: some View {
        let t = CompactIsland.laneThickness
        ZStack(alignment: .topLeading) {
            Rectangle().fill(WER.ink.opacity(0.14)).place(x: 0, y: 0, width: axis.width, height: t)
            ForEach(segments.indices, id: \.self) { n in
                let ps = axis.pieces(segments[n].start, segments[n].end)
                ForEach(ps.indices, id: \.self) { k in
                    Rectangle().fill(WER.ink2).place(x: ps[k].x, y: 0, width: max(2, ps[k].width), height: t)
                }
            }
        }
        .frame(width: axis.width, height: t, alignment: .topLeading)
    }
}

/// The collapsed island while an interval runs: the line on the bottom edge and the
/// lanes of other tasks stacked upward out of it.
struct EdgeCompactContent: View {
    let state: CompactState
    let interval: Flow.IntervalNow
    let screen: ScreenInfo
    let now: Double

    var body: some View {
        let width = CompactIsland.width(screen, timer: state.timer, rest: state.rest)
        let height = CompactIsland.height(screen, line: true, lanes: state.shownLanes)
        let axis = EdgeAxis(interval: interval, now: now, width: width, overOutside: true)
        let pitch = CompactIsland.laneThickness + CompactIsland.laneGap
        ZStack(alignment: .topLeading) {
            if !state.folded {
                ForEach(state.lanes.indices, id: \.self) { n in
                    EdgeLane(segments: state.lanes[n], axis: axis)
                        .offset(y: height - EdgeMiniLine.thickness - 4 - Double(n + 1) * pitch)
                        .transition(.opacity)
                }
            }
            EdgeMiniLine(interval: interval, strong: state.strong, width: width, now: now)
                .offset(y: height - EdgeMiniLine.height)
        }
        .frame(width: width, height: height, alignment: .topLeading)
    }
}

/// Work outside an interval on the collapsed island (backlog 071): the interval's line
/// along the bottom edge as an outline, with no fill and no yellow. Yellow stays the
/// color of an interval.
struct EdgeOutline: View {
    let seconds: Double
    /// The length the island's width stands for.
    let scaleS: Double
    let width: Double

    var body: some View {
        let t = EdgeMiniLine.thickness
        let w = max(4, min(1, seconds / max(1, scaleS)) * width)
        // Open at the island's left wall: the top, the front, and the bottom are drawn.
        Canvas { ctx, _ in
            var p = Path()
            p.move(to: CGPoint(x: 0, y: 0.75))
            p.addLine(to: CGPoint(x: w - 3, y: 0.75))
            p.addQuadCurve(to: CGPoint(x: w - 0.75, y: t / 2), control: CGPoint(x: w - 0.75, y: 0.75))
            p.addQuadCurve(to: CGPoint(x: w - 3, y: t - 0.75), control: CGPoint(x: w - 0.75, y: t - 0.75))
            p.addLine(to: CGPoint(x: 0, y: t - 0.75))
            ctx.stroke(p, with: .color(WER.ink2), style: StrokeStyle(lineWidth: 1.5, lineCap: .butt, lineJoin: .round))
        }
        .frame(width: width, height: t, alignment: .topLeading)
    }
}
