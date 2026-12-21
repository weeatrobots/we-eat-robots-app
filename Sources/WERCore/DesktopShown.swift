import Foundation

/// The chat the Claude desktop app shows (spike `docs/plans/2026-11-17-desktop-chat-in-front-spike.md`).
/// Each Code chat has a metadata file, `claude-code-sessions/<account>/<org>/local_<id>.json`
/// in the app's support folder, and the app writes the moment the chat was last shown
/// into it (`lastFocusedAt`, milliseconds) when a person clicks into the chat, prompt or
/// not. The chat with the latest moment is the one shown; its `cliSessionId` is the
/// session id the registry knows.
///
/// Only the head of each file is read, in small steps, until both keys are found: the
/// app writes the ids, folders and times first, and a chat's content (side-session
/// notes, tool lists) after them. Only the two values are kept, and nothing of the
/// file is stored. A file is read again only when its modification time changes.
public final class DesktopShown {
    public static let bundleId = "com.anthropic.claudefordesktop"
    public static var defaultRoot: URL {
        URL(fileURLWithPath: ("~/Library/Application Support/Claude/claude-code-sessions" as NSString).expandingTildeInPath)
    }
    /// How far into a file the keys are looked for; the app writes them in its first
    /// kilobyte or so.
    static let headLimit = 16 * 1024
    static let step = 2 * 1024

    public struct Chat: Equatable, Sendable {
        public let session: String
        public let shownAt: Date
    }

    struct Entry { let mtime: Date; let chat: Chat? }

    public let root: URL
    var cache: [String: Entry] = [:]

    public init(root: URL = DesktopShown.defaultRoot) { self.root = root }

    /// The chat shown, or nil when no file names one (the folder is missing, or no chat
    /// was ever shown).
    public func shown() -> Chat? {
        let fm = FileManager.default
        var seen = Set<String>()
        var best: Chat?
        for account in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] {
            let a = root.appendingPathComponent(account)
            for org in (try? fm.contentsOfDirectory(atPath: a.path)) ?? [] {
                let o = a.appendingPathComponent(org)
                for name in (try? fm.contentsOfDirectory(atPath: o.path)) ?? []
                where name.hasPrefix("local_") && name.hasSuffix(".json") {
                    let path = o.appendingPathComponent(name).path
                    guard let mtime = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date else { continue }
                    seen.insert(path)
                    let entry: Entry
                    if let c = cache[path], c.mtime == mtime {
                        entry = c
                    } else {
                        entry = Entry(mtime: mtime, chat: DesktopShown.read(path))
                        cache[path] = entry
                    }
                    if let c = entry.chat, c.shownAt > (best?.shownAt ?? .distantPast) { best = c }
                }
            }
        }
        for gone in cache.keys where !seen.contains(gone) { cache[gone] = nil }
        return best
    }

    /// The session id and the moment shown from the head of one chat's file.
    static func read(_ path: String) -> Chat? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        var head = Data()
        while head.count < headLimit {
            guard let more = try? h.read(upToCount: step), !more.isEmpty else { break }
            head.append(more)
            switch parse(head) {
            case .shown(let chat): return chat
            case .never: return nil
            case .incomplete: continue
            }
        }
        return nil
    }

    enum Head: Equatable { case shown(Chat), never, incomplete }

    /// The first `cliSessionId` and `lastFocusedAt` in a file's head; the first of each
    /// is the top-level one, which the app writes before anything nested.
    static func parse(_ head: Data) -> Head {
        let text = String(decoding: head, as: UTF8.self)
        // A value counts only once its terminator is in the head, so a number cut at a
        // step's edge is never read short; `null` (never shown) gives no chat.
        guard let sid = first(#""cliSessionId"\s*:\s*"([0-9A-Za-z-]+)""#, in: text),
              let value = first(#""lastFocusedAt"\s*:\s*(null|[0-9]+)\s*[,}]"#, in: text) else { return .incomplete }
        guard let ms = Double(value) else { return .never }
        return .shown(Chat(session: sid, shownAt: Date(timeIntervalSince1970: ms / 1000)))
    }

    static func first(_ pattern: String, in text: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }
}
