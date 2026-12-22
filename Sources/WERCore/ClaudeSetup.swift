import Foundation

/// What the first run needs to know about Claude Code on this Mac: which profiles
/// there are, and whether the capture plugin is on in each. It reads folder names and
/// two of Claude Code's own files, and changes nothing there.
public enum ClaudeSetup {
    public static let plugin = "we-eat-robots"
    /// The plugin as `claude plugin install` names it, from the repository's own marketplace.
    public static let pluginID = "we-eat-robots@we-eat-robots-local"

    public enum PluginState: Sendable, Equatable {
        case on
        /// Installed, and switched off in the profile's settings.
        case off
        case missing
    }

    /// The config folders a session can run under: `~/.claude`, there or not, and any
    /// other `~/.claude*` that Claude Code has kept sessions in.
    public static func profiles(home: URL) -> [String] {
        let usual = home.appendingPathComponent(".claude").path
        let names = (try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? []
        let others = names.filter { $0.hasPrefix(".claude") && $0 != ".claude" }.sorted()
            .map { home.appendingPathComponent($0).path }
            .filter { isFolder($0 + "/projects") }
        return [usual] + others
    }

    /// Whether the plugin is on in a profile. The marketplace's name is not compared, so
    /// a copy added under another one counts too.
    public static func plugin(in configDir: String) -> PluginState {
        func object(_ path: String) -> [String: Any] {
            guard let data = FileManager.default.contents(atPath: configDir + "/" + path) else { return [:] }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        }
        func ours(_ key: String) -> Bool { key == plugin || key.hasPrefix(plugin + "@") }
        let switches = (object("settings.json")["enabledPlugins"] as? [String: Any] ?? [:]).filter { ours($0.key) }
        if switches.values.contains(where: { $0 as? Bool == true }) { return .on }
        let installed = (object("plugins/installed_plugins.json")["plugins"] as? [String: Any] ?? [:]).keys.contains(where: ours)
        return installed || !switches.isEmpty ? .off : .missing
    }

    /// The commands that add the plugin to a profile, run in the repository's folder.
    public static func installCommand(_ configDir: String, home: URL) -> String {
        let claude = command(configDir, home: home)
        return "\(claude) plugin marketplace add ./plugin && \\\n\(claude) plugin install \(pluginID)"
    }

    public static func enableCommand(_ configDir: String, home: URL) -> String {
        "\(command(configDir, home: home)) plugin enable \(pluginID)"
    }

    /// `claude`, told which profile to work on where that is not the usual one.
    private static func command(_ configDir: String, home: URL) -> String {
        if Scope.canonical(configDir) == Scope.canonical(home.appendingPathComponent(".claude").path) { return "claude" }
        let short = short(configDir, home: home)
        let plain = short.allSatisfy { $0.isLetter || $0.isNumber || "~/._-".contains($0) }
        return "CLAUDE_CONFIG_DIR=\(plain ? short : "'" + configDir.replacingOccurrences(of: "'", with: "'\\''") + "'") claude"
    }

    /// A path as a person writes it, with `~` for the home folder.
    public static func short(_ path: String, home: URL) -> String {
        path == home.path ? "~" : path.hasPrefix(home.path + "/") ? "~" + path.dropFirst(home.path.count) : path
    }

    private static func isFolder(_ path: String) -> Bool {
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &folder) && folder.boolValue
    }
}

extension Scope {
    /// The scope file as the first run finds it.
    public enum Reading: Sendable, Equatable {
        case missing
        case unreadable
        /// The config folders capture may read.
        case folders([String])
    }

    public static func read(_ url: URL) -> Reading {
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        return (try? load(from: url)).map { .folders($0.configDirs) } ?? .unreadable
    }

    public enum FirstScopeError: Error, Equatable, CustomStringConvertible {
        case noFolder, exists

        public var description: String {
            switch self {
            case .noFolder: return "pick at least one Claude Code folder"
            case .exists: return "scope.json is there already; `scripts/cutover scope --config-dir ~/.claude` replaces it and keeps a copy"
            }
        }
    }

    /// Writes the first scope file, with no folder denied. A file that is there, readable
    /// or not, stays as it is: it may name folders the person keeps out of capture.
    public static func writeFirst(configDirs: [String], to url: URL) throws {
        guard !configDirs.isEmpty else { throw FirstScopeError.noFolder }
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let data = try JSONSerialization.data(withJSONObject: ["version": 1, "config_dirs": configDirs, "deny_paths": [String]()] as [String: Any],
                                              options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        // Written whole under another name first: a hook that fires now reads all of it or none.
        let draft = folder.appendingPathComponent("scope.json.\(UUID().uuidString)")
        defer { unlink(draft.path) }
        try data.write(to: draft)
        guard link(draft.path, url.path) == 0 else {
            if errno == EEXIST { throw FirstScopeError.exists }
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
    }
}
