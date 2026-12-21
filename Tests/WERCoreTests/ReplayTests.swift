import Foundation
import Testing
@testable import WERCore

/// Replays a recorded snapshot (spikes/hooks/out/replay-snapshot/, not part of the
/// repository) through the chaining and compares every trail with the spike analyzer's.
/// Without the snapshot the test is off during development and fails when
/// WER_ACCEPTANCE=1 is set.
struct Replay {
    static let dir = TestEnv.repoRoot.appendingPathComponent("spikes/hooks/out/replay-snapshot")
    static let present = FileManager.default.fileExists(atPath: dir.appendingPathComponent("manifest.json").path)
    static let acceptance = ProcessInfo.processInfo.environment["WER_ACCEPTANCE"] == "1"

    struct OracleTrail: Decodable {
        let pids: [Int]
        let sessions: [String]
        let links: [Link]
    }

    @Test(.enabled(if: present || acceptance))
    func trailsMatchTheAnalyzer() throws {
        try #require(Replay.present, "replay snapshot missing at \(Replay.dir.path)")
        let lines = try Data(contentsOf: Replay.dir.appendingPathComponent("events.jsonl")).split(separator: 0x0A)
        let events: [ChainEvent] = lines.compactMap { line in
            guard let o = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  let sid = o["session_id"] as? String else { return nil }
            return ChainEvent(ts: o["ts"] as? String ?? "", kind: o["event"] as? String ?? "", sessionId: sid,
                              pid: o["pid"] as? Int, source: o["source"] as? String, reason: o["reason"] as? String,
                              agentId: o["agent_id"] as? String)
        }
        let forksObj = try JSONSerialization.jsonObject(with: Data(contentsOf: Replay.dir.appendingPathComponent("forks.json")))
            as? [String: [String: Any]] ?? [:]
        var parents: [String: String] = [:]
        for (child, info) in forksObj {
            let candidates = (info["candidates"] as? [String: [String]] ?? [:]).mapValues(\.count)
            if let p = Chaining.forkParent(child: child, shared: candidates) { parents[child] = p }
        }
        struct OracleFile: Decodable { let trails: [OracleTrail] }
        let oracle = try JSONDecoder().decode(OracleFile.self,
                                              from: Data(contentsOf: Replay.dir.appendingPathComponent("oracle.json"))).trails

        let replayed = Chaining.trails(events, forkParents: parents)
        print("replay: \(lines.count) events, \(events.filter { $0.agentId != nil }.count) from subagents, "
              + "\(replayed.count) trails against \(oracle.count), \(parents.count) fork(s)")

        let mine = Dictionary(uniqueKeysWithValues: replayed.map { (Set($0.sessions), $0) })
        let theirs = Dictionary(uniqueKeysWithValues: oracle.map { (Set($0.sessions), $0) })
        #expect(Set(mine.keys) == Set(theirs.keys))
        for (key, o) in theirs {
            guard let t = mine[key] else { continue }
            #expect(t.sessions == o.sessions)
            #expect(t.pids == o.pids)
            #expect(t.links == o.links)
        }
        #expect(replayed.flatMap(\.links).filter { $0.type == "fork" }.count
                == oracle.flatMap(\.links).filter { $0.type == "fork" }.count)
        let agentOnly = Set(events.filter { $0.agentId != nil }.map(\.sessionId))
            .subtracting(events.filter { $0.agentId == nil }.map(\.sessionId))
        #expect(replayed.allSatisfy { Set($0.sessions).isDisjoint(with: agentOnly) })
    }
}
