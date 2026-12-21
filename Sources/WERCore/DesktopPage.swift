import Foundation

/// The page the Claude desktop app's window shows, from the window itself: the page's
/// address and the window's title, read through Accessibility by the collector
/// (backlog 181). A Code chat leaves a file and fires hooks on this Mac; a thread in a
/// project runs in the cloud and leaves neither, so the page is the only local sign
/// that a project is in front.
///
/// Only the address's path and the title are read. No text of the page is taken.
public struct DesktopPage: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// A Code chat, by the app's id for it (`local_…`).
        case chat(local: String)
        /// A project, by its id in the address.
        case project(id: String)
        /// Any other page: settings, a new chat, a plain conversation.
        case other
    }

    public let kind: Kind
    /// The window's title without the app's name; nil when it holds nothing else.
    public let name: String?

    /// The `tool` of a project's session row, and its `entrypoint`.
    public static let tool = "claude_project"
    public static let entrypoint = "claude-project"
    static let sessionPrefix = "claude-project:"

    /// The session id a project is stored under.
    public static func session(project id: String) -> String { sessionPrefix + id }
    public static func isProject(session id: String) -> Bool { id.hasPrefix(sessionPrefix) }

    /// The path part that comes before a project's id in an address
    /// (`/epitaxy/project/chan_…`, seen on 18 December 2026). The thread open in the
    /// project is in the query and is not read.
    static let projectMarks: Set<String> = ["project"]

    public init(url: String, windowTitle: String) {
        name = DesktopPage.name(windowTitle)
        let parts = (URLComponents(string: url)?.path ?? "").split(separator: "/").map(String.init)
        if let local = parts.first(where: { $0.hasPrefix("local_") }) {
            kind = .chat(local: local)
        } else if let i = parts.firstIndex(where: { DesktopPage.projectMarks.contains($0) }), i + 1 < parts.count {
            kind = .project(id: parts[i + 1])
        } else {
            kind = .other
        }
    }

    /// The window title without the app's name at its end.
    static func name(_ title: String) -> String? {
        var t = title.trimmingCharacters(in: .whitespaces)
        for end in [" — Claude", " – Claude", " - Claude"] where t.hasSuffix(end) { t.removeLast(end.count) }
        t = t.trimmingCharacters(in: .whitespaces)
        return t.isEmpty || t == "Claude" ? nil : t
    }
}
