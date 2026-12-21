import AppKit
import CoreGraphics
import WERCore

/// Skydive's bar, read from the window list: frames only, which needs no permission.
enum AgentBar {
    /// The frames of Skydive's shallow windows on screen, in AppKit coordinates.
    static func frames() -> [CGRect] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let top = NSScreen.screens.first?.frame.maxY else { return [] }
        return list.compactMap { w in
            guard w[kCGWindowOwnerName as String] as? String == Agent.name, let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: b), r.height <= 260, r.width <= 900 else { return nil }
            return CGRect(x: r.minX, y: top - r.maxY, width: r.width, height: r.height)
        }
    }

    /// Where the island's notch is centered so the island (`island` wide) ends left of the
    /// bar; nil where no bar stands in its place.
    static func aside(bars: [CGRect], screen: CGRect, island: CGFloat) -> Double? {
        let place = CGRect(x: screen.midX - island / 2, y: screen.maxY - 48, width: island, height: 48)
        let hit = bars.filter { screen.intersects($0) && $0.intersects(place) }
        guard let left = hit.map(\.minX).min() else { return nil }
        // The wing beside the notch is wider on the right, where the timer stands.
        let x = left - island / 2 - 24
        return x - island / 2 < screen.minX + 8 ? nil : x
    }
}
