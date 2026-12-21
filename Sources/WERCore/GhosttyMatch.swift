import Foundation

/// Maps Ghostty's focused terminal to a session (spike 03): the terminal's title is the
/// conversation title behind Claude Code's status glyphs, matched against the titles of
/// the live sessions Ghostty hosts; the working directory breaks a tie when Ghostty
/// reports one. A map from terminal id to process id, set on the first unique match,
/// covers a tab with no title yet, a `/clear`, and two sessions with the same title.
/// The terminal's title is used here and never stored.
public struct GhosttyMatcher: Sendable {
    public struct Terminal: Sendable {
        public let id: String
        public let title: String
        public let workingDirectory: String?

        public init(id: String, title: String, workingDirectory: String?) {
            self.id = id; self.title = title; self.workingDirectory = workingDirectory
        }
    }

    public struct Candidate: Sendable {
        public let session: String
        public let pid: Int
        public let title: String?
        public let cwd: String?

        public init(session: String, pid: Int, title: String?, cwd: String?) {
            self.session = session; self.pid = pid; self.title = title; self.cwd = cwd
        }
    }

    /// Terminal id to the process id it was last uniquely matched to.
    public private(set) var map: [String: Int] = [:]

    public init() {}

    /// The title without leading status glyphs (`✳`, `🔔`, spinners) and spaces.
    public static func bareTitle(_ s: String) -> String {
        var scalars = Substring.UnicodeScalarView(s.unicodeScalars)
        while let c = scalars.first, !(CharacterSet.alphanumerics.contains(c) || c == "(" || c == "[" || c == "\"") {
            scalars.removeFirst()
        }
        return String(scalars).trimmingCharacters(in: .whitespaces)
    }

    /// The session in front, or nil when the terminal matches none.
    public mutating func match(_ t: Terminal, among candidates: [Candidate]) -> String? {
        let title = GhosttyMatcher.bareTitle(t.title)
        var hits = title.isEmpty ? [] : candidates.filter { $0.title == title }
        if hits.count > 1, let wd = t.workingDirectory, !wd.isEmpty {
            hits = hits.filter { $0.cwd.map { Scope.canonical($0) == Scope.canonical(wd) } ?? false }
        }
        if hits.count == 1 {
            map[t.id] = hits[0].pid
            return hits[0].session
        }
        if let pid = map[t.id], let c = candidates.first(where: { $0.pid == pid }) { return c.session }
        return nil
    }
}
