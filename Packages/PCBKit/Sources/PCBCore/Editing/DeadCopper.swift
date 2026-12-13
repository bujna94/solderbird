/// Copper that leads nowhere: track pieces with an end that reaches no pad,
/// pour, via or other track of their net (what a moved part leaves behind),
/// and everything that's left dangling once those go, back to where the
/// copper still joins something. Vias that join fewer than two pieces of
/// copper go with them.
///
/// All the copper of a net no pad is on any more (its parts were deleted)
/// is dead, pours or not: it connects nothing. So is copper on no net that
/// doesn't join pads on no net, and vias on no net on their own.
public struct DeadCopper: Hashable, Sendable {
    public var tracks: Set<ID<Track>> = []
    public var vias: Set<ID<Via>> = []
    /// The nets the dead copper is on (copper on no net has none).
    public var nets: Set<ID<Net>> = []

    public init(tracks: Set<ID<Track>> = [], vias: Set<ID<Via>> = [], nets: Set<ID<Net>> = []) {
        self.tracks = tracks
        self.vias = vias
        self.nets = nets
    }

    public var isEmpty: Bool { tracks.isEmpty && vias.isEmpty }
}

extension Design {
    /// The dead copper on `nets` (every net when nil), and the dead copper
    /// on no net whatever `nets` are. Pours count as where they're filled
    /// when `fills` is given (as `ZoneFiller` makes them), otherwise as
    /// their outline. Locked copper is never dead.
    public func deadCopper(on nets: Set<ID<Net>>? = nil, fills: [ID<Zone>: PolygonSet]? = nil) -> DeadCopper {
        // Copper on no net goes under nil.
        var tracksByNet: [ID<Net>?: [Int]] = [:]
        for (index, track) in tracks.enumerated() {
            if let net = track.net, !(nets?.contains(net) ?? true) { continue }
            tracksByNet[track.net, default: []].append(index)
        }
        var viasByNet: [ID<Net>?: [Int]] = [:]
        for (index, via) in vias.enumerated() {
            if let net = via.net, !(nets?.contains(net) ?? true) { continue }
            viasByNet[via.net, default: []].append(index)
        }
        guard !tracksByNet.isEmpty || !viasByNet.isEmpty else { return DeadCopper() }
        let pads = padInstances()
        let padNets = Set(pads.compactMap(\.net))
        var padsByNet: [ID<Net>?: [FixedCopper]] = [:]
        for pad in pads where tracksByNet[pad.net] != nil {
            padsByNet[pad.net, default: []].append(FixedCopper(pieces: [[pad.contour.flattened()]], layers: pad.layers, solid: true))
        }
        var poursByNet: [ID<Net>: [FixedCopper]] = [:]
        for zone in zones {
            guard let net = zone.net, tracksByNet[net] != nil else { continue }
            let pieces: [[[Point]]]
            if let fills {
                guard let fill = fills[zone.id], !fill.isEmpty else { continue }
                pieces = fill.polygons.map { [$0.outer] + $0.holes }
            } else {
                pieces = [[zone.outline.flattened()]]
            }
            poursByNet[net, default: []].append(FixedCopper(pieces: pieces, layers: [zone.layer], solid: false))
        }

        var dead = DeadCopper()
        for net in Set(tracksByNet.keys).union(viasByNet.keys) {
            let trackIndices = tracksByNet[net] ?? [], viaIndices = viasByNet[net] ?? []
            let found: (tracks: [Int], vias: [Int])
            if let net, !padNets.contains(net) {
                // No pad is on the net any more (its parts were deleted):
                // nothing its copper joins is worth keeping.
                found = (trackIndices.indices.filter { !tracks[trackIndices[$0]].locked }, viaIndices.indices.filter { !vias[viaIndices[$0]].locked })
            } else if trackIndices.isEmpty {
                // Vias on their own: on a net with pads they may stitch a
                // pour or wait for tracks, and stay; on no net they join
                // nothing.
                found = ([], net == nil ? viaIndices.indices.filter { !vias[viaIndices[$0]].locked } : [])
            } else {
                let fixed = (padsByNet[net] ?? []) + (net.flatMap { poursByNet[$0] } ?? [])
                found = deadPieces(tracks: trackIndices.map { tracks[$0] }, vias: viaIndices.map { vias[$0] }, fixed: fixed)
            }
            for local in found.tracks { dead.tracks.insert(tracks[trackIndices[local]].id) }
            for local in found.vias { dead.vias.insert(vias[viaIndices[local]].id) }
            if let net, !found.tracks.isEmpty || !found.vias.isEmpty { dead.nets.insert(net) }
        }
        return dead
    }

    /// Removes the dead copper on `nets` (every net when nil) and on no
    /// net, and returns what went.
    @discardableResult
    public mutating func removeDeadCopper(on nets: Set<ID<Net>>? = nil, fills: [ID<Zone>: PolygonSet]? = nil) -> DeadCopper {
        let dead = deadCopper(on: nets, fills: fills)
        guard !dead.isEmpty else { return dead }
        tracks.removeAll { dead.tracks.contains($0.id) }
        vias.removeAll { dead.vias.contains($0.id) }
        return dead
    }

    /// Removes the dead copper a change of `original` left: pieces that are
    /// dead now and weren't before (new ones, and ones the change cut off).
    /// What was already dead stays, for the user to see and remove. Returns
    /// how many track pieces and vias went.
    @discardableResult
    public mutating func removeDeadCopper(leftSince original: Design) -> Int {
        let dead = deadCopper(fills: zones.isEmpty ? nil : ZoneFiller.fill(self))
        guard !dead.isEmpty else { return 0 }
        let before = original.deadCopper(fills: original.zones.isEmpty ? nil : ZoneFiller.fill(original))
        let goneTracks = dead.tracks.subtracting(before.tracks), goneVias = dead.vias.subtracting(before.vias)
        tracks.removeAll { goneTracks.contains($0.id) }
        vias.removeAll { goneVias.contains($0.id) }
        return goneTracks.count + goneVias.count
    }
}

extension DesignEdit {
    /// Takes away the track pieces on `nets` (and on no net) that lead
    /// nowhere, as one undoable step.
    public static func removeDeadCopper(on nets: Set<ID<Net>>? = nil) -> DesignEdit {
        DesignEdit(name: "Remove Broken Tracks") { design in
            design.removeDeadCopper(on: nets)
        }
    }
}

/// A pad or a pour of the net: copper a track can end on.
private struct FixedCopper {
    /// One shape: its outer ring, then any holes (even-odd).
    struct Piece {
        var rings: [[Point]]
        var minX: Double, minY: Double, maxX: Double, maxY: Double
    }

    var pieces: [Piece]
    var layers: Set<CopperLayer>
    /// A pad also counts when a track's round end only touches its edge.
    var solid: Bool

    init(pieces: [[[Point]]], layers: Set<CopperLayer>, solid: Bool) {
        self.pieces = pieces.compactMap { rings in
            let rings = rings.filter { $0.count >= 3 }
            guard let bounds = Rect.bounding(rings.flatMap { $0 }) else { return nil }
            return Piece(
                rings: rings,
                minX: Double(bounds.min.x.nanometers), minY: Double(bounds.min.y.nanometers),
                maxX: Double(bounds.max.x.nanometers), maxY: Double(bounds.max.y.nanometers)
            )
        }
        self.layers = layers
        self.solid = solid
    }

    /// Whether a track end at `point`, `half` its width across, touches it.
    func touches(_ point: Point, half: Double, on layer: CopperLayer) -> Bool {
        guard layers.contains(layer) else { return false }
        let reach = solid ? half + slack : slack
        let (x, y) = (Double(point.x.nanometers), Double(point.y.nanometers))
        for piece in pieces {
            guard x >= piece.minX - reach, x <= piece.maxX + reach, y >= piece.minY - reach, y <= piece.maxY + reach else { continue }
            var inside = false
            for ring in piece.rings {
                var a = ring[ring.count - 1]
                for b in ring {
                    let (ax, ay) = (Double(a.x.nanometers), Double(a.y.nanometers))
                    let (bx, by) = (Double(b.x.nanometers), Double(b.y.nanometers))
                    if (ay > y) != (by > y), x < (bx - ax) * (y - ay) / (by - ay) + ax { inside.toggle() }
                    a = b
                }
            }
            if inside { return true }
            guard solid else { continue }
            for ring in piece.rings {
                var a = ring[ring.count - 1]
                for b in ring {
                    if segmentDistance(point, a, b) <= reach { return true }
                    a = b
                }
            }
        }
        return false
    }
}

/// Copper pieces by the grid cells their reach covers, to find what's near
/// a point without looking at everything.
private struct CellIndex {
    static let size = 2_000_000.0
    private var cells: [Int64: [Int]] = [:]

    private static func key(_ x: Int, _ y: Int) -> Int64 {
        Int64(x) << 32 | Int64(UInt32(bitPattern: Int32(truncatingIfNeeded: y)))
    }

    private static func cell(_ value: Double) -> Int {
        Int((value / size).rounded(.down))
    }

    /// Adds item `index`: the segment from `a` to `b`, grown by `reach`.
    mutating func insert(_ index: Int, _ a: Point, _ b: Point, reach: Double) {
        let (ax, ay, bx, by) = (Double(a.x.nanometers), Double(a.y.nanometers), Double(b.x.nanometers), Double(b.y.nanometers))
        for x in Self.cell(min(ax, bx) - reach)...Self.cell(max(ax, bx) + reach) {
            for y in Self.cell(min(ay, by) - reach)...Self.cell(max(ay, by) + reach) {
                cells[Self.key(x, y), default: []].append(index)
            }
        }
    }

    /// The items whose grown shape may hold `point`.
    func near(_ point: Point) -> [Int] {
        cells[Self.key(Self.cell(Double(point.x.nanometers)), Self.cell(Double(point.y.nanometers)))] ?? []
    }
}

/// How far apart two pieces of copper may be and still count as touching:
/// a micrometer, for rounding.
private let slack = 1_000.0

/// Distance in nanometers from `point` to the segment from `a` to `b`.
private func segmentDistance(_ point: Point, _ a: Point, _ b: Point) -> Double {
    let (px, py) = (Double(point.x.nanometers), Double(point.y.nanometers))
    let (ax, ay) = (Double(a.x.nanometers), Double(a.y.nanometers))
    let (dx, dy) = (Double(b.x.nanometers) - ax, Double(b.y.nanometers) - ay)
    let lengthSquared = dx * dx + dy * dy
    let t = lengthSquared == 0 ? 0 : max(0, min(1, ((px - ax) * dx + (py - ay) * dy) / lengthSquared))
    let (cx, cy) = (ax + t * dx - px, ay + t * dy - py)
    return (cx * cx + cy * cy).squareRoot()
}

/// The dead tracks and vias of one net, as indices into `tracks` and `vias`.
///
/// A track is alive while each of its ends touches a pad or pour of the
/// net, a live via, or another live track; a via while it joins a pad or
/// pour, or at least two live tracks. Taking away what's dead can leave
/// more dead, so it repeats until nothing changes: a whole dead branch goes,
/// back to the pad or junction it hangs from.
private func deadPieces(tracks: [Track], vias: [Via], fixed: [FixedCopper]) -> (tracks: [Int], vias: [Int]) {
    struct End {
        var point = Point.zero
        var tracks: [Int] = []
        var vias: [Int] = []
    }
    var ends = Array(repeating: (End(), End()), count: tracks.count)
    var viaTracks = Array(repeating: [Int](), count: vias.count)
    // Whether an end (2 × track + side) or a via is on a pad or pour: asked
    // only when nothing else holds it, since big pours are slow to look in.
    var endFixed = Array(repeating: Bool?.none, count: tracks.count * 2)
    var viaFixed = Array(repeating: Bool?.none, count: vias.count)
    func isFixed(track index: Int, side: Int) -> Bool {
        if let known = endFixed[index * 2 + side] { return known }
        let track = tracks[index]
        let point = side == 0 ? ends[index].0.point : ends[index].1.point
        let found = fixed.contains { $0.touches(point, half: Double(track.width.nanometers) / 2, on: track.layer) }
        endFixed[index * 2 + side] = found
        return found
    }
    func isFixed(via index: Int) -> Bool {
        if let known = viaFixed[index] { return known }
        let via = vias[index]
        let layers = (via.span.lowerBound.index...via.span.upperBound.index).map(CopperLayer.init(index:))
        let found = layers.contains { layer in fixed.contains { $0.touches(via.position, half: Double(via.diameter.nanometers) / 2, on: layer) } }
        viaFixed[index] = found
        return found
    }

    // Every track grown by the widest reach any end could have to it.
    let widest = Double(tracks.map(\.width.nanometers).max() ?? 0) + slack
    var trackCells = CellIndex()
    for (index, track) in tracks.enumerated() { trackCells.insert(index, track.start, track.end, reach: widest) }
    var viaCells = CellIndex()
    for (index, via) in vias.enumerated() { viaCells.insert(index, via.position, via.position, reach: Double(via.diameter.nanometers) / 2 + widest) }

    for (index, track) in tracks.enumerated() {
        for side in 0..<2 {
            let (point, far) = side == 0 ? (track.start, track.end) : (track.end, track.start)
            var end = End(point: point)
            // Its copper touching another piece's (`touch` is the two
            // half-widths): a corner, a tee or an overlap, as the rule check
            // joins copper. When that piece also holds this track's far end
            // (it lies within the piece's copper, `inside` of its line), the
            // end only counts on its center: a short stub that ran from a pad
            // to a corner reaches the next piece's copper without joining it.
            func joins(_ a: Point, _ b: Point, touch: Double, inside: Double) -> Bool {
                let distance = segmentDistance(point, a, b)
                guard distance <= touch else { return false }
                return distance <= slack || segmentDistance(far, a, b) > inside
            }
            let half = Double(track.width.nanometers) / 2
            for other in trackCells.near(point) where other != index && tracks[other].layer == track.layer {
                let candidate = tracks[other]
                let otherHalf = Double(candidate.width.nanometers) / 2
                if joins(candidate.start, candidate.end, touch: otherHalf + half + slack, inside: max(otherHalf, half) + slack) { end.tracks.append(other) }
            }
            for other in viaCells.near(point) where vias[other].span.contains(track.layer) {
                let via = vias[other]
                let radius = Double(via.diameter.nanometers) / 2
                if joins(via.position, via.position, touch: radius + half + slack, inside: radius + slack) { end.vias.append(other) }
            }
            if side == 0 { ends[index].0 = end } else { ends[index].1 = end }
        }
    }
    for (index, via) in vias.enumerated() {
        let radius = Double(via.diameter.nanometers) / 2
        for other in trackCells.near(via.position) where via.span.contains(tracks[other].layer) {
            let reach = radius + Double(tracks[other].width.nanometers) / 2 + slack
            if segmentDistance(via.position, tracks[other].start, tracks[other].end) <= reach { viaTracks[index].append(other) }
        }
    }

    var trackAlive = Array(repeating: true, count: tracks.count)
    var viaAlive = Array(repeating: true, count: vias.count)
    func joined(_ index: Int, side: Int) -> Bool {
        let end = side == 0 ? ends[index].0 : ends[index].1
        return end.tracks.contains { trackAlive[$0] } || end.vias.contains { viaAlive[$0] } || isFixed(track: index, side: side)
    }
    var changed = true
    while changed {
        changed = false
        for index in tracks.indices where trackAlive[index] && !tracks[index].locked {
            if !joined(index, side: 0) || !joined(index, side: 1) {
                trackAlive[index] = false
                changed = true
            }
        }
        for index in vias.indices where viaAlive[index] && !vias[index].locked {
            if viaTracks[index].filter({ trackAlive[$0] }).count < 2 && !isFixed(via: index) {
                viaAlive[index] = false
                changed = true
            }
        }
    }
    return (tracks.indices.filter { !trackAlive[$0] }, vias.indices.filter { !viaAlive[$0] })
}
