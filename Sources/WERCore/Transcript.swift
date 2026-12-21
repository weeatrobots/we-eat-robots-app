import Foundation

/// Metadata from one transcript record. Message content is parsed by JSONSerialization
/// and dropped with the dictionary; none of it is kept.
public struct TranscriptRecord: Sendable, Equatable {
    public let type: String?
    public let uuid: String?
    public let timestamp: String?
    public let originKind: String?
    public let turnOrigin: String?
    public let isMeta: Bool
    public let title: (kind: String, value: String)?
    public let branch: String?
    public let promptId: String?
    /// Where the prompt was typed (`desktop_app`, `ios`), when the record says.
    public let clientPlatform: String?
    /// How a typed prompt reached the session (`typed`, `queued`, ...), when the record says.
    public let promptSource: String?

    public static func == (a: TranscriptRecord, b: TranscriptRecord) -> Bool {
        a.uuid == b.uuid && a.type == b.type && a.timestamp == b.timestamp
    }

    /// A person typed it: a user record whose origin kind is human.
    public var isHumanPrompt: Bool { type == "user" && originKind == "human" }

    /// A background task's completion notice, which also fires `UserPromptSubmit`.
    public var isTaskNotice: Bool { type == "user" && originKind == "task-notification" }

    /// How a typed prompt arrived, where that changes whose turn it is judged to be:
    /// `remote` from a client that is not this Mac (the phone), `queued` when it was
    /// typed while the agent was busy and delivered later.
    public var via: String? {
        if let p = clientPlatform, p != "desktop_app" { return "remote" }
        return promptSource == "queued" ? "queued" : nil
    }

    /// A headless prompt: `turnOrigin` sdk and no origin.
    public var isHeadlessPrompt: Bool { type == "user" && turnOrigin == "sdk" && originKind == nil && !isMeta }

    init(_ obj: [String: Any]) {
        type = obj["type"] as? String
        uuid = obj["uuid"] as? String
        timestamp = obj["timestamp"] as? String
        originKind = (obj["origin"] as? [String: Any])?["kind"] as? String
        turnOrigin = obj["turnOrigin"] as? String
        isMeta = (obj["isMeta"] as? Bool) ?? false
        branch = obj["gitBranch"] as? String
        promptId = obj["promptId"] as? String
        clientPlatform = obj["clientPlatform"] as? String
        promptSource = obj["promptSource"] as? String
        switch type {
        case "custom-title":
            title = (obj["customTitle"] as? String ?? obj["title"] as? String).map { ("custom-title", $0) }
        case "ai-title":
            title = (obj["aiTitle"] as? String ?? obj["title"] as? String).map { ("ai-title", $0) }
        default:
            title = nil
        }
    }
}

/// Reads transcripts under the allowed config folders' `projects/`. It never lists a
/// folder: a transcript is opened only at `<projects>/<folder>/<session>.jsonl` for a
/// folder name derived from a scope-checked working or project directory of that
/// session (`trustedFolders`), and the folder name must not collide with a denied
/// folder's encoding. Each record's `cwd` is checked again before anything is taken.
public struct TranscriptReader: Sendable {
    public let scope: Scope
    /// Called with each path just before it is opened; tests use it to prove what was read.
    public var onOpen: (@Sendable (String) -> Void)?

    public init(scope: Scope) { self.scope = scope }

    var projectRoots: [URL] {
        var seen = Set<String>()
        return scope.configDirs.compactMap { dir in
            let root = URL(fileURLWithPath: (dir as NSString).expandingTildeInPath).appendingPathComponent("projects")
            let key = Scope.canonical(root.path)
            return seen.insert(key).inserted ? root : nil
        }
    }

    public struct Located {
        public let files: [URL]
        /// Folder names refused because they collide with a denied folder's encoding.
        public let refusedFolders: [String]
    }

    public func locate(_ sessionId: String, trustedFolders: Set<String>) -> Located {
        var files: [URL] = []
        var refused: [String] = []
        for folder in trustedFolders.sorted() {
            guard scope.allowsProjectFolder(folder) else { refused.append(folder); continue }
            for root in projectRoots {
                let url = root.appendingPathComponent(folder).appendingPathComponent(sessionId + ".jsonl")
                if FileManager.default.fileExists(atPath: url.path), scope.allowsTranscript(url.path) { files.append(url) }
            }
        }
        return Located(files: files, refusedFolders: refused)
    }

    public struct ReadResult {
        public let records: [TranscriptRecord]
        public let nextOffset: UInt64
        /// A record's working directory is in a denied folder: nothing from the file is
        /// returned, and the session is out of scope.
        public let deniedCwd: Bool
    }

    /// Records appended since `offset`, up to the last complete line, and the new offset.
    public func read(_ url: URL, from offset: UInt64) throws -> ReadResult {
        guard scope.allowsTranscript(url.path) else { return ReadResult(records: [], nextOffset: offset, deniedCwd: true) }
        onOpen?(url.path)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: offset)
        let data = try handle.readToEnd() ?? Data()
        guard let lastNewline = data.lastIndex(of: 0x0A) else { return ReadResult(records: [], nextOffset: offset, deniedCwd: false) }
        var records: [TranscriptRecord] = []
        for line in data[data.startIndex...lastNewline].split(separator: 0x0A) where !line.isEmpty {
            if let obj = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any] {
                if let cwd = obj["cwd"] as? String, scope.isDenied(cwd) {
                    return ReadResult(records: [], nextOffset: offset, deniedCwd: true)
                }
                records.append(TranscriptRecord(obj))
            }
        }
        return ReadResult(records: records, nextOffset: offset + UInt64(lastNewline - data.startIndex + 1), deniedCwd: false)
    }

    /// File creation time, the evidence of which session a shared record started in.
    public static func birth(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.creationDate] as? Date
    }
}
