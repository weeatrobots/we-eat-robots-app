import AppKit
import WERCore
import WERStrip
import SwiftUI

/// `WeEatRobots --align-check`: measures where each pill's and button's label sits
/// against its shape, in a bitmap at eight pixels a point. A label of capitals fills
/// its capital height exactly, so the middle of its ink is the middle of the capitals;
/// the rule is that it lies within half a point of the middle of the shape. A marker
/// beside text is measured the same way, against the capitals of the text.
@MainActor
enum AlignCheck {
    static let scale: CGFloat = 8
    static let limit = 0.5

    struct Probe {
        var name: String
        var view: AnyView
        /// A row of a marker and a text to compare with each other, by their place among
        /// the row's parts from the left; nil measures a label against its shape.
        var parts: (marker: Int, text: Int)? = nil
        /// The row lies inside a filled shape (a chip): its parts are read against the
        /// shape's fill, not the ground.
        var inShape = false
        var pair: Bool { parts != nil }
    }

    static func probes() -> [Probe] {
        let label = "HEN"
        func pill<V: View>(_ name: String, _ v: V) -> Probe { Probe(name: name, view: AnyView(v)) }
        // A row is measured inside a frame, which the measure's margin leaves out.
        func framed<V: View>(_ v: V) -> AnyView { AnyView(v.padding(6).overlay(Rectangle().strokeBorder(Color.white, lineWidth: 1))) }
        let now = FlowSamples.v(13, 58)
        return [
            pill("Button, primary", Button(label) {}.buttonStyle(.paper(.primary))),
            pill("Button, rest", Button(label) {}.buttonStyle(.paper(.rest))),
            pill("Button, outline", Button(label) {}.buttonStyle(.paper())),
            pill("Button, small", Button(label) {}.buttonStyle(.paper(small: true))),
            pill("A choice, picked", PaperChoice(items: [(0, label)], picked: 0, id: "x") { _ in }),
            pill("Cover button, outline on black", Button(label) {}.buttonStyle(CoverButtonStyle())),
            pill("Cover button, filled on black", Button(label) {}.buttonStyle(CoverButtonStyle(fill: true))),
            pill("Cover button, outline on yellow", Button(label) {}.buttonStyle(CoverButtonStyle(onYellow: true))),
            pill("Cover button, filled on yellow", Button(label) {}.buttonStyle(CoverButtonStyle(fill: true, onYellow: true))),
            pill("The first run's button on yellow", Button(label) {}.buttonStyle(CoverPageButtonStyle())),
            pill("Unlock on the lock", UnlockPill(label: label, width: 112, done: 0)),
            Probe(name: "Break: the cup beside the word", view: AnyView(Button {} label: { Marked(text: label) { RestMark(size: 15, color: Paper.ink) } }
                .buttonStyle(.paper(.rest))), parts: (0, 1), inShape: true),
            Probe(name: "Rest due: the cup beside the minutes",
                  view: framed(RestFigureSmall(rest: FlowSamples.rest(1200, now: now))), parts: (0, 1)),
            Probe(name: "A slip's row: the check beside the name",
                  view: framed(HStack(spacing: 10) {
                      CheckIcon(color: WER.ink)
                      Text(label).font(WER.words(13, .semibold)).foregroundStyle(WER.ink).capMiddle(Faces.sans(.semibold), 13)
                  }), parts: (0, 1)),
            Probe(name: "Offer: the mode beside the length", view: AnyView(Button {} label: { OfferChip(mode: .timebox, minutes: 25) }
                .buttonStyle(.paper(.rest, small: true))), parts: (0, 1), inShape: true),
            // The home screen of backlog 182.
            pill("Next, the field's tab", Text(label).font(WER.words(12.5, .semibold)).foregroundStyle(Paper.ground)
                .capMiddle(Faces.sans(.semibold), 12.5).padding(.horizontal, 11).frame(height: 34).background(Paper.ink)),
            Probe(name: "A bar's key: the color beside the name",
                  view: framed(HStack(spacing: 8) {
                      Rectangle().fill(Paper.ink).frame(width: 12, height: 12)
                      Text(label).font(WER.words(12.5, .medium)).foregroundStyle(Paper.ink).capMiddle(Faces.sans(.medium), 12.5)
                  }.frame(height: BlockKey.rowH)), parts: (0, 1)),
            Probe(name: "An open block: the arrow beside its length",
                  view: framed(HStack(spacing: 10) {
                      Text(label).font(WER.figure(14, .semibold)).foregroundStyle(Paper.ink).capMiddle(Faces.mono(.semibold), 14)
                      Chevron(up: true).frame(width: 26, height: 26)
                  }.frame(height: 26)), parts: (1, 0)),
            Probe(name: "An open block: its name beside its length",
                  view: framed(HStack(spacing: 10) {
                      Text(label).font(WER.words(17, .bold)).foregroundStyle(Paper.ink).capMiddle(Faces.sans(.bold), 17)
                      Text(label).font(WER.figure(14, .semibold)).foregroundStyle(Paper.ink).capMiddle(Faces.mono(.semibold), 14)
                  }.frame(height: 26)), parts: (1, 0)),
            Probe(name: "Done?: the check beside the name",
                  view: framed(HStack(spacing: 10) {
                      CheckIcon(color: Paper.ink).frame(width: 16)
                      Text(label).font(WER.words(14, .semibold)).foregroundStyle(Paper.ink).capMiddle(Faces.sans(.semibold), 14)
                  }.frame(height: 44)), parts: (0, 1)),
            Probe(name: "Done?: the box beside Don't ask again",
                  view: framed(HStack(spacing: 8) {
                      Rectangle().fill(Paper.ink).frame(width: 14, height: 14)
                      Text(label).font(WER.words(12.5, .medium)).foregroundStyle(Paper.ink2).capMiddle(Faces.sans(.medium), 12.5)
                  }.frame(height: 28)), parts: (0, 1)),
            // The first run's pages.
            Probe(name: "First run: a term's mark beside the term",
                  view: framed(HStack(alignment: .firstTextBaseline, spacing: 14) {
                      Rectangle().fill(Paper.ink).frame(width: 18, height: 12).onCaps(Faces.sans(.bold), 15)
                      Text(label).font(WER.words(15, .bold)).foregroundStyle(Paper.ink)
                  }), parts: (0, 1)),
            Probe(name: "First run: a check beside its name",
                  view: framed(HStack(spacing: 14) {
                      Rectangle().fill(Paper.ink).frame(width: 18, height: 18)
                      Text(label).font(WER.words(15, .semibold)).foregroundStyle(Paper.ink).capMiddle(Faces.sans(.semibold), 15)
                  }.frame(height: 44)), parts: (0, 1)),
            Probe(name: "First run: a folder's box beside its path",
                  view: framed(HStack(spacing: 10) {
                      Rectangle().fill(Paper.ink).frame(width: 14, height: 14)
                      Text(label).font(WER.figure(13, .medium)).foregroundStyle(Paper.ink).capMiddle(Faces.mono(.medium), 13)
                  }), parts: (0, 1)),
            Probe(name: "First run: the page marks beside the headline",
                  view: framed(HStack(alignment: .firstTextBaseline, spacing: 12) {
                      Text(label).font(WER.headline).foregroundStyle(Paper.ink)
                      Rectangle().fill(Paper.ink).frame(width: 9, height: 9).onCaps(Faces.sans(.bold), 28)
                  }), parts: (2, 0)),
            Probe(name: "First run: the finish's step beside its time",
                  view: framed(HStack(spacing: 18) {
                      Rectangle().fill(Paper.ink).frame(width: 36, height: 36)
                      Text(label).font(WER.figure(44, .semibold)).foregroundStyle(Paper.ink).capMiddle(Faces.mono(.semibold), 44)
                  }), parts: (0, 1)),
            Probe(name: "Break: its minutes beside the word",
                  view: framed(HStack(spacing: 8) {
                      Text(label).font(WER.words(14, .semibold)).foregroundStyle(Paper.ink).capMiddle(Faces.sans(.semibold), 14)
                      Text(label).font(WER.figure(12, .semibold)).foregroundStyle(Paper.ink).capMiddle(Faces.mono(.semibold), 12)
                  }.frame(height: 36)), parts: (1, 0)),
        ]
    }

    /// Runs every probe and prints one line each; returns false when a label lies outside the rule.
    static func run() -> Bool {
        Fonts.register()
        var ok = true
        for p in probes() {
            guard let m = measure(p) else {
                print("?     \(p.name): could not be measured")
                ok = false
                continue
            }
            let pass = abs(m.offset) <= limit
            ok = ok && pass
            print(String(format: "%@ %+.2f pt  %@ (%@)", pass ? "ok  " : "FAIL", m.offset, p.name, m.note))
        }
        return ok
    }

    struct Measure {
        /// The label's (or the marker's) middle less the reference's middle, in points; positive is low.
        var offset: Double
        var note: String
    }

    /// The view on a flat blue ground, read back as pixels.
    static func measure(_ p: Probe) -> Measure? {
        let ground = Color(red: 0, green: 0, blue: 1)
        let renderer = ImageRenderer(content: p.view.padding(12).background(ground).environment(\.colorScheme, .dark)
            .environment(\.renderMode, .still))
        renderer.scale = scale
        guard let image = renderer.cgImage, let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return nil }
        // `WER_ALIGN_DUMP=<folder>` writes each probe's bitmap there, to look at one that will not measure.
        if let dir = ProcessInfo.processInfo.environment["WER_ALIGN_DUMP"],
           let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
            let name = p.name.replacingOccurrences(of: "[^A-Za-z0-9]+", with: "-", options: .regularExpression)
            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
        let w = image.width, h = image.height, bpr = image.bytesPerRow, bpp = image.bitsPerPixel / 8
        func px(_ x: Int, _ y: Int) -> (Double, Double, Double) {
            let o = y * bpr + x * bpp
            // The renderer's bitmap is BGRA or RGBA; the blue ground tells which.
            return (Double(bytes[o]) / 255, Double(bytes[o + 1]) / 255, Double(bytes[o + 2]) / 255)
        }
        let bg = px(1, 1)
        func differs(_ a: (Double, Double, Double), _ b: (Double, Double, Double), _ by: Double = 0.2) -> Bool {
            abs(a.0 - b.0) + abs(a.1 - b.1) + abs(a.2 - b.2) > by
        }
        // The shape: everything that is not the ground.
        var top = h, bottom = -1, left = w, right = -1
        for y in 0..<h { for x in 0..<w where differs(px(x, y), bg) {
            top = min(top, y); bottom = max(bottom, y); left = min(left, x); right = max(right, x)
        } }
        guard bottom > top, right > left else { return nil }
        let s = Double(scale)
        let margin = Int(3 * s)
        let inTop = top + margin, inBottom = bottom - margin, inLeft = left + margin, inRight = right - margin
        guard inBottom > inTop, inRight > inLeft else { return nil }
        // The shape's own fill, read just under its top edge, away from the label; a row
        // of a marker and a text has none, and the ground shows through.
        let fill = p.pair && !p.inShape ? bg : px((left + right) / 2, top + Int(2 * s))
        // Columns that hold ink (label or marker), grouped where a gap of four points or more parts them.
        var groups: [(x0: Int, x1: Int)] = []
        var gap = Int.max / 2
        for x in inLeft...inRight {
            let ink = (inTop...inBottom).contains { differs(px(x, $0), fill, 0.35) }
            if ink {
                if gap >= Int(4 * s) { groups.append((x, x)) } else { groups[groups.count - 1].x1 = x }
                gap = 0
            } else {
                gap += 1
            }
        }
        func middle(_ g: (x0: Int, x1: Int)) -> Double? {
            var t = Int.max, b = -1
            for y in inTop...inBottom where (g.x0...g.x1).contains(where: { differs(px($0, y), fill, 0.35) }) {
                t = min(t, y); b = max(b, y)
            }
            return b >= t ? Double(t + b + 1) / 2 : nil
        }
        if let parts = p.parts {
            guard groups.indices.contains(parts.marker), groups.indices.contains(parts.text),
                  let a = middle(groups[parts.marker]), let b = middle(groups[parts.text]) else {
                FileHandle.standardError.write(Data("align-check: \(p.name): \(groups.count) parts found, \(groups.map { String(format: "%.0f", Double($0.x1 - $0.x0 + 1) / s) }.joined(separator: ", ")) pt wide\n".utf8))
                return nil
            }
            let widths = groups.prefix(5).map { String(format: "%.0f", Double($0.x1 - $0.x0 + 1) / s) }.joined(separator: ", ")
            return Measure(offset: (a - b) / s, note: "the mark's middle against the capitals' middle; parts \(widths) pt wide")
        }
        guard let widest = groups.max(by: { $0.x1 - $0.x0 < $1.x1 - $1.x0 }), let mid = middle(widest) else { return nil }
        let shape = Double(top + bottom + 1) / 2
        return Measure(offset: (mid - shape) / s, note: String(format: "shape %.1f pt tall", Double(bottom - top + 1) / s))
    }
}
