import Foundation
import Testing
@testable import WERCore

/// A home folder with Claude Code profiles in it, removed with the test.
private final class ProfileHome {
    let url: URL

    init() throws {
        let raw = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fs-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
        url = URL(fileURLWithPath: Scope.canonicalCase(raw.path))
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    func path(_ name: String) -> String { url.appendingPathComponent(name).path }

    func write(_ json: String, _ name: String) throws {
        let file = url.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(json.utf8).write(to: file)
    }
}

@Suite struct ClaudeSetupTests {
    @Test func theProfilesAreTheUsualOneAndThoseThatHeldSessions() throws {
        let home = try ProfileHome()
        for name in [".claude-work/projects", ".claude-cache", ".config/projects"] {
            try FileManager.default.createDirectory(atPath: home.path(name), withIntermediateDirectories: true)
        }
        try home.write("{}", ".claude.json")
        // The usual one is offered before Claude Code has made it.
        #expect(ClaudeSetup.profiles(home: home.url) == [home.path(".claude"), home.path(".claude-work")])
    }

    @Test func thePluginIsOnOffOrMissing() throws {
        let home = try ProfileHome()
        #expect(ClaudeSetup.plugin(in: home.path(".claude")) == .missing)
        try home.write(#"{"enabledPlugins": {"other@shop": true}}"#, ".claude/settings.json")
        #expect(ClaudeSetup.plugin(in: home.path(".claude")) == .missing)
        try home.write(#"{"version": 2, "plugins": {"we-eat-robots@we-eat-robots-local": []}}"#, ".claude/plugins/installed_plugins.json")
        #expect(ClaudeSetup.plugin(in: home.path(".claude")) == .off)
        try home.write(#"{"enabledPlugins": {"we-eat-robots@we-eat-robots-local": false}}"#, ".claude/settings.json")
        #expect(ClaudeSetup.plugin(in: home.path(".claude")) == .off)
        try home.write(#"{"enabledPlugins": {"we-eat-robots@we-eat-robots-local": true}}"#, ".claude/settings.json")
        #expect(ClaudeSetup.plugin(in: home.path(".claude")) == .on)
        // A copy from another marketplace counts; a plugin whose name only starts the same does not.
        try home.write(#"{"enabledPlugins": {"we-eat-robots@elsewhere": true}}"#, ".claude-work/settings.json")
        #expect(ClaudeSetup.plugin(in: home.path(".claude-work")) == .on)
        try home.write(#"{"enabledPlugins": {"we-eat-robots-too@elsewhere": true}}"#, ".claude-more/settings.json")
        #expect(ClaudeSetup.plugin(in: home.path(".claude-more")) == .missing)
    }

    @Test func aBrokenClaudeFileReadsAsAMissingPlugin() throws {
        let home = try ProfileHome()
        try home.write("{", ".claude/settings.json")
        #expect(ClaudeSetup.plugin(in: home.path(".claude")) == .missing)
    }

    @Test func theCommandNamesAProfileOnlyWhenItIsNotTheUsualOne() throws {
        let home = try ProfileHome()
        #expect(ClaudeSetup.installCommand(home.path(".claude"), home: home.url) == """
            claude plugin marketplace add ./plugin && \\
            claude plugin install we-eat-robots@we-eat-robots-local
            """)
        #expect(ClaudeSetup.enableCommand(home.path(".claude-work"), home: home.url)
                == "CLAUDE_CONFIG_DIR=~/.claude-work claude plugin enable we-eat-robots@we-eat-robots-local")
        // A name the shell would split is quoted whole.
        #expect(ClaudeSetup.enableCommand(home.path(".claude my's"), home: home.url)
                == "CLAUDE_CONFIG_DIR='\(home.url.path)/.claude my'\\''s' claude plugin enable we-eat-robots@we-eat-robots-local")
    }
}

@Suite struct FirstScopeTests {
    @Test func theFirstScopeAllowsTheFoldersPickedAndTheCollectorReadsIt() throws {
        let home = try ProfileHome()
        let file = home.url.appendingPathComponent("wer/scope.json")
        #expect(Scope.read(file) == .missing)
        try Scope.writeFirst(configDirs: [home.path(".claude")], to: file)
        #expect(Scope.read(file) == .folders([home.path(".claude")]))
        let scope = try Scope.load(from: file)
        #expect(scope.denyPaths.isEmpty)
        #expect(scope.dropReason(configDir: home.path(".claude"), cwd: home.path("tide-app"), transcriptPath: nil) == nil)
        #expect(scope.dropReason(configDir: home.path(".claude-work"), cwd: home.path("tide-app"), transcriptPath: nil) != nil)
        // Nothing but the scope is left in the folder.
        #expect(try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path) == ["scope.json"])
    }

    @Test func aScopeThatIsThereIsNeverReplaced() throws {
        let home = try ProfileHome()
        try home.write("{ broken", "wer/scope.json")
        let file = home.url.appendingPathComponent("wer/scope.json")
        #expect(Scope.read(file) == .unreadable)
        #expect(throws: Scope.FirstScopeError.exists) { try Scope.writeFirst(configDirs: [home.path(".claude")], to: file) }
        #expect(try String(contentsOf: file, encoding: .utf8) == "{ broken")
        #expect(throws: Scope.FirstScopeError.noFolder) {
            try Scope.writeFirst(configDirs: [], to: home.url.appendingPathComponent("other/scope.json"))
        }
    }
}
