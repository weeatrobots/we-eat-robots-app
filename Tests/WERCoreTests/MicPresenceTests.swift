import Foundation
import Testing
@testable import WERCore

// The microphone in use counts as presence (backlog 029; 054, a dictated Timebox once read
// as a departure).

private let bangkok = TimeZone(identifier: "Asia/Bangkok")!
/// A time on 2026-10-03 (UTC), or a full ISO instant.
private func at(_ s: String) -> Date { Clock.parse(s.contains("T") ? s + "Z" : "2026-10-03T\(s).000Z")! }
private func secs(_ s: String) -> Double { at(s).timeIntervalSince1970 }
private let early = Clock.parse("2026-10-01T00:00:00Z")!

private func book(_ env: TestEnv) throws -> DayBook {
    let b = try DayBook(store: env.store, paths: env.paths, now: early)
    b.timeZone = { bangkok }
    return b
}

/// Input every 30 seconds from `a` to `e` (inclusive), as the sampler records it.
private func typing(_ b: DayBook, _ a: String, _ e: String) throws {
    var t = at(a)
    while t <= at(e) {
        try b.recordSample(now: t, idleAny: 0, idleKey: 0, locked: false, displayAsleep: false)
        t = t.addingTimeInterval(30)
    }
}

/// Samples every two seconds from `a` to `e` with no input since `since`: the microphone
/// runs when `mic` is true, as it does while the person dictates.
private func quiet(_ b: DayBook, _ a: String, _ e: String, since: String, mic: Bool, locked: Bool = false) throws {
    var t = at(a)
    while t <= at(e) {
        let idle = t.timeIntervalSince(at(since))
        try b.recordSample(now: t, idleAny: idle, idleKey: idle, locked: locked, displayAsleep: false, micInUse: mic)
        t = t.addingTimeInterval(2)
    }
}

private func flow(_ b: DayBook, _ t: String) throws -> Flow { try #require(try b.strip(now: at(t)).flow) }

struct MicrophonePresence {
    /// 054: input stops three minutes before a Timebox's limit while the person dictates. The
    /// limit brings the grace and the committed break, with the rest the interval earned.
    @Test func dictationThroughATimeboxsLimitEndsInTheGraceAndTheCommittedBreak() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:12:00")
        try b.startInterval(mode: .timebox, minutes: 10, at: at("03:05:00"))
        try quiet(b, "03:12:02", "03:15:00", since: "03:12:00", mic: true)
        try b.tickFlow(now: at("03:15:00"))
        var f = try flow(b, "03:15:00")
        #expect(f.moment == .grace && f.interval?.graceUntil == secs("03:15:45"))
        try quiet(b, "03:15:02", "03:15:44", since: "03:12:00", mic: true)
        try b.tickFlow(now: at("03:15:45"))
        f = try flow(b, "03:15:46")
        #expect(f.lastInterval?.endedBy == "limit" && f.lastInterval?.end == secs("03:15:45"))
        // 15:45 of screen time from the Day's open owe 189 s; none of it repaid.
        let cb = try #require(f.breakNow)
        #expect(f.moment == .committedBreak && cb.kind == .committed)
        #expect(abs(cb.dueAtStartS - 189) < 0.5)
    }

    /// The same Timebox with the microphone off ends as a departure at the last input,
    /// and the time since repays the rest, as before.
    @Test func theSameStretchWithTheMicrophoneOffIsADeparture() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:12:00")
        try b.startInterval(mode: .timebox, minutes: 10, at: at("03:05:00"))
        try quiet(b, "03:12:02", "03:15:00", since: "03:12:00", mic: false)
        try b.tickFlow(now: at("03:15:00"))
        let f = try flow(b, "03:15:01")
        #expect(f.lastInterval?.endedBy == "departure" && f.lastInterval?.end == secs("03:12:00"))
        #expect(f.breakNow == nil && f.rest.dueS == 0)
        #expect(env.count("SELECT count(*) FROM presence_span WHERE kind = 'mic'") == 0)
    }

    /// Eight minutes of dictation inside a Sprint open no gap: input after it brings no
    /// presence question, and the stretch is screen time that earns rest.
    @Test func aGapWithTheMicrophoneOnOpensNoPresenceQuestion() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:10:00")
        try b.startInterval(mode: .sprint, minutes: 25, at: at("03:05:00"))
        try quiet(b, "03:10:02", "03:18:00", since: "03:10:00", mic: true)
        try typing(b, "03:18:30", "03:18:30")
        let f = try flow(b, "03:18:30")
        #expect(f.moment == .running && f.presence == nil)
        #expect(f.interval?.segments.map(\.kind) == [.main])
        #expect(abs(f.rest.dueS - 222) < 0.01)                       // 18:30 at the computer owe 222 s
    }

    /// With the microphone off the same stretch is a gap: input after it asks, and the
    /// gap earns nothing until the answer.
    @Test func aGapWithTheMicrophoneOffAsksAsBefore() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:10:00")
        try b.startInterval(mode: .sprint, minutes: 25, at: at("03:05:00"))
        try quiet(b, "03:10:02", "03:18:00", since: "03:10:00", mic: false)
        try typing(b, "03:18:30", "03:18:30")
        let f = try flow(b, "03:18:30")
        #expect(f.moment == .presence)
        #expect(f.presence?.from == secs("03:10:00") && f.presence?.to == secs("03:18:30"))
        #expect(abs(f.rest.dueS - 120) < 0.01)                       // ten minutes owed 120 s; the gap is pending
    }

    /// The microphone ending is like input stopping: two minutes after it a gap opens.
    @Test func aGapOpensFromTheMicrophonesEnd() throws {
        let env = try TestEnv()
        let b = try book(env)
        try typing(b, "03:00:00", "03:10:00")
        try b.startInterval(mode: .timebox, minutes: 20, at: at("03:05:00"))
        try quiet(b, "03:10:02", "03:14:00", since: "03:10:00", mic: true)
        try quiet(b, "03:14:02", "03:25:00", since: "03:10:00", mic: false)
        try b.tickFlow(now: at("03:25:00"))
        let f = try flow(b, "03:25:01")
        #expect(f.lastInterval?.endedBy == "departure" && f.lastInterval?.end == secs("03:14:00"))
    }

    /// A locked screen is away whatever the microphone does, and the microphone alone
    /// never opens a Day.
    @Test func theMicrophoneCountsNothingWhileLockedAndOpensNoDay() throws {
        let env = try TestEnv()
        let b = try book(env)
        // The last input lies before the book's floor: nothing opens the Day yet.
        try quiet(b, "02:00:00", "02:05:00", since: "2026-09-30T00:00:00", mic: true)
        #expect(try b.currentDay() == nil)
        #expect(env.count("SELECT count(*) FROM presence_span WHERE kind = 'mic'") == 1)
        try typing(b, "03:00:00", "03:10:00")
        try quiet(b, "03:10:02", "03:20:00", since: "03:10:00", mic: true, locked: true)
        #expect(env.count("SELECT count(*) FROM presence_span WHERE kind = 'mic'") == 1)
        let d = try #require(try b.currentDay())
        #expect(d.openedAt == at("03:00:00"))
    }

    /// The ledger's present time and the Today timeline read the microphone as presence.
    @Test func theLedgerCountsTheMicrophoneAsPresent() {
        let p = PresenceObservations(input: [Span(0, 0)], key: [Span(0, 0)], wakes: [500], locked: [Span(1500, 1600)],
                                     mic: [Span(400, 1000), Span(1400, 1700)])
        let present = Ledger.present(p, threshold: 120, window: Span(0, 3000))
        // Input to 120, the microphone from 400 to 1120 (no wake mask) and from 1400 to
        // 1820, less the lock.
        #expect(present.spans == [Span(0, 120), Span(400, 1120), Span(1400, 1500), Span(1600, 1820)])
    }

    /// Any app running input counts, a call app included; macOS's "Siri" listener does
    /// not. Without a process list, the default input device decides.
    @Test func everyAppCountsButTheSiriListener() {
        #expect(MicPresence.inUse(apps: ["com.example.dictation"], deviceRunning: true))
        #expect(MicPresence.inUse(apps: ["us.zoom.xos", "com.apple.CoreSpeech"], deviceRunning: false))
        #expect(!MicPresence.inUse(apps: ["com.apple.CoreSpeech"], deviceRunning: false))
        #expect(!MicPresence.inUse(apps: ["com.apple.CoreSpeech"], deviceRunning: true))
        // The screen recording service holds the microphone with nobody there (backlog 173);
        // an app beside it still counts.
        #expect(!MicPresence.inUse(apps: ["com.apple.replayd"], deviceRunning: true))
        #expect(MicPresence.counted(apps: ["com.apple.replayd", "com.example.dictation"]) == ["com.example.dictation"])
        #expect(!MicPresence.inUse(apps: [], deviceRunning: true))
        #expect(MicPresence.inUse(apps: nil, deviceRunning: true) && !MicPresence.inUse(apps: nil, deviceRunning: false))
        #expect(MicPresence.counted(apps: ["com.apple.CoreSpeech", "us.zoom.xos"]) == ["us.zoom.xos"])
    }

    /// The rule alone: the microphone joins input into one block and leaves `inputs`
    /// (what break ends and the finish question wait on) as the input it was.
    @Test func theMicrophoneJoinsBlocksButIsNoInput() {
        let i = Rhythm.Input(window: Span(0, 1000), input: [Span(0, 100), Span(900, 900)], running: Span(50, 1000),
                             mic: [Span(150, 800)])
        let s = Rhythm.spans(i)
        #expect(s.gaps.isEmpty && s.question == nil && s.screen.spans == [Span(0, 1000)])
        #expect(s.inputs == [Span(0, 100), Span(900, 900)])
        let off = Rhythm.spans(Rhythm.Input(window: Span(0, 1000), input: [Span(0, 100), Span(900, 900)], running: Span(50, 1000)))
        #expect(off.question?.span == Span(100, 900))
    }
}
