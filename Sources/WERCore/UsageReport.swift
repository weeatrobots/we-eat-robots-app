import Foundation

/// The desk's reading of the usage log: the signals in the proposal's "What the events
/// tell the desk", from the day files alone. `wer usage` prints it as text, JSON
/// (what Claude reads) or an HTML page.
public struct UsageReport: Sendable {
    public struct Surface: Sendable, Codable, Equatable {
        public var id: String
        public var shown = 0
        public var shownS = 0.0
        public var pointerS = 0.0
        public var keyS = 0.0
        /// Opened by hover and closed again within a second.
        public var quickCloses = 0
        public var via: [String: Int] = [:]
    }

    public struct MissedSpot: Sendable, Codable, Equatable {
        public var surface: String
        public var x: Int
        public var y: Int
        public var clicks = 0
        /// The most clicks on the spot within a second: more than one suggests something
        /// broken or slow.
        public var maxRepeats = 0
        public var near: String?
    }

    public struct Ask: Sendable, Codable, Equatable {
        public var ask: String
        public var answered = 0
        public var expired = 0
        public var dismissed = 0
        /// The median wait of the answered ones, in seconds.
        public var medianWaitS: Double?
    }

    public struct Shortcut: Sendable, Codable, Equatable {
        public var shortcut: String
        public var used = 0
        /// Presses that did nothing, by the moment they came in.
        public var nothingByMoment: [String: Int] = [:]
    }

    public var from: String
    public var to: String
    public var days: [String: [String: Int]] = [:]
    public var runs = 0
    public var crashes = 0
    public var surfaces: [Surface] = []
    public var surfacesNeverShown: [String] = []
    public var controls: [String: Int] = [:]
    /// Controls used whose id the registry does not know, by surface.
    public var unlistedBySurface: [String: Int] = [:]
    public var controlsNeverUsed: [String] = []
    public var commands: [String: Int] = [:]
    public var commandsNeverSent: [String] = []
    public var missed: [MissedSpot] = []
    public var shortcuts: [Shortcut] = []
    public var shortcutsRefused: [String: Int] = [:]
    public var asks: [Ask] = []
    public var hoverUnfolded = 0
    public var hoverLeft = 0
    public var fields: [String: Int] = [:]
    public var settings: [String] = []
    public var problems: [String: Int] = [:]
    public var paused: [String] = []

    /// The records of the last `days` day files up to `now`, oldest first.
    public static func load(_ dir: URL, days: Int, now: Date = Date(), calendar: Calendar = .current) -> [[String: Any]] {
        var out: [[String: Any]] = []
        for back in (0..<max(1, days)).reversed() {
            guard let d = calendar.date(byAdding: .day, value: -back, to: now) else { continue }
            let url = dir.appendingPathComponent(UsageLog.dayName(d, calendar: calendar) + ".jsonl")
            guard let data = try? Data(contentsOf: url) else { continue }
            for line in data.split(separator: UInt8(ascii: "\n")) {
                if let o = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any] { out.append(o) }
            }
        }
        return out
    }

    public static func make(_ records: [[String: Any]], from: String, to: String) -> UsageReport {
        var r = UsageReport(from: from, to: to)
        var surfaces: [String: Surface] = [:]
        var missed: [String: MissedSpot] = [:]
        var asks: [String: Ask] = [:]
        var waits: [String: [Double]] = [:]
        var shortcuts: [String: Shortcut] = [:]
        var runs = Set<String>()

        func s(_ o: [String: Any], _ k: String) -> String? { o[k] as? String }
        func n(_ o: [String: Any], _ k: String) -> Double { (o[k] as? Double) ?? Double((o[k] as? Int) ?? 0) }

        for o in records {
            guard let event = s(o, "event") else { continue }
            let day = String((s(o, "t") ?? "").prefix(10))
            r.days[day, default: [:]][event, default: 0] += 1
            if let run = s(o, "run") { runs.insert(run) }
            switch event {
            case UsageEvent.appStarted.rawValue:
                if s(o, "how") == "after_crash" { r.crashes += 1 }
            case UsageEvent.surfaceShown.rawValue:
                guard let id = s(o, "surface") else { continue }
                surfaces[id, default: Surface(id: id)].shown += 1
                surfaces[id]!.via[s(o, "via") ?? "unknown", default: 0] += 1
            case UsageEvent.surfaceHidden.rawValue:
                guard let id = s(o, "surface") else { continue }
                var x = surfaces[id, default: Surface(id: id)]
                x.shownS += n(o, "shown_s")
                x.pointerS += n(o, "pointer_s")
                x.keyS += n(o, "key_s")
                if s(o, "opened") == "hover", n(o, "shown_s") < 1 { x.quickCloses += 1 }
                surfaces[id] = x
            case UsageEvent.controlUsed.rawValue:
                let control = s(o, "control") ?? "unlisted"
                if control == "unlisted" {
                    r.unlistedBySurface[s(o, "surface") ?? "unknown", default: 0] += 1
                } else {
                    r.controls[control, default: 0] += 1
                }
                if let c = s(o, "command") { r.commands[c, default: 0] += 1 }
            case UsageEvent.clickMissed.rawValue:
                let surface = s(o, "surface") ?? "unknown"
                let x = Int(n(o, "x")), y = Int(n(o, "y"))
                let key = "\(surface)|\(x)|\(y)"
                var m = missed[key, default: MissedSpot(surface: surface, x: x, y: y)]
                m.clicks += 1
                m.maxRepeats = max(m.maxRepeats, Int(n(o, "repeats")) + 1)
                if let near = s(o, "near") { m.near = near }
                missed[key] = m
            case UsageEvent.shortcutUsed.rawValue:
                let id = s(o, "shortcut") ?? "unknown"
                var x = shortcuts[id, default: Shortcut(shortcut: id)]
                x.used += 1
                if s(o, "did") == "nothing" { x.nothingByMoment[s(o, "moment") ?? "unknown", default: 0] += 1 }
                shortcuts[id] = x
                if let did = s(o, "did"), UsageRegistry.commands.contains(did) || did == "command.other" {
                    r.commands[did, default: 0] += 1
                }
            case UsageEvent.islandHover.rawValue:
                if (o["unfolded"] as? Bool) == true { r.hoverUnfolded += 1 } else { r.hoverLeft += 1 }
            case UsageEvent.askClosed.rawValue:
                let id = s(o, "ask") ?? "unknown"
                var a = asks[id, default: Ask(ask: id)]
                switch s(o, "how") {
                case "answered":
                    a.answered += 1
                    waits[id, default: []].append(n(o, "waited_s"))
                case "dismissed": a.dismissed += 1
                default: a.expired += 1
                }
                asks[id] = a
            case UsageEvent.fieldCommitted.rawValue:
                r.fields["\(s(o, "field") ?? "field"):\(s(o, "how") ?? "unknown")", default: 0] += 1
            case UsageEvent.settingChanged.rawValue:
                let value = o["value"].map { "\($0)" } ?? "changed"
                r.settings.append("\(s(o, "t") ?? "") \(s(o, "setting") ?? "?") = \(value)")
            case UsageEvent.shortcutRefused.rawValue:
                r.shortcutsRefused[s(o, "shortcut") ?? "unknown", default: 0] += 1
            case UsageEvent.appProblem.rawValue:
                r.problems[s(o, "code") ?? "unknown", default: 0] += 1
            case UsageEvent.usagePaused.rawValue:
                r.paused.append("\(s(o, "t") ?? "") \((o["on"] as? Bool) == true ? "on" : "off")")
            default:
                break
            }
        }
        for (id, w) in waits {
            let sorted = w.sorted()
            asks[id]?.medianWaitS = sorted.isEmpty ? nil : sorted[sorted.count / 2]
        }
        r.runs = runs.count
        r.surfaces = surfaces.values.sorted { $0.shownS > $1.shownS || $0.shownS == $1.shownS && $0.id < $1.id }
        r.surfacesNeverShown = UsageRegistry.surfaces.filter { surfaces[$0]?.shown ?? 0 == 0 }
        r.controlsNeverUsed = UsageRegistry.controls.filter { r.controls[$0] == nil }.sorted()
        r.commandsNeverSent = UsageRegistry.commands.filter { r.commands[$0] == nil }.sorted()
        r.missed = missed.values.sorted { $0.clicks > $1.clicks || $0.clicks == $1.clicks && $0.surface < $1.surface }
        r.shortcuts = shortcuts.values.sorted { $0.shortcut < $1.shortcut }
        r.asks = asks.values.sorted { $0.ask < $1.ask }
        return r
    }

    // MARK: Output

    public func json() -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? e.encode(self)) ?? Data()
    }

    public func text() -> String {
        var out: [String] = []
        let total = days.values.reduce(0) { $0 + $1.values.reduce(0, +) }
        out.append("Usage \(from) to \(to): \(total) events, \(runs) runs\(crashes > 0 ? ", \(crashes) after a crash" : "")")
        if total == 0 {
            out.append("No events in these days.")
            return out.joined(separator: "\n") + "\n"
        }
        out.append("")
        out.append("Surfaces (shown, minutes shown, minutes with the pointer, minutes with the keys):")
        for x in surfaces {
            out.append(String(format: "  %-16@ %4d  %6.1f  %6.1f  %6.1f", x.id as NSString, x.shown, x.shownS / 60,
                              x.pointerS / 60, x.keyS / 60)
                       + (x.quickCloses > 0 ? "  \(x.quickCloses) closed within 1 s of a hover" : ""))
        }
        if !surfacesNeverShown.isEmpty { out.append("  never shown: \(surfacesNeverShown.joined(separator: ", "))") }
        out.append("")
        out.append("Controls used:")
        for (k, v) in controls.sorted(by: { $0.value > $1.value || $0.value == $1.value && $0.key < $1.key }) {
            out.append(String(format: "  %-28@ %d", k as NSString, v))
        }
        if !unlistedBySurface.isEmpty {
            out.append("  unlisted (no id in the registry): "
                       + unlistedBySurface.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
        }
        out.append("  never used: \(controlsNeverUsed.joined(separator: ", "))")
        out.append("")
        out.append("Commands sent:")
        for (k, v) in commands.sorted(by: { $0.value > $1.value || $0.value == $1.value && $0.key < $1.key }) {
            out.append(String(format: "  %-28@ %d", k as NSString, v))
        }
        out.append("  never sent: \(commandsNeverSent.joined(separator: ", "))")
        out.append("")
        out.append("Clicks on nothing (surface, column and row in tenths, clicks, most within 1 s, nearest control):")
        if missed.isEmpty { out.append("  none") }
        for m in missed.prefix(20) {
            out.append("  \(m.surface) \(m.x),\(m.y)  \(m.clicks)  \(m.maxRepeats)  \(m.near ?? "-")")
        }
        out.append("")
        out.append("Shortcuts:")
        if shortcuts.isEmpty { out.append("  none") }
        for x in shortcuts {
            let nothing = x.nothingByMoment.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
            out.append("  \(x.shortcut): \(x.used)" + (nothing.isEmpty ? "" : ", did nothing: \(nothing)"))
        }
        if !shortcutsRefused.isEmpty {
            out.append("  refused by the system: " + shortcutsRefused.map { "\($0.key) \($0.value)" }.sorted().joined(separator: ", "))
        }
        out.append("")
        out.append("Questions (answered, dismissed, expired, median wait):")
        if asks.isEmpty { out.append("  none") }
        for a in asks {
            out.append("  \(a.ask): \(a.answered), \(a.dismissed), \(a.expired), "
                       + (a.medianWaitS.map { String(format: "%.0f s", $0) } ?? "-"))
        }
        out.append("")
        out.append("Island hover: \(hoverUnfolded) unfolded, \(hoverLeft) left before it unfolded")
        if !fields.isEmpty {
            out.append("Fields: " + fields.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
        }
        if !settings.isEmpty {
            out.append("")
            out.append("Settings changed:")
            settings.forEach { out.append("  \($0)") }
        }
        if !problems.isEmpty {
            out.append("")
            out.append("Problems: " + problems.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
        }
        if !paused.isEmpty { out.append("Log turned: " + paused.joined(separator: "; ")) }
        out.append("")
        out.append("Events per day:")
        for (day, counts) in days.sorted(by: { $0.key < $1.key }) {
            out.append("  \(day): " + counts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
        }
        return out.joined(separator: "\n") + "\n"
    }

    public func html() -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
        func table(_ head: [String], _ rows: [[String]]) -> String {
            guard !rows.isEmpty else { return "<p class=\"none\">None.</p>" }
            return "<table><thead><tr>" + head.map { "<th>\(esc($0))</th>" }.joined() + "</tr></thead><tbody>"
                + rows.map { "<tr>" + $0.map { "<td>\(esc($0))</td>" }.joined() + "</tr>" }.joined() + "</tbody></table>"
        }
        func m(_ s: Double) -> String { String(format: "%.1f", s / 60) }
        let total = days.values.reduce(0) { $0 + $1.values.reduce(0, +) }
        var body = "<h1>Usage Report</h1><p class=\"sub\">\(esc(from)) to \(esc(to)): \(total) events, \(runs) runs"
            + (crashes > 0 ? ", \(crashes) after a crash" : "") + "</p>"
        body += "<h2>Surfaces</h2>" + table(["Surface", "Shown", "Minutes shown", "With the pointer", "With the keys",
                                               "Closed within 1 s of a hover"],
                                              surfaces.map { [$0.id, "\($0.shown)", m($0.shownS), m($0.pointerS), m($0.keyS),
                                                              "\($0.quickCloses)"] })
        body += "<p><b>Never shown:</b> \(esc(surfacesNeverShown.joined(separator: ", ")))</p>"
        body += "<h2>Controls used</h2>" + table(["Control", "Uses"], controls.sorted { $0.value > $1.value }.map { [$0.key, "\($0.value)"] })
        if !unlistedBySurface.isEmpty {
            body += "<p><b>Unlisted, by surface:</b> "
                + esc(unlistedBySurface.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")) + "</p>"
        }
        body += "<p><b>Never used:</b> \(esc(controlsNeverUsed.joined(separator: ", ")))</p>"
        body += "<h2>Commands sent</h2>" + table(["Command", "Times"], commands.sorted { $0.value > $1.value }.map { [$0.key, "\($0.value)"] })
        body += "<p><b>Never sent:</b> \(esc(commandsNeverSent.joined(separator: ", ")))</p>"
        body += "<h2>Clicks on nothing</h2>" + table(["Surface", "Column", "Row", "Clicks", "Most within 1 s", "Nearest control"],
                                                      missed.map { [$0.surface, "\($0.x)", "\($0.y)", "\($0.clicks)", "\($0.maxRepeats)", $0.near ?? ""] })
        body += "<h2>Shortcuts</h2>" + table(["Shortcut", "Used", "Did nothing"], shortcuts.map {
            [$0.shortcut, "\($0.used)", $0.nothingByMoment.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")]
        })
        body += "<h2>Questions</h2>" + table(["Question", "Answered", "Dismissed", "Expired", "Median wait (s)"], asks.map {
            [$0.ask, "\($0.answered)", "\($0.dismissed)", "\($0.expired)", $0.medianWaitS.map { String(format: "%.0f", $0) } ?? ""]
        })
        body += "<h2>Island hover</h2><p>\(hoverUnfolded) unfolded, \(hoverLeft) left before it unfolded.</p>"
        body += "<h2>Settings changed</h2>" + table(["Change"], settings.map { [$0] })
        body += "<h2>Problems</h2>" + table(["Code", "Times"], problems.sorted { $0.key < $1.key }.map { [$0.key, "\($0.value)"] })
        body += "<h2>Events per day</h2>" + table(["Day", "Events"], days.sorted { $0.key < $1.key }.map {
            [$0.key, $0.value.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")]
        })
        return """
            <!doctype html><html lang="en"><head><meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1"><title>WER Usage</title>
            <style>
            :root { --ink: #1d1d1f; --ink2: #6e6e73; --line: #e5e5ea; --bg: #ffffff; --head: #f5f5f7; }
            @media (prefers-color-scheme: dark) { :root { --ink: #f5f5f7; --ink2: #a1a1a6; --line: #38383a; --bg: #1c1c1e; --head: #2c2c2e; } }
            body { font: 14px/1.45 -apple-system, BlinkMacSystemFont, sans-serif; color: var(--ink); background: var(--bg);
                   margin: 0 auto; padding: 24px 16px 48px; max-width: 960px; }
            h1 { font-size: 24px; margin: 0 0 4px; } h2 { font-size: 17px; margin: 28px 0 8px; }
            .sub, .none { color: var(--ink2); }
            table { border-collapse: collapse; width: 100%; display: block; overflow-x: auto; }
            th, td { text-align: left; padding: 6px 10px; border-bottom: 1px solid var(--line); white-space: nowrap; }
            th { background: var(--head); font-weight: 600; }
            </style></head><body>\(body)</body></html>
            """
    }
}

extension UsageReport: Codable {}
