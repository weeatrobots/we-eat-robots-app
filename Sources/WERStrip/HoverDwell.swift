import Foundation

/// Hover to expand: the pointer rests in a screen's hot zone for the dwell,
/// then that screen's strip expands; leaving the expanded panel collapses it.
/// The dwell lets a quick flick reach the menu bar or a window's tabs without
/// opening the panel. Screens are identified by display id.
public struct HoverDwell: Sendable {
    public enum Phase: Sendable, Equatable {
        case idle
        case dwelling(screen: UInt32, since: TimeInterval)
        case expanded(screen: UInt32)
    }

    public enum Action: Sendable, Equatable {
        case none
        /// Check again after this many seconds; the pointer may stop moving.
        case startTimer(TimeInterval)
        case cancelTimer
        case expand(screen: UInt32)
        case collapse(screen: UInt32)
    }

    public let dwell: TimeInterval
    public private(set) var phase: Phase = .idle

    public init(dwell: TimeInterval = 0.3) {
        self.dwell = dwell
    }

    /// The pointer moved; `zone` is the screen whose hot zone holds it, if any.
    public mutating func moved(zone: UInt32?, at time: TimeInterval) -> Action {
        switch phase {
        case .idle:
            guard let zone else { return .none }
            phase = .dwelling(screen: zone, since: time)
            return .startTimer(dwell)
        case .dwelling(let screen, let since):
            guard let zone else {
                phase = .idle
                return .cancelTimer
            }
            if zone != screen {
                phase = .dwelling(screen: zone, since: time)
                return .startTimer(dwell)
            }
            return settle(screen: screen, since: since, at: time)
        case .expanded:
            return .none
        }
    }

    /// The dwell timer fired; `zone` is where the pointer is now.
    public mutating func timerFired(zone: UInt32?, at time: TimeInterval) -> Action {
        guard case .dwelling(let screen, let since) = phase else { return .none }
        guard zone == screen else {
            phase = .idle
            return .none
        }
        return settle(screen: screen, since: since, at: time)
    }

    /// The pointer left the expanded panel (its tracking area).
    public mutating func exited(screen: UInt32) -> Action {
        guard phase == .expanded(screen: screen) else { return .none }
        phase = .idle
        return .collapse(screen: screen)
    }

    /// Debug driver: expand a screen's strip (nil: collapse) without a
    /// pointer. Expanding one screen means any other collapses; the window
    /// layer does that when it applies `.expand`.
    public mutating func force(expand screen: UInt32?) -> Action {
        if let screen {
            if phase == .expanded(screen: screen) { return .none }
            phase = .expanded(screen: screen)
            return .expand(screen: screen)
        }
        guard case .expanded(let current) = phase else { return .none }
        phase = .idle
        return .collapse(screen: current)
    }

    private mutating func settle(screen: UInt32, since: TimeInterval, at time: TimeInterval) -> Action {
        let waited = time - since
        if waited + 0.001 >= dwell {
            phase = .expanded(screen: screen)
            return .expand(screen: screen)
        }
        return .startTimer(dwell - waited)
    }
}
