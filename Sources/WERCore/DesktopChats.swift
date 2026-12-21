import Foundation

/// What the Claude desktop app's chat files say about closing and parents
/// (docs/plans/2026-11-20-sessions-first-proposal.md). They are the files `DesktopShown`
/// reads: `claude-code-sessions/<account>/<org>/local_<id>.json`.
///
/// - **Archived:** `isArchived` sits in a file's head with the chat's two ids, so the
///   head of every file is read, and read again only when the file changes.
/// - **Parent:** `spawnedFrom.sessionId` (a side session or a "btw" fork) and
///   `forkedFromSessionId` name the chat that started this one by its `local_` id, and
///   `lineageDetached` marks a chat the person took out of its family. These sit after
///   the chat's content, so one whole file is read, once, for the session asked about.
///
/// - **Name:** `title`, beside the archive mark, as the app's sidebar shows it.
///
/// Only these keys are read, and no prompt or reply is taken.
public final class DesktopChats {
    public struct Chat: Equatable, Sendable {
        /// The app's id for the chat (`local_…`).
        public let local: String
        /// The session id the registry knows; nil while the chat has none.
        public let session: String?
        public let archived: Bool
        /// The file's last write.
        public let written: Date
        public var title: String? = nil
    }

    struct Entry { let mtime: Date; let chat: Chat? }

    public let root: URL
    var cache: [String: Entry] = [:]
    /// Parents already looked up, by session id; an empty string is "none".
    var parents: [String: String] = [:]

    public init(root: URL = DesktopShown.defaultRoot) { self.root = root }

    /// Every chat's ids and archive mark, by file path.
    func scan() -> [String: Chat] {
        let fm = FileManager.default
        var seen = Set<String>()
        var out: [String: Chat] = [:]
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
                        entry = Entry(mtime: mtime, chat: DesktopChats.readHead(path, written: mtime))
                        cache[path] = entry
                    }
                    if let c = entry.chat { out[path] = c }
                }
            }
        }
        for gone in cache.keys where !seen.contains(gone) { cache[gone] = nil }
        return out
    }

    /// Each chat with a session id: whether it is archived, and its file's last write.
    public func archive() -> [String: (archived: Bool, written: Double)] {
        var out: [String: (archived: Bool, written: Double)] = [:]
        for c in scan().values {
            guard let s = c.session else { continue }
            // Two files for one session: the later write speaks.
            if let have = out[s], have.written >= c.written.timeIntervalSince1970 { continue }
            out[s] = (c.archived, c.written.timeIntervalSince1970)
        }
        return out
    }

    /// Each chat's name as the app shows it, by session id.
    public func titles() -> [String: String] {
        var out: [String: (title: String, written: Date)] = [:]
        for c in scan().values {
            guard let s = c.session, let t = c.title, (out[s]?.written ?? .distantPast) < c.written else { continue }
            out[s] = (t, c.written)
        }
        return out.mapValues(\.title)
    }

    /// The session that started `session`, by the id the registry knows; nil when the
    /// chat has no parent, was detached from it, or the parent has no session id.
    public func parent(of session: String) -> String? {
        if let hit = parents[session] { return hit.isEmpty ? nil : hit }
        let chats = scan()
        guard let path = chats.first(where: { $0.value.session == session })?.key else { return nil }
        var found = ""
        if let local = DesktopChats.readParent(path),
           let p = chats.values.first(where: { $0.local == local })?.session, p != session {
            found = p
        }
        parents[session] = found
        return found.isEmpty ? nil : found
    }

    /// The two ids and the archive mark from a file's head.
    static func readHead(_ path: String, written: Date) -> Chat? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        var head = Data()
        while head.count < DesktopShown.headLimit {
            guard let more = try? h.read(upToCount: DesktopShown.step), !more.isEmpty else { break }
            head.append(more)
            // One step more than the archive mark needs, so the name after it is whole.
            if let chat = parseHead(head, written: written) {
                if let more = try? h.read(upToCount: DesktopShown.step) { head.append(more) }
                return parseHead(head, written: written) ?? chat
            }
        }
        return nil
    }

    /// The first `sessionId`, `cliSessionId`, and `isArchived` in a head; the first of
    /// each is the top-level one. Nil until the archive mark is in the head.
    static func parseHead(_ head: Data, written: Date) -> Chat? {
        let text = String(decoding: head, as: UTF8.self)
        guard let local = DesktopShown.first(#""sessionId"\s*:\s*"(local_[0-9A-Za-z_-]+)""#, in: text),
              let archived = DesktopShown.first(#""isArchived"\s*:\s*(true|false)\s*[,}]"#, in: text) else { return nil }
        // The session id comes before the archive mark when the chat has one.
        let session = DesktopShown.first(#""cliSessionId"\s*:\s*"([0-9A-Za-z-]+)""#, in: text)
        var chat = Chat(local: local, session: session, archived: archived == "true", written: written)
        // The chat's own name is the first `title` after the mark, before anything nested.
        if let mark = text.range(of: "\"isArchived\""),
           let raw = DesktopShown.first(#"^[^{\[]{0,400}?"title"\s*:\s*("(?:[^"\\]|\\.)*")"#, in: String(text[mark.lowerBound...])),
           let name = try? JSONDecoder().decode(String.self, from: Data(raw.utf8)), !name.isEmpty { chat.title = name }
        return chat
    }

    /// The `local_` id of the chat that started the one in `path`, unless the person
    /// detached it. The whole file is parsed and only these three keys are read.
    static func readParent(_ path: String) -> String? {
        guard let data = FileManager.default.contents(atPath: path),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return parent(in: obj)
    }

    static func parent(in obj: [String: Any]) -> String? {
        if obj["lineageDetached"] as? Bool == true { return nil }
        if let from = (obj["spawnedFrom"] as? [String: Any])?["sessionId"] as? String, !from.isEmpty { return from }
        if let from = obj["forkedFromSessionId"] as? String, !from.isEmpty { return from }
        return nil
    }
}
