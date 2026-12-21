import AppKit
import WERCore
import WERStrip
import SwiftUI

// Glances (backlog 117, docs/plans/2026-11-23-glance-blips.md): a look at another
// session shorter than a switch. The collapsed island keeps its line whole and sets a
// dot over the moment.

// MARK: The collapsed island

/// A glance on the collapsed island: a dot over its moment on the line.
struct GlanceDot: View {
    let piece: EdgeAxis.Piece
    let bottom: Double
    let thickness: Double
    let rises: [Double]
    let width: Double

    static let size: Double = 3

    var body: some View {
        let top = bottom - thickness - EdgeLine.rise(piece.storey, of: rises)
        // Closer over the raised part of a Sprint past its target, to stay clear of the lanes.
        let gap = piece.storey == 0 ? 1.5 : 0.5
        let x = min(max(0, piece.x + piece.width / 2 - Self.size / 2), width - Self.size)
        Circle().fill(WER.ink).place(x: x, y: top - gap - Self.size, width: Self.size, height: Self.size)
    }
}

