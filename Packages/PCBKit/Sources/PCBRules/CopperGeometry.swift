import PCBCore

/// What a piece of copper or a hole belongs to.
enum Owner: Hashable {
    case pad(part: Int, pad: Int)
    case track(Int)
    case via(Int)
    case mountingHole(Int)
}

/// One piece of copper on one or more layers.
struct CopperItem {
    var owner: Owner
    /// Dense net number. Copper without a net gets a number of its own, so it
    /// counts as a different net from everything else.
    var net: Int
    /// Bit `n` set when the item has copper on layer `n`.
    var layers: UInt64
    var shape: Shape
    /// What other nets keep clear of when it isn't the copper itself: the
    /// convex hull of a custom pad with `convexClearance`.
    var clearanceShape: Shape? = nil

    /// The shape clearances to other nets are measured from.
    var spacingShape: Shape { clearanceShape ?? shape }
}

/// A drilled or routed hole.
struct Hole {
    var owner: Owner
    var plated: Bool
    var shape: Shape
    /// Smallest and largest dimension: equal for round holes, different for
    /// slots.
    var minSize: Length
    var maxSize: Length
}

/// A pad placed on the board, with its net, for connectivity and the ratsnest.
struct PlacedPad {
    var pin: PinReference
    var center: Point
    /// Index into `CopperGeometry.items`; nil for pads with no copper.
    var item: Int?
}

/// Board-coordinate copper and drill geometry of a design, ready for geometric
/// checks. Reusable by anything that needs copper by layer and net (DRC,
/// ratsnest, later pours and the router).
struct CopperGeometry {
    let layerCount: Int
    /// Nets in design order; dense net numbers below `nets.count` index this.
    let nets: [Net]
    private(set) var items: [CopperItem] = []
    private(set) var holes: [Hole] = []
    private(set) var pads: [PlacedPad] = []
    /// Pads of each net, by dense net number.
    private(set) var padsByNet: [[Int]]
    /// Board outline and cutout edges, as zero-width segments.
    private(set) var edges: [Shape] = []
    /// The outline and cutouts as polygons, for inside/outside tests.
    let outline: [Vec]
    let cutouts: [[Vec]]

    init(design: Design) {
        let stackup = design.board.stackup
        layerCount = max(1, min(64, stackup.copperLayerCount))
        nets = design.nets
        padsByNet = Array(repeating: [], count: design.nets.count)

        var netOfPin: [PinReference: Int] = [:]
        for (index, net) in design.nets.enumerated() {
            for pin in net.pins where netOfPin[pin] == nil {
                netOfPin[pin] = index
            }
        }
        var netIndex: [ID<Net>: Int] = [:]
        for (index, net) in design.nets.enumerated() where netIndex[net.id] == nil {
            netIndex[net.id] = index
        }
        var nextLoneNet = design.nets.count
        func loneNet() -> Int {
            defer { nextLoneNet += 1 }
            return nextLoneNet
        }

        let allLayers: UInt64 = layerCount == 64 ? .max : (1 << UInt64(layerCount)) - 1
        let topBit: UInt64 = 1
        let bottomBit: UInt64 = 1 << UInt64(layerCount - 1)

        for (partIndex, part) in design.parts.enumerated() {
            guard let footprint = design.footprint(of: part) else { continue }
            let firstItem = items.count
            var unnumbered: [Int] = []
            for (padIndex, pad) in footprint.pads.enumerated() {
                let owner = Owner.pad(part: partIndex, pad: padIndex)
                let pin = PinReference(part: part.id, pad: pad.number)
                let net = pad.number.isEmpty ? nil : netOfPin[pin]
                let padPlacement = Placement(position: pad.position, rotation: pad.rotation)
                func toBoard(_ local: Point) -> Vec {
                    Vec(part.placement.apply(to: padPlacement.apply(to: local)))
                }

                var layers: UInt64 = 0
                switch pad.kind {
                case .smd:
                    let onBottom = (pad.side == .bottom) != (part.placement.side == .bottom)
                    layers = onBottom ? bottomBit : topBit
                case .throughHole:
                    layers = allLayers
                case .mechanical, .paste:
                    layers = 0
                }

                var itemIndex: Int?
                if layers != 0 {
                    let (core, radius) = padCore(pad)
                    itemIndex = items.count
                    if pad.number.isEmpty { unnumbered.append(items.count) }
                    let boardCore = core.map(toBoard)
                    items.append(CopperItem(
                        owner: owner,
                        net: net ?? loneNet(),
                        layers: layers,
                        shape: Shape(core: boardCore, radius: Double(radius.nanometers)),
                        clearanceShape: pad.convexClearance && boardCore.count >= 3
                            ? Shape(core: convexHull(boardCore), radius: Double(radius.nanometers))
                            : nil
                    ))
                }

                let drill = pad.drill ?? (pad.kind == .mechanical ? .init(size: pad.size) : nil)
                if let drill, pad.kind == .throughHole || pad.kind == .mechanical {
                    let (core, radius) = slotCore(drill.size)
                    holes.append(Hole(
                        owner: owner,
                        plated: pad.kind == .throughHole,
                        shape: Shape(core: core.map { toBoard($0 + drill.offset) }, radius: Double(radius.nanometers)),
                        minSize: min(drill.size.width, drill.size.height),
                        maxSize: max(drill.size.width, drill.size.height)
                    ))
                }

                if pad.kind.hasCopper, !pad.number.isEmpty {
                    if let net { padsByNet[net].append(pads.count) }
                    pads.append(PlacedPad(pin: pin, center: part.placement.apply(to: pad.position), item: itemIndex))
                }
            }
            // An unnumbered copper pad lying on a numbered one of its own
            // part (an exposed pad drawn in pieces) is that pad's copper,
            // as the router has it; it isn't a short with it.
            for index in unnumbered {
                let piece = items[index]
                if let owner = items[firstItem...].first(where: { item in
                    guard case .pad(_, let pad) = item.owner, !footprint.pads[pad].number.isEmpty else { return false }
                    return item.layers & piece.layers != 0 && separation(item.shape, piece.shape).distance < 0.5
                }) {
                    items[index].net = owner.net
                }
            }
        }

        for (index, track) in design.tracks.enumerated() where (0..<64).contains(track.layer.index) {
            items.append(CopperItem(
                owner: .track(index),
                net: track.net.flatMap { netIndex[$0] } ?? loneNet(),
                layers: 1 << UInt64(track.layer.index),
                shape: .capsule(Vec(track.start), Vec(track.end), radius: Double(track.width.nanometers) / 2)
            ))
        }

        for (index, via) in design.vias.enumerated() {
            let low = max(0, via.span.lowerBound.index)
            let high = min(63, via.span.upperBound.index)
            var layers: UInt64 = 0
            if low <= high {
                for layer in low...high { layers |= 1 << UInt64(layer) }
            }
            let center = Vec(via.position)
            if layers != 0 {
                items.append(CopperItem(
                    owner: .via(index),
                    net: via.net.flatMap { netIndex[$0] } ?? loneNet(),
                    layers: layers,
                    shape: .circle(center: center, radius: Double(via.diameter.nanometers) / 2)
                ))
            }
            holes.append(Hole(
                owner: .via(index),
                plated: true,
                shape: .circle(center: center, radius: Double(via.drill.nanometers) / 2),
                minSize: via.drill,
                maxSize: via.drill
            ))
        }

        for (index, hole) in design.board.holes.enumerated() {
            holes.append(Hole(
                owner: .mountingHole(index),
                plated: hole.plated,
                shape: .circle(center: Vec(hole.position), radius: Double(hole.diameter.nanometers) / 2),
                minSize: hole.diameter,
                maxSize: hole.diameter
            ))
        }

        // Arcs are flattened finely: chords sit inside the board, so a coarse
        // tolerance would make edge distances look larger than they are.
        let tolerance = Length.mm(0.001)
        outline = design.board.outline.contour.flattened(tolerance: tolerance).map(Vec.init)
        cutouts = design.board.cutouts.map { $0.flattened(tolerance: tolerance).map(Vec.init) }
        for polygon in [outline] + cutouts where !polygon.isEmpty {
            var previous = polygon[polygon.count - 1]
            for point in polygon {
                edges.append(.segment(previous, point))
                previous = point
            }
        }
    }

    /// Whether `point` is on the board: inside the outline and outside every
    /// cutout.
    func isOnBoard(_ point: Vec) -> Bool {
        outline.count >= 3 && polygonContains(outline, point)
            && !cutouts.contains { $0.count >= 3 && polygonContains($0, point) }
    }

    /// The copper items on `layer`, as indices into `items`.
    func items(on layer: CopperLayer) -> [Int] {
        guard (0..<64).contains(layer.index) else { return [] }
        let bit: UInt64 = 1 << UInt64(layer.index)
        return items.indices.filter { items[$0].layers & bit != 0 }
    }
}

/// A rectangle of half-size `halfWidth` × `halfHeight` reduced to the smallest
/// core: four corners, a segment, or a point when it has no area.
private func rectangleCore(halfWidth: Length, halfHeight: Length) -> [Point] {
    let w = max(halfWidth, .zero)
    let h = max(halfHeight, .zero)
    switch (w > .zero, h > .zero) {
    case (true, true):
        return [Point(x: -w, y: -h), Point(x: w, y: -h), Point(x: w, y: h), Point(x: -w, y: h)]
    case (true, false):
        return [Point(x: -w, y: .zero), Point(x: w, y: .zero)]
    case (false, true):
        return [Point(x: .zero, y: -h), Point(x: .zero, y: h)]
    case (false, false):
        return [.zero]
    }
}

/// The pad's copper as a core and radius in pad coordinates (before the pad's
/// own rotation and position).
private func padCore(_ pad: Pad) -> ([Point], Length) {
    let shorter = min(pad.size.width, pad.size.height)
    let radius: Length
    switch pad.shape {
    case .polygon(let points) where points.count >= 3:
        // The outline exactly: cores may be any simple polygon.
        return (points, .zero)
    case .polygon:
        radius = .zero
    case .circle:
        return ([.zero], shorter / 2)
    case .rectangle:
        radius = .zero
    case .roundedRectangle(let ratio):
        radius = shorter * max(0, min(0.5, ratio))
    case .oval:
        radius = shorter / 2
    }
    let core = rectangleCore(halfWidth: pad.size.width / 2 - radius, halfHeight: pad.size.height / 2 - radius)
    return (core, radius)
}

/// A round hole or a slot (a capsule along its longer side).
private func slotCore(_ size: Size) -> ([Point], Length) {
    let radius = min(size.width, size.height) / 2
    return (rectangleCore(halfWidth: size.width / 2 - radius, halfHeight: size.height / 2 - radius), radius)
}
