import AppKit
import WERCore
import WERStrip
import SwiftUI

// Every other moment on the same sheet: a headline with its mark and one timer, one
// bar, and one row of buttons with the main one on the right.

/// The row of buttons that closes every sheet.
struct Actions<Content: View>: View {
    var top: CGFloat = 24
    @ViewBuilder let content: () -> Content
    var body: some View { HStack(spacing: 10) { content() }.frame(minHeight: 36).padding(.top, top) }
}

struct RunningScreen: View {
    let c: FlowContext
    let interval: Flow.IntervalNow

    var body: some View {
        let i = interval
        let elapsed = max(0, c.now - i.start)
        let draft = c.ui.endDraftFor == i.id ? c.ui.endDraft : nil
        let choices = draft == nil ? [] : EndPlan.choices(mode: i.mode, elapsedS: elapsed, plannedS: i.plannedS, reachS: c.ui.endReach)
        let span = draft == nil || i.mode == .timebox ? nil : choices.last
        let axis = IntervalAxis(interval: i, now: c.now, width: Double(c.width), spanS: span)
        let end = i.start + (draft ?? i.plannedS)
        VStack(alignment: .leading, spacing: 0) {
            if FinishBar.shown(c) { FinishBar(c: c).padding(.bottom, 18) }
            Headline(name: i.coordination == true ? "Coordination" : i.name ?? "New session", timer: timer(i, elapsed, draft),
                     action: { c.ui.sprintCountsDown.toggle() }) {
                if i.coordination == true { CoordinationIcon() } else { UnitIcon(app: focusApp(i), color: Paper.ink, size: 20) }
            }
            IntervalBar(interval: i, now: c.now, width: c.width, spanS: span, draft: draft, hover: c.ui.keyHover,
                        finish: c.flow.finish.stoppedAt == nil ? c.flow.finish.at : nil, hard: c.flow.finish.mode == "hard")
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag($0.location.x, i, elapsed, axis) }.onEnded { _ in
                    if let v = c.ui.endDraftFor == i.id ? c.ui.endDraft : nil, i.mode == .sprint, let r = EndPlan.grown(lengthS: v, choices: choices) { c.ui.endReach = r }
                })
                .padding(.top, 12)
            if !choices.isEmpty {
                LengthTicks(stops: choices, numbered: choices, picked: draft, width: c.width, x: { CGFloat(axis.x(i.start + $0)) },
                            label: { "\(Int(($0 / 60).rounded()))" }, ink: Paper.ink, soft: Paper.ink3, faint: Paper.ink3).padding(.top, 8)
            }
            // The end's time hangs under its own mark on the bar.
            let endText = i.mode == .sprint && draft == nil && elapsed >= i.plannedS + 60
                ? "\(c.clock(end)) +\(FlowFmt.minutes(elapsed - i.plannedS)) min" : c.clock(end)
            let endW = Faces.width(endText, Faces.mono(.medium), 11.5), startW = Faces.width(c.clock(i.start), Faces.mono(.medium), 11.5)
            ZStack(alignment: .topLeading) {
                ClockText(c.clock(i.start))
                ClockText(endText).offset(x: max(startW + 12, min(axis.x(end) - endW / 2, Double(c.width) - endW)))
            }
            .frame(width: c.width, alignment: .topLeading)
            .padding(.top, 9)
            // The other sessions it went to, as the key of the bar's black pieces.
            let others = DayBlocks.of(i, now: c.now).rows.filter { $0.id != i.line || i.coordination == true }
            if !others.isEmpty { BlockKey(c: c, rows: others, width: c.width).padding(.top, 12) }
            Actions {
                if let draft {
                    Spacer(minLength: 12)
                    Button("Cancel") { clear() }.buttonStyle(.paper(.bare)).keyboardShortcut(.cancelAction)
                    Button("Set \(FlowFmt.length(draft))") { set(draft, i) }.buttonStyle(.paper(.primary)).keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier(i.mode == .sprint ? "usage:interval.timebox" : "usage:interval.sooner")
                } else {
                    if c.notice != .rest { PaperBreak(c: c, fixed: i.mode == .timebox) }
                    if i.mode == .sprint, i.coordination != true {
                        Button {
                            c.ui.endDraftFor = i.id
                            c.ui.endDraft = EndPlan.initial(elapsedS: elapsed, plannedS: i.plannedS)
                        } label: { Marked(text: "Timebox") { ModeIcon(mode: .timebox, color: Paper.ink, scale: 1.15) } }
                            .buttonStyle(.paper()).accessibilityIdentifier("usage:interval.timebox.open")
                    }
                    Spacer(minLength: 12)
                    let main: PaperButtonStyle.Kind = c.notice == nil ? .primary : .outline
                    if i.coordination == true || i.line == nil {
                        Button("End") { c.actions.endInterval() }.buttonStyle(.paper(main))
                    } else {
                        // Built like Break and its lock: the check ends the interval and closes its session.
                        HStack(spacing: -Paper.line) {
                            Button("End") { c.actions.endInterval() }.buttonStyle(.paper(main)).help("End the interval; the session stays open")
                            Button { c.actions.taskDone() } label: { CheckIcon(color: Paper.ink).frame(width: 14) }
                                .buttonStyle(LockPartStyle(on: false, line: main == .primary ? 2 : Paper.line))
                                .help("End and close the session").accessibilityLabel("End and close the session")
                        }
                    }
                }
            }
        }
    }

    /// A press or a drag on the bar ahead of now sets the end: a Timebox's sooner, an
    /// interval's once it is being made a Timebox.
    private func drag(_ x: CGFloat, _ i: Flow.IntervalNow, _ elapsed: Double, _ axis: IntervalAxis) {
        guard i.graceUntil == nil, i.mode == .timebox || c.ui.endDraftFor == i.id else { return }
        let choices = EndPlan.choices(mode: i.mode, elapsedS: elapsed, plannedS: i.plannedS, reachS: c.ui.endReach)
        guard let v = EndPlan.snap(Double(x) / axis.width * axis.span, to: choices) else { return }
        c.ui.endDraftFor = i.id
        c.ui.endDraft = i.mode == .timebox && abs(v - i.plannedS) < 0.5 ? nil : v
    }

    private func set(_ draft: Double, _ i: Flow.IntervalNow) {
        let minutes = EndPlan.minutesFromNow(lengthS: draft, elapsedS: max(0, Date().timeIntervalSince1970 - i.start))
        if i.mode == .sprint { c.actions.makeTimebox(minutes: abs(draft - i.plannedS) < 0.5 ? nil : minutes) } else { c.actions.endSooner(minutes: minutes) }
        clear()
    }

    private func clear() {
        c.ui.endDraft = nil
        c.ui.endDraftFor = nil
        c.ui.endReach = 0
    }

    private func timer(_ i: Flow.IntervalNow, _ elapsed: Double, _ draft: Double?) -> String {
        if i.mode == .timebox { return FlowFmt.left((draft ?? i.plannedS) - elapsed) }
        guard c.ui.sprintCountsDown else { return FlowFmt.elapsed(elapsed) }
        return elapsed <= i.plannedS ? FlowFmt.left(i.plannedS - elapsed) : "+" + FlowFmt.elapsed(elapsed - i.plannedS)
    }
}

/// A Timebox at its limit: its break is about to start.
struct GraceScreen: View {
    let c: FlowContext
    let interval: Flow.IntervalNow

    var body: some View {
        Headline(name: interval.name ?? "Timebox", timer: FlowFmt.left((interval.graceUntil ?? c.now) - c.now)) {
            UnitIcon(app: focusApp(interval), color: Paper.ink, size: 20)
        }
        IntervalBar(interval: interval, now: c.now, width: c.width).padding(.top, 12)
        Actions {
            BigRest(dueS: c.flow.rest.dueS, rest: c.flow.rest)
            Spacer(minLength: 12)
            Button { c.actions.graceNow() } label: { Marked(text: "Start break") { RestMark(rest: c.flow.rest, size: 14, color: Paper.ink, fill: Paper.ink) } }
                .buttonStyle(.paper(.rest))
        }
    }
}

/// What is due, large: the cup and the minutes, as they stand beside the notch.
struct BigRest: View {
    let dueS: Double
    let rest: Flow.Rest

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            RestMark(rest: rest, size: 26, color: Paper.ink, fill: Paper.pink).onCaps(Faces.mono(.semibold), 30)
            Text("\(FlowFmt.minutes(dueS))").font(WER.figure(30, .semibold)).foregroundStyle(Paper.ink)
            Text("min").font(WER.words(15, .semibold)).foregroundStyle(Paper.ink).padding(.leading, -6)
        }
        .lineLimit(1).fixedSize()
    }
}

/// The gap with nobody at the keys, drawn where it lies in the interval. Still here
/// fills it in; the mark at which Tim left can be dragged, and the rest falls away.
struct PresenceScreen: View {
    let c: FlowContext
    let question: Flow.PresenceQuestion

    var body: some View {
        let q = question
        let left = min(max(c.ui.leftAt[q.gapId] ?? q.earliestLeft, q.earliestLeft), q.latestLeft)
        let gap = q.to - q.from
        // The gap takes at least a third of the line, whatever came before it.
        let start = max(c.flow.interval?.start ?? q.from - gap, q.from - 2 * gap), span = max(1, q.to - start)
        let x = { (t: Double) in c.width * CGFloat((t - start) / span) }
        let gx = x(q.from), lx = x(left)
        VStack(alignment: .leading, spacing: 0) {
            Headline(name: "Still here?", timer: FlowFmt.length(gap)) {
                Artwork.robotAsleepBlack.view(height: 24)
            }
            ZStack(alignment: .topLeading) {
                Rectangle().fill(Paper.yellow).place(x: 0, y: 0, width: gx, height: 34)
                Rectangle().fill(Color.white.opacity(0.5)).place(x: gx, y: 0, width: c.width - gx, height: 34)
                // Up to the mark the time is kept; after it, it was time away.
                Hatch(color: Paper.yellow, line: 4, period: 6).place(x: gx, y: 0, width: lx - gx, height: 34)
                Rectangle().strokeBorder(Paper.ink, style: StrokeStyle(lineWidth: 2, dash: [5, 4])).place(x: gx, y: 0, width: c.width - gx, height: 34)
                Rectangle().strokeBorder(Paper.ink, lineWidth: 2).place(x: 0, y: 0, width: gx, height: 34)
                Rectangle().fill(Paper.ink).place(x: lx - 2.5, y: -6, width: 5, height: 46)
            }
            .frame(width: c.width, height: 34, alignment: .topLeading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                let t = start + Double(g.location.x / c.width) * span
                c.ui.leftAt[q.gapId] = min(max((t / 60).rounded() * 60, q.earliestLeft), q.latestLeft)
            })
            .padding(.top, 16)
            ZStack(alignment: .topLeading) {
                ClockText(c.clock(q.from)).offset(x: min(gx, c.width - 80))
                ClockText(c.clock(q.to)).frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.top, 12)
            Actions {
                HStack(spacing: -Paper.line) {
                    step("minus", left - 60 >= q.earliestLeft) { c.ui.leftAt[q.gapId] = left - 60 }
                    Button { c.actions.presenceLeft(q.gapId, at: left) } label: {
                        Marked(text: "Left at \(c.clock(left))") { Image(systemName: "figure.walk").font(.system(size: 13, weight: .bold)) }
                    }
                    .buttonStyle(.paper())
                    step("plus", left + 60 <= q.latestLeft) { c.ui.leftAt[q.gapId] = left + 60 }
                }
                Spacer(minLength: 12)
                Button { c.actions.presenceHere(q.gapId) } label: {
                    Marked(text: "Still here") { CheckIcon(color: Paper.ink) }.padding(.horizontal, 26)
                }
                .buttonStyle(.paper(.primary))
            }
        }
    }

    private func step(_ symbol: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 10, weight: .bold)).frame(width: 2) }
            .buttonStyle(.paper()).disabled(!on).help(symbol == "minus" ? "A minute earlier" : "A minute later")
    }
}

struct NudgeScreen: View {
    let c: FlowContext
    var body: some View {
        Actions(top: 4) {
            BigRest(dueS: c.flow.rest.dueS, rest: c.flow.rest)
            Spacer(minLength: 12)
            Button("Keep going") { c.actions.restKeep() }.buttonStyle(.paper(.bare))
            PaperBreak(c: c, fixed: c.flow.interval?.mode == .timebox, strong: true)
        }
    }
}

struct BreakScreen: View {
    let c: FlowContext
    let now: Flow.BreakNow

    var body: some View {
        let b = now, planned = b.plannedEnd - b.start, open = planned < 1
        Headline(name: b.endAsk && b.kind == .recovery ? "End your break?" : "Break",
                 timer: open ? FlowFmt.elapsed(c.now - b.start) : FlowFmt.left(b.plannedEnd - c.now)) {
            RestMark(size: 20, level: open ? 1 : max(0, 1 - (c.now - b.start) / planned), color: Paper.ink, fill: Paper.pink)
        }
        if !open { FillBar(kind: .rest, share: (c.now - b.start) / planned, width: c.width, broken: b.broken ?? 0).padding(.top, 12) }
        Actions {
            if b.kind == .committed { Marked(text: "Committed") { Image(systemName: "lock.fill").font(.system(size: 12, weight: .bold)) }
                .font(WER.words(14, .semibold)).foregroundStyle(Paper.ink) }
            Spacer(minLength: 12)
            if b.kind == .recovery {
                Button("End break") { c.actions.restEnd(wayOut: false) }.buttonStyle(.paper())
                if b.endAsk { Button("Continue") { c.actions.restContinue() }.buttonStyle(.paper(.rest)) }
            } else if b.wayOut {
                Button("End break") { c.actions.restEnd(wayOut: true) }.buttonStyle(.paper(.bare))
            }
        }
    }
}

/// In a meeting: how long it has run, and the way out of it.
struct MeetingScreen: View {
    let c: FlowContext
    let meeting: Flow.MeetingNow

    var body: some View {
        let m = meeting
        VStack(alignment: .leading, spacing: 0) {
            if FinishBar.shown(c) { FinishBar(c: c).padding(.bottom, 18) }
            Headline(name: m.ask == nil ? m.name : "Meeting over?", timer: FlowFmt.elapsed(c.now - m.start)) { MeetingIcon(size: 20) }
            FillBar(kind: .meeting, share: (c.now - m.start) / max(60, m.end - m.start), width: c.width).padding(.top, 12)
            HStack {
                ClockText(c.clock(m.start))
                Spacer()
                if m.ask != nil { ClockText(m.name); Spacer() }
                ClockText(c.clock(m.end))
            }
            .padding(.top, 9)
            Actions {
                if m.ask == nil, m.call != true {
                    Button("Next interval") { c.ui.openPreparation(c.flow.prep, focus: false) }.buttonStyle(.paper(.bare))
                }
                Spacer(minLength: 12)
                if m.ask != nil {
                    Button("Still in it") { c.actions.meetingStill() }.buttonStyle(.paper()).accessibilityIdentifier("usage:meeting.still")
                }
                Button("End meeting") { c.actions.meetingDone() }.buttonStyle(.paper(.primary)).accessibilityIdentifier("usage:meeting.done")
            }
        }
    }
}

struct FinishScreen: View {
    let c: FlowContext
    static let stretches: [(minutes: Double, short: String)] = [(15, "15 min"), (30, "30 min"), (60, "1 h")]

    var body: some View {
        Headline(name: "Time to stop", timer: c.clock(c.flow.finish.at ?? c.now)) { FlagIcon(color: Paper.ink).scaleEffect(1.4) }
        Actions {
            MoreTime { c.actions.stopMore(minutes: $0) }
            Spacer(minLength: 12)
            Button("Stop for today") { c.actions.stopForToday() }.buttonStyle(.paper(.primary))
        }
    }
}

/// The three stretches of more time, one control.
struct MoreTime: View {
    var small = false
    let add: (Double) -> Void
    var body: some View {
        HStack(spacing: -Paper.line) {
            ForEach(FinishScreen.stretches, id: \.minutes) { s in
                Button("+\(s.short)") { add(s.minutes) }.buttonStyle(.paper(small: small)).accessibilityIdentifier("usage:day.more_time")
            }
        }
    }
}

/// A stop's last minutes: the hard one counts to the lock, the soft one to the question.
struct AheadScreen: View {
    let c: FlowContext
    let hard: Bool

    var body: some View {
        let at = (hard ? c.flow.finish.lockAt : nil) ?? c.flow.finish.at ?? c.now
        Headline(name: hard ? "Screens lock at \(c.clock(at))" : "Finish at \(c.clock(at))", timer: FlowFmt.left(at - c.now)) {
            Group { if hard { HardStopIcon(color: Paper.ink) } else { FlagIcon(color: Paper.ink) } }.scaleEffect(1.4)
        }
        if FinishBar.shown(c) { FinishBar(c: c).padding(.top, 18) } else {
            Actions {
                Spacer(minLength: 12)
                if hard { Button("Lock now") { c.actions.lockNow() }.buttonStyle(.paper()) } else {
                    Button("Move") { FinishControl.toggle(c) }.buttonStyle(.paper(.bare))
                    Button("OK") { c.ui.page = .moment }.buttonStyle(.paper())
                }
            }
        }
    }
}

struct DoneScreen: View {
    let c: FlowContext
    var body: some View {
        let f = c.flow.finish
        Headline(name: "Done for today", timer: c.clock(f.stoppedAt ?? c.now)) { Artwork.robotBlack.view(height: 24) }
        if FinishBar.shown(c) { FinishBar(c: c).padding(.top, 16) }
        DayLine(c: c, width: c.width, clock: false).padding(.top, 14)
        Actions(top: 18) {
            Spacer(minLength: 12)
            if f.mode == "hard" { Button("Work some more") { c.actions.resumeDay(minutes: 15) }.buttonStyle(.paper()) } else {
                MoreTime { c.actions.resumeDay(minutes: $0) }
            }
        }
    }
}

/// The day's finish: its kind, its time, and Set.
struct FinishBar: View {
    let c: FlowContext

    static func shown(_ c: FlowContext) -> Bool { c.ui.finishDraft != nil || undoing(c) }
    static func undoing(_ c: FlowContext) -> Bool { c.flow.finish.undoUntil.map { $0 > c.now } ?? false }
    static func kind(_ c: FlowContext) -> String {
        let f = c.flow.finish
        return f.tight ? "hard" : c.ui.finishKind ?? f.proposedMode ?? (f.at == nil ? "none" : f.mode ?? "soft")
    }

    var body: some View {
        let f = c.flow.finish, kind = Self.kind(c)
        let minutes = c.ui.finishDraft ?? Self.minutes(f, now: c.now, tzOffset: c.tzOffset)
        // A confirmed hard stop only moves earlier.
        let held = f.tight ? Self.minutes(f, now: c.now, tzOffset: c.tzOffset) : 23 * 60 + 45
        HStack(spacing: 12) {
            if Self.undoing(c), c.ui.finishDraft == nil {
                HardStopIcon(color: Paper.ink)
                Text("Hard stop \(f.at.map(c.clock) ?? "")").font(WER.words(14, .semibold)).foregroundStyle(Paper.ink).capMiddle(Faces.sans(.semibold), 14)
                Spacer()
                Button("Undo \(Int(max(0, (f.undoUntil ?? c.now) - c.now).rounded(.up)))") { c.actions.undoStop() }.buttonStyle(.paper(small: true))
            } else {
                if f.tight { HardStopIcon(color: Paper.ink) } else {
                    PaperChoice(items: [("soft", "Soft stop"), ("hard", "Hard stop"), ("none", "No stop")], picked: kind, id: "finish.kind") {
                        c.ui.finishKind = $0
                        c.ui.finishDraft = minutes
                    }
                    .frame(width: 270)
                }
                if kind != "none" {
                    HStack(spacing: 0) {
                        step("minus", minutes > 0) { c.ui.finishDraft = max(0, minutes - 15); c.ui.finishKind = kind }
                        Text(FinishControl.clock(minutes)).font(WER.figure(16, .semibold)).foregroundStyle(Paper.ink)
                            .capMiddle(Faces.mono(.semibold), 16).frame(width: 62)
                        step("plus", minutes < held) { c.ui.finishDraft = min(held, minutes + 15); c.ui.finishKind = kind }
                    }
                }
                Spacer(minLength: 8)
                Button("Set finish") {
                    c.actions.setStop(mode: kind == "none" ? "none" : f.tight ? nil : kind, finish: kind == "none" ? nil : FinishControl.clock(minutes))
                    c.ui.finishDraft = nil
                    c.ui.finishKind = nil
                }
                .buttonStyle(.paper(small: true))
                .disabled(f.tight && minutes >= held)
            }
        }
        .frame(height: 28)
        .padding(.bottom, 14)
        .overlay(alignment: .bottom) { Rectangle().fill(Paper.rule).frame(height: 1) }
    }

    private func step(_ symbol: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(Paper.ink).frame(width: 28, height: 28)
                .overlay(Rectangle().strokeBorder(Paper.ink, lineWidth: Paper.line)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!on).opacity(on ? 1 : 0.35).help(symbol == "minus" ? "Earlier" : "Later")
    }

    /// The finish as minutes after local midnight, on the quarter hour: the day's, the
    /// proposed one, or the next whole hour at least an hour ahead.
    static func minutes(_ f: Flow.Finish, now: Double, tzOffset: Double) -> Int {
        func local(_ t: Double) -> Int { Int(((t + tzOffset).truncatingRemainder(dividingBy: 86_400) / 60 / 15).rounded()) * 15 }
        if let at = f.at { return min(23 * 60 + 45, local(at)) }
        if let p = f.proposed, let m = Fmt.parseClock(p), Double(m) * 60 > (now + tzOffset).truncatingRemainder(dividingBy: 86_400) { return Int(m) }
        return min(23 * 60 + 45, (local(now) / 60 + 2) * 60)
    }
}

enum FinishControl {
    /// Opens the finish bar, or closes it: from the strip's flag or the day's.
    @MainActor static func toggle(_ c: FlowContext) {
        c.ui.finishDraft = c.ui.finishDraft == nil ? FinishBar.minutes(c.flow.finish, now: c.now, tzOffset: c.tzOffset) : nil
        c.ui.finishKind = nil
    }
    static func clock(_ minutes: Int) -> String { String(format: "%02d:%02d", minutes / 60, minutes % 60) }
}

// MARK: The side panel

/// What comes up while an interval runs stands in a panel that moves out on the right:
/// its mark, one figure, its buttons.
struct NoticePanel: View {
    let c: FlowContext
    let kind: NoticePlan.Kind
    static let width = CGFloat(NoticePlan.panelWidth)

    var body: some View {
        let f = c.flow
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: c.headroom)
            VStack(alignment: .leading, spacing: 0) {
                switch kind {
                case .rest: BigRest(dueS: f.rest.dueS, rest: f.rest)
                case .finish: figure(c.clock(f.finish.at ?? c.now)) { FlagIcon(color: Paper.ink).scaleEffect(1.6) }
                case .hardStop: figure(FlowFmt.left((f.finish.lockAt ?? f.finish.at ?? c.now) - c.now)) { HardStopIcon(color: Paper.ink).scaleEffect(1.6) }
                case .softStop: figure(FlowFmt.left((f.finish.at ?? c.now) - c.now)) { FlagIcon(color: Paper.ink).scaleEffect(1.6) }
                case .meeting:
                    figure(f.meeting.map { c.clock($0.start) } ?? "") { MeetingIcon(size: 22) }
                    Text(f.meeting?.name ?? "").font(WER.words(14, .semibold)).foregroundStyle(Paper.ink).lineLimit(2).padding(.top, 10)
                }
                Spacer(minLength: 22)
                buttons
            }
            .padding(.horizontal, 22).padding(.top, 20).padding(.bottom, FlowIsland.bottomPad)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .overlay(alignment: .leading) { Rectangle().fill(Paper.ink).frame(width: 2) }
        }
        .frame(width: Self.width, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .contain)
    }

    private func figure<Mark: View>(_ value: String, @ViewBuilder _ mark: () -> Mark) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            mark().onCaps(Faces.mono(.semibold), 30)
            Text(value).font(WER.figure(30, .semibold)).foregroundStyle(Paper.ink).lineLimit(1).fixedSize()
        }
    }

    @ViewBuilder private var buttons: some View {
        switch kind {
        case .rest:
            VStack(alignment: .trailing, spacing: 8) {
                HStack(spacing: 4) {
                    Button("Keep going") { c.actions.restKeep() }.buttonStyle(.paper(.bare))
                    Spacer(minLength: 0)
                    PaperBreak(c: c, fixed: c.flow.interval?.mode == .timebox, strong: true)
                }
            }
        case .finish:
            VStack(spacing: 10) {
                MoreTime(small: true) { c.actions.stopMore(minutes: $0) }.frame(maxWidth: .infinity, alignment: .leading)
                Button("Stop for today") { c.actions.stopForToday() }.buttonStyle(.paper(.primary, fills: true))
            }
        case .hardStop: Button("Lock now") { c.actions.lockNow() }.buttonStyle(.paper(fills: true))
        case .softStop:
            HStack(spacing: 8) {
                Button("Move") { FinishControl.toggle(c) }.buttonStyle(.paper(fills: true))
                Button("OK") { c.ui.page = .moment }.buttonStyle(.paper(fills: true))
            }
        case .meeting:
            HStack(spacing: 4) {
                Button("Not now") { c.ui.meetingSeen = c.flow.meeting?.line }.buttonStyle(.paper(.bare))
                Button("Join") { c.actions.meetingStart() }.buttonStyle(.paper(.primary, fills: true))
                    .help("End the interval; the meeting takes over").accessibilityIdentifier("usage:meeting.start")
            }
        }
    }
}
