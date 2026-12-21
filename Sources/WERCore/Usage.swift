import Foundation

/// The app's usage log (backlog 089, docs/plans/2026-11-20-analytics-proposal.md):
/// which surfaces open and for how long, which controls are used, clicks that land on
/// nothing, shortcuts, the island's questions, settings and problems. One JSON object
/// per line in `usage/YYYY-MM-DD.jsonl` beside the store, read by `wer usage`.
///
/// It never holds text from Tim's work: every event has an allowlist of keys, and every
/// string value must be id-shaped (lower case, digits, `_ . : -`), so a name or a
/// sentence that reached it by mistake is written as `redacted`.
public enum UsageEvent: String, CaseIterable, Sendable {
    case appStarted = "app.started"
    case appStopped = "app.stopped"
    case surfaceShown = "surface.shown"
    case surfaceHidden = "surface.hidden"
    case controlUsed = "control.used"
    case fieldCommitted = "field.committed"
    case clickMissed = "click.missed"
    case shortcutUsed = "shortcut.used"
    case islandHover = "island.hover"
    case askClosed = "ask.closed"
    case settingChanged = "setting.changed"
    case shortcutRefused = "shortcut.refused"
    case appProblem = "app.problem"
    case usagePaused = "usage.paused"

    /// The keys an event may carry besides the common ones.
    public var keys: Set<String> {
        switch self {
        case .appStarted: return ["how", "os", "screens"]
        case .appStopped: return ["how"]
        case .surfaceShown: return ["surface", "via"]
        case .surfaceHidden: return ["surface", "via", "opened", "shown_s", "key_s", "pointer_s"]
        case .controlUsed: return ["surface", "control", "role", "input", "command"]
        case .fieldCommitted: return ["field", "empty", "how", "position"]
        case .clickMissed: return ["surface", "x", "y", "role", "near", "repeats"]
        case .shortcutUsed: return ["shortcut", "did"]
        case .islandHover: return ["unfolded", "stayed_ms"]
        case .askClosed: return ["ask", "how", "answer", "waited_s"]
        case .settingChanged: return ["setting", "value"]
        case .shortcutRefused: return ["shortcut"]
        case .appProblem: return ["code"]
        case .usagePaused: return ["on"]
        }
    }

    /// The fields every line carries.
    public static let commonKeys: Set<String> = ["t", "event", "run", "v", "build", "moment"]
}

/// A value an event may hold: an id, a number, or a switch. Never free text.
public enum UsageValue: Sendable, Equatable {
    case id(String)
    case int(Int)
    case number(Double)
    case bool(Bool)

    /// Lower case, digits and `_ . : -`, 1 to 64 characters: the shape of an id, a
    /// version or a commit, and never the shape of a name or a sentence.
    public static func isIdShaped(_ s: String) -> Bool {
        guard (1...64).contains(s.count), let first = s.unicodeScalars.first,
              CharacterSet.lowercaseLetters.union(.decimalDigits).contains(first) else { return false }
        return s.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || "_.:-".unicodeScalars.contains($0) }
    }

    var json: Any {
        switch self {
        case .id(let s): return Self.isIdShaped(s) ? s : "redacted"
        case .int(let i): return i
        // One decimal, written as such: a Double would print 16.7 as 16.699999999999999.
        case .number(let d): return NSDecimalNumber(string: String(format: "%.1f", d.isFinite ? d : 0))
        case .bool(let b): return b
        }
    }
}

extension UsageValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral,
    ExpressibleByFloatLiteral {
    public init(stringLiteral value: String) { self = .id(value) }
    public init(integerLiteral value: Int) { self = .int(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(floatLiteral value: Double) { self = .number(value) }
}

/// What every line says about the run it came from.
public struct UsageContext: Sendable, Equatable {
    /// New at every launch, never tied to Tim.
    public var run: String
    public var version: String
    public var build: String
    /// The moment of the day (`home`, `running`, `lock`, ...), `waiting` before a Day.
    public var moment: String

    public init(run: String, version: String, build: String, moment: String) {
        self.run = run
        self.version = version
        self.build = build
        self.moment = moment
    }
}

/// Where the lines go. The local file now; a remote sink later sends the same lines.
public protocol UsageSink: AnyObject {
    /// Whether a line of this many bytes still fits the day.
    func room(for bytes: Int, at date: Date) -> Bool
    func write(_ line: Data, at date: Date) throws
}

/// The day files: `YYYY-MM-DD.jsonl` (local date), appended, capped per day.
public final class LocalFileSink: UsageSink {
    public let dir: URL
    public let maxBytes: Int
    private let calendar: Calendar

    public init(dir: URL, maxBytes: Int = 5_000_000, calendar: Calendar = .current) {
        self.dir = dir
        self.maxBytes = maxBytes
        self.calendar = calendar
    }

    public func file(for date: Date) -> URL {
        dir.appendingPathComponent(UsageLog.dayName(date, calendar: calendar) + ".jsonl")
    }

    public func room(for bytes: Int, at date: Date) -> Bool {
        let size = (try? FileManager.default.attributesOfItem(atPath: file(for: date).path)[.size] as? Int) ?? 0
        return size + bytes <= maxBytes
    }

    public func write(_ line: Data, at date: Date) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = file(for: date)
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        let h = try FileHandle(forWritingTo: url)
        defer { try? h.close() }
        try h.seekToEnd()
        try h.write(contentsOf: line)
    }
}

/// Builds the lines and hands them to the sinks.
public final class UsageLog {
    public let sinks: [UsageSink]
    /// Days whose file reached its cap; each records `app.problem log_full` once.
    private var fullDays: Set<String> = []
    private let calendar: Calendar

    public init(sinks: [UsageSink], calendar: Calendar = .current) {
        self.sinks = sinks
        self.calendar = calendar
    }

    /// The JSON object for one event, its props filtered to the event's allowlist.
    public static func record(_ event: UsageEvent, _ props: [String: UsageValue], context: UsageContext,
                              at date: Date) -> [String: Any] {
        var o: [String: Any] = [
            "t": timestamp(date), "event": event.rawValue,
            "run": UsageValue.id(context.run).json, "v": UsageValue.id(context.version).json,
            "build": UsageValue.id(context.build).json, "moment": UsageValue.id(context.moment).json,
        ]
        for (k, v) in props where event.keys.contains(k) { o[k] = v.json }
        return o
    }

    public static func line(_ record: [String: Any]) -> Data {
        ((try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data())
            + Data("\n".utf8)
    }

    /// Writes one event. A sink without room for the day takes one `app.problem log_full`
    /// and nothing more that day.
    @discardableResult
    public func append(_ event: UsageEvent, _ props: [String: UsageValue] = [:], context: UsageContext,
                       at date: Date = Date()) -> Bool {
        let data = Self.line(Self.record(event, props, context: context, at: date))
        var wrote = false
        for sink in sinks {
            if sink.room(for: data.count, at: date) {
                if (try? sink.write(data, at: date)) != nil { wrote = true }
            } else {
                let day = Self.dayName(date, calendar: calendar)
                guard !fullDays.contains(day) else { continue }
                fullDays.insert(day)
                let full = Self.line(Self.record(.appProblem, ["code": "log_full"], context: context, at: date))
                try? sink.write(full, at: date)
            }
        }
        return wrote
    }

    /// Deletes the day files older than `days` days before `now`; other files stay.
    @discardableResult
    public static func prune(_ dir: URL, keepingDays days: Int = 90, now: Date = Date(),
                             calendar: Calendar = .current) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        guard let cutoff = calendar.date(byAdding: .day, value: -days, to: calendar.startOfDay(for: now)) else { return [] }
        let oldest = dayName(cutoff, calendar: calendar)
        var deleted: [String] = []
        for name in names.sorted() where name.hasSuffix(".jsonl") {
            let day = String(name.dropLast(6))
            guard isDayName(day), day < oldest else { continue }
            if (try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))) != nil { deleted.append(name) }
        }
        return deleted
    }

    /// The last event of the newest day file, to tell whether the previous run stopped.
    public static func lastRecord(in dir: URL) -> [String: Any]? {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasSuffix(".jsonl") && isDayName(String($0.dropLast(6))) }.sorted()
        guard let newest = names.last,
              let data = try? Data(contentsOf: dir.appendingPathComponent(newest)) else { return nil }
        let lines = data.split(separator: UInt8(ascii: "\n"))
        guard let last = lines.last else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(last))) as? [String: Any]
    }

    public static func dayName(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func isDayName(_ s: String) -> Bool {
        s.count == 10 && s.enumerated().allSatisfy { i, ch in [4, 7].contains(i) ? ch == "-" : ch.isASCII && ch.isNumber }
    }

    public static func timestamp(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }
}

/// When a click on one of WER's surfaces counts as a missed click.
public enum UsageClickRule {
    /// A click no control answered within this long is missed.
    public static let window: TimeInterval = 0.4
    /// Clicks this close together, in points and seconds, count as repeats of one spot.
    public static let repeatDistance = 10.0
    public static let repeatTime: TimeInterval = 1
    /// How far from a missed click the nearest control is looked for, in points.
    public static let nearDistance = 24.0

    public struct Click: Sendable, Equatable {
        public var surface: String
        /// Where it landed, in tenths of the surface's width (from the left) and height (from the top).
        public var x: Int
        public var y: Int
        /// The accessibility role under the pointer, as an id (`button`, `statictext`).
        public var role: String?
        /// The element is one a click works on (a button, a switch, a field).
        public var actionable: Bool
        /// Its id in the registry, if it has one.
        public var control: String?
        /// A control within `nearDistance` points, for a click on nothing.
        public var near: String?
        public var repeats: Int

        public init(surface: String, x: Int, y: Int, role: String?, actionable: Bool, control: String?,
                    near: String? = nil, repeats: Int = 0) {
            self.surface = surface
            self.x = x
            self.y = y
            self.role = role
            self.actionable = actionable
            self.control = control
            self.near = near
            self.repeats = repeats
        }
    }

    /// The click's event once the window has passed: a control, a command sent, or a
    /// change on the surface answered it; otherwise it landed on nothing.
    public static func resolve(_ c: Click, command: String?, changed: Bool) -> (UsageEvent, [String: UsageValue]) {
        if c.actionable || command != nil || changed {
            var p: [String: UsageValue] = ["surface": .id(c.surface), "control": .id(c.control ?? "unlisted"), "input": "click"]
            if let r = c.role { p["role"] = .id(r) }
            if let command { p["command"] = .id(command) }
            return (.controlUsed, p)
        }
        var p: [String: UsageValue] = ["surface": .id(c.surface), "x": .int(c.x), "y": .int(c.y), "repeats": .int(c.repeats)]
        if let r = c.role { p["role"] = .id(r) }
        if let n = c.near { p["near"] = .id(n) }
        return (.clickMissed, p)
    }

    /// A position along an extent, in tenths 0 to 9.
    public static func tenth(_ v: Double, of extent: Double) -> Int {
        guard extent > 0 else { return 0 }
        return max(0, min(9, Int((v / extent * 10).rounded(.down))))
    }

    /// How many earlier clicks landed on the same spot within `repeatTime`.
    public static func repeats(at point: (x: Double, y: Double), time: TimeInterval,
                               earlier: [(x: Double, y: Double, t: TimeInterval)]) -> Int {
        earlier.filter { time - $0.t <= repeatTime && time >= $0.t
            && hypot($0.x - point.x, $0.y - point.y) <= repeatDistance }.count
    }
}
