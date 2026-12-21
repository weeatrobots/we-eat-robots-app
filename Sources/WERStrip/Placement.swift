import CoreGraphics
import Foundation

/// What the window layer knows about one screen, in AppKit global
/// coordinates (origin bottom-left of the primary screen, y up).
public struct ScreenInfo: Sendable, Equatable {
    public var frame: CGRect
    public var visibleFrame: CGRect
    /// `safeAreaInsets.top`: above zero on a notched display.
    public var safeTop: Double
    public var auxiliaryTopLeft: CGRect?
    public var auxiliaryTopRight: CGRect?
    /// Distance from the screen's top edge to the bottom of the menu bar's
    /// text, descenders included; nil when unknown.
    public var menuTextBottom: Double?

    public init(frame: CGRect, visibleFrame: CGRect, safeTop: Double,
                auxiliaryTopLeft: CGRect?, auxiliaryTopRight: CGRect?,
                menuTextBottom: Double? = nil) {
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.safeTop = safeTop
        self.auxiliaryTopLeft = auxiliaryTopLeft
        self.auxiliaryTopRight = auxiliaryTopRight
        self.menuTextBottom = menuTextBottom
    }

    /// Menu titles and status items are centered in the menu bar, so their
    /// text ends half a line below the bar's middle. On the 33-point bar of
    /// a 14-inch MacBook Pro with the 13-point menu font that is 24.2 points
    /// from the top; a status item's title measured 8.0 to 24.0.
    public static func menuTextBottom(menuBarInset: Double, fontLineHeight: Double) -> Double {
        menuBarInset / 2 + fontLineHeight / 2
    }

    /// The text-free strip at the bottom of the menu bar, below the menu
    /// text, rounded down to whole pixels.
    public func menuBarRoom(pixel: Double) -> Double {
        guard let text = menuTextBottom else { return 0 }
        return max(0, ((menuBarInset - text) / pixel).rounded(.down) * pixel)
    }

    public var hasNotch: Bool { safeTop > 0 }

    /// Height of the menu bar. On a notched display the menu bar can be a
    /// point taller than the notch band (33 against 32 on a 14-inch MacBook
    /// Pro on macOS 27), so the larger of the two.
    public var menuBarInset: Double {
        max(safeTop, frame.maxY - visibleFrame.maxY)
    }

    /// A display without a notch given one drawn in the menu bar: a notch
    /// of `width` at the top centre, as tall as the menu bar, so the island
    /// sits inside the menu bar as it does beside a real notch. A notched
    /// display is returned unchanged.
    /// `center` draws the notch there instead, in the same coordinates as the frame.
    public func withVirtualNotch(width: Double, center: Double? = nil) -> ScreenInfo {
        guard !hasNotch else { return self }
        var s = self
        let h = frame.maxY - visibleFrame.maxY
        let mid = center ?? frame.midX
        let lo = mid - width / 2, hi = mid + width / 2
        s.safeTop = h
        s.auxiliaryTopLeft = CGRect(x: frame.minX, y: frame.maxY - h, width: lo - frame.minX, height: h)
        s.auxiliaryTopRight = CGRect(x: hi, y: frame.maxY - h, width: frame.maxX - hi, height: h)
        return s
    }

    /// The notch in screen-local x, between the two usable flanks.
    public var notchGap: ClosedRange<Double>? {
        guard let left = auxiliaryTopLeft, let right = auxiliaryTopRight else { return nil }
        let lo = left.maxX - frame.minX, hi = right.minX - frame.minX
        return hi > lo ? lo...hi : nil
    }
}

/// The island's bar: 2 points for one open line plus a point per extra line, up to `max`.
public func barcodeThickness(openLines n: Int, max: Double) -> Double {
    Swift.min(max, Double(1 + Swift.max(1, n)))
}

/// The island's shared geometry: where it meets the notch, its corners and
/// ears, and the grown island's size.
public enum IslandLayout {
    /// About 1.6 times the 185-point notch of a 14-inch MacBook Pro: wings
    /// of 57.5 points into the menu bar's usually empty centre, and a
    /// 276-point progress bar.
    public static let compactWidth: Double = 300
    /// 76 percent of the screen: the app name at the left and the clock at
    /// the right stay visible while it is open.
    public static let expandedWidthFraction: Double = 0.76
    /// The notch's bottom corners, and the grown island's (about Control
    /// Center's panel on macOS 26).
    public static let compactRadius: Double = 10
    public static let expandedRadius: Double = 20
    /// The small outward fillets where the island meets the screen's top
    /// edge, as the notch has; the island's panel is this much wider on each side.
    public static let ear: Double = 6

    /// Where the island's top edge sits (AppKit y): the screen's top on a
    /// notched display, so it continues the notch; the menu bar's bottom
    /// elsewhere.
    public static func top(_ s: ScreenInfo) -> Double {
        s.hasNotch ? s.frame.maxY : s.frame.maxY - s.menuBarInset
    }

    /// The part of the island behind the menu bar, above its content.
    public static func headroom(_ s: ScreenInfo) -> Double { s.hasNotch ? s.menuBarInset : 0 }

    public static func centerX(_ s: ScreenInfo) -> Double {
        if let gap = s.notchGap { return s.frame.minX + (gap.lowerBound + gap.upperBound) / 2 }
        return s.frame.midX
    }

    public static func expandedWidth(_ s: ScreenInfo) -> Double {
        (s.frame.width * expandedWidthFraction).rounded()
    }

    /// The grown island: the expanded width, and the hover content under the headroom.
    public static func expandedRect(_ s: ScreenInfo, contentHeight: Double) -> CGRect {
        let w = expandedWidth(s), h = headroom(s) + contentHeight
        return CGRect(x: centerX(s) - w / 2, y: top(s) - h, width: w, height: h)
    }
}

/// The compact island as wings beside the notch, inside
/// the menu bar's height, with a barcode under the notch from two open lines.
public enum Island2Layout {
    /// The left wing, by eye: the emoji and "26:14" at the menu bar's 13
    /// points with padding, on the side where menus end well short of the notch.
    public static let leftWing: Double = 84
    /// The right wing holds only the countdown ("14:46" is 36.2 points).
    /// With the 6-point ear it reaches 54 points past the notch, to x 902.5
    /// on a 14-inch MacBook Pro: 0.5 points short of the first status item
    /// on Tim's Mac, which a probe status item put at x 903.
    public static let rightWing: Double = 48
    public static let rightPad: Double = 7
    /// Without a notch the wings sit either side of a short gap, under the menu bar.
    public static let gapWithoutNotch: Double = 24
    /// The wings' text row on a screen without a notch.
    public static let rowWithoutNotch: Double = 22
    public static let barGap: Double = 1
    public static let barBottom: Double = 3
    public static let barMax: Double = 6
    public static let sidePad: Double = 12

    public static func headroom(_ s: ScreenInfo) -> Double {
        s.hasNotch ? s.menuBarInset : rowWithoutNotch
    }

    public static func notchWidth(_ s: ScreenInfo) -> Double {
        s.notchGap.map { $0.upperBound - $0.lowerBound } ?? gapWithoutNotch
    }

    public static func width(_ s: ScreenInfo) -> Double { notchWidth(s) + leftWing + rightWing }

    /// The bar's thickness, or nil with one open line (no height under the menu bar).
    public static func bar(openLines n: Int) -> Double? {
        n >= 2 ? barcodeThickness(openLines: n, max: barMax) : nil
    }

    public static func height(_ s: ScreenInfo, openLines n: Int) -> Double {
        headroom(s) + (bar(openLines: n).map { barGap + $0 + barBottom } ?? 0)
    }

    /// The wings sit either side of the notch, so the capsule is off-centre
    /// by half the difference between them.
    public static func rect(_ s: ScreenInfo, openLines n: Int) -> CGRect {
        let w = width(s), h = height(s, openLines: n)
        let left = s.notchGap.map { s.frame.minX + $0.lowerBound - leftWing } ?? IslandLayout.centerX(s) - w / 2
        return CGRect(x: left, y: IslandLayout.top(s) - h, width: w, height: h)
    }
}
