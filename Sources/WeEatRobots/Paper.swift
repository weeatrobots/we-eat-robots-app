import AppKit
import WERCore
import WERStrip
import SwiftUI

// The open island's look (17 December): a sheet of paper hung from the black strip
// beside the notch. One system on every screen: black ink, straight edges, one yellow
// for the interval and its button, pink for rest, a hatch for meetings.

enum Paper {
    static let ground = Color(hex: 0xEDE7D8)
    static let ink = Color(hex: 0x111111)
    static let ink2 = Color(hex: 0x3F3C35)
    static let ink3 = Color(hex: 0x5F5B50)
    static let rule = ink.opacity(0.16)
    static let yellow = WER.yellow
    static let pink = WER.rest

    /// The open island's one width, and the room its text keeps from the walls.
    static let width: CGFloat = WER.focused
    static let line: CGFloat = 1.5

    static let name = WER.words(20, .bold)
    static let row = WER.words(13.5, .medium)
    static let clock = WER.figure(11.5, .medium)
}

/// The sheet's outline: straight walls, and a bottom edge torn by a point or two.
struct SheetShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - 2))
        var x = r.maxX, seed: UInt32 = 7
        while x > r.minX {
            seed = seed &* 1_103_515_245 &+ 12_345
            x -= 7 + CGFloat((seed >> 16) % 13)
            p.addLine(to: CGPoint(x: max(r.minX, x), y: r.maxY - 0.5 - CGFloat((seed >> 20) % 30) / 10))
        }
        p.closeSubpath()
        return p
    }
}

/// The paper, with print dots thinning out from its lower right corner.
struct Sheet: View {
    /// How far the dots reach from the corner: less on a slip, where words run near it.
    var reach: CGFloat = 210
    var body: some View {
        Canvas { ctx, size in
            let step: CGFloat = 6
            var y = size.height - 4, row = 0
            while y > size.height - reach, y > 0 {
                var x = size.width - 4 - (row % 2 == 0 ? 0 : step / 2)
                while x > size.width - reach * 1.5, x > 0 {
                    let d = hypot((size.width - x) / 1.5, size.height - y) / reach
                    let r = 1.5 * (1 - d)
                    if r > 0.15 { ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)), with: .color(Paper.ink.opacity(0.17))) }
                    x -= step
                }
                y -= step
                row += 1
            }
        }
        .background(Paper.ground)
        .clipShape(SheetShape())
        .accessibilityHidden(true)
    }
}

// MARK: Buttons

/// The one button, in three weights: filled (yellow for the interval, pink for rest),
/// outlined, and bare. Straight corners and a black edge.
struct PaperButtonStyle: ButtonStyle {
    enum Kind { case primary, rest, outline, bare }
    var kind: Kind = .outline
    var small = false
    var fills = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let size: CGFloat = small ? 12.5 : 14
        return HStack(spacing: 8) { configuration.label }
            .font(WER.words(size, .semibold)).foregroundStyle(Paper.ink).lineLimit(1).fixedSize()
            .capMiddle(Faces.sans(.semibold), size)
            .padding(.horizontal, kind == .bare ? 8 : small ? 11 : 16)
            .frame(maxWidth: fills ? .infinity : nil)
            .frame(height: small ? 26 : 36)
            .background(Rectangle().fill(kind == .primary ? Paper.yellow : kind == .rest ? Paper.pink : .clear))
            .overlay { if kind != .bare { Rectangle().strokeBorder(Paper.ink, lineWidth: kind == .outline ? Paper.line : 2) } }
            .opacity(!enabled ? 0.35 : configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
    }
}

extension ButtonStyle where Self == PaperButtonStyle {
    static func paper(_ kind: PaperButtonStyle.Kind = .outline, small: Bool = false, fills: Bool = false) -> PaperButtonStyle {
        PaperButtonStyle(kind: kind, small: small, fills: fills)
    }
}

/// A label with its mark, for a button: both on the capitals' middle.
struct Marked<Mark: View>: View {
    let text: String
    @ViewBuilder let mark: () -> Mark

    var body: some View {
        HStack(spacing: 8) {
            mark()
            Text(text).capMiddle(Faces.sans(.semibold), 14)
        }
    }
}

/// Break, the same everywhere: the cup at the level of what is due, and beside it the
/// lock, which makes the break a committed one and keeps its setting.
struct PaperBreak: View {
    let c: FlowContext
    /// A Timebox's break is committed, whatever the lock says.
    var fixed = false
    /// Rest is what the screen is about: filled in rest's pink.
    var strong = false
    /// The button also says how long the break would be, where nothing else on the screen does.
    var length = false

    var body: some View {
        let on = fixed || c.ui.breakCommitted
        HStack(spacing: -Paper.line) {
            Button { c.actions.restTake(commit: on) } label: {
                HStack(spacing: 8) {
                    Marked(text: "Break") { RestMark(rest: c.flow.rest, size: 14, color: Paper.ink, fill: strong ? Paper.ink : Paper.pink) }
                    if length, c.flow.rest.dueS >= 60 {
                        Text("\(FlowFmt.minutes(c.flow.rest.dueS)) min").font(WER.figure(12, .semibold)).capMiddle(Faces.mono(.semibold), 12)
                    }
                }
            }
            .buttonStyle(.paper(strong ? .rest : .outline))
            .accessibilityIdentifier(on ? "usage:break.commit" : "usage:break.take")
            if !fixed {
                Button {
                    c.ui.breakCommitted.toggle()
                    c.actions.breakKind(c.ui.breakCommitted)
                } label: {
                    Image(systemName: on ? "lock.fill" : "lock.open").font(.system(size: 12, weight: .semibold)).frame(width: 14)
                }
                .buttonStyle(LockPartStyle(on: on))
                .help(on ? "Committed: the screen stays covered" : "Open: you can end it")
                .accessibilityLabel(on ? "Committed break" : "Open break")
                .accessibilityIdentifier("usage:break.kind")
            }
        }
    }
}

/// The small part beside a button: Break's lock, End's check.
struct LockPartStyle: ButtonStyle {
    let on: Bool
    var line: CGFloat = Paper.line
    var height: CGFloat = 36
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(on ? Paper.ground : Paper.ink)
            .frame(width: 34, height: height)
            .background(Rectangle().fill(on ? Paper.ink : .clear))
            .overlay(Rectangle().strokeBorder(Paper.ink, lineWidth: line))
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
    }
}

/// One choice out of a few, side by side in one black frame.
struct PaperChoice<Value: Hashable>: View {
    let items: [(value: Value, title: String)]
    let picked: Value
    var id: String? = nil
    let pick: (Value) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items, id: \.value) { item in
                let on = item.value == picked
                Button { pick(item.value) } label: {
                    Text(item.title).font(WER.words(12.5, .semibold)).foregroundStyle(on ? Paper.ground : Paper.ink)
                        .lineLimit(1).capMiddle(Faces.sans(.semibold), 12.5)
                        .fixedSize()
                        .frame(maxWidth: .infinity, minHeight: 28, maxHeight: 28)
                        .background(Rectangle().fill(on ? Paper.ink : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(id.map { "usage:\($0)" } ?? "")
            }
        }
        .overlay(Rectangle().strokeBorder(Paper.ink, lineWidth: Paper.line))
    }
}

// MARK: The strip beside the notch

/// The black strip over every sheet: the robot left of the notch; rest due, the
/// finish, and Settings right of it. The count of sessions in progress stands in
/// Home's field (backlog 182).
struct Strip: View {
    let c: FlowContext
    /// The screen itself shows what is due.
    var rest = true

    var body: some View {
        let f = c.flow
        TopRow(headroom: c.headroom, notchWidth: c.notchWidth, ui: c.ui, home: c.ui.page == .settings ? { c.ui.page = .moment } : nil) {
            EmptyView()
        } trailing: {
            if c.problem != nil { Dot(color: WER.warning).frame(width: 18).help("Capture needs a look") }
            if rest, f.rest.dueS >= 60, f.breakNow == nil { RestFigureSmall(rest: f.rest).padding(.trailing, 10) }
            Button { FinishControl.toggle(c) } label: {
                HStack(spacing: 5) {
                    StopIcon(mode: f.finish.mode, color: c.ui.finishDraft != nil ? WER.ink : WER.ink2)
                    if let at = f.finish.at {
                        Text(c.clock(at)).font(WER.figure(12, .medium)).foregroundStyle(WER.ink2).capMiddle(Faces.mono(.medium), 12)
                    }
                }
                .frame(height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Finish").accessibilityLabel("Finish").accessibilityIdentifier("usage:finish.open")
            IconButton(symbol: "gearshape", help: "Settings", on: c.ui.page == .settings) {
                c.ui.page = c.ui.page == .settings ? .moment : .settings
            }
        }
    }
}

/// Rest due, the same beside the notch and in every row under it: the pink cup and the
/// minutes, which are pink on black and black (`ink`) on paper.
struct RestFigureSmall: View {
    let rest: Flow.Rest
    var ink: Color? = nil

    var body: some View {
        HStack(spacing: 6) {
            RestMark(rest: rest, size: 13, color: ink ?? WER.ink)
            Text("\(FlowFmt.minutes(rest.dueS))m").font(WER.figure(12, .semibold)).foregroundStyle(ink ?? WER.rest).lineLimit(1).fixedSize()
                .capMiddle(Faces.mono(.semibold), 12)
        }
        .help("Rest due").accessibilityLabel("\(FlowFmt.minutes(rest.dueS)) minutes of rest due")
    }
}

// MARK: Lines

/// An interval as one bar from its start: yellow on its session, black in the others,
/// empty ahead. A coordination interval has no session of its own, so the sessions it
/// touched are yellow and the rest stays empty. With the pointer on a name in the key
/// under it, that session's pieces stand and the others fade. A Timebox's bar is
/// closed at its end; an interval's is open, with its target as a mark.
struct IntervalBar: View {
    let interval: Flow.IntervalNow
    let now: Double
    let width: CGFloat
    var height: CGFloat = 22
    var spanS: Double? = nil
    /// The end while it is being set, as a total length.
    var draft: Double? = nil
    /// The session under the pointer in the key, by its line.
    var hover: String? = nil
    var finish: Double? = nil
    var hard = false

    var body: some View {
        let axis = IntervalAxis(interval: interval, now: now, width: Double(width), spanS: spanS)
        let stop = interval.end ?? now
        let plannedX = CGFloat(min(axis.x(interval.start + (draft ?? interval.plannedS)), Double(width)))
        let stopX = CGFloat(axis.x(stop))
        let frameX = interval.mode == .timebox || draft != nil ? plannedX : max(plannedX, stopX)
        ZStack(alignment: .topLeading) {
            Rectangle().fill(Color.white.opacity(0.5)).place(x: 0, y: 0, width: frameX, height: height)
            ForEach(interval.segments.indices, id: \.self) { i in
                let s = interval.segments[i]
                let x = axis.x(s.start), w = axis.x(min(s.end, stop)) - x
                let coordination = interval.coordination == true
                switch s.kind {
                case .main, .glance:
                    if !coordination {
                        Rectangle().fill(Paper.yellow).place(x: x, y: 0, width: w, height: height).opacity(hover == nil || hover == interval.line ? 1 : 0.18)
                    }
                case .branch: Rectangle().fill(Paper.ink).place(x: x, y: 0, width: w, height: height).opacity(hover == nil || hover == s.line ? 1 : 0.18)
                case .pending: Dashes(color: Paper.ink, on: 3, off: 4).place(x: x, y: height / 2 - 1, width: w, height: 2)
                case .away: EmptyView()
                }
            }
            if interval.coordination == true {
                ForEach(interval.lanes.indices, id: \.self) { n in
                    let lane = interval.lanes[n]
                    ForEach(lane.spans.indices, id: \.self) { k in
                        let x = axis.x(lane.spans[k].start)
                        Rectangle().fill(Paper.yellow).place(x: x, y: 0, width: max(2, axis.x(min(lane.spans[k].end, stop)) - x), height: height)
                            .opacity(hover == nil || hover == lane.line ? 1 : 0.18)
                    }
                }
            }
            Rectangle().strokeBorder(Paper.ink, lineWidth: 2).place(x: 0, y: 0, width: frameX, height: height)
            if interval.end == nil || stopX > plannedX + 2 || interval.mode == .sprint {
                Rectangle().fill(Paper.ink).place(x: plannedX - 1.5, y: -5, width: 3, height: height + 10)
            }
            if interval.end == nil { Rectangle().fill(Paper.ink).place(x: stopX - 1, y: 0, width: 2, height: height) }
            if let f = finish, f > axis.start, f < axis.start + axis.span {
                Group { if hard { HardStopIcon(color: Paper.ink) } else { FlagIcon(color: Paper.ink) } }.at(x: axis.x(f), y: -15)
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
    }
}

/// A bar that only fills: a meeting in its hatch, a break in pink.
struct FillBar: View {
    enum Kind { case meeting, rest }
    let kind: Kind
    let share: Double
    let width: CGFloat
    var height: CGFloat = 22
    /// How far the hand at the Mac has broken a break with its cover up: yellow, from its end.
    var broken: Double = 0

    var body: some View {
        let w = width * CGFloat(min(1, max(0, share)))
        ZStack(alignment: .topLeading) {
            Rectangle().fill(Color.white.opacity(0.5))
            Group {
                if kind == .meeting { Hatch(color: Paper.ink, line: 2, period: 4) } else { Rectangle().fill(Paper.pink) }
            }
            .frame(width: w, height: height)
            Rectangle().fill(Paper.yellow).place(x: width * CGFloat(1 - min(1, broken)), y: 0, width: width * CGFloat(min(1, broken)), height: height)
            Rectangle().fill(Paper.ink).place(x: w - 1, y: 0, width: 2, height: height)
            Rectangle().strokeBorder(Paper.ink, lineWidth: 2)
        }
        .frame(width: width, height: height, alignment: .topLeading)
    }
}

/// A clock under a line, or a small figure beside it.
struct ClockText: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(Paper.clock).foregroundStyle(Paper.ink2).lineLimit(1).fixedSize() }
}

/// The name a screen is about, with its mark, and the one timer at the right.
struct Headline<Mark: View>: View {
    let name: String
    var timer: String? = nil
    var struck = false
    var action: (() -> Void)? = nil
    @ViewBuilder let mark: () -> Mark

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            mark().onCaps(Faces.sans(.bold), 20)
            Text(name).font(Paper.name).foregroundStyle(Paper.ink).strikethrough(struck, color: Paper.ink).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 16)
            if let timer {
                Text(timer).font(WER.figure(34, .semibold)).foregroundStyle(Paper.ink).lineLimit(1).fixedSize()
                    .contentShape(Rectangle()).onTapGesture { action?() }
            }
        }
        .frame(height: 38)
    }
}

/// Seconds left, or the kind's mark, for a meeting: people around a table read as a call.
struct MeetingIcon: View {
    var color: Color = Paper.ink
    var size: CGFloat = 15
    var body: some View { Image(systemName: "person.2.fill").font(.system(size: size - 2, weight: .semibold)).foregroundStyle(color) }
}
