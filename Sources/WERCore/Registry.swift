import Darwin
import Foundation

/// One live session file in a config folder's `sessions/` (`<pid>.json`). The
/// `.key` file beside it is a secret and is never opened.
public struct RegistryEntry: Sendable, Equatable {
    public let pid: Int
    public let sessionId: String
    public let status: String?
    public let statusUpdatedAt: Int?
    public let entrypoint: String?
    public let kind: String?
    public let bridge: Bool
    public let cwd: String?

    public init(pid: Int, sessionId: String, status: String?, statusUpdatedAt: Int?, entrypoint: String?, kind: String?,
                bridge: Bool, cwd: String?) {
        self.pid = pid; self.sessionId = sessionId; self.status = status; self.statusUpdatedAt = statusUpdatedAt
        self.entrypoint = entrypoint; self.kind = kind; self.bridge = bridge; self.cwd = cwd
    }
}

public enum Registry {
    /// Entries in the `sessions/` folders of the allowed config folders, deduplicated
    /// by process (two config folders can resolve to one folder).
    public static func scan(scope: Scope) -> [RegistryEntry] {
        var seenDirs = Set<String>()
        var byPid: [Int: RegistryEntry] = [:]
        for dir in scope.configDirs {
            let sessions = URL(fileURLWithPath: (dir as NSString).expandingTildeInPath).appendingPathComponent("sessions")
            guard seenDirs.insert(Scope.canonical(sessions.path)).inserted else { continue }
            let names = (try? FileManager.default.contentsOfDirectory(atPath: sessions.path)) ?? []
            for name in names where name.hasSuffix(".json") {
                guard let pid = Int(name.dropLast(5)) else { continue }
                let url = sessions.appendingPathComponent(name)
                guard let data = try? Data(contentsOf: url),
                      let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      let sid = obj["sessionId"] as? String else { continue }
                byPid[pid] = RegistryEntry(
                    pid: pid, sessionId: sid, status: obj["status"] as? String,
                    statusUpdatedAt: (obj["statusUpdatedAt"] as? NSNumber)?.intValue,
                    entrypoint: obj["entrypoint"] as? String, kind: obj["kind"] as? String,
                    bridge: obj["bridgeSessionId"] != nil && !(obj["bridgeSessionId"] is NSNull),
                    cwd: obj["cwd"] as? String)
            }
        }
        return byPid.values.sorted { $0.pid < $1.pid }
    }

    public enum ConfigDir: Equatable, Sendable {
        case set(String)
        case unset
        case unknown
    }

    /// `CLAUDE_CONFIG_DIR` from the process's environment (sysctl KERN_PROCARGS2, the
    /// user's own processes, no permission). `.unknown` when it cannot be read.
    public static func configDir(pid: Int) -> ConfigDir {
        guard let env = environment(pid: pid, keys: ["CLAUDE_CONFIG_DIR"]) else { return .unknown }
        return env["CLAUDE_CONFIG_DIR"].map { .set($0) } ?? .unset
    }

    /// The app hosting the session: `__CFBundleIdentifier` from the process's
    /// environment, read the same way. Nil when absent or unreadable.
    public static func hostBundle(pid: Int) -> String? {
        environment(pid: pid, keys: ["__CFBundleIdentifier"])?["__CFBundleIdentifier"]
    }

    /// Where a session runs: its host app, its place inside the host when the host
    /// names one, and its terminal device.
    public struct Host: Sendable, Equatable {
        public var bundle: String?
        /// Rex's block id (`REX_BLOCK`), the tab the chat runs in.
        public var ref: String?
        /// The controlling terminal, `/dev/ttysNNN`; nil for a chat with none.
        public var tty: String?

        public init(bundle: String? = nil, ref: String? = nil, tty: String? = nil) {
            self.bundle = bundle; self.ref = ref; self.tty = tty
        }
    }

    /// The session's host, read from its process: the bundle id it inherited, or the
    /// app a terminal names itself as when the shell inherited none (a Rex chat's
    /// shell descends from the Rex server, which launchd runs).
    public static func host(pid: Int) -> Host {
        let env = environment(pid: pid, keys: ["__CFBundleIdentifier", "TERM_PROGRAM", "REX_BLOCK"])
        return host(environment: env ?? [:], tty: tty(pid: pid))
    }

    static func host(environment env: [String: String], tty: String?) -> Host {
        if env["TERM_PROGRAM"] == RexShown.termProgram {
            return Host(bundle: RexShown.bundleId, ref: env["REX_BLOCK"], tty: tty)
        }
        return Host(bundle: env["__CFBundleIdentifier"], ref: nil, tty: tty)
    }

    /// The process's controlling terminal, from the kernel's process table (the user's
    /// own processes, no permission).
    public static func tty(pid: Int) -> String? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, Int32(pid)]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let dev = info.kp_eproc.e_tdev
        guard dev != -1, let name = devname(dev, S_IFCHR) else { return nil }
        return "/dev/" + String(cString: name)
    }

    /// The named variables from a process's environment; nil when it cannot be read.
    /// Only the named keys are kept.
    static func environment(pid: Int, keys: Set<String>) -> [String: String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, Int32(pid)]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return nil }
        let argc = buf.withUnsafeBytes { $0.load(as: Int32.self) }
        var out: [String: String] = [:]
        var i = 4
        while i < size && buf[i] != 0 { i += 1 }          // executable path
        while i < size && buf[i] == 0 { i += 1 }          // padding
        var strings = 0
        var start = i
        while i < size {
            if buf[i] == 0 {
                if i > start {
                    if strings >= Int(argc) {
                        let s = String(decoding: buf[start..<i], as: UTF8.self)
                        if let eq = s.firstIndex(of: "="), keys.contains(String(s[..<eq])) {
                            out[String(s[..<eq])] = String(s[s.index(after: eq)...])
                        }
                    }
                    strings += 1
                } else if strings > Int(argc) {
                    break                                  // end of the environment
                }
                start = i + 1
            }
            i += 1
        }
        return out
    }
}
