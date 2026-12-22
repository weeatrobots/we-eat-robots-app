import Foundation
import WERCore
import WERStrip

/// The first run's pages and states as stills, from invented folders and sessions.
@MainActor
enum OnboardingSamples {
    static let names = ["first", "first-setup", "first-ready", "loop",
                        "capture-folder", "capture-folders", "capture-scope", "capture-starting", "capture-stopped", "capture-replace",
                        "capture-plugin", "capture-plugin-off", "capture-session", "capture-reload", "capture-works",
                        "finish", "finish-hard", "finish-none", "finish-stopped",
                        "interval", "interval-stopped", "interval-started"]

    private static let home = URL(fileURLWithPath: "/Users/sample")
    private static let usual = "/Users/sample/.claude", work = "/Users/sample/.claude-work"

    static func model(_ name: String) -> OnboardingModel? {
        func made(_ step: OnboardingStep, _ scope: Scope.Reading = .folders([usual]), _ collector: CaptureFacts.Collector = .running,
                  plugin: ClaudeSetup.PluginState = .on, seen: SessionsSeen? = SessionsSeen(hooked: 1, name: "Tide chart colors"),
                  found: [String] = [usual], flow: Flow? = nil) -> OnboardingModel {
            OnboardingModel(step: step, facts: CaptureFacts(scope: scope, found: found, collector: collector, plugins: [usual: plugin], seen: seen),
                            home: home, flow: flow)
        }
        let stopped = CaptureFacts.Collector.failed("Capture stopped: collector pid 4321 no longer answers (noticed 14:05:12). "
                                                    + "Hooks spool until a collector starts; nothing is restarted by itself.")
        let noScope = CaptureFacts.Collector.failed("No readable scope")
        switch name {
        case "first": return made(.opening, .folders([usual]), .checking, seen: nil)
        case "first-setup": return made(.opening, .missing, noScope, seen: nil)
        case "first-ready": return made(.opening)
        case "loop": return made(.loop)
        case "capture-folder": return made(.capture, .missing, noScope, seen: nil)
        case "capture-folders": return made(.capture, .missing, noScope, seen: nil, found: [usual, work])
        case "capture-scope": return made(.capture, .unreadable, noScope, seen: nil)
        case "capture-starting": return made(.capture, .folders([usual]), .checking, seen: nil)
        case "capture-stopped": return made(.capture, .folders([usual]), stopped)
        case "capture-replace": return made(.capture, .folders([usual]), .otherBuild)
        case "capture-plugin": return made(.capture, plugin: .missing, seen: SessionsSeen(hooked: 0, silent: 1))
        case "capture-plugin-off": return made(.capture, plugin: .off, seen: SessionsSeen(hooked: 0, silent: 1))
        case "capture-session": return made(.capture, seen: SessionsSeen(hooked: 0))
        case "capture-reload": return made(.capture, seen: SessionsSeen(hooked: 0, silent: 2))
        case "capture-works": return made(.capture)
        case "finish": return made(.finish)
        case "finish-hard", "finish-none":
            let m = made(.finish)
            m.pick(kind: name == "finish-hard" ? "hard" : "none")
            return m
        case "finish-stopped": return made(.finish, .missing, noScope, seen: nil)
        case "interval": return made(.interval)
        case "interval-stopped": return made(.interval, .missing, noScope, seen: nil)
        case "interval-started": return made(.interval, flow: FlowSamples.sample("running")?.payload.flow)
        default: return nil
        }
    }
}
