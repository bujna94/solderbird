import PCBCore

/// Disjoint sets over copper items.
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

/// A piece of copper for connectivity: a pad, a track or a via.
struct ConnectivityItem {
    var net: Int32
    var blob: Blob
    var layers: UInt64
    /// Index into `RoutingProblem.pads` when the item is a numbered pad.
    var pad: Int?
}

/// Pads of one net that copper already joins, and that copper.
struct PadGroup {
    var pads: [Int]
    /// Indices into `RoutingProblem.existing`.
    var existing: [Int]
    /// Pieces of filled pours that join the group, as (pour, polygon)
    /// indices: a connection may end anywhere well inside one.
    var pours: [(pour: Int, polygon: Int)] = []
    /// Holds a pad that a pour joined before routing but an earlier attempt's
    /// tracks cut off: it's joined by a track of its own, never through a pour.
    var detached = false
}

/// A filled pour, keyed by dense net index and layer.
typealias FilledPour = (net: Int32, layer: Int, fill: PolygonSet)

/// Which items copper joins: same-net items touching on a shared layer, and
/// same-net items inside the same piece of a filled pour, the way the design
/// rule checker sees it.
func connectedIslands(
    _ items: [ConnectivityItem],
    netCount: Int,
    pours: [FilledPour],
    ignoringPours detached: Set<Int> = []
) -> UnionFind {
    var islands = UnionFind(count: items.count)
    var byNet = Array(repeating: [Int](), count: netCount)
    for (index, item) in items.enumerated() where item.net >= 0 && Int(item.net) < netCount {
        byNet[Int(item.net)].append(index)
    }
    for members in byNet where members.count > 1 {
        for i in 0..<members.count {
            let a = items[members[i]]
            for j in (i + 1)..<members.count {
                let b = items[members[j]]
                guard a.layers & b.layers != 0, a.blob.bounds.intersects(b.blob.bounds) else { continue }
                if gap(a.blob, b.blob) < 0.5 { islands.union(members[i], members[j]) }
            }
        }
    }
    for pour in pours where pour.net >= 0 && Int(pour.net) < netCount {
        let layerBit: UInt64 = 1 << UInt64(pour.layer)
        let members = byNet[Int(pour.net)].filter { items[$0].layers & layerBit != 0 && !detached.contains($0) }
        for polygon in pour.fill.polygons {
            let bounds = polygon.bounds
            var first: Int?
            for index in members {
                guard items[index].blob.probes.contains(where: { bounds.contains($0.point) && polygon.contains($0.point) }) else { continue }
                if let first { islands.union(first, index) } else { first = index }
            }
        }
    }
    return islands
}

/// The design's pours as filled, keyed for `connectedIslands`.
func filledPours(_ design: Design, fills: [ID<Zone>: PolygonSet], nets: [Net]) -> [FilledPour] {
    var netIndex: [ID<Net>: Int32] = [:]
    for (index, net) in nets.enumerated() where netIndex[net.id] == nil { netIndex[net.id] = Int32(index) }
    return design.zones.compactMap { zone in
        guard let id = zone.net, let net = netIndex[id], let fill = fills[zone.id], !fill.isEmpty, zone.layer.index >= 0, zone.layer.index < 64 else { return nil }
        return (net, zone.layer.index, fill)
    }
}

extension RoutingProblem {
    /// Pads and existing copper as connectivity items: pads first, in pad
    /// order, then existing copper in order.
    var connectivityItems: [ConnectivityItem] {
        // Unnumbered pads count as copper on no net, as the checker sees them.
        pads.enumerated().map { index, pad in
            ConnectivityItem(net: pad.pin == nil ? -1 : pad.net, blob: pad.blob, layers: pad.layers, pad: pad.pin == nil ? nil : index)
        } + existing.map { ConnectivityItem(net: $0.net, blob: $0.blob, layers: $0.layers, pad: nil) }
    }

    /// For each net, its pads grouped by the copper (and pours) that already
    /// join them, in pad order. A net needs one connection per group beyond
    /// the first. `detached` pads (indices into `pads`) aren't joined by
    /// pours: each is in a group of its own unless copper joins it.
    func padGroups(pours: [FilledPour], detached: Set<Int> = []) -> [[PadGroup]] {
        let items = connectivityItems
        var islands = connectedIslands(items, netCount: nets.count, pours: pours, ignoringPours: detached)
        var result = Array(repeating: [PadGroup](), count: nets.count)
        var groupOfRoot: [Int: (net: Int, group: Int)] = [:]
        for (index, item) in items.enumerated() where item.pad != nil && item.net >= 0 {
            let root = islands.find(index)
            if groupOfRoot[root] == nil {
                groupOfRoot[root] = (Int(item.net), result[Int(item.net)].count)
                result[Int(item.net)].append(PadGroup(pads: [], existing: []))
            }
            let (net, group) = groupOfRoot[root]!
            result[net][group].pads.append(index)
            if detached.contains(index) { result[net][group].detached = true }
        }
        let padCount = pads.count
        for index in existing.indices {
            if case let (net, group)? = groupOfRoot[islands.find(padCount + index)] {
                result[net][group].existing.append(index)
            }
        }
        // Each pour piece belongs to the group of the copper inside it.
        for (pourIndex, pour) in pours.enumerated() where pour.net >= 0 {
            let layerBit: UInt64 = 1 << UInt64(pour.layer)
            for (polygonIndex, polygon) in pour.fill.polygons.enumerated() {
                let bounds = polygon.bounds
                for (index, item) in items.enumerated() where item.net == pour.net && item.layers & layerBit != 0 && !detached.contains(index) {
                    guard item.blob.probes.contains(where: { bounds.contains($0.point) && polygon.contains($0.point) }) else { continue }
                    if case let (net, group)? = groupOfRoot[islands.find(index)] {
                        result[net][group].pours.append((pourIndex, polygonIndex))
                        break
                    }
                }
            }
        }
        return result
    }
}
