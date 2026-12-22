import AppKit
import WERCore
import WERStrip
import SwiftUI

/// The first run: a yellow cover, then four pages on paper. Each says one thing, shows
/// it with the marks the island uses, and has one yellow button at most.
struct OnboardingView: View {
    let m: OnboardingModel

    static let pad: CGFloat = 44
    static let width = OnboardingController.size.width - 2 * pad

    var body: some View {
        Group {
            switch m.step {
            case .opening: OpeningPage(m: m)
            case .loop: LoopPage(m: m)
            case .capture: CapturePage(m: m)
            case .finish: FinishPage(m: m)
            case .interval: FirstIntervalPage(m: m)
            }
        }
        .frame(width: OnboardingController.size.width, height: OnboardingController.size.height, alignment: .topLeading)
        .environment(\.colorScheme, .light)
        // The window has no title bar of its own; its pages run up to its top edge.
        .ignoresSafeArea()
    }
}

// MARK: The opening

/// The cover, a loud surface: black on yellow only. While the collector is looked for
/// the robot sleeps, and it wakes as capture answers.
struct OpeningPage: View {
    let m: OnboardingModel

    var body: some View {
        let need = m.checklist.need
        VStack(alignment: .leading, spacing: 0) {
            // The artwork carries its own clear space on the yellow ground.
            Artwork.taglineLockupOnYellow.view(height: 178).padding(.leading, 21 - OnboardingView.pad).padding(.top, 34)
            Text("To work and live well with AI, we need to become more human, less robot.")
                .font(WER.words(22, .bold)).lineSpacing(3).fixedSize(horizontal: false, vertical: true).padding(.top, 22)
            Text("We Eat Robots helps you tame the bots and fine-tune yourself, so you get back the rest, focus, and life that bring out the best in both of you.")
                .font(WER.words(15)).lineSpacing(5).fixedSize(horizontal: false, vertical: true).padding(.top, 14)
            Spacer(minLength: 24)
            Rectangle().fill(.black).frame(height: 2)
            HStack(spacing: 12) {
                // On its head, not its antenna, as beside the notch.
                (need == .wait ? Artwork.robotAsleepBlack : .robotBlack).view(height: 34).frame(width: 38, height: 34, alignment: .leading)
                    .offset(y: -34 * CompactIsland.headDropShare)
                Text(Self.status(m.checklist)).font(WER.words(15, .medium)).capMiddle(Faces.sans(.medium), 15)
            }
            .padding(.top, 20)
            Button("Fine-tune yourself") { m.go(.loop) }
                .buttonStyle(CoverPageButtonStyle()).keyboardShortcut(.defaultAction)
                .padding(.top, 26).padding(.bottom, 40)
        }
        .foregroundStyle(.black)
        .padding(.horizontal, OnboardingView.pad)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(WER.yellow)
    }

    static func status(_ c: CaptureChecklist) -> String {
        switch c.need {
        case .wait: return "Waking up"
        case nil: return "Awake, and it sees your sessions"
        case .openSession, .reload: return "Awake, and waiting for a session"
        default: return "Awake, and it needs a hand with the setup"
        }
    }
}

/// The one button a yellow ground takes: a black fill, the label in white, on the
/// button's center by its capital height.
struct CoverPageButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 0) { configuration.label }
            .font(WER.words(16, .semibold)).foregroundStyle(.white).lineLimit(1).fixedSize()
            .capMiddle(Faces.sans(.semibold), 16)
            .padding(.horizontal, 26)
            .frame(height: 46)
            .background(Color.black)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Rectangle())
    }
}

// MARK: The paper pages

/// A page: its headline, a line under it, its content, and the row that leads on.
struct PaperPage<Content: View, Buttons: View>: View {
    let m: OnboardingModel
    let title: String
    let lead: String
    @ViewBuilder let content: () -> Content
    @ViewBuilder let buttons: () -> Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(title).font(WER.headline).foregroundStyle(Paper.ink)
                Spacer(minLength: 0)
                PageMarks(step: m.step).onCaps(Faces.sans(.bold), 28)
            }
            Text(lead).font(WER.words(15)).lineSpacing(4).foregroundStyle(Paper.ink2).fixedSize(horizontal: false, vertical: true).padding(.top, 8)
            content().padding(.top, 26)
            Spacer(minLength: 12)
            if let problem = m.problem {
                Text(problem).font(WER.words(12.5, .medium)).foregroundStyle(Paper.ink).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled).padding(.bottom, 14)
            }
            HStack(spacing: 10) {
                Button("Back") { m.go(m.step.back) }.buttonStyle(.paper(.bare)).padding(.leading, -8)
                Spacer(minLength: 0)
                buttons()
            }
            .frame(height: 36)
        }
        .padding(.horizontal, OnboardingView.pad).padding(.top, 60).padding(.bottom, 40)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(Sheet().background(Paper.ground))
    }
}

/// Which of the four pages this is.
struct PageMarks: View {
    let step: OnboardingStep

    var body: some View {
        HStack(spacing: 7) {
            ForEach(OnboardingStep.allCases.dropFirst(), id: \.self) { s in
                Rectangle().fill(s == step ? Paper.ink : .clear).frame(width: 9, height: 9)
                    .overlay(Rectangle().strokeBorder(Paper.ink, lineWidth: Paper.line))
            }
        }
        .accessibilityElement().accessibilityLabel("Page \(step.rawValue) of \(OnboardingStep.allCases.count - 1)")
    }
}

/// A mark in its column, a term, and what it means.
private struct TermRow<Mark: View>: View {
    let term: String
    let text: String
    @ViewBuilder let mark: () -> Mark

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            mark().frame(width: 24).onCaps(Faces.sans(.bold), 15)
            VStack(alignment: .leading, spacing: 4) {
                Text(term).font(WER.words(15, .bold)).foregroundStyle(Paper.ink)
                Text(text).font(WER.words(14)).lineSpacing(3).foregroundStyle(Paper.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: The loop

/// The app's one loop: a day drawn as the island draws it, and its four words.
struct LoopPage: View {
    let m: OnboardingModel
    private static let rule = RestPolicy()

    var body: some View {
        PaperPage(m: m, title: "The human loop",
                  lead: "Bots run the robot loop: prompt, answer, repeat, and they never tire. This one is yours.") {
            VStack(alignment: .leading, spacing: 0) {
                DayPicture()
                VStack(alignment: .leading, spacing: 18) {
                    TermRow(term: "Session", text: "A Claude Code conversation you have open. The app sees which one you work in.") { SessionIcon(color: Paper.ink) }
                    TermRow(term: "Interval", text: "A stretch of work you start, on one session. Black is time in another.") {
                        Rectangle().fill(Paper.yellow).frame(width: 18, height: 12).overlay(Rectangle().strokeBorder(Paper.ink, lineWidth: 2))
                    }
                    TermRow(term: "Rest due", text: "The rest you owe yourself: 1 minute for every \(Int(Self.rule.ratio)) at the screen. At \(Int(Self.rule.strongS / 60)), the app asks for it.") {
                        RestMark(size: 16, level: 0.6, color: Paper.ink, fill: Paper.pink)
                    }
                    TermRow(term: "Finish", text: "The end of your day. The app asks you to stop, or locks the screens.") { FlagIcon(color: Paper.ink) }
                }
                .padding(.top, 28)
            }
        } buttons: {
            Button("Continue") { m.go(.capture) }.accessibilityIdentifier("usage:welcome.next").buttonStyle(.paper(.primary)).keyboardShortcut(.defaultAction)
        }
    }
}

/// A day in one line: an interval with a visit to another session, the rest after it, once more, and the finish.
private struct DayPicture: View {
    var body: some View {
        let w = OnboardingView.width, h: CGFloat = 26
        ZStack(alignment: .topLeading) {
            Rectangle().fill(Paper.ink).place(x: 0, y: 15 + h - 2, width: w, height: 2)
            interval(x: 0, width: 168, other: 84..<108)
            rest(x: 174, width: 40)
            interval(x: 220, width: 132, other: nil)
            rest(x: 358, width: 34)
            FlagIcon(color: Paper.ink).at(x: w - 14, y: 15 + h - 15)
        }
        .frame(width: w, height: 15 + h, alignment: .topLeading)
        .accessibilityElement().accessibilityLabel("A day: an interval, rest, an interval, rest, and the finish")
    }

    private func interval(x: CGFloat, width: CGFloat, other: Range<CGFloat>?) -> some View {
        ZStack(alignment: .topLeading) {
            Rectangle().fill(Paper.yellow)
            if let other { Rectangle().fill(Paper.ink).place(x: other.lowerBound, y: 0, width: other.upperBound - other.lowerBound, height: 26) }
            Rectangle().strokeBorder(Paper.ink, lineWidth: 2)
        }
        .frame(width: width, height: 26, alignment: .topLeading).offset(x: x, y: 15)
    }

    private func rest(x: CGFloat, width: CGFloat) -> some View {
        Rectangle().fill(Paper.pink).overlay(Rectangle().strokeBorder(Paper.ink, lineWidth: 2))
            .frame(width: width, height: 26).offset(x: x, y: 15)
    }
}

// MARK: Capture

/// Whether capture works, as four checks; the first one open says what to do.
struct CapturePage: View {
    let m: OnboardingModel

    var body: some View {
        let c = m.checklist
        PaperPage(m: m, title: Self.title(c),
                  lead: "Capture keeps names and times: your sessions, and when you use the Mac. Never your words, and nothing leaves it.") {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(CaptureChecklist.Step.allCases, id: \.self) { s in
                    Rectangle().fill(s == .folder ? Paper.ink : Paper.rule).frame(height: s == .folder ? 2 : 1)
                    row(s, c)
                    if c.step == s, let need = c.need { NeedView(m: m, need: need).padding(.leading, 32).padding(.bottom, 18) }
                }
            }
        } buttons: {
            // One yellow: this one, unless a step above has its own button.
            if c.works {
                Button("Continue") { m.go(.finish) }.accessibilityIdentifier("usage:welcome.next").buttonStyle(.paper(.primary)).keyboardShortcut(.defaultAction)
            } else if OnboardingPlan.setUp(c) {
                Button("Continue") { m.go(.finish) }.accessibilityIdentifier("usage:welcome.next").buttonStyle(.paper())
            } else {
                Button("Skip for now") { m.go(.finish) }.buttonStyle(.paper())
            }
        }
    }

    static func title(_ c: CaptureChecklist) -> String {
        switch c.need {
        case nil: return "Capture works"
        case .wait: return "Starting capture"
        case .openSession, .reload: return "One prompt to go"
        case .allow, .repairScope, .installPlugin, .enablePlugin: return "Set up capture"
        case .replaceCollector: return "Another build is running"
        case .startCollector: return "Capture is not running"
        }
    }

    private func row(_ s: CaptureChecklist.Step, _ c: CaptureChecklist) -> some View {
        let met = c.met(s), now = c.step == s
        return HStack(spacing: 14) {
            Rectangle().fill(met ? Paper.ink : .clear).frame(width: 18, height: 18)
                .overlay(Rectangle().strokeBorder(Paper.ink, lineWidth: Paper.line))
                .overlay { if met { CheckIcon(color: Paper.ground) } }
            Text(Self.name(s)).font(WER.words(15, met || now ? .semibold : .medium)).foregroundStyle(Paper.ink)
                .capMiddle(Faces.sans(met || now ? .semibold : .medium), 15)
            Spacer(minLength: 12)
            if met, let v = value(s) {
                Text(v).font(WER.words(13)).foregroundStyle(Paper.ink2).lineLimit(1).truncationMode(.tail).capMiddle(Faces.sans(), 13)
            }
        }
        .frame(height: 42)
        .opacity(met || now ? 1 : 0.4)
        .accessibilityElement(children: .combine).accessibilityValue(met ? "done" : now ? "to do" : "waits")
    }

    static func name(_ s: CaptureChecklist.Step) -> String {
        switch s {
        case .folder: return "Claude Code folder"
        case .collector: return "Collector"
        case .plugin: return "Claude Code plugin"
        case .session: return "First session"
        }
    }

    private func value(_ s: CaptureChecklist.Step) -> String? {
        switch s {
        case .folder:
            guard case .folders(let dirs) = m.facts.scope else { return nil }
            return dirs.map { ClaudeSetup.short($0, home: m.home) }.joined(separator: ", ")
        case .collector: return "Running"
        case .plugin: return "On"
        case .session: return m.facts.seen?.name
        }
    }
}

/// What to do about the open check, with its one button.
private struct NeedView: View {
    let m: OnboardingModel
    let need: CaptureChecklist.Need

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch need {
            case .allow(let found):
                if found.count > 1 {
                    text("Tick the ones capture may read.")
                    let list = VStack(alignment: .leading, spacing: 12) { ForEach(found, id: \.self) { folder($0) } }
                    // The page keeps its size, however many there are.
                    if found.count > 3 { ScrollView { list.frame(maxWidth: .infinity, alignment: .leading) }.frame(height: 80) } else { list }
                } else {
                    text("Capture may read \(found.first.map(short) ?? "~/.claude"), where Claude Code keeps its sessions.")
                }
                text("macOS then asks for Accessibility. It tells capture which chat the Claude app shows, and you can refuse it.")
                Button("Allow") { m.allow() }.buttonStyle(.paper(.primary)).disabled(m.ticked.isEmpty).keyboardShortcut(.defaultAction)
            case .repairScope:
                text("The file that names the folder can't be read. Run this in the app's repository folder. It writes a new one and keeps a copy.")
                command("scripts/cutover scope --config-dir ~/.claude", primary: true) {
                    Button("Try again") { m.startCapture() }.buttonStyle(.paper())
                }
            case .wait:
                text("Looking for the collector, the part that keeps the record.")
            case .replaceCollector:
                text("Its collector keeps the record now. This app's own can take its place, and the record carries on.")
                Button("Replace it") { m.replaceCollector() }.buttonStyle(.paper(.primary)).keyboardShortcut(.defaultAction)
            case .startCollector(let why):
                text("The collector keeps the record. Until it runs, what your sessions report waits for it.")
                Text(why).font(WER.words(12.5)).lineSpacing(3).foregroundStyle(Paper.ink3).lineLimit(5).truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Button("Start capture") { m.startCapture() }.buttonStyle(.paper(.primary)).keyboardShortcut(.defaultAction)
            case .installPlugin(let dirs):
                text("It tells capture when a session starts and when you prompt it. In Terminal, in the app's repository folder:")
                command(ClaudeSetup.installCommand(dirs[0], home: m.home), primary: true)
            case .enablePlugin(let dirs):
                text("It is installed and switched off. In Terminal:")
                command(ClaudeSetup.enableCommand(dirs[0], home: m.home), primary: true)
            case .openSession:
                text("Send a prompt in Claude Code. This page sees it within seconds.")
                text("A session that was open before the plugin needs this first:")
                command("/reload-plugins")
            case .reload(let n):
                text(n == 1 ? "One session is open, from before the plugin. Type this in it, then send a prompt:"
                            : "\(n) sessions are open, from before the plugin. Type this in each, then send a prompt:")
                command("/reload-plugins", primary: true)
            }
        }
    }

    private func short(_ path: String) -> String { ClaudeSetup.short(path, home: m.home) }

    private func text(_ s: String) -> some View {
        Text(s).font(WER.words(14)).lineSpacing(3).foregroundStyle(Paper.ink2).fixedSize(horizontal: false, vertical: true)
    }

    private func folder(_ path: String) -> some View {
        let on = m.ticked.contains(path)
        return Button { m.tick(path) } label: {
            HStack(spacing: 10) {
                Rectangle().fill(on ? Paper.ink : .clear).frame(width: 14, height: 14)
                    .overlay(Rectangle().strokeBorder(Paper.ink, lineWidth: Paper.line))
                    .overlay { if on { CheckIcon(color: Paper.ground) } }
                Text(short(path)).font(WER.figure(13, .medium)).foregroundStyle(Paper.ink).capMiddle(Faces.mono(.medium), 13)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityValue(on ? "on" : "off").accessibilityIdentifier("usage:capture.folder")
    }

    /// A command to run elsewhere, and Copy.
    private func command<More: View>(_ s: String, primary: Bool = false, @ViewBuilder more: () -> More = { EmptyView() }) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(s).font(WER.figure(11, .medium)).lineSpacing(4).foregroundStyle(Paper.ink).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.white.opacity(0.5)).overlay(Rectangle().strokeBorder(Paper.ink, lineWidth: Paper.line))
            HStack(spacing: 10) {
                Button(m.copied == s ? "Copied" : "Copy") { m.copy(s) }.buttonStyle(.paper(primary ? .primary : .outline, small: !primary))
                more()
            }
        }
    }
}

// MARK: The finish

/// The usual finish: its kind, its time, and what it will do.
struct FinishPage: View {
    let m: OnboardingModel
    @Environment(\.renderMode) private var mode

    var body: some View {
        let running = m.checklist.running, kind = m.finish.kind
        PaperPage(m: m, title: "When does your day stop?",
                  lead: "Bots work on after you leave. Pick the hour you stop on a usual day. Any day can have its own.") {
            if running {
                VStack(alignment: .leading, spacing: 0) {
                    PaperChoice(items: [("soft", "Soft stop"), ("hard", "Hard stop"), ("none", "No stop")], picked: kind, id: "setting.default_kind") {
                        m.pick(kind: $0)
                    }
                    if kind != "none" {
                        HStack(spacing: 18) {
                            step("minus", "Earlier", -15)
                            Text(m.finish.time).font(WER.figure(44, .semibold)).foregroundStyle(Paper.ink).capMiddle(Faces.mono(.semibold), 44)
                            step("plus", "Later", 15)
                        }
                        .frame(maxWidth: .infinity).padding(.top, 40)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        if kind != "none" { StopIcon(mode: kind, color: Paper.ink).frame(width: 24).onCaps(Faces.sans(), 15) }
                        Text(says(kind)).font(WER.words(15)).lineSpacing(4).foregroundStyle(Paper.ink).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 36)
                }
            } else {
                NotRunning()
            }
        } buttons: {
            if running {
                Button(kind == "none" ? "Go without" : "Set finish") { m.setFinish() }
                    .buttonStyle(.paper(.primary)).keyboardShortcut(.defaultAction).disabled(m.busy)
            } else {
                Button("Skip for now") { m.go(.interval) }.buttonStyle(.paper())
                Button("Set up capture") { m.go(.capture) }.buttonStyle(.paper(.primary)).keyboardShortcut(.defaultAction)
            }
        }
    }

    private func says(_ kind: String) -> String {
        let tomorrow = mode == .live && m.finishToday(now: Date().timeIntervalSince1970) == nil && m.flow?.finish.settled != true
        switch kind {
        case "none": return "The day runs on until you stop it. Settings has the finish when you want one."
        case "hard": return "Your screens lock until the next morning. You confirm it each day first, so today only asks."
        default: return "The app asks you to stop, and you can take more time." + (tomorrow ? " It starts tomorrow." : "")
        }
    }

    private func step(_ symbol: String, _ help: String, _ by: Int) -> some View {
        Button { m.pick(time: SettingsPage.shift(m.finish.time, by: by)) } label: {
            Image(systemName: symbol).font(.system(size: 13, weight: .bold)).foregroundStyle(Paper.ink).frame(width: 36, height: 36)
                .overlay(Rectangle().strokeBorder(Paper.ink, lineWidth: Paper.line)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help)
    }
}

/// Capture keeps the finish and the intervals, so a page that needs it says so.
private struct NotRunning: View {
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Artwork.robotAsleepBlack.view(height: 30).frame(width: 34, alignment: .leading).onCaps(Faces.sans(.semibold), 15)
            Text("Capture keeps this for you, and it is not running yet.").font(WER.words(15, .semibold)).lineSpacing(4).foregroundStyle(Paper.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: The first interval

/// Where the app lives from here, and the first interval.
struct FirstIntervalPage: View {
    let m: OnboardingModel

    var body: some View {
        let running = m.checklist.running, started = OnboardingPlan.started(m.flow)
        PaperPage(m: m, title: started ? "You have started" : "Your first interval",
                  lead: "The app lives in the notch. A screen without a notch gets one drawn.") {
            VStack(alignment: .leading, spacing: 0) {
                NotchPicture()
                VStack(alignment: .leading, spacing: 18) {
                    TermRow(term: "Rest the pointer on the notch", text: "The island opens with your sessions, the next interval, and Break.") {
                        Image(systemName: "cursorarrow").font(.system(size: 15, weight: .semibold)).foregroundStyle(Paper.ink)
                    }
                    TermRow(term: "Or press \(GlobalShortcuts.Action.interval.keys)", text: "The island opens. The same keys again start an interval.") {
                        Image(systemName: "keyboard").font(.system(size: 14, weight: .semibold)).foregroundStyle(Paper.ink)
                    }
                    if !running, !started {
                        TermRow(term: "Capture is not running", text: "It keeps your intervals, so it comes first.") {
                            Artwork.robotAsleepBlack.view(height: 20)
                        }
                    } else if !started {
                        TermRow(term: "Start now", text: "The interval takes the first session you work in. End it whenever you like.") {
                            Rectangle().fill(Paper.yellow).frame(width: 18, height: 12).overlay(Rectangle().strokeBorder(Paper.ink, lineWidth: 2))
                        }
                    }
                }
                .padding(.top, 26)
            }
        } buttons: {
            if started {
                Button("Open the island") { leave() }.buttonStyle(.paper(.primary)).keyboardShortcut(.defaultAction)
            } else if running {
                Button("Not now") { leave() }.buttonStyle(.paper()).accessibilityIdentifier("usage:welcome.not_now")
                Button("Start \(m.minutes) min") { m.start() }.buttonStyle(.paper(.primary)).keyboardShortcut(.defaultAction).disabled(m.busy)
                    .accessibilityIdentifier("usage:start")
            } else {
                Button("Close") { m.close() }.buttonStyle(.paper()).accessibilityIdentifier("usage:welcome.not_now")
                Button("Set up capture") { m.go(.capture) }.buttonStyle(.paper(.primary)).keyboardShortcut(.defaultAction)
            }
        }
    }

    private func leave() {
        m.close()
        m.openIsland()
    }
}

/// The top of a screen: the notch with the closed island around it, and the pointer on its way there.
private struct NotchPicture: View {
    var body: some View {
        let w = OnboardingView.width
        ZStack(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.5))
            Rectangle().fill(Paper.rule).frame(height: 24)
            UnevenRoundedRectangle(bottomLeadingRadius: 9, bottomTrailingRadius: 9).fill(.black).frame(width: 190, height: 30)
                .overlay(alignment: .leading) { Artwork.robotWhite.view(height: 18).padding(.leading, 12) }
            Image(systemName: "cursorarrow").font(.system(size: 22, weight: .semibold)).foregroundStyle(Paper.ink).offset(x: 34, y: 44)
        }
        .frame(width: w, height: 88, alignment: .top).clipped()
        .overlay(Rectangle().strokeBorder(Paper.ink, lineWidth: 2))
        .accessibilityHidden(true)
    }
}
