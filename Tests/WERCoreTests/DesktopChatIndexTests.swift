import Foundation
import Testing
@testable import WERCore

// Backlog 187: the chat files are looked at again only after a change in their folder.

private struct Folder {
    let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("index-\(UUID().uuidString.prefix(8))")
    var chats: URL { root.appendingPathComponent("account/org") }

    init() throws { try FileManager.default.createDirectory(at: chats, withIntermediateDirectories: true) }
    func remove() { try? FileManager.default.removeItem(at: root) }

    /// Writes a chat's file, dated `age` seconds from now so each write has its own date.
    func write(_ n: String, title: String, archived: Bool = false, shownAt: Int = 1_000, age: TimeInterval = 0, tail: String = "") throws {
        let url = chats.appendingPathComponent("local_\(n).json")
        let text = #"{"sessionId":"local_\#(n)","cliSessionId":"sess-\#(n)","lastFocusedAt":\#(shownAt),"isArchived":\#(archived),"title":"\#(title)"\#(tail)}"#
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(age)], ofItemAtPath: url.path)
    }
}

/// What a watch would say, and the time, set by hand.
private final class Hand {
    var changed = false
    var time = 100.0
    func take() -> Bool { defer { changed = false }; return changed }
}

struct DesktopChatIndexTests {
    /// Names, closes, the chat in front, and a parent all come from one pass, and no
    /// call after it reads a file's date until something changes.
    @Test func onePassServesEveryReaderUntilAChange() throws {
        let f = try Folder()
        defer { f.remove() }
        try f.write("1", title: "Desk", shownAt: 2_000)
        try f.write("2", title: "Build", tail: #","spawnedFrom":{"sessionId":"local_1"}"#)
        let hand = Hand()
        let index = DesktopChatIndex(root: f.root, changed: hand.take, uptime: { hand.time })
        let chats = DesktopChats(index: index), front = DesktopShown(index: index)
        for _ in 0..<5 {
            #expect(chats.titles() == ["sess-1": "Desk", "sess-2": "Build"])
            #expect(chats.archive().count == 2 && chats.parent(of: "sess-2") == "sess-1")
            #expect(front.shown()?.session == "sess-1")
            hand.time += 5
        }
        #expect(index.passes == 1)

        // A new name, a close, a click into the other chat, and a new chat, in one change.
        try f.write("1", title: "Desk two", archived: true, shownAt: 2_000, age: 5)
        try f.write("2", title: "Build", shownAt: 3_000, age: 5)
        try f.write("3", title: "New")
        hand.changed = true
        #expect(chats.titles() == ["sess-1": "Desk two", "sess-2": "Build", "sess-3": "New"])
        #expect(chats.archive()["sess-1"]?.archived == true && front.shown()?.session == "sess-2")
        #expect(index.passes == 2)

        // A deleted chat leaves.
        try FileManager.default.removeItem(at: f.chats.appendingPathComponent("local_2.json"))
        hand.changed = true
        #expect(chats.titles().count == 2 && front.shown()?.session == "sess-1")
    }

    /// A change the watch missed is seen within a minute.
    @Test func aMissedChangeIsSeenByTheFullPass() throws {
        let f = try Folder()
        defer { f.remove() }
        try f.write("1", title: "Desk")
        let hand = Hand()
        let index = DesktopChatIndex(root: f.root, changed: hand.take, uptime: { hand.time })
        let chats = DesktopChats(index: index)
        #expect(chats.titles() == ["sess-1": "Desk"])
        try f.write("1", title: "Desk two", age: 5)
        hand.time += DesktopChatIndex.fullPassSeconds - 1
        #expect(chats.titles() == ["sess-1": "Desk"])
        hand.time += 1
        #expect(chats.titles() == ["sess-1": "Desk two"])
    }

    /// The real watch: quiet while nothing happens, and a write, a delete, and a folder
    /// that comes later are all told.
    @Test func theWatchTellsAChangeAndOtherwiseStaysQuiet() async throws {
        let f = try Folder()
        defer { f.remove() }
        try f.write("1", title: "Desk")
        let index = DesktopChatIndex.watched(root: f.root)
        let chats = DesktopChats(index: index)
        func become(_ want: [String: String]) async throws -> Bool {
            for _ in 0..<200 {
                if chats.titles() == want { return true }
                try await Task.sleep(for: .milliseconds(50))
            }
            return false
        }
        #expect(chats.titles() == ["sess-1": "Desk"])
        // Events of the folder's own making may still be on their way; then it is quiet.
        try await Task.sleep(for: .seconds(1))
        _ = chats.titles()
        let settled = index.passes
        for _ in 0..<20 { _ = chats.titles() }
        #expect(index.passes == settled)

        try f.write("1", title: "Desk two", age: 5)
        #expect(try await become(["sess-1": "Desk two"]))
        try FileManager.default.removeItem(at: f.chats.appendingPathComponent("local_1.json"))
        #expect(try await become([:]))

        // The whole folder goes and comes back.
        try FileManager.default.removeItem(at: f.root)
        try await Task.sleep(for: .milliseconds(500))
        #expect(chats.titles().isEmpty)
        try FileManager.default.createDirectory(at: f.chats, withIntermediateDirectories: true)
        try f.write("2", title: "Back")
        #expect(try await become(["sess-2": "Back"]))
    }
}
