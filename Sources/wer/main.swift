import Foundation
import WERCore

/// `wer status [--json]`, `wer trails`, `wer line ...`, the interval
/// model's commands (`interval`, `presence`, `rest`, `meeting`, `flow`, `settings`) and
/// `wer day [<id>] [--json]`: ask the collector over its socket and fail loudly
/// when it is not running.

let args = Array(CommandLine.arguments.dropFirst())
let paths = Paths.fromEnvironment()

func usage() -> Never {
    FileHandle.standardError.write(Data("""
        usage: wer status [--json]
               wer trails
               wer line open <name> | done [<line>] | select <line> | rename <line> <name>
                             | merge <line> <into> | split <session>...
               wer task new <name> | new --session <chat id> | assign <session or its line> <task's line> [--folder]
                             | unassign <session> | merge <task's line> <into> | undo
               wer session close <line or session id>     (close a session or group; a later prompt opens it again)
               wer group add <session or its line> <onto line> | remove <session> | join <line> <onto line>
                              | rename <line> <name>            (sessions that count as one focus; `task undo` takes one back)
               wer offer dismiss                           (the cross on the offered interval)
               wer interval start <minutes> [--timebox] [--from <HH:MM or ISO>] [--line <line> | --session <id> | --task <name>]
                                                         (--timebox boxes it; --from starts it earlier; `start timebox|sprint <minutes>` still works)
               wer interval done | end | grace-now
               wer interval timebox <minutes from now> | timebox --target   (a running interval becomes a Timebox)
               wer interval sooner <minutes from now>                       (a running Timebox ends sooner)
               wer presence here <gap> | left <gap> <HH:MM[:SS] or ISO>
               wer rest take [--commit] | end [--way-out] | continue | keep
               wer meeting done                   (end the running meeting now)
               wer flow [opened] [--json]         (the moment, rest due and the running interval)
               wer settings get | set <key> <value>
               wer stop set [soft|hard|none] [HH:MM] | undo | unlock | cancel
                                                       (a confirmed hard stop only moves earlier; undo withdraws one confirmed
                                                        in the last 10 seconds; cancel drops a running unlock wait)
               wer stop more <minutes> | done | resume <minutes> | lock
                                                       (more time at a soft stop; stop for today; work some more; lock a hard stop now)
               wer goal set <line|day> beat|reach|focus <minutes> | clear <line|day>
               wer review keep|skip <run>
               wer block <from> <to> <line>       (move active time to a line; ISO instants or HH:MM)
               wer add --from <t> --to <t> --name <name> [--kind work|sports]
               wer import blocks <path> [--dry-run]
                                                       (the time-block ledger: meetings, sports, other; read, never written)
               wer day [<day id>] [--json]
               wer strip                          (the strip's state, JSON)
               wer version                        (the running collector: build, executable, pid, home)
               wer shutdown                       (stop the collector; hooks spool until the next one starts)
               wer usage [--days N] [--json] [--html <file>]
                                                       (the app's usage log, last N days, default 14; read from the files)
        Lines are named as status prints them (L1, L2, ...); sessions by an id prefix.

        """.utf8))
    exit(2)
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("wer: \(message)\n".utf8))
    exit(1)
}

func ask(_ request: [String: Any]) -> (Data, [String: Any]) {
    let line = (try? JSONSerialization.data(withJSONObject: request)) ?? Data()
    let reply: Data
    do {
        reply = try LocalSocket.request(paths.socket.path, line + Data("\n".utf8))
    } catch {
        fail("the collector is not running (\(error))")
    }
    guard let obj = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any] else {
        fail("unreadable reply from the collector")
    }
    if let err = obj["error"] as? String { fail(err) }
    return (reply, obj)
}

/// Seconds as `m:ss`.
func clock(_ s: Double) -> String { String(format: "%d:%02d", Int(s.rounded(.down)) / 60, Int(s.rounded(.down)) % 60) }

func minutes(_ v: Any?) -> String {
    let s = (v as? Double) ?? Double((v as? Int) ?? 0)
    return String(format: "%dh%02d", Int(s) / 3600, Int(s) % 3600 / 60)
}

guard let command = args.first else { usage() }
let json = args.contains("--json")
let rest = Array(args.dropFirst()).filter { $0 != "--json" }

switch command {
case "status", "trails":
    let (reply, obj) = ask(["cmd": command])
    if json || command == "trails" {
        FileHandle.standardOutput.write(reply)
        exit(0)
    }
    let collector = obj["collector"] as? [String: Any] ?? [:]
    let today = obj["today"] as? [String: Any] ?? [:]
    let prompts = today["human_prompts"] as? [String: Any] ?? [:]
    print("collector pid \(collector["pid"] ?? "?") since \(collector["started_at"] ?? "?"), spool backlog \(collector["spool_backlog"] ?? 0)")
    print("today: \(today["sessions"] ?? 0) sessions in \(today["trails"] ?? 0) trails; human prompts "
          + prompts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
    if let n = today["sessions_without_chain_evidence"] as? Int, n > 0 {
        print("  \(n) session(s) known only from the registry: prompts backfilled, no chain evidence")
    }
    let live = obj["live"] as? [[String: Any]] ?? []
    print("live sessions: \(live.count)")
    for s in live {
        let title = (s["title"] as? String) ?? ((s["cwd"] as? String).map { ($0 as NSString).lastPathComponent } ?? "?")
        let trail = (s["trail"] as? Int).map { "trail \($0)" } ?? "no trail today"
        let last = (s["last_human_at"] as? String) ?? "no human prompt"
        let evidence = (s["evidence"] as? String) == "registry_only" ? "  registry only, no chain evidence" : ""
        print("  pid \(s["pid"] ?? "?")  \(s["status"] ?? "?")\((s["bridge"] as? Int) == 1 ? " remote" : "")  \(title)  \(trail)  last human prompt \(last)\(evidence)")
    }
    let dropped = obj["dropped_sessions"] as? [[String: Any]] ?? []
    if !dropped.isEmpty {
        print("dropped by scope: " + dropped.map { "\($0["sessions"] ?? 0) session(s) \($0["reason"] ?? "?") via \($0["origin"] ?? "?")" }
            .joined(separator: "; "))
    }
    let day = obj["day"] as? [String: Any] ?? [:]
    if let err = day["error"] as? String {
        print("day: error: \(err)")
    } else if day["open"] as? Bool == true {
        let active = day["active"] as? String
        print("day \(day["id"] ?? "?") opened \(day["opened_at"] ?? "?"), releases \(day["release_at"] ?? "?"); "
              + "presence \(day["presence"] ?? "?"); active \(active ?? "none")")
        for l in day["lines"] as? [[String: Any]] ?? [] {
            let mark = (l["id"] as? String) == active ? "*" : " "
            print(" \(mark)\(l["id"] ?? "?")  \(l["state"] ?? "?")  elapsed \(minutes(l["elapsed_s"]))  active \(minutes(l["active_s"]))  \(l["name"] ?? "")")
        }
        if let n = day["pending_prompts"] as? Int, n > 0 { print("  \(n) prompt(s) pending reconciliation") }
    } else {
        print("day: none open")
    }
case "line":
    guard let action = rest.first else { usage() }
    var req: [String: Any] = ["cmd": "line", "action": action]
    let a = Array(rest.dropFirst())
    switch action {
    case "open":
        guard !a.isEmpty else { usage() }
        req["name"] = a.joined(separator: " ")
    case "done":
        if let l = a.first { req["line"] = l }
    case "select":
        guard a.count == 1 else { usage() }
        req["line"] = a[0]
    case "rename":
        guard a.count >= 2 else { usage() }
        req["line"] = a[0]
        req["name"] = a.dropFirst().joined(separator: " ")
    case "merge":
        guard a.count == 2 else { usage() }
        req["line"] = a[0]
        req["into"] = a[1]
    case "split":
        guard !a.isEmpty else { usage() }
        req["sessions"] = a
    default:
        usage()
    }
    let (reply, obj) = ask(req)
    if json { FileHandle.standardOutput.write(reply) } else {
        print(["line": obj["line"], "lines": obj["lines"]].compactMapValues { $0 }.map { "\($0.key) \($0.value)" }
            .joined(separator: " ").ifEmpty("ok"))
    }
case "strip", "version":
    let (reply, _) = ask(["cmd": command])
    FileHandle.standardOutput.write(reply)
case "shutdown":
    // Bound to the collector that answered `version`, so a collector that replaced it in
    // between refuses rather than stops.
    let (vdata, _) = ask(["cmd": "version"])
    guard let v = try? JSONDecoder().decode(CollectorVersion.self, from: vdata) else {
        fail("the collector does not report its identity; it predates `shutdown`")
    }
    _ = ask(["cmd": "shutdown", "expect": v.expectation])
    print("collector pid \(v.pid) stopped")
case "break":
    guard let action = rest.first, ["take", "end", "keep"].contains(action) else { usage() }
    let (reply, obj) = ask(["cmd": "break", "action": action, "confirm": rest.contains("--confirm")])
    if json { FileHandle.standardOutput.write(reply) } else if let b = obj["break"] as? [String: Any],
        let s = b["start"] as? Double, let e = b["planned_end"] as? Double {
        print("break until \(Date(timeIntervalSince1970: e).formatted(date: .omitted, time: .shortened)) (\(Int((e - s) / 60)) min)")
    } else { print("ok") }
case "interval":
    guard let action = rest.first else { usage() }
    var req: [String: Any] = ["cmd": "interval", "action": action == "grace-now" ? "grace_now" : action]
    if action == "start" {
        // One interval (backlog 119): a length, boxed with --timebox. The kind as a word
        // before the minutes is the older form and still works. The collector's `mode`
        // keeps its two values, so an interval with no box is stored as `sprint`.
        var i = 1
        var mode = "sprint"
        if rest.count > 1, ["timebox", "sprint"].contains(rest[1]) { mode = rest[1]; i = 2 }
        guard rest.count > i, let minutes = Double(rest[i]) else { usage() }
        i += 1
        req["minutes"] = minutes
        while i < rest.count {
            if rest[i] == "--timebox" { mode = "timebox"; i += 1; continue }
            if rest[i] == "--from" {
                guard i + 1 < rest.count else { usage() }
                req["from"] = rest[i + 1]; i += 2; continue
            }
            guard i + 1 < rest.count, ["--line", "--task", "--session"].contains(rest[i]) else { usage() }
            req[String(rest[i].dropFirst(2))] = rest[i] == "--task" ? rest[(i + 1)...].joined(separator: " ") : rest[i + 1]
            i = rest[i] == "--task" ? rest.count : i + 2
        }
        req["mode"] = mode
    } else if action == "timebox" || action == "sooner" {
        guard rest.count == 2 else { usage() }
        if action == "timebox", rest[1] == "--target" { req["target"] = true }
        else if let minutes = Double(rest[1]) { req["minutes"] = minutes } else { usage() }
    } else if !["done", "end", "grace-now"].contains(action) { usage() }
    let (reply, obj) = ask(req)
    if json { FileHandle.standardOutput.write(reply) } else if let planned = obj["planned_s"] as? Double {
        print("interval \(obj["interval"] ?? "?") is a Timebox of \(clock(planned))")
    } else if let id = obj["interval"] as? Int {
        print("interval \(id) started" + ((obj["line"] as? String).map { " on \($0)" } ?? ""))
    } else { print("ok") }
case "presence":
    guard rest.count >= 2, ["here", "left"].contains(rest[0]) else { usage() }
    var req: [String: Any] = ["cmd": "presence", "action": rest[0], "gap": rest[1]]
    if rest[0] == "left" {
        guard rest.count == 3 else { usage() }
        req["at"] = rest[2]
    }
    _ = ask(req)
    print("ok")
case "task":
    guard let action = rest.first, ["new", "assign", "unassign", "merge", "undo"].contains(action) else { usage() }
    var req: [String: Any] = ["cmd": "task", "action": action]
    let a = rest.dropFirst().filter { $0 != "--folder" }
    switch action {
    case "new":
        guard !a.isEmpty else { usage() }
        if a.first == "--session" {
            guard a.count == 2 else { usage() }
            req["session"] = a[a.startIndex + 1]
        } else {
            req["name"] = a.joined(separator: " ")
        }
    case "assign":
        guard a.count == 2 else { usage() }
        req["session"] = a[a.startIndex]
        req["line"] = a[a.startIndex + 1]
        req["folder"] = rest.contains("--folder")
    case "unassign":
        guard a.count == 1 else { usage() }
        req["session"] = a[a.startIndex]
    case "merge":
        guard a.count == 2 else { usage() }
        req["line"] = a[a.startIndex]
        req["into"] = a[a.startIndex + 1]
    default: break
    }
    _ = ask(req)
    print("ok")
case "session":
    guard rest.count == 2, rest[0] == "close" else { usage() }
    // `L3` names a row of the list; anything else is a session id or a start of one.
    let isLine = rest[1].range(of: #"^L[0-9]+$"#, options: .regularExpression) != nil
    _ = ask(["cmd": "session", "action": "close", isLine ? "line" : "session": rest[1]])
    print("ok")
case "group":
    guard let action = rest.first else { usage() }
    var req: [String: Any] = ["cmd": "group", "action": action]
    switch action {
    case "add":
        guard rest.count == 3 else { usage() }
        req["session"] = rest[1]; req["onto"] = rest[2]
    case "remove":
        guard rest.count == 2 else { usage() }
        req["session"] = rest[1]
    case "join":
        guard rest.count == 3 else { usage() }
        req["line"] = rest[1]; req["onto"] = rest[2]
    case "rename":
        guard rest.count >= 3 else { usage() }
        req["line"] = rest[1]; req["name"] = rest.dropFirst(2).joined(separator: " ")
    default: usage()
    }
    _ = ask(req)
    print("ok")
case "offer":
    guard rest == ["dismiss"] else { usage() }
    _ = ask(["cmd": "offer", "action": "dismiss"])
    print("ok")
case "rest":
    guard let action = rest.first, ["take", "end", "continue", "keep"].contains(action) else { usage() }
    let (reply, obj) = ask(["cmd": "rest", "action": action, "commit": rest.contains("--commit"), "way_out": rest.contains("--way-out")])
    if json { FileHandle.standardOutput.write(reply) } else if let b = obj["break"] as? [String: Any],
        let s = b["start"] as? Double, let e = b["planned_end"] as? Double {
        let kind = b["kind"] as? String ?? "?"
        print(e - s < 1 ? "\(kind) break, open-ended (nothing was due)"
              : "\(kind) break until \(Date(timeIntervalSince1970: e).formatted(date: .omitted, time: .standard)) (\(clock(e - s)))")
    } else { print("ok") }
case "meeting":
    guard rest == ["done"] else { usage() }
    _ = ask(["cmd": "meeting", "action": "done"])
    print("ok")
case "settings":
    guard let action = rest.first else { usage() }
    var req: [String: Any] = ["cmd": "settings", "action": action]
    if action == "set" {
        guard rest.count == 3 else { usage() }
        req["key"] = rest[1]
        let raw = rest[2]
        let value: Any = Double(raw) ?? (raw == "true" ? true as Any : raw == "false" ? false as Any : raw as Any)
        req["value"] = value
    } else if action != "get" { usage() }
    let (reply, obj) = ask(req)
    if json { FileHandle.standardOutput.write(reply) } else {
        for (k, v) in (obj["settings"] as? [String: Any] ?? [:]).sorted(by: { $0.key < $1.key }) {
            // JSON booleans arrive as numbers; print them as true and false.
            if let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() { print("\(k) = \(n.boolValue)") } else { print("\(k) = \(v)") }
        }
    }
case "flow":
    if rest.first == "opened" {
        _ = ask(["cmd": "flow", "action": "opened"])
        print("ok")
        break
    }
    guard rest.isEmpty else { usage() }
    let (reply, f) = ask(["cmd": "flow"])
    if json { FileHandle.standardOutput.write(reply); break }
    let r = f["rest"] as? [String: Any] ?? [:]
    let due = r["due_s"] as? Double ?? 0
    let time = { (v: Any?) in (v as? Double).map { Date(timeIntervalSince1970: $0).formatted(date: .omitted, time: .standard) } ?? "-" }
    print("moment \(f["moment"] ?? "?")" + ((f["moment"] as? String) == "home" ? " (\(f["home_variant"] ?? "?"))" : ""))
    print("rest due \(clock(due))" + ((r["strong"] as? Bool) == true ? ", strong" : ", strong at \(time(r["strong_at"]))"))
    if let iv = f["interval"] as? [String: Any], let start = iv["start"] as? Double, let planned = iv["planned_s"] as? Double {
        let now = Date().timeIntervalSince1970
        let task = [iv["emoji"] as? String, iv["name"] as? String].compactMap { $0 }.joined(separator: " ")
        let left = start + planned - now
        var line = "interval \(iv["id"] ?? "?") \(iv["mode"] ?? "?") \(Int(planned / 60)) min"
        line += task.isEmpty ? ", no task" : " on \(task)"
        line += ", started \(time(start)), " + (left >= 0 ? "\(clock(left)) left" : "\(clock(-left)) past")
        if let g = iv["grace_until"] as? Double { line += ", grace until \(time(g))" }
        print(line)
        print("  on task \(clock(iv["on_task_s"] as? Double ?? 0)), elsewhere \(clock(iv["elsewhere_s"] as? Double ?? 0))")
    }
    if let q = f["presence"] as? [String: Any] {
        print("presence question \(q["gap_id"] ?? "?"): no activity from \(time(q["from"])) to \(time(q["to"]))")
    }
    if let b = f["break_now"] as? [String: Any], let s = b["start"] as? Double, let e = b["planned_end"] as? Double {
        let left = e - Date().timeIntervalSince1970
        print("\(b["kind"] ?? "?") break since \(time(s))" + (e - s < 1 ? ", open-ended" : ", \(clock(max(0, left))) left")
              + ((b["end_ask"] as? Bool) == true ? ", asking to end" : ""))
    }
    let bots = f["bots"] as? [String: Any] ?? [:]
    print("bots running \(bots["running"] ?? 0), most at once today \(bots["peak_today"] ?? 0)")
case "stop":
    guard let action = rest.first else { usage() }
    var req: [String: Any] = ["cmd": "stop", "action": action]
    if action == "more" || action == "resume" {
        guard rest.count == 2, let minutes = Double(rest[1]) else { usage() }
        req["minutes"] = minutes
    } else {
        for a in rest.dropFirst() {
            if a == "soft" || a == "hard" || a == "none" { req["mode"] = a } else { req["finish"] = a }
        }
    }
    let (reply, obj) = ask(req)
    if json { FileHandle.standardOutput.write(reply) } else if let st = obj["stop"] as? [String: Any] {
        let fmt = { (v: Any?) in (v as? Double).map { Date(timeIntervalSince1970: $0).formatted(date: .omitted, time: .shortened) } ?? "-" }
        print("\(st["mode"] ?? "?") stop, finish \(fmt(st["finish"])), locked \(st["locked"] ?? false)"
              + ((st["pending"] as? [[String: Any]])?.first.map { ", waiting until \(fmt($0["applies_at"]))" } ?? ""))
    } else { print("ok") }
case "goal":
    guard rest.count >= 2, ["set", "clear"].contains(rest[0]) else { usage() }
    var req: [String: Any] = ["cmd": "goal", "action": rest[0]]
    if rest[1] != "day" { req["line"] = rest[1] }
    if rest[0] == "set" {
        guard rest.count == 4, let minutes = Double(rest[3]) else { usage() }
        req["kind"] = rest[2]
        req["minutes"] = minutes
    }
    _ = ask(req)
    print("ok")
case "review":
    guard rest.count == 2, let n = Int(rest[1]) else { usage() }
    _ = ask(["cmd": "review", "run": n, "outcome": rest[0] == "keep" ? "kept" : rest[0] == "skip" ? "skipped" : rest[0]])
    print("ok")
case "block":
    guard rest.count == 3 else { usage() }
    func instant(_ s: String) -> String {
        if Clock.parse(s) != nil { return s }
        let p = s.split(separator: ":").compactMap { Int($0) }
        guard p.count == 2, let d = Calendar.current.date(bySettingHour: p[0], minute: p[1], second: 0, of: Date()) else {
            fail("times are ISO instants or HH:MM, got \(s)")
        }
        return Clock.iso(d)
    }
    let (_, obj) = ask(["cmd": "block", "from": instant(rest[0]), "to": instant(rest[1]), "line": rest[2]])
    print("moved; the Day's active time stays \(minutes(obj["active_s"]))")
case "add":
    var req: [String: Any] = ["cmd": "add", "kind": "work"]
    var i = 0
    while i < rest.count {
        let k = rest[i]
        guard i + 1 < rest.count, ["--from", "--to", "--name", "--kind"].contains(k) else { usage() }
        req[String(k.dropFirst(2))] = rest[i + 1]
        i += 2
    }
    guard req["from"] != nil, req["to"] != nil, req["name"] != nil else { usage() }
    let (_, obj) = ask(req)
    print((obj["line"] as? String).map { "logged on \($0)" } ?? "logged as rest")
case "import":
    let dry = rest.contains("--dry-run")
    let words = rest.filter { $0 != "--dry-run" }
    guard words.count == 2, words[0] == "blocks" else { usage() }
    let rows: [[String: Any]]
    do {
        let data = try Data(contentsOf: URL(fileURLWithPath: words[1]))
        _ = try TimeBlock.parse(data)
        rows = ((try JSONSerialization.jsonObject(with: data)) as? [String: Any])?["blocks"] as? [[String: Any]] ?? []
    } catch {
        fail("\(words[1]): \(error)")
    }
    let (reply, obj) = ask(["cmd": "import", "what": "blocks", "blocks": rows, "dry_run": dry])
    if json { FileHandle.standardOutput.write(reply); exit(0) }
    if dry { print("dry run: nothing written") }
    for b in obj["blocks"] as? [[String: Any]] ?? [] {
        let day = (b["day"] as? String).map { " \($0)" } ?? ""
        print("\(b["action"] ?? "?")\(day)  \(b["id"] ?? "?")  \(b["detail"] ?? "")")
    }
case "day":
    var req: [String: Any] = ["cmd": "day"]
    if let id = rest.first { req["id"] = id }
    let (reply, obj) = ask(req)
    if json { FileHandle.standardOutput.write(reply); exit(0) }
    let d = obj["day"] as? [String: Any] ?? [:]
    print("day \(d["id"] ?? "?") \(d["tz"] ?? "") opened \(d["opened_at"] ?? "?") until \(d["computed_until"] ?? "?")")
    for l in obj["lines"] as? [[String: Any]] ?? [] {
        print("  \(l["id"] ?? "?")  \(l["state"] ?? "?")  elapsed \(minutes(l["elapsed_s"]))  active \(minutes(l["active_s"]))  \(l["name"] ?? "")")
    }
    let totals = obj["totals"] as? [String: Any] ?? [:]
    print("present \(minutes(totals["present_s"])), active \(minutes(totals["active_s"])), switches \((obj["switches"] as? [Any])?.count ?? 0)")
case "usage":
    // Read from the day files beside the store; the collector need not run.
    var days = 14
    var htmlPath: String?
    var i = 0
    while i < rest.count {
        switch rest[i] {
        case "--days":
            guard i + 1 < rest.count, let n = Int(rest[i + 1]), n > 0 else { usage() }
            days = n
            i += 2
        case "--html":
            guard i + 1 < rest.count else { usage() }
            htmlPath = rest[i + 1]
            i += 2
        default:
            usage()
        }
    }
    let dir = paths.base.appendingPathComponent("usage")
    let now = Date()
    let first = Calendar.current.date(byAdding: .day, value: -(days - 1), to: now) ?? now
    let report = UsageReport.make(UsageReport.load(dir, days: days, now: now),
                                  from: UsageLog.dayName(first), to: UsageLog.dayName(now))
    if let htmlPath {
        do {
            try report.html().write(toFile: htmlPath, atomically: true, encoding: .utf8)
        } catch {
            fail("cannot write \(htmlPath): \(error)")
        }
        print("wrote \(htmlPath)")
    } else if json {
        FileHandle.standardOutput.write(report.json())
        print()
    } else {
        print("log: \(dir.path)")
        print(report.text(), terminator: "")
    }
default:
    usage()
}

extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}
