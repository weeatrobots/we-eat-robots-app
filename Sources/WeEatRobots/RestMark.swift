import AppKit
import WERCore
import WERStrip
import SwiftUI

/// Rest's mark, a cup (backlog 104; the ring is the sign of focus): it stands for rest
/// due beside the notch, beside the minutes due, and on the Break button. It fills
/// from the bottom as rest comes due and is full at the strong threshold; past that,
/// steam rises from it, one wisp and then two (`RestMarkPlan`). The cup's body is
/// centered in its frame, so a row centers it as it centers a dot; the steam stands
/// above the frame.
struct RestMark: View {
    var size: CGFloat = 14
    /// The rest due over the strong threshold: 1 is full.
    var level: Double = 1
    /// The cup itself, in its ground's ink, and what is in it.
    var color: Color = WER.ink
    var fill: Color = WER.rest

    init(size: CGFloat = 14, level: Double = 1, color: Color = WER.ink, fill: Color = WER.rest) {
        self.size = size
        self.level = level
        self.color = color
        self.fill = fill
    }

    /// The cup at the level of the rest due.
    init(rest: Flow.Rest, size: CGFloat = 14, color: Color = WER.ink, fill: Color = WER.rest) {
        self.init(size: size, level: RestMarkPlan.level(rest), color: color, fill: fill)
    }

    var body: some View {
        let wisps = RestMarkPlan.wisps(level)
        Canvas { ctx, sz in
            let s = sz.width, lw = max(1.2, s / 9)
            let share = min(1, max(0, level))
            let body = CGRect(x: s * 0.04, y: s * 0.12, width: s * 0.66, height: s * 0.76)
            let radii = RectangleCornerRadii(topLeading: s * 0.04, bottomLeading: s * 0.2, bottomTrailing: s * 0.2, topTrailing: s * 0.04)
            let cup = Path(roundedRect: body, cornerRadii: radii)
            var handle = Path()
            handle.addArc(center: CGPoint(x: body.maxX, y: body.midY - s * 0.03), radius: s * 0.2, startAngle: .degrees(-78),
                          endAngle: .degrees(78), clockwise: false)
            ctx.stroke(handle, with: .color(color), lineWidth: lw)
            var inner = ctx
            inner.clip(to: cup)
            inner.fill(Path(CGRect(x: body.minX, y: body.maxY - body.height * share, width: body.width, height: body.height * share)),
                       with: .color(fill))
            inner.stroke(cup, with: .color(color), lineWidth: 2 * lw)
        }
        .frame(width: size, height: size)
        .overlay(alignment: .top) {
            if wisps > 0 {
                Canvas { ctx, sz in
                    let s = size, lw = max(1, s / 11)
                    for n in 0..<wisps {
                        let x = s * 0.04 + s * 0.66 * (wisps == 1 ? 0.5 : (n == 0 ? 0.3 : 0.7))
                        var w = Path()
                        w.move(to: CGPoint(x: x, y: sz.height))
                        w.addQuadCurve(to: CGPoint(x: x, y: 0.5), control: CGPoint(x: x + s * 0.13, y: sz.height / 2))
                        ctx.stroke(w, with: .color(color), style: StrokeStyle(lineWidth: lw, lineCap: .round))
                    }
                }
                .frame(width: size, height: size * 0.24)
                .offset(y: -size * 0.16)
            }
        }
        .accessibilityLabel("Rest due")
    }
}
