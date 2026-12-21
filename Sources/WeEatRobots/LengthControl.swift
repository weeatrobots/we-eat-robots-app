import AppKit
import WERCore
import WERStrip
import SwiftUI

// One way to set a length (backlog 140, docs/plans/2026-11-26-island-design-pass.md): a
// line, a handle, a stop every five minutes, and a number on the stops that carry one.
// Preparation's line, the offer's line and a running interval's line all draw their
// stops with `LengthTicks` and take their stops from `LengthStops`, so a click, a drag
// and the keys land on the same lengths in every place.

/// The stops under a length control's line: a tick at every stop, a taller one where
/// the stop carries its number, and the numbers under the ticks. The picked stop's
/// number is white. Numbers that would touch give way, the picked one last.
struct LengthTicks: View {
    /// The stops, and the ones that carry a number, in the control's own unit.
    let stops: [Double]
    let numbered: [Double]
    let picked: Double?
    let width: CGFloat
    /// Where a stop sits along the width.
    let x: (Double) -> CGFloat
    var size: CGFloat = 10
    /// What a stop's number reads.
    var label: (Double) -> String = { "\(Int($0.rounded()))" }
    /// A label at the row's left that the numbers stay clear of, by its width.
    var clearLeft: CGFloat = 0
    var ink: Color = WER.ink
    var soft: Color = WER.ink3
    var faint: Color = WER.ink4

    static let tick: CGFloat = 6
    static let gap: CGFloat = 4
    static func height(_ size: CGFloat = 10) -> CGFloat { tick + gap + size + 4 }

    var body: some View {
        let mono = Faces.mono()
        let marks = numbered.sorted()
        let isPicked = { (v: Double) in picked.map { abs($0 - v) < 0.01 } ?? false }
        let items = marks.enumerated().map { n, v in
            LabelLayout.Item(x: Double(x(v)), width: Faces.width(label(v), isPicked(v) ? Faces.mono(.semibold) : mono, size),
                             anchor: .center, priority: isPicked(v) ? 0 : 1 + n)
        }
        let lefts = LabelLayout.place(items, width: Double(width), gap: 2)
        ZStack(alignment: .topLeading) {
            ForEach(stops, id: \.self) { v in
                let named = marks.contains { abs($0 - v) < 0.01 }
                Rectangle().fill(isPicked(v) ? ink : named ? soft : faint)
                    .place(x: Double(x(v)) - 0.5, y: 0, width: 1, height: named ? Double(Self.tick) : 3)
            }
            ForEach(marks.indices, id: \.self) { n in
                if let left = lefts[n], left >= Double(clearLeft) {
                    let on = isPicked(marks[n])
                    Text(label(marks[n])).font(WER.figure(size, on ? .semibold : .regular)).foregroundStyle(on ? ink : soft)
                        .lineLimit(1).at(x: left, y: Double(Self.tick + Self.gap))
                }
            }
        }
        .frame(width: width, height: Self.height(size), alignment: .topLeading)
    }
}
