import Foundation

/// A half-open stretch of time `[start, end)` in seconds since 1970.
public struct Span: Sendable, Equatable, Codable {
    public var start: Double
    public var end: Double

    public init(_ start: Double, _ end: Double) {
        self.start = start
        self.end = end
    }

    public var length: Double { max(0, end - start) }
}

/// Disjoint, sorted spans and the set operations the ledger needs.
public struct SpanSet: Sendable, Equatable {
    public private(set) var spans: [Span]

    public init(_ spans: [Span] = []) {
        let sorted = spans.filter { $0.end > $0.start }.sorted { $0.start < $1.start }
        var out: [Span] = []
        for s in sorted {
            if let last = out.last, s.start <= last.end {
                out[out.count - 1].end = max(last.end, s.end)
            } else {
                out.append(s)
            }
        }
        self.spans = out
    }

    public var total: Double { spans.reduce(0) { $0 + $1.length } }

    public func union(_ other: SpanSet) -> SpanSet { SpanSet(spans + other.spans) }

    public func intersect(_ other: SpanSet) -> SpanSet {
        var out: [Span] = []
        var i = 0, j = 0
        let a = spans, b = other.spans
        while i < a.count && j < b.count {
            let s = max(a[i].start, b[j].start), e = min(a[i].end, b[j].end)
            if e > s { out.append(Span(s, e)) }
            if a[i].end < b[j].end { i += 1 } else { j += 1 }
        }
        return SpanSet(out)
    }

    public func subtract(_ other: SpanSet) -> SpanSet {
        var out: [Span] = []
        for s in spans {
            var pieces = [s]
            for o in other.spans where o.end > s.start && o.start < s.end {
                pieces = pieces.flatMap { p -> [Span] in
                    guard o.end > p.start && o.start < p.end else { return [p] }
                    return [Span(p.start, o.start), Span(o.end, p.end)].filter { $0.end > $0.start }
                }
            }
            out += pieces
        }
        return SpanSet(out)
    }

    public func clipped(to window: Span) -> SpanSet { intersect(SpanSet([window])) }

    public func contains(_ t: Double) -> Bool { spans.contains { $0.start <= t && t < $0.end } }
}
