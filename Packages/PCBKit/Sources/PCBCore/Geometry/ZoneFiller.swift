/// Computes the copper of each zone from the current design.
///
/// For each zone, in priority order:
/// 1. start from the zone outline clipped to the board, kept `edgeClearance`
///    away from the edge, cutouts and holes;
/// 2. remove everything on other nets on the same layer, grown by the
///    clearance, and higher-priority zones of other nets;
/// 3. connect same-net pads as the zone asks (thermal spokes, solid or not);
/// 4. remove copper narrower than `minWidth`, and islands touching nothing on
///    the zone's net.
///
/// Footprint keep-out areas that don't allow copper pour (such as an RF
/// module's antenna area) are never filled, on the layers they cover.
public enum ZoneFiller {
    /// Arcs in fills are flattened to this, finer than any fab can etch.
    static let tolerance = Length.mm(0.005)
    /// Round offsets are drawn as chords that sit up to `tolerance` inside the
    /// true arc, so every keep-clear area grows by this much extra to make
    /// clearances hold exactly.
    static let margin = tolerance * 2

    public static func fill(_ design: Design) -> [ID<Zone>: PolygonSet] {
        fill(design, reusing: nil).fills
    }

    /// The fills of a design, with what each was made from: filling an
    /// edited design again with these re-makes only the pours the edit
    /// changed something for, and gives exactly what filling it afresh
    /// gives.
    public struct Fills: Sendable {
        public let fills: [ID<Zone>: PolygonSet]
        fileprivate let inputs: [ID<Zone>: Inputs]

        public init() {
            fills = [:]
            inputs = [:]
        }

        fileprivate init(fills: [ID<Zone>: PolygonSet], inputs: [ID<Zone>: Inputs]) {
            self.fills = fills
            self.inputs = inputs
        }
    }

    /// Fills `design`'s pours, keeping each fill of `previous` whose pour
    /// and surroundings are as they were.
    public static func fill(_ design: Design, reusing previous: Fills?) -> Fills {
        let board = design.board
        let rules = board.rules
        let pads = design.padInstances()
        let boardShape = BoardShape(outline: board.outline.contour, cutouts: board.cutouts, edgeClearance: rules.edgeClearance)
        var usableBoard: PolygonSet?

        var fills: [ID<Zone>: PolygonSet] = [:]
        var inputs: [ID<Zone>: Inputs] = [:]
        let ordered = design.zones.enumerated().sorted { ($0.element.priority, -$0.offset) > ($1.element.priority, -$1.offset) }.map(\.element)

        // Unplated footprint holes, e.g. locating pegs: round or a slot. The
        // same for every pour.
        var pegs: [Peg] = []
        for part in design.parts {
            guard let footprint = design.footprint(of: part) else { continue }
            for pad in footprint.pads where pad.kind == .mechanical {
                let drill = pad.drill ?? Pad.Drill(size: pad.size)
                let width = min(drill.size.width, drill.size.height)
                let reach = (max(drill.size.width, drill.size.height) - width) / 2
                let along = drill.size.width >= drill.size.height ? Point(x: reach, y: .zero) : Point(x: .zero, y: reach)
                let frame = Placement(position: pad.position, rotation: pad.rotation)
                let ends = [drill.offset - along, drill.offset + along].map { part.placement.apply(to: frame.apply(to: $0)) }
                pegs.append(Peg(ends: ends, keepClear: width + (rules.edgeClearance + margin) * 2, isSlot: reach > .zero))
            }
        }

        // Keep-out areas without pours, for every pour on their layers.
        let pourKeepouts = design.placedKeepouts().filter { $0.keepout.forbids(.copperPour) }

        // Read from the nets' names once, not for every piece of copper.
        let levelsByID = Dictionary(design.nets.map { ($0.id, Net.VoltageLevel($0)) }, uniquingKeysWith: { first, _ in first })
        for zone in ordered {
            let base = max(zone.clearance ?? rules.minClearance, rules.minClearance)
            let zoneLevel = zone.net.flatMap { levelsByID[$0] } ?? .none
            /// The gap to copper on `net`: the zone's clearance, or what the
            /// voltage between the two nets needs (IPC-2221) when that's more.
            func clearance(to net: ID<Net>?) -> Length {
                let volts = zoneLevel.voltage(to: net.flatMap { levelsByID[$0] } ?? .none)
                return max(base, ConductorRules.spacing(forVoltage: volts)) + margin
            }
            func onZoneNet(_ net: ID<Net>?) -> Bool { net != nil && net == zone.net }

            var zoneInputs = Inputs(zone: zone, board: boardShape, pegs: pegs)
            zoneInputs.keepouts = pourKeepouts.filter { $0.layers.contains(zone.layer) }.map(\.outline)
            for pad in pads where pad.layers.contains(zone.layer) {
                zoneInputs.pads.append(.init(pad: pad, onZoneNet: onZoneNet(pad.net), clearance: clearance(to: pad.net)))
            }
            for track in design.tracks where track.layer == zone.layer {
                zoneInputs.tracks.append(.init(start: track.start, end: track.end, width: track.width, onZoneNet: onZoneNet(track.net), clearance: clearance(to: track.net)))
            }
            for via in design.vias where via.span.contains(zone.layer) {
                zoneInputs.vias.append(.init(position: via.position, diameter: via.diameter, onZoneNet: onZoneNet(via.net), clearance: clearance(to: via.net)))
            }
            for hole in board.holes {
                zoneInputs.holes.append(.init(position: hole.position, radius: hole.diameter / 2 + hole.copperClearance(rules) + margin))
            }
            for other in design.zones where other.id != zone.id && other.layer == zone.layer && other.net != zone.net {
                if let otherFill = fills[other.id] {
                    zoneInputs.others.append(.init(fill: otherFill, clearance: clearance(to: other.net)))
                }
            }

            if let previous, let fill = previous.fills[zone.id], previous.inputs[zone.id] == zoneInputs {
                fills[zone.id] = fill
            } else {
                if usableBoard == nil { usableBoard = usableArea(of: board) }
                fills[zone.id] = fill(zoneInputs, usableBoard: usableBoard!)
            }
            inputs[zone.id] = zoneInputs
        }
        return Fills(fills: fills, inputs: inputs)
    }

    /// What the board's shape gives every pour.
    fileprivate struct BoardShape: Equatable, Sendable {
        var outline: Contour
        var cutouts: [Contour]
        var edgeClearance: Length
    }

    /// An unplated hole of a footprint, kept clear of every pour.
    fileprivate struct Peg: Equatable, Sendable {
        var ends: [Point]
        var keepClear: Length
        var isSlot: Bool
    }

    /// Everything one pour's fill is made from: the same inputs make the
    /// same fill.
    fileprivate struct Inputs: Equatable, Sendable {
        struct PadInput: Equatable, Sendable {
            var pad: PadInstance
            var onZoneNet: Bool
            var clearance: Length
        }

        struct TrackInput: Equatable, Sendable {
            var start: Point
            var end: Point
            var width: Length
            var onZoneNet: Bool
            var clearance: Length
        }

        struct ViaInput: Equatable, Sendable {
            var position: Point
            var diameter: Length
            var onZoneNet: Bool
            var clearance: Length
        }

        struct HoleInput: Equatable, Sendable {
            var position: Point
            /// The hole's radius with the copper's clearance from it.
            var radius: Length
        }

        /// A fill on another net already made on the same layer.
        struct OtherFill: Equatable, Sendable {
            var fill: PolygonSet
            var clearance: Length
        }

        var zone: Zone
        var board: BoardShape
        var pegs: [Peg]
        var pads: [PadInput] = []
        var tracks: [TrackInput] = []
        var vias: [ViaInput] = []
        var holes: [HoleInput] = []
        var others: [OtherFill] = []
        /// Footprint keep-out areas the pour stays out of.
        var keepouts: [Contour] = []
    }

    /// One pour's fill, from what it's made of.
    private static func fill(_ inputs: Inputs, usableBoard: PolygonSet) -> PolygonSet {
        let zone = inputs.zone
        var area = PolygonSet(zone.outline, tolerance: tolerance).intersection(usableBoard)
        guard !area.isEmpty else { return PolygonSet() }

        /// Other nets' copper grown by the clearance, plus holes.
        var obstacles: [PolygonSet] = []
        /// Gaps around same-net pads for thermal relief.
        var reliefs: [PolygonSet] = []
        var connections: [PolygonSet] = []
        var sameNetCopper: [PolygonSet] = []

        for input in inputs.pads {
            let copper = PolygonSet(input.pad.contour, tolerance: tolerance)
            // What the gaps are measured from: the copper, or its convex hull
            // for a custom pad that asks for that.
            let keepout = input.pad.pad.convexClearance ? PolygonSet(input.pad.clearanceContour, tolerance: tolerance) : copper
            if input.onZoneNet {
                sameNetCopper.append(copper)
                switch zone.padConnection {
                case .solid:
                    connections.append(copper)
                case .thermalRelief:
                    reliefs.append(keepout.offset(by: zone.thermalGap + margin, tolerance: tolerance))
                    connections.append(spokes(for: input.pad, zone: zone))
                    connections.append(copper)
                case .none:
                    obstacles.append(keepout.offset(by: input.clearance, tolerance: tolerance))
                }
            } else {
                obstacles.append(keepout.offset(by: input.clearance, tolerance: tolerance))
            }
        }

        for peg in inputs.pegs {
            obstacles.append(peg.isSlot
                ? PolygonSet.stroke(path: peg.ends, width: peg.keepClear, tolerance: tolerance)
                : PolygonSet.circle(center: peg.ends[0], radius: peg.keepClear / 2, tolerance: tolerance))
        }

        for track in inputs.tracks {
            let copper = PolygonSet.stroke(path: [track.start, track.end], width: track.width, tolerance: tolerance)
            if track.onZoneNet {
                connections.append(copper)
                sameNetCopper.append(copper)
            } else {
                obstacles.append(copper.offset(by: track.clearance, tolerance: tolerance))
            }
        }

        for via in inputs.vias {
            let copper = PolygonSet.circle(center: via.position, radius: via.diameter / 2, tolerance: tolerance)
            if via.onZoneNet {
                connections.append(copper)
                sameNetCopper.append(copper)
            } else {
                obstacles.append(copper.offset(by: via.clearance, tolerance: tolerance))
            }
        }

        for hole in inputs.holes {
            obstacles.append(PolygonSet.circle(center: hole.position, radius: hole.radius, tolerance: tolerance))
        }

        for other in inputs.others {
            obstacles.append(other.fill.offset(by: other.clearance, tolerance: tolerance))
        }

        // Not even spokes or same-net copper's surroundings go in.
        for keepout in inputs.keepouts {
            obstacles.append(PolygonSet(keepout, tolerance: tolerance))
        }

        let blocked = PolygonSet.union(obstacles)
        area = area.subtracting(blocked.union(PolygonSet.union(reliefs)))

        // Opening: shrink then grow by half the minimum width removes slivers.
        let half = zone.minWidth / 2
        if half > .zero {
            area = area.offset(by: -half, tolerance: tolerance).offset(by: half, tolerance: tolerance).intersection(area)
        }

        if !connections.isEmpty {
            // Spokes stay inside the zone and never cross another net's clearance.
            let reachable = PolygonSet.union(connections)
                .intersection(PolygonSet(zone.outline, tolerance: tolerance))
                .intersection(usableBoard)
                .subtracting(blocked)
            area = area.union(reachable)
        }

        if zone.removeIslands {
            let anchors = PolygonSet.union(sameNetCopper)
            if zone.net == nil || anchors.isEmpty {
                area = PolygonSet()
            } else {
                area = PolygonSet(polygons: area.polygons(touching: anchors))
            }
        }
        return area
    }

    /// The board inset by the edge clearance, without its cutouts.
    static func usableArea(of board: Board) -> PolygonSet {
        let clearance = board.rules.edgeClearance + margin
        var area = PolygonSet(board.outline.contour, tolerance: tolerance).offset(by: -clearance, tolerance: tolerance)
        for cutout in board.cutouts {
            area = area.subtracting(PolygonSet(cutout, tolerance: tolerance).offset(by: clearance, tolerance: tolerance))
        }
        return area
    }

    /// Four spokes from the pad's center out through the thermal gap, along
    /// the pad's own axes.
    static func spokes(for pad: PadInstance, zone: Zone) -> PolygonSet {
        let bounds = pad.contour.bounds
        let reach = max(bounds.width, bounds.height) / 2 + zone.thermalGap + zone.minWidth
        let angle = Angle(millidegrees: pad.pad.rotation.millidegrees)
        var paths: [[Point]] = []
        for quarter in 0..<4 {
            let direction = Placement(rotation: angle + Angle.degrees(Double(quarter) * 90)).apply(to: Point(x: reach, y: .zero))
            paths.append([pad.center, pad.center + direction])
        }
        return PolygonSet.stroke(paths: paths, width: zone.thermalSpokeWidth, cap: .butt, tolerance: tolerance)
    }
}

extension DesignEdit {
    public static func addZone(_ zone: Zone) -> DesignEdit {
        DesignEdit(name: "Add Copper Pour") { design in
            guard zone.outline.isClosed, zone.outline.area > 0.01 else {
                throw DesignEditError.invalidValue("A copper pour needs a closed outline.")
            }
            guard zone.layer.index < design.board.stackup.copperLayerCount else {
                throw DesignEditError.invalidValue("The board has no copper layer \(zone.layer.index + 1).")
            }
            design.zones.append(zone)
        }
    }

    public static func removeZones(_ ids: Set<ID<Zone>>) -> DesignEdit {
        DesignEdit(name: ids.count == 1 ? "Delete Copper Pour" : "Delete Copper Pours") { design in
            design.zones.removeAll { ids.contains($0.id) }
        }
    }

    public static func updateZone(_ id: ID<Zone>, _ change: @escaping @Sendable (inout Zone) -> Void) -> DesignEdit {
        DesignEdit(name: "Edit Copper Pour") { design in
            guard let index = design.zones.firstIndex(where: { $0.id == id }) else {
                throw DesignEditError.invalidValue("That copper pour no longer exists.")
            }
            change(&design.zones[index])
        }
    }
}
