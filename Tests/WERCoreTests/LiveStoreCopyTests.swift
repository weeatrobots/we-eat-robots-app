import Foundation
import Testing
@testable import WERCore

/// The schema 6 migration on a copy of a real store, and the way back. It runs only
/// when `WER_STORE_COPY` names a throwaway folder that holds `store.sqlite` (a copy,
/// never the live file) and, beside it, `pristine.sqlite` (the same copy, untouched)
/// and the latest released Day's export as `export.json`:
///
///     WER_STORE_COPY=/path/to/folder swift test --filter LiveStoreCopy
struct LiveStoreCopy {
    static var folder: URL? {
        ProcessInfo.processInfo.environment["WER_STORE_COPY"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
    }

    func counts(_ store: Store) throws -> [String: Int] {
        var out: [String: Int] = [:]
        for r in try store.rows("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name") {
            guard let t = r["name"] as? String else { continue }
            out[t] = try store.rows("SELECT count(*) AS n FROM \"\(t)\"").first?["n"] as? Int ?? -1
        }
        return out
    }

    @Test(.enabled(if: LiveStoreCopy.folder != nil))
    func theMigrationKeepsReleasedDaysAndTheBackupRestoresTheStore() throws {
        let dir = try #require(Self.folder)
        let url = dir.appendingPathComponent("store.sqlite")
        let before = try counts(try Store(url: dir.appendingPathComponent("pristine.sqlite"), readOnly: true))

        // Migrate: the copy is backed up first, then gains the task tables.
        let store = try Store(url: url)
        #expect((try store.rows("PRAGMA user_version")).first?["user_version"] as? Int == Store.schemaVersion)
        let backups = try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("backups").path)
            .filter { $0.hasPrefix("store-schema5-") }
        #expect(backups.count == 1)
        let book = try DayBook(store: store, paths: Paths(base: dir), now: Date())

        // A released Day computes to the numbers its export holds.
        let export = try JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("export.json"))) as? [String: Any]
        let dayId = try #require((export?["day"] as? [String: Any])?["id"] as? String)
        let released = try #require(try book.day(id: dayId))
        #expect(released.policy.attribution == .focus)
        let ledger = try book.ledger(released, now: released.releasedAt ?? released.releaseAt)
        for line in export?["lines"] as? [[String: Any]] ?? [] {
            let id = line["id"] as? String ?? "?"
            let stored = (line["active_s"] as? NSNumber)?.doubleValue ?? -1
            let now = ledger.lines.first { DayExport.shortId($0.id) == id }?.activeS ?? -2
            #expect(abs(stored - now) <= 1, "line \(id) of \(dayId): export \(stored), computed \(now)")
        }

        // The open Day has tasks and reads under the interval-first rule.
        if let open = try book.currentDay() {
            #expect(open.policy.attribution == .intervalFirst)
            let untasked = try store.rows("""
                SELECT count(*) AS n FROM line WHERE day_id = ? AND task_id IS NULL AND name_source IN ('typed', 'manual', 'session')
                """, [.text(open.id)]).first?["n"] as? Int
            #expect(untasked == 0)
            let flow = try #require(try book.strip(now: Date()).flow)
            print("open Day \(open.id): \(flow.tasks.count) tasks, \(flow.idle.count) open sessions with no prompt today")
            for t in flow.tasks {
                print("  \(t.id) \(t.kind) \(t.done ? "done" : "open") \(Int(t.totalS))s \(t.members.count) session(s)  \(t.name)")
            }
            for iv in try book.intervals(day: open.id) {
                let l = try book.ledger(open, now: Date())
                let span = Span(iv.start, iv.end ?? Date().timeIntervalSince1970)
                let onTask = SpanSet(l.intervals.filter { $0.line == iv.line }.map { Span($0.start, $0.end) }).clipped(to: span).total
                var others: [String: Double] = [:]
                for x in l.intervals where x.line != iv.line {
                    let within = SpanSet([Span(x.start, x.end)]).clipped(to: span).total
                    if within > 0 { others[DayExport.shortId(x.line), default: 0] += within }
                }
                let lanes = others.sorted { $0.key < $1.key }.map { "\($0.key) \(Int($0.value))s" }.joined(separator: ", ")
                print("  interval \(iv.id) \(iv.mode.rawValue) \(Int(span.length))s: \(Int(onTask))s on its task" + (lanes.isEmpty ? "" : "; \(lanes)"))
            }
        }

        // The way back: the backup is the store as it was.
        let copy = try Store(url: dir.appendingPathComponent("backups").appendingPathComponent(backups[0]), readOnly: true)
        #expect((try copy.rows("PRAGMA user_version")).first?["user_version"] as? Int == 5)
        #expect(try copy.rows("PRAGMA integrity_check").first?["integrity_check"] as? String == "ok")
        #expect(try counts(copy) == before)
        #expect(try copy.rows("SELECT name FROM sqlite_master WHERE name IN ('task', 'task_source')").isEmpty)
    }

    /// Sessions first on the same kind of copy: the stack of earlier Days, read again
    /// from what the hosts hold now (the desktop app's archive marks, Codex's archive
    /// times, the registry's process ends). It prints each Day's figures for the build's
    /// report and checks that they hang together. Ids, times, and flags only.
    ///
    /// `WER_STACK_DAYS` names the Days to read, comma-separated; the default pair is a
    /// placeholder.
    ///
    ///     WER_STORE_COPY=/path/to/folder WER_STACK_DAYS=<day>,<day> swift test --filter theStackOfEarlierDays
    @Test(.enabled(if: LiveStoreCopy.folder != nil))
    func theStackOfEarlierDaysReadsFromTheHostsRecords() throws {
        let dir = try #require(Self.folder)
        let store = try Store(url: dir.appendingPathComponent("store.sqlite"))
        #expect((try store.rows("PRAGMA user_version")).first?["user_version"] as? Int == Store.schemaVersion)
        let book = try DayBook(store: store, paths: Paths(base: dir), now: Date())
        let hosts = DayBook.HostCloses(desktop: DesktopChats().archive(), codex: CodexSource().archived())
        let days = (ProcessInfo.processInfo.environment["WER_STACK_DAYS"] ?? "2026-10-03,2026-10-04").split(separator: ",").map(String.init)
        for id in days {
            let d = try #require(try book.day(id: id))
            let end = (d.releasedAt ?? d.releaseAt).timeIntervalSince1970
            let before = try book.ledger(d, now: Date(timeIntervalSince1970: end)).lines.map { [$0.id: $0.activeS.rounded()] }
            try book.detectCloses(in: d, until: end, hosts: hosts)
            let l = try book.ledger(d, now: Date(timeIntervalSince1970: end))
            // Closes change no line's time.
            #expect(l.lines.map { [$0.id: $0.activeS.rounded()] } == before)
            let units = try book.listedUnits(d, ledger: l, until: end)
            let stack = DayBook.stack(units, until: end)
            let sessions = units.flatMap(\.sessions)
            let how = try store.rows("SELECT how, count(*) AS n FROM session_close WHERE day_id = ? GROUP BY how ORDER BY how", [.text(id)])
                .map { "\($0["how"] ?? "") \($0["n"] ?? "")" }.joined(separator: ", ")
            let f = DateFormatter()
            f.dateFormat = "HH:mm"
            f.timeZone = d.tz
            print("stack \(id): \(sessions.count) sessions in \(units.count) rows; \(sessions.filter { $0.closedAt != nil }.count) sessions closed (\(how)); "
                  + "rows open at the end \(stack.open), closed \(stack.closed), most \(stack.peak)"
                  + (stack.peakAt.map { " at " + f.string(from: Date(timeIntervalSince1970: $0)) } ?? ""))
            #expect(stack.started == units.count && stack.open + stack.closed == stack.started)
            #expect(stack.peak >= stack.open && stack.steps.map(\.at) == stack.steps.map(\.at).sorted())
            #expect(stack.steps.allSatisfy { $0.open >= 0 && $0.open <= stack.started })
        }
    }
}
