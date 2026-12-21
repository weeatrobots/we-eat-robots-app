import Darwin
import Foundation

/// The chat in front inside the hosts other than the Claude desktop app
/// (docs/plans/2026-11-19-hosts-and-bots.md, click test
/// docs/plans/2026-11-19-hosts-click-test.md). Every reader here keeps ids and times
/// only, and none needs a permission.

/// Rex: the focused block of the workspace the Rex app shows, from Rex's own answer to
/// `session.view`. A chat started in Rex carries its block's id in its environment
/// (`REX_BLOCK`), which the registry keeps as the chat's `host_ref`. Rex's `capture`
/// and data connections return terminal content and are never called.
public final class RexShown {
    public static let bundleId = "com.superlogical.rex"
    /// The name a Rex terminal gives itself in `TERM_PROGRAM`. A chat's shells descend
    /// from the Rex server, which launchd runs, so they carry no `__CFBundleIdentifier`.
    public static let termProgram = "rex"

    public static var defaultCommand: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            "Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex")
    }

    /// Runs the Rex command with the given arguments and returns what it printed, or
    /// nil when it failed; tests replace it.
    public var call: ([String]) -> Data?
    /// The workspace the Rex app last showed, for when the server holds several; read
    /// from the app's preferences.
    public var lastFocusedSession: () -> String?
    /// Called once when Rex stops answering and once when it answers again.
    public var onChange: ((String) -> Void)?

    var sessions: (ids: [String], at: Date)?
    var failures = 0
    var silentUntil: Date?

    public init(command: URL = RexShown.defaultCommand) {
        call = { RexShown.run(command, $0) }
        lastFocusedSession = RexShown.preferredSession
    }

    /// The focused block of the active window, or nil when Rex gives no answer (it is
    /// not installed, its server is down, or its answer changed shape). After five
    /// failures in a row Rex is left alone for a minute.
    public func focusedBlock(now: Date = Date()) -> String? {
        if let until = silentUntil, now < until { return nil }
        guard let block = ask(now: now) else {
            failures += 1
            if failures == 5 {
                silentUntil = now.addingTimeInterval(60)
                onChange?("Rex gives no focused block; its chats follow typing and the latest prompt")
            } else if failures > 5 {
                silentUntil = now.addingTimeInterval(60)
            }
            return nil
        }
        if failures >= 5 { onChange?("Rex names its focused block again") }
        failures = 0
        silentUntil = nil
        return block
    }

    func ask(now: Date) -> String? {
        // The list of workspaces changes rarely; it is asked for twice a minute.
        if sessions == nil || now.timeIntervalSince(sessions!.at) > 30 {
            guard let list = call(["api", "call", "session.list"]) else { sessions = nil; return nil }
            sessions = (RexShown.sessionIds(list), now)
        }
        guard let ids = sessions?.ids, !ids.isEmpty else { return nil }
        let preferred = ids.count == 1 ? nil : lastFocusedSession()
        guard let sid = ids.count == 1 ? ids[0] : ids.first(where: { $0 == preferred }),
              let view = call(["api", "call", "-s", sid, "session.view"]) else {
            if ids.count > 1 { sessions = nil }
            return nil
        }
        return RexShown.focusedBlock(view)
    }

    /// The workspace ids in Rex's answer to `session.list`.
    static func sessionIds(_ data: Data) -> [String] {
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return (obj?["sessions"] as? [[String: Any]] ?? []).compactMap { $0["session_id"] as? String }
    }

    /// The focused block of the active window in Rex's answer to `session.view`.
    static func focusedBlock(_ data: Data) -> String? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let active = obj["active_window_id"] as? String else { return nil }
        let window = (obj["windows"] as? [[String: Any]] ?? []).first { $0["window_id"] as? String == active }
        return window?["focused_block_id"] as? String
    }

    static func run(_ command: URL, _ arguments: [String]) -> Data? {
        guard FileManager.default.isExecutableFile(atPath: command.path) else { return nil }
        let p = Process()
        p.executableURL = command
        // Never start a server that is not running, and never wait on one that hangs.
        p.arguments = ["--autostart=false", "--timeout", "1s"] + arguments
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 && !data.isEmpty ? data : nil
    }

    static func preferredSession() -> String? {
        guard let data = CFPreferencesCopyAppValue("Workspace.lastFocusedSession" as CFString, RexShown.bundleId as CFString) as? Data,
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return obj["sessionID"] as? String
    }
}

/// A terminal tab's time of last input, the one `w` reports as idle time: typing moves
/// it and output does not. A program that asks for focus reports (Claude Code does)
/// receives them as input too, so the time counts only together with a hardware key:
/// the tab typed in is the one whose time moved in a tick with a key-down, alone among
/// its app's tabs.
public struct TerminalInput: Sendable {
    var last: [String: Double] = [:]

    public init() {}

    /// The session typed in during this tick, or nil. `tabs` are the frontmost app's
    /// chats with their terminal devices; `inputAt` reads a device's time of last input.
    public mutating func typed(tabs: [(session: String, tty: String)], keyDown: Bool,
                               inputAt: (String) -> Double? = TerminalInput.inputTime) -> String? {
        var moved: [String] = []
        var seen = Set<String>()
        for tab in tabs where seen.insert(tab.tty).inserted {
            guard let t = inputAt(tab.tty) else { continue }
            if let before = last[tab.tty], t > before { moved.append(tab.session) }
            last[tab.tty] = t
        }
        for gone in last.keys where !seen.contains(gone) { last[gone] = nil }
        return keyDown && moved.count == 1 ? moved[0] : nil
    }

    public static func inputTime(_ tty: String) -> Double? {
        var st = stat()
        guard stat(tty, &st) == 0 else { return nil }
        return Double(st.st_atimespec.tv_sec) + Double(st.st_atimespec.tv_nsec) / 1e9
    }
}

/// Codex: the thread whose draft changed. The Codex app keeps each thread's unsent
/// draft in its state file under `composer-prompt-drafts-v2`, keyed `local:<thread>`,
/// and a ChatGPT thread's under `chatgpt-conversation-prompt-drafts-v2`, keyed by a list
/// that ends in the thread id (docs/plans/2026-11-23-chatgpt-threads.md); it rewrites
/// the file about two seconds after a key. The file is parsed, every
/// draft is reduced to a hash at once, and only thread ids and hashes are kept; the
/// draft's text is never stored, logged or compared. A click into a thread without
/// typing leaves no reliable mark there and is not seen.
public final class CodexDrafts {
    public static let bundleId = "com.openai.codex"
    public static var defaultPath: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/.codex-global-state.json")
    }

    public let path: URL
    var mtime: Date?
    var hashes: [String: Int]?

    public init(path: URL = CodexDrafts.defaultPath) { self.path = path }

    /// Forgets what was read, so the next read is a baseline and names no thread; called
    /// while Codex is not in front.
    public func reset() {
        mtime = nil
        hashes = nil
    }

    /// The thread whose draft changed since the last read, when exactly one did, and
    /// the moment Codex wrote the change.
    public func typed() -> (thread: String, at: Date)? {
        guard let m = (try? FileManager.default.attributesOfItem(atPath: path.path))?[.modificationDate] as? Date, m != mtime,
              let data = try? Data(contentsOf: path), let now = CodexDrafts.draftHashes(data) else { return nil }
        mtime = m
        defer { hashes = now }
        guard let before = hashes else { return nil }
        let changed = Set(now.keys).union(before.keys).filter { now[$0] != before[$0] }
        return changed.count == 1 ? changed.first.map { ($0, m) } : nil
    }

    /// Thread id to a hash of its draft; nil when the file is not whole JSON (mid-write).
    static func draftHashes(_ data: Data) -> [String: Int]? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let atoms = obj["electron-persisted-atom-state"] as? [String: Any]
        let hash = { (value: Any) in
            ((try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed])) ?? Data()).hashValue
        }
        var out: [String: Int] = [:]
        for (key, value) in atoms?["composer-prompt-drafts-v2"] as? [String: Any] ?? [:] where key.hasPrefix("local:") {
            out[String(key.dropFirst("local:".count))] = hash(value)
        }
        // A new ChatGPT chat's draft sits under "new-conversation" until it is sent: no thread yet.
        for (key, value) in atoms?["chatgpt-conversation-prompt-drafts-v2"] as? [String: Any] ?? [:] {
            guard let thread = ((try? JSONSerialization.jsonObject(with: Data(key.utf8))) as? [Any])?.last as? String,
                  thread != "new-conversation" else { continue }
            out[thread] = hash(value)
        }
        return out
    }
}
