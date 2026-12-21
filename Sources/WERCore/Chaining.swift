import Foundation

/// The fields chaining reads from one hook event.
public struct ChainEvent: Sendable, Equatable, Identifiable {
    /// Position in the input; unique within one `trails` call.
    public var id: String { "\(ts)|\(kind)|\(sessionId)|\(pid ?? -1)|\(source ?? "")|\(reason ?? "")|\(seq)" }
    public var seq: Int = 0
    public let ts: String
    public let kind: String
    public let sessionId: String
    public let pid: Int?
    public let source: String?
    /// `SessionEnd` reason.
    public let reason: String?
    public let agentId: String?
    /// The `claude` process's start time, when the hook could read it.
    public let processStart: String?

    public init(ts: String, kind: String, sessionId: String, pid: Int?, source: String?, reason: String? = nil,
                agentId: String?, processStart: String? = nil) {
        self.ts = ts; self.kind = kind; self.sessionId = sessionId
        self.pid = pid; self.source = source; self.reason = reason
        self.agentId = agentId; self.processStart = processStart
    }
}

/// How one session joined its trail. Types follow the spike analyzer: startup,
/// compact, clear, resume (a new process on the same id), resume_in_process
/// (`/resume` inside a running process), fork, and any other `SessionStart` source.
public struct Link: Sendable, Equatable, Codable {
    public let type: String
    public let from: String?
    public let to: String?
    public let session: String?
    public let pid: Int?
    public let priorPid: Int?

    enum CodingKeys: String, CodingKey { case type, from, to, session, pid, priorPid = "prior_pid" }

    public init(type: String, from: String? = nil, to: String? = nil, session: String? = nil,
                pid: Int?, priorPid: Int? = nil) {
        self.type = type; self.from = from; self.to = to; self.session = session
        self.pid = pid; self.priorPid = priorPid
    }
}

/// Sessions linked by a shared process, a shared session id, or a fork parent.
public struct Trail: Sendable, Equatable {
    public let pids: [Int]
    public let sessions: [String]
    public let links: [Link]
}

public enum Chaining {
    /// Groups events into trails. Subagent events (with an `agent_id`) take no part.
    /// `/clear`, compact and in-process `/resume` share a process instance; resume and
    /// continue share a session id; a fork joins its parent through `forkParents`.
    /// A process id the system reuses is a new instance (see `instances`).
    public static func trails(_ all: [ChainEvent], forkParents: [String: String]) -> [Trail] {
        let events = all.enumerated().compactMap { i, e -> ChainEvent? in
            guard e.agentId == nil else { return nil }
            var e = e
            e.seq = i
            return e
        }
        let instance = instances(events)
        var parent: [String: String] = [:]
        func find(_ x: String) -> String {
            var x = x
            if parent[x] == nil { parent[x] = x }
            while parent[x]! != x {
                parent[x] = parent[parent[x]!]!
                x = parent[x]!
            }
            return x
        }
        func union(_ a: String, _ b: String) { parent[find(a)] = find(b) }
        func node(_ e: ChainEvent) -> String { e.pid.map { "p\($0)#\(instance[e.id] ?? 0)" } ?? "s\(e.sessionId)" }

        var nodesBySession: [String: Set<String>] = [:]
        for e in events {
            _ = find(node(e))
            nodesBySession[e.sessionId, default: []].insert(node(e))
        }
        for nodes in nodesBySession.values {
            let list = Array(nodes)
            for other in list.dropFirst() { union(list[0], other) }
        }
        for (child, par) in forkParents {
            for a in nodesBySession[child] ?? [] {
                for b in nodesBySession[par] ?? [] { union(a, b) }
            }
        }
        var groups: [String: [ChainEvent]] = [:]
        for e in events { groups[find(node(e)), default: []].append(e) }

        return groups.values.map { trail(from: $0, forkParents: forkParents, instance: instance) }
            .sorted { ($0.sessions.first ?? "") < ($1.sessions.first ?? "") }
    }

    /// A `SessionEnd` and the `SessionStart` that replaces it can share a millisecond,
    /// and async hooks arrive in either order, so on a tie the end sorts first.
    static func ordered(_ events: [ChainEvent]) -> [ChainEvent] {
        events.enumerated().sorted { a, b in
            if a.element.ts != b.element.ts { return a.element.ts < b.element.ts }
            let ra = a.element.kind == "SessionEnd" ? 0 : 1
            let rb = b.element.kind == "SessionEnd" ? 0 : 1
            return ra != rb ? ra < rb : a.offset < b.offset
        }.map(\.element)
    }

    /// Which instance of its process id each event belongs to. With a recorded start
    /// time the instance is pid plus start. Without one, a `SessionStart` continues the
    /// running instance only for compact, for `/clear` and for `/resume` straight after
    /// the matching `SessionEnd`; any other start (startup, a resume or fork in a new
    /// process, a start after the process ended) begins a new instance.
    static func instances(_ events: [ChainEvent]) -> [ChainEvent.ID: Int] {
        var result: [ChainEvent.ID: Int] = [:]
        var count: [Int: Int] = [:]
        var last: [Int: ChainEvent] = [:]
        var startIndex: [String: Int] = [:]
        for e in ordered(events) {
            guard let pid = e.pid else { continue }
            if let start = e.processStart {
                let key = "\(pid)@\(start)"
                if startIndex[key] == nil { startIndex[key] = startIndex.count + 1_000_000 }
                result[e.id] = startIndex[key]
                continue
            }
            if e.kind == "SessionStart" {
                let prev = last[pid]
                let continues: Bool
                switch e.source {
                case "compact": continues = prev != nil
                case "clear": continues = prev?.kind == "SessionEnd" && prev?.reason == "clear"
                case "resume": continues = prev?.kind == "SessionEnd" && prev?.reason == "resume"
                default: continues = false
                }
                if !continues { count[pid, default: -1] += 1 }
            } else if count[pid] == nil {
                count[pid] = 0
            }
            result[e.id] = count[pid] ?? 0
            last[pid] = e
        }
        return result
    }

    private static func trail(from group: [ChainEvent], forkParents: [String: String],
                              instance: [ChainEvent.ID: Int]) -> Trail {
        let evs = ordered(group)
        struct Proc: Equatable { let pid: Int?; let n: Int }
        func proc(_ e: ChainEvent) -> Proc { Proc(pid: e.pid, n: instance[e.id] ?? 0) }
        var procOrder: [Proc] = []
        for e in evs where !procOrder.contains(proc(e)) { procOrder.append(proc(e)) }
        var pidOrder: [Int?] = []
        for p in procOrder where !pidOrder.contains(where: { $0 == p.pid }) { pidOrder.append(p.pid) }
        var sessions: [String] = []
        for e in evs where !sessions.contains(e.sessionId) { sessions.append(e.sessionId) }

        var links: [Link] = []
        var seen: [String: Int] = [:]
        for p in procOrder {
            let pid = p.pid
            var current: String?
            for e in evs where proc(e) == p {
                let sid = e.sessionId
                if e.kind == "SessionStart" {
                    switch e.source {
                    case "clear":
                        links.append(Link(type: "clear", from: current, to: sid, pid: pid))
                    case "compact":
                        links.append(Link(type: "compact", session: sid, pid: pid))
                    case "fork":
                        links.append(Link(type: "fork", from: forkParents[sid], to: sid, pid: pid))
                    case "resume" where current != nil && current != sid:
                        links.append(Link(type: "resume_in_process", from: current, to: sid, pid: pid))
                    case "resume":
                        links.append(Link(type: "resume", session: sid, pid: pid, priorPid: seen[sid]))
                    default:
                        links.append(Link(type: e.source ?? "unknown", session: sid, pid: pid))
                    }
                    current = sid
                }
                if let pid { seen[sid] = pid }
            }
        }
        return Trail(pids: pidOrder.compactMap { $0 }, sessions: sessions, links: links)
    }

    /// The candidate sharing the most transcript record ids with the child, if any shares one.
    public static func forkParent(child: String, shared: [String: Int]) -> String? {
        shared.filter { $0.key != child && $0.value > 0 }
            .max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }?.key
    }
}
