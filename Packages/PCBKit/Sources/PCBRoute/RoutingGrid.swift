import PCBCore

/// Extra gap added to every clearance the router measures, so rounding track
/// ends to whole nanometers can never tip a gap below the rule.
let clearanceSlack: Double = 2_000

/// Where the grid points are: `width` × `height` points `pitch` apart on each
/// copper layer. Node `layer * plane + y * width + x` is the point
/// (`originX + x·pitch`, `originY + y·pitch`) on that layer.
struct GridGeometry {
    let pitch: Double
    let originX: Double
    let originY: Double
    let width: Int
    let height: Int
    let layers: Int

    var plane: Int { width * height }
    var count: Int { plane * layers }

    init(box: Box, pitch: Double, layers: Int) {
        self.pitch = pitch
        // Grid points sit on whole multiples of the pitch, so parts placed on
        // a round grid line up with it.
        originX = (box.minX / pitch).rounded(.down) * pitch
        originY = (box.minY / pitch).rounded(.down) * pitch
        // Kept within what any integer holds: a box that isn't finite, or
        // one far beyond a board, must not stop the app when it's counted.
        func cells(_ span: Double) -> Int {
            let count = (span / pitch).rounded(.up)
            return count.isFinite ? Int(min(max(count, 0), 1_000_000)) + 1 : 1
        }
        width = cells(box.maxX - originX)
        height = cells(box.maxY - originY)
        self.layers = layers
    }

    @inline(__always) func position(ofCell cell: Int) -> Vector {
        Vector(originX + Double(cell % width) * pitch, originY + Double(cell / width) * pitch)
    }

    @inline(__always) func position(x: Int, y: Int) -> Vector {
        Vector(originX + Double(x) * pitch, originY + Double(y) * pitch)
    }

    /// Grid columns and rows whose points may lie inside `box`, clamped to the grid.
    func cells(in box: Box) -> (x0: Int, x1: Int, y0: Int, y1: Int)? {
        let x0 = max(0, Int(((box.minX - originX) / pitch).rounded(.up)))
        let x1 = min(width - 1, Int(((box.maxX - originX) / pitch).rounded(.down)))
        let y0 = max(0, Int(((box.minY - originY) / pitch).rounded(.up)))
        let y1 = min(height - 1, Int(((box.maxY - originY) / pitch).rounded(.down)))
        guard x0 <= x1, y0 <= y1 else { return nil }
        return (x0, x1, y0, y1)
    }

    /// The nearest grid point's column and row, clamped to the grid.
    func nearest(_ point: Vector) -> (x: Int, y: Int) {
        let x = Int(((point.x - originX) / pitch).rounded())
        let y = Int(((point.y - originY) / pitch).rounded())
        return (min(max(0, x), width - 1), min(max(0, y), height - 1))
    }
}

/// Which nets may put copper on each grid point, before anything is routed.
///
/// For each track width class there is one map over every node: 0 when any
/// net may use the point, `net + 1` when only that net may (it is near that
/// net's own pads or copper), and -1 when no net may (near two nets, the
/// board edge, a hole, or off the board). A track centered on a free point
/// keeps its clearance to everything fixed.
///
/// Grid points are checked exactly, but a step between two points could still
/// clip an obstacle's corner that pokes between them. Growing each obstacle by
/// `sqrt(R² + pitch²/2) − R` covers the worst case, a diagonal step past a
/// vertex.
struct StaticMaps {
    var owner: [[Int32]]
    /// The same for a via's center, over all layers at once.
    var viaOwner: [Int32]

    init(problem: RoutingProblem, grid: GridGeometry, halfWidths: [Double]) {
        let count = grid.count
        let plane = grid.plane
        owner = Array(repeating: Array(repeating: 0, count: count), count: halfWidths.count)
        viaOwner = Array(repeating: 0, count: plane)

        // Off the board: an odd number of rings must enclose the point.
        var inside = Array(repeating: false, count: plane)
        var crossings: [Double] = []
        for y in 0..<grid.height {
            let py = grid.originY + Double(y) * grid.pitch
            crossings.removeAll(keepingCapacity: true)
            for ring in problem.boardRings {
                var previous = ring[ring.count - 1]
                for current in ring {
                    if (current.y > py) != (previous.y > py) {
                        crossings.append(previous.x + (py - previous.y) * (current.x - previous.x) / (current.y - previous.y))
                    }
                    previous = current
                }
            }
            crossings.sort()
            var index = 0
            while index + 1 < crossings.count {
                let box = Box(minX: crossings[index], minY: py, maxX: crossings[index + 1], maxY: py)
                if let range = grid.cells(in: box) {
                    for x in range.x0...range.x1 { inside[y * grid.width + x] = true }
                }
                index += 2
            }
        }
        for cell in 0..<plane where !inside[cell] {
            viaOwner[cell] = -1
            for k in owner.indices {
                for layer in 0..<grid.layers { owner[k][layer * plane + cell] = -1 }
            }
        }

        let viaRadius = problem.viaRadius
        let pitchTerm = grid.pitch * grid.pitch / 2
        for obstacle in problem.obstacles {
            let core = obstacle.blob.core
            let reaches: [Double] = halfWidths.map { half in
                let required = half + obstacle.clearance
                let margin = (required * required + pitchTerm).squareRoot() - required
                return obstacle.blob.radius + required + margin + clearanceSlack
            }
            let viaReach = obstacle.blob.radius + viaRadius + obstacle.viaClearance + clearanceSlack
            let maxReach = max(reaches.max() ?? 0, viaReach)
            guard let range = grid.cells(in: Box(core).expanded(by: maxReach)) else { continue }
            let viaNet: Int32 = obstacle.blocksOwnVias ? -1 : obstacle.net
            for y in range.y0...range.y1 {
                for x in range.x0...range.x1 {
                    let cell = y * grid.width + x
                    let d = distance(from: grid.position(x: x, y: y), to: core)
                    if d >= maxReach { continue }
                    if d < viaReach { Self.claim(&viaOwner[cell], for: viaNet) }
                    for (k, reach) in reaches.enumerated() where d < reach {
                        var layers = obstacle.layers
                        while layers != 0 {
                            let layer = layers.trailingZeroBitCount
                            layers &= layers - 1
                            if layer < grid.layers { Self.claim(&owner[k][layer * plane + cell], for: obstacle.net) }
                        }
                    }
                }
            }
        }
    }

    @inline(__always) static func claim(_ value: inout Int32, for net: Int32) {
        if net < 0 {
            value = -1
        } else if value == 0 {
            value = net + 1
        } else if value != net + 1 {
            value = -1
        }
    }
}

/// Fixed obstacles bucketed by area, for exact clearance checks of segments
/// that don't run along the grid (pad escapes and cleaned-up shortcuts).
struct StaticIndex {
    private let obstacles: [Obstacle]
    private let layout: BucketLayout
    private var buckets: [[Int32]]
    private let maxClearance: Double
    private var seen: [UInt32]
    private var generation: UInt32 = 0

    init(problem: RoutingProblem, box: Box) {
        obstacles = problem.obstacles
        let layout = BucketLayout(box: box, size: 2_000_000)
        self.layout = layout
        var buckets: [[Int32]] = Array(repeating: [], count: layout.count)
        seen = Array(repeating: 0, count: obstacles.count)
        var maxClearance = 0.0
        for (index, obstacle) in obstacles.enumerated() {
            maxClearance = max(maxClearance, obstacle.clearance)
            layout.forEach(obstacle.blob.bounds) { buckets[$0].append(Int32(index)) }
        }
        self.buckets = buckets
        self.maxClearance = maxClearance
    }

    /// Whether a track of `net` from `a` to `b` on `layer` keeps clear of
    /// every fixed obstacle that isn't its own net's copper.
    mutating func isClear(_ a: Vector, _ b: Vector, half: Double, layer: Int, net: Int32) -> Bool {
        generation &+= 1
        let generation = generation
        let layerBit: UInt64 = 1 << UInt64(layer)
        let box = Box(minX: min(a.x, b.x), minY: min(a.y, b.y), maxX: max(a.x, b.x), maxY: max(a.y, b.y))
            .expanded(by: half + maxClearance + clearanceSlack)
        var clear = true
        let layout = layout
        layout.forEach(box) { bucket in
            guard clear else { return }
            for index in buckets[bucket] {
                let i = Int(index)
                if seen[i] == generation { continue }
                seen[i] = generation
                let obstacle = obstacles[i]
                if obstacle.layers & layerBit == 0 || (obstacle.net >= 0 && obstacle.net == net) { continue }
                guard obstacle.blob.bounds.intersects(box) else { continue }
                let gap = distance(from: a, b, to: obstacle.blob.core) - obstacle.blob.radius - half
                if gap < obstacle.clearance + clearanceSlack {
                    clear = false
                    return
                }
            }
        }
        return clear
    }
}

/// One straight piece of routed copper: a track segment, or a via (a == b)
/// repeated on each layer.
struct RoutedSegment: Hashable {
    var layer: Int
    var a: Vector
    var b: Vector
    var half: Double
    /// Index of the connection path in its net's route that made it.
    var path: Int32 = -1
}

/// Routed copper of every net bucketed by area, for exact checks of segments
/// off the grid against what other nets have routed.
struct RoutedIndex {
    private struct Entry {
        var segment: RoutedSegment
        var net: Int32
    }

    private var entries: [Entry] = []
    private var free: [Int32] = []
    private var byNet: [[Int32]]
    private var buckets: [[Int32]]
    private let layout: BucketLayout
    private var maxHalf: Double = 0

    init(box: Box, layers: Int, netCount: Int) {
        layout = BucketLayout(box: box, size: 1_000_000)
        buckets = Array(repeating: [], count: layout.count * layers)
        byNet = Array(repeating: [], count: netCount)
    }

    private static func bounds(_ segment: RoutedSegment) -> Box {
        Box(minX: min(segment.a.x, segment.b.x), minY: min(segment.a.y, segment.b.y),
            maxX: max(segment.a.x, segment.b.x), maxY: max(segment.a.y, segment.b.y)).expanded(by: segment.half)
    }

    mutating func add(_ segments: [RoutedSegment], net: Int32) {
        for segment in segments {
            let index: Int32
            if let reused = free.popLast() {
                index = reused
                entries[Int(index)] = Entry(segment: segment, net: net)
            } else {
                index = Int32(entries.count)
                entries.append(Entry(segment: segment, net: net))
            }
            maxHalf = max(maxHalf, segment.half)
            byNet[Int(net)].append(index)
            let layout = layout
            layout.forEach(Self.bounds(segment), base: segment.layer * layout.count) { buckets[$0].append(index) }
        }
    }

    mutating func remove(net: Int32) {
        for index in byNet[Int(net)] {
            let segment = entries[Int(index)].segment
            let layout = layout
            layout.forEach(Self.bounds(segment), base: segment.layer * layout.count) { bucket in
                if let position = buckets[bucket].firstIndex(of: index) {
                    buckets[bucket].remove(at: position)
                }
            }
            entries[Int(index)].net = -1
            free.append(index)
        }
        byNet[Int(net)].removeAll()
    }

    /// The other nets whose routed copper comes closer than `clearance` to a
    /// track from `a` to `b` of half-width `half`, in index order, each once.
    func conflicts(_ a: Vector, _ b: Vector, half: Double, layer: Int, excluding net: Int32, clearance: Double, into result: inout [Int32]) {
        result.removeAll(keepingCapacity: true)
        let box = Box(minX: min(a.x, b.x), minY: min(a.y, b.y), maxX: max(a.x, b.x), maxY: max(a.y, b.y))
            .expanded(by: half + clearance + maxHalf)
        layout.forEach(box, base: layer * layout.count) { bucket in
            for index in buckets[bucket] {
                let entry = entries[Int(index)]
                if entry.net == net || entry.net < 0 || result.contains(entry.net) { continue }
                let s = entry.segment
                let d = s.a == s.b ? pointSegmentDistanceSquared(s.a, a, b).squareRoot() : segmentDistance(a, b, s.a, s.b)
                if d - s.half - half < clearance { result.append(entry.net) }
            }
        }
    }

    /// The (net, path) pairs of other nets' routed copper closer than
    /// `clearance`, each once.
    func conflictingPaths(_ a: Vector, _ b: Vector, half: Double, layer: Int, excluding net: Int32, clearance: Double, into result: inout [(net: Int32, path: Int32)]) {
        result.removeAll(keepingCapacity: true)
        let box = Box(minX: min(a.x, b.x), minY: min(a.y, b.y), maxX: max(a.x, b.x), maxY: max(a.y, b.y))
            .expanded(by: half + clearance + maxHalf)
        layout.forEach(box, base: layer * layout.count) { bucket in
            for index in buckets[bucket] {
                let entry = entries[Int(index)]
                if entry.net == net || entry.net < 0 { continue }
                let s = entry.segment
                if result.contains(where: { $0.net == entry.net && $0.path == s.path }) { continue }
                let d = s.a == s.b ? pointSegmentDistanceSquared(s.a, a, b).squareRoot() : segmentDistance(a, b, s.a, s.b)
                if d - s.half - half < clearance { result.append((entry.net, s.path)) }
            }
        }
    }

    /// Whether any other net's routed copper comes closer than `clearance`.
    func hasConflict(_ a: Vector, _ b: Vector, half: Double, layer: Int, excluding net: Int32, clearance: Double) -> Bool {
        var found = false
        let box = Box(minX: min(a.x, b.x), minY: min(a.y, b.y), maxX: max(a.x, b.x), maxY: max(a.y, b.y))
            .expanded(by: half + clearance + maxHalf)
        layout.forEach(box, base: layer * layout.count) { bucket in
            guard !found else { return }
            for index in buckets[bucket] {
                let entry = entries[Int(index)]
                if entry.net == net || entry.net < 0 { continue }
                let s = entry.segment
                let d = s.a == s.b ? pointSegmentDistanceSquared(s.a, a, b).squareRoot() : segmentDistance(a, b, s.a, s.b)
                if d - s.half - half < clearance {
                    found = true
                    return
                }
            }
        }
        return found
    }
}

/// A coarse grid of square buckets over an area.
struct BucketLayout {
    let originX: Double
    let originY: Double
    let size: Double
    let columns: Int
    let rows: Int

    init(box: Box, size: Double) {
        originX = box.minX
        originY = box.minY
        self.size = size
        columns = max(1, Int(((box.maxX - box.minX) / size).rounded(.up)) + 1)
        rows = max(1, Int(((box.maxY - box.minY) / size).rounded(.up)) + 1)
    }

    var count: Int { columns * rows }

    /// Calls `body` with each bucket `box` overlaps, offset by `base`.
    func forEach(_ box: Box, base: Int = 0, _ body: (Int) -> Void) {
        let x0 = max(0, min(columns - 1, Int(((box.minX - originX) / size).rounded(.down))))
        let x1 = max(0, min(columns - 1, Int(((box.maxX - originX) / size).rounded(.down))))
        let y0 = max(0, min(rows - 1, Int(((box.minY - originY) / size).rounded(.down))))
        let y1 = max(0, min(rows - 1, Int(((box.maxY - originY) / size).rounded(.down))))
        for y in y0...y1 {
            for x in x0...x1 { body(base + y * columns + x) }
        }
    }
}
