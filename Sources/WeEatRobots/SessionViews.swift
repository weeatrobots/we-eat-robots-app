import AppKit
import WERCore
import WERStrip
import SwiftUI

// A session's mark, and the offer that stands under the notch when a session begins.

// MARK: Marks

/// A session's or a group's mark: its app's icon, else the prompt mark. Never the
/// task's diamond.
struct UnitIcon: View {
    let app: String?
    var color: Color = WER.ink2
    /// Larger than the row size for a headline: the app's icon at this size.
    var size: CGFloat = 14

    var body: some View {
        if size == 14 {
            ChatIcon(app: app, color: color)
        } else if let image = app.flatMap(AppIcons.icon) {
            Image(nsImage: image).resizable().interpolation(.high).frame(width: size, height: size)
                .accessibilityLabel(AppIcons.name(app) ?? "Session")
        } else {
            SessionIcon(color: color).scaleEffect(size / 14).frame(width: size, height: size * 12 / 14)
        }
    }
}

/// The app a running or ended interval's focus shows: its own, else its first member's.
func focusApp(_ i: Flow.IntervalNow) -> String? { i.app ?? i.members?.first(where: { $0.app != nil })?.app }

// MARK: The offer

/// The offer, a slip of paper under the notch: the session's app and name, the mode and
/// length (a click opens the choice in place, drawn as Home draws it), Start, and the
/// cross. It never takes the keyboard; the global keys reach it instead.
struct OfferView: View {
    let offer: Flow.Offer
    /// What is due now, for the break a Timebox ends into.
    let rest: Flow.Rest
    let ui: IslandUI
    let actions: StripActions
    let now: Double
    let tz: String?
    let screen: ScreenInfo

    var body: some View {
        let choice = OfferPlan.Choice.of(offer, kept: ui.offerChoice)
        let width = CompactIsland.offerWidth
        let side = CompactIsland.offerSide
        let headroom = Island2Layout.headroom(screen)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                UnitIcon(app: offer.app, color: Paper.ink)
                Text(offer.name).font(WER.words(13, .semibold)).foregroundStyle(Paper.ink).lineLimit(1).truncationMode(.tail)
                    .capMiddle(Faces.sans(.semibold), 13)
                Spacer(minLength: 8)
                if !choice.open {
                    Button { set { $0.open = true } } label: { OfferChip(mode: choice.mode, minutes: choice.minutes) }
                        .buttonStyle(.paper(small: true))
                        .help("Change the kind or the length")
                }
                Button("Start") { start(choice) }.buttonStyle(.paper(.primary, small: true))
                    .help("Start the \(choice.mode == .timebox ? "Timebox" : "interval") now (\(GlobalShortcuts.Action.interval.keys))")
                Button { actions.dismissOffer() } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Paper.ink)
                        .frame(width: 26, height: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Not now")
                .padding(.trailing, -8)
            }
            .padding(.horizontal, side)
            .frame(height: CompactIsland.offerRow)
            if choice.open {
                // A Timebox ends into its break (backlog 175).
                let breakS = choice.mode == .timebox ? RestAhead.breakS(minutes: choice.minutes, dueS: rest.dueS, ratio: rest.ratio) : 0
                HStack(spacing: 7) {
                    PaperChoice(items: [(Flow.Mode.sprint, "Interval"), (.timebox, "Timebox")], picked: choice.mode, id: "offer.kind") { m in
                        set { $0.mode = m }
                    }
                    .frame(width: 172)
                    Spacer(minLength: 8)
                    Text("\(Int(choice.minutes)) min").font(WER.figure(13, .semibold)).foregroundStyle(Paper.ink).capMiddle(Faces.mono(.semibold), 13)
                    Image(systemName: "arrow.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Paper.ink2)
                    Text(FlowFmt.clock(now + choice.minutes * 60, tz: tz)).font(WER.figure(13, .semibold)).foregroundStyle(Paper.ink)
                        .capMiddle(Faces.mono(.semibold), 13)
                    if choice.mode == .timebox {
                        RestMark(size: 13, level: breakS / max(1, rest.strongS), color: Paper.ink, fill: Paper.pink).padding(.leading, 5)
                        Text("\(FlowFmt.minutes(breakS))m").font(WER.figure(13, .semibold)).foregroundStyle(Paper.ink).capMiddle(Faces.mono(.semibold), 13)
                    }
                }
                .lineLimit(1)
                .padding(.horizontal, side)
                .frame(height: CompactIsland.offerChoiceRow)
                PaperLength(minutes: choice.minutes, presets: offer.presetsS.map { ($0 / 60).rounded() }, breakMin: breakS / 60,
                            width: width - 2 * side, id: "offer.length") { m in set { $0.minutes = m } }
                    .frame(height: CompactIsland.offerLineRow)
                    .padding(.horizontal, side)
            }
        }
        .frame(width: width, height: CompactIsland.offerHeight(screen, open: choice.open) - headroom, alignment: .topLeading)
        .background(Sheet(reach: choice.open ? 90 : 44))
        .padding(.top, headroom)
    }

    private func set(_ change: (inout OfferPlan.Choice) -> Void) {
        var c = OfferPlan.Choice.of(offer, kept: ui.offerChoice)
        change(&c)
        ui.offerChoice = c
    }

    private func start(_ choice: OfferPlan.Choice) { actions.startOffer(offer, choice: choice) }
}

/// The offer's mode and length in its button, with the arrow that opens the choice.
struct OfferChip: View {
    let mode: Flow.Mode
    let minutes: Double

    var body: some View {
        HStack(spacing: 7) {
            ModeIcon(mode: mode, color: Paper.ink)
            Text("\(Int(minutes)) min").capMiddle(Faces.sans(.semibold), 12.5)
            ArrowIcon(direction: .down, color: Paper.ink)
        }
    }
}
