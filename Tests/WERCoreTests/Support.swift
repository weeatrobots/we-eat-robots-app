import Foundation
@testable import WERCore

/// A throwaway collector home with a personal config folder, a denied folder, a
/// project folder in scope, and a symlink alias into the denied folder.
final class TestEnv {
    let root: URL
    let home: URL
    let personal: URL
    let work: URL
    let deny: URL
    let repo: URL
    let alias: URL
    let paths: Paths
    let scope: Scope
    let store: Store
    let collector: Collector

    static let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    static let hook = repoRoot.appendingPathComponent("plugin/we-eat-robots/hooks/capture.py")

    init() throws {
        let fm = FileManager.default
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fs-\(UUID().uuidString.prefix(8))")
        root = URL(fileURLWithPath: Scope.canonicalCase(tmp.path))
        home = root.appendingPathComponent("fs")
        personal = root.appendingPathComponent("personal-config")
        work = root.appendingPathComponent("work-config")
        deny = root.appendingPathComponent("Projects/Private")
        repo = root.appendingPathComponent("Projects/we-eat-robots")
        alias = root.appendingPathComponent("personal-looking")
        for d in [home.appendingPathComponent("spool"), personal.appendingPathComponent("projects"), work, deny, repo] {
            try fm.createDirectory(at: d, withIntermediateDirectories: true)
        }
        try fm.createSymbolicLink(at: alias, withDestinationURL: deny)
        let scopeJSON = try JSONSerialization.data(withJSONObject: [
            "version": 1, "config_dirs": [personal.path], "deny_paths": [deny.path]])
        try scopeJSON.write(to: home.appendingPathComponent("scope.json"))
        paths = Paths(base: home)
        scope = try Scope.load(from: paths.scope)
        store = try Store(url: paths.store)
        collector = Collector(paths: paths, scope: scope, store: store)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    /// The transcript folder Claude Code would name after `cwd`.
    func projectFolder(for cwd: URL) -> URL {
        personal.appendingPathComponent("projects").appendingPathComponent(Scope.projectFolderName(cwd.path))
    }

    func transcriptPath(_ sid: String, cwd: URL) -> URL {
        projectFolder(for: cwd).appendingPathComponent(sid + ".jsonl")
    }

    /// Files written, for the birth each gets.
    private var births = 0

    /// Writes a transcript and dates its creation to 2026-10-02 plus one second per
    /// file written in this home: before every test record, so no record counts as
    /// history copied in before the file existed whatever the wall clock says, and in
    /// write order, as forks need. A test that needs another birth sets it afterwards.
    func writeTranscript(_ sid: String, cwd: URL, records: [[String: Any]]) throws {
        let url = transcriptPath(sid, cwd: cwd)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try records.map { try JSONSerialization.data(withJSONObject: $0) + Data("\n".utf8) }.reduce(Data(), +)
        try data.write(to: url)
        births += 1
        let born = Clock.parse("2026-10-02T00:00:00Z")!.addingTimeInterval(Double(births))
        try FileManager.default.setAttributes([.creationDate: born], ofItemAtPath: url.path)
    }

    func line(_ fields: [String: Any]) -> Data {
        var f = fields
        if f["id"] == nil { f["id"] = UUID().uuidString }
        if f["config_dir"] == nil { f["config_dir"] = personal.path }
        if f["cwd"] == nil { f["cwd"] = repo.path }
        return try! JSONSerialization.data(withJSONObject: f)
    }

    /// Paths the transcript reader opened, recorded through its test hook.
    final class Opened: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [String] = []
        func add(_ p: String) { lock.lock(); list.append(p); lock.unlock() }
        var paths: [String] { lock.lock(); defer { lock.unlock() }; return list }
    }

    func recordOpens() -> Opened {
        let opened = Opened()
        collector.reader.onOpen = { opened.add($0) }
        return opened
    }

    func count(_ sql: String, _ args: [Store.Value] = []) -> Int {
        (try? store.rows(sql, args))?.first?.values.first as? Int ?? -1
    }

    /// Runs the real hook with this home, the given payload and config folder.
    @discardableResult
    func runHook(_ payload: [String: Any], configDir: URL? = nil, extraEnv: [String: String] = [:]) throws -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = [TestEnv.hook.path]
        p.environment = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(), "WER_HOME": home.path,
                         "CLAUDE_CONFIG_DIR": (configDir ?? personal).path, "CLAUDE_CODE_ENTRYPOINT": "cli"]
            .merging(extraEnv) { $1 }
        let input = Pipe()
        p.standardInput = input
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        input.fileHandleForWriting.write(try JSONSerialization.data(withJSONObject: payload))
        try input.fileHandleForWriting.close()
        return p
    }
}

extension DayPolicy {
    /// The rule before `last_visit` (backlog 127): apps that host no session count on the
    /// interval's task. Suites written for that rule compute under it, as its Days do.
    static var intervalFirstRule: DayPolicy {
        var p = DayPolicy()
        p.attribution = .intervalFirst
        return p
    }

    /// The rule before `interval_first`: the line of the session in front, kept through
    /// apps that host no session. Suites written for that rule compute under it.
    static var focusRule: DayPolicy {
        var p = DayPolicy()
        p.attribution = .focus
        return p
    }
}

extension Scope {
    /// Resolves /var vs /private/var so paths in tests compare as the scope sees them.
    static func canonicalCase(_ path: String) -> String {
        guard let real = realpath(path, nil) else {
            let parent = (path as NSString).deletingLastPathComponent
            guard let r = realpath(parent, nil) else { return path }
            defer { free(r) }
            return String(cString: r) + "/" + (path as NSString).lastPathComponent
        }
        defer { free(real) }
        return String(cString: real)
    }
}
