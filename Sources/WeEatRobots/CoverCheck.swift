import AppKit
import WERCore
import WERStrip
import SwiftUI

/// `WeEatRobots --cover-check`: puts the recovery break's cover up as the app does,
/// with a collector that cannot be reached, and sends it keys and clicks through the
/// windows' own event path. Each line is one thing the cover must do by itself: take
/// the keys, ask on a key or a click, continue, end, and lift at the planned end.
@MainActor
enum CoverCheck {
    static func run() -> Bool {
        var ok = true
        func check(_ name: String, _ pass: Bool, _ detail: String = "") {
            print("\(pass ? "ok  " : "FAIL") \(name)\(detail.isEmpty ? "" : " (\(detail))")")
            if !pass { ok = false }
        }
        func spin(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

        // No collector: nothing listens on this socket, and nothing is polled.
        let model = StripModel(socketPath: "/nonexistent/wer-cover-check.sock")
        var sent: [String] = []
        var covers: CoverController?
        var actions = StripActions.none
        actions.send = { sent.append("\($0["cmd"] ?? "") \($0["action"] ?? "")") }
        actions.endBreak = { covers?.endBreak($0) }
        actions.continueBreak = { covers?.continueBreak($0) }
        let c = CoverController(model: model, actions: actions)
        covers = c

        guard let sample = FlowSamples.sample("recovery")?.payload else { print("FAIL no recovery sample"); return false }
        /// A recovery break that began `ago` seconds back and ends `left` seconds from now.
        func show(id: Int, ago: Double, left: Double) {
            let now = Date().timeIntervalSince1970
            var p = sample
            p.now = now
            p.flow?.breakNow = .init(id: id, kind: .recovery, start: now - ago, plannedEnd: now + left, wayOut: false,
                                     endAsk: false, dueAtStartS: ago + left)
            model.show(p)
            c.refresh()
        }
        func asking() -> Bool {
            guard let b = model.payload?.flow?.breakNow else { return false }
            return CoverPlan.recoveryAsks(collectorAsks: b.endAsk, breakId: b.id, start: b.start, seen: model.recoverySeen)
        }
        func key(_ code: UInt16, _ chars: String) {
            guard let w = c.surfaces.first(where: { $0.isKeyWindow }) ?? c.surfaces.first,
                  let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                           context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false,
                                           keyCode: code) else { return }
            w.sendEvent(e)
            spin(0.15)
        }
        /// A move of the pointer to a point of a cover, through the window.
        func move(_ w: NSWindow, to point: NSPoint) {
            guard let e = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { return }
            w.sendEvent(e)
            spin(0.2)
        }
        /// A press and release of the pointer's button at a point of a cover, through the window.
        func click(_ w: NSWindow, at point: NSPoint) {
            func event(_ type: NSEvent.EventType) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            }
            guard let down = event(.leftMouseDown), let up = event(.leftMouseUp) else { return }
            w.sendEvent(down)
            spin(0.05)
            w.sendEvent(up)
            spin(0.2)
        }
        /// Continue break as the cover draws it: the one yellow shape on the black cover,
        /// in the window's coordinates. Nil while the question is not drawn.
        func continueButton(_ w: NSWindow) -> NSRect? {
            guard let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return nil }
            v.cacheDisplay(in: v.bounds, to: rep)
            guard let data = rep.bitmapData, rep.samplesPerPixel >= 3 else { return nil }
            let wide = rep.pixelsWide, high = rep.pixelsHigh, step = rep.samplesPerPixel, row = rep.bytesPerRow
            var x0 = Int.max, x1 = -1, y0 = Int.max, y1 = -1
            // The words and the buttons are on the right half; every second pixel is enough to find a button.
            for y in stride(from: 0, to: high, by: 2) {
                for x in stride(from: wide / 2, to: wide, by: 2) {
                    let px = data + y * row + x * step
                    if px[0] > 200 && px[1] > 200 && px[2] < 110 { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) }
                }
            }
            guard x1 > x0, y1 > y0 else { return nil }
            let sx = v.bounds.width / CGFloat(wide), sy = v.bounds.height / CGFloat(high)
            // The bitmap's rows run from the top; the window's coordinates from the bottom.
            let top = v.isFlipped ? CGFloat(y0) * sy : v.bounds.height - CGFloat(y1 + 1) * sy
            let rect = NSRect(x: CGFloat(x0) * sx, y: top, width: CGFloat(x1 - x0 + 1) * sx, height: CGFloat(y1 - y0 + 1) * sy)
            return v.convert(rect, to: nil)
        }
        func questionDrawn() -> Bool { c.surfaces.first.flatMap(continueButton) != nil }
        /// A click on one of the question's buttons. End break lies ten points left of Continue break.
        func press(endBreak: Bool) -> String {
            guard let w = c.surfaces.first, let r = continueButton(w) else { return "no button drawn" }
            click(w, at: NSPoint(x: endBreak ? r.minX - 10 - 22 : r.midX, y: r.midY))
            return "a click at its place, \(Int(r.width)) by \(Int(r.height)) pt"
        }

        // 1. The cover goes up and takes the keys with another app in front.
        show(id: 901, ago: 20, left: 300)
        spin(0.4)
        check("the cover is up on every screen", c.isCovering && c.surfaces.count == NSScreen.screens.count,
              "\(c.surfaces.count) of \(NSScreen.screens.count)")
        check("the cover has the keys", c.hasKeys,
              "in front: \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "nothing"), this app active: \(NSApp.isActive)")
        check("no question before any input", !asking() && !questionDrawn())

        // 2. A key asks, with no collector.
        key(0, "a")
        check("a key asks, and the question is drawn", asking() && questionDrawn())

        // 3. Return continues: the question goes and the collector is told.
        key(36, "\r")
        check("Return continues the break", !asking() && !questionDrawn() && sent.last == "rest continue" && c.isCovering,
              sent.last ?? "nothing sent")
        key(0, "a")
        check("a key within three seconds of Continue does not ask again", !asking())
        spin(Rhythm.quietAfterContinueS + 0.2)
        if let w = c.surfaces.first { move(w, to: NSPoint(x: w.frame.width * 0.5, y: w.frame.height * 0.5)) }
        check("a move of the pointer after the quiet asks again", asking() && questionDrawn())
        key(36, "\r")

        // 4. A click asks, and End break under the pointer lifts the cover.
        model.recoverySeen = nil
        if let w = c.surfaces.first { click(w, at: NSPoint(x: w.frame.width * 0.2, y: w.frame.height * 0.2)) }
        check("a click asks", asking())
        spin(0.2)
        let how = press(endBreak: true)
        spin(0.3)
        check("End break lifts the cover", !c.isCovering && sent.last == "rest end", "\(how); sent \(sent.last ?? "nothing")")

        // 5. Escape on the question ends the break; before the question it only asks.
        show(id: 902, ago: 20, left: 300)
        spin(0.3)
        key(53, "\u{1b}")
        check("Escape first asks", asking() && c.isCovering)
        let before = sent.count
        key(53, "\u{1b}")
        spin(0.3)
        check("Escape on the question lifts the cover", !c.isCovering && sent.count == before + 1 && sent.last == "rest end")

        // 6. Continue break under the pointer.
        show(id: 903, ago: 20, left: 300)
        spin(0.3)
        key(0, "a")
        spin(0.2)
        let how2 = press(endBreak: false)
        check("Continue break keeps the cover and clears the question", c.isCovering && !asking() && sent.last == "rest continue",
              how2)

        // 7. The first five seconds of a break take no question.
        show(id: 904, ago: 1, left: 300)
        spin(0.3)
        key(0, "a")
        check("a key in the first five seconds does not ask", !asking() && c.isCovering)

        // 8. The planned end lifts the cover with no input and no collector.
        let sentBefore = sent.count
        show(id: 905, ago: 300, left: 0.5)
        check("the cover is up before the planned end", c.isCovering)
        var lifted = false
        for _ in 0..<8 where !lifted {
            spin(0.5)
            c.refresh()
            lifted = !c.isCovering
        }
        check("the planned end lifts the cover", lifted && sent.count == sentBefore)

        c.tearDown()
        print(ok ? "cover check passed" : "cover check FAILED")
        return ok
    }
}
