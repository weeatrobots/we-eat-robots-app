import AppKit
import SwiftUI

extension View {
    /// A rect at (x, y) with a size, inside a top-leading ZStack.
    func place(x: Double, y: Double, width: Double, height: Double) -> some View {
        frame(width: max(0, width), height: max(0, height)).offset(x: x, y: y)
    }

    /// Pins the view's top edge at y and its anchor (center or leading) at x,
    /// inside a top-leading ZStack, without taking part in layout.
    func pin(x: Double, y: Double, anchor: HorizontalAlignment = .center) -> some View {
        fixedSize()
            .frame(width: 0, height: 0, alignment: Alignment(horizontal: anchor, vertical: .top))
            .offset(x: x, y: y)
    }
}
