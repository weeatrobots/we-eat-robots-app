import Foundation

/// Breaks, the end-of-day stop, goals, reviews and names: the stored decisions
/// phases 4 to 6 add to a Day. Every write goes to the open Day only; a released Day
/// is frozen and a correction aimed at one fails with its id named.
extension DayBook {
    static func t(_ s: Any?) -> Double? { (s as? String).flatMap(Clock.parse)?.timeIntervalSince1970 }
    static func iso(_ t: Double) -> String { Clock.iso(Date(timeIntervalSince1970: t)) }

    /// The Day an answer names, for a receipt at `t`: it must exist, be unreleased, and
    /// hold `t` (opened by then, its release not yet passed). Nothing is opened or
    /// created, so a refused answer writes nothing.
    func namedOpenDay(_ id: String, at t: Date) throws -> DayRow {
        guard let d = try day(id: id) else { throw BookError.invalid("no Day \(id)") }
        // At or after its release time a Day is frozen, whether or not the tick has
        // released it yet, so an answer's fate never depends on tick order.
        if d.releasedAt != nil || t >= d.releaseAt { throw BookError.frozen(id) }
        guard t >= d.openedAt else {
            throw BookError.invalid("Day \(id) does not hold \(Clock.iso(t)); it opened \(Clock.iso(d.openedAt))")
        }
        return d
    }

    /// The open Day holding `t`, for a write; a released Day is named in the error.
    func writableDay(at t: Date) throws -> DayRow {
        if let d = try day(containing: t), d.releasedAt != nil { throw BookError.frozen(d.id) }
        return try openDayForManual(t)
    }

    // MARK: Reads

    public func breaks(day: String) throws -> [BreakRecord] {
        try store.rows("SELECT * FROM rest_break WHERE day_id = ? ORDER BY start_at", [.text(day)]).compactMap { r in
            guard let id = r["id"] as? Int, let s = Self.t(r["start_at"]), let pe = Self.t(r["planned_end_at"]) else { return nil }
            return BreakRecord(id: id, start: s, plannedEnd: pe, end: Self.t(r["end_at"]), strict: (r["strict"] as? Int) == 1,
                               cover: (r["cover"] as? Int) == 1, endedBy: r["ended_by"] as? String)
        }
    }

    func keepGoing(day: String) throws -> [Double] {
        try store.rows("SELECT at FROM keep_going WHERE day_id = ? ORDER BY at", [.text(day)]).compactMap { Self.t($0["at"]) }
    }

    public func stopActions(day: String) throws -> [StopAction] {
        try store.rows("SELECT * FROM stop_action WHERE day_id = ? ORDER BY at, seq", [.text(day)]).compactMap { r in
            guard let at = Self.t(r["at"]), let k = (r["kind"] as? String).flatMap(StopAction.Kind.init(rawValue:)) else { return nil }
            return StopAction(at: at, kind: k, mode: (r["mode"] as? String).flatMap(StopMode.init(rawValue:)),
                              finish: Self.t(r["finish_at"]), note: r["note"] as? String)
        }
    }

    public func goals(day: String) throws -> [GoalRecord] {
        try store.rows("SELECT * FROM goal WHERE day_id = ? AND cleared_at IS NULL ORDER BY id", [.text(day)]).compactMap { r in
            guard let id = r["id"] as? Int, let k = (r["kind"] as? String).flatMap(GoalRecord.Kind.init(rawValue:)),
                  let target = r["target_s"] as? Double ?? (r["target_s"] as? Int).map(Double.init),
                  let at = Self.t(r["set_at"]) else { return nil }
            return GoalRecord(id: id, line: r["line_id"] as? String, kind: k, targetS: target, setAt: at)
        }
    }

    public func reviews(day: String) throws -> [Int: String] {
        var out: [Int: String] = [:]
        for r in try store.rows("SELECT run_n, outcome FROM review WHERE day_id = ?", [.text(day)]) {
            if let n = r["run_n"] as? Int, let o = r["outcome"] as? String { out[n] = o }
        }
        return out
    }

    /// Runs and the break state at `now`, from the Day's ledger.
    public func runs(_ d: DayRow, ledger l: DayLedger, now: Date) throws -> (runs: [RunResult], now: RunNow) {
        let present = Ledger.present(try presence(d, now: now), threshold: d.policy.presentSeconds, window: l.window)
        return Runs.compute(.init(window: l.window, now: now.timeIntervalSince1970,
                                  active: l.intervals.map { Span($0.start, $0.end) }, present: present,
                                  breaks: try breaks(day: d.id), meetings: try meetingWindows(d, ledger: l),
                                  keepGoing: try keepGoing(day: d.id), policy: d.policy.breaks))
    }

    /// The Day's usual finish as an instant: its policy's `default_finish`, when the
    /// policy lets it apply and that time lies after the Day's open. A Day that opens
    /// after its usual finish has none until one is set. A calendar meeting that ends
    /// after it moves it to the end of the last such meeting (backlog 130).
    func usualFinish(_ d: DayRow) throws -> Double? {
        guard d.policy.endOfDay.usualApplies else { return nil }
        let f = try finishInstant(d.policy.endOfDay.defaultFinish, day: d)
        guard f > d.openedAt.timeIntervalSince1970 else { return nil }
        return try finishMeeting(d, after: f)?.end ?? f
    }

    /// The meeting the usual finish waits for: the one that ends last, after `f`, with
    /// its end as the calendar has it, or the instant Meeting done was pressed before
    /// that. An event titled "Unavailable" is a fence against bookings and does not
    /// count; nor does an end past the Day's release.
    func finishMeeting(_ d: DayRow, after f: Double) throws -> (title: String, end: Double)? {
        let release = d.releaseAt.timeIntervalSince1970
        return try meetings(day: d.id).compactMap { m -> (title: String, end: Double)? in
            guard m.event.title.trimmingCharacters(in: .whitespaces).lowercased() != "unavailable" else { return nil }
            var end = min(m.event.end, release)
            if let line = m.line, let done = try store.rows("""
                SELECT at FROM line_action WHERE day_id = ? AND line_id = ? AND kind = 'done' AND origin = 'meeting_done'
                ORDER BY at DESC LIMIT 1
                """, [.text(d.id), .text(line)]).first.flatMap({ Self.t($0["at"]) }) { end = min(end, done) }
            return end > f ? (m.event.title, end) : nil
        }.max { $0.end < $1.end }
    }

    /// The title of the meeting the usual finish moved to, while the finish is the usual one.
    func finishAfter(_ d: DayRow, stop: StopState) throws -> String? {
        guard stop.usual, d.policy.endOfDay.usualApplies else { return nil }
        let f = try finishInstant(d.policy.endOfDay.defaultFinish, day: d)
        guard f > d.openedAt.timeIntervalSince1970 else { return nil }
        return try finishMeeting(d, after: f)?.title
    }

    /// The Day's stop actions as the stop is replayed from them: the usual finish
    /// stands first, from the Day's open, of the kind Settings name (soft unless hard
    /// was picked, backlog 139), and what is set by hand changes it from there.
    /// A usual finish of the kind hard holds only once it is confirmed that Day
    /// (backlog 149): until then it stands as a soft stop at that time.
    func stopActionsForReplay(_ d: DayRow) throws -> (actions: [StopAction], usual: Bool) {
        var actions = try stopActions(day: d.id)
        guard let f = try usualFinish(d) else { return (actions, false) }
        let byHand = actions.contains { [.set, .change, .more, .resumed].contains($0.kind) }
        let eod = d.policy.endOfDay
        actions.insert(StopAction(at: d.openedAt.timeIntervalSince1970, kind: .set,
                                  mode: eod.tightenOnly && eod.defaultMode == .hard ? .soft : eod.defaultMode, finish: f), at: 0)
        return (actions, !byHand)
    }

    /// The kind the finish bar proposes while nothing was set by hand: hard, where
    /// Settings name a hard default that waits for the Day's Confirm.
    func proposedKind(_ d: DayRow, stop: StopState) -> StopMode? {
        let eod = d.policy.endOfDay
        return stop.usual && eod.tightenOnly && eod.defaultMode == .hard && stop.mode == .soft ? .hard : nil
    }

    public func stop(_ d: DayRow, ledger l: DayLedger, now: Date) throws -> StopState {
        var p = try presence(d, now: now)
        let present = Ledger.present(p, threshold: d.policy.presentSeconds, window: l.window)
        p.dayLocked = []
        let raw = Ledger.present(p, threshold: d.policy.presentSeconds, window: l.window)
        let replay = try stopActionsForReplay(d)
        var st = EndOfDay.state(replay.actions, policy: d.policy.endOfDay, now: now.timeIntervalSince1970,
                                windowEnd: l.window.end, release: (d.releasedAt ?? d.releaseAt).timeIntervalSince1970,
                                present: present, rawPresent: raw)
        st.usual = replay.usual
        return st
    }

    // MARK: Breaks

    /// Take a break now: its length is what the current run earned (at least a minute).
    @discardableResult
    public func takeBreak(at t: Date = Date(), origin: String = "manual") throws -> BreakRecord {
        let d = try writableDay(at: t)
        let l = try ledger(d, now: t)
        let (_, state) = try runs(d, ledger: l, now: t)
        if state.state == .onBreak { throw BookError.invalid("a break is already running") }
        if try stop(d, ledger: l, now: t).locked { throw BookError.invalid("the Day is locked") }
        let p = d.policy.breaks
        let length = Runs.breakLength(state, policy: p)
        guard length > 0 else { throw BookError.invalid("no break is earned yet") }
        let start = t.timeIntervalSince1970
        try store.run("""
            INSERT INTO rest_break(day_id, start_at, planned_end_at, strict, cover, origin) VALUES (?,?,?,?,?,?)
            """, [.text(d.id), .text(Self.iso(start)), .text(Self.iso(start + length)), .int(p.strict ? 1 : 0),
                  .int(p.coverTakenBreaks ? 1 : 0), .text(origin)])
        return try breaks(day: d.id).last!
    }

    /// End the running break. A strict break ends early only with `confirm`.
    public func endBreak(at t: Date = Date(), confirm: Bool = false) throws {
        let d = try writableDay(at: t)
        guard let b = try breaks(day: d.id).last(where: { $0.end == nil }) else { throw BookError.invalid("no break is running") }
        if b.strict && !confirm && t.timeIntervalSince1970 < b.plannedEnd {
            throw BookError.invalid("a strict break ends early only with a confirmation")
        }
        let end = min(t.timeIntervalSince1970, b.plannedEnd)
        try store.run("UPDATE rest_break SET end_at = ?, ended_by = ? WHERE id = ?",
                      [.text(Self.iso(end)), .text(end < b.plannedEnd ? "user" : "timer"), .int(b.id)])
    }

    /// Keep going past a due break (flexible mode only).
    public func keepGoing(at t: Date = Date()) throws {
        let d = try writableDay(at: t)
        if d.policy.breaks.strict { throw BookError.invalid("strict breaks have no Keep going") }
        let (_, state) = try runs(d, ledger: try ledger(d, now: t), now: t)
        guard state.state == .due else { throw BookError.invalid("no break is due") }
        try store.run("INSERT INTO keep_going(day_id, at) VALUES (?,?)", [.text(d.id), .text(Clock.iso(t))])
    }

    /// The host's once-a-second step: a break whose time is up ends; with strict
    /// breaks a due break starts on its own. Runs on the open Day only.
    public func tickRest(now: Date) throws {
        guard let d = try currentDay(), d.openedAt <= now else { return }
        for b in try breaks(day: d.id) where b.end == nil && b.plannedEnd <= now.timeIntervalSince1970 {
            try store.run("UPDATE rest_break SET end_at = ?, ended_by = 'timer' WHERE id = ?",
                          [.text(Self.iso(b.plannedEnd)), .int(b.id)])
        }
        guard d.policy.breaks.strict else { return }
        let l = try ledger(d, now: now)
        let (_, state) = try runs(d, ledger: l, now: now)
        if state.state == .due, try !stop(d, ledger: l, now: now).locked {
            try takeBreak(at: now, origin: "strict")
        }
    }

    // MARK: End of day

    /// `HH:MM` as an instant of the Day: the first such local time after the release
    /// before the Day opened.
    public func finishInstant(_ clock: String, day d: DayRow) throws -> Double {
        guard let secs = EndOfDay.parseClock(clock) else { throw BookError.invalid("finish must be HH:MM, got \(clock)") }
        let from = try d.policy.release(atOrBefore: d.openedAt, tz: d.tz)
        let cal = d.policy.calendar(d.tz)
        var c = cal.dateComponents([.year, .month, .day], from: from)
        c.hour = Int(secs) / 3600
        c.minute = Int(secs) % 3600 / 60
        guard var at = cal.date(from: c) else { throw BookError.invalid("cannot place \(clock) in Day \(d.id)") }
        if at < from { at = cal.date(byAdding: .day, value: 1, to: at) ?? at }
        return at.timeIntervalSince1970
    }

    /// The finish proposed while a Day has none: the usual finish of its policy, as a
    /// soft stop. Yesterday's finish and its kind never carry over.
    public func proposedFinish(_ d: DayRow) throws -> (clock: String, mode: StopMode) {
        (d.policy.endOfDay.defaultFinish, d.policy.endOfDay.defaultMode)
    }

    func appendStop(_ d: DayRow, at t: Date, kind: StopAction.Kind, mode: StopMode? = nil, finish: Double? = nil,
                    note: String? = nil, origin: String) throws {
        try store.run("""
            INSERT INTO stop_action(day_id, at, kind, mode, finish_at, origin, recorded_at, note) VALUES (?,?,?,?,?,?,?,?)
            """, [.text(d.id), .text(Clock.iso(t)), .text(kind.rawValue), .text(mode?.rawValue),
                  .text(finish.map(Self.iso)), .text(origin), .text(Clock.iso()), .text(note)])
    }

    // MARK: Check-ins, and the Force Quit question's stored answers
    // The lock asked "Did you force-quit it to keep working?" until 26 November 2026 (backlog 149).
    // Its stored answers stay in the record and the export; nothing asks or answers it now.

    /// A check-in from the strip app: its launch instance and pid, timestamps only.
    public func recordCheckin(instance: String, pid: Int?, at t: Date) throws {
        try store.run("""
            INSERT INTO app_checkin(instance, pid, first_at, last_at) VALUES (?,?,?,?)
            ON CONFLICT(instance) DO UPDATE SET last_at = excluded.last_at
            """, [.text(instance), .int(pid), .text(Clock.iso(t)), .text(Clock.iso(t))])
    }

    func checkins() throws -> [AppCheckin] {
        try store.rows("SELECT instance, first_at, last_at FROM app_checkin").compactMap { r in
            guard let i = r["instance"] as? String, let f = Self.t(r["first_at"]), let l = Self.t(r["last_at"]) else { return nil }
            return AppCheckin(instance: i, first: f, last: l)
        }
    }

    public func lockAnswers(day: String) throws -> [LockAnswer] {
        try store.rows("SELECT * FROM lock_answer WHERE day_id = ? ORDER BY at", [.text(day)]).compactMap { r in
            guard let id = r["gap_id"] as? String, let l = Self.t(r["last_checkin"]), let n = Self.t(r["next_checkin"]),
                  let a = r["answer"] as? String, let at = Self.t(r["at"]) else { return nil }
            return LockAnswer(gap: CheckinGap(id: id, lastCheckin: l, nextCheckin: n), answer: a, at: at)
        }
    }

    /// Sets the finish (the bar's Confirm) or changes it: a time, a kind, or both, or
    /// no stop for this Day. A confirmed hard stop only moves earlier and stays a hard
    /// stop (backlog 149); anything else is refused. In a Day from before that rule,
    /// loosening a hard stop waits.
    public func setStop(mode: StopMode?, finish clock: String?, at t: Date = Date()) throws -> StopState {
        let d = try writableDay(at: t)
        let finish = try mode == .noStop ? nil : clock.map { try finishInstant($0, day: d) }
        let first = try stopActions(day: d.id).contains { $0.kind == .set } == false
        let now = try stop(d, ledger: try ledger(d, now: t), now: t)
        if d.policy.endOfDay.tightenOnly, now.mode == .hard {
            if let m = mode, m != .hard { throw BookError.invalid("a confirmed hard stop stays a hard stop today") }
            guard let f = finish, let held = now.finish, f < held else {
                throw BookError.invalid("a confirmed hard stop only moves earlier")
            }
        }
        // With no time named, a setting keeps the finish there is and changes its kind.
        if mode != .noStop && finish == nil && now.finish == nil { throw BookError.invalid("the finish needs a time") }
        try appendStop(d, at: t, kind: first ? .set : .change, mode: mode, finish: finish, origin: "manual")
        return try stop(d, ledger: try ledger(d, now: t), now: t)
    }

    /// Withdraws the hard stop just confirmed, or its last move earlier, while its
    /// `undo_s` run (backlog 145): the finish is what it was before.
    @discardableResult
    public func undoStop(at t: Date = Date()) throws -> StopState {
        let d = try writableDay(at: t)
        let now = try stop(d, ledger: try ledger(d, now: t), now: t)
        guard let until = now.undoUntil, t.timeIntervalSince1970 <= until else {
            throw BookError.invalid("no hard stop was confirmed in the last \(Int(d.policy.endOfDay.undoS)) seconds")
        }
        try appendStop(d, at: t, kind: .undo, origin: "manual")
        return try stop(d, ledger: try ledger(d, now: t), now: t)
    }

    /// Dismisses the reminder to set today's finish (backlog 138): the flag leaves the
    /// island's top row and the finish stays as it is, the usual one or none. Once only.
    @discardableResult
    public func dismissFinish(at t: Date = Date()) throws -> StopState {
        let d = try writableDay(at: t)
        if try !stopActions(day: d.id).contains(where: { $0.kind == .dismissed }) {
            try appendStop(d, at: t, kind: .dismissed, origin: "manual")
        }
        return try stop(d, ledger: try ledger(d, now: t), now: t)
    }

    /// More time, the answer to a soft stop's question: the finish moves to `minutes`
    /// from now, and the question returns then. Refused before the finish has come,
    /// under a hard stop, and once the day is stopped.
    @discardableResult
    public func stopMore(minutes: Double, at t: Date = Date()) throws -> StopState {
        guard minutes.isFinite, minutes > 0, minutes <= 24 * 60 else { throw BookError.invalid("more time is a number of minutes") }
        let d = try writableDay(at: t)
        let st = try stop(d, ledger: try ledger(d, now: t), now: t)
        guard st.mode == .soft, let f = st.finish, t.timeIntervalSince1970 >= f else {
            throw BookError.invalid("more time answers a soft stop whose finish has come; `stop set` changes the finish")
        }
        if st.stoppedAt != nil { throw BookError.invalid("the day is stopped; `stop resume` works some more") }
        try appendStop(d, at: t, kind: .more, finish: t.timeIntervalSince1970 + minutes * 60, origin: "manual")
        return try stop(d, ledger: try ledger(d, now: t), now: t)
    }

    /// Stop for today: a running interval ends, with no committed break after a
    /// Timebox, and Home reads "Done for today" until Work some more.
    @discardableResult
    public func stopForToday(at t: Date = Date()) throws -> StopState {
        let d = try writableDay(at: t)
        let ctx = try flowContext(d, now: t)
        let st = try stop(d, ledger: try ledger(d, now: t), now: t)
        if st.locked { throw BookError.invalid("the Day is locked") }
        if st.stoppedAt != nil { throw BookError.invalid("the day is stopped already") }
        if ctx.breakNow != nil { throw BookError.invalid("a break is running") }
        try refuseWhileAsked(ctx)
        try store.transaction {
            if let iv = ctx.running { try endInterval(iv, at: t.timeIntervalSince1970, by: "stop") }
            try appendStop(d, at: t, kind: .stopped, origin: "manual")
        }
        return try stop(d, ledger: try ledger(d, now: t), now: t)
    }

    /// Work some more, after Stop for today: the day goes on to a finish `minutes` from now.
    @discardableResult
    public func resumeDay(minutes: Double, at t: Date = Date()) throws -> StopState {
        guard minutes.isFinite, minutes > 0, minutes <= 24 * 60 else { throw BookError.invalid("more time is a number of minutes") }
        let d = try writableDay(at: t)
        guard try stop(d, ledger: try ledger(d, now: t), now: t).stoppedAt != nil else { throw BookError.invalid("the day is not stopped") }
        try appendStop(d, at: t, kind: .resumed, finish: t.timeIntervalSince1970 + minutes * 60, origin: "manual")
        return try stop(d, ledger: try ledger(d, now: t), now: t)
    }

    /// Lock now, during a hard stop's last minutes: the finish moves to this instant,
    /// which applies at once, as every earlier finish does.
    @discardableResult
    public func lockNow(at t: Date = Date()) throws -> StopState {
        let d = try writableDay(at: t)
        let st = try stop(d, ledger: try ledger(d, now: t), now: t)
        guard st.mode == .hard, st.finish != nil, !st.locked else { throw BookError.invalid("lock now belongs to a hard stop that has not locked") }
        try appendStop(d, at: t, kind: .change, finish: t.timeIntervalSince1970, origin: "manual")
        return try stop(d, ledger: try ledger(d, now: t), now: t)
    }

    /// Asks to unlock: the lock stays up for the wait, then lifts and the unlock is recorded.
    public func requestUnlock(at t: Date = Date()) throws -> StopState {
        let d = try writableDay(at: t)
        guard try stop(d, ledger: try ledger(d, now: t), now: t).locked else { throw BookError.invalid("the Day is not locked") }
        try appendStop(d, at: t, kind: .unlockRequest, origin: "manual")
        return try stop(d, ledger: try ledger(d, now: t), now: t)
    }

    /// Cancels a pending unlock or later finish; the lock stays.
    public func cancelStopWait(at t: Date = Date()) throws {
        let d = try writableDay(at: t)
        try appendStop(d, at: t, kind: .cancel, origin: "manual")
    }

    /// Unlocks recorded in the seven days up to `t`, across Days.
    public func unlocksInWeek(until t: Date) throws -> Int {
        var n = 0
        for d in try days() where d.openedAt > t.addingTimeInterval(-7 * 86_400) && d.openedAt <= t {
            let end = min(d.releasedAt ?? d.releaseAt, t)
            let s = EndOfDay.state(try stopActions(day: d.id), policy: d.policy.endOfDay, now: end.timeIntervalSince1970,
                                   windowEnd: end.timeIntervalSince1970,
                                   release: (d.releasedAt ?? d.releaseAt).timeIntervalSince1970, present: SpanSet())
            n += s.unlocks.count
        }
        return n
    }

    // MARK: Goals, reviews, names

    /// Sets a goal on a line, or a focus goal for the Day (`line` nil); it replaces
    /// the line's (or the Day's) earlier goal.
    @discardableResult
    public func setGoal(line ref: String?, kind: GoalRecord.Kind, targetS: Double, at t: Date = Date()) throws -> GoalRecord {
        guard targetS.isFinite && targetS > 0 else { throw BookError.invalid("a goal needs a positive target") }
        let d = try writableDay(at: t)
        let line = try ref.map { try resolveLine($0, day: d.id) }
        if line == nil && kind != .focus { throw BookError.invalid("a Day goal is a focus goal") }
        if let line, try !state(day: d.id).isOpen(line) { throw BookError.lineNotOpen(ref ?? "") }
        try store.transaction {
            try store.run("UPDATE goal SET cleared_at = ? WHERE day_id = ? AND line_id IS ? AND cleared_at IS NULL",
                          [.text(Clock.iso(t)), .text(d.id), .text(line)])
            try store.run("INSERT INTO goal(day_id, line_id, kind, target_s, set_at) VALUES (?,?,?,?,?)",
                          [.text(d.id), .text(line), .text(kind.rawValue), .double(targetS), .text(Clock.iso(t))])
        }
        return try goals(day: d.id).last!
    }

    public func clearGoal(line ref: String?, at t: Date = Date()) throws {
        let d = try writableDay(at: t)
        let line = try ref.map { try resolveLine($0, day: d.id) }
        try store.run("UPDATE goal SET cleared_at = ? WHERE day_id = ? AND line_id IS ? AND cleared_at IS NULL",
                      [.text(Clock.iso(t)), .text(d.id), .text(line)])
    }

    /// Records the run review's outcome (`kept` or `skipped`); either closes it.
    /// `day`, when given, is the Day the review was shown for: a review answered after
    /// that Day was released, or for another Day, fails instead of landing on the open one.
    public func review(run n: Int, outcome: String, day: String? = nil, at t: Date = Date()) throws {
        guard ["kept", "skipped"].contains(outcome) else { throw BookError.invalid("review outcome is kept or skipped") }
        // A review that names its Day is checked against that Day and opens none.
        let d = try day.map { try namedOpenDay($0, at: t) } ?? writableDay(at: t)
        try store.run("INSERT OR REPLACE INTO review(day_id, run_n, outcome, at) VALUES (?,?,?,?)",
                      [.text(d.id), .int(n), .text(outcome), .text(Clock.iso(t))])
    }

    public func rename(_ ref: String, to name: String, at t: Date = Date()) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw BookError.invalid("a line needs a name") }
        let d = try writableDay(at: t)
        let line = try resolveLine(ref, day: d.id)
        try store.run("UPDATE line SET name = ?, name_source = 'typed' WHERE id = ?", [.text(trimmed), .text(line)])
        // Sessions first: a group keeps its new name on later Days.
        if sessionsFirst(d) { try nameGroup(line: line, name: trimmed, at: t) }
    }

    /// Each line's name and how it was named: typed, the session title, the working
    /// directory, or the calendar event.
    public func lineNames(day: String, ledger l: DayLedger) throws -> [String: (name: String, source: String)] {
        var rows: [String: [String: Any]] = [:]
        for r in try store.rows("SELECT * FROM line WHERE day_id = ?", [.text(day)]) {
            if let id = r["id"] as? String { rows[id] = r }
        }
        var out: [String: (String, String)] = [:]
        // Sessions first: a line with sessions goes by the name of its own session, or of the
        // first that joined it, as the session's app shows that name now.
        let book = try self.day(id: day)
        let byName = book.map(sessionsFirst) ?? false
        let held = Dictionary(l.lines.map { ($0.id, $0.sessions) }, uniquingKeysWith: { a, _ in a })
        for (id, r) in rows {
            let source = r["name_source"] as? String ?? "session"
            if byName, let book, source != "calendar",
               let lead = try leadSession(line: id, sessions: held[id] ?? [], named: r["name_session"] as? String, day: book),
               let t = try store.rows("SELECT title FROM session WHERE id = ?", [.text(lead)]).first?["title"] as? String, !t.isEmpty {
                out[id] = (t, "session_title")
                continue
            }
            if let n = r["name"] as? String { out[id] = (n, source); continue }
            let s = try (r["name_session"] as? String).flatMap {
                try store.rows("SELECT title, cwd FROM session WHERE id = ?", [.text($0)]).first
            }
            if let t = s?["title"] as? String, !t.isEmpty { out[id] = (t, "session_title") }
            else if let c = s?["cwd"] as? String { out[id] = ((c as NSString).lastPathComponent, "working_directory") }
            else { out[id] = ("untitled", "none") }
        }
        return out
    }

    /// The session linked ones stand under: the one its line was made for, else the one
    /// its task was, else the first that joined the Day, by a prompt or by an interval
    /// picked on it, else the one worked in last (issue 185).
    func leadSession(line: String, sessions: [String], named: String?, day d: DayRow) throws -> String? {
        guard !sessions.isEmpty else { return nil }
        if let named, sessions.contains(named) { return named }
        if let own = try taskOfLine(line).flatMap({ try task($0) })?.session, sessions.contains(own) { return own }
        guard sessions.count > 1 else { return sessions.first }
        let joined = try actions(day: d.id).first { a in
            (a.kind == .attach || a.kind == .select) && a.line == line && a.session.map(sessions.contains) ?? false
        }
        return try joined?.session ?? lastWorkedIn(sessions, before: d.releasedAt ?? d.releaseAt) ?? sessions.first
    }

    /// Of these sessions, the one with the latest prompt; one archived since its last
    /// prompt comes after every other.
    func lastWorkedIn(_ sessions: [String], before end: Date) throws -> String? {
        let until = Store.Value.text(Clock.iso(end))
        var best: (open: Bool, at: String, session: String)?
        for sid in sessions {
            guard let at = try store.rows("SELECT max(ts) AS ts FROM prompt WHERE session_id = ? AND kind = 'human' AND ts < ?",
                                          [.text(sid), until]).first?["ts"] as? String else { continue }
            let archived = try !store.rows("""
                SELECT 1 AS n FROM session_close WHERE session_id = ? AND how = ? AND at >= ? AND at < ? LIMIT 1
                """, [.text(sid), .text(CloseHow.archived.rawValue), .text(at), until]).isEmpty
            if let b = best, (b.open ? 1 : 0, b.at) >= (archived ? 0 : 1, at) { continue }
            best = (!archived, at, sid)
        }
        return best?.session
    }

    // MARK: Recurring summaries

    /// Writes the missing summaries of released Days' lines, so averages read one
    /// table instead of replaying old Days. Each Day's missing rows are written in one
    /// transaction; a row already stored is never rewritten, and a Day left with some
    /// rows by an interrupted write gets the rest on the next call.
    public func ensureSummaries() throws {
        let missing = try store.rows("""
            SELECT DISTINCT l.day_id AS id FROM line l JOIN day d ON d.id = l.day_id
            WHERE d.released_at IS NOT NULL AND NOT EXISTS (SELECT 1 FROM line_summary s WHERE s.line_id = l.id)
            """).compactMap { $0["id"] as? String }
        for id in missing {
            guard let d = try day(id: id) else { continue }
            let l = try ledger(d, now: d.releasedAt ?? d.releaseAt)
            let names = try lineNames(day: id, ledger: l)
            let rows = try summaries(d, ledger: l)
            try store.transaction {
                for s in rows {
                    try store.run("""
                        INSERT OR IGNORE INTO line_summary(line_id, day_id, name, name_key, state, opened_at, closed_at, active_s, elapsed_s)
                        VALUES (?,?,?,?,?,?,?,?,?)
                        """, [.text(s.line), .text(id), .text(names[s.line]?.name ?? ""), .text(s.nameKey), .text(s.state),
                              .text(Self.iso(s.openedAt)), .text(s.closedAt.map(Self.iso)), .double(s.activeS), .double(s.elapsedS)])
                }
            }
        }
    }

    func summaries(_ d: DayRow, ledger l: DayLedger) throws -> [Averages.Summary] {
        let names = try lineNames(day: d.id, ledger: l)
        return l.lines.map { x in
            Averages.Summary(line: x.id, nameKey: Averages.nameKey(names[x.id]?.name ?? ""), state: x.state,
                             openedAt: x.openSpans.first?.start ?? l.window.start,
                             closedAt: x.state == "open" ? nil : x.openSpans.last?.end, activeS: x.activeS, elapsedS: x.elapsedS)
        }
    }

    func storedSummaries(excludingDay day: String) throws -> [Averages.Summary] {
        try store.rows("SELECT * FROM line_summary WHERE day_id <> ?", [.text(day)]).compactMap { r in
            guard let id = r["line_id"] as? String, let key = r["name_key"] as? String, let o = Self.t(r["opened_at"]) else { return nil }
            return Averages.Summary(line: id, nameKey: key, state: r["state"] as? String ?? "", openedAt: o,
                                    closedAt: Self.t(r["closed_at"]), activeS: r["active_s"] as? Double ?? 0,
                                    elapsedS: r["elapsed_s"] as? Double ?? 0)
        }
    }
}
