import AppKit
import WERStrip
import SwiftUI

/// Diagonal hatch (the away and remote fills), drawn at 135 degrees.
struct Hatch: View {
    let color: Color
    var line: CGFloat = 2
    var period: CGFloat = 5

    var body: some View {
        Canvas { ctx, size in
            var path = Path()
            var x = -size.height
            while x < size.width + size.height {
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x + size.height, y: size.height))
                x += period * 1.414
            }
            ctx.stroke(path, with: .color(color), lineWidth: line)
        }
        .clipped()
    }
}

/// Horizontal dashes: the stale lane's open bar and the overrun hatch.
struct Dashes: View {
    let color: Color
    let on: CGFloat
    let off: CGFloat

    var body: some View {
        Canvas { ctx, size in
            var x: CGFloat = 0
            while x < size.width {
                ctx.fill(Path(CGRect(x: x, y: 0, width: min(on, size.width - x), height: size.height)),
                         with: .color(color))
                x += on + off
            }
        }
    }
}

struct NowLine: View {
    let color: Color
    @Environment(\.renderMode) private var mode

    var body: some View {
        switch mode {
        case .live: PulseLayer(color: color).allowsHitTesting(false)
        case .still: Rectangle().fill(color).opacity(0.85)
        }
    }
}

private struct ShimmerLayer: NSViewRepresentable {
    func makeNSView(context: Context) -> ShimmerView { ShimmerView() }
    func updateNSView(_ view: ShimmerView, context: Context) {}
}

/// The segment grows every second, so the sweep is re-laid out on each
/// resize with the same begin time: it keeps its phase instead of restarting.
final class ShimmerView: NSView {
    private let gradient = CAGradientLayer()
    private let epoch = CACurrentMediaTime()
    private var laidOutWidth: CGFloat = -1

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        gradient.colors = [NSColor.white.withAlphaComponent(0).cgColor,
                           NSColor.white.withAlphaComponent(0.6).cgColor,
                           NSColor.white.withAlphaComponent(0).cgColor]
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        layer?.addSublayer(gradient)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        let w = bounds.width
        guard w != laidOutWidth, let host = layer else { return }
        laidOutWidth = w
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        CATransaction.commit()
        let sweep = CAKeyframeAnimation(keyPath: "position.x")
        sweep.values = [-w / 2, w * 1.5, w * 1.5]
        sweep.keyTimes = [0, 0.55, 1]
        sweep.timingFunctions = [CAMediaTimingFunction(name: .easeInEaseOut), CAMediaTimingFunction(name: .linear)]
        sweep.duration = 2.6
        sweep.repeatCount = .infinity
        sweep.beginTime = host.convertTime(epoch, from: nil)
        gradient.add(sweep, forKey: "sweep")
    }
}

private struct PulseLayer: NSViewRepresentable {
    let color: Color

    func makeNSView(context: Context) -> PulseView { PulseView() }

    func updateNSView(_ view: PulseView, context: Context) {
        view.layer?.backgroundColor = NSColor(color).cgColor
    }
}

final class PulseView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 0.55
        pulse.toValue = 1
        pulse.duration = 1.5
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer?.add(pulse, forKey: "pulse")
    }

    required init?(coder: NSCoder) { fatalError("not used") }
}

// MARK: The island's own icons

/// A task: a square with soft corners turned 45 degrees, 7.6 pt in a 12 pt box.
struct TaskIcon: View {
    var color: Color = WER.ink2
    var size: CGFloat = 12

    var body: some View {
        Canvas { ctx, sz in
            let s = sz.width / 12
            let square = Path(roundedRect: CGRect(x: 2.2 * s, y: 2.2 * s, width: 7.6 * s, height: 7.6 * s), cornerRadius: 1.6 * s)
            let turn = CGAffineTransform(translationX: 6 * s, y: 6 * s).rotated(by: .pi / 4).translatedBy(x: -6 * s, y: -6 * s)
            ctx.fill(square.applying(turn), with: .color(color))
        }
        .frame(width: size, height: size)
        .accessibilityLabel("Task")
    }
}

/// A session: a prompt mark, a right chevron and an underscore, in a 14 by 12 pt box.
struct SessionIcon: View {
    var color: Color = WER.ink2

    var body: some View {
        Canvas { ctx, _ in
            var chevron = Path()
            chevron.move(to: CGPoint(x: 1.5, y: 2.5)); chevron.addLine(to: CGPoint(x: 5.5, y: 6)); chevron.addLine(to: CGPoint(x: 1.5, y: 9.5))
            var bar = Path()
            bar.move(to: CGPoint(x: 7.5, y: 10)); bar.addLine(to: CGPoint(x: 12.5, y: 10))
            let style = StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round)
            ctx.stroke(chevron, with: .color(color), style: style)
            ctx.stroke(bar, with: .color(color), style: style)
        }
        .frame(width: 14, height: 12)
        .accessibilityLabel("Session")
    }
}

/// A chat's mark: its app's own icon when the app is known and installed, else the
/// prompt mark. The icon keeps the prompt mark's 14 by 12 pt box, so it centers where
/// the mark did: drawn 14 pt square (a macOS icon's artwork fills about four fifths of
/// its square, the mark's height) and spilling a point of the icon's clear margin
/// above and below. The app icons are drawn as macOS gives them, the one exception to
/// the brand's palette.
struct ChatIcon: View {
    let app: String?
    var color: Color = WER.ink2

    var body: some View {
        if let image = app.flatMap(AppIcons.icon) {
            Image(nsImage: image).resizable().interpolation(.high).frame(width: 14, height: 14)
                .frame(width: 14, height: 12)
                .accessibilityLabel(AppIcons.name(app) ?? "Session")
        } else {
            SessionIcon(color: color)
        }
    }
}

/// The icons macOS gives the apps a chat runs in, found by bundle ID and kept per
/// bundle ID for the app's life; an app not installed is remembered as missing.
@MainActor
enum AppIcons {
    private static var icons: [String: NSImage?] = [:]

    static func icon(_ bundleId: String) -> NSImage? {
        if let hit = icons[bundleId] { return hit }
        let image = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId)
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
        icons[bundleId] = image
        return image
    }

    /// The app's name for the accessibility label.
    static func name(_ bundleId: String?) -> String? {
        bundleId.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            .map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") }
    }
}

/// The small arrows of the island: right (closed, or onward) and down (open).
struct ArrowIcon: View {
    enum Direction { case right, down }
    let direction: Direction
    var color: Color = WER.ink3

    var body: some View {
        Canvas { ctx, _ in
            var p = Path()
            switch direction {
            case .right: p.move(to: CGPoint(x: 1, y: 1)); p.addLine(to: CGPoint(x: 5, y: 5)); p.addLine(to: CGPoint(x: 1, y: 9))
            case .down: p.move(to: CGPoint(x: 1, y: 1)); p.addLine(to: CGPoint(x: 5, y: 5)); p.addLine(to: CGPoint(x: 9, y: 1))
            }
            ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
        }
        .frame(width: direction == .right ? 6 : 10, height: direction == .right ? 10 : 6)
    }
}

struct CheckIcon: View {
    var color: Color = WER.ink

    var body: some View {
        Canvas { ctx, _ in
            var p = Path()
            p.move(to: CGPoint(x: 1, y: 4.2)); p.addLine(to: CGPoint(x: 3.6, y: 6.8)); p.addLine(to: CGPoint(x: 9, y: 1.2))
            ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 10, height: 8)
    }
}

/// The finish's flag, by its kind (backlog 139): a soft stop's checkered flag, which
/// also stands for a finish not set yet, or a hard stop's solid one.
struct StopIcon: View {
    var mode: String?
    var color: Color = WER.ink3

    var body: some View {
        if mode == "hard" { HardStopIcon(color: color) } else { FlagIcon(color: color) }
    }
}

/// A hard stop's flag: the same pole with the cloth filled solid, where the screens lock.
struct HardStopIcon: View {
    var color: Color = WER.ink3

    var body: some View {
        Canvas { ctx, _ in
            var pole = Path(); pole.move(to: CGPoint(x: 2, y: 1)); pole.addLine(to: CGPoint(x: 2, y: 12))
            ctx.stroke(pole, with: .color(color), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            ctx.fill(Path(CGRect(x: 2.4, y: 1.2, width: 9.2, height: 6.4)), with: .color(color))
        }
        .frame(width: 13, height: 13)
    }
}

/// A soft stop's flag, checkered: the finish line.
struct FlagIcon: View {
    var color: Color = WER.ink3

    var body: some View {
        Canvas { ctx, _ in
            var pole = Path(); pole.move(to: CGPoint(x: 2, y: 1)); pole.addLine(to: CGPoint(x: 2, y: 12))
            ctx.stroke(pole, with: .color(color), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
            ctx.stroke(Path(CGRect(x: 2.7, y: 1.6, width: 8.3, height: 5.6)), with: .color(color), lineWidth: 1.2)
            for r in [CGRect(x: 2.7, y: 1.6, width: 2.8, height: 2.8), CGRect(x: 8.2, y: 1.6, width: 2.8, height: 2.8),
                      CGRect(x: 5.5, y: 4.4, width: 2.7, height: 2.8)] {
                ctx.fill(Path(r), with: .color(color))
            }
        }
        .frame(width: 13, height: 13)
    }
}
