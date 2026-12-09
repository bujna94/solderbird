import PCBCore

/// Joins open paths whose ends meet into closed loops.
///
/// CAD tools usually draw an outline as separate lines and arcs in no
/// particular order or direction, with ends that agree only to the precision
/// the file was written with. Ends within `tolerance` of each other are
/// treated as one vertex, and loops are traced through the resulting graph.
struct LoopChainer {
    var tolerance: Double

    struct Result {
        var loops: [Path] = []
        /// Paths that couldn't be part of any loop.
        var openPathCount = 0
        /// Paths dropped because another path already covers the same curve.
        var duplicateCount = 0
        /// Whether some vertex joins more than two paths, so the tracing had to
        /// guess which way the outline goes.
        var hasBranches = false
    }

    func chain(_ paths: [Path]) -> Result {
        var result = Result()
        var vertices = VertexIndex(tolerance: tolerance)

        struct Edge {
            var path: Path
            var start: Int
            var end: Int
            var isAlive = true
        }
        var edges: [Edge] = []
        for path in paths {
            if path.isClosed || (path.primitives.count > 1 && path.start.distance(to: path.end) <= tolerance) {
                result.loops.append(path)
                continue
            }
            let start = vertices.vertex(near: path.start)
            let end = vertices.vertex(near: path.end)
            if start == end {
                // Ends that meet within tolerance: a nearly full arc, or a
                // line too short to matter.
                if path.primitives.contains(where: { if case .arc = $0 { true } else { false } }) {
                    result.loops.append(path)
                }
                continue
            }
            edges.append(Edge(path: path, start: start, end: end))
        }

        // The same curve drawn twice (common after copy-paste, or when an
        // outline sits on two layers) would otherwise leave a branch at both
        // its ends.
        var seen: [VertexPair: [Int]] = [:]
        for index in edges.indices {
            let pair = VertexPair(edges[index].start, edges[index].end)
            let midpoint = edges[index].path.midpoint
            if seen[pair, default: []].contains(where: { edges[$0].path.midpoint.distance(to: midpoint) <= tolerance }) {
                edges[index].isAlive = false
                result.duplicateCount += 1
            } else {
                seen[pair, default: []].append(index)
            }
        }

        var incident = Array(repeating: [Int](), count: vertices.count)
        for (index, edge) in edges.enumerated() where edge.isAlive {
            incident[edge.start].append(index)
            incident[edge.end].append(index)
        }
        var degree = incident.map(\.count)

        // Peel off dead ends first, so a stray line touching the outline
        // doesn't send the tracing down a path that can't close.
        var deadEnds = degree.indices.filter { degree[$0] == 1 }
        while let vertex = deadEnds.popLast() {
            guard degree[vertex] == 1,
                  let index = incident[vertex].first(where: { edges[$0].isAlive }) else { continue }
            edges[index].isAlive = false
            result.openPathCount += 1
            for end in [edges[index].start, edges[index].end] {
                degree[end] -= 1
                if degree[end] == 1 { deadEnds.append(end) }
            }
        }
        result.hasBranches = degree.contains { $0 > 2 }

        for first in edges.indices where edges[first].isAlive {
            edges[first].isAlive = false
            var trail = [edges[first].path]
            let origin = edges[first].start
            var current = edges[first].end
            var trailLength = 1
            while current != origin {
                guard let next = incident[current].first(where: { edges[$0].isAlive }) else { break }
                edges[next].isAlive = false
                trailLength += 1
                if edges[next].start == current {
                    trail.append(edges[next].path)
                    current = edges[next].end
                } else {
                    trail.append(edges[next].path.reversed)
                    current = edges[next].start
                }
            }
            if current == origin {
                result.loops.append(Path(primitives: trail.flatMap(\.primitives), isClosed: true))
            } else {
                result.openPathCount += trailLength
            }
        }
        return result
    }
}

private struct VertexPair: Hashable {
    var low: Int
    var high: Int

    init(_ a: Int, _ b: Int) {
        low = min(a, b)
        high = max(a, b)
    }
}

/// Points merged within a tolerance, found through a grid of tolerance-sized
/// cells so each lookup only checks its neighborhood.
private struct VertexIndex {
    var tolerance: Double
    private var positions: [Vec] = []
    private var cells: [Cell: [Int]] = [:]

    private struct Cell: Hashable {
        var x: Int
        var y: Int
    }

    init(tolerance: Double) {
        self.tolerance = tolerance
    }

    var count: Int { positions.count }

    mutating func vertex(near point: Vec) -> Int {
        let cell = cell(of: point)
        for dx in -1...1 {
            for dy in -1...1 {
                for index in cells[Cell(x: cell.x + dx, y: cell.y + dy)] ?? [] where positions[index].distance(to: point) <= tolerance {
                    return index
                }
            }
        }
        positions.append(point)
        cells[cell, default: []].append(positions.count - 1)
        return positions.count - 1
    }

    private func cell(of point: Vec) -> Cell {
        // Clamped so absurd coordinates can't overflow the conversion.
        func index(_ value: Double) -> Int {
            Int(max(-1e15, min(1e15, (value / tolerance).rounded(.down))))
        }
        return Cell(x: index(point.x), y: index(point.y))
    }
}
