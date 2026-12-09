import PCBCore

/// A footprint pad resolved to board coordinates.
struct PlacedPad {
    var part: Part
    var pad: Pad
    var center: Point
    /// Rotation of the pad's own axes on the board. Every pad shape is
    /// symmetric about both of its axes, so a mirrored pad is the same pad
    /// with its rotation negated; no mirror flag is needed.
    var rotation: Angle
    /// The side an SMD pad ends up on after the part is placed. Nil for pads
    /// that go through the board.
    var smdSide: BoardSide?
    var net: String?

    /// Copper exists on a layer only for SMD pads on that side and plated
    /// through-hole pads; mechanical pads are bare holes.
    func hasCopper(onLayer index: Int, layerCount: Int) -> Bool {
        switch pad.kind {
        case .smd: index == (smdSide == .top ? 0 : layerCount - 1)
        case .throughHole: true
        case .mechanical, .paste: false
        }
    }

    /// Solder mask is opened over every pad that faces `side`, including bare
    /// mechanical holes, so the mask doesn't flake into them.
    func isExposed(on side: BoardSide) -> Bool {
        // Paste windows sit inside their exposed pad's own mask opening.
        guard pad.kind != .paste else { return false }
        return smdSide.map { $0 == side } ?? true
    }
}

/// A hole to drill: round, or a slot between two centers.
struct DrillHole {
    var start: Point
    /// The other end of a slot; nil for a round hole.
    var slotEnd: Point?
    var diameter: Length
    var plated: Bool
    /// X2 drill function, e.g. "ViaDrill".
    var function: String
}

/// The design flattened into board-coordinate objects, checked once so each
/// output format can trust it.
struct ExportModel {
    let design: Design
    let layerCount: Int
    let pads: [PlacedPad]
    let holes: [DrillHole]
    let netNames: [ID<Net>: String]
    let fills: [ID<Zone>: PolygonSet]

    init(design: Design) throws {
        self.design = design
        fills = ZoneFiller.fill(design)
        layerCount = design.board.stackup.copperLayerCount

        guard design.board.outline.contour.isClosed, design.board.cutouts.allSatisfy(\.isClosed) else {
            throw ExportError.openBoardOutline
        }
        let bounds = design.board.bounds
        let limit = Length.nm(9_999_999_999)
        guard [bounds.min.x, bounds.min.y, bounds.max.x, bounds.max.y].allSatisfy({ $0.magnitude <= limit }) else {
            throw ExportError.coordinateOutOfRange
        }

        var netNames: [ID<Net>: String] = [:]
        var pinNets: [PinReference: String] = [:]
        for net in design.nets {
            netNames[net.id] = net.name
            for pin in net.pins {
                pinNets[pin] = net.name
            }
        }
        self.netNames = netNames

        for track in design.tracks where !(0..<layerCount).contains(track.layer.index) {
            throw ExportError.invalidLayer(track.layer)
        }
        // A pour on a layer the board doesn't have would be left out of the
        // files without a word.
        for zone in design.zones where !(0..<layerCount).contains(zone.layer.index) {
            throw ExportError.invalidLayer(zone.layer)
        }
        for via in design.vias where via.span.lowerBound.index != 0 || via.span.upperBound.index != layerCount - 1 {
            throw ExportError.blindOrBuriedVia(at: via.position)
        }

        var pads: [PlacedPad] = []
        var holes: [DrillHole] = []
        for part in design.parts {
            guard let footprint = design.footprint(of: part) else {
                throw ExportError.missingFootprint(reference: part.reference, footprint: part.library.footprint)
            }
            let placement = part.placement
            let mirrored = placement.side == .bottom
            for pad in footprint.pads {
                let placed = PlacedPad(
                    part: part,
                    pad: pad,
                    center: placement.apply(to: pad.position),
                    rotation: ((mirrored ? .zero - pad.rotation : pad.rotation) + placement.rotation).normalized,
                    smdSide: pad.kind == .smd || pad.kind == .paste ? (pad.side == placement.side ? .top : .bottom) : nil,
                    net: pinNets[PinReference(part: part.id, pad: pad.number)]
                )
                pads.append(placed)

                switch pad.kind {
                case .smd, .paste:
                    break
                case .throughHole:
                    guard let drill = pad.drill else {
                        throw ExportError.missingDrill(reference: part.reference, pad: pad.number)
                    }
                    holes.append(Self.hole(drill, of: pad, placement: placement, plated: true, function: "ComponentDrill"))
                case .mechanical:
                    // A peg hole without an explicit drill is cut to the pad's shape.
                    let drill = pad.drill ?? Pad.Drill(size: pad.size)
                    holes.append(Self.hole(drill, of: pad, placement: placement, plated: false, function: "ComponentDrill"))
                }
            }
        }
        self.pads = pads

        for via in design.vias {
            holes.append(DrillHole(start: via.position, diameter: via.drill, plated: true, function: "ViaDrill"))
        }
        for hole in design.board.holes {
            holes.append(DrillHole(start: hole.position, diameter: hole.diameter, plated: hole.plated, function: "MechanicalDrill"))
        }
        self.holes = holes
    }

    /// A pad's hole in board coordinates. The drill offset and slot are in the
    /// pad's own axes, so they turn with the pad.
    private static func hole(_ drill: Pad.Drill, of pad: Pad, placement: Placement, plated: Bool, function: String) -> DrillHole {
        let padPlacement = Placement(position: pad.position, rotation: pad.rotation)
        func toBoard(_ local: Point) -> Point {
            placement.apply(to: padPlacement.apply(to: local))
        }
        let width = drill.size.width
        let height = drill.size.height
        guard width != height else {
            return DrillHole(start: toBoard(drill.offset), diameter: width, plated: plated, function: function)
        }
        // A slot is the smaller dimension's tool moved along the longer axis.
        let reach = (max(width, height) - min(width, height)) / 2
        let axis = width > height ? Point(x: reach, y: .zero) : Point(x: .zero, y: reach)
        return DrillHole(
            start: toBoard(drill.offset - axis),
            slotEnd: toBoard(drill.offset + axis),
            diameter: min(width, height),
            plated: plated,
            function: function
        )
    }

    func footprint(of part: Part) -> Footprint? {
        design.footprint(of: part)
    }
}
