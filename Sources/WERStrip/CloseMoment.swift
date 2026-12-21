import Foundation
import WERCore

/// A session or group that was just closed (backlog 125): what the closed island's row
/// shows for a moment. Closing takes work in progress down, and the app says so as it
/// happens.
public struct CloseMoment: Sendable, Equatable {
    public var line: String
    public var name: String
    public var app: String?
    /// The sessions open before the close, and now.
    public var openBefore: Int
    public var open: Int
    /// The row as it opens (the robot up, the count stepping) or as it stands before it
    /// closes (the name crossed out). The live island moves from one to the other; a
    /// still shows the one it is given.
    public var settled = false

    public init(line: String, name: String, app: String?, openBefore: Int, open: Int, settled: Bool = false) {
        self.line = line; self.name = name; self.app = app; self.openBefore = openBefore; self.open = open
        self.settled = settled
    }
}

public enum ClosePlan {
    /// How long the row stays, and when in it the name is crossed out and the count steps.
    public static let showS: Double = 2.6
    public static let settleS: Double = 0.7

    /// The moments the row may show in: never over a break's cover, the lock, or the finish.
    static let moments: Set<Flow.Moment> = [.home, .running, .grace, .presence, .nudge]

    /// The close between two payloads of the same Day: a session or group that is
    /// closed in the new one and was open in the old one. A first payload has nothing
    /// to compare with, so an app that starts shows no row for the day's earlier closes.
    public static func closed(from old: Flow?, to new: Flow) -> CloseMoment? {
        guard let old, old.countsSessions, new.countsSessions, moments.contains(new.moment) else { return nil }
        let wasOpen = Set(old.tasks.filter { SessionList.isUnit($0) && $0.closedAt == nil }.map(\.id))
        let closed = new.tasks.filter { SessionList.isUnit($0) && $0.closedAt != nil && wasOpen.contains($0.id) }
        guard let row = closed.max(by: { ($0.closedAt ?? 0) < ($1.closedAt ?? 0) }) else { return nil }
        let open = new.stack?.open ?? new.tasks.filter { SessionList.isUnit($0) && $0.closedAt == nil }.count
        let before = max(old.stack?.open ?? open + closed.count, open + 1)
        return CloseMoment(line: row.id, name: row.name, app: SessionList.app(row), openBefore: before, open: open)
    }
}
