import CoreServices
import Foundation

/// One list of the Claude desktop app's chat files, for everything that reads them:
/// `DesktopShown` (the chat in front) and `DesktopChats` (names, closes, parents).
///
/// The folder holds a file for every chat ever made, and it is asked about every second
/// all day, so a pass over it runs only when there is a reason (backlog 187): the watch
/// saw a change in the folder, or the last pass is `fullPassSeconds` old, in case the
/// watch missed one. Without a watch every call is a pass. A pass takes the files' dates
/// in bulk and reads a file's head again only when its date changed.
public final class DesktopChatIndex {
    struct File {
        let mtime: Date
        let shown: DesktopShown.Chat?
        let chat: DesktopChats.Chat?
    }

    /// The longest a change the watch missed goes unseen.
    static let fullPassSeconds: TimeInterval = 60

    public let root: URL
    /// Whether the folder may have changed since the last call; nil is no watch.
    let changed: (() -> Bool)?
    /// Seconds on a clock that only runs forward; tests replace it.
    let uptime: () -> TimeInterval
    var known: [String: File] = [:]
    var passedAt: TimeInterval?
    /// How many times the folder was listed and its dates read.
    private(set) var passes = 0

    init(root: URL, changed: (() -> Bool)?, uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.root = root
        self.changed = changed
        self.uptime = uptime
    }

    /// An index that looks at every file on each call.
    public convenience init(root: URL = DesktopShown.defaultRoot) { self.init(root: root, changed: nil) }

    /// An index that looks again only after a change in the folder.
    public static func watched(root: URL = DesktopShown.defaultRoot) -> DesktopChatIndex {
        let watch = FolderWatch(root)
        return DesktopChatIndex(root: root, changed: { watch.takeChange() })
    }

    /// Every chat file by path, as of the last change.
    func files() -> [String: File] {
        // Taken before the pass, so a change made during it brings the next one.
        let changed = self.changed?() ?? true
        let now = uptime()
        if !changed, let at = passedAt, now - at < Self.fullPassSeconds { return known }
        // A folder that could not be listed is tried again on the next call.
        passedAt = pass() ? now : nil
        return known
    }

    /// Lists the folder and reads what changed; false when a folder in it could not be listed.
    private func pass() -> Bool {
        passes += 1
        var found: [String: File] = [:]
        var whole = true
        func list(_ folder: URL, _ keys: [URLResourceKey]) -> [URL] {
            do { return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys) } catch {
                whole = false
                return []
            }
        }
        func folders(in folder: URL) -> [URL] {
            // A link to a folder counts, as it does for a listing by path.
            list(folder, [.isDirectoryKey]).filter {
                (try? $0.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            }
        }
        for org in folders(in: root).flatMap(folders(in:)) {
            for file in list(org, [.contentModificationDateKey])
            where file.lastPathComponent.hasPrefix("local_") && file.pathExtension == "json" {
                guard let mtime = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { continue }
                let path = file.path
                if let have = known[path], have.mtime == mtime {
                    found[path] = have
                } else {
                    found[path] = File(mtime: mtime, shown: DesktopShown.read(path), chat: DesktopChats.readHead(path, written: mtime))
                }
            }
        }
        known = found
        return whole
    }
}

/// Says whether anything under a folder changed since it was last asked, from the
/// system's file events: no file is opened and no name is kept.
final class FolderWatch {
    /// What the event stream, on its own queue, tells the asker.
    private final class Signal: @unchecked Sendable {
        private let lock = NSLock()
        private var changed = false, moved = false

        func note(moved: Bool) { lock.withLock { changed = true; self.moved = self.moved || moved } }
        func take() -> (changed: Bool, moved: Bool) {
            lock.withLock {
                defer { changed = false; moved = false }
                return (changed, moved)
            }
        }
    }

    /// Events that come close together arrive as one; the first is told at once.
    private static let latency: CFTimeInterval = 0.2

    private let folder: URL
    private let signal = Signal()
    private let queue = DispatchQueue(label: "wer.folder-watch", qos: .utility)
    private var stream: FSEventStreamRef?

    init(_ folder: URL) { self.folder = folder }
    deinit { stop() }

    /// True when something changed since the last call, and as long as nothing can be
    /// watched: the folder is not there yet, was moved away, or the system refused.
    func takeChange() -> Bool {
        let seen = signal.take()
        if seen.moved { stop() }
        if stream == nil {
            start()
            return true
        }
        return seen.changed
    }

    private func start() {
        // Events carry real paths, so the watch is set on one.
        guard let real = realpath(folder.path, nil) else { return }
        defer { free(real) }
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(signal).toOpaque(),
            retain: { info in info.map { UnsafeRawPointer(Unmanaged<Signal>.fromOpaque($0).retain().toOpaque()) } },
            release: { info in if let info { Unmanaged<Signal>.fromOpaque(info).release() } },
            copyDescription: nil)
        let told: FSEventStreamCallback = { _, info, count, _, flags, _ in
            guard let info else { return }
            let moved = (0..<count).contains { flags[$0] & UInt32(kFSEventStreamEventFlagRootChanged) != 0 }
            Unmanaged<Signal>.fromOpaque(info).takeUnretainedValue().note(moved: moved)
        }
        guard let made = FSEventStreamCreate(
            nil, told, &context, [String(cString: real)] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            Self.latency, UInt32(kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot)) else { return }
        FSEventStreamSetDispatchQueue(made, queue)
        guard FSEventStreamStart(made) else {
            FSEventStreamInvalidate(made)
            FSEventStreamRelease(made)
            return
        }
        stream = made
    }

    private func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }
}
