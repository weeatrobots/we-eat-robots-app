import AppKit
import WERCore
import WERStrip
import SwiftUI

/// `WeEatRobots --island-check`: the island's windows where a still cannot show them
/// (backlogs 137, 143, and 111). One screen's island is built on samples moved to the
/// present, with no collector, and the check reads its windows: the open island's frame
/// with a notice's panel out, the tail's window and what it draws, the pull-back zone,
/// and the target's row taking clicks. A sample island shows on the main screen for
/// about five seconds; nothing is sent anywhere.
@MainActor
enum IslandCheck {
    static func run() -> Bool {
        var ok = true
        func check(_ name: String, _ pass: Bool, _ detail: String = "") {
            print("\(pass ? "ok  " : "FAIL") \(name)\(detail.isEmpty ? "" : " (\(detail))")")
            if !pass { ok = false }
        }
        func spin(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        func sample(_ name: String) -> StripPayload? {
            guard let s = FlowSamples.sample(name) else { return nil }
            return SamplePlayer.moved(s.payload, by: Date().timeIntervalSince1970 - s.payload.now)
        }
        func near(_ a: Double, _ b: Double, _ by: Double = 1) -> Bool { abs(a - b) <= by }

        guard let screen = NSScreen.main else {
            check("a screen to draw on", false)
            return false
        }
        let model = StripModel(socketPath: "/nonexistent/wer-island-check.sock")
        model.ui.collapsedFace = .ring
        let strip = ScreenStrip(screen: screen, model: model, actions: .none) { _ in }
        defer { strip.close() }
        let info = strip.info
        let cx = IslandLayout.centerX(info), top = IslandLayout.top(info)
        let ear = IslandLayout.ear, focused = Double(WER.focused), panelW = NoticePlan.panelWidth

        // 1. A notice's panel: the open island grows to the right only, and so does its window.
        guard let rest = sample("notice-rest") else { check("the samples are there", false); return false }
        model.show(rest)
        spin(0.3)
        model.expandedScreen = strip.id
        strip.expand()
        spin(0.9)
        if NoticePlan.fits(info, focused: focused) {
            let f = strip.panel.frame
            check("with the panel out, the window's left edge is the running view's", near(f.minX, cx - focused / 2 - ear),
                  "\(f.minX) against \(cx - focused / 2 - ear)")
            check("the window is the running view and the panel wide", near(f.width, focused + panelW + 2 * ear), "\(f.width)")
            check("the pointer in the panel keeps the island open", strip.keepsExpanded(at: CGPoint(x: cx + focused / 2 + panelW / 2, y: top - 60)))
            check("the pointer left of the running view does not", !strip.keepsExpanded(at: CGPoint(x: cx - focused / 2 - 60, y: top - 60)))
            dump(strip.panel, "notice-panel")
            // The sheet's paper, #EDE7D8, at both ends, clear of words and buttons.
            for (side, x) in [("left", ear + 6), ("right", f.width - ear - 10)] {
                if let c = color(in: strip.panel, x: x, fromTop: 100) {
                    check("the paper is drawn at the window's \(side)", near(c.r, 0xED / 255.0, 0.03) && near(c.g, 0xE7 / 255.0, 0.03)
                          && near(c.b, 0xD8 / 255.0, 0.03) && c.a > 0.9, String(format: "%.2f %.2f %.2f", c.r, c.g, c.b))
                } else { check("the open island's window can be read", false) }
            }
        } else {
            check("this screen has no room for the panel: the notice takes the island", near(strip.panel.frame.width, focused + 2 * ear))
        }
        strip.collapse()
        model.expandedScreen = nil
        spin(0.4)

        // 2. Past its target, the line runs on in the tail's window, right of the island.
        guard let over = sample("over-8") else { check("the samples are there", false); return false }
        model.show(over)
        strip.refresh()
        spin(0.6)
        let tail = strip.tail.frame
        check("the tail's window lets every click through", strip.tail.ignoresMouseEvents)
        check("it runs from the notch's right edge to the screen's", near(tail.minX, OverTailRoot.left(info)) && near(tail.maxX, info.frame.maxX),
              "\(tail.minX) to \(tail.maxX)")
        check("it hangs under the menu bar", near(tail.maxY, top - Island2Layout.headroom(info)), "\(tail.maxY)")
        // The app's windows, front to back.
        let order = NSWindow.windowNumbers(options: []) ?? []
        let tailAt = order.firstIndex(of: NSNumber(value: strip.tail.windowNumber))
        let panelAt = order.firstIndex(of: NSNumber(value: strip.panel.windowNumber))
        check("it lies above the island's window", tailAt != nil && panelAt != nil && tailAt! < panelAt!,
              "\(tailAt.map(String.init) ?? "none") and \(panelAt.map(String.init) ?? "none")")
        let island = strip.compactIsland
        if let r = strip.overRect(now: Date().timeIntervalSince1970) {
            let want = 8.0 / 25 * island.width + OverTail.lead
            check("eight minutes over a 25-minute plan is 8/25 of the island long", near(r.width, want, 2), "\(r.width) against \(want)")
            check("the line starts at the island's right edge, on its bottom edge", near(r.minX, island.maxX) && near(r.minY, island.minY))
            check("the pointer under the line pulls it back", strip.inOverZone(CGPoint(x: r.midX, y: r.minY - 20)))
            check("the pointer past its end by the margin pulls it back", strip.inOverZone(CGPoint(x: r.maxX + 20, y: r.minY + 2)))
            check("the pointer far below does not", !strip.inOverZone(CGPoint(x: r.midX, y: r.minY - 200)))
            check("the pointer in the menu bar above does not", !strip.inOverZone(CGPoint(x: r.midX, y: top - 5)))
            dump(strip.tail, "line-past-target")
            // The closed island's own window at the same moment; the tail's window lies over its right part.
            dump(strip.panel, "island-past-target")
            // The line itself, a few points right of the island's edge, on the sleeve's bottom: the kit's yellow, #E8F21F.
            if let c = color(in: strip.tail, x: r.minX - tail.minX + 20, fromTop: island.height - Island2Layout.headroom(info) - 2.5) {
                check("the line is drawn yellow in the tail's window", near(c.r, 0xE8 / 255.0, 0.04) && near(c.g, 0xF2 / 255.0, 0.04)
                      && near(c.b, 0x1F / 255.0, 0.06), String(format: "%.2f %.2f %.2f", c.r, c.g, c.b))
            } else { check("the tail's window can be read", false) }
            // The sleeve over the line is the island's black.
            if let c = color(in: strip.tail, x: r.minX - tail.minX + 20, fromTop: island.height - Island2Layout.headroom(info) - 8) {
                check("the sleeve over the line is black", c.r < 0.03 && c.g < 0.03 && c.b < 0.03 && c.a > 0.9,
                      String(format: "%.2f %.2f %.2f a %.2f", c.r, c.g, c.b, c.a))
            }
            if let c = color(in: strip.tail, x: r.maxX - tail.minX + 40, fromTop: island.height - Island2Layout.headroom(info) - 2.5) {
                check("past the line the tail's window is clear", c.a < 0.05, String(format: "a %.2f", c.a))
            }
            model.overFoldedScreens = [strip.id]
            spin(0.6)
            if let c = color(in: strip.tail, x: r.minX - tail.minX + 20, fromTop: island.height - Island2Layout.headroom(info) - 2.5) {
                check("pulled back, the line is gone from there", c.a < 0.05, String(format: "a %.2f", c.a))
            }
            model.overFoldedScreens = []
        } else {
            check("the line past its target has a place on screen", false)
        }

        // 3. The target's row: the closed island is a row that takes clicks, as the offer does.
        guard let row = sample("target-row") else { check("the samples are there", false); return false }
        model.show(row)
        model.ui.targetMoment = TargetMoment(interval: row.flow?.interval?.id ?? 0, plannedS: row.flow?.interval?.plannedS ?? 0)
        strip.refresh()
        spin(0.4)
        let rowRect = strip.compactIsland
        check("the closed island is the target's row", strip.showsTarget && near(rowRect.width, CompactIsland.targetWidth))
        check("no line outside while the row shows", strip.overRect(now: Date().timeIntervalSince1970) == nil)
        strip.pointerMoved(CGPoint(x: rowRect.midX, y: rowRect.minY + 12))
        check("the pointer on the row: the island takes clicks", !strip.panel.ignoresMouseEvents)
        strip.pointerMoved(CGPoint(x: rowRect.midX, y: rowRect.minY - 120))
        check("the pointer off the row: clicks pass through", strip.panel.ignoresMouseEvents)
        check("resting on the row does not open the island", near(strip.hotZone.height, Island2Layout.headroom(info)))
        model.ui.targetMoment = nil
        spin(0.2)
        check("the row gone, the island is the notch's again", !strip.showsTarget && strip.compactIsland.width < CompactIsland.closeWidth)

        // 4. Rest's mark widens the space right of the notch while rest due is strong.
        if let plain = sample("over-before"), let strong = sample("closed-strong") {
            model.show(plain)
            let a = strip.compactIsland
            model.show(strong)
            let b = strip.compactIsland
            check("rest's cup makes the island wider on the right only", near(b.width - a.width, CompactIsland.restWing) && near(a.minX, b.minX),
                  "\(a.width) to \(b.width)")
        }
        return ok
    }

    /// A window's content as it is drawn for its screen, in sRGB. The bitmap comes in
    /// the display's own color space (Display P3 on the built-in screen), where the
    /// kit's yellow has other numbers than its sRGB ones, so it is converted before it
    /// is read: the check then reads the same values on every screen.
    private static func bitmap(of window: NSWindow) -> (rep: NSBitmapImageRep, scale: Double)? {
        guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        let srgb = rep.converting(to: .sRGB, renderingIntent: .default) ?? rep
        return (srgb, Double(srgb.pixelsWide) / max(1, view.bounds.width))
    }

    /// The color a window's content draws at a point, x from its left and y from its top.
    private static func color(in window: NSWindow, x: Double, fromTop: Double) -> (r: Double, g: Double, b: Double, a: Double)? {
        guard let (rep, scale) = bitmap(of: window), let c = rep.colorAt(x: Int(x * scale), y: Int(fromTop * scale)) else { return nil }
        return (c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent)
    }

    /// `WER_ISLAND_DUMP=<folder>` writes each window's content there as a PNG in sRGB, as
    /// it is drawn for this screen: a picture to look at beside the check's lines.
    private static func dump(_ window: NSWindow, _ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["WER_ISLAND_DUMP"], let (rep, _) = bitmap(of: window),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        let f = window.frame
        print("      wrote \(name).png (\(rep.pixelsWide) x \(rep.pixelsHigh) px; window at x \(Int(f.minX)), top \(Int(f.maxY)), on \(window.screen?.localizedName ?? "no screen"))")
    }
}
