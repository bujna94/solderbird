import PCBCore

/// A pad as the router sees it.
struct RoutePad {
    /// Nil for unnumbered pads, which can't be on a net.
    var pin: PinReference?
    /// Dense net index, or -1 when the pad is on no net.
    var net: Int32
    var center: Vector
    var blob: Blob
    /// Bit `n` set when the pad has copper on layer `n`.
    var layers: UInt64
    /// The pad's narrower side: a track entering it is never wider, so the
    /// track stays inside the pad's own lane between its neighbors.
    var narrow: Double
    /// What other nets keep clear of when it isn't the copper: the convex
    /// hull of a custom pad with `convexClearance`.
    var clearanceBlob: Blob? = nil
}

/// Copper or a hole that routed copper must keep clear of.
struct Obstacle {
    var blob: Blob
    /// Dense net index, or -1 when it blocks every net (board edge, holes,
    /// copper on no net).
    var net: Int32
    var layers: UInt64
    /// The gap a track of another net keeps from it.
    var clearance: Double
    /// The gap a via's copper keeps from it.
    var viaClearance: Double
    /// Vias of its own net keep clear too: pads (no via-in-pad, which wicks
    /// solder) and other vias (hole-to-hole spacing).
    var blocksOwnVias: Bool
}

/// Copper already on the board that belongs to a net.
struct ExistingCopper {
    var net: Int32
    var blob: Blob
    var layers: UInt64
}

/// Everything the router needs from a design, in nanometers and dense indices.
struct RoutingProblem {
    let layerCount: Int
    let allLayers: UInt64
    let nets: [Net]
    let pads: [RoutePad]
    let obstacles: [Obstacle]
    /// Existing tracks, then existing vias.
    let existing: [ExistingCopper]
    /// The board outline and cutouts as rings; a point is on the board when an
    /// odd number of rings enclose it.
    let boardRings: [[Vector]]
    let boardBox: Box
    let clearance: Double
    let edgeClearance: Double
    let minTrackWidth: Double
    let viaDrill: Length
    let viaDiameter: Length
    /// Copper pour outlines by layer, for steering other nets off the layers
    /// a pour wants to cover.
    let zoneOutlines: [(net: Int32, layer: Int, ring: [Vector])]

    var viaRadius: Double { Double(viaDiameter.nanometers) / 2 }

    init(design: Design, viaDrill: Length, viaDiameter: Length) {
        let board = design.board
        let rules = board.rules
        layerCount = max(1, min(32, board.stackup.copperLayerCount))
        allLayers = (1 << UInt64(layerCount)) - 1
        nets = design.nets
        clearance = Double(rules.minClearance.nanometers)
        edgeClearance = Double(rules.edgeClearance.nanometers)
        minTrackWidth = Double(rules.minTrackWidth.nanometers)
        self.viaDrill = viaDrill
        self.viaDiameter = viaDiameter

        var netIndex: [ID<Net>: Int32] = [:]
        var netOfPin: [PinReference: Int32] = [:]
        for (index, net) in design.nets.enumerated() {
            if netIndex[net.id] == nil { netIndex[net.id] = Int32(index) }
            for pin in net.pins where netOfPin[pin] == nil { netOfPin[pin] = Int32(index) }
        }

        let topBit: UInt64 = 1
        let bottomBit: UInt64 = 1 << UInt64(layerCount - 1)
        var pads: [RoutePad] = []
        var obstacles: [Obstacle] = []

        for part in design.parts {
            guard let footprint = design.footprint(of: part) else { continue }
            var partPads: [RoutePad] = []
            for pad in footprint.pads {
                let padPlacement = Placement(position: pad.position, rotation: pad.rotation)
                func toBoard(_ local: Point) -> Vector {
                    Vector(part.placement.apply(to: padPlacement.apply(to: local)))
                }
                if pad.kind.hasCopper {
                    let (core, radius) = padCore(pad)
                    let layers: UInt64
                    if pad.kind == .throughHole {
                        layers = (1 << UInt64(layerCount)) - 1
                    } else {
                        let onBottom = (pad.side == .bottom) != (part.placement.side == .bottom)
                        layers = onBottom ? bottomBit : topBit
                    }
                    let pin = pad.number.isEmpty ? nil : PinReference(part: part.id, pad: pad.number)
                    let boardCore = core.map(toBoard)
                    partPads.append(RoutePad(
                        pin: pin,
                        net: pin.flatMap { netOfPin[$0] } ?? -1,
                        center: Vector(part.placement.apply(to: pad.position)),
                        blob: Blob(core: boardCore, radius: Double(radius.nanometers)),
                        layers: layers,
                        narrow: Double(min(pad.size.width, pad.size.height).nanometers),
                        clearanceBlob: pad.convexClearance && boardCore.count >= 3
                            ? Blob(core: convexHull(boardCore), radius: Double(radius.nanometers))
                            : nil
                    ))
                }
                // Unplated holes keep copper an edge clearance away, as pours do.
                if pad.kind == .mechanical {
                    let drill = pad.drill ?? Pad.Drill(size: pad.size)
                    let (core, radius) = slotCore(drill.size)
                    obstacles.append(Obstacle(
                        blob: Blob(core: core.map { toBoard($0 + drill.offset) }, radius: Double(radius.nanometers)),
                        net: -1,
                        layers: (1 << UInt64(layerCount)) - 1,
                        clearance: edgeClearance,
                        viaClearance: edgeClearance,
                        blocksOwnVias: true
                    ))
                }
            }
            // Library footprints model solder paste openings on an exposed pad
            // as unnumbered copper squares on top of it. They belong with the
            // pad they sit on; otherwise the exposed pad could never be reached.
            for index in partPads.indices where partPads[index].pin == nil {
                if let owner = partPads.first(where: { $0.pin != nil && $0.layers & partPads[index].layers != 0 && gap($0.blob, partPads[index].blob) <= 0 }) {
                    partPads[index].net = owner.net
                }
            }
            pads += partPads
        }

        for pad in pads {
            obstacles.append(Obstacle(
                blob: pad.clearanceBlob ?? pad.blob, net: pad.net, layers: pad.layers,
                clearance: clearance, viaClearance: clearance, blocksOwnVias: true
            ))
        }

        var existing: [ExistingCopper] = []
        for track in design.tracks where track.layer.index < layerCount && track.layer.index >= 0 {
            let blob = Blob.capsule(Vector(track.start), Vector(track.end), radius: Double(track.width.nanometers) / 2)
            let net = track.net.flatMap { netIndex[$0] } ?? -1
            let layers: UInt64 = 1 << UInt64(track.layer.index)
            existing.append(ExistingCopper(net: net, blob: blob, layers: layers))
            obstacles.append(Obstacle(blob: blob, net: net, layers: layers, clearance: clearance, viaClearance: clearance, blocksOwnVias: false))
        }
        for via in design.vias {
            let low = max(0, via.span.lowerBound.index)
            let high = min(layerCount - 1, via.span.upperBound.index)
            guard low <= high else { continue }
            var layers: UInt64 = 0
            for layer in low...high { layers |= 1 << UInt64(layer) }
            let blob = Blob.circle(Vector(via.position), radius: Double(via.diameter.nanometers) / 2)
            let net = via.net.flatMap { netIndex[$0] } ?? -1
            existing.append(ExistingCopper(net: net, blob: blob, layers: layers))
            obstacles.append(Obstacle(blob: blob, net: net, layers: layers, clearance: clearance, viaClearance: clearance, blocksOwnVias: true))
        }

        for hole in board.holes {
            let radius = Double(hole.diameter.nanometers) / 2
            let keepout = Double(hole.copperClearance(rules).nanometers)
            obstacles.append(Obstacle(
                blob: .circle(Vector(hole.position), radius: radius), net: -1, layers: allLayers,
                clearance: keepout, viaClearance: keepout, blocksOwnVias: true
            ))
        }

        // Footprint keep-out areas (an RF module's antenna area): tracks stay
        // out on the layers an area covers when it forbids them, and vias
        // (which go through every layer) stay out when it forbids them.
        for area in design.placedKeepouts() {
            let tracks = area.keepout.forbids(.tracks), vias = area.keepout.forbids(.vias)
            guard tracks || vias else { continue }
            let core = area.outline.flattened(tolerance: .mm(0.01)).map(Vector.init)
            guard core.count >= 3 else { continue }
            var layers: UInt64 = 0
            for layer in area.layers where layer.index >= 0 && layer.index < layerCount { layers |= 1 << UInt64(layer.index) }
            guard layers != 0 else { continue }
            obstacles.append(Obstacle(
                blob: Blob(core: core, radius: 0), net: -1, layers: tracks ? layers : 0,
                clearance: 0, viaClearance: vias ? 0 : -.infinity, blocksOwnVias: true
            ))
        }

        // Arcs are flattened finely: chords sit inside the board, so a coarse
        // tolerance would let copper creep toward a curved edge.
        let tolerance = Length.mm(0.001)
        // An outline that isn't a shape (a file from elsewhere can hold one)
        // leaves no board to route on: no rings, and an empty box.
        let outline = board.outline.contour.flattened(tolerance: tolerance).map(Vector.init)
        var rings: [[Vector]] = []
        if outline.count >= 3 {
            rings = [outline] + board.cutouts.map { $0.flattened(tolerance: tolerance).map(Vector.init) }.filter { $0.count >= 3 }
        }
        for ring in rings {
            var previous = ring[ring.count - 1]
            for point in ring {
                obstacles.append(Obstacle(
                    blob: .capsule(previous, point, radius: 0), net: -1, layers: allLayers,
                    clearance: edgeClearance, viaClearance: edgeClearance, blocksOwnVias: true
                ))
                previous = point
            }
        }
        boardRings = rings
        boardBox = rings.first.map(Box.init) ?? Box(minX: 0, minY: 0, maxX: 0, maxY: 0)

        let layerCount = layerCount
        zoneOutlines = design.zones.compactMap { zone in
            guard zone.layer.index >= 0, zone.layer.index < layerCount else { return nil }
            let ring = zone.outline.flattened(tolerance: .mm(0.05)).map(Vector.init)
            guard ring.count >= 3 else { return nil }
            return (zone.net.flatMap { netIndex[$0] } ?? -1, zone.layer.index, ring)
        }

        self.pads = pads
        self.obstacles = obstacles
        self.existing = existing
    }
}

/// A rectangle of half-size `halfWidth` × `halfHeight` reduced to the smallest
/// core: four corners, a segment, or a point when it has no area. Matches the
/// design rule checker, so both measure the same copper.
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

/// The pad's copper as a core and radius in pad coordinates.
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
    return (rectangleCore(halfWidth: pad.size.width / 2 - radius, halfHeight: pad.size.height / 2 - radius), radius)
}

/// A round hole or a slot (a capsule along its longer side).
private func slotCore(_ size: Size) -> ([Point], Length) {
    let radius = min(size.width, size.height) / 2
    return (rectangleCore(halfWidth: size.width / 2 - radius, halfHeight: size.height / 2 - radius), radius)
}
