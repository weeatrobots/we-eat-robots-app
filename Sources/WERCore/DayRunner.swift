import Foundation

/// One reading of the no-permission signals the host takes each second.
public struct PresenceSample: Sendable {
    public var now: Date
    public var idleAny: TimeInterval
    public var idleKey: TimeInterval
    public var locked: Bool
    public var displayAsleep: Bool
    /// Bundle id of the frontmost app; never a window title.
    public var frontmost: String?
    /// Some app runs the microphone (Core Audio's input running flags; no audio is read).
    public var micInUse: Bool
    /// An app calls are held in runs the microphone (`CallApps`).
    public var inCall: Bool
    /// Skydive's process runs, and it moved the pointer or typed just now (`HumanInput`).
    public var agentRuns: Bool
    public var agentPosted: Bool

    public init(now: Date, idleAny: TimeInterval, idleKey: TimeInterval, locked: Bool, displayAsleep: Bool, frontmost: String?,
                micInUse: Bool = false, inCall: Bool = false, agentRuns: Bool = false, agentPosted: Bool = false) {
        self.inCall = inCall; self.agentRuns = agentRuns; self.agentPosted = agentPosted
        self.now = now; self.idleAny = idleAny; self.idleKey = idleKey; self.locked = locked
        self.displayAsleep = displayAsleep; self.frontmost = frontmost; self.micInUse = micInUse
    }
}

/// Which microphone use counts as presence. Every app that runs an input device
/// counts, a call included, except two of macOS's own: its listener for "Siri", which
/// wakes the microphone for a few seconds at a time whoever is in the room, and its
/// screen recording service, which holds the microphone for as long as an app such as
/// Skydive records, with nobody there (backlog 173).
public enum MicPresence {
    public static let ignored: Set<String> = ["com.apple.CoreSpeech", "com.apple.replayd"]

    /// The apps that count, from those running input (`nil` when Core Audio did not
    /// list them); without a list, the default input device running counts.
    public static func counted(apps: [String]?) -> [String] {
        (apps ?? []).filter { !ignored.contains($0) && !$0.hasPrefix("com.openai.sky") }
    }

    public static func inUse(apps: [String]?, deviceRunning: Bool) -> Bool {
        apps.map { !counted(apps: $0).isEmpty } ?? deviceRunning
    }
}

/// The phase 3 work the collector does each tick, kept free of AppKit so it runs in
/// tests: release and export, presence, attaching sessions on human prompts, and the
/// session in front. Also answers the `line` and `day` socket commands.
public final class DayRunner {
    public let collector: Collector
    public let book: DayBook
    var lastFocus: (bundle: String?, session: String?, resolution: String, at: Date)?
    /// The chat the Claude desktop app shows (`DesktopShown`), asked only while that app
    /// is in front; nil leaves the latest-prompt rule alone, as in tests.
    public var desktopShown: (() -> DesktopShown.Chat?)?
    /// The page the Claude desktop app's window shows (`DesktopPage`), asked only while
    /// that app is in front; nil (no Accessibility grant, or a test) leaves the chat
    /// files to say which chat is shown.
    public var desktopPage: (() -> DesktopPage?)?
    /// The project last stored and its name, so its row is written on a change only.
    /// Whether the window's page, not the chat files, decided the focus last recorded.
    var lastByPage = false
    var projectStored: (session: String, name: String?)?
    /// Since when the project in front has been there, whether a key went down or the
    /// microphone ran in that time, and whether the stay has its prompt.
    var projectStay: (session: String, at: Date, input: Bool, prompted: Bool)?
    /// Rex's focused block (`RexShown`), asked only while Rex is in front.
    public var rexShown: ((Date) -> String?)?
    /// The Codex thread whose draft changed (`CodexDrafts`), asked only while Codex is
    /// in front, and what forgets its baseline once Codex is not.
    public var codexTyped: (() -> (thread: String, at: Date)?)?
    public var codexLeft: (() -> Void)?
    /// Sessions first: what the hosts show about closing (the desktop app's archive
    /// mark, Codex's archive time), read every few seconds; nil reads none, so only a
    /// terminal's or Rex's process end closes a session, as in tests.
    public var hostCloses: (() -> DayBook.HostCloses)?
    /// Sessions first: the session that started a desktop chat (`DesktopChats`), so a
    /// child session joins its parent's group.
    public var desktopParent: ((String) -> String?)?
    /// The names the desktop app shows for its chats, so a rename shows at once.
    public var hostTitles: (() -> [String: String])?
    var lastTitleCheck: Date?
    var lastCloseCheck: Date?
    /// The read `attachRead` last decided on (the session and when it was shown), so a
    /// chat that stays in front is judged once.
    var readTried: (String, Date)?
    static let closeCheckSeconds: TimeInterval = 5
    /// A terminal device's time of last input; tests replace it.
    public var ttyInputTime: (String) -> Double? = TerminalInput.inputTime
    /// The apps the person gave to the bots (`bot_apps` in the settings).
    public lazy var botApps: () -> Set<String> = { [book] in Set((try? Settings.load(book.paths))?.botApps ?? []) }
    var terminalInput = TerminalInput()
    /// Per host app, the chat last typed in and when (`tty_input`, `codex_draft`).
    var typedIn: [String: (session: String, at: Date)] = [:]
    /// A key went down within this many seconds: the tick's input is typing.
    static let keySeconds = 1.5

    public init(collector: Collector, book: DayBook) {
        self.collector = collector
        self.book = book
    }

    /// Runs one tick; returns the errors it met, for the host to log. Each step runs
    /// even when an earlier one failed.
    @discardableResult
    public func tick(_ s: PresenceSample) -> [String] {
        var errors: [String] = []
        func step(_ name: String, _ body: () throws -> Void) {
            do { try body() } catch { errors.append("\(name): \(error)") }
        }
        step("release") { try book.releaseDue(now: s.now) }
        step("export") {
            let settings = try Settings.load(book.paths)
            for d in try DayExport.unexported(book) { try DayExport.write(book, d, settings: settings) }
        }
        step("presence") {
            try book.recordSample(now: s.now, idleAny: s.idleAny, idleKey: s.idleKey, locked: s.locked,
                                  displayAsleep: s.displayAsleep, micInUse: s.micInUse, inCall: s.inCall, agentPosted: s.agentPosted)
            book.agentRuns = s.agentRuns
        }
        step("titles") { try followTitles(now: s.now) }
        step("attach") { try attachPending(now: s.now) }
        step("closes") { try detectCloses(now: s.now) }
        step("focus") { try recordFocus(frontmost: s.frontmost, now: s.now, keyDown: s.idleKey <= DayRunner.keySeconds) }
        step("reads") { try attachRead(now: s.now, idleAny: s.idleAny, away: s.locked || s.displayAsleep) }
        step("projects") {
            try visitProject(now: s.now, input: s.idleKey <= DayRunner.keySeconds || s.micInUse, away: s.locked || s.displayAsleep)
        }
        step("meetings") { try book.tickMeetings(now: s.now) }
        // The interval model's timed transitions; the run model's `tickRest` no longer runs.
        step("flow") {
            try book.tickFlow(now: s.now)
            try book.tickOpenBreak(now: s.now, touching: s.idleAny < 1.5)
        }
        step("blocks") { try importLedgerIfDue(now: s.now) }
        return errors
    }

    /// The time-block ledger's file date at the last automatic import, and when that ran.
    var ledgerStamp: Date?
    var ledgerImportedAt: Date?
    static let ledgerSeconds: TimeInterval = 300

    /// Imports the time-block ledger named in the settings (backlog 063) when the file
    /// changed since the last import, and every five minutes, so a block that had not
    /// ended or was unconfirmed at the last read comes in. A missing or unreadable
    /// ledger is an error once per try, never a silent skip.
    func importLedgerIfDue(now: Date) throws {
        guard let url = try Settings.load(book.paths).timeBlocksLedger else { return }
        let stamp = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        if let at = ledgerImportedAt, stamp == ledgerStamp, now.timeIntervalSince(at) < Self.ledgerSeconds { return }
        ledgerImportedAt = now
        ledgerStamp = stamp
        guard stamp != nil else { throw DayBook.BookError.invalid("time_blocks.ledger: no file at \(url.path)") }
        try book.importBlocks(try TimeBlock.parse(Data(contentsOf: url)), at: now)
    }

    /// A system wake the OS reported (the host observes `NSWorkspace.didWakeNotification`).
    /// A pause between ticks is never taken for one.
    public func wake(at t: Date) throws { try book.recordWake(at: t) }

    /// The system is about to sleep (the host observes `NSWorkspace.willSleepNotification`).
    public func sleep(at t: Date) throws { try book.recordSleep(at: t) }

    func attachPending(now: Date) throws {
        try book.judgePrompts(now: now, botApps: botApps())
        let waiting = try book.store.rows("""
            SELECT count(*) AS n FROM prompt p WHERE p.kind = 'human' AND p.ts >= ?
            AND NOT EXISTS (SELECT 1 FROM day_prompt d WHERE d.uuid = p.uuid)
            """, [.text(Clock.iso(book.floor))]).first?["n"] as? Int ?? 0
        guard waiting > 0 else { return }
        let mates = collector.trailMates(since: Clock.iso(now.addingTimeInterval(-2 * 86_400)))
        // A fork's parent is its mate whether or not hook events put them on one trail.
        let parents = collector.forkParents()
        // Sessions first: the chat that started a desktop chat is its mate too, so the
        // child joins the parent's group.
        let lineage = try book.currentDay().map { $0.policy.unit == .sessions } ?? ((try? Settings.load(book.paths))?.policy.unit == .sessions)
        try book.handlePrompts { sid in
            (mates[sid] ?? []) + (parents[sid].map { [$0] } ?? []) + (lineage ? (self.desktopParent?(sid)).map { [$0] } ?? [] : [])
        }
    }

    /// Sessions first: a desktop chat that another chat started, shown for `Ledger.visitS`
    /// with no prompt typed in it, joins its starter's group from the moment it was shown,
    /// so the read counts as a visit to that group (backlog 163). Only while the person
    /// is at the Mac, and only when the starter is on an open line of the Day; a chat
    /// that was on a line before stays where it is, and any other stays out of the Day.
    func attachRead(now: Date, idleAny: TimeInterval, away: Bool) throws {
        guard !away, let lf = lastFocus, lf.resolution == FocusResolution.desktopShown, let sid = lf.session,
              now.timeIntervalSince(lf.at) >= Ledger.visitS, readTried.map({ $0 != (sid, lf.at) }) ?? true,
              let d = try book.currentDay(), d.policy.unit == .sessions, lf.at >= d.openedAt,
              idleAny < d.policy.presentSeconds, let parent = desktopParent?(sid) else { return }
        readTried = (sid, lf.at)
        let st = try book.state(day: d.id)
        guard st.sessionLine[sid] == nil, st.isOpen(st.sessionLine[parent]) else { return }
        _ = try book.attach(session: sid, at: lf.at, day: d.id, trailMates: { _ in [parent] })
    }

    /// A project in front of the person is worked in once they type or dictate there:
    /// a thread in a project runs in the cloud, so no prompt of it reaches this Mac, and
    /// the stay itself stands in for one (backlog 181). One prompt per stay, dated when
    /// the stay began, once it has lasted `Ledger.visitS` with input in it. It puts the
    /// project on the Day's list the way a typed prompt puts a chat there.
    func visitProject(now: Date, input: Bool, away: Bool) throws {
        guard !away, let lf = lastFocus, let sid = lf.session, DesktopPage.isProject(session: sid) else {
            projectStay = nil
            return
        }
        if projectStay?.session != sid || projectStay?.at != lf.at { projectStay = (sid, lf.at, false, false) }
        if input { projectStay?.input = true }
        guard let stay = projectStay, stay.input, !stay.prompted, now.timeIntervalSince(stay.at) >= Ledger.visitS else { return }
        let ts = Clock.iso(stay.at)
        try book.store.run("""
            INSERT OR IGNORE INTO prompt(uuid, session_id, ts, kind, prompt_id, provenance, actor, via)
            VALUES (?,?,?,'human',NULL,'page','own',NULL)
            """, [.text("page:\(sid):\(ts)"), .text(sid), .text(ts)])
        projectStay?.prompted = true
    }

    /// Stores a project as a session under its id, named as the window names it.
    func projectSession(_ id: String, name: String?, now: Date) throws -> String {
        let sid = DesktopPage.session(project: id)
        if let stored = projectStored, stored.session == sid, stored.name == name { return sid }
        try book.store.run("""
            INSERT INTO session(id, config_dir, cwd, entrypoint, title, title_source, headless, first_seen, provenance, tool)
            VALUES (?, NULL, NULL, ?, ?, ?, 0, ?, 'page', ?)
            ON CONFLICT(id) DO UPDATE SET title = COALESCE(excluded.title, session.title),
                title_source = COALESCE(excluded.title_source, session.title_source)
            """, [.text(sid), .text(DesktopPage.entrypoint), .text(name), .text(name == nil ? nil : "desktop"),
                  .text(Clock.iso(now)), .text(DesktopPage.tool)])
        projectStored = (sid, name)
        return sid
    }

    /// Takes the desktop app's own name for each of its chats, every two seconds.
    func followTitles(now: Date) throws {
        if let last = lastTitleCheck, now >= last, now.timeIntervalSince(last) < 2 { return }
        lastTitleCheck = now
        guard let titles = hostTitles?(), !titles.isEmpty else { return }
        let known = try book.store.rows("SELECT id, title FROM session WHERE id IN (SELECT session_id FROM registry) OR title_source = 'desktop'")
        for r in known {
            guard let id = r["id"] as? String, let title = titles[id], title != r["title"] as? String else { continue }
            try book.store.run("UPDATE session SET title = ?, title_source = 'desktop' WHERE id = ?", [.text(title), .text(id)])
        }
    }

    /// Sessions first: records the closes the hosts show, every few seconds.
    func detectCloses(now: Date) throws {
        if let last = lastCloseCheck, now >= last, now.timeIntervalSince(last) < Self.closeCheckSeconds { return }
        lastCloseCheck = now
        guard let d = try book.currentDay(), d.policy.unit == .sessions else { return }
        try book.detectCloses(now: now, hosts: hostCloses?() ?? .init())
    }

    /// The session in front, recorded on change. Each host is read by the best source
    /// it has: the Claude desktop app by the chat it shows, dated when it was shown;
    /// Rex by its focused block; a terminal by the tab a key went to; Codex by the
    /// thread whose draft changed. The latest prompt the person typed is the fallback
    /// in every host, and a later one in another chat of the host outranks the tab or
    /// thread last typed in. An app the person gave to the bots has no session in
    /// front. When only the session changes inside the same frontmost host under the
    /// latest-prompt rule, the change is dated at the prompt that caused it.
    func recordFocus(frontmost: String?, now: Date, keyDown: Bool = false) throws {
        struct Hosted { let session: String; let host: String?; let ref: String?; let tty: String? }
        var chats = try book.store.rows("""
            SELECT r.session_id, r.host_bundle, r.host_ref, r.tty FROM registry r JOIN session s ON s.id = r.session_id
            WHERE r.gone_at IS NULL AND s.headless = 0
            """).compactMap { r -> Hosted? in
            (r["session_id"] as? String).map {
                Hosted(session: $0, host: r["host_bundle"] as? String, ref: r["host_ref"] as? String, tty: r["tty"] as? String)
            }
        }
        // Prompts the person typed at this Mac; one an agent typed moves nothing.
        let own = book.ownPrompts(.front)
        var last: [String: String] = [:]
        for r in try book.store.rows("SELECT p.session_id, max(p.ts) AS ts FROM prompt p WHERE \(own.sql) GROUP BY p.session_id", own.args) {
            if let s = r["session_id"] as? String, let t = r["ts"] as? String { last[s] = t }
        }
        if frontmost != CodexDrafts.bundleId { codexLeft?() }
        if frontmost == CodexDrafts.bundleId {
            // Codex threads have no process of their own: the threads the person typed in
            // lately are the ones the app hosts.
            let since = Clock.iso(now.addingTimeInterval(-2 * 86_400))
            for r in try book.store.rows("SELECT id FROM session WHERE tool = ? AND headless = 0", [.text(CodexSource.tool)]) {
                if let s = r["id"] as? String, (last[s].map { $0 >= since } ?? false) || typedIn[CodexDrafts.bundleId]?.session == s {
                    chats.append(Hosted(session: s, host: CodexDrafts.bundleId, ref: nil, tty: nil))
                }
            }
        }
        let hosted = chats.map { (session: $0.session, host: $0.host) }
        var session: String?
        var resolution: String
        var dated: Date?
        // The desktop app's window says what it shows where the chat files cannot: a
        // project, or a page that is no chat at all.
        let page = frontmost == DesktopShown.bundleId ? desktopPage?() : nil
        if let f = frontmost, botApps().contains(f) {
            (session, resolution) = (nil, FocusResolution.botApp)
        } else if let page, case .project(let id) = page.kind {
            (session, resolution) = (try projectSession(id, name: page.name, now: now), FocusResolution.desktopShown)
        } else if let page, page.kind == .other {
            // The chat files still name the chat shown last; it is not in front.
            (session, resolution) = (nil, FocusResolution.desktopShown)
        } else if frontmost == DesktopShown.bundleId, let chat = desktopShown?() {
            let known = try book.store.rows("SELECT 1 FROM session WHERE id = ? AND headless = 0", [.text(chat.session)])
            (session, resolution) = FocusResolution.shownSession(chat.session, frontmost: frontmost, hosted: hosted,
                                                                 known: !known.isEmpty)
            // Back from a project or another page to the chat shown before: the files
            // still hold the old click, so the return is dated now.
            dated = lastByPage && chat.shownAt <= (lastFocus?.at ?? .distantPast) ? nil : chat.shownAt
        } else if frontmost == RexShown.bundleId, let block = rexShown?(now) {
            session = chats.first { $0.host == frontmost && $0.ref == block }?.session
            resolution = FocusResolution.rexFocus
        } else {
            (session, resolution) = FocusResolution.latestPromptSession(frontmost: frontmost, hosted: hosted, lastHumanPrompt: last)
            dated = session.flatMap { last[$0] }.flatMap(Clock.parse)
            if let front = frontmost {
                if front == CodexDrafts.bundleId, let typed = codexTyped?(),
                   try !book.store.rows("SELECT 1 FROM session WHERE id = ? AND tool = ? AND headless = 0",
                                        [.text(typed.thread), .text(CodexSource.tool)]).isEmpty {
                    typedIn[front] = (typed.thread, min(typed.at, now))
                }
                let tabs = chats.compactMap { c in c.host == front ? c.tty.map { (session: c.session, tty: $0) } : nil }
                if let s = terminalInput.typed(tabs: tabs, keyDown: keyDown, inputAt: ttyInputTime) { typedIn[front] = (s, now) }
                // The chat last typed in stands until the person types a prompt into
                // another chat of the host after it.
                if let typed = typedIn[front],
                   front == CodexDrafts.bundleId || chats.contains(where: { $0.session == typed.session && $0.host == front }) {
                    if session == nil || session == typed.session || (dated ?? .distantPast) <= typed.at {
                        session = typed.session
                        resolution = front == CodexDrafts.bundleId ? FocusResolution.codexDraft : FocusResolution.ttyInput
                        dated = typed.at
                    }
                } else {
                    typedIn[front] = nil
                }
            }
        }
        if let lf = lastFocus, lf.bundle == frontmost, lf.session == session, lf.resolution == resolution { return }
        var at = now
        // A chat a source names is dated at the click or the key; a latest-prompt change
        // at its prompt, while the same rule named the session before.
        if let lf = lastFocus, lf.bundle == frontmost, let t = dated,
           FocusResolution.namesChat.contains(resolution) && resolution != FocusResolution.rexFocus || lf.resolution == resolution {
            at = min(now, max(lf.at, t))
        }
        try book.recordFocus(at: at, bundleId: frontmost, session: session, resolution: resolution)
        lastFocus = (frontmost, session, resolution, at)
        lastByPage = page.map { $0.kind == .other || session.map(DesktopPage.isProject(session:)) == true } ?? false
    }

    // MARK: Commands

    /// The commands `command` answers. The collector's socket passes exactly these on,
    /// so a command added here reaches the island and the CLI without a second list.
    public static let commands: Set<String> = ["line", "day", "strip", "break", "stop", "goal", "review", "block", "add", "events",
                                               "interval", "presence", "rest", "flow", "settings", "task", "meeting",
                                               "session", "group", "offer", "import"]

    /// `{"cmd": "line", "action": "open|done|select|merge|split", ...}` and
    /// `{"cmd": "day", "id": ...}`; errors come back as `{"error": ...}`.
    public func command(_ obj: [String: Any], now: Date = Date()) -> [String: Any] {
        do {
            switch obj["cmd"] as? String {
            case "line": return try line(obj, now: now)
            case "days":
                // The Days the store holds, oldest first, for stepping to an earlier day.
                return ["days": try book.days().map { ["id": $0.id, "released": $0.releasedAt != nil] as [String: Any] }]
            case "strip" where obj["day"] is String:
                // An earlier Day as it stood at its release: read-only, and no check-in.
                return try encode(book.strip(day: obj["day"] as? String ?? "", now: now))
            case "strip":
                // The strip app's poll is its check-in: its launch instance and pid only.
                if let c = obj["client"] as? [String: Any], let instance = c["instance"] as? String, !instance.isEmpty {
                    try book.recordCheckin(instance: instance, pid: c["pid"] as? Int, at: now)
                }
                return try encode(book.strip(now: now))
            case "break":
                throw DayBook.BookError.invalid("`break take|end|keep` belongs to the run model; use `rest take|end|continue|keep`")
            case "interval": return try interval(obj, now: now)
            case "task": return try task(obj, now: now)
            case "session":
                // `{"cmd": "session", "action": "close", "line": "L3"}` or `"session": id`: Close in We Eat Robots.
                guard obj["action"] as? String == "close" else { throw DayBook.BookError.invalid("session action is close") }
                try book.close(line: obj["line"] as? String, session: obj["session"] as? String, at: now)
                return ["ok": true]
            case "group":
                // Sessions first: `add` puts a session in the group of a line (a session's
                // line becomes a group under its name), `remove` takes one out, `join` puts
                // one group into another, `rename` names a group. Undo is `task undo`.
                switch obj["action"] as? String {
                case "add":
                    let sid = try book.assign(session: obj["session"] as? String ?? "", to: obj["onto"] as? String ?? "", at: now)
                    return ["ok": true, "session": sid]
                case "remove": try book.unassign(session: obj["session"] as? String ?? "", at: now)
                case "join": try book.mergeTask(obj["line"] as? String ?? "", into: obj["onto"] as? String ?? "", at: now)
                case "rename": try book.rename(obj["line"] as? String ?? "", to: obj["name"] as? String ?? "", at: now)
                default: throw DayBook.BookError.invalid("group action is add, remove, join or rename")
                }
                return ["ok": true]
            case "offer":
                // `{"cmd": "offer", "action": "dismiss"}`: the cross on the offered interval.
                guard obj["action"] as? String == "dismiss" else { throw DayBook.BookError.invalid("offer action is dismiss") }
                try book.dismissOffer(at: now)
                return ["ok": true]
            case "presence": return try presence(obj, now: now)
            case "rest": return try rest(obj, now: now)
            case "meeting":
                // `{"cmd": "meeting", "action": "done"}`: the running meeting ends now.
                // `still`: it runs on past the calendar's end. `start`: the running interval gives way to it.
                switch obj["action"] as? String {
                case "done": try book.meetingDone(at: now)
                case "still": try book.meetingStill(at: now)
                case "start": try book.meetingStart(at: now)
                default: throw DayBook.BookError.invalid("meeting action is done, still or start")
                }
                return ["ok": true]
            case "flow":
                if obj["action"] as? String == "opened" {
                    try book.flowOpened(at: now)
                    return ["ok": true]
                }
                guard obj["action"] == nil else { throw DayBook.BookError.invalid("flow action is opened") }
                guard let f = try book.strip(now: now).flow else { throw DayBook.BookError.noDay }
                return try encode(f)
            case "settings":
                switch obj["action"] as? String {
                case "get": return ["ok": true, "settings": try book.settingsGet()]
                case "set":
                    guard let key = obj["key"] as? String, let value = obj["value"] else {
                        throw DayBook.BookError.invalid("settings set needs key and value")
                    }
                    return ["ok": true, "settings": try book.settingsSet(key: key, value: value)]
                default: throw DayBook.BookError.invalid("settings action is get or set")
                }
            case "stop": return try stop(obj, now: now)
            case "goal": return try goal(obj, now: now)
            case "review":
                try book.review(run: obj["run"] as? Int ?? -1, outcome: obj["outcome"] as? String ?? "",
                                day: obj["day"] as? String, at: now)
                return ["ok": true]
            case "block":
                guard let from = (obj["from"] as? String).flatMap(Clock.parse), let to = (obj["to"] as? String).flatMap(Clock.parse)
                else { throw DayBook.BookError.invalid("block needs from and to as ISO instants") }
                let l = try book.reassign(from: from, to: to, line: obj["line"] as? String ?? "", at: now)
                return ["ok": true, "active_s": l.lines.reduce(0) { $0 + $1.activeS }.rounded()]
            case "add":
                guard let from = Self.instant(obj["from"], now: now), let to = Self.instant(obj["to"], now: now)
                else { throw DayBook.BookError.invalid("add needs --from and --to (HH:MM or ISO)") }
                let line = try book.addManual(name: obj["name"] as? String ?? "", from: from, to: to,
                                              kind: obj["kind"] as? String ?? "work", at: now)
                return ["ok": true, "line": DayExport.short(line)]
            case "import":
                // `wer import blocks <path>`: the time blocks the CLI read (backlog 063).
                guard obj["what"] as? String == "blocks", let rows = obj["blocks"] as? [[String: Any]] else {
                    throw DayBook.BookError.invalid("import takes blocks: {\"what\": \"blocks\", \"blocks\": [...]}")
                }
                let dry = obj["dry_run"] as? Bool ?? false
                let report = try book.importBlocks(try TimeBlock.parse(rows), dryRun: dry, at: now)
                return ["ok": true, "dry_run": dry, "blocks": report.map {
                    ["id": $0.id, "action": $0.action.rawValue, "day": $0.day as Any? ?? NSNull(), "detail": $0.detail] as [String: Any]
                }]
            case "events":
                // The calendar reader's intake (and tests'); never a CLI command.
                let events = try JSONDecoder().decode([CalendarEvent].self,
                                                      from: JSONSerialization.data(withJSONObject: obj["events"] ?? []))
                try book.ingestEvents(events, source: obj["source"] as? String ?? "calendar", now: now)
                return ["ok": true]
            case "day":
                let d: DayBook.DayRow?
                if let id = obj["id"] as? String { d = try book.day(id: id) } else { d = try book.currentDay() }
                guard let d else { throw DayBook.BookError.noDay }
                return try DayExport.build(book, d, now: now)
            default: return ["error": "unknown command"]
            }
        } catch {
            return ["error": "\(error)"]
        }
    }

    func line(_ obj: [String: Any], now: Date) throws -> [String: Any] {
        let action = obj["action"] as? String ?? ""
        switch action {
        case "open":
            let id = try book.openLine(name: obj["name"] as? String ?? "", at: now)
            // The dashboard's chips: a goal set with the line, at the same instant.
            if let k = (obj["goal_kind"] as? String).flatMap(GoalRecord.Kind.init(rawValue:)) {
                let minutes = (obj["goal_minutes"] as? Double) ?? (obj["goal_minutes"] as? Int).map(Double.init) ?? 0
                try book.setGoal(line: DayExport.shortId(id), kind: k, targetS: minutes * 60, at: now)
            }
            return ["ok": true, "line": DayExport.short(id)]
        case "done":
            let ref: String
            if let l = obj["line"] as? String { ref = l } else {
                guard let d = try book.currentDay(), let active = try book.ledger(d, now: now).switches.last?.to else {
                    throw DayBook.BookError.invalid("no active line; name one")
                }
                ref = active
            }
            try book.done(ref, at: now)
        case "select":
            try book.select(obj["line"] as? String ?? "", at: now)
        case "reopen":
            try book.reopen(obj["line"] as? String ?? "", at: now)
        case "rename":
            try book.rename(obj["line"] as? String ?? "", to: obj["name"] as? String ?? "", at: now)
        case "merge":
            try book.merge(obj["line"] as? String ?? "", into: obj["into"] as? String ?? "", at: now)
        case "split":
            let lines = try book.split(sessions: obj["sessions"] as? [String] ?? [], at: now)
            return ["ok": true, "lines": lines.map(DayExport.short)]
        default:
            throw DayBook.BookError.invalid("unknown line action \(action)")
        }
        return ["ok": true]
    }

    /// `{"cmd": "task", "action": "assign|unassign|merge|undo|settle", "session": id or an unassigned
    /// session's line, "line": the task's line, "folder": bool}`; `merge` takes `line` and `into`.
    /// `settle` drops the way back (the island closed).
    func task(_ obj: [String: Any], now: Date) throws -> [String: Any] {
        switch obj["action"] as? String {
        case "new":
            // A name, or a chat's id as `session`: the chat joins the Day as a task under its title.
            let line = try (obj["session"] as? String).map { try book.addTask(session: $0, at: now) }
                ?? book.addTask(name: obj["name"] as? String ?? "", at: now)
            return ["ok": true, "line": DayExport.short(line)]
        case "assign":
            let sid = try book.assign(session: obj["session"] as? String ?? "", to: obj["line"] as? String ?? "",
                                      folder: obj["folder"] as? Bool ?? false, at: now)
            return ["ok": true, "session": sid]
        case "unassign": try book.unassign(session: obj["session"] as? String ?? "", at: now)
        case "merge": try book.mergeTask(obj["line"] as? String ?? "", into: obj["into"] as? String ?? "", at: now)
        case "undo": try book.undoAssignment(at: now)
        case "settle": try book.clearUndo()
        default: throw DayBook.BookError.invalid("task action is new, assign, unassign, merge, undo or settle")
        }
        return ["ok": true]
    }

    func encode<T: Encodable>(_ v: T) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(v)) as? [String: Any] ?? [:]
    }

    /// `HH:MM` today (in the open Day's zone) or an ISO instant.
    static func instant(_ v: Any?, now: Date) -> Date? {
        guard let s = v as? String else { return nil }
        if let d = Clock.parse(s) { return d }
        guard let secs = EndOfDay.parseClock(s) else { return nil }
        let cal = Calendar.current
        var c = cal.dateComponents([.year, .month, .day], from: now)
        c.hour = Int(secs) / 3600
        c.minute = Int(secs) % 3600 / 60
        return cal.date(from: c)
    }

    /// `{"cmd": "interval", "action": "start|done|end|grace_now|timebox|sooner|restore", "mode": "timebox|sprint", "minutes": 25,
    /// "line": "L3", "task": "name", or "session": a chat's id}`.
    func interval(_ obj: [String: Any], now: Date) throws -> [String: Any] {
        switch obj["action"] as? String {
        case "start":
            guard let mode = (obj["mode"] as? String).flatMap(Flow.Mode.init(rawValue:)) else {
                throw DayBook.BookError.invalid("interval mode is timebox or sprint")
            }
            guard let minutes = (obj["minutes"] as? Double) ?? (obj["minutes"] as? Int).map(Double.init) else {
                throw DayBook.BookError.invalid("an interval needs a length in minutes")
            }
            // `from`: an earlier start, as Start on the offer for a new chat sends (backlog 132),
            // or `wer interval start --from` (an ISO instant or HH:MM today).
            var from: Date?
            if obj["from"] != nil {
                guard let t = Self.instant(obj["from"], now: now) else {
                    throw DayBook.BookError.invalid("from is an ISO instant or HH:MM")
                }
                from = t
            }
            let iv = try book.startInterval(mode: mode, minutes: minutes, line: obj["line"] as? String,
                                            task: obj["task"] as? String, session: obj["session"] as? String,
                                            coordination: obj["coordination"] as? Bool ?? false, at: now, from: from)
            return ["ok": true, "interval": iv.id, "line": DayExport.short(iv.line)]
        case "done": try book.finishInterval(done: true, at: now)
        case "end": try book.finishInterval(done: false, at: now)
        case "grace_now": try book.graceNow(at: now)
        case "timebox":
            // A Sprint becomes a Timebox, ending `minutes` from now or at its target.
            let iv = try book.makeTimebox(minutes: (obj["minutes"] as? Double) ?? (obj["minutes"] as? Int).map(Double.init),
                                          target: obj["target"] as? Bool ?? false, at: now)
            return ["ok": true, "interval": iv.id, "planned_s": iv.plannedS]
        case "sooner":
            guard let minutes = (obj["minutes"] as? Double) ?? (obj["minutes"] as? Int).map(Double.init) else {
                throw DayBook.BookError.invalid("sooner needs the minutes from now")
            }
            let iv = try book.endSooner(minutes: minutes, at: now)
            return ["ok": true, "interval": iv.id, "planned_s": iv.plannedS]
        case "restore":
            // Undo of the last `sooner`: the Timebox gets back the end it had before.
            let iv = try book.restoreEnd(at: now)
            return ["ok": true, "interval": iv.id, "planned_s": iv.plannedS]
        default: throw DayBook.BookError.invalid("interval action is start, done, end, grace_now, timebox, sooner or restore")
        }
        return ["ok": true]
    }

    /// `{"cmd": "presence", "action": "here|left", "gap": id, "at": "HH:MM[:SS]" or ISO}`.
    func presence(_ obj: [String: Any], now: Date) throws -> [String: Any] {
        let gap = obj["gap"] as? String ?? ""
        switch obj["action"] as? String {
        case "here": try book.answerPresence(gap: gap, at: now)
        case "left":
            guard let at = Self.clockInstant(obj["at"], now: now, tz: (try book.currentDay())?.tz) else {
                throw DayBook.BookError.invalid("presence left needs `at` as HH:MM, HH:MM:SS or an ISO instant")
            }
            try book.answerPresence(gap: gap, leftAt: at, at: now)
        default: throw DayBook.BookError.invalid("presence action is here or left")
        }
        return ["ok": true]
    }

    /// `{"cmd": "rest", "action": "take|end|continue|keep", "commit": bool, "way_out": bool}`.
    func rest(_ obj: [String: Any], now: Date) throws -> [String: Any] {
        switch obj["action"] as? String {
        case "yield": try book.yieldCover(at: now)
        case "take":
            let b = try book.takeRest(commit: obj["commit"] as? Bool ?? false, at: now)
            return ["ok": true, "break": ["id": b.id, "kind": b.kind.rawValue, "start": b.start, "planned_end": b.plannedEnd,
                                         "due_at_start_s": b.dueAtStartS]]
        case "end": try book.endRest(wayOut: obj["way_out"] as? Bool ?? false, at: now)
        case "continue": try book.continueRest(at: now)
        case "keep": try book.keepGoingPastNudge(at: now)
        default: throw DayBook.BookError.invalid("rest action is take, end, continue or keep")
        }
        return ["ok": true]
    }

    /// `HH:MM` or `HH:MM:SS` on the local date of `now` (in the Day's zone), or an ISO instant.
    static func clockInstant(_ v: Any?, now: Date, tz: TimeZone?) -> Date? {
        guard let s = v as? String else { return nil }
        if let d = Clock.parse(s) { return d }
        let p = s.split(separator: ":").map { Int($0) }
        guard p.count == 2 || p.count == 3, let h = p[0], let m = p[1], (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        let sec = p.count == 3 ? p[2] : 0
        guard let sec, (0..<60).contains(sec) else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz ?? .current
        var c = cal.dateComponents([.year, .month, .day], from: now)
        c.hour = h; c.minute = m; c.second = sec
        return cal.date(from: c)
    }

    /// `{"cmd": "stop", "action": "set|undo|more|done|resume|lock|unlock|cancel", "mode": "soft|hard|none", "finish": "HH:MM"}`;
    /// `more` and `resume` take `minutes`.
    func stop(_ obj: [String: Any], now: Date) throws -> [String: Any] {
        let state: StopState
        switch obj["action"] as? String {
        case "set":
            var mode: StopMode?
            if let m = obj["mode"] as? String {
                guard let x = StopMode(rawValue: m) else { throw DayBook.BookError.invalid("mode is soft, hard or none") }
                mode = x
            }
            state = try book.setStop(mode: mode, finish: obj["finish"] as? String, at: now)
        case "more", "resume":
            guard let minutes = (obj["minutes"] as? Double) ?? (obj["minutes"] as? Int).map(Double.init) else {
                throw DayBook.BookError.invalid("stop \(obj["action"] ?? "") needs minutes")
            }
            state = obj["action"] as? String == "more" ? try book.stopMore(minutes: minutes, at: now)
                                                       : try book.resumeDay(minutes: minutes, at: now)
        case "undo": state = try book.undoStop(at: now)
        case "done": state = try book.stopForToday(at: now)
        case "dismiss": state = try book.dismissFinish(at: now)
        case "lock": state = try book.lockNow(at: now)
        case "unlock": state = try book.requestUnlock(at: now)
        case "cancel":
            try book.cancelStopWait(at: now)
            return ["ok": true]
        default: throw DayBook.BookError.invalid("stop action is set, undo, more, done, dismiss, resume, lock, unlock or cancel")
        }
        return ["ok": true, "stop": try encode(state)]
    }

    /// `{"cmd": "goal", "action": "set|clear", "line": "L2" (absent: the Day), "kind", "minutes"}`.
    func goal(_ obj: [String: Any], now: Date) throws -> [String: Any] {
        let line = obj["line"] as? String
        switch obj["action"] as? String {
        case "set":
            guard let k = (obj["kind"] as? String).flatMap(GoalRecord.Kind.init(rawValue:)) else {
                throw DayBook.BookError.invalid("goal kind is beat, reach or focus")
            }
            let minutes = (obj["minutes"] as? Double) ?? (obj["minutes"] as? Int).map(Double.init) ?? 0
            try book.setGoal(line: line, kind: k, targetS: minutes * 60, at: now)
        case "clear": try book.clearGoal(line: line, at: now)
        default: throw DayBook.BookError.invalid("goal action is set or clear")
        }
        return ["ok": true]
    }

    /// The open Day for `wer status`: lines with names and totals, the active
    /// line, the presence state now, and pending prompts.
    public func status(now: Date = Date()) -> [String: Any] {
        do {
            guard let d = try book.currentDay() else { return ["open": false] }
            let export = try DayExport.build(book, d, now: now)
            let switches = export["switches"] as? [[String: Any]] ?? []
            return ["open": true, "id": d.id, "opened_at": Clock.iso(d.openedAt), "release_at": Clock.iso(d.releaseAt),
                    "active": switches.last?["to"] ?? NSNull(),
                    "presence": (export["presence"] as? [[String: Any]])?.last?["state"] ?? NSNull(),
                    "lines": export["lines"] ?? [], "totals": export["totals"] ?? [:],
                    "pending_prompts": (export["checks"] as? [String: Any])?["pending_prompts"] ?? 0]
        } catch {
            return ["error": "\(error)"]
        }
    }
}
