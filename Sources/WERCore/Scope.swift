import Foundation

/// Where the collector keeps its files. `WER_HOME` moves them, for tests.
public struct Paths: Sendable {
    public let base: URL

    public init(base: URL) { self.base = base }

    public static func fromEnvironment() -> Paths {
        if let home = ProcessInfo.processInfo.environment["WER_HOME"], !home.isEmpty {
            return Paths(base: URL(fileURLWithPath: home))
        }
        return Paths(base: support.appendingPathComponent(folderName))
    }

    public static let folderName = "WeEatRobots"
    /// The folder's name while the app was called Focus Sprinter (until 15 November 2026).
    public static let legacyFolderName = "FocusSprinter"

    public enum LegacyMove: Sendable, Equatable {
        /// Nothing under the older name, or the move was made earlier.
        case nothingToMove
        /// The older folder was renamed and a link left at its old place.
        case moved
        /// Both folders hold data; neither was touched.
        case bothExist
        case failed(String)
    }

    /// The default home's parent, `~/Library/Application Support`.
    public static var support: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
    }

    /// Called by the collector and the app as they start, before either resolves the home;
    /// with `WER_HOME` set (tests, dev runs) it does nothing.
    @discardableResult
    public static func adoptLegacyHomeAtStart() -> LegacyMove {
        if let home = ProcessInfo.processInfo.environment["WER_HOME"], !home.isEmpty { return .nothingToMove }
        return adoptLegacyHome(in: support)
    }

    /// Moves `FocusSprinter` to `WeEatRobots` inside `support` with one rename, so the store,
    /// its backups and the spool arrive together or not at all, then leaves a link at the
    /// old place: an older build, a hook of the older plugin and a script that reads the
    /// exports all keep finding the same files. Two folders that both hold data are left
    /// alone; nothing is merged or removed.
    @discardableResult
    public static func adoptLegacyHome(in support: URL) -> LegacyMove {
        let fm = FileManager.default
        let old = support.appendingPathComponent(legacyFolderName)
        let new = support.appendingPathComponent(folderName)
        var st = stat()
        guard lstat(old.path, &st) == 0 else { return .nothingToMove }
        guard (st.st_mode & S_IFMT) == S_IFDIR else { return .nothingToMove }   // a link: moved earlier
        if lstat(new.path, &st) == 0 {
            // A new folder that holds nothing yet gives way; anything else is two homes.
            let held = (try? fm.contentsOfDirectory(atPath: new.path)) ?? ["?"]
            guard (st.st_mode & S_IFMT) == S_IFDIR, held.isEmpty, rmdir(new.path) == 0 else { return .bothExist }
        }
        guard rename(old.path, new.path) == 0 else {
            // Another process of this app may have made the same move a moment ago.
            if lstat(old.path, &st) != 0 || (st.st_mode & S_IFMT) != S_IFDIR { return .nothingToMove }
            return .failed("cannot rename \(old.path) to \(new.path): \(String(cString: strerror(errno)))")
        }
        if symlink(folderName, old.path) != 0 && errno != EEXIST {
            return .failed("moved, but no link at \(old.path): \(String(cString: strerror(errno)))")
        }
        return .moved
    }

    public var socket: URL { base.appendingPathComponent("capture.sock") }
    public var spoolDir: URL { base.appendingPathComponent("spool") }
    public var spool: URL { spoolDir.appendingPathComponent("events.jsonl") }
    public var scope: URL { base.appendingPathComponent("scope.json") }
    public var store: URL { base.appendingPathComponent("store.sqlite") }
    public var settings: URL { base.appendingPathComponent("settings.json") }
    public var exports: URL { base.appendingPathComponent("exports") }
    public var worklog: URL { base.appendingPathComponent("worklog") }
}

public enum DropReason: String, Sendable, Codable {
    case configDir = "config_dir"
    case denyPath = "deny_path"
    case scopeUnreadable = "scope_unreadable"
    case configUnknown = "config_unknown"
    case pathUnknown = "path_unknown"
}

/// Which sessions the collector may capture. The same file drives the hook, so the
/// two apply one rule: allowed config folders, and denied folders compared by
/// canonical whole path components.
public struct Scope: Sendable {
    public let configDirs: [String]
    public let denyPaths: [String]
    private let allowedCanon: [[String]]
    private let denyCanon: [[String]]

    public init(configDirs: [String], denyPaths: [String]) {
        self.configDirs = configDirs
        self.denyPaths = denyPaths
        allowedCanon = configDirs.map(Scope.components)
        denyCanon = denyPaths.map(Scope.components)
    }

    public static func load(from url: URL) throws -> Scope {
        struct File: Decodable {
            let config_dirs: [String]
            let deny_paths: [String]
        }
        let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: url))
        guard !file.config_dirs.isEmpty else { throw ScopeError.noConfigDirs }
        return Scope(configDirs: file.config_dirs, denyPaths: file.deny_paths)
    }

    public enum ScopeError: Error { case noConfigDirs }

    public static let defaultConfigDir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".claude").path

    /// Absolute, symlinks resolved as far as the path exists, NFC, case-folded
    /// (APFS volumes here are case-insensitive), split into components.
    public static func components(_ path: String) -> [String] {
        canonical(path).split(separator: "/").map(String.init)
    }

    public static func canonical(_ path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        let absolute = expanded.hasPrefix("/") ? expanded
            : FileManager.default.currentDirectoryPath + "/" + expanded
        return resolve(absolute).precomposedStringWithCanonicalMapping.lowercased()
    }

    /// realpath(3) on the longest existing prefix, the rest appended as written.
    private static func resolve(_ path: String) -> String {
        var head = path
        var tail: [String] = []
        while head != "/" && !head.isEmpty {
            if let real = realpath(head, nil) {
                defer { free(real) }
                let base = String(cString: real)
                return tail.isEmpty ? base : ([base] + tail.reversed()).joined(separator: "/")
            }
            tail.append((head as NSString).lastPathComponent)
            head = (head as NSString).deletingLastPathComponent
        }
        return "/" + tail.reversed().joined(separator: "/")
    }

    static func isUnder(_ path: [String], _ folder: [String]) -> Bool {
        path.count >= folder.count && Array(path.prefix(folder.count)) == folder
    }

    public func allowsConfigDir(_ dir: String?) -> Bool {
        allowedCanon.contains(Scope.components(dir ?? Scope.defaultConfigDir))
    }

    public func isDenied(_ path: String?) -> Bool {
        guard let path, !path.isEmpty else { return false }
        let p = Scope.components(path)
        return denyCanon.contains { Scope.isUnder(p, $0) }
    }

    /// A transcript folder under `projects/` is named after its path with '/' and '.'
    /// as '-'. A name that starts with a denied folder's encoding is refused, which
    /// also refuses siblings such as `Private-other`: the encoding cannot tell them apart.
    public func allowsProjectFolder(_ name: String) -> Bool {
        let folder = name.lowercased()
        for deny in denyPaths {
            let enc = Scope.canonical(deny).replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: ".", with: "-")
            if folder == enc || folder.hasPrefix(enc + "-") { return false }
        }
        return true
    }

    /// Claude Code's project folder name for a path: every character that is not an
    /// ASCII letter or digit becomes '-'.
    public static func projectFolderName(_ path: String) -> String {
        String(path.unicodeScalars.map { ($0.isASCII && CharacterSet.alphanumerics.contains($0)) ? Character($0) : "-" })
    }

    /// Folder names for an in-scope path, as given and with symlinks resolved.
    public static func projectFolderNames(for path: String) -> Set<String> {
        var names: Set<String> = [projectFolderName(path)]
        if let real = realpath(path, nil) {
            names.insert(projectFolderName(String(cString: real)))
            free(real)
        }
        return names
    }

    public func allowsTranscript(_ path: String) -> Bool {
        let p = Scope.components(path)
        guard allowedCanon.contains(where: { Scope.isUnder(p, $0) }), !isDenied(path) else { return false }
        let folder = ((Scope.canonical(path) as NSString).deletingLastPathComponent as NSString).lastPathComponent
        return allowsProjectFolder(folder)
    }

    /// The hook's rule, applied again at intake.
    public func dropReason(configDir: String?, cwd: String?, transcriptPath: String?,
                           projectDir: String? = nil) -> DropReason? {
        guard let cwd, !cwd.isEmpty else { return .pathUnknown }
        if !allowsConfigDir(configDir) { return .configDir }
        if isDenied(cwd) || isDenied(transcriptPath) || isDenied(projectDir) { return .denyPath }
        if let t = transcriptPath, !t.isEmpty {
            let p = Scope.components(t)
            if !allowedCanon.contains(where: { Scope.isUnder(p, $0) }) { return .configDir }
            if !allowsTranscript(t) { return .denyPath }
        }
        return nil
    }
}
