import Foundation

/// The Day as JSON: its frozen policy, lines with names and totals, sessions, active
/// intervals with bundle id and how each was resolved, switches, stretches,
/// excursions, presence, and the checks. Metadata only: no prompt or tool content,
/// window titles or key codes. Line ids print as `L<n>`.
public enum DayExport {
    /// 2 adds runs, breaks, the stop (with its unlocks' provenance), answers to the lock's
    /// question, goals, meetings, corrections and reviews.
    public static let format = 2

    static func iso(_ t: Double) -> String { Clock.iso(Date(timeIntervalSince1970: t)) }

    static func short(_ id: String?) -> Any { id.map(shortId) ?? NSNull() }

    /// `2026-10-03/L3` as `L3`.
    public static func shortId(_ id: String) -> String { String(id.split(separator: "/").last ?? Substring(id)) }

    public static func build(_ book: DayBook, _ d: DayBook.DayRow, now: Date = Date()) throws -> [String: Any] {
        let l = try book.ledger(d, now: now)
        let runs = try book.runs(d, ledger: l, now: now)
        func json<T: Encodable>(_ v: T) throws -> Any { try JSONSerialization.jsonObject(with: JSONEncoder().encode(v)) }
        let pending = try book.pendingPrompts(day: d.id)
        let store = book.store
        let sessionIds = Set(l.lines.flatMap(\.sessions))
        var sessions: [[String: Any]] = []
        for sid in sessionIds.sorted() {
            let s = try store.rows("SELECT id, config_dir, cwd, title, title_source, branch, entrypoint FROM session WHERE id = ?",
                                   [.text(sid)]).first ?? ["id": sid]
            let host = try store.rows("SELECT host_bundle FROM registry WHERE session_id = ? AND host_bundle IS NOT NULL ORDER BY seen_at DESC LIMIT 1",
                                      [.text(sid)]).first?["host_bundle"] as? String
            var row = s
            row["host_bundle_id"] = host.map { $0 as Any } ?? NSNull()
            sessions.append(row)
        }
        let names = try book.lineNames(day: d.id, ledger: l)
        func name(_ id: String) -> (String, String) { names[id] ?? ("untitled", "none") }
        let lines: [[String: Any]] = l.lines.map { x in
            let (n, src) = name(x.id)
            return ["id": short(x.id), "name": n, "name_source": src, "state": x.state, "merged_into": short(x.mergedInto),
                    "open_spans": x.openSpans.map { ["start": iso($0.start), "end": iso($0.end)] },
                    "sessions": x.sessions, "elapsed_s": x.elapsedS.rounded(), "active_s": x.activeS.rounded(),
                    "elapsed_s_alt": x.elapsedSAlt.rounded(), "active_s_alt": x.activeSAlt.rounded()]
        }
        var byResolution: [String: Double] = [:]
        for iv in l.intervals { byResolution[iv.resolution, default: 0] += iv.end - iv.start }
        let policy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(d.policy))
        return [
            "format": format,
            "day": ["id": d.id, "label": d.label, "tz": d.tz.identifier, "opened_at": Clock.iso(d.openedAt),
                    "opened_by": d.openedBy, "release_at": Clock.iso(d.releaseAt),
                    "released_at": d.releasedAt.map { Clock.iso($0) as Any } ?? NSNull(),
                    "computed_until": iso(l.window.end), "policy": policy],
            "lines": lines,
            "sessions": sessions,
            "intervals": l.intervals.map { ["line": short($0.line), "start": iso($0.start), "end": iso($0.end),
                                            "bundle_id": $0.bundleId.map { $0 as Any } ?? NSNull(), "resolution": $0.resolution,
                                            "reassigned_from": short($0.reassignedFrom)] },
            "switches": l.switches.map { ["at": iso($0.at), "from": short($0.from), "to": short($0.to), "cause": $0.cause] },
            "stretches": l.stretches.map { ["line": short($0.line), "start": iso($0.start), "end": iso($0.end),
                                            "active_s": $0.activeS.rounded(), "ended_by": $0.endedBy] },
            "excursions": l.excursions.map { ["from": short($0.from), "to": short($0.to), "start": iso($0.start),
                                              "end": iso($0.end), "active_s": $0.activeS.rounded()] },
            "presence": l.presence.map { ["state": $0.state, "reason": $0.reason.map { $0 as Any } ?? NSNull(), "start": iso($0.start),
                                          "end": iso($0.end)] },
            "totals": ["present_s": l.presentS.rounded(), "present_s_alt": l.presentSAlt.rounded(),
                       "active_s": l.lines.reduce(0) { $0 + $1.activeS }.rounded(),
                       "active_s_by_resolution": byResolution.mapValues { $0.rounded() }],
            "evidence": [
                "approximate_resolutions": [FocusResolution.latestPrompt, "unchanged_in_non_session_app",
                                            "unchanged_in_unattached_session"],
                "note": "latest_prompt infers the session in front from the latest human prompt in the frontmost host; "
                    + "sessions outside the personal scope are not seen, so their time falls to an in-scope session of the same host.",
                "remote": "not measured (spike 04 pending)",
                "manual_selection": "a line picked by hand in the strip or the CLI; it activates no tab or window",
            ],
            "runs": try json(runs.runs),
            "breaks": try json(book.breaks(day: d.id)),
            "stop": try json(book.stop(d, ledger: l, now: now)),
            // Answers to the lock's question: the gap's two check-ins, cause unknown.
            "lock_answers": try json(book.lockAnswers(day: d.id)),
            "goals": try book.goals(day: d.id).map { g -> [String: Any] in
                let line = l.lines.first { $0.id == g.line }
                let st = Goals.status(g, activeS: line?.activeS ?? l.lines.reduce(0) { $0 + $1.activeS },
                                      lineState: line?.state, stretches: l.stretches.filter { g.line == nil || $0.line == g.line })
                return ["line": short(g.line), "kind": g.kind.rawValue, "target_s": g.targetS, "set_at": iso(g.setAt),
                        "met": st.met.map { $0 as Any } ?? NSNull(), "progress_s": st.progressS.rounded()]
            },
            "meetings": l.meetings.map { m -> [String: Any] in
                ["line": short(m.line), "start": iso(m.start), "end": iso(m.end), "present_s": m.presentS.rounded(),
                 "active_s": m.activeS.rounded(), "attention": m.attention.map { $0 as Any } ?? NSNull(),
                 "switches": m.switches.map { ["to": short($0.to), "start": iso($0.start), "end": iso($0.end)] }]
            },
            "corrections": [
                "reassign": try store.rows("SELECT start_at, end_at, to_line, at FROM reassign WHERE day_id = ? ORDER BY seq",
                                           [.text(d.id)]).map { r -> [String: Any] in
                    ["start": r["start_at"] ?? NSNull(), "end": r["end_at"] ?? NSNull(),
                     "to": short(r["to_line"] as? String), "at": r["at"] ?? NSNull()] },
                "manual": try store.rows("SELECT line_id, name, kind, start_at, end_at FROM manual_block WHERE day_id = ? ORDER BY id",
                                         [.text(d.id)]).map { r -> [String: Any] in
                    ["line": short(r["line_id"] as? String), "name": r["name"] ?? "", "kind": r["kind"] ?? "",
                     "start": r["start_at"] ?? NSNull(), "end": r["end_at"] ?? NSNull()] },
            ],
            "reviews": try book.reviews(day: d.id).map { ["run": $0.key, "outcome": $0.value] }.sorted { ($0["run"] as! Int) < ($1["run"] as! Int) },
            // Late prompts whose line could not be decided without rewriting later actions.
            "pending_prompts": pending.map { ["session": $0.session, "at": $0.at] },
            "checks": ["overlapping_intervals": l.checks.overlappingIntervals,
                       "excluded_s_in_elapsed": l.checks.excludedSecondsInElapsed.rounded(),
                       "pending_prompts": pending.count],
        ]
    }

    /// Publishes a released Day's export once: written to a temporary file beside the
    /// target, then linked into place, which fails rather than replace an existing
    /// file. An existing file that is this Day's export (same Day id and release) is
    /// kept byte for byte and its receipt recorded, so a retry after a failed receipt
    /// succeeds; any other existing file is left untouched and reported.
    @discardableResult
    public static func write(_ book: DayBook, _ d: DayBook.DayRow, settings: Settings) throws -> URL {
        guard let released = d.releasedAt else { throw DayBook.BookError.export("Day \(d.id) is not released") }
        let fm = FileManager.default
        let dir = settings.exportDir ?? book.paths.exports
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = dir.appendingPathComponent("\(d.id).json")
        if fm.fileExists(atPath: url.path) {
            try validateExisting(url, day: d.id, released: released)
        } else {
            let data = try JSONSerialization.data(withJSONObject: try build(book, d), options: [.prettyPrinted, .sortedKeys])
            let tmp = dir.appendingPathComponent(".\(d.id).json.tmp-\(getpid())-\(UUID().uuidString.prefix(8))")
            guard fm.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
                throw DayBook.BookError.export("cannot write \(tmp.path)")
            }
            defer { unlink(tmp.path) }
            if link(tmp.path, url.path) != 0 {
                let err = String(cString: strerror(errno))
                if errno == EEXIST { try validateExisting(url, day: d.id, released: released) }
                else { throw DayBook.BookError.export("cannot publish \(url.path): \(err)") }
            }
        }
        try book.store.run("UPDATE day SET exported_at = coalesce(exported_at, ?), export_path = ? WHERE id = ?",
                           [.text(Clock.iso()), .text(url.path), .text(d.id)])
        return url
    }

    static func validateExisting(_ url: URL, day: String, released: Date) throws {
        let obj = (try? JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? [String: Any]
        let meta = obj?["day"] as? [String: Any]
        guard [1, format].contains(obj?["format"] as? Int ?? 0), meta?["id"] as? String == day,
              (meta?["released_at"] as? String).flatMap(Clock.parse) == released else {
            throw DayBook.BookError.export("\(url.path) exists and is not this Day's export; left untouched")
        }
    }

    /// Released Days whose export has no receipt yet, for the host to retry.
    public static func unexported(_ book: DayBook) throws -> [DayBook.DayRow] {
        try book.store.rows("SELECT * FROM day WHERE released_at IS NOT NULL AND exported_at IS NULL ORDER BY opened_at")
            .map(book.row)
    }
}
