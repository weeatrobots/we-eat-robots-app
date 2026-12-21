import AppKit
import WERCore
import WERStrip
import SwiftUI

// The day as one line with its hours, and what a block of it opens to (backlog 182).

/// The day so far and what it still holds. Work stands on the line: an interval tall
/// and yellow, a meeting hatched, work outside an interval low and black. Rest hangs
/// under it in pink. What has happened has a grey ground and a solid line; what comes
/// is dashed. On Home a click on a block opens it, and the interval being set up
/// shows as a dashed block from now.
struct DayLine: View {
    let c: FlowContext
    let width: CGFloat
    /// The blocks that open; none where the line only shows the day.
    var blocks: [Breakdown] = []
    var open: Breakdown? = nil
    /// The next interval's length while it is being set, in minutes.
    var next: Double? = nil
    /// Now's clock over its mark; off where the screen's own timer is that clock.
    var clock = true
    var pick: (Breakdown) -> Void = { _ in }

    static let base: CGFloat = 46
    static let plain: CGFloat = 70
    static let fan: CGFloat = 20
    private static let blockH: CGFloat = 15
    private static let hourW: Double = 35

    static func height(open: Bool) -> CGFloat { plain + (open ? fan : 0) }

    var body: some View {
        let f = c.flow, base = Self.base
        let start = f.today.dayStart > 0 ? f.today.dayStart : (f.dayLine.first?.start ?? c.now)
        let ahead = (f.later ?? f.ahead ?? []).filter { $0.end > c.now }
        let last = ([f.finish.at ?? 0] + ahead.map(\.end) + [c.now + (next ?? 0) * 60]).max()
        let axis = WholeDayAxis(dayStart: start, now: c.now, finish: last, tzOffset: c.tzOffset, width: Double(width))
        let nowX = axis.x(c.now)
        let height = Self.height(open: open != nil)
        let stretches = blocks.filter { $0.kind == .outside }
        ZStack(alignment: .topLeading) {
            Rectangle().fill(Paper.ink.opacity(0.07)).place(x: 0, y: Double(base) - 22, width: nowX, height: 31)
            if let open {
                Path { p in
                    // Straight down past the hours, then out to the panel's corners.
                    let a = max(0.75, axis.x(open.start)), b = min(Double(width) - 0.75, max(axis.x(min(open.end, c.now)), a + 3))
                    p.move(to: CGPoint(x: a, y: Double(base))); p.addLine(to: CGPoint(x: a, y: Double(Self.plain)))
                    p.addLine(to: CGPoint(x: 0.75, y: Double(height)))
                    p.move(to: CGPoint(x: b, y: Double(base))); p.addLine(to: CGPoint(x: b, y: Double(Self.plain)))
                    p.addLine(to: CGPoint(x: Double(width) - 0.75, y: Double(height)))
                }
                .stroke(Paper.ink, lineWidth: Paper.line)
            }
            Rectangle().fill(Paper.ink).place(x: 0, y: Double(base) - 0.75, width: nowX, height: 1.5)
            Dashes(color: Paper.ink, on: 3, off: 3).place(x: nowX, y: Double(base) - 0.75, width: Double(width) - nowX, height: 1.5)
            hours(axis)
            ForEach(f.dayLine.indices, id: \.self) { i in
                let s = f.dayLine[i], x = axis.x(s.start), w = max(2, axis.x(min(s.end, c.now)) - x)
                switch s.kind {
                case .interval:
                    let on = open.map { $0.kind != .outside && abs($0.start - s.start) < 1 } ?? false
                    block(Rectangle().fill(Paper.yellow), x, w, edge: on ? 2.5 : 1.5)
                case .meeting: block(Hatch(color: Paper.ink, line: 1.5, period: 3.5).background(Paper.ground), x, w, edge: 1.5)
                case .rest: Rectangle().fill(Paper.pink).place(x: x, y: Double(base) + 0.75, width: max(3, w), height: 7)
                case .screen, .task: Rectangle().fill(Paper.ink).place(x: x, y: Double(base) - 3.75, width: w, height: 3)
                case .away: EmptyView()
                }
            }
            ForEach(stretches, id: \.id) { s in
                let x = axis.x(s.start)
                Rectangle().fill(Paper.ink).place(x: x, y: Double(base) - 7.75, width: max(3, axis.x(min(s.end, c.now)) - x), height: 7)
            }
            ForEach(ahead.indices, id: \.self) { i in
                let from = max(c.now, ahead[i].start), x = axis.x(from)
                block(Hatch(color: Paper.ink, line: 1.5, period: 3.5).background(Paper.ground), x, max(3, axis.x(ahead[i].end) - x), edge: 1.5)
            }
            if let next {
                Rectangle().fill(Paper.yellow.opacity(0.55))
                    .overlay(Rectangle().strokeBorder(Paper.ink, style: StrokeStyle(lineWidth: 1.5, dash: [3, 2.5])))
                    .place(x: nowX + 1.5, y: Double(base - Self.blockH) - 0.25, width: max(4, axis.x(c.now + next * 60) - nowX), height: Double(Self.blockH))
            }
            Rectangle().fill(Paper.ink).place(x: nowX - 1.25, y: Double(base) - 24, width: 2.5, height: 36)
            if let at = f.finish.at {
                Button { FinishControl.toggle(c) } label: { StopIcon(mode: f.finish.mode, color: Paper.ink).contentShape(Rectangle()) }
                    .buttonStyle(.plain).offset(x: min(axis.x(at), Double(width) - 12), y: Double(base) - 22)
            }
            names(axis, nowX: nowX, next: ahead.first { $0.start > c.now })
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .contentShape(Rectangle())
        .onTapGesture(coordinateSpace: .local) { at in
            guard !blocks.isEmpty, at.y < Self.plain else { return }
            let perPoint = (axis.end - axis.start) / Double(width)
            if let hit = DayBlocks.hit(blocks, at: axis.start + Double(at.x) * perPoint, slopS: 5 * perPoint) { pick(hit) }
        }
        .accessibilityIdentifier("usage:day.block")
    }

    private func block<V: View>(_ v: V, _ x: Double, _ w: Double, edge: CGFloat) -> some View {
        v.overlay(Rectangle().strokeBorder(Paper.ink, lineWidth: w > 4 ? edge : 0))
            .place(x: x, y: Double(Self.base - Self.blockH) - 0.25, width: w, height: Double(Self.blockH))
    }

    /// A tick at every hour, and a clock under as many as have room.
    private func hours(_ axis: WholeDayAxis) -> some View {
        let all = axis.hours
        let step = DayHours.step(spanS: axis.end - axis.start, width: Double(width), labelWidth: Self.hourW)
        let labelled = DayHours.labelled(all, step: step, tzOffset: axis.tzOffset)
        let items = labelled.map { LabelLayout.Item(x: axis.x($0), width: Self.hourW, anchor: .center, priority: $0 == labelled.first ? 0 : 1) }
        let lefts = LabelLayout.place(items, width: Double(width))
        return ZStack(alignment: .topLeading) {
            ForEach(all, id: \.self) { h in
                Rectangle().fill(Paper.ink).place(x: min(axis.x(h), Double(width) - 1) - 0.5, y: Double(Self.base), width: 1, height: labelled.contains(h) ? 7 : 4)
            }
            ForEach(labelled.indices, id: \.self) { i in
                // The paper behind a clock keeps a fanned-out block's lines off it.
                if let x = lefts[i] {
                    Text(c.clock(labelled[i])).font(Paper.clock).foregroundStyle(Paper.ink3).lineLimit(1)
                        .padding(.horizontal, 3).background(Paper.ground).at(x: x - 3, y: Double(Self.base) + 11)
                }
            }
        }
    }

    /// Now's clock over its mark, and the next meeting's name over its block.
    private func names(_ axis: WholeDayAxis, nowX: Double, next: Flow.MeetingAhead?) -> some View {
        let bold = Faces.mono(.semibold), mono = Faces.mono(.medium)
        let now = c.clock(c.now)
        var texts = [now]
        var items = [LabelLayout.Item(x: nowX, width: Faces.width(now, bold, 11.5), anchor: .center, priority: 0)]
        if let next {
            texts.append(next.name.count > 30 ? String(next.name.prefix(29)) + "…" : next.name)
            items.append(.init(x: (axis.x(next.start) + axis.x(next.end)) / 2, width: Faces.width(texts[1], mono, 11.5), anchor: .center, priority: 1))
        }
        let lefts = LabelLayout.place(items, width: Double(width) - 14)
        return ZStack(alignment: .topLeading) {
            if clock, let x = lefts[0] { Text(now).font(WER.figure(11.5, .semibold)).foregroundStyle(Paper.ink).lineLimit(1).at(x: x, y: Double(Self.base) - 41) }
            if texts.count > 1, let x = lefts[1] {
                Text(texts[1]).font(Paper.clock).foregroundStyle(Paper.ink).lineLimit(1).at(x: x, y: Double(Self.base) - 34)
            }
        }
    }
}

/// A block's time as one bar from its start to its end: each session's pieces where
/// they happened, yellow on the focus and black off it, empty in no session. With the
/// pointer on a name in the key, that session's pieces stand and the others fade.
struct BlockBar: View {
    let block: Breakdown
    let width: CGFloat
    var height: CGFloat = 22
    var hover: String? = nil

    var body: some View {
        let span = max(1, block.lengthS)
        let x = { (t: Double) in min(1, max(0, (t - block.start) / span)) * Double(width) }
        ZStack(alignment: .topLeading) {
            Rectangle().fill(Color.white.opacity(0.5))
            ForEach(block.rows) { r in
                let ink = r.focus ? Paper.ink : Paper.ground
                ForEach(r.spans.indices, id: \.self) { i in
                    let a = x(r.spans[i].start), w = max(2, x(r.spans[i].end) - a)
                    ZStack(alignment: .topLeading) {
                        Rectangle().fill(r.focus ? Paper.yellow : Paper.ink)
                        // A cut at each end, so the pieces of one session still count as visits.
                        Rectangle().fill(ink).frame(width: 1)
                        Rectangle().fill(ink).frame(width: 1).offset(x: w - 1)
                    }
                    .place(x: a, y: 0, width: w, height: Double(height))
                    .opacity(hover == nil || hover == r.id ? 1 : 0.18)
                }
            }
            Rectangle().strokeBorder(Paper.ink, lineWidth: 2)
        }
        .frame(width: width, height: height, alignment: .topLeading)
    }
}

/// The key under a bar: each session with its color, its app, its name, and its time,
/// two across. The pointer on one picks its pieces out of the bar.
struct BlockKey: View {
    let c: FlowContext
    let rows: [Breakdown.Row]
    /// Time in no session, as the last entry.
    var emptyS: Double = 0
    let width: CGFloat
    /// The interval just ended: a session marked done since is struck through.
    var closes = false

    static let rowH: CGFloat = 26
    private static let gap: CGFloat = 30

    private enum Entry: Identifiable {
        case row(Breakdown.Row), empty(Double), more(Int)
        var id: String {
            switch self {
            case .row(let r): r.id
            case .empty: "-empty"
            case .more: "-more"
            }
        }
    }

    private var entries: [Entry] {
        let most = Breakdown.mostRows
        var out = rows.count > most ? rows.prefix(most - 1).map(Entry.row) + [.more(rows.count - most + 1)] : rows.map(Entry.row)
        if emptyS >= 60 { out.append(.empty(emptyS)) }
        return out
    }

    static func height(rows: Int, emptyS: Double) -> CGFloat {
        CGFloat((min(rows, Breakdown.mostRows) + (emptyS >= 60 ? 1 : 0) + 1) / 2) * rowH
    }

    var body: some View {
        let items = entries, col = (width - Self.gap) / 2
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(stride(from: 0, to: items.count, by: 2)), id: \.self) { n in
                HStack(spacing: Self.gap) {
                    entry(items[n], col)
                    if n + 1 < items.count { entry(items[n + 1], col) }
                }
            }
        }
        .frame(width: width, alignment: .leading)
    }

    @ViewBuilder private func entry(_ e: Entry, _ width: CGFloat) -> some View {
        let hover = c.ui.keyHover
        switch e {
        case .row(let r):
            let task = c.flow.tasks.first { $0.id == r.id }
            let closed = closes && task.map { $0.closedAt != nil } ?? false
            let on = hover == r.id
            line(width, fill: r.focus ? Paper.yellow : Paper.ink, name: r.name, time: FlowFmt.elapsed(r.totalS),
                 struck: closed, ink: Paper.ink) { UnitIcon(app: r.app ?? task.flatMap(SessionList.app), color: Paper.ink) }
                .opacity(hover == nil || on ? 1 : 0.3)
                .contextMenu {
                    // During an interval, a session it went to can be linked to its own.
                    if let i = c.flow.interval, i.coordination != true, i.end == nil, let session = r.session, let line = i.line, r.id != line {
                        Button("Link to \(i.name ?? "this interval")") { c.actions.groupAdd(session: session, onto: line) }
                    }
                }
                .onHover { c.ui.keyHover = $0 ? r.id : (c.ui.keyHover == r.id ? nil : c.ui.keyHover) }
        case .empty(let s):
            line(width, fill: Paper.ground, name: "Outside a session", time: FlowFmt.elapsed(s), struck: false, ink: Paper.ink3) {
                Color.clear.frame(width: 14, height: 14)
            }
            .opacity(hover == nil ? 1 : 0.3)
        case .more(let n):
            line(width, fill: Paper.ink, name: "\(n) more sessions", time: "", struck: false, ink: Paper.ink3) { Color.clear.frame(width: 14, height: 14) }
                .opacity(hover == nil ? 1 : 0.3)
        }
    }

    private func line<Mark: View>(_ width: CGFloat, fill: Color, name: String, time: String, struck: Bool, ink: Color,
                                  @ViewBuilder _ mark: () -> Mark) -> some View {
        HStack(spacing: 8) {
            Rectangle().fill(fill).overlay(Rectangle().strokeBorder(Paper.ink, lineWidth: 1.5)).frame(width: 12, height: 12)
            mark().frame(width: 16)
            Text(name).font(WER.words(12.5, .medium)).foregroundStyle(ink).strikethrough(struck, color: ink).truncationMode(.tail)
                .capMiddle(Faces.sans(.medium), 12.5).layoutPriority(1)
            Spacer(minLength: 8)
            Text(time).font(Paper.clock).foregroundStyle(Paper.ink2).capMiddle(Faces.mono(.medium), 11.5).layoutPriority(2)
        }
        .lineLimit(1)
        .frame(width: width, height: Self.rowH)
        .contentShape(Rectangle())
    }
}

/// A block of the day opened out of its place on the line: its name and length, its
/// bar with its own clock, and its key. The arrow puts it away, and it is the only
/// control here: a session is marked done in the list of sessions, never from a block
/// (a Close button here would read as closing the block).
struct BlockPanel: View {
    let c: FlowContext
    let block: Breakdown
    let width: CGFloat
    /// It is the interval that just ended: its sessions marked done are struck through.
    var ended: Flow.IntervalNow? = nil
    let close: () -> Void

    private static let pad: CGFloat = 14

    var body: some View {
        let inner = width - 2 * Self.pad
        let struck = block.kind == .interval && ended.map { WrapUpPlan.mainClosedAt($0) != nil } ?? false
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                mark.frame(width: 20)
                Text(block.name).font(WER.words(17, .bold)).foregroundStyle(Paper.ink).strikethrough(struck, color: Paper.ink)
                    .lineLimit(1).truncationMode(.tail).capMiddle(Faces.sans(.bold), 17)
                Spacer(minLength: 12)
                Text(FlowFmt.length(block.lengthS)).font(WER.figure(14, .semibold)).foregroundStyle(Paper.ink).capMiddle(Faces.mono(.semibold), 14)
                    .padding(.leading, 4)
                Button(action: close) {
                    Chevron(up: true).frame(width: 26, height: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Back to the day").accessibilityLabel("Close the details").accessibilityIdentifier("usage:day.close")
                .padding(.trailing, -8)
            }
            .frame(height: 26)
            BlockBar(block: block, width: inner, hover: c.ui.keyHover).padding(.top, 10)
            clocks(inner).padding(.top, 6)
            BlockKey(c: c, rows: block.rows, emptyS: block.emptyS, width: inner, closes: ended != nil).padding(.top, 6)
        }
        .padding(.horizontal, Self.pad).padding(.top, 8).padding(.bottom, 10)
        .frame(width: width, alignment: .topLeading)
        .overlay {
            // Three sides: the day's own lines close the top.
            GeometryReader { g in
                Path { p in
                    p.move(to: CGPoint(x: 0.75, y: 0)); p.addLine(to: CGPoint(x: 0.75, y: g.size.height - 0.75))
                    p.addLine(to: CGPoint(x: g.size.width - 0.75, y: g.size.height - 0.75)); p.addLine(to: CGPoint(x: g.size.width - 0.75, y: 0))
                }
                .stroke(Paper.ink, lineWidth: Paper.line)
            }
        }
    }

    @ViewBuilder private var mark: some View {
        switch block.kind {
        case .coordination: CoordinationIcon()
        case .interval: UnitIcon(app: block.app, color: Paper.ink, size: 18)
        case .outside:
            ZStack(alignment: .topLeading) {
                Rectangle().fill(Paper.ink).place(x: 0, y: 11, width: 18, height: 1.5)
                Rectangle().fill(Paper.ink).place(x: 3, y: 4, width: 12, height: 7)
            }
            .frame(width: 18, height: 16, alignment: .topLeading)
        }
    }

    /// The bar's own clock: its start, its end, and round steps between them.
    private func clocks(_ width: CGFloat) -> some View {
        let span = max(1, block.lengthS)
        let step = [300.0, 600, 900, 1800, 3600].first { span / $0 <= 6 } ?? 7200
        let mids = stride(from: step, to: span - step / 2, by: step).map { block.start + $0 }
        let all = [block.start] + mids + [block.end]
        let w = Faces.width("00:00", Faces.mono(.medium), 11.5)
        let items = all.enumerated().map { n, t in
            LabelLayout.Item(x: Double(width) * (t - block.start) / span, width: w, anchor: n == 0 ? .leading : n == all.count - 1 ? .trailing : .center,
                             priority: n == 0 || n == all.count - 1 ? 0 : 1)
        }
        let lefts = LabelLayout.place(items, width: Double(width), gap: 14)
        return ZStack(alignment: .topLeading) {
            ForEach(all.indices, id: \.self) { n in
                if let x = lefts[n] { Text(c.clock(all[n])).font(Paper.clock).foregroundStyle(Paper.ink3).lineLimit(1).at(x: x, y: 0) }
            }
        }
        .frame(width: width, height: 14, alignment: .topLeading)
    }
}

/// An arrowhead drawn on its own center.
struct Chevron: View {
    var up = false
    var color: Color = Paper.ink

    var body: some View {
        Canvas { ctx, size in
            let cx = size.width / 2, cy = size.height / 2, d: CGFloat = up ? -1 : 1
            var p = Path()
            p.move(to: CGPoint(x: cx - 4.5, y: cy - 2.25 * d)); p.addLine(to: CGPoint(x: cx, y: cy + 2.25 * d))
            p.addLine(to: CGPoint(x: cx + 4.5, y: cy - 2.25 * d))
            ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 1.5))
        }
    }
}
