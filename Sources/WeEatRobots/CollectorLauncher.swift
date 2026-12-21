import AppKit
import Darwin
import Foundation
import Observation
import WERCore

/// Finds or starts the collector for the app's home. The collector the app carries is
/// `Contents/Resources/bin/wer-capture` in the bundle (next to the app's own
/// executable in a build folder). One collector per home: a running one of the same
/// build is reused, one of another build is offered for replacement, one from before
/// the version command is refused with a visible message. A started collector runs in
/// its own session and keeps capturing after the app quits, until "Stop capture".
@MainActor
@Observable
final class CollectorLauncher {
    enum State: Equatable {
        case checking
        case running(CollectorVersion, started: Bool)
        case offerReplace(CollectorVersion)
        case failed(String)
    }

    let paths: Paths
    private(set) var state: State = .checking
    let carried: String?

    init(paths: Paths) {
        self.paths = paths
        let exe = Bundle.main.executableURL?.deletingLastPathComponent()
        let bundled = Bundle.main.url(forResource: "wer-capture", withExtension: nil, subdirectory: "bin")?.path
        let sibling = exe?.appendingPathComponent("wer-capture").path
        carried = [bundled, sibling].compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    var carriedBuild: String? { carried.flatMap { try? CollectorVersion.build(of: $0) } }

    /// Runs the launch plan; `replace` stops that collector (the one offered, by its
    /// identity) first.
    func ensure(replace: CollectorVersion? = nil) {
        state = .checking
        lost = nil
        let socket = paths.socket.path
        let base = paths.base
        let scopeURL = paths.scope
        let carried = self.carried
        Task.detached {
            let result = await Self.run(socket: socket, base: base, scope: scopeURL, carried: carried, replace: replace)
            await MainActor.run { self.state = result; Log.line("collector: \(result)") }
        }
    }

    nonisolated private static func run(socket: String, base: URL, scope: URL, carried: String?,
                                        replace: CollectorVersion?) async -> State {
        guard let carried, let build = try? CollectorVersion.build(of: carried) else {
            return .failed("This copy of We Eat Robots has no collector inside it (Contents/Resources/bin/wer-capture).")
        }
        if let offered = replace {
            // Bound to the collector that was offered: one that took its place refuses.
            do { _ = try request(socket, ["cmd": "shutdown", "expect": offered.expectation]) } catch {
                return .failed("Nothing was replaced: \(error)")
            }
            for _ in 0..<50 where ping(socket) { try? await Task.sleep(nanoseconds: 100_000_000) }
            if ping(socket) { return .failed("The collector (pid \(offered.pid)) did not stop; nothing was replaced.") }
        }
        let answer = ask(socket)
        var scopeProblem: String?
        do { _ = try Scope.load(from: scope) } catch {
            scopeProblem = "No readable scope at \(scope.path): \(error). The collector does not start without one."
        }
        switch LaunchPlan.decide(answer, bundledBuild: build, socket: socket, scopeProblem: scopeProblem) {
        case .reuse(let v): return .running(v, started: false)
        case .offerReplace(let v): return .offerReplace(v)
        case .error(let m): return .failed(m)
        case .start:
            let log = base.appendingPathComponent("capture.log").path
            if let e = spawn(carried, log: log) { return .failed("Could not start the collector: \(e)") }
            for _ in 0..<60 {
                try? await Task.sleep(nanoseconds: 100_000_000)
                switch LaunchPlan.afterSpawn(ask(socket), bundledBuild: build, socket: socket) {
                case nil: continue
                case .reuse(let v)?: return .running(v, started: true)
                case .offerReplace(let v)?: return .offerReplace(v)
                case .error(let m)?: return .failed(m)
                case .start?: continue
                }
            }
            let tail = (try? String(contentsOfFile: log, encoding: .utf8))?.split(separator: "\n").suffix(4)
                .joined(separator: "\n") ?? ""
            return .failed("The collector did not answer within 6 seconds. Its log (\(log)) ends:\n\(tail)")
        }
    }

    /// Asks the socket who is there. With more than one attempt, a failed ping or version
    /// request is asked again after a short pause before it counts, so one slow or dropped
    /// reply from a busy collector does not read as a stopped or older one.
    nonisolated static func ask(_ socket: String, attempts: Int = 1) -> LaunchPlan.Answer {
        var answered = false
        for attempt in 0..<max(1, attempts) {
            if attempt > 0 { usleep(300_000) }
            guard ping(socket) else { continue }
            answered = true
            if let data = try? request(socket, ["cmd": "version"]),
               let v = try? JSONDecoder().decode(CollectorVersion.self, from: data) { return .running(v) }
        }
        return answered ? .older : .none
    }

    nonisolated static func ping(_ socket: String) -> Bool { (try? request(socket, ["cmd": "ping"])) != nil }

    nonisolated static func request(_ socket: String, _ obj: [String: Any]) throws -> Data {
        try StripModel.request(socket, obj)
    }

    /// Starts the collector in its own session, its output appended to the capture log,
    /// with the app's environment (so `WER_HOME` carries over in a test home).
    nonisolated static func spawn(_ exe: String, log: String) -> String? {
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID))
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, log, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        posix_spawn_file_actions_adddup2(&actions, 1, 2)
        var pid: pid_t = 0
        let argv: [UnsafeMutablePointer<CChar>?] = [strdup(exe), nil]
        defer { argv.forEach { free($0) } }
        let rc = posix_spawn(&pid, exe, &actions, &attr, argv, environ)
        return rc == 0 ? nil : String(cString: strerror(rc))
    }

    /// Checks who answers now, for capture this app shows running or showed running
    /// before a check failed, and changes the state to what it finds: still running,
    /// restarted with another pid, another build, or stopped. A failed check keeps being
    /// repeated, so the window shows capture running again once the collector answers.
    /// It never starts or stops a collector; "Start capture" does that.
    func probe() {
        let was: CollectorVersion
        switch state {
        case .running(let v, _): was = v
        case .failed where lost != nil: was = lost!
        default: return
        }
        guard !probing, let carried else { return }
        probing = true
        let before = state
        let socket = paths.socket.path
        Task.detached {
            let now = Self.ask(socket, attempts: 3)
            let build = (try? CollectorVersion.build(of: carried)) ?? ""
            await MainActor.run {
                self.probing = false
                guard self.state == before else { return }
                let failing: Bool = if case .failed = before { true } else { false }
                switch LaunchPlan.health(was: was, now: now, bundledBuild: build) {
                case .same: self.lost = nil; self.state = .running(was, started: false)
                case .restarted(let v): self.lost = nil; self.state = .running(v, started: false)
                case .otherBuild(let v): self.lost = nil; self.state = .offerReplace(v)
                case .older:
                    if failing { break }
                    self.lost = was
                    self.state = .failed("Capture by pid \(was.pid) stopped, and a collector from before this app answers now.")
                case .gone:
                    if failing { break }
                    self.lost = was
                    let at = Date().formatted(date: .omitted, time: .standard)
                    self.state = .failed("Capture stopped: collector pid \(was.pid) no longer answers (noticed \(at)). "
                                         + "Hooks spool until a collector starts; nothing is restarted by itself.")
                }
                if self.state != before { Log.line("collector: \(self.state)") }
            }
        }
    }

    private var probing = false
    /// The collector capture ran with before a check failed; later checks compare against it.
    private var lost: CollectorVersion?

    /// "Stop capture": the collector this window shows answers and exits; hooks spool
    /// until one starts again. A collector that replaced it refuses.
    func stopCapture() -> String? {
        guard case .running(let v, _) = state else { return "capture is not running from this app's view; nothing stopped" }
        do { _ = try Self.request(paths.socket.path, ["cmd": "shutdown", "expect": v.expectation]) } catch { return "\(error)" }
        return nil
    }
}
