import PCBCore

/// A chain of track segments on one layer.
struct Run {
    var layer: Int
    var points: [Vector]
    /// Half-width of each segment: `points.count - 1` entries.
    var halves: [Double]
    /// Points that must stay vertices: the ends, pad centers, vias, and points
    /// where another connection tees in.
    var pinned: [Bool]
}

/// A net's finished copper.
struct NetCopper {
    var net: Int32
    var runs: [Run]
    var vias: [Vector]
}

extension RouterEngine {
    /// Turns a net's grid paths into clean copper: collinear steps become one
    /// segment, staircases become one diagonal and one straight piece where
    /// that keeps every clearance, and every change is checked exactly
    /// against fixed obstacles and the other nets' final copper.
    func finish(planIndex: Int) -> NetCopper? {
        let net = plans[planIndex].net
        guard let route = routes[Int(net)], !route.paths.isEmpty else { return nil }

        // Grid nodes where a connection starts or ends; other runs through
        // them must keep them.
        var anchors = Set<Int32>()
        for path in route.paths {
            for node in [path.nodes.first, path.nodes.last].compactMap({ $0 }) where Int(node) < nodeCount {
                anchors.insert(node)
            }
        }

        var runs: [Run] = []
        var vias: [Vector] = []
        for path in route.paths {
            var current: Run?
            func extend(_ point: Vector, layer: Int, half: Double, pinned: Bool) {
                if var run = current, run.layer == layer {
                    if run.points.last == point {
                        run.pinned[run.pinned.count - 1] = run.pinned[run.pinned.count - 1] || pinned
                    } else {
                        run.points.append(point)
                        run.halves.append(half)
                        run.pinned.append(pinned)
                    }
                    current = run
                }
            }
            func start(_ point: Vector, layer: Int) {
                if let run = current, run.points.count > 1 { runs.append(run) }
                current = Run(layer: layer, points: [point], halves: [], pinned: [true])
            }
            for (index, node) in path.nodes.enumerated() {
                let (point, layer) = location(of: node)
                let isPad = Int(node) >= nodeCount
                if index == 0 {
                    start(point, layer: layer)
                    continue
                }
                let previous = path.nodes[index - 1]
                let previousLayer = location(of: previous).layer
                if previousLayer != layer {
                    // A via: both runs end on it.
                    vias.append(point)
                    start(point, layer: layer)
                    continue
                }
                let half: Double
                if isPad || Int(previous) >= nodeCount {
                    let padNode = isPad ? node : previous
                    half = escapeHalf(pad: (Int(padNode) - nodeCount) / grid.layers, widthClass: path.widthClass)
                } else {
                    half = stepHalf(previous, node, net: net, widthClass: path.widthClass)
                }
                extend(point, layer: layer, half: half, pinned: isPad || anchors.contains(node) || index == path.nodes.count - 1)
            }
            if let run = current, run.points.count > 1 { runs.append(run) }
        }

        routed.remove(net: net)
        for index in runs.indices {
            runs[index] = mergeCollinear(runs[index])
            runs[index] = straighten(runs[index], net: net)
        }

        // Duplicate vias (two connections dropping at the same point) merge.
        var uniqueVias: [Vector] = []
        for via in vias where !uniqueVias.contains(via) { uniqueVias.append(via) }
        var indexed: [RoutedSegment] = []
        for run in runs {
            for i in run.halves.indices where run.points[i] != run.points[i + 1] {
                indexed.append(RoutedSegment(layer: run.layer, a: run.points[i], b: run.points[i + 1], half: run.halves[i]))
            }
        }
        for via in uniqueVias {
            for layer in 0..<grid.layers { indexed.append(RoutedSegment(layer: layer, a: via, b: via, half: viaRadius)) }
        }
        routed.add(indexed, net: net)
        return NetCopper(net: net, runs: runs, vias: uniqueVias)
    }

    private func mergeCollinear(_ run: Run) -> Run {
        guard run.points.count > 2 else { return run }
        var result = Run(layer: run.layer, points: [run.points[0]], halves: [], pinned: [run.pinned[0]])
        for i in 1..<run.points.count {
            let point = run.points[i]
            if result.points.count >= 2, !result.pinned[result.pinned.count - 1], result.halves.last == run.halves[i - 1] {
                let a = result.points[result.points.count - 2]
                let b = result.points[result.points.count - 1]
                let first = b - a
                let second = point - b
                if abs(first.cross(second)) < 1e-6 * max(1, first.length * second.length), first.dot(second) > 0 {
                    result.points[result.points.count - 1] = point
                    result.pinned[result.pinned.count - 1] = run.pinned[i]
                    continue
                }
            }
            result.points.append(point)
            result.halves.append(run.halves[i - 1])
            result.pinned.append(run.pinned[i])
        }
        return result
    }

    /// Replaces stretches of the run with the shortest 45° route between their
    /// ends (one straight piece, or a diagonal and a straight one) wherever that
    /// is clear, keeping pinned points. A single segment at another angle (a
    /// pad escape) becomes a diagonal and a straight piece the same way.
    private func straighten(_ run: Run, net: Int32) -> Run {
        let points = run.points
        let last = points.count - 1
        guard last >= 1 else { return run }
        var result = Run(layer: run.layer, points: [points[0]], halves: [], pinned: [run.pinned[0]])
        var i = 0
        while i < last {
            var advanced = false
            var j = min(last, i + 12)
            while j >= i + 1 {
                defer { j -= 1 }
                let routes = octilinearRoutes(from: points[i], to: points[j])
                if j == i + 1 && routes.count == 1 { continue }
                if (i + 1..<j).contains(where: { run.pinned[$0] }) { continue }
                let half = run.halves[i]
                if (i..<j).contains(where: { run.halves[$0] != half }) { continue }
                var original = 0.0
                for k in i..<j { original += (points[k + 1] - points[k]).length }
                let incoming = result.points.count >= 2 ? points[i] - result.points[result.points.count - 2] : nil
                let outgoing = j < last ? points[j + 1] - points[j] : nil
                for shape in routes {
                    var length = 0.0
                    var previous = points[i]
                    for point in shape {
                        length += (point - previous).length
                        previous = point
                    }
                    // Off-grid escapes are shorter than any 45° route, so allow
                    // a little extra length for a clean shape.
                    guard length <= original * (j == i + 1 ? 1.1 : 1.03) + 1 else { continue }
                    if let incoming, incoming.dot(shape[0] - points[i]) < 0 { continue }
                    let lastPiece = shape.count >= 2 ? shape[shape.count - 1] - shape[shape.count - 2] : shape[0] - points[i]
                    if let outgoing, outgoing.dot(lastPiece) < 0 { continue }
                    var clear = true
                    previous = points[i]
                    for point in shape {
                        if !isClear(previous, point, half: half, layer: run.layer, net: net) {
                            clear = false
                            break
                        }
                        previous = point
                    }
                    guard clear else { continue }
                    for point in shape {
                        result.points.append(point)
                        result.halves.append(half)
                        result.pinned.append(false)
                    }
                    result.pinned[result.pinned.count - 1] = run.pinned[j]
                    i = j
                    advanced = true
                    break
                }
                if advanced { break }
            }
            if !advanced {
                result.points.append(points[i + 1])
                result.halves.append(run.halves[i])
                result.pinned.append(run.pinned[i + 1])
                i += 1
            }
        }
        return result
    }

    /// Whether a track of `net` keeps clear of fixed obstacles and of every
    /// other net's routed copper.
    func isClear(_ a: Vector, _ b: Vector, half: Double, layer: Int, net: Int32) -> Bool {
        staticIndex.isClear(a, b, half: half, layer: layer, net: net)
            && !routed.hasConflict(a, b, half: half, layer: layer, excluding: net, clearance: clearance + clearanceSlack)
    }
}

/// The ways to get from `a` to `b` with segments at multiples of 45°: one
/// straight piece when they line up, otherwise a diagonal then a straight
/// piece, or a straight piece then a diagonal. Each route lists its points
/// after `a`.
func octilinearRoutes(from a: Vector, to b: Vector) -> [[Vector]] {
    let dx = b.x - a.x
    let dy = b.y - a.y
    if abs(dx) < 0.5 || abs(dy) < 0.5 || abs(abs(dx) - abs(dy)) < 0.5 { return [[b]] }
    let diagonal = min(abs(dx), abs(dy))
    let step = Vector(dx < 0 ? -diagonal : diagonal, dy < 0 ? -diagonal : diagonal)
    return [[a + step, b], [b - step, b]]
}

/// Whether the via at `point` joins copper on at least two layers.
func viaIsNeeded(_ point: Vector, net: Int32, runs: [Run], problem: RoutingProblem, pours: [FilledPour]) -> Bool {
    var layers: UInt64 = 0
    // A run may end on the via or pass through it (where another connection
    // teed in and dropped through the via).
    for run in runs where layers & (1 << UInt64(run.layer)) == 0 {
        for i in run.halves.indices where pointSegmentDistanceSquared(point, run.points[i], run.points[i + 1]) < 1 {
            layers |= 1 << UInt64(run.layer)
            break
        }
    }
    for pad in problem.pads where pad.net == net && pad.pin != nil && distance(from: point, to: pad.blob.core) <= pad.blob.radius {
        layers |= pad.layers
    }
    for copper in problem.existing where copper.net == net && distance(from: point, to: copper.blob.core) <= copper.blob.radius {
        layers |= copper.layers
    }
    let probe = point.point
    for pour in pours where pour.net == net && pour.fill.contains(probe) {
        layers |= 1 << UInt64(pour.layer)
    }
    return layers.nonzeroBitCount >= 2
}
