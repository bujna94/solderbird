import PCBCore

/// Checks a design's copper, holes and stackup against its design rules and,
/// optionally, a fab's capabilities.
public struct DesignRuleChecker: Sendable {
    /// When set, every limit is the stricter of the board's own rules and the
    /// profile: the design must meet what the user asked for *and* what the
    /// fab can build.
    public var profile: FabProfile?

    public init(profile: FabProfile? = nil) {
        self.profile = profile
    }

    /// Checks `design`. Pass `fills` when the zone fills are already computed
    /// (they're needed to see what copper pours connect).
    public func check(_ design: Design, fills: [ID<Zone>: PolygonSet]? = nil) -> DRCReport {
        check(design, connections: CopperConnections(design: design, fills: fills ?? ZoneFiller.fill(design)))
    }

    /// Checks `design`, whose copper `connections` already joined up.
    func check(_ design: Design, connections: CopperConnections) -> DRCReport {
        var run = CheckRun(design: design, limits: Limits(rules: design.board.rules, profile: profile), connections: connections)
        run.checkStackup()
        run.checkLayers()
        run.checkTracksAndVias()
        run.checkHoleSizes()
        run.checkCopperPairs()
        run.checkEdges()
        run.checkHoleSpacing()
        run.checkKeepouts()
        run.checkKeepoutAreas()
        run.checkUnrouted()
        let sorted = run.violations.sorted { a, b in
            if a.kind != b.kind { return a.kind < b.kind }
            if a.location.x != b.location.x { return a.location.x < b.location.x }
            if a.location.y != b.location.y { return a.location.y < b.location.y }
            return a.message < b.message
        }
        return DRCReport(violations: sorted)
    }

    /// Airwires for every net whose pads copper doesn't fully connect: a
    /// minimum spanning tree over the connected islands, each line joining the
    /// two nearest pads of two islands.
    public func ratsnest(for design: Design, fills: [ID<Zone>: PolygonSet]? = nil) -> [RatsnestLine] {
        CopperConnections(design: design, fills: fills ?? ZoneFiller.fill(design)).ratsnest()
    }
}

/// Which pieces of a design's copper join up, through touching copper and
/// pours: what the airwires come from. Worked out once and shared by the
/// quick check after an edit and the design rule check.
struct CopperConnections: Sendable {
    let geometry: CopperGeometry
    let grid: SpatialGrid
    /// Same-net copper whose shapes (and boxes) touch, joined, and copper a
    /// pour of its net reaches.
    let islands: UnionFind
    /// The pours' copper the connections were worked out with.
    let fills: [ID<Zone>: PolygonSet]

    init(design: Design, fills: [ID<Zone>: PolygonSet]) {
        self.fills = fills
        geometry = CopperGeometry(design: design)
        var grid = SpatialGrid(geometry.items.map(\.shape.bounds))
        var islands = connectivity(geometry, grid: &grid)
        joinThroughZones(&islands, geometry: geometry, design: design, fills: fills)
        self.grid = grid
        self.islands = islands
    }

    func ratsnest() -> [RatsnestLine] {
        ratsnestLines(geometry, islands: islands)
    }
}

/// The limits in force for one check.
struct Limits {
    var minTrackWidth: Length
    var minClearance: Length
    var minViaDrill: Length
    var minViaDiameter: Length
    var minAnnularRing: Length
    var edgeClearance: Length
    var minHoleSize: Length
    var minNonPlatedHoleSize: Length
    var maxHoleSize: Length?
    var minHoleToHole: Length
    var minViaHoleToHole: Length
    var layerCounts: [Int]?
    var thicknesses: [Length]?

    /// The smallest drill every listed fab makes without surcharge.
    static let commonMinimumHole = Length.mm(0.2)

    init(rules: DesignRules, profile: FabProfile?) {
        let ruleRing = (rules.minViaDiameter - rules.minViaDrill) / 2
        guard let profile else {
            // Without a fab, derive the extra limits from the board's rules.
            minTrackWidth = rules.minTrackWidth
            minClearance = rules.minClearance
            minViaDrill = rules.minViaDrill
            minViaDiameter = rules.minViaDiameter
            minAnnularRing = ruleRing
            edgeClearance = rules.edgeClearance
            // The via drill is the smallest hole the designer will *add*; a
            // footprint's own holes (e.g. 0.2 mm thermal vias in a module's
            // ground pad) are judged against what fabs commonly drill.
            minHoleSize = min(rules.minViaDrill, Self.commonMinimumHole)
            minNonPlatedHoleSize = min(rules.minViaDrill, Self.commonMinimumHole)
            maxHoleSize = nil
            minHoleToHole = rules.minClearance
            minViaHoleToHole = rules.minClearance
            return
        }
        minTrackWidth = max(rules.minTrackWidth, profile.minTrackWidth)
        minClearance = max(rules.minClearance, profile.minClearance)
        minViaDrill = max(rules.minViaDrill, profile.minViaDrill)
        minViaDiameter = max(rules.minViaDiameter, profile.minViaDiameter)
        minAnnularRing = max(ruleRing, profile.minAnnularRing)
        edgeClearance = max(rules.edgeClearance, profile.edgeClearance)
        minHoleSize = profile.minHoleSize
        minNonPlatedHoleSize = profile.minNonPlatedHoleSize
        maxHoleSize = profile.maxHoleSize
        minHoleToHole = profile.minHoleToHole
        minViaHoleToHole = profile.minViaHoleToHole
        layerCounts = profile.supportedLayerCounts
        thicknesses = profile.boardThicknesses
    }
}

/// Disjoint sets over copper items, for which items copper joins together.
struct UnionFind {
    private var parent: [Int]

    init(count: Int) {
        parent = Array(0..<count)
    }

    mutating func find(_ item: Int) -> Int {
        var root = item
        while parent[root] != root { root = parent[root] }
        var current = item
        while parent[current] != root {
            let next = parent[current]
            parent[current] = root
            current = next
        }
        return root
    }

    mutating func union(_ a: Int, _ b: Int) {
        let (rootA, rootB) = (find(a), find(b))
        if rootA != rootB { parent[max(rootA, rootB)] = min(rootA, rootB) }
    }
}

/// Gaps below half a nanometer round to zero: the shapes touch.
private let touching = 0.5

private func length(_ nanometers: Double) -> Length {
    .nm(Int64(nanometers.rounded()))
}

/// Joins islands connected through copper pours. The zone filler merges
/// every same-net pad, via and track it reaches into the fill, so an item
/// connects to a fill piece when a point of its copper lies inside it.
func joinThroughZones(_ islands: inout UnionFind, geometry: CopperGeometry, design: Design, fills: [ID<Zone>: PolygonSet]) {
    for zone in design.zones {
        guard let fill = fills[zone.id], !fill.isEmpty, let netID = zone.net,
              let net = geometry.nets.firstIndex(where: { $0.id == netID }),
              zone.layer.index < 64
        else { continue }
        let layerBit: UInt64 = 1 << UInt64(zone.layer.index)
        let candidates = geometry.items.indices.filter { geometry.items[$0].net == net && geometry.items[$0].layers & layerBit != 0 }
        for polygon in fill.polygons.map(IndexedPolygon.init) {
            let bounds = polygon.polygon.bounds
            var first: Int?
            for index in candidates {
                let probes = geometry.items[index].shape.probes
                guard probes.contains(where: { probe in
                    let point = probe.point
                    return bounds.contains(point) && polygon.contains(point)
                }) else { continue }
                if let first { islands.union(first, index) } else { first = index }
            }
        }
    }
}

/// Joins same-net copper that touches on a shared layer and whose boxes
/// overlap.
func connectivity(_ geometry: CopperGeometry, grid: inout SpatialGrid) -> UnionFind {
    let items = geometry.items
    var islands = UnionFind(count: items.count)
    for i in items.indices {
        let a = items[i]
        let reach = a.shape.bounds
        grid.forEachCandidate(in: reach) { j in
            guard j > i else { return }
            let b = items[j]
            guard a.net == b.net, a.layers & b.layers != 0, reach.intersects(b.shape.bounds) else { return }
            if separation(a.shape, b.shape).distance < touching {
                islands.union(i, j)
            }
        }
    }
    return islands
}

/// The distance between two boxes, zero when they overlap: never more than
/// the distance between any shapes inside them.
private func boxGap(_ a: Box, _ b: Box) -> Double {
    let dx = max(0, max(b.minX - a.maxX, a.minX - b.maxX))
    let dy = max(0, max(b.minY - a.maxY, a.minY - b.maxY))
    return (dx * dx + dy * dy).squareRoot()
}

func ratsnestLines(_ geometry: CopperGeometry, islands: UnionFind) -> [RatsnestLine] {
    var islands = islands
    var lines: [RatsnestLine] = []
    for (netIndex, padIndices) in geometry.padsByNet.enumerated() where padIndices.count > 1 {
        // Group the net's pads by island, in pad order.
        var islandOf: [Int: Int] = [:]
        var groups: [[Int]] = []
        for padIndex in padIndices {
            let pad = geometry.pads[padIndex]
            let root = pad.item.map { islands.find($0) } ?? -(padIndex + 1)
            if let group = islandOf[root] {
                groups[group].append(padIndex)
            } else {
                islandOf[root] = groups.count
                groups.append([padIndex])
            }
        }
        guard groups.count > 1 else { continue }

        // Prim's algorithm over islands, with pad-to-pad distances as weights.
        var inTree = Array(repeating: false, count: groups.count)
        var best = Array(repeating: (distance: Double.infinity, from: 0, to: 0), count: groups.count)
        var added = 0
        for _ in groups.indices {
            inTree[added] = true
            for from in groups[added] {
                let start = Vec(geometry.pads[from].center)
                for (group, members) in groups.enumerated() where !inTree[group] {
                    for to in members {
                        let distance = (Vec(geometry.pads[to].center) - start).length
                        if distance < best[group].distance {
                            best[group] = (distance, from, to)
                        }
                    }
                }
            }
            var next: Int?
            for group in groups.indices where !inTree[group] {
                if next == nil || best[group].distance < best[next!].distance { next = group }
            }
            guard let next else { break }
            let (_, from, to) = best[next]
            lines.append(RatsnestLine(
                net: geometry.nets[netIndex].id,
                from: geometry.pads[from].pin,
                to: geometry.pads[to].pin,
                start: geometry.pads[from].center,
                end: geometry.pads[to].center
            ))
            added = next
        }
    }
    return lines
}

/// One check of one design: the geometry, the limits and what was found.
private struct CheckRun {
    let design: Design
    let limits: Limits
    let geometry: CopperGeometry
    var copperGrid: SpatialGrid
    var islands: UnionFind
    let fills: [ID<Zone>: PolygonSet]
    var violations: [DRCViolation] = []

    init(design: Design, limits: Limits, connections: CopperConnections) {
        self.design = design
        self.limits = limits
        fills = connections.fills
        geometry = connections.geometry
        copperGrid = connections.grid
        islands = connections.islands
    }

    // MARK: Naming

    private func netName(_ net: Int) -> String? {
        net < geometry.nets.count ? geometry.nets[net].name : nil
    }

    private func name(_ owner: Owner, net: Int?) -> String {
        let suffix = net.map { netName($0).map { " (\($0))" } ?? " (no net)" } ?? ""
        switch owner {
        case .pad(let part, let pad):
            let reference = design.parts[part].reference
            let number = design.footprint(of: design.parts[part])?.pads[pad].number ?? ""
            return number.isEmpty ? "\(reference) hole" : "\(reference) pad \(number)\(suffix)"
        case .track:
            return "Track\(suffix)"
        case .via:
            return "Via\(suffix)"
        case .mountingHole:
            return "Mounting hole"
        }
    }

    private func layerName(_ index: Int) -> String {
        if index == 0 { return "the top layer" }
        if index == geometry.layerCount - 1 { return "the bottom layer" }
        return "inner layer \(index)"
    }

    /// The single layer in `mask`, if there's exactly one.
    private func singleLayer(_ mask: UInt64) -> CopperLayer? {
        mask.nonzeroBitCount == 1 ? CopperLayer(index: mask.trailingZeroBitCount) : nil
    }

    private func layerPhrase(_ mask: UInt64) -> String {
        if let layer = singleLayer(mask) { return " on \(layerName(layer.index))" }
        return mask.nonzeroBitCount == geometry.layerCount ? " on every layer" : " on \(mask.nonzeroBitCount) layers"
    }

    /// A violation with the IDs of everything in `owners` filled in.
    private func violation(
        _ kind: DRCViolation.Kind,
        _ message: String,
        owners: [Owner],
        nets: [Int] = [],
        location: Vec,
        layer: CopperLayer? = nil,
        measured: Length? = nil,
        required: Length? = nil
    ) -> DRCViolation {
        var result = DRCViolation(kind: kind, message: message, location: location.point, layer: layer, measured: measured, required: required)
        for owner in owners {
            switch owner {
            case .pad(let partIndex, let padIndex):
                let part = design.parts[partIndex]
                if !result.parts.contains(part.id) { result.parts.append(part.id) }
                if let number = design.footprint(of: part)?.pads[padIndex].number, !number.isEmpty {
                    result.pins.append(PinReference(part: part.id, pad: number))
                }
            case .track(let index):
                result.tracks.append(design.tracks[index].id)
            case .via(let index):
                result.vias.append(design.vias[index].id)
            case .mountingHole(let index):
                result.holes.append(design.board.holes[index].id)
            }
        }
        for net in nets where net < geometry.nets.count {
            let id = geometry.nets[net].id
            if !result.nets.contains(id) { result.nets.append(id) }
        }
        return result
    }

    // MARK: Checks

    mutating func checkStackup() {
        let stackup = design.board.stackup
        let center = Vec(design.board.bounds.center)
        if let counts = limits.layerCounts, !counts.contains(stackup.copperLayerCount) {
            let offered = counts.map(String.init).joined(separator: ", ")
            violations.append(violation(.stackup, "\(stackup.copperLayerCount) copper layers aren't offered; choose \(offered).", owners: [], location: center))
        }
        if let thicknesses = limits.thicknesses, !thicknesses.contains(stackup.thickness) {
            let offered = thicknesses.map(\.description).joined(separator: ", ")
            violations.append(violation(.stackup, "A \(stackup.thickness) board isn't offered; choose \(offered).", owners: [], location: center, measured: stackup.thickness))
        }
    }

    /// Copper on a layer the board doesn't have (from a file made with more
    /// layers) is in no fab file and joins nothing.
    mutating func checkLayers() {
        let count = design.board.stackup.copperLayerCount
        let stale = design.tracks.indices.filter { !(0..<count).contains(design.tracks[$0].layer.index) }
        if let first = stale.first {
            var result = violation(
                .stackup,
                "\(stale.count) track\(stale.count == 1 ? " is" : "s are") on a copper layer this \(count)-layer board doesn't have. Delete \(stale.count == 1 ? "it" : "them") and route again.",
                owners: stale.map { .track($0) },
                location: Vec(design.tracks[first].start)
            )
            result.nets = Array(Set(stale.compactMap { design.tracks[$0].net }))
            violations.append(result)
        }
        let pours = design.zones.filter { !(0..<count).contains($0.layer.index) }.count
        if pours > 0 {
            violations.append(violation(
                .stackup,
                "\(pours) copper pour\(pours == 1 ? " is" : "s are") on a copper layer this \(count)-layer board doesn't have. Delete \(pours == 1 ? "it" : "them") or move \(pours == 1 ? "it" : "them") to another layer.",
                owners: [], location: Vec(design.board.bounds.center)
            ))
        }
    }

    mutating func checkTracksAndVias() {
        for (index, track) in design.tracks.enumerated() where track.width < limits.minTrackWidth {
            let middle = Vec(track.start).midpoint(Vec(track.end))
            var result = violation(
                .trackWidth,
                "Track is \(track.width) wide; the minimum is \(limits.minTrackWidth).",
                owners: [.track(index)],
                location: middle,
                layer: track.layer,
                measured: track.width,
                required: limits.minTrackWidth
            )
            result.nets = track.net.map { [$0] } ?? []
            violations.append(result)
        }
        for (index, via) in design.vias.enumerated() {
            let center = Vec(via.position)
            if via.drill < limits.minViaDrill {
                violations.append(violation(
                    .viaDrill, "Via drill is \(via.drill); the minimum is \(limits.minViaDrill).",
                    owners: [.via(index)], location: center, measured: via.drill, required: limits.minViaDrill
                ))
            }
            if via.diameter < limits.minViaDiameter {
                violations.append(violation(
                    .viaDiameter, "Via is \(via.diameter) across; the minimum is \(limits.minViaDiameter).",
                    owners: [.via(index)], location: center, measured: via.diameter, required: limits.minViaDiameter
                ))
            }
            let ring = (via.diameter - via.drill) / 2
            if ring < limits.minAnnularRing {
                violations.append(violation(
                    .annularRing, "Via annular ring is \(ring); the minimum is \(limits.minAnnularRing).",
                    owners: [.via(index)], location: center, measured: ring, required: limits.minAnnularRing
                ))
            }
        }
    }

    mutating func checkHoleSizes() {
        for hole in geometry.holes {
            // Via drills have their own rule.
            if case .via = hole.owner { continue }
            let minimum = hole.plated ? limits.minHoleSize : limits.minNonPlatedHoleSize
            let what = hole.plated ? "Plated hole" : "Unplated hole"
            let label = name(hole.owner, net: nil)
            if hole.minSize < minimum {
                violations.append(violation(
                    .holeTooSmall, "\(what) of \(label) is \(hole.minSize); the minimum is \(minimum).",
                    owners: [hole.owner], location: hole.shape.anchor, measured: hole.minSize, required: minimum
                ))
            }
            if let maximum = limits.maxHoleSize, hole.maxSize > maximum {
                violations.append(violation(
                    .holeTooLarge, "\(what) of \(label) is \(hole.maxSize); the largest drill is \(maximum).",
                    owners: [hole.owner], location: hole.shape.anchor, measured: hole.maxSize, required: maximum
                ))
            }
        }
    }

    mutating func checkCopperPairs() {
        // Nets at higher voltages need more space from the others (IPC-2221);
        // copper with no known voltage counts as 0 V. Each net's voltage is
        // read from its name once.
        let nets = geometry.nets
        let netLevels = nets.map(Net.VoltageLevel.init)
        func level(_ net: Int) -> Net.VoltageLevel { net < netLevels.count ? netLevels[net] : .none }
        // The most there can be between any two nets: the two highest, when
        // one may be below ground.
        let levels = netLevels.map { $0.voltage(to: .none) }.sorted(by: >)
        let highest = (levels.first ?? 0) + (levels.count > 1 ? levels[1] : 0)
        let widest = max(limits.minClearance, ConductorRules.spacing(forVoltage: highest))
        func required(_ a: Int, _ b: Int) -> (Length, volts: Double) {
            let difference = level(a).voltage(to: level(b))
            return (max(limits.minClearance, ConductorRules.spacing(forVoltage: difference)), difference)
        }

        // Every pair of copper on a shared layer within the widest clearance
        // of each other. Same-net copper whose boxes overlap was joined
        // already (`CopperConnections`); same-net copper further apart that
        // still touches (within rounding) joins here, for the unrouted check.
        var found: [(Int, Int, Separation, needed: Length, volts: Double)] = []
        let items = geometry.items
        let margin = Double(widest.nanometers)
        for i in items.indices {
            let a = items[i]
            let reach = a.shape.bounds.expanded(by: margin)
            copperGrid.forEachCandidate(in: reach) { j in
                guard j > i else { return }
                let b = items[j]
                guard a.layers & b.layers != 0, reach.intersects(b.shape.bounds) else { return }
                if a.net == b.net {
                    guard !a.shape.bounds.intersects(b.shape.bounds) else { return }
                    if separation(a.shape, b.shape).distance < touching {
                        islands.union(i, j)
                    }
                    return
                }
                // Copper with no net can't short or crowd other copper with no
                // net: before nets exist, a footprint's stacked pads (such as
                // USB-C A1/B12) would otherwise be reported as shorts.
                guard a.net < nets.count || b.net < nets.count else { return }
                var (needed, difference) = required(a.net, b.net)
                // A part's own pins are spaced by its maker, for the voltages
                // it's rated for.
                if case .pad(let partA, _) = a.owner, case .pad(let partB, _) = b.owner, partA == partB {
                    needed = limits.minClearance
                }
                // Shapes are never closer than their boxes: a pair whose boxes
                // are well clear can't break the rule.
                let (spacingA, spacingB) = (a.spacingShape, b.spacingShape)
                guard boxGap(spacingA.bounds, spacingB.bounds) < Double(needed.nanometers) + 2 else { return }
                var gap = separation(spacingA, spacingB)
                // Reaching into a convex hull crowds the pad but only touching
                // its copper shorts it.
                if gap.distance < touching, a.clearanceShape != nil || b.clearanceShape != nil {
                    let copper = separation(a.shape, b.shape)
                    if copper.distance >= touching { gap.distance = touching }
                }
                if gap.distance < touching || length(gap.distance) < needed {
                    found.append((i, j, gap, needed, difference))
                }
            }
        }
        for (i, j, gap, needed, difference) in found {
            let (a, b) = (items[i], items[j])
            let isShort = gap.distance < touching
            let shared = a.layers & b.layers
            let names = (name(a.owner, net: a.net), name(b.owner, net: b.net))
            let reason = needed > limits.minClearance ? " for the \(Int(difference.rounded())) V between them (IPC-2221)" : ""
            let message = isShort
                ? "\(names.0) touches \(names.1)\(layerPhrase(shared)), shorting different nets."
                : "\(names.0) is \(length(gap.distance)) from \(names.1)\(layerPhrase(shared)); they need \(needed)\(reason)."
            violations.append(violation(
                isShort ? .short : .clearance,
                message,
                owners: [a.owner, b.owner],
                nets: [a.net, b.net],
                location: gap.midpoint,
                layer: singleLayer(shared),
                measured: length(gap.distance),
                required: needed
            ))
        }
    }

    /// The gap from `shape` to the nearest board edge, zero if it's off the
    /// board, or nil if no edge is within `limit`.
    private func edgeGap(_ shape: Shape, edgeGrid: inout SpatialGrid, limit: Double) -> Separation? {
        guard geometry.isOnBoard(shape.anchor) else {
            return Separation(distance: 0, pointA: shape.anchor, pointB: shape.anchor)
        }
        var best: Separation?
        let edges = geometry.edges
        edgeGrid.forEachCandidate(in: shape.bounds.expanded(by: limit)) { index in
            let gap = separation(shape, edges[index])
            if gap.distance < best?.distance ?? .infinity { best = gap }
        }
        return best
    }

    mutating func checkEdges() {
        var edgeGrid = SpatialGrid(geometry.edges.map(\.bounds))
        let required = limits.edgeClearance
        let limit = Double(required.nanometers)
        var flagged: Set<Owner> = []

        for item in geometry.items {
            guard let gap = edgeGap(item.shape, edgeGrid: &edgeGrid, limit: limit), length(gap.distance) < required else { continue }
            flagged.insert(item.owner)
            let what = name(item.owner, net: item.net)
            let message = gap.distance < touching
                ? "\(what) reaches past the board edge; keep copper \(required) inside."
                : "\(what) is \(length(gap.distance)) from the board edge; it needs \(required)."
            violations.append(violation(
                .copperToEdge, message, owners: [item.owner], nets: [item.net], location: gap.midpoint,
                layer: singleLayer(item.layers), measured: length(gap.distance), required: required
            ))
        }
        // A hole inside flagged copper is already reported with it.
        for hole in geometry.holes where !flagged.contains(hole.owner) {
            guard let gap = edgeGap(hole.shape, edgeGrid: &edgeGrid, limit: limit), length(gap.distance) < required else { continue }
            let what = "\(name(hole.owner, net: nil))'s hole"
            let message = gap.distance < touching
                ? "\(what) reaches past the board edge; keep holes \(required) inside."
                : "\(what) is \(length(gap.distance)) from the board edge; it needs \(required)."
            violations.append(violation(
                .holeToEdge, message, owners: [hole.owner], location: gap.midpoint,
                measured: length(gap.distance), required: required
            ))
        }
    }

    mutating func checkHoleSpacing() {
        let holes = geometry.holes
        var grid = SpatialGrid(holes.map(\.shape.bounds))
        let margin = Double(max(limits.minHoleToHole, limits.minViaHoleToHole).nanometers)
        for i in holes.indices {
            let a = holes[i]
            grid.forEachCandidate(in: a.shape.bounds.expanded(by: margin)) { j in
                guard j > i else { return }
                let b = holes[j]
                let bothVias: Bool
                switch (a.owner, b.owner) {
                case (.via, .via): bothVias = true
                default: bothVias = false
                }
                let required = bothVias ? limits.minViaHoleToHole : limits.minHoleToHole
                let gap = separation(a.shape, b.shape)
                guard length(gap.distance) < required else { return }
                let names = (name(a.owner, net: nil), name(b.owner, net: nil))
                let message = gap.distance < touching
                    ? "The holes of \(names.0) and \(names.1) overlap."
                    : "The holes of \(names.0) and \(names.1) are \(length(gap.distance)) apart; they need \(required)."
                violations.append(violation(
                    .holeToHole, message, owners: [a.owner, b.owner], location: gap.midpoint,
                    measured: length(gap.distance), required: required
                ))
            }
        }
    }

    /// Copper near a hole it doesn't belong to: inside a mounting hole's
    /// keepout, too close to an unplated hole (which is a board edge), or to
    /// the ring of a plated mounting hole (which would join it to whatever
    /// else touches the ring on any layer).
    mutating func checkKeepouts() {
        let items = geometry.items
        for (index, hole) in design.board.holes.enumerated() {
            let radius = Double(hole.diameter.nanometers) / 2
            let keepout = Double(hole.keepoutDiameter.nanometers) / 2 - radius
            let required = max(hole.copperClearance(design.board.rules), limits.edgeClearance)
            let reach = Double(required.nanometers)
            let drill = Shape.circle(center: Vec(hole.position), radius: radius)
            var hits: [(Int, Separation)] = []
            copperGrid.forEachCandidate(in: drill.bounds.expanded(by: reach)) { itemIndex in
                let gap = separation(items[itemIndex].shape, drill)
                if length(gap.distance) < required { hits.append((itemIndex, gap)) }
            }
            for (itemIndex, gap) in hits.sorted(by: { $0.0 < $1.0 }) {
                let item = items[itemIndex]
                let what = name(item.owner, net: item.net)
                let message = gap.distance < keepout
                    ? "\(what) is \(length(gap.distance)) from a mounting hole, inside its \(hole.keepoutDiameter) keepout."
                    : hole.plated
                        ? "\(what) is \(length(gap.distance)) from a plated mounting hole; it needs \(required) to clear the hole's copper ring."
                        : "\(what) is \(length(gap.distance)) from a mounting hole; it needs \(required)."
                violations.append(violation(
                    .keepout,
                    message,
                    owners: [item.owner, .mountingHole(index)],
                    nets: [item.net],
                    location: gap.pointA,
                    layer: singleLayer(item.layers),
                    measured: length(gap.distance),
                    required: required
                ))
            }
        }

        // Unplated holes in footprints, such as a connector's locating pegs.
        // The part's own pads are placed around them by its maker.
        let required = limits.edgeClearance
        let reach = Double(required.nanometers)
        for hole in geometry.holes where !hole.plated {
            guard case .pad(let part, _) = hole.owner else { continue }
            var hits: [(Int, Separation)] = []
            copperGrid.forEachCandidate(in: hole.shape.bounds.expanded(by: reach)) { itemIndex in
                if case .pad(let other, _) = items[itemIndex].owner, other == part { return }
                let gap = separation(items[itemIndex].shape, hole.shape)
                if length(gap.distance) < required { hits.append((itemIndex, gap)) }
            }
            for (itemIndex, gap) in hits.sorted(by: { $0.0 < $1.0 }) {
                let item = items[itemIndex]
                violations.append(violation(
                    .keepout,
                    "\(name(item.owner, net: item.net)) is \(length(gap.distance)) from an unplated hole of \(design.parts[part].reference); it needs \(required).",
                    owners: [item.owner, hole.owner],
                    nets: [item.net],
                    location: gap.pointA,
                    layer: singleLayer(item.layers),
                    measured: length(gap.distance),
                    required: required
                ))
            }
        }
    }

    /// Footprint keep-out areas, such as the area under an RF module's
    /// antenna: tracks, vias, other parts' pads and pours inside one, as far
    /// as the area forbids each, on the layers it covers. Other parts'
    /// bodies in one are a placement issue (`Design.placementIssues`).
    mutating func checkKeepoutAreas() {
        let areas = design.placedKeepouts()
        guard !areas.isEmpty else { return }
        let items = geometry.items
        let partIndex = Dictionary(design.parts.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Less than this overlap (mm²) is rounding, not copper or a part.
        let slight = 0.001

        for area in areas {
            let core = area.outline.flattened(tolerance: .mm(0.01)).map(Vec.init)
            guard core.count >= 3, let ownerIndex = partIndex[area.part] else { continue }
            let shape = Shape(core: core, radius: 0)
            var mask: UInt64 = 0
            for layer in area.layers where layer.index >= 0 && layer.index < geometry.layerCount { mask |= 1 << UInt64(layer.index) }
            let keepout = area.keepout
            let antenna = keepout.isAntenna
            let module = design.parts[ownerIndex]
            let ending = antenna ? "Move it out, or the antenna won't work well." : "Move it out."

            func copperMessage(_ what: String, _ things: String, layers: UInt64) -> String {
                let layer = layerPhrase(layers & mask)
                return antenna
                    ? "Copper under \(area.title): \(what)\(layer). \(ending)"
                    : "\(what)\(layer) is inside \(area.title), where \(things) aren't allowed. \(ending)"
            }

            var hits: [Int] = []
            copperGrid.forEachCandidate(in: shape.bounds) { hits.append($0) }
            for itemIndex in hits.sorted() {
                let item = items[itemIndex]
                guard item.layers & mask != 0 else { continue }
                let things: String
                switch item.owner {
                case .track:
                    guard keepout.forbids(.tracks) else { continue }
                    things = "tracks"
                case .via:
                    guard keepout.forbids(.vias) else { continue }
                    things = "vias"
                case .pad(let part, _):
                    guard keepout.forbids(.pads), part != ownerIndex else { continue }
                    things = "pads"
                case .mountingHole:
                    continue
                }
                let gap = separation(item.shape, shape)
                guard gap.distance <= 0 else { continue }
                var result = violation(
                    .keepoutArea,
                    copperMessage(name(item.owner, net: item.net), things, layers: item.layers),
                    owners: [item.owner],
                    nets: [item.net],
                    location: gap.pointA,
                    layer: singleLayer(item.layers & mask)
                )
                if !result.parts.contains(module.id) { result.parts.append(module.id) }
                violations.append(result)
            }

            if keepout.forbids(.copperPour) {
                let region = PolygonSet(area.outline, tolerance: .mm(0.01))
                for zone in design.zones where mask & (zone.layer.index >= 0 && zone.layer.index < 64 ? 1 << UInt64(zone.layer.index) : 0) != 0 {
                    guard let fill = fills[zone.id], !fill.isEmpty else { continue }
                    let overlap = fill.intersection(region)
                    guard overlap.area > slight, let bounds = overlap.bounds else { continue }
                    let net = zone.net.flatMap { id in design.nets.first { $0.id == id }?.name }
                    let what = net.map { "the \($0) pour" } ?? "a copper pour"
                    let layer = " on \(layerName(zone.layer.index))"
                    let message = antenna
                        ? "Copper under \(area.title): \(what)\(layer). \(ending)"
                        : "\(what.prefix(1).uppercased() + what.dropFirst())\(layer) fills \(area.title), where pours aren't allowed. \(ending)"
                    var result = DRCViolation(kind: .keepoutArea, message: message, parts: [module.id], location: bounds.center, layer: zone.layer)
                    if let id = zone.net { result.nets = [id] }
                    violations.append(result)
                }
            }

        }
    }

    mutating func checkUnrouted() {
        let lines = ratsnestLines(geometry, islands: islands)
        var byNet: [ID<Net>: [RatsnestLine]] = [:]
        for line in lines { byNet[line.net, default: []].append(line) }
        for (netIndex, net) in geometry.nets.enumerated() {
            guard let netLines = byNet[net.id], let first = netLines.first else { continue }
            var result = violation(
                .unrouted,
                "\(net.name) has \(netLines.count) unrouted connection\(netLines.count == 1 ? "" : "s").",
                owners: [],
                nets: [netIndex],
                location: Vec(first.start)
            )
            for line in netLines {
                for pin in [line.from, line.to] where !result.pins.contains(pin) {
                    result.pins.append(pin)
                    if !result.parts.contains(pin.part) { result.parts.append(pin.part) }
                }
            }
            result.missingConnections = netLines.count
            violations.append(result)
        }
    }
}
