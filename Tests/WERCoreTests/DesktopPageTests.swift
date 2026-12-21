import Foundation
import Testing
@testable import WERCore

private let claude = DesktopShown.bundleId
private func at(_ t: String) -> Date { Clock.parse("2026-10-03T\(t).000Z")! }

struct DesktopPageParse {
    /// The address says what the window shows; the title names it.
    @Test func anAddressIsAChatAProjectOrNeither() {
        let chat = DesktopPage(url: "https://claude.ai/epitaxy/local_00000000-0000", windowTitle: "WER app — Claude")
        #expect(chat.kind == .chat(local: "local_00000000-0000"))
        #expect(chat.name == "WER app")
        // The address as the app gives it, with a thread open in the project.
        let project = DesktopPage(url: "https://claude.ai/epitaxy/project/chan_EXAMPLE?thread=cmsg_EXAMPLE&overviewTab=threads",
                                  windowTitle: "Harbor Tides — Claude")
        #expect(project.kind == .project(id: "chan_EXAMPLE"))
        #expect(project.name == "Harbor Tides")
        #expect(DesktopPage(url: "https://claude.ai/settings/connectors", windowTitle: "Claude").kind == .other)
        #expect(DesktopPage(url: "https://claude.ai/settings", windowTitle: "Claude").name == nil)
        #expect(DesktopPage(url: "", windowTitle: "").kind == .other)
    }
}

struct DesktopPageFocus {
    func setup() throws -> (TestEnv, DayBook, DayRunner) {
        let env = try TestEnv()
        try env.store.run("""
            INSERT INTO session(id, config_dir, cwd, entrypoint, first_seen, provenance) VALUES ('A',?,?,'claude-desktop','x','registry')
            """, [.text(env.personal.path), .text(env.repo.path)])
        try env.store.run("INSERT INTO registry(pid, session_id, bridge, seen_at, host_bundle) VALUES (10,'A',0,'x',?)", [.text(claude)])
        let b = try DayBook(store: env.store, paths: env.paths, now: at("01:00:00"))
        b.timeZone = { TimeZone(identifier: "Asia/Bangkok")! }
        return (env, b, DayRunner(collector: env.collector, book: b))
    }

    func focusRows(_ env: TestEnv) throws -> [String] {
        try env.store.rows("SELECT at, session_id, resolution FROM focus ORDER BY id").map {
            "\(String(($0["at"] as? String ?? "").dropFirst(11).prefix(8))) \($0["session_id"] as? String ?? "-") \($0["resolution"] as? String ?? "")"
        }
    }

    /// A project in front is its own session, whatever chat the files name; a page that
    /// is no chat puts none in front; a chat's page leaves the files to speak.
    @Test func aProjectInFrontIsTheSessionInFront() throws {
        let (env, _, runner) = try setup()
        runner.desktopShown = { .init(session: "A", shownAt: at("02:00:00")) }
        var page: DesktopPage? = DesktopPage(url: "https://claude.ai/project/p1", windowTitle: "Harbor Tides — Claude")
        runner.desktopPage = { page }
        try runner.recordFocus(frontmost: claude, now: at("02:00:10"))
        page = DesktopPage(url: "https://claude.ai/settings", windowTitle: "Claude")
        try runner.recordFocus(frontmost: claude, now: at("02:00:20"))
        page = DesktopPage(url: "https://claude.ai/epitaxy/local_x", windowTitle: "A — Claude")
        try runner.recordFocus(frontmost: claude, now: at("02:00:30"))
        page = nil                                                          // no grant: as before
        try runner.recordFocus(frontmost: claude, now: at("02:00:40"))
        #expect(try focusRows(env) == [
            "02:00:10 claude-project:p1 desktop_shown",
            "02:00:20 - desktop_shown",
            "02:00:30 A desktop_shown",
        ])
        let s = try env.store.rows("SELECT title, title_source, tool, headless FROM session WHERE id = 'claude-project:p1'").first
        #expect(s?["title"] as? String == "Harbor Tides")
        #expect(s?["tool"] as? String == DesktopPage.tool)
        #expect(s?["headless"] as? Int == 0)
        // A rename in the app renames the session.
        page = DesktopPage(url: "https://claude.ai/project/p1", windowTitle: "Harbor Tides 2 — Claude")
        try runner.recordFocus(frontmost: claude, now: at("02:00:50"))
        #expect(try env.store.rows("SELECT title FROM session WHERE id = 'claude-project:p1'").first?["title"] as? String == "Harbor Tides 2")
    }

    /// Typing or dictating in a project for a visit's length puts it on the Day's list,
    /// from when the stay began; looking at it does not.
    @Test func workInAProjectPutsItOnTheList() throws {
        let (env, book, runner) = try setup()
        var page: DesktopPage? = DesktopPage(url: "https://claude.ai/project/p1", windowTitle: "Harbor Tides — Claude")
        runner.desktopPage = { page }
        func tick(_ t: String, key: Bool = false, mic: Bool = false) {
            let errors = runner.tick(.init(now: at(t), idleAny: 0, idleKey: key ? 0 : 60, locked: false, displayAsleep: false,
                                           frontmost: claude, micInUse: mic))
            #expect(errors.isEmpty, "\(errors)")
        }
        tick("02:00:00"); tick("02:00:12")                                   // looked at only
        #expect(env.count("SELECT count(*) FROM prompt") == 0)
        tick("02:00:13", key: true)
        #expect(env.count("SELECT count(*) FROM prompt WHERE session_id = 'claude-project:p1' AND actor = 'own'") == 1)
        tick("02:00:14", key: true); tick("02:00:20")
        #expect(env.count("SELECT count(*) FROM prompt") == 1)             // one per stay
        let line = try env.store.rows("SELECT id, name, name_session FROM line").first
        #expect(line?["name_session"] as? String == "claude-project:p1")
        let d = try #require(try book.currentDay())
        #expect(try env.store.rows("SELECT ts FROM prompt").first?["ts"] as? String == Clock.iso(at("02:00:00")))
        #expect(d.openedAt <= at("02:00:00"))
        // Away to a chat's page and back, dictating: a second stay, a second prompt.
        page = DesktopPage(url: "https://claude.ai/epitaxy/local_x", windowTitle: "A — Claude")
        tick("02:05:00")
        page = DesktopPage(url: "https://claude.ai/project/p1", windowTitle: "Harbor Tides — Claude")
        tick("02:06:00", mic: true); tick("02:06:11")
        #expect(env.count("SELECT count(*) FROM prompt") == 2)
        tick("02:10:00")
        let out = runner.command(["cmd": "day"], now: at("02:10:00"))
        let lines = out["lines"] as? [[String: Any]] ?? []
        #expect(lines.map { $0["name"] as? String } == ["Harbor Tides"])
        #expect(lines.first?["sessions"] as? [String] == ["claude-project:p1"])
        #expect((lines.first?["active_s"] as? Double ?? Double(lines.first?["active_s"] as? Int ?? 0)) > 200)
    }
}
