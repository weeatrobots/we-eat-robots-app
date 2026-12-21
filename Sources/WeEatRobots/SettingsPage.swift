import AppKit
import EventKit
import WERCore
import WERStrip
import SwiftUI

/// Settings on the sheet: one row per choice, no more words than its name.
struct SettingsPage: View {
    let c: FlowContext
    @AppStorage(ShellDefaults.collapsedFaceKey) private var collapsedFace = CompactFace.ring.rawValue
    @AppStorage(ShellDefaults.breakEndSound) private var breakEndSound = true
    @AppStorage(ShellDefaults.targetSound) private var targetSound = true
    @AppStorage(ShellDefaults.closeOnPointerOut) private var closeOnPointerOut = false
    @AppStorage(ShellDefaults.askBeforeDone) private var askBeforeDone = true
    @AppStorage(UsageTracker.defaultsKey) private var usageLog = true
    @State private var loginState = LoginItem.state
    @State private var loginError: String?
    @Environment(\.renderMode) private var mode

    private static let gap: CGFloat = 40

    var body: some View {
        let parts = c.actions.settingsParts()
        let w = (c.width - Self.gap) / 2
        VStack(alignment: .leading, spacing: 0) {
            Headline(name: "Settings") { Image(systemName: "gearshape.fill").font(.system(size: 17, weight: .semibold)).foregroundStyle(Paper.ink) }
            HStack(alignment: .top, spacing: Self.gap) {
                VStack(alignment: .leading, spacing: 22) {
                    if let store = parts?.store, store.loaded || mode != .live {
                        day(store)
                        breaks(store)
                    }
                    group("App") {
                        toggle("Open at login", loginState == .on || loginState == .needsApproval) { on in
                            UsageTracker.shared.setting("login_item", on)
                            loginError = LoginItem.set(on)
                            loginState = LoginItem.state
                        }
                        toggle("Usage log on this Mac", usageLog) { usageLog = $0 }
                    }
                    if let loginError { note(loginError) }
                }
                .frame(width: w, alignment: .leading)
                VStack(alignment: .leading, spacing: 22) {
                    group("Island") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Beside the notch").font(Paper.row).foregroundStyle(Paper.ink)
                            PaperChoice(items: [(CompactFace.nothing.rawValue, "None"), (CompactFace.timer.rawValue, "Timer"),
                                                (CompactFace.ring.rawValue, "Ring"), (CompactFace.rest.rawValue, "Rest")],
                                        picked: collapsedFace, id: "setting.collapsed_face") { collapsedFace = $0 }
                        }
                        .padding(.vertical, 8)
                        toggle("Close when the pointer leaves", closeOnPointerOut) { closeOnPointerOut = $0 }
                        toggle("Ask before a session is done", askBeforeDone) { askBeforeDone = $0 }
                        toggle("Sound at the end of a break", breakEndSound) { breakEndSound = $0 }
                        toggle("Sound at the target", targetSound) { targetSound = $0 }
                    }
                    group("Keys") {
                        ForEach([("Next interval", GlobalShortcuts.Action.interval), ("Island", .island), ("Break", .rest)], id: \.0) { name, action in
                            row(name) { Text(action.keys).font(.system(size: 13, weight: .medium)).foregroundStyle(Paper.ink) }
                        }
                    }
                }
                .frame(width: w, alignment: .leading)
            }
            .padding(.top, 14)
            if let problem = parts?.store.problem { note(problem).padding(.top, 14) }
            Actions {
                Button("Capture") { c.actions.openControl() }.buttonStyle(.paper(.bare))
                Spacer(minLength: 12)
                Button("Done") { c.ui.page = .moment }.buttonStyle(.paper())
            }
        }
        .onAppear { if mode == .live { parts?.store.load() } }
        .onChange(of: parts?.store.loaded) { c.ui.settingsStamp += 1 }
        .onChange(of: parts?.store.problem) { c.ui.settingsStamp += 1 }
        .onChange(of: parts?.store.calendarAccess) { c.ui.settingsStamp += 1 }
    }

    private func day(_ store: ShellSettings) -> some View {
        group("Day") {
            PaperChoice(items: [("soft", "Soft stop"), ("hard", "Hard stop"), ("none", "No stop")], picked: store.defaultKind, id: "setting.default_kind") {
                store.setKind($0)
            }
            .padding(.vertical, 8)
            row("Finish") {
                Stepped(text: store.defaultFinish, width: 54,
                        down: { let v = Self.shift(store.defaultFinish, by: -15); store.defaultFinish = v; store.set(ShellSettings.finishKey, v) },
                        up: { let v = Self.shift(store.defaultFinish, by: 15); store.defaultFinish = v; store.set(ShellSettings.finishKey, v) })
            }
            .opacity(store.defaultKind == "none" ? 0.35 : 1).allowsHitTesting(store.defaultKind != "none")
            row("Start") {
                Stepped(text: store.dayRelease, width: 54,
                        down: { let v = Self.shift(store.dayRelease, by: -15); store.dayRelease = v; store.set(ShellSettings.releaseKey, v) },
                        up: { let v = Self.shift(store.dayRelease, by: 15); store.dayRelease = v; store.set(ShellSettings.releaseKey, v) })
            }
            toggle("Meetings from the calendar", store.calendarEnabled) { store.setMeetings($0) }
            if store.calendarAccess == .fullAccess {
                row("Hard stops in") {
                    Stepped(text: store.hardStopCalendarName, width: 92, words: true,
                            down: { store.stepHardStopCalendar(by: -1) }, up: { store.stepHardStopCalendar(by: 1) })
                }
            } else if [.denied, .restricted, .writeOnly].contains(store.calendarAccess) {
                note("Calendar access is off in System Settings.")
            }
            if !store.hardStopProblem.isEmpty { note(store.hardStopProblem) }
        }
    }

    private func breaks(_ store: ShellSettings) -> some View {
        group("Breaks") {
            row("Timebox wrap-up") {
                Stepped(text: "\(Int(store.graceS))s", width: 54,
                        down: { let v = max(15, store.graceS - 15); store.graceS = v; store.set(ShellSettings.graceKey, v) },
                        up: { let v = min(120, store.graceS + 15); store.graceS = v; store.set(ShellSettings.graceKey, v) })
            }
            toggle("Way out of a committed break", store.wayOut) { store.wayOut = $0; store.set(ShellSettings.wayOutKey, $0) }
        }
    }

    // MARK: Parts

    private func note(_ text: String) -> some View {
        Text(text).font(WER.words(12, .medium)).foregroundStyle(Paper.ink2).fixedSize(horizontal: false, vertical: true)
    }

    private func group<Rows: View>(_ title: String, @ViewBuilder _ rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(WER.words(13.5, .bold)).foregroundStyle(Paper.ink).padding(.bottom, 6)
            Rectangle().fill(Paper.ink).frame(height: 2)
            rows()
        }
    }

    private func row<Control: View>(_ label: String, @ViewBuilder _ control: () -> Control) -> some View {
        HStack(spacing: 12) {
            Text(label).font(Paper.row).foregroundStyle(Paper.ink).lineLimit(1).capMiddle(Faces.sans(.medium), 13.5)
            Spacer(minLength: 8)
            control()
        }
        .frame(height: 34)
    }

    private func toggle(_ label: String, _ on: Bool, _ set: @escaping (Bool) -> Void) -> some View {
        Button { set(!on) } label: {
            row(label) {
                Rectangle().fill(on ? Paper.ink : .clear).frame(width: 18, height: 18)
                    .overlay(Rectangle().strokeBorder(Paper.ink, lineWidth: Paper.line))
                    .overlay { if on { CheckIcon(color: Paper.ground) } }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(label).accessibilityValue(on ? "on" : "off")
    }

    /// `HH:MM` moved by a number of minutes, wrapping at midnight.
    static func shift(_ clock: String, by minutes: Int) -> String {
        let parts = clock.split(separator: ":").compactMap { Int($0) }
        let now = (parts.first ?? 0) * 60 + (parts.count > 1 ? parts[1] : 0)
        let v = ((now + minutes) % 1440 + 1440) % 1440
        return String(format: "%02d:%02d", v / 60, v % 60)
    }
}

/// A value with a step down and a step up beside it.
struct Stepped: View {
    let text: String
    let width: CGFloat
    /// A name rather than a figure: set in the words face.
    var words = false
    let down: () -> Void
    let up: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            step("minus", "Less", down)
            Text(text).font(words ? WER.words(12.5, .medium) : WER.figure(13, .semibold)).foregroundStyle(Paper.ink).lineLimit(1).truncationMode(.middle)
                .capMiddle(words ? Faces.sans(.medium) : Faces.mono(.semibold), words ? 12.5 : 13)
                .frame(width: width)
            step("plus", "More", up)
        }
    }

    private func step(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 9, weight: .bold)).foregroundStyle(Paper.ink).frame(width: 24, height: 24)
                .overlay(Rectangle().strokeBorder(Paper.ink, lineWidth: Paper.line)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help)
    }
}
