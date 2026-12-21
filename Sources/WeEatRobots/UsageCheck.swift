import AppKit
import WERCore
import SwiftUI

/// `WeEatRobots --usage-check`: the usage log's click path in the app itself. A small
/// island panel with one button takes clicks through its own event path, as the app's
/// click monitor passes them on, and the check reads the lines written to a throwaway
/// home: a click on the button is a use with its id and its command, a click beside it
/// is a missed click that names it as nearest, a click far from it is a missed click
/// with no neighbor, and nothing written holds the button's text or the row's name.
@MainActor
enum UsageCheck {
    static func run() -> Bool {
        var ok = true
        func check(_ name: String, _ pass: Bool, _ detail: String = "") {
            print("\(pass ? "ok  " : "FAIL") \(name)\(detail.isEmpty ? "" : " (\(detail))")")
            if !pass { ok = false }
        }
        func spin(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

        let home = FileManager.default.temporaryDirectory.appendingPathComponent("wer-usage-check-\(UUID().uuidString)")
        let model = StripModel(socketPath: "/nonexistent/wer-usage-check.sock")
        let usage = UsageTracker.shared
        usage.start(paths: Paths(base: home), model: model, launchedAtLogin: false)
        check("the log is on", usage.isOn)

        let panel = StripPanel()
        panel.ignoresMouseEvents = false
        panel.setFrame(NSRect(x: 120, y: 160, width: 320, height: 240), display: false)
        panel.contentView = NSHostingView(rootView: VStack(spacing: 0) {
            Button("Take a break") { usage.command(["cmd": "rest", "action": "take"]) }
                .padding(.top, 30)
            Text("Write the launch post").padding(.top, 40)
            Spacer()
        }.frame(width: 320, height: 240))
        panel.orderFrontRegardless()
        spin(0.4)

        guard let button = findButton(in: panel) else {
            check("the button is found by accessibility", false)
            panel.orderOut(nil)
            return false
        }
        let b = button.accessibilityFrame()

        func click(at screen: NSPoint) {
            let p = panel.convertPoint(fromScreen: screen)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                                                 context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
                else { continue }
                if type == .leftMouseDown { usage.click(e) }
                panel.sendEvent(e)
            }
            spin(UsageClickRule.window + 0.2)
        }

        click(at: NSPoint(x: b.midX, y: b.midY))
        click(at: NSPoint(x: b.midX, y: b.minY - 10))
        click(at: NSPoint(x: panel.frame.maxX - 20, y: panel.frame.minY + 20))
        panel.orderOut(nil)
        usage.stopped(signal: false)

        let file = home.appendingPathComponent("usage").appendingPathComponent(UsageLog.dayName(Date()) + ".jsonl")
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        let lines = text.split(separator: "\n").compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
        }
        let events = lines.compactMap { $0["event"] as? String }
        check("a start and a stop", events.first == "app.started" && events.last == "app.stopped", events.joined(separator: " "))
        let used = lines.filter { $0["event"] as? String == "control.used" }
        check("the button's click is a use with its id and command", used.count == 1
              && used.first?["control"] as? String == "break.take" && used.first?["command"] as? String == "rest.take"
              && used.first?["role"] as? String == "button" && used.first?["surface"] as? String == "island.waiting",
              "\(used)")
        let missed = lines.filter { $0["event"] as? String == "click.missed" }
        check("two clicks on nothing", missed.count == 2, "\(missed.count)")
        check("beside the button, the button is nearest", missed.first?["near"] as? String == "break.take", "\(missed.first ?? [:])")
        check("far from it, no neighbor, a position in tenths", missed.count == 2 && missed[1]["near"] == nil
              && missed[1]["x"] as? Int == 9 && missed[1]["y"] as? Int == 9, "\(missed.last ?? [:])")
        check("no text from the panel is written", !text.contains("Take a break") && !text.contains("launch post"))
        try? FileManager.default.removeItem(at: home)
        return ok
    }

    /// The panel's button, found the way the tracker finds controls: by hit-testing.
    private static func findButton(in panel: NSWindow) -> NSAccessibilityElementProtocol? {
        let f = panel.frame
        for y in stride(from: f.maxY - 2, to: f.minY, by: -4) {
            for x in stride(from: f.minX + 2, to: f.maxX, by: 8) {
                let o = panel.accessibilityHitTest(NSPoint(x: x, y: y)) as AnyObject?
                if let o, (o.accessibilityRole?() ?? nil) == .button, let e = o as? NSAccessibilityElementProtocol { return e }
            }
        }
        return nil
    }
}
