import PCBCore

/// A move out of a pad: a straight track from the pad's center to a nearby
/// grid point. Pads rarely sit on the grid, and fine-pitch pads leave no grid
/// point between them that a track could use, so every connection starts and
/// ends with one of these, checked exactly against everything around it.
struct EscapeEdge {
    var pad: Int32
    var layer: Int32
    var padNode: Int32
    var grid: Int32
    var cost: Int32
    var half: Double
    var from: Vector
    var to: Vector
    /// Next edge into the same grid point, or -1.
    var nextIn: Int32 = -1
}

/// What a connection path starts or ends on: a group's own copper (its pads
/// and existing tracks), or a point of an earlier path of the same net.
enum Attachment: Hashable {
    case group(Int)
    case path(Int)
}

/// One routed connection: the nodes it visits, from the net's tree to the
/// group it joins.
struct ConnectionPath {
    var nodes: [Int32]
    /// Width class of the grid part of the path.
    var widthClass: Int
    var from: Attachment
    var to: Attachment
    /// The path crowds another net's copper and will be rerouted.
    var conflicted = false
}

/// What is routed for one net.
struct NetRoute {
    var paths: [ConnectionPath] = []
    /// Groups that couldn't be joined to the rest of the net.
    var failed: [Int] = []
    var segments: [RoutedSegment] = []
    /// Cells (within one layer's plane) holding vias, and the path of each.
    var vias: [Int] = []
    var viaPaths: [Int32] = []
}

/// Pads a net's tracks narrow down near, and the class they narrow to.
struct Neck {
    var widthClass: Int
    var pads: [(center: Vector, reach: Double)]
}

/// The routing plan for one net: its pad groups and the order to join them.
struct NetPlan {
    var net: Int32
    var groups: [PadGroup]
    /// Prim's order over the groups by pad distance: each entry joins `group`
    /// to the tree, nearest first, starting from the root (parent -1).
    var order: [(group: Int, parent: Int)]
    var widthClass: Int
    /// The narrowest class the net may fall back to: the one its current
    /// needs, or the narrowest of all when it carries no known current.
    var minimumClass = 0
    /// Layers the net's tracks may use, one bit each; all by default. Nets
    /// that carry current stay on the outer layers, whose copper is thicker.
    var layers: UInt64 = .max
    /// The class each group's connection uses; lowered when a group can only
    /// be reached with a narrower track.
    var groupClass: [Int]
    /// Groups no track can reach even with nothing else routed.
    var unreachable: [Bool]
    var estimatedLength: Double
    var rank: Int
}

/// Present-congestion multiplier, in sixteenths.
private let fixedOne = 16

/// A step's cost raised for the copper already there, in 64 bits: where
/// `Int` is 32 (in the browser) the product would overflow on a crowded
/// board late in a long run.
@inline(__always)
private func crowded(_ step: Int, by weight: Int) -> Int {
    Int(clamping: Int64(step) * Int64(fixedOne + weight) / Int64(fixedOne))
}

/// The gridded negotiated-congestion router. Not thread-safe; one instance
/// routes one design on one task.
///
/// Fixed obstacles live in `StaticMaps`. Routed copper is tracked in
/// `presence`: for each width class, how many other nets' copper is too
/// close for a track of that class centered on each grid point (each net's
/// segments and vias are stamped exactly, once per net), plus the same for
/// via centers. A search reads one lookup per node; conflicts are nodes a net
/// uses whose count isn't zero. Because grid steps are shorter than the
/// closest two tracks may sit, a net's own nodes see every conflict it is in,
/// so checking the nets that moved is enough. Off-grid copper (pad escapes,
/// cleaned-up shortcuts) is checked exactly against `staticIndex` and
/// `routed`.
final class RouterEngine {
    let problem: RoutingProblem
    let grid: GridGeometry
    let widths: [Double]
    let halves: [Double]
    let clearance: Double
    let viaRadius: Double
    let viaHoleSpacing: Double
    let viaCost: Int
    let layerPreferencePenalty: Int
    let zonePenalty: Int
    let keepFanoutsClear: Bool

    private(set) var maps: StaticMaps
    private var zoneNet: [Int32]
    /// Extra cost of a via at each cell: vias right outside a fine-pitch
    /// chip's pins wall in the traces those pins need to escape by.
    private var viaPenalty: [Int32]
    private var history: [Int32]
    private var presence: [[UInt16]]
    private var viaPresence: [UInt16]
    var staticIndex: StaticIndex
    var routed: RoutedIndex

    var plans: [NetPlan] = []
    private(set) var routes: [NetRoute?]
    private var stamps: [[[Int32]]?]
    private var viaStamps: [[Int32]?]

    /// Present-congestion factor, in sixteenths.
    var presentFactor = 8
    var cancelled = false

    // Search scratch, sized for every grid node plus every pad on every layer.
    let nodeCount: Int
    let totalNodes: Int
    private var cost: [Int]
    private var parent: [Int32]
    private var arrival: [UInt8]
    private var seen: [UInt32]
    private var closed: [UInt32]
    private var target: [UInt32]
    private var searchGeneration: UInt32 = 0
    private var targetGeneration: UInt32 = 0
    private var heap = NodeHeap()
    private var padCell: [(x: Int32, y: Int32)]

    private var escapeCache: [Int: [EscapeEdge]] = [:]
    private var installedEdges: [EscapeEdge] = []
    private var installedKey = -1
    private var installGeneration: UInt32 = 0
    private var escapeHead: [Int32]
    private var escapeGeneration: [UInt32]
    private var padOutStart: [Int32]
    private var padOutEnd: [Int32]
    private var padOutGeneration: [UInt32]

    private var stampMark: [UInt32]
    private var stampGeneration: UInt32 = 0
    private var conflictScratch: [Int32] = []

    let pours: [FilledPour]
    private var pourCellCache: [Int: [Int32]] = [:]
    private var neckCache: [Int: Neck] = [:]
    private var neckMark: [UInt32]
    private var neckGeneration: UInt32 = 0
    private var installedNeck = Neck(widthClass: 0, pads: [])

    init(problem: RoutingProblem, pours: [FilledPour], widths: [Double], pitch: Double, viaCost: Int, layerPreferencePenalty: Int, zonePenalty: Int, keepFanoutsClear: Bool) {
        self.keepFanoutsClear = keepFanoutsClear
        self.problem = problem
        self.pours = pours
        self.widths = widths
        halves = widths.map { $0 / 2 }
        clearance = problem.clearance
        viaRadius = problem.viaRadius
        viaHoleSpacing = Double(problem.viaDrill.nanometers) + problem.clearance + clearanceSlack
        self.viaCost = viaCost
        self.layerPreferencePenalty = layerPreferencePenalty
        self.zonePenalty = zonePenalty
        grid = GridGeometry(box: problem.boardBox, pitch: pitch, layers: problem.layerCount)
        maps = StaticMaps(problem: problem, grid: grid, halfWidths: widths.map { $0 / 2 })
        nodeCount = grid.count
        totalNodes = nodeCount + problem.pads.count * grid.layers

        zoneNet = Array(repeating: -1, count: grid.count)
        history = Array(repeating: 0, count: grid.count)
        presence = Array(repeating: Array(repeating: 0, count: grid.count), count: widths.count)
        viaPresence = Array(repeating: 0, count: grid.plane)
        viaPenalty = Array(repeating: 0, count: grid.plane)
        let indexBox = problem.boardBox.expanded(by: 1_000_000)
        staticIndex = StaticIndex(problem: problem, box: indexBox)
        routed = RoutedIndex(box: indexBox, layers: grid.layers, netCount: problem.nets.count)
        routes = Array(repeating: nil, count: problem.nets.count)
        stamps = Array(repeating: nil, count: problem.nets.count)
        viaStamps = Array(repeating: nil, count: problem.nets.count)

        cost = Array(repeating: 0, count: totalNodes)
        parent = Array(repeating: -1, count: totalNodes)
        arrival = Array(repeating: 8, count: totalNodes)
        seen = Array(repeating: 0, count: totalNodes)
        closed = Array(repeating: 0, count: totalNodes)
        target = Array(repeating: 0, count: totalNodes)
        escapeHead = Array(repeating: -1, count: grid.count)
        escapeGeneration = Array(repeating: 0, count: grid.count)
        let padNodes = problem.pads.count * grid.layers
        padOutStart = Array(repeating: 0, count: padNodes)
        padOutEnd = Array(repeating: 0, count: padNodes)
        padOutGeneration = Array(repeating: 0, count: padNodes)
        stampMark = Array(repeating: 0, count: grid.count)
        neckMark = Array(repeating: 0, count: grid.plane)
        let grid = grid
        padCell = problem.pads.map { pad in
            let cell = grid.nearest(pad.center)
            return (Int32(cell.x), Int32(cell.y))
        }
        markZones()
        markFanouts()
    }

    /// Marks grid points inside other nets' pour outlines, so tracks prefer
    /// to leave those layers to the pour: a track through a ground pour can
    /// cut it into islands.
    /// Around each fine-pitch pad (0.4 mm or narrower, as on QFNs, QFPs
    /// and TSSOPs), a via costs as much again for a millimeter.
    private func markFanouts() {
        guard grid.layers > 1, keepFanoutsClear else { return }
        let penalty = Int32(clamping: viaCost)
        for pad in problem.pads where pad.narrow <= 400_000 && pad.layers.nonzeroBitCount == 1 {
            guard let range = grid.cells(in: pad.blob.bounds.expanded(by: 1_000_000)) else { continue }
            for y in range.y0...range.y1 {
                for x in range.x0...range.x1 {
                    viaPenalty[y * grid.width + x] = penalty
                }
            }
        }
    }

    private func markZones() {
        for zone in problem.zoneOutlines {
            let ring = zone.ring
            guard let range = grid.cells(in: Box(ring)) else { continue }
            let base = zone.layer * grid.plane
            for y in range.y0...range.y1 {
                for x in range.x0...range.x1 where polygonContains(ring, grid.position(x: x, y: y)) {
                    let node = base + y * grid.width + x
                    let current = zoneNet[node]
                    zoneNet[node] = current == -1 || current == zone.net ? zone.net : -2
                }
            }
        }
    }

    // MARK: Nodes

    @inline(__always) func padNode(_ pad: Int, layer: Int) -> Int32 {
        Int32(nodeCount + pad * grid.layers + layer)
    }

    /// The point a node stands for, and its layer.
    func location(of node: Int32) -> (point: Vector, layer: Int) {
        let node = Int(node)
        if node >= nodeCount {
            let index = node - nodeCount
            return (problem.pads[index / grid.layers].center, index % grid.layers)
        }
        return (grid.position(ofCell: node % grid.plane), node / grid.plane)
    }

    @inline(__always) func isAllowed(_ node: Int, net: Int32, widthClass: Int) -> Bool {
        let owner = maps.owner[widthClass][node]
        return owner == 0 || owner == net + 1
    }

    /// Half-width of the track into `pad`: the class width, narrowed to the
    /// pad so it fits between the pad's neighbors, and to the neck's class
    /// at a small pin (the track beside it is that narrow too).
    func escapeHalf(pad: Int, widthClass: Int) -> Double {
        let info = problem.pads[pad]
        var width = min(widths[widthClass], info.narrow)
        if info.pin != nil, Self.isNeckPin(narrow: info.narrow, trackWidth: widths[widthClass]) {
            width = min(width, widths[neck(net: info.net, widthClass: widthClass).widthClass])
        }
        return max(problem.minTrackWidth, width) / 2
    }

    /// Whether a track this wide narrows near a pin this narrow: a small pin
    /// (`ConductorRules.smallPinWidth`) no wider than the track. A pin just as
    /// wide still needs the neck: a track its own width can't leave it
    /// between neighbors at a fine pitch (a USB-C ground pin, 0.6 mm at
    /// 0.8 mm pitch, on a 2 A ground).
    static func isNeckPin(narrow: Double, trackWidth: Double) -> Bool {
        narrow < min(trackWidth, Double(ConductorRules.smallPinWidth.nanometers)) + 1
    }

    // MARK: Necks

    /// Where a net's tracks narrow to get between fine-pitch pads: within
    /// `reach` of each small pin (narrower than the class width and than
    /// `ConductorRules.smallPinWidth`), the narrower class applies, so a
    /// 0.5 mm supply track can still leave a 0.5 mm pitch QFN. Larger pads
    /// get the full width: a 4 A supply stays 2 mm wide up to a capacitor's
    /// pad, however small the chip pins elsewhere on its net.
    func neck(net: Int32, widthClass: Int) -> Neck {
        let key = Int(net) * widths.count + widthClass
        if let cached = neckCache[key] { return cached }
        var pads: [(center: Vector, reach: Double)] = []
        var narrowest = Double.infinity
        for pad in problem.pads where pad.net == net && pad.pin != nil && Self.isNeckPin(narrow: pad.narrow, trackWidth: widths[widthClass]) {
            var circumradius = 0.0
            for point in pad.blob.core { circumradius = max(circumradius, (point - pad.center).length) }
            pads.append((pad.center, circumradius + pad.blob.radius + 1_000_000))
            narrowest = min(narrowest, pad.narrow)
        }
        // The widest class no wider than the narrowest pin, and narrower than
        // the track itself.
        var narrowClass = 0
        for k in 0..<widthClass where widths[k] <= narrowest + 1 { narrowClass = k }
        let neck = Neck(widthClass: narrowClass, pads: pads)
        neckCache[key] = neck
        return neck
    }

    /// The width class a track of the net uses at a grid cell.
    func widthClass(atCell cell: Int, net: Int32, widthClass: Int) -> Int {
        let neck = neck(net: net, widthClass: widthClass)
        guard !neck.pads.isEmpty else { return widthClass }
        let point = grid.position(ofCell: cell)
        for pad in neck.pads where (point - pad.center).length <= pad.reach {
            return neck.widthClass
        }
        return widthClass
    }

    /// Half-width of a grid step between two nodes: narrow when either end is
    /// in a neck.
    func stepHalf(_ a: Int32, _ b: Int32, net: Int32, widthClass: Int) -> Double {
        let plane = grid.plane
        let first = self.widthClass(atCell: Int(a) % plane, net: net, widthClass: widthClass)
        let second = self.widthClass(atCell: Int(b) % plane, net: net, widthClass: widthClass)
        return halves[min(first, second)]
    }

    private func installNeck(net: Int32, widthClass: Int) {
        installedNeck = neck(net: net, widthClass: widthClass)
        neckGeneration &+= 1
        for pad in installedNeck.pads {
            guard let range = grid.cells(in: Box([pad.center]).expanded(by: pad.reach)) else { continue }
            for y in range.y0...range.y1 {
                for x in range.x0...range.x1 where (grid.position(x: x, y: y) - pad.center).length <= pad.reach {
                    neckMark[y * grid.width + x] = neckGeneration
                }
            }
        }
    }

    // MARK: Escapes

    private func escapes(net: Int32, widthClass: Int) -> [EscapeEdge] {
        let key = Int(net) * widths.count + widthClass
        if let cached = escapeCache[key] { return cached }
        var edges: [EscapeEdge] = []
        let pitch = grid.pitch
        let required = halves[widthClass] + clearance
        let margin = (required * required + pitch * pitch / 2).squareRoot() - required
        for (padIndex, pad) in problem.pads.enumerated() where pad.net == net && pad.pin != nil {
            let half = escapeHalf(pad: padIndex, widthClass: widthClass)
            var circumradius = 0.0
            for point in pad.blob.core { circumradius = max(circumradius, (point - pad.center).length) }
            let reach = circumradius + pad.blob.radius + required + margin + 2 * pitch
            guard let range = grid.cells(in: Box([pad.center]).expanded(by: reach)) else { continue }
            for layer in 0..<grid.layers where pad.layers & (1 << UInt64(layer)) != 0 {
                var candidates: [EscapeEdge] = []
                for y in range.y0...range.y1 {
                    for x in range.x0...range.x1 {
                        let cell = y * grid.width + x
                        let node = layer * grid.plane + cell
                        guard isAllowed(node, net: net, widthClass: self.widthClass(atCell: cell, net: net, widthClass: widthClass)) else { continue }
                        let point = grid.position(x: x, y: y)
                        let delta = point - pad.center
                        let length = delta.length
                        guard length <= reach else { continue }
                        guard staticIndex.isClear(pad.center, point, half: half, layer: layer, net: net) else { continue }
                        let octilinear = abs(delta.x) < 1 || abs(delta.y) < 1 || abs(abs(delta.x) - abs(delta.y)) < 1
                        let edgeCost = Int32(length / pitch * 100) + (octilinear ? 10 : 35)
                        candidates.append(EscapeEdge(
                            pad: Int32(padIndex), layer: Int32(layer), padNode: padNode(padIndex, layer: layer),
                            grid: Int32(node), cost: edgeCost, half: half, from: pad.center, to: point
                        ))
                    }
                }
                candidates.sort { ($0.cost, $0.grid) < ($1.cost, $1.grid) }
                edges += candidates.prefix(64)
            }
        }
        escapeCache[key] = edges
        return edges
    }

    private func installEscapes(net: Int32, widthClass: Int) {
        let key = Int(net) * widths.count + widthClass
        guard key != installedKey else { return }
        installedKey = key
        installNeck(net: net, widthClass: widthClass)
        installGeneration &+= 1
        let generation = installGeneration
        installedEdges = escapes(net: net, widthClass: widthClass)
        for index in installedEdges.indices {
            let gridNode = Int(installedEdges[index].grid)
            if escapeGeneration[gridNode] != generation {
                escapeGeneration[gridNode] = generation
                escapeHead[gridNode] = -1
            }
            installedEdges[index].nextIn = escapeHead[gridNode]
            escapeHead[gridNode] = Int32(index)
            let slot = Int(installedEdges[index].padNode) - nodeCount
            if padOutGeneration[slot] != generation {
                padOutGeneration[slot] = generation
                padOutStart[slot] = Int32(index)
            }
            padOutEnd[slot] = Int32(index + 1)
        }
    }

    // MARK: Search

    private static let dx: [Int] = [1, 1, 0, -1, -1, -1, 0, 1]
    private static let dy: [Int] = [0, 1, 1, 1, 0, -1, -1, -1]
    /// Extra cost by how sharply the path turns, in eighths of a turn; a
    /// U-turn (-1) isn't allowed.
    private static let turnCost: [Int] = [0, 15, 50, 400, -1, 400, 50, 15]

    /// Least-cost path from any seed to any target node, or nil.
    ///
    /// The cost of a step is its length plus turn, layer-direction and pour
    /// penalties and the node's history cost; a node other nets use costs
    /// more by the present-congestion factor for each net. With `hard`, nodes
    /// other nets use are walls instead. Only grid points inside `window`
    /// are visited.
    private func search(
        net: Int32,
        widthClass: Int,
        hard: Bool,
        seeds: [(node: Int32, cost: Int)],
        ownVias: [Int],
        targetBox: (x0: Int, y0: Int, x1: Int, y1: Int),
        targetLayers: UInt64,
        allowedLayers: UInt64 = .max,
        window: (x0: Int, y0: Int, x1: Int, y1: Int)
    ) -> [Int32]? {
        searchGeneration &+= 1
        let generation = searchGeneration
        let targetGeneration = targetGeneration
        let width = grid.width
        let plane = grid.plane
        let layers = grid.layers
        let nodeCount = nodeCount
        let wideOwner = maps.owner[widthClass]
        let viaOwner = maps.viaOwner
        let widePresent = presence[widthClass]
        let hasNeck = !installedNeck.pads.isEmpty
        let neckOwner = maps.owner[installedNeck.widthClass]
        let neckPresent = presence[installedNeck.widthClass]
        let neckGeneration = neckGeneration
        let viaPresent = viaPresence
        let history = history
        let zoneNet = zoneNet
        let factor = presentFactor
        let viaCost = viaCost
        let preference = layers > 1 ? layerPreferencePenalty : 0
        let zonePenalty = zonePenalty
        let viaPenalty = viaPenalty
        let netOwner = net + 1
        let pitchSquared = grid.pitch * grid.pitch
        let holeSpacingSquared = viaHoleSpacing * viaHoleSpacing
        let ownViaCells = ownVias.map { (x: $0 % width, y: $0 / width) }
        let installGeneration = installGeneration
        let routedClearance = clearance + clearanceSlack
        let padCell = padCell
        let padCount = layers

        func heuristic(_ node: Int) -> Int {
            let x: Int, y: Int, layer: Int
            if node >= nodeCount {
                let index = node - nodeCount
                let cell = padCell[index / padCount]
                x = Int(cell.x); y = Int(cell.y); layer = index % padCount
            } else {
                layer = node / plane
                let cell = node - layer * plane
                x = cell % width; y = cell / width
            }
            let ddx = max(0, max(targetBox.x0 - x, x - targetBox.x1))
            let ddy = max(0, max(targetBox.y0 - y, y - targetBox.y1))
            var estimate = 100 * max(ddx, ddy) + 41 * min(ddx, ddy)
            if targetLayers & (1 << UInt64(layer)) == 0 { estimate += viaCost }
            return estimate * 18 / 16
        }

        // The scratch arrays move into locals for the search: the hot loop
        // then touches plain uniquely referenced arrays rather than class
        // properties, which carry exclusivity checks on every access.
        var cost = self.cost, seen = self.seen, parent = self.parent, arrival = self.arrival, closed = self.closed, heap = self.heap
        self.cost = []; self.seen = []; self.parent = []; self.arrival = []; self.closed = []; self.heap = NodeHeap()
        defer {
            self.cost = cost; self.seen = seen; self.parent = parent; self.arrival = arrival; self.closed = closed; self.heap = heap
        }
        let target = target
        let installedEdges = installedEdges
        let escapeHead = escapeHead, escapeGeneration = escapeGeneration
        let padOutStart = padOutStart, padOutEnd = padOutEnd, padOutGeneration = padOutGeneration
        let neckMark = neckMark
        let routed = routed

        @inline(__always) func inWindow(_ x: Int, _ y: Int) -> Bool {
            x >= window.x0 && y >= window.y0 && x <= window.x1 && y <= window.y1
        }
        heap.removeAll()
        for seed in seeds {
            let node = Int(seed.node)
            if node >= nodeCount {
                let cell = padCell[(node - nodeCount) / padCount]
                if !inWindow(Int(cell.x), Int(cell.y)) { continue }
            } else {
                let cell = node % plane
                if !inWindow(cell % width, cell / width) { continue }
            }
            if seen[node] == generation && cost[node] <= seed.cost { continue }
            seen[node] = generation
            cost[node] = seed.cost
            parent[node] = -1
            arrival[node] = 8
            heap.push(priority: seed.cost + heuristic(node), node: node)
        }

        var expansions = 0
        RoutingPace.breathe()
        var conflicts = conflictScratch
        defer { conflictScratch = conflicts }

        @inline(__always) func relax(_ node: Int, _ newCost: Int, from: Int, direction: UInt8) {
            if seen[node] == generation && cost[node] <= newCost { return }
            seen[node] = generation
            cost[node] = newCost
            parent[node] = Int32(from)
            arrival[node] = direction
            heap.push(priority: newCost + heuristic(node), node: node)
        }

        while let current = heap.pop() {
            if closed[current] == generation { continue }
            closed[current] = generation
            if target[current] == targetGeneration {
                var path: [Int32] = []
                var node = Int32(current)
                while node >= 0 {
                    path.append(node)
                    node = parent[Int(node)]
                }
                return path.reversed()
            }
            expansions += 1
            if expansions & 0x3ff == 0 {
                if Task.isCancelled {
                    cancelled = true
                    return nil
                }
                RoutingPace.breathe()
            }
            let base = cost[current]

            if current >= nodeCount {
                // Out of a seed pad, along its escapes.
                let slot = current - nodeCount
                guard padOutGeneration[slot] == installGeneration else { continue }
                for index in Int(padOutStart[slot])..<Int(padOutEnd[slot]) {
                    let edge = installedEdges[index]
                    let node = Int(edge.grid)
                    if closed[node] == generation { continue }
                    let gridCell = node % plane
                    if !inWindow(gridCell % width, gridCell / width) { continue }
                    let narrow = hasNeck && neckMark[gridCell] == neckGeneration
                    let occupied = Int(narrow ? neckPresent[node] : widePresent[node])
                    routed.conflicts(edge.from, edge.to, half: edge.half, layer: Int(edge.layer), excluding: net, clearance: routedClearance, into: &conflicts)
                    let crowd = occupied + conflicts.count
                    if hard && crowd > 0 { continue }
                    var step = Int(edge.cost) + Int(history[node])
                    if crowd > 0 { step = crowded(step, by: factor * crowd) }
                    relax(node, base + step, from: current, direction: 8)
                }
                continue
            }

            let layer = current / plane
            let cell = current - layer * plane
            let x = cell % width
            let y = cell / width
            let previous = Int(arrival[current])
            let horizontalLayer = layer % 2 == 0
            let mayRoute = allowedLayers & (1 << UInt64(layer)) != 0

            for direction in 0..<8 where mayRoute {
                let nx = x + Self.dx[direction]
                let ny = y + Self.dy[direction]
                if nx < window.x0 || ny < window.y0 || nx > window.x1 || ny > window.y1 { continue }
                let node = current + Self.dy[direction] * width + Self.dx[direction]
                let narrow = hasNeck && neckMark[node - layer * plane] == neckGeneration
                let state = narrow ? neckOwner[node] : wideOwner[node]
                if state != 0 && state != netOwner { continue }
                if closed[node] == generation { continue }
                var turn = 0
                if previous < 8 {
                    turn = Self.turnCost[(direction - previous) & 7]
                    if turn < 0 { continue }
                }
                let occupied = Int(narrow ? neckPresent[node] : widePresent[node])
                if hard && occupied > 0 { continue }
                var step = direction & 1 == 1 ? 141 : 100
                if direction & 1 == 0, preference > 0, (direction == 0 || direction == 4) != horizontalLayer {
                    step += preference
                }
                let zone = zoneNet[node]
                if zone != -1 && zone != net { step += zonePenalty }
                step += Int(history[node])
                if occupied > 0 { step = crowded(step, by: factor * occupied) }
                relax(node, base + step + turn, from: current, direction: UInt8(direction))
            }

            if layers > 1 {
                let viaState = viaOwner[cell]
                if viaState == 0 || viaState == netOwner {
                    var spaced = true
                    for other in ownViaCells {
                        let ddx = Double(other.x - x), ddy = Double(other.y - y)
                        if (ddx * ddx + ddy * ddy) * pitchSquared < holeSpacingSquared, other.x != x || other.y != y {
                            spaced = false
                            break
                        }
                    }
                    let viaOccupied = Int(viaPresent[cell])
                    if spaced && !(hard && viaOccupied > 0) {
                        let narrow = hasNeck && neckMark[cell] == neckGeneration
                        for otherLayer in 0..<layers where otherLayer != layer && allowedLayers & (1 << UInt64(otherLayer)) != 0 {
                            let node = otherLayer * plane + cell
                            let state = narrow ? neckOwner[node] : wideOwner[node]
                            if state != 0 && state != netOwner { continue }
                            if closed[node] == generation { continue }
                            let occupied = viaOccupied + Int(narrow ? neckPresent[node] : widePresent[node])
                            if hard && occupied > 0 { continue }
                            var step = viaCost + Int(viaPenalty[cell]) + Int(history[node])
                            if occupied > 0 { step = crowded(step, by: factor * occupied) }
                            relax(node, base + step, from: current, direction: 8)
                        }
                    }
                }
            }

            if escapeGeneration[current] == installGeneration {
                var index = Int(escapeHead[current])
                while index >= 0 {
                    let edge = installedEdges[index]
                    index = Int(edge.nextIn)
                    let node = Int(edge.padNode)
                    guard target[node] == targetGeneration, closed[node] != generation else { continue }
                    routed.conflicts(edge.from, edge.to, half: edge.half, layer: Int(edge.layer), excluding: net, clearance: routedClearance, into: &conflicts)
                    if hard && !conflicts.isEmpty { continue }
                    var step = Int(edge.cost)
                    if !conflicts.isEmpty { step = crowded(step, by: factor * conflicts.count) }
                    relax(node, base + step, from: current, direction: 8)
                }
            }
        }
        return nil
    }

    // MARK: Groups

    /// Grid nodes on existing copper of a group where a track of the class
    /// may start or end.
    private func existingNodes(_ group: PadGroup, net: Int32, widthClass: Int, into nodes: inout [Int32]) {
        for index in group.existing {
            let copper = problem.existing[index]
            guard let range = grid.cells(in: copper.blob.bounds) else { continue }
            for y in range.y0...range.y1 {
                for x in range.x0...range.x1 {
                    let point = grid.position(x: x, y: y)
                    guard distance(from: point, to: copper.blob.core) <= copper.blob.radius else { continue }
                    for layer in 0..<grid.layers where copper.layers & (1 << UInt64(layer)) != 0 {
                        let cell = y * grid.width + x
                        let node = layer * grid.plane + cell
                        if isAllowed(node, net: net, widthClass: self.widthClass(atCell: cell, net: net, widthClass: widthClass)) {
                            nodes.append(Int32(node))
                        }
                    }
                }
            }
        }
    }

    /// Grid points well inside a piece of a filled pour, on every other row
    /// and column: a via or track end there joins the pour.
    func pourCells(pour: Int, polygon: Int) -> [Int32] {
        let key = pour << 20 | polygon
        if let cached = pourCellCache[key] { return cached }
        let filled = pours[pour]
        // Shrunk so a via there sits wholly inside the fill.
        let inner = PolygonSet(polygons: [filled.fill.polygons[polygon]]).offset(by: .nm(-Int64((viaRadius + clearanceSlack).rounded(.up))))
        let rings = inner.rings.map { $0.map(Vector.init) }
        var cells: [Int32] = []
        var crossings: [Double] = []
        let base = filled.layer * grid.plane
        if let bounds = inner.bounds, let range = grid.cells(in: Box([Vector(bounds.min), Vector(bounds.max)])) {
            for y in stride(from: range.y0 + range.y0 % 2, through: range.y1, by: 2) {
                let py = grid.originY + Double(y) * grid.pitch
                crossings.removeAll(keepingCapacity: true)
                for ring in rings {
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
                    if let span = grid.cells(in: Box(minX: crossings[index], minY: py, maxX: crossings[index + 1], maxY: py)) {
                        for x in stride(from: span.x0 + span.x0 % 2, through: span.x1, by: 2) {
                            cells.append(Int32(base + y * grid.width + x))
                        }
                    }
                    index += 2
                }
            }
        }
        pourCellCache[key] = cells
        return cells
    }

    private func pourNodes(_ group: PadGroup, net: Int32, widthClass: Int, into nodes: inout [Int32]) {
        let plane = grid.plane
        for piece in group.pours {
            for node in pourCells(pour: piece.pour, polygon: piece.polygon) {
                let cell = Int(node) % plane
                let nodeClass = installedNeck.pads.isEmpty || neckMark[cell] != neckGeneration ? widthClass : installedNeck.widthClass
                if isAllowed(Int(node), net: net, widthClass: nodeClass) { nodes.append(node) }
            }
        }
    }

    private func padNodes(_ group: PadGroup, into nodes: inout [Int32]) {
        for pad in group.pads {
            for layer in 0..<grid.layers where problem.pads[pad].layers & (1 << UInt64(layer)) != 0 {
                nodes.append(padNode(pad, layer: layer))
            }
        }
    }

    // MARK: Routing a net

    /// Routes the plan's net, keeping the paths of `previous` that don't
    /// conflict and joining what they leave apart.
    ///
    /// A path is dropped when it conflicts or when it starts or ends on a
    /// dropped path. The kept paths split the net's groups into connected
    /// pieces; starting from the piece holding the root group, each other
    /// piece is joined in Prim's order by a search from everything joined so
    /// far (pads, existing copper and routed tracks) to anything of that piece,
    /// so connections tee into earlier tracks instead of running back to a pad.
    func route(planIndex: Int, hard: Bool, keeping previous: NetRoute?) -> NetRoute {
        var plan = plans[planIndex]
        let net = plan.net
        let groupCount = plan.groups.count
        var result = NetRoute()

        // Attachments always point at earlier paths, so one forward pass
        // finds everything a dropped path takes with it.
        let old = previous?.paths ?? []
        var newIndex = Array(repeating: -1, count: old.count)
        for (index, path) in old.enumerated() {
            func survives(_ attachment: Attachment) -> Bool {
                if case .path(let other) = attachment { return newIndex[other] >= 0 }
                return true
            }
            guard !path.conflicted, survives(path.from), survives(path.to) else { continue }
            var kept = path
            if case .path(let other) = path.from { kept.from = .path(newIndex[other]) }
            if case .path(let other) = path.to { kept.to = .path(newIndex[other]) }
            newIndex[index] = result.paths.count
            result.paths.append(kept)
        }

        // Union-find over groups and paths: element `groupCount + p` is path p.
        var pieces = UnionFind(count: groupCount + result.paths.count + groupCount)
        func element(_ attachment: Attachment) -> Int {
            switch attachment {
            case .group(let group): group
            case .path(let path): groupCount + path
            }
        }
        for (index, path) in result.paths.enumerated() {
            pieces.union(element(path.from), groupCount + index)
            pieces.union(element(path.to), groupCount + index)
        }
        var groupOfPad: [Int: Int] = [:]
        for (index, group) in plan.groups.enumerated() {
            for pad in group.pads { groupOfPad[pad] = index }
        }
        let root = plan.order[0].group
        var handled = Array(repeating: false, count: groupCount)
        var ownVias: [Int] = []
        for path in result.paths { appendVias(of: path.nodes, to: &ownVias) }

        for (group, _) in plan.order where !handled[group] {
            if Task.isCancelled { cancelled = true; break }
            RoutingPace.breathe()
            let rootPiece = pieces.find(root)
            let piece = pieces.find(group)
            if piece == rootPiece { continue }
            let members = (0..<groupCount).filter { pieces.find($0) == piece }
            for member in members { handled[member] = true }
            if members.contains(where: { plan.unreachable[$0] }) {
                result.failed.append(group)
                continue
            }
            let seedGroups = (0..<groupCount).filter { pieces.find($0) == rootPiece }
            let seedPaths = result.paths.indices.filter { pieces.find(groupCount + $0) == rootPiece }
            let targetPaths = result.paths.indices.filter { pieces.find(groupCount + $0) == piece }

            var widthClass = members.map { plan.groupClass[$0] }.min() ?? plan.widthClass
            var found: (path: [Int32], from: Attachment, to: Attachment)?
            while true {
                found = connect(
                    net: net, widthClass: widthClass, hard: hard, plan: plan, paths: result.paths,
                    seedGroups: seedGroups, seedPaths: seedPaths, targetGroups: members, targetPaths: targetPaths,
                    groupOfPad: groupOfPad, ownVias: ownVias
                )
                if found != nil || cancelled || widthClass <= plan.minimumClass { break }
                widthClass = plan.minimumClass
            }
            if cancelled { break }
            guard let found else {
                result.failed.append(group)
                if !hard { for member in members { plan.unreachable[member] = true } }
                continue
            }
            for member in members { plan.groupClass[member] = widthClass }
            let index = result.paths.count
            result.paths.append(ConnectionPath(nodes: found.path, widthClass: widthClass, from: found.from, to: found.to))
            pieces.union(element(found.from), groupCount + index)
            pieces.union(element(found.to), groupCount + index)
            appendVias(of: found.path, to: &ownVias)
        }
        plans[planIndex] = plan
        (result.segments, result.vias, result.viaPaths) = geometry(of: result.paths, net: net)
        return result
    }

    /// Adds the cells where `nodes` changes layer.
    private func appendVias(of nodes: [Int32], to vias: inout [Int]) {
        let plane = grid.plane
        for index in nodes.indices.dropFirst() {
            let a = Int(nodes[index - 1]), b = Int(nodes[index])
            if a < nodeCount, b < nodeCount, a != b, a % plane == b % plane { vias.append(b % plane) }
        }
    }

    /// Searches from the seed groups and paths to any node of the target
    /// groups (pads and existing copper) and paths. Returns the path and what
    /// it starts and ends on.
    private func connect(
        net: Int32,
        widthClass: Int,
        hard: Bool,
        plan: NetPlan,
        paths: [ConnectionPath],
        seedGroups: [Int],
        seedPaths: [Int],
        targetGroups: [Int],
        targetPaths: [Int],
        groupOfPad: [Int: Int],
        ownVias: [Int]
    ) -> (path: [Int32], from: Attachment, to: Attachment)? {
        installEscapes(net: net, widthClass: widthClass)
        let plane = grid.plane
        func classAt(_ node: Int32) -> Int {
            installedNeck.pads.isEmpty || neckMark[Int(node) % plane] != neckGeneration ? widthClass : installedNeck.widthClass
        }
        /// What each grid node belongs to, for telling what a path starts or
        /// ends on. Group copper wins over a path through the same node.
        var owner: [Int32: Attachment] = [:]
        // A pad an earlier attempt's tracks cut off from its pour is joined
        // by a track to copper of the net's, not by reaching into a pour
        // that other nets' tracks can cut up again.
        let byTrack = targetGroups.contains { plan.groups[$0].detached }
        func collect(groups: [Int], paths pathIndices: [Int], into nodes: inout [Int32]) {
            for index in pathIndices {
                for node in paths[index].nodes where Int(node) < nodeCount && isAllowed(Int(node), net: net, widthClass: classAt(node)) {
                    nodes.append(node)
                    owner[node] = .path(index)
                }
            }
            for group in groups {
                padNodes(plan.groups[group], into: &nodes)
                let start = nodes.count
                existingNodes(plan.groups[group], net: net, widthClass: widthClass, into: &nodes)
                if !byTrack { pourNodes(plan.groups[group], net: net, widthClass: widthClass, into: &nodes) }
                for node in nodes[start...] { owner[node] = .group(group) }
            }
        }

        targetGeneration &+= 1
        var targets: [Int32] = []
        collect(groups: targetGroups, paths: targetPaths, into: &targets)
        guard !targets.isEmpty else { return nil }
        var box = (x0: Int.max, y0: Int.max, x1: Int.min, y1: Int.min)
        var targetLayers: UInt64 = 0
        for node in targets {
            target[Int(node)] = targetGeneration
            let (point, layer) = location(of: node)
            let cell = grid.nearest(point)
            box = (min(box.x0, cell.x), min(box.y0, cell.y), max(box.x1, cell.x), max(box.y1, cell.y))
            targetLayers |= 1 << UInt64(layer)
        }

        var seedNodes: [Int32] = []
        collect(groups: seedGroups, paths: seedPaths, into: &seedNodes)
        var seeds: [(node: Int32, cost: Int)] = []
        seeds.reserveCapacity(seedNodes.count)
        for node in seedNodes {
            if Int(node) >= nodeCount {
                seeds.append((node, 0))
                continue
            }
            let occupied = Int(presence[classAt(node)][Int(node)])
            if hard && occupied > 0 { continue }
            seeds.append((node, occupied * presentFactor * 100 / fixedOne))
        }
        guard !seeds.isEmpty else { return nil }
        // Search near the target first: a connection that has to pass
        // crowded ground would otherwise flood the whole board with cheaper
        // nodes before taking it. The window reaches past the nearest seed.
        var nearest = Int.max
        for seed in seeds {
            let (point, _) = location(of: seed.node)
            let cell = grid.nearest(point)
            let dx = max(0, box.x0 - cell.x, cell.x - box.x1)
            let dy = max(0, box.y0 - cell.y, cell.y - box.y1)
            nearest = min(nearest, max(dx, dy))
        }
        let margin = nearest + Int((5_000_000 / grid.pitch).rounded(.up))
        let window = (x0: max(0, box.x0 - margin), y0: max(0, box.y0 - margin), x1: min(grid.width - 1, box.x1 + margin), y1: min(grid.height - 1, box.y1 + margin))
        let everywhere = (x0: 0, y0: 0, x1: grid.width - 1, y1: grid.height - 1)
        var found = search(net: net, widthClass: widthClass, hard: hard, seeds: seeds, ownVias: ownVias, targetBox: box, targetLayers: targetLayers, allowedLayers: plan.layers, window: window)
        if found == nil, !cancelled, window != everywhere {
            found = search(net: net, widthClass: widthClass, hard: hard, seeds: seeds, ownVias: ownVias, targetBox: box, targetLayers: targetLayers, allowedLayers: plan.layers, window: everywhere)
        }
        guard let path = found, let first = path.first, let last = path.last else { return nil }
        func attachment(of node: Int32) -> Attachment {
            if Int(node) >= nodeCount { return .group(groupOfPad[(Int(node) - nodeCount) / grid.layers] ?? targetGroups[0]) }
            return owner[node] ?? .group(targetGroups[0])
        }
        return (path, attachment(of: first), attachment(of: last))
    }

    /// The copper a set of paths makes: collinear grid steps merged into one
    /// segment, escapes as their own segments, and via cells.
    func geometry(of paths: [ConnectionPath], net: Int32) -> ([RoutedSegment], [Int], [Int32]) {
        var segments: [RoutedSegment] = []
        var vias: [Int] = []
        var viaPaths: [Int32] = []
        let plane = grid.plane
        for (pathIndex, path) in paths.enumerated() {
            let pathID = Int32(pathIndex)
            var runStart: Vector?
            var runEnd = Vector(0, 0)
            var runLayer = 0
            var runDirection = Vector(0, 0)
            var half = 0.0
            func flush() {
                if let start = runStart, start != runEnd {
                    segments.append(RoutedSegment(layer: runLayer, a: start, b: runEnd, half: half, path: pathID))
                }
                runStart = nil
            }
            for index in 1..<max(1, path.nodes.count) {
                let a = path.nodes[index - 1]
                let b = path.nodes[index]
                if Int(a) >= nodeCount || Int(b) >= nodeCount {
                    flush()
                    let padNode = Int(a) >= nodeCount ? a : b
                    let slot = Int(padNode) - nodeCount
                    let pad = slot / grid.layers
                    let (from, layer) = location(of: padNode)
                    let to = location(of: Int(a) >= nodeCount ? b : a).point
                    if from != to {
                        segments.append(RoutedSegment(layer: layer, a: from, b: to, half: escapeHalf(pad: pad, widthClass: path.widthClass), path: pathID))
                    }
                    continue
                }
                let (pa, la) = location(of: a)
                let (pb, lb) = location(of: b)
                if la != lb {
                    flush()
                    let cell = Int(a) % plane
                    if !vias.contains(cell) {
                        vias.append(cell)
                        viaPaths.append(pathID)
                    }
                    continue
                }
                let direction = pb - pa
                let stepHalf = stepHalf(a, b, net: net, widthClass: path.widthClass)
                if runStart != nil, runLayer == la, runEnd == pa, direction == runDirection, stepHalf == half {
                    runEnd = pb
                } else {
                    flush()
                    runStart = pa
                    runEnd = pb
                    runLayer = la
                    runDirection = direction
                    half = stepHalf
                }
            }
            flush()
        }
        return (segments, vias, viaPaths)
    }

    // MARK: Occupancy

    /// Adds the net's copper to the presence maps and the routed index.
    func commit(planIndex: Int, _ route: NetRoute) {
        let net = Int(plans[planIndex].net)
        routes[net] = route
        stamp(net: net, route: route)
        var indexed = route.segments
        for (cell, path) in zip(route.vias, route.viaPaths) {
            let center = grid.position(ofCell: cell)
            for layer in 0..<grid.layers { indexed.append(RoutedSegment(layer: layer, a: center, b: center, half: viaRadius, path: path)) }
        }
        routed.add(indexed, net: Int32(net))
    }

    func ripUp(planIndex: Int) {
        let net = Int(plans[planIndex].net)
        guard routes[net] != nil else { return }
        unstamp(net: net)
        stamps[net] = nil
        viaStamps[net] = nil
        routed.remove(net: Int32(net))
        routes[net] = nil
    }

    /// Records, for every width class, the grid points where a track of that
    /// class would come too close to this net's copper, and the same for vias.
    private func stamp(net: Int, route: NetRoute) {
        let plane = grid.plane
        var perClass: [[Int32]] = []
        for k in widths.indices {
            stampGeneration &+= 1
            let generation = stampGeneration
            var cells: [Int32] = []
            for segment in route.segments {
                rasterize(segment.a, segment.b, reach: halves[k] + segment.half + clearance + clearanceSlack) { cell in
                    let node = segment.layer * plane + cell
                    if stampMark[node] != generation {
                        stampMark[node] = generation
                        cells.append(Int32(node))
                    }
                }
            }
            for via in route.vias {
                let center = grid.position(ofCell: via)
                rasterize(center, center, reach: halves[k] + viaRadius + clearance + clearanceSlack) { cell in
                    for layer in 0..<grid.layers {
                        let node = layer * plane + cell
                        if stampMark[node] != generation {
                            stampMark[node] = generation
                            cells.append(Int32(node))
                        }
                    }
                }
            }
            for node in cells { presence[k][Int(node)] &+= 1 }
            perClass.append(cells)
        }
        stamps[net] = perClass

        stampGeneration &+= 1
        let generation = stampGeneration
        var viaCells: [Int32] = []
        func mark(_ cell: Int) {
            // Via cells live in the first layer's slots of the mark array.
            if stampMark[cell] != generation {
                stampMark[cell] = generation
                viaCells.append(Int32(cell))
            }
        }
        for segment in route.segments {
            rasterize(segment.a, segment.b, reach: viaRadius + segment.half + clearance + clearanceSlack, mark)
        }
        for via in route.vias {
            let center = grid.position(ofCell: via)
            rasterize(center, center, reach: 2 * viaRadius + clearance + clearanceSlack, mark)
        }
        for cell in viaCells { viaPresence[Int(cell)] &+= 1 }
        viaStamps[net] = viaCells
    }

    private func unstamp(net: Int) {
        if let perClass = stamps[net] {
            for (k, cells) in perClass.enumerated() {
                for node in cells { presence[k][Int(node)] &-= 1 }
            }
        }
        if let cells = viaStamps[net] {
            for cell in cells { viaPresence[Int(cell)] &-= 1 }
        }
    }

    /// Calls `body` with every cell (in one layer's plane) whose grid point is
    /// closer than `reach` to the segment from `a` to `b`.
    private func rasterize(_ a: Vector, _ b: Vector, reach: Double, _ body: (Int) -> Void) {
        let box = Box(minX: min(a.x, b.x), minY: min(a.y, b.y), maxX: max(a.x, b.x), maxY: max(a.y, b.y)).expanded(by: reach)
        guard let range = grid.cells(in: box) else { return }
        let reachSquared = reach * reach
        for y in range.y0...range.y1 {
            for x in range.x0...range.x1 where pointSegmentDistanceSquared(grid.position(x: x, y: y), a, b) < reachSquared {
                body(y * grid.width + x)
            }
        }
    }

    // MARK: Negotiation

    /// Finds which of the given plans' nets crowd another net's copper,
    /// raises the history cost around each conflict, and returns them with
    /// every net they crowd.
    ///
    /// Checking a net's own grid points finds every conflict it takes part
    /// in: where its track comes too close to another, either one of its
    /// points is too close to the other track, or one of the other's points is
    /// too close to it, and then (with grid steps shorter than the spacing)
    /// so is a point of its own. So only nets that moved need checking.
    func conflictedNets(among planIndices: [Int]) -> [Bool] {
        var conflicted = Array(repeating: false, count: problem.nets.count)
        let plane = grid.plane
        let routedClearance = clearance + clearanceSlack
        var partners: [(net: Int32, path: Int32)] = []
        for planIndex in planIndices {
            let net = Int(plans[planIndex].net)
            guard var route = routes[net] else { continue }
            unstamp(net: net)
            func flagPartners() {
                for partner in partners {
                    conflicted[Int(partner.net)] = true
                    let index = Int(partner.path)
                    if index >= 0, let count = routes[Int(partner.net)]?.paths.count, index < count {
                        routes[Int(partner.net)]?.paths[index].conflicted = true
                    }
                }
            }
            for pathIndex in route.paths.indices {
                let path = route.paths[pathIndex]
                func flag(at point: Vector, layer: Int, half: Double) {
                    conflicted[net] = true
                    route.paths[pathIndex].conflicted = true
                    routed.conflictingPaths(point, point, half: half, layer: layer, excluding: Int32(net), clearance: routedClearance, into: &partners)
                    flagPartners()
                    bumpHistory(around: point, layer: layer)
                }
                for (index, node) in path.nodes.enumerated() {
                    let n = Int(node)
                    if n >= nodeCount {
                        let other = index > 0 ? path.nodes[index - 1] : (index + 1 < path.nodes.count ? path.nodes[index + 1] : node)
                        guard Int(other) < nodeCount else { continue }
                        let (center, layer) = location(of: node)
                        let to = location(of: other).point
                        let edgeHalf = escapeHalf(pad: (n - nodeCount) / grid.layers, widthClass: path.widthClass)
                        if routed.hasConflict(center, to, half: edgeHalf, layer: layer, excluding: Int32(net), clearance: routedClearance) {
                            conflicted[net] = true
                            route.paths[pathIndex].conflicted = true
                            routed.conflictingPaths(center, to, half: edgeHalf, layer: layer, excluding: Int32(net), clearance: routedClearance, into: &partners)
                            flagPartners()
                            bumpHistory(around: to, layer: layer)
                        }
                        continue
                    }
                    let nodeClass = widthClass(atCell: n % plane, net: Int32(net), widthClass: path.widthClass)
                    if presence[nodeClass][n] > 0 {
                        let (point, layer) = location(of: node)
                        flag(at: point, layer: layer, half: halves[nodeClass])
                    }
                    if index > 0, Int(path.nodes[index - 1]) < nodeCount, Int(path.nodes[index - 1]) % plane == n % plane, path.nodes[index - 1] != node {
                        if viaPresence[n % plane] > 0 {
                            let point = grid.position(ofCell: n % plane)
                            for layer in 0..<grid.layers { flag(at: point, layer: layer, half: viaRadius) }
                        }
                    }
                }
            }
            // Partners flagged earlier in this loop may include this net.
            if let current = routes[net] {
                for index in route.paths.indices where current.paths[index].conflicted { route.paths[index].conflicted = true }
            }
            routes[net] = route
            if let perClass = stamps[net] {
                for (k, cells) in perClass.enumerated() {
                    for node in cells { presence[k][Int(node)] &+= 1 }
                }
            }
            if let cells = viaStamps[net] {
                for cell in cells { viaPresence[Int(cell)] &+= 1 }
            }
        }
        return conflicted
    }

    /// Tries to make room for a net with failed connections after the final
    /// pass: rips up other nets' paths near the pads it couldn't reach,
    /// routes it first, then reroutes the others around it. Keeps the result
    /// only if fewer connections fail overall.
    func rescue(planIndex: Int, planOfNet: [Int32: Int]) {
        let net = plans[planIndex].net
        guard let route = routes[Int(net)], !route.failed.isEmpty else { return }
        var blockers: [Int32: Set<Int32>] = [:]
        var found: [(net: Int32, path: Int32)] = []
        // Clear around both ends: the group that couldn't be reached and the
        // group it was to join (its parent in Prim's order).
        var ends = Set(route.failed)
        for entry in plans[planIndex].order where ends.contains(entry.group) && entry.parent >= 0 {
            ends.insert(entry.parent)
        }
        for group in ends.sorted() {
            for pad in plans[planIndex].groups[group].pads {
                let center = problem.pads[pad].center
                for layer in 0..<grid.layers {
                    routed.conflictingPaths(center, center, half: 1_500_000, layer: layer, excluding: net, clearance: clearance, into: &found)
                    for hit in found where hit.path >= 0 { blockers[hit.net, default: []].insert(hit.path) }
                }
            }
        }
        let blockerPlans = blockers.keys.compactMap { planOfNet[$0] }.sorted()
        guard !blockerPlans.isEmpty else { return }
        let involved = [planIndex] + blockerPlans
        let saved = involved.map { routes[Int(plans[$0].net)] }
        let savedPlans = involved.map { plans[$0] }
        let before = saved.reduce(0) { $0 + ($1?.failed.count ?? 0) }

        for index in involved { ripUp(planIndex: index) }
        var after = 0
        let first = self.route(planIndex: planIndex, hard: true, keeping: saved[0])
        commit(planIndex: planIndex, first)
        after += first.failed.count
        for (offset, index) in blockerPlans.enumerated() {
            var kept = saved[offset + 1]
            for path in blockers[plans[index].net] ?? [] where Int(path) < kept?.paths.count ?? 0 {
                kept?.paths[Int(path)].conflicted = true
            }
            let rerouted = self.route(planIndex: index, hard: true, keeping: kept)
            commit(planIndex: index, rerouted)
            after += rerouted.failed.count
            if cancelled { break }
        }
        if after >= before || cancelled {
            for index in involved { ripUp(planIndex: index) }
            for (offset, index) in involved.enumerated() {
                plans[index] = savedPlans[offset]
                if let route = saved[offset] { commit(planIndex: index, route) }
            }
        }
    }

    private func bumpHistory(around point: Vector, layer: Int) {
        let base = layer * grid.plane
        rasterize(point, point, reach: grid.pitch * 2.1) { cell in
            history[base + cell] = min(history[base + cell] + 60, 100_000)
        }
    }
}

/// A binary min-heap of nodes keyed by priority, ties broken by node index so
/// every run expands nodes in the same order.
struct NodeHeap {
    private var items: [UInt64] = []
    private static let nodeBits: UInt64 = 27

    mutating func removeAll() {
        items.removeAll(keepingCapacity: true)
    }

    mutating func push(priority: Int, node: Int) {
        // In UInt64, not Int: Int is 32 bits in the browser build.
        let key = (min(UInt64(max(priority, 0)), (1 << 36) - 1) << Self.nodeBits) | UInt64(node)
        items.append(key)
        var child = items.count - 1
        while child > 0 {
            let parent = (child - 1) >> 1
            if items[parent] <= key { break }
            items[child] = items[parent]
            child = parent
        }
        items[child] = key
    }

    mutating func pop() -> Int? {
        guard let first = items.first else { return nil }
        let last = items.removeLast()
        if !items.isEmpty {
            var parent = 0
            let count = items.count
            while true {
                var child = 2 * parent + 1
                if child >= count { break }
                if child + 1 < count && items[child + 1] < items[child] { child += 1 }
                if items[child] >= last { break }
                items[parent] = items[child]
                parent = child
            }
            items[parent] = last
        }
        return Int(first & ((1 << Self.nodeBits) - 1))
    }
}
