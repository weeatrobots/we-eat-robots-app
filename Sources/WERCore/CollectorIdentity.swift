import CryptoKit
import Foundation

/// Who a running collector is, as `{"cmd": "version"}` reports it: the protocol it
/// speaks, its build (the SHA-256 of its own executable), the executable's path, its
/// pid, when it started, and the home it serves. The app compares the build with the
/// collector it carries to decide whether to reuse a running one.
public struct CollectorVersion: Sendable, Equatable, Codable {
    /// 2: the strip, breaks, the stop, goals, meetings and the Force Quit question.
    public static let currentProtocol = 2

    public var `protocol`: Int
    public var build: String
    public var exe: String
    public var pid: Int
    public var startedAt: String
    public var home: String

    enum CodingKeys: String, CodingKey {
        case `protocol`, build, exe, pid, home
        case startedAt = "started_at"
    }

    public init(protocol p: Int, build: String, exe: String, pid: Int, startedAt: String, home: String) {
        self.protocol = p; self.build = build; self.exe = exe; self.pid = pid; self.startedAt = startedAt; self.home = home
    }

    /// Why this collector is not the one `expected` names, or nil when it is. A shutdown
    /// carries the identity its sender saw, so a collector that replaced that one refuses
    /// instead of stopping. All four fields are required and compared: `build`,
    /// `started_at` and `home` as non-empty strings, `pid` as a positive whole number (a
    /// boolean, a fraction, a string or null is refused). A malformed request stops nothing.
    public func mismatch(_ expected: [String: Any]) -> String? {
        func text(_ k: String) -> String? { (expected[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        var problems: [String] = []
        let b = text("build"), s = text("started_at"), h = text("home"), p = Self.wholePid(expected["pid"])
        if b == nil { problems.append("build must be a non-empty string") }
        if s == nil { problems.append("started_at must be a non-empty string") }
        if h == nil { problems.append("home must be a non-empty string") }
        if p == nil { problems.append("pid must be a positive whole number") }
        if !problems.isEmpty { return "a shutdown must name the collector it means: " + problems.joined(separator: "; ") }
        var diffs: [String] = []
        if b != build { diffs.append("build \(build.prefix(12)), not \(b!.prefix(12))") }
        if p != pid { diffs.append("pid \(pid), not \(p!)") }
        if s != startedAt { diffs.append("started \(startedAt), not \(s!)") }
        if h != home { diffs.append("home \(home), not \(h!)") }
        return diffs.isEmpty ? nil : "this collector is not the one expected: " + diffs.joined(separator: "; ")
    }

    /// A pid as a request sends it: a number, not a boolean, finite, whole and positive.
    static func wholePid(_ v: Any?) -> Int? {
        guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        let d = n.doubleValue
        guard d.isFinite, d == d.rounded(), d >= 1, d <= Double(Int32.max) else { return nil }
        return Int(d)
    }

    /// The identity a shutdown names, as sent.
    public var expectation: [String: Any] { ["build": build, "pid": pid, "started_at": startedAt, "home": home] }

    /// The SHA-256 of a file, hex; the build id of an executable.
    public static func build(of path: String) throws -> String {
        let data = try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// What the app does on launch, decided apart from processes and sockets so each case
/// is tested: reuse a collector of the same build, offer to replace one of another
/// build, refuse one that predates the version command, or start the one it carries.
public enum LaunchPlan {
    /// What answered on the home's socket.
    public enum Answer: Sendable, Equatable {
        /// Nothing listens.
        case none
        /// A collector answers ping but not `version`: it predates this app.
        case older
        case running(CollectorVersion)
    }

    public enum Step: Sendable, Equatable {
        case reuse(CollectorVersion)
        case offerReplace(CollectorVersion)
        case start
        case error(String)
    }

    /// After the app started its collector: only a collector of the app's build and
    /// protocol is taken as the one it started; anything else that answers (another
    /// build that won the start) is offered for replacement, never reported as started.
    public static func afterSpawn(_ answer: Answer, bundledBuild: String, socket: String) -> Step? {
        switch answer {
        case .none: return nil
        case .running(let v) where v.build == bundledBuild && v.protocol == CollectorVersion.currentProtocol: return .reuse(v)
        case .running(let v): return .offerReplace(v)
        case .older: return .error("A collector from before this app answers on \(socket) instead of the one started.")
        }
    }

    /// What a later check of the socket means for capture the app showed running.
    public enum Health: Sendable, Equatable {
        /// The same collector (pid and start) still answers.
        case same
        /// Another collector of the app's build answers now: shown with its own identity.
        case restarted(CollectorVersion)
        /// A collector of another build or protocol answers now.
        case otherBuild(CollectorVersion)
        case older
        /// Nothing answers: capture has stopped. The app says so and restarts nothing.
        case gone
    }

    public static func health(was: CollectorVersion, now: Answer, bundledBuild: String) -> Health {
        switch now {
        case .none: return .gone
        case .older: return .older
        case .running(let v) where v.pid == was.pid && v.startedAt == was.startedAt && v.build == was.build: return .same
        case .running(let v) where v.build == bundledBuild && v.protocol == CollectorVersion.currentProtocol: return .restarted(v)
        case .running(let v): return .otherBuild(v)
        }
    }

    public static func decide(_ answer: Answer, bundledBuild: String, socket: String, scopeProblem: String?) -> Step {
        switch answer {
        case .running(let v) where v.build == bundledBuild && v.protocol == CollectorVersion.currentProtocol:
            return .reuse(v)
        case .running(let v):
            return .offerReplace(v)
        case .older:
            return .error("A collector from before this app answers on \(socket). Stop it, then open We Eat Robots again; "
                          + "`wer status` shows its pid.")
        case .none:
            if let scopeProblem { return .error(scopeProblem) }
            return .start
        }
    }
}
