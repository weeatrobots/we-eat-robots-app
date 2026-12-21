import AppKit
import WERCore
import WERStrip
import SwiftUI

// Home, the one base between intervals, top to bottom (backlog 182): the day, with
// the interval that just ended opened out of its block; the sessions in progress, one
// of which the next interval takes; and the next interval or break.

struct HomeScreen: View {
    let c: FlowContext
    @Environment(\.renderMode) private var mode
    @FocusState private var typing: Bool

    private static let gap: CGFloat = 22
    private static let rowH: CGFloat = 30
    private static let most = 8

    /// The block of the day Home shows open.
    static func openBlock(_ f: Flow, ui: IslandUI, now: Double, firstOpen: Bool) -> Breakdown? {
        DayBlocks.open(DayBlocks.all(f, now: now), picked: ui.dayPick,
                       ended: ui.dayPick == nil ? WrapUpPlan.interval(f, firstOpen: firstOpen, seen: ui.wrapUpSeen) : nil)
    }

    var body: some View {
        let ui = c.ui
        let blocks = DayBlocks.all(c.flow, now: c.now)
        let ended = WrapUpPlan.interval(c.flow, firstOpen: c.firstOpen, seen: ui.wrapUpSeen)
        let open = DayBlocks.open(blocks, picked: ui.dayPick, ended: ui.dayPick == nil ? ended : nil)
        VStack(alignment: .leading, spacing: 0) {
            if FinishBar.shown(c) || (c.firstOpen && !c.flow.finish.settled) { FinishBar(c: c).padding(.bottom, 18) }
            DayLine(c: c, width: c.width, blocks: blocks, open: open, next: ui.prepMinutes) { b in
                if open?.id == b.id { put(away: b) } else { ui.dayPick = b.id }
            }
            if let open {
                BlockPanel(c: c, block: open, width: c.width,
                           ended: c.flow.lastInterval.flatMap { $0.id == open.interval ? $0 : nil }) { put(away: open) }
            }
            field.padding(.top, 16)
            Group { if matches.isEmpty { list(c.width) } else { found(c.width) } }.padding(.top, 8)
            if let ask = ui.doneAsk { confirm(ask).padding(.top, 10) }
            Rectangle().fill(Paper.ink).frame(height: 2).padding(.top, 14).padding(.bottom, 16)
            setup
        }
    }

    /// Back to the day alone; the interval that just ended stays put away.
    private func put(away b: Breakdown) {
        if let id = b.interval, id == c.flow.lastInterval?.id {
            c.ui.wrapUpSeen = id
            c.actions.wrapUpLeft(id)
        }
        c.ui.dayPick = nil
        c.ui.keyHover = nil
    }

    // MARK: The sessions

    private var matches: [TaskSearch.Row] { SessionSearch.matches(c.ui.prepNewTask, flow: c.flow, now: c.now, tz: c.tz) }

    /// The sessions in progress and New session, two across.
    @ViewBuilder private func list(_ width: CGFloat) -> some View {
        let rows = SessionList.open(c.flow)
        let col = (width - Self.gap) / 2
        let heights = rows.map { max(1, SessionList.joinedMembers($0).filter { $0.closedAt == nil }.count) } + [1]
        let split = DayBlocks.columns(heights)
        let tallest = max(split.left.reduce(0) { $0 + heights[$1] }, split.right.reduce(0) { $0 + heights[$1] })
        let content = HStack(alignment: .top, spacing: Self.gap) {
            ForEach([split.left, split.right], id: \.self) { side in
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(side, id: \.self) { n in
                        if n < rows.count { unit(rows[n], col) } else { fresh(col) }
                    }
                }
                .frame(width: col, alignment: .topLeading)
            }
        }
        if tallest > Self.most {
            if mode == .live { ScrollView(.vertical) { content }.frame(height: CGFloat(Self.most) * Self.rowH) }
            else { content.frame(height: CGFloat(Self.most) * Self.rowH, alignment: .top).clipped() }
        } else {
            content
        }
    }

    private func fresh(_ width: CGFloat) -> some View {
        Button {
            c.ui.prepLine = nil
            c.ui.prepEarlier = nil
            if c.ui.prepKind == .coordination { c.ui.prepKind = .interval }
        } label: {
            let on = c.ui.prepLine == nil && c.ui.prepKind != .coordination
            line(width, on: on, name: c.ui.prepEarlier ?? "New session", time: "") {
                Circle().strokeBorder(Paper.ink, style: StrokeStyle(lineWidth: 1.5, dash: [2.5, 2])).frame(width: 13, height: 13)
            }
        }
        .buttonStyle(.plain)
        .help("Takes the first session you work in")
    }

    /// Marks a session done, which takes it off the list. It asks first, unless the
    /// question was switched off.
    private func done(line: String, session: String?, name: String) {
        if UserDefaults.standard.bool(forKey: ShellDefaults.askBeforeDone) {
            c.ui.doneAsk = .init(line: line, session: session, name: name)
        } else {
            close(line: line, session: session)
        }
    }

    private func close(line: String, session: String?) {
        if let session { c.actions.closeSession(id: session) } else { c.actions.closeSession(line: line) }
    }

    /// The question before a session is marked done: its name, the way to stop being
    /// asked, and the two answers.
    private func confirm(_ ask: IslandUI.DoneAsk) -> some View {
        HStack(spacing: 10) {
            CheckIcon(color: Paper.ink).frame(width: 16)
            Text(ask.name).font(WER.words(14, .semibold)).foregroundStyle(Paper.ink).lineLimit(1).truncationMode(.tail)
                .capMiddle(Faces.sans(.semibold), 14)
            Spacer(minLength: 12)
            Button { c.ui.doneAsk?.never.toggle() } label: {
                HStack(spacing: 8) {
                    Rectangle().fill(ask.never ? Paper.ink : .clear).frame(width: 14, height: 14)
                        .overlay(Rectangle().strokeBorder(Paper.ink, lineWidth: Paper.line))
                        .overlay { if ask.never { CheckIcon(color: Paper.ground) } }
                    Text("Don't ask again").font(WER.words(12.5, .medium)).foregroundStyle(Paper.ink2).lineLimit(1).fixedSize()
                        .capMiddle(Faces.sans(.medium), 12.5)
                }
                .frame(height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("Don't ask again").accessibilityValue(ask.never ? "on" : "off")
            .padding(.trailing, 6)
            Button("Cancel") { c.ui.doneAsk = nil }.buttonStyle(.paper(small: true))
            Button("Done") {
                if ask.never { UserDefaults.standard.set(false, forKey: ShellDefaults.askBeforeDone) }
                close(line: ask.line, session: ask.session)
                c.ui.doneAsk = nil
            }
            .buttonStyle(.paper(small: true)).accessibilityIdentifier("usage:session.done")
        }
        .padding(.leading, 10).padding(.trailing, 8)
        .frame(width: c.width, height: 44)
        .overlay(Rectangle().strokeBorder(Paper.ink, lineWidth: Paper.line))
    }

    /// A session, or linked ones held by one bracket. They are picked together, and each
    /// keeps its own name and time.
    @ViewBuilder private func unit(_ r: Flow.TaskRow, _ width: CGFloat) -> some View {
        let members = SessionList.joinedMembers(r).filter { $0.closedAt == nil }
        let linked = members.count > 1
        let on = c.ui.prepLine == r.id && c.ui.prepKind != .coordination
        let hover = c.ui.prepHover == r.id
        Button {
            c.ui.prepLine = r.id
            c.ui.prepEarlier = nil
            if c.ui.prepKind == .coordination { c.ui.prepKind = .interval }
        } label: {
            VStack(spacing: 0) {
                if linked {
                    ForEach(members, id: \.session) { m in
                        line(width, on: on, name: m.title, time: FlowFmt.short(m.totalS)) { UnitIcon(app: m.app, color: Paper.ink) }
                            .contextMenu {
                                Button("Unlink") { c.actions.groupRemove(session: m.session) }
                                Button("Done") { done(line: r.id, session: m.session, name: m.title) }
                            }
                    }
                } else {
                    line(width, on: on, name: r.name, time: hover ? "" : FlowFmt.short(r.totalS)) { UnitIcon(app: SessionList.app(r), color: Paper.ink) }
                        .contextMenu { linkMenu(r, members) }
                }
            }
            .overlay(alignment: .leading) {
                if linked {
                    Path { p in
                        let h = CGFloat(members.count) * Self.rowH
                        p.move(to: CGPoint(x: 5, y: 8)); p.addLine(to: CGPoint(x: 1, y: 8))
                        p.addLine(to: CGPoint(x: 1, y: h - 8)); p.addLine(to: CGPoint(x: 5, y: h - 8))
                    }
                    .stroke(Paper.ink, lineWidth: 2)
                }
            }
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            if hover, !linked || on {
                Button { done(line: r.id, session: nil, name: r.name) } label: {
                    CheckIcon(color: Paper.ink).frame(width: 30, height: Self.rowH).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Done").accessibilityLabel("Done with \(r.name)").accessibilityIdentifier("usage:session.close")
                .opacity(linked ? 0 : 1).allowsHitTesting(!linked)
            }
        }
        .onHover { c.ui.prepHover = $0 ? r.id : (c.ui.prepHover == r.id ? nil : c.ui.prepHover) }
    }

    @ViewBuilder private func linkMenu(_ r: Flow.TaskRow, _ members: [Flow.Member]) -> some View {
        Button("Done") { done(line: r.id, session: nil, name: r.name) }
        if let s = members.first?.session {
            Menu("Link to") {
                ForEach(SessionList.open(c.flow).filter { $0.id != r.id }, id: \.id) { o in
                    Button(o.name) { c.actions.groupAdd(session: s, onto: o.id) }
                }
            }
        }
    }

    private func line<Mark: View>(_ width: CGFloat, on: Bool, name: String, time: String, @ViewBuilder _ mark: () -> Mark) -> some View {
        HStack(spacing: 10) {
            mark().frame(width: 16)
            Text(name).font(WER.words(13.5, on ? .semibold : .medium)).foregroundStyle(Paper.ink).truncationMode(.tail)
                .capMiddle(Faces.sans(on ? .semibold : .medium), 13.5).layoutPriority(1)
            Spacer(minLength: 10)
            Text(time).font(Paper.clock).foregroundStyle(on ? Paper.ink : Paper.ink3).capMiddle(Faces.mono(.medium), 11.5)
                .layoutPriority(time.count > 9 ? 0 : 2)
        }
        .lineLimit(1)
        .padding(.leading, 8).padding(.trailing, 8)
        .frame(width: width, height: Self.rowH)
        .background(Rectangle().fill(on ? Paper.yellow : .clear))
        .contentShape(Rectangle())
    }

    private func found(_ width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(matches.enumerated()), id: \.element.id) { n, row in
                Button { c.actions.pickSession(row, ui: c.ui) } label: {
                    line(width, on: n == c.ui.prepMatch, name: row.kind == "new" ? c.ui.prepNewTask : row.name, time: row.kind == "new" ? "new" : row.note) {
                        if row.kind == "new" { Image(systemName: "plus").font(.system(size: 11, weight: .bold)).foregroundStyle(Paper.ink) }
                        else { UnitIcon(app: row.app, color: Paper.ink) }
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// The field under its black tab: what is picked, found, or named here is what the
    /// next interval is on. Its right end counts the sessions in progress.
    private var field: some View {
        let ui = c.ui, rows = matches
        let open = c.flow.stack?.open ?? SessionList.open(c.flow).count
        return HStack(spacing: 0) {
            Text("Next").font(WER.words(12.5, .semibold)).foregroundStyle(Paper.ground).capMiddle(Faces.sans(.semibold), 12.5)
                .padding(.horizontal, 11).frame(height: 34).background(Paper.ink)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .semibold)).foregroundStyle(Paper.ink3)
                if mode == .still {
                    Text(ui.prepNewTask.isEmpty ? "Find or name a session" : ui.prepNewTask)
                        .font(WER.words(13)).foregroundStyle(ui.prepNewTask.isEmpty ? Paper.ink3 : Paper.ink).capMiddle(Faces.sans(), 13)
                    Spacer(minLength: 0)
                } else {
                    TextField("", text: Binding(get: { ui.prepNewTask }, set: { ui.prepNewTask = $0 }),
                              prompt: Text("Find or name a session").foregroundStyle(Paper.ink3))
                        .textFieldStyle(.plain).font(WER.words(13)).foregroundStyle(Paper.ink).tint(Paper.ink)
                        .focused($typing)
                        .onSubmit(start)
                        .onKeyPress(.downArrow) {
                            guard !rows.isEmpty else { return .ignored }
                            ui.prepMatch = min(rows.count - 1, ui.prepMatch + 1)
                            return .handled
                        }
                        .onKeyPress(.upArrow) {
                            guard !rows.isEmpty else { return .ignored }
                            ui.prepMatch = max(0, ui.prepMatch - 1)
                            return .handled
                        }
                        .onExitCommand { c.actions.closeIsland() }
                }
                Text("\(open) open").font(WER.figure(11.5, .semibold)).foregroundStyle(Paper.ink).lineLimit(1).fixedSize()
                    .capMiddle(Faces.mono(.semibold), 11.5)
            }
            .padding(.horizontal, 11)
        }
        .frame(height: 34)
        .background(Color.white.opacity(0.5))
        .overlay(Rectangle().strokeBorder(Paper.ink, lineWidth: Paper.line))
        // Opened from the keyboard, the field has the cursor.
        .onChange(of: ui.prepFocus) { typing = true }
        .onAppear { if ui.prepFocus > 0 { typing = true } }
    }

    // MARK: The next interval

    /// The band, in the offer's order: the kind and the one figure, the length on its
    /// line, then Break and Start.
    private var setup: some View {
        let ui = c.ui, minutes = ui.prepMinutes
        let timebox = ui.prepKind == .timebox
        let breakS = RestAhead.breakS(minutes: minutes, dueS: c.flow.rest.dueS, ratio: c.flow.rest.ratio)
        let strong = c.flow.rest.strong
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                PaperChoice(items: [(IslandUI.PrepKind.interval, "Interval"), (.timebox, "Timebox"), (.coordination, "Coordinate")],
                            picked: ui.prepKind, id: "prep.kind") { ui.prepKind = $0 }
                    .frame(width: 276)
                Spacer(minLength: 8)
                Text("\(Int(minutes)) min").font(WER.figure(14, .semibold)).foregroundStyle(Paper.ink).capMiddle(Faces.mono(.semibold), 14)
                Image(systemName: "arrow.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Paper.ink2)
                Text(c.clock(c.now + minutes * 60)).font(WER.figure(14, .semibold)).foregroundStyle(Paper.ink).capMiddle(Faces.mono(.semibold), 14)
                if timebox {
                    RestMark(size: 13, level: breakS / max(1, c.flow.rest.strongS), color: Paper.ink, fill: Paper.pink).padding(.leading, 8)
                    Text("\(FlowFmt.minutes(breakS)) min").font(WER.figure(14, .semibold)).foregroundStyle(Paper.ink).capMiddle(Faces.mono(.semibold), 14)
                }
            }
            .lineLimit(1)
            PaperLength(minutes: minutes, presets: c.flow.prep.presetsS.map { $0 / 60 },
                        extra: RestAhead.meetingStops(meetingStart: c.flow.ahead?.first?.start, now: c.now, dueS: c.flow.rest.dueS,
                                                      ratio: c.flow.rest.ratio, range: LengthStops.range),
                        breakMin: timebox ? breakS / 60 : 0, width: c.width) { ui.prepMinutes = $0 }
                .padding(.top, 14)
            HStack(spacing: 10) {
                PaperBreak(c: c, strong: strong, length: true)
                Spacer(minLength: 12)
                Button("Start", action: start).buttonStyle(.paper(strong ? .outline : .primary, fills: true))
                    .frame(width: 190)
                    .help("\(GlobalShortcuts.Action.interval.keys)")
                    .accessibilityIdentifier("usage:interval.start")
            }
            .padding(.top, 16)
        }
    }

    private func start() { c.actions.startPreparedSessions(c.ui, flow: c.flow, now: c.now, tz: c.tz) }
}

/// The length on a line: a click or a drag moves the end, and a Timebox's break
/// follows it in pink.
struct PaperLength: View {
    let minutes: Double
    let presets: [Double]
    var extra: [Double] = []
    var breakMin: Double = 0
    let width: CGFloat
    var id = "prep.length"
    let set: (Double) -> Void

    var body: some View {
        let stops = LengthStops.stops(extra: extra)
        ZStack(alignment: .topLeading) {
            Rectangle().fill(Paper.ink).place(x: 0, y: 10, width: width, height: 2)
            Rectangle().fill(Paper.yellow).overlay(Rectangle().strokeBorder(Paper.ink, lineWidth: 1.5))
                .place(x: 0, y: 4, width: x(minutes), height: 14)
            if breakMin >= 1 {
                Rectangle().fill(Paper.pink).overlay(Rectangle().strokeBorder(Paper.ink, lineWidth: 1.5))
                    .place(x: x(minutes) - 1.5, y: 4, width: min(x(minutes + breakMin), width) - x(minutes) + 1.5, height: 14)
            }
            Rectangle().fill(Paper.ink).place(x: x(minutes) - 2.5, y: 0, width: 5, height: 22)
            LengthTicks(stops: stops, numbered: presets, picked: minutes, width: width, x: x, ink: Paper.ink, soft: Paper.ink3, faint: Paper.ink3)
                .offset(y: 26)
        }
        .frame(width: width, height: 26 + LengthTicks.height(), alignment: .topLeading)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { g in
            if let v = LengthStops.snap(Double(g.location.x / width) * LengthStops.range.upperBound, to: stops), v != minutes { set(v) }
        })
        .accessibilityLabel("Length, \(Int(minutes)) minutes")
        .accessibilityIdentifier("usage:\(id)")
    }

    private func x(_ m: Double) -> CGFloat { CGFloat(min(max(m, 0), LengthStops.range.upperBound) / LengthStops.range.upperBound) * width }
}

struct CoordinationIcon: View {
    var color: Color = Paper.ink
    var body: some View { Image(systemName: "point.3.connected.trianglepath.dotted").font(.system(size: 14, weight: .semibold)).foregroundStyle(color) }
}
