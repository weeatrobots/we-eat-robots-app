import Foundation
import WERCore

/// Dev only: plays `FlowSamples` through the live island in place of the collector's
/// payload, so hovering, self-opening and the moments' sizes can be checked with no
/// engine. `WER_ISLAND_SAMPLES="home:8,presence:10,timebox:10"` shows each sample for
/// its seconds, moved to the present, and stays on the last. Commands are logged and
/// go nowhere. A committed break is never played: its cover belongs to stills.
@MainActor
final class SamplePlayer {
    private struct Step { let name: String; let seconds: Double }

    private let steps: [Step]
    private let started = Date()
    private var shown: (index: Int, payload: StripPayload)?

    private init(steps: [Step]) { self.steps = steps }

    static func fromEnvironment() -> SamplePlayer? {
        guard let spec = ProcessInfo.processInfo.environment["WER_ISLAND_SAMPLES"], !spec.isEmpty else { return nil }
        let steps = spec.split(separator: ",").compactMap { part -> Step? in
            let bits = part.split(separator: ":")
            guard let name = bits.first.map(String.init), let p = FlowSamples.sample(name)?.payload,
                  p.flow?.moment != .committedBreak, p.flow?.moment != .lock else { return nil }
            return Step(name: name, seconds: bits.count > 1 ? Double(bits[1]) ?? 10 : 10)
        }
        guard !steps.isEmpty else { return nil }
        Log.line("samples: playing \(steps.map { "\($0.name) \(Int($0.seconds))s" }.joined(separator: ", ")) in place of the collector")
        return SamplePlayer(steps: steps)
    }

    func payload(at now: Date) -> StripPayload {
        var elapsed = now.timeIntervalSince(started)
        var index = steps.count - 1
        var stepStart = started
        for (i, s) in steps.enumerated() {
            if elapsed < s.seconds || i == steps.count - 1 { index = i; break }
            elapsed -= s.seconds
            stepStart = stepStart.addingTimeInterval(s.seconds)
        }
        if shown?.index != index, let sample = FlowSamples.sample(steps[index].name) {
            Log.line("samples: \(steps[index].name)")
            shown = (index, Self.moved(sample.payload, by: stepStart.timeIntervalSince1970 - sample.payload.now))
        }
        var p = shown!.payload
        p.now = now.timeIntervalSince1970
        return p
    }

    /// The payload with every instant moved by `delta`, through its own coding: any
    /// number large enough to be an instant is one.
    static func moved(_ p: StripPayload, by delta: Double) -> StripPayload {
        func shift(_ v: Any) -> Any {
            if let d = v as? [String: Any] { return d.mapValues(shift) }
            if let a = v as? [Any] { return a.map(shift) }
            if let n = v as? NSNumber, !(v is Bool), n.doubleValue > 1_000_000_000 { return n.doubleValue + delta }
            return v
        }
        guard let obj = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(p)),
              let data = try? JSONSerialization.data(withJSONObject: shift(obj)),
              let out = try? JSONDecoder().decode(StripPayload.self, from: data) else { return p }
        return out
    }
}
