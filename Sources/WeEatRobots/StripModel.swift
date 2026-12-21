import Foundation
import Observation
import WERCore
import WERStrip

/// The app's view of the Day: the collector's latest `strip` payload and the snapshot
/// drawn from it, refreshed once a second over the socket. Commands go to the
/// collector and the next payload shows their effect; the app holds no Day state of
/// its own, so a relaunch shows the same break, lock or wait.
@MainActor
@Observable
final class StripModel {
    let socketPath: String
    private(set) var payload: StripPayload?
    private(set) var snapshot: StripSnapshot
    /// The collector's last error, or why it could not be reached; shown, never hidden.
    private(set) var problem: String?
    var expandedScreen: UInt32?
    /// Screens whose collapsed island has its lanes folded away, the pointer being near.
    var foldedScreens: Set<UInt32> = []
    /// Screens whose line past its target is pulled back into the island, the pointer being near (backlog 111).
    var overFoldedScreens: Set<UInt32> = []
    /// Each screen's open content height under the headroom, as its island measured it.
    var contentHeights: [UInt32: Double] = [:]
    /// How far right of the notch each screen's open island is centered, as its window
    /// is placed: half a notice's panel while one is out (backlog 137).
    var openShifts: [UInt32: Double] = [:]
    /// What the open island holds that is not the Day's: the page, Preparation's form.
    let ui = IslandUI()
    /// Dev enforcement only: Escape hides the covers until this instant. The stored
    /// break or lock is untouched.
    var coversHiddenUntil: Date?
    /// The keys and clicks the recovery break's cover took itself, and Continue break
    /// pressed on it, so the cover asks and lets go without the collector.
    var recoverySeen: CoverPlan.RecoveryInput?
    private let queue = DispatchQueue(label: "we-eat-robots.socket")
    private var inFlight = false
    /// This launch's id: each poll is a check-in under it, so the collector can tell a
    /// reopening (a new id) from a stall or slow poll of the same run. Timestamps only.
    let instance = UUID().uuidString
    /// Dev only: samples played in place of the collector's payload (`WER_ISLAND_SAMPLES`).
    private let player = SamplePlayer.fromEnvironment()

    init(socketPath: String, payload: StripPayload? = nil) {
        self.socketPath = socketPath
        self.payload = payload
        let empty = StripPayload.empty(now: Date().timeIntervalSince1970,
                                       settings: .init(breaks: BreakPolicy(), enforcement: "dev",
                                                       reportStart: "09:00", reportEnd: "18:00"))
        snapshot = StripSnapshot(payload ?? empty)
    }

    /// A session or group was closed between the last payload and this one (backlog
    /// 125): the island celebrates it for a moment, then lets go. Nothing is stored.
    private func noteClose(in p: StripPayload) {
        guard payload?.day?.id == p.day?.id, let new = p.flow, let m = ClosePlan.closed(from: payload?.flow, to: new) else { return }
        celebrate(m)
    }

    func celebrate(_ m: CloseMoment) {
        ui.closeMoment = m
        DispatchQueue.main.asyncAfter(deadline: .now() + ClosePlan.settleS) { [weak self] in
            MainActor.assumeIsolated { if self?.ui.closeMoment == m { self?.ui.closeMoment?.settled = true } }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + ClosePlan.showS) { [weak self] in
            MainActor.assumeIsolated { if self?.ui.closeMoment?.line == m.line { self?.ui.closeMoment = nil } }
        }
    }

    /// Fixed payload for stills; nothing is polled.
    func show(_ p: StripPayload) {
        noteClose(in: p)
        payload = p
        snapshot = StripSnapshot(p)
    }

    func poll() {
        if let player {
            show(player.payload(at: Date()))
            return
        }
        guard !inFlight else { return }
        inFlight = true
        let path = socketPath
        let poll: [String: Any] = ["cmd": "strip", "client": ["instance": instance, "pid": Int(getpid())]]
        queue.async {
            let result = Result { try Self.request(path, poll) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.inFlight = false
                    switch result {
                    case .success(let data):
                        do {
                            let p = try JSONDecoder().decode(StripPayload.self, from: data)
                            self.noteClose(in: p)
                            self.payload = p
                            self.snapshot = StripSnapshot(p)
                            if self.problem?.hasPrefix("collector") == true { self.problem = nil }
                        } catch {
                            self.problem = "collector reply unreadable: \(error)"
                        }
                    case .failure(let e):
                        self.problem = "collector: \(e)"
                    }
                }
            }
        }
    }

    /// Sends a command; a refusal (a strict break ended without confirmation, a line
    /// that is not open) comes back as the problem line, and the strip polls again.
    /// `then` gets the collector's reply to a command that succeeded.
    func send(_ request: [String: Any], then: (@MainActor @Sendable ([String: Any]) -> Void)? = nil) {
        let path = socketPath
        Log.line("send \(request["cmd"] ?? "?") \(request["action"] ?? "")")
        UsageTracker.shared.command(request)
        if player != nil { return }
        queue.async {
            let result = Result { try Self.request(path, request) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if case .failure(let e) = result {
                        // A refusal answers the click and goes away by itself.
                        let text = "\(e)"
                        self.problem = text
                        Log.line("refused: \(e)")
                        DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                            MainActor.assumeIsolated { if self.problem == text { self.problem = nil } }
                        }
                    } else if self.problem?.hasPrefix("collector") == false {
                        self.problem = nil
                    }
                    if let then, case .success(let data) = result,
                       let reply = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { then(reply) }
                    self.poll()
                }
            }
        }
    }

    struct Refused: Error, CustomStringConvertible { let description: String }

    nonisolated static func request(_ path: String, _ obj: [String: Any]) throws -> Data {
        let line = try JSONSerialization.data(withJSONObject: obj) + Data("\n".utf8)
        let reply = try LocalSocket.request(path, line, timeout: 5)
        if let o = try? JSONSerialization.jsonObject(with: reply) as? [String: Any], let e = o["error"] as? String {
            throw Refused(description: e)
        }
        return reply
    }
}

enum Log {
    static func line(_ s: String) {
        print("[\(Date().formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)))] \(s)")
    }
}

/// The open island's own state. Nothing here is the Day's: a relaunch starts it
/// fresh, and every choice reaches the collector as a command.
@MainActor
@Observable
final class IslandUI {
    /// The moment itself; the next interval's setup over a running meeting; a stop's last
    /// minutes; and Settings.
    enum Page: Equatable { case moment, preparation, hardStop, settings }
    enum PrepKind: Hashable { case interval, timebox, coordination }

    var page: Page = .moment

    // The next interval, loaded from the collector's defaults when the island opens.
    var prepLine: String?
    /// The field's text: a query while it is typed, and the name of a new session.
    var prepNewTask = "" { didSet { if prepNewTask != oldValue { prepMatch = 0 } } }
    /// A name with no session yet.
    var prepEarlier: String?
    /// The picked row among the field's matches.
    var prepMatch = 0
    /// The setup was opened from the keyboard: its field takes the cursor.
    var prepFocus = 0
    var prepKind: PrepKind = .interval
    var prepMode: Flow.Mode { prepKind == .timebox ? .timebox : .sprint }
    var prepMinutes: Double = 25
    /// The row under the pointer.
    var prepHover: String?
    /// The block of the day opened on Home (`Breakdown.id`); nil shows the interval
    /// that just ended until it is put away.
    var dayPick: String?
    /// The session under the pointer in an open block's key, by its line.
    var keyHover: String?
    /// The session Home asks about before it is marked done.
    var doneAsk: DoneAsk?

    struct DoneAsk: Equatable {
        var line: String
        /// One of linked sessions, by its id; nil is the whole line.
        var session: String?
        var name: String
        /// "Don't ask again" is ticked.
        var never = false
    }

    /// The finish bar's time (minutes after midnight) and kind while they are being set.
    var finishDraft: Int?
    var finishKind: String?
    /// The stop whose last minutes were shown, by its instant.
    var hardStopSeen: Double?
    /// The meeting whose notice was answered with Not now.
    var meetingSeen: String?

    /// An interval's timer counts up; a click switches it to the time left to the target.
    var sprintCountsDown = false
    /// "Left at": the chosen instant, per question.
    var leftAt: [String: Double] = [:]
    /// Counts the changes that move Settings' rows, so the island measures its height again.
    var settingsStamp = 0
    /// What stands beside the notch while an interval runs (`collapsedFace` in the defaults).
    var collapsedFace: CompactFace = .ring
    /// The pointer is on the top row's robot: the one-line name is out beside it.
    var robotHover = false

    /// The offer's mode and length as changed in its choice, for the offer they belong to.
    var offerChoice: OfferPlan.Choice?
    /// A session was just closed: the closed island's row and the happy robot (backlog 125).
    var closeMoment: CloseMoment?
    /// An interval just reached its target: the closed island's row (backlog 143).
    var targetMoment: TargetMoment?
    /// The interval whose result was put away, by its id (`wrapUpSeen` in the defaults).
    var wrapUpSeen: Int?
    /// Breaks are committed ones (`breakCommitted` in the defaults).
    var breakCommitted = false
    /// A running interval's end while it is being set on its line: the total length
    /// the handle stands at, the interval it belongs to, and how far the line reaches.
    var endDraft: Double?
    var endDraftFor: Int?
    var endReach: Double = 0

    /// Loads the next interval: what the collector proposes.
    func load(_ d: Flow.PrepDefaults) {
        prepLine = d.line
        prepEarlier = d.line == nil ? d.task : nil
        prepNewTask = ""
        prepMatch = 0
        prepKind = d.mode == .timebox ? .timebox : .interval
        prepMinutes = max(5, (d.plannedS / 60).rounded())
    }

    /// The setup with the cursor in its field, over a running meeting too.
    func openPreparation(_ d: Flow.PrepDefaults, focus: Bool = true) {
        load(d)
        if focus { prepFocus += 1 }
        page = .preparation
    }

    /// The moment moved on, or an interval started: back to the moment's own view.
    func leave() {
        page = .moment
        reset()
    }

    /// The island closed: its passing state goes.
    func reset() {
        if page != .hardStop { page = .moment }
        prepNewTask = ""
        prepFocus = 0
        prepHover = nil
        dayPick = nil
        keyHover = nil
        doneAsk = nil
        finishDraft = nil
        finishKind = nil
        robotHover = false
        endDraft = nil
        endDraftFor = nil
        endReach = 0
    }
}
