import WERStrip
import SwiftUI

/// The focus ring: full at 100% on the session, emptying clockwise from the top as
/// time goes elsewhere, and fading from yellow to grey, which it reaches at half. On
/// paper it is one ink.
struct FocusRingView: View {
    let share: Double
    var size: CGFloat = 14
    var line: CGFloat = 2.6
    var track: Color = Color.white.opacity(0.16)
    /// One color in place of the fade.
    var fill: Color? = nil

    var body: some View {
        let s = min(1, max(0, share))
        // A share under 100% never reads 100 (backlog 117).
        let percent = IntervalFigures.percent(s)
        ZStack {
            Circle().strokeBorder(track, lineWidth: line)
            Circle().inset(by: line / 2).trim(from: 0, to: s)
                .stroke(fill ?? Color(hex: FocusRing.color(s)), style: StrokeStyle(lineWidth: line, lineCap: .butt))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
        .accessibilityLabel("\(percent) percent on the session")
    }
}
