// Tidy-ups after the AI lays out a board: connectors at an edge face out or
// run along it, so a cable can reach them, and a board whose size the AI
// picked has its parts drawn together and loses the empty margins they
// didn't need.

extension Footprint {
    /// A screw terminal whose wires go in from the side: KiCad's horizontal
    /// terminal blocks.
    public var isHorizontalTerminalBlock: Bool {
        id.hasPrefix("TerminalBlock") && id.lowercased().contains("horizontal")
    }

    /// Whether a plug or wire goes in from the side rather than from above,
    /// so the part has to face an edge: a USB socket, a barrel jack, a
    /// right-angle header, a horizontal screw terminal.
    public var entersFromTheSide: Bool {
        id.lowercased().contains("horizontal")
    }

    /// Whether a plug goes in from the side, whichever way the part faces:
    /// those above, and USB sockets and barrel jacks that aren't vertical.
    var takesCableFromTheSide: Bool {
        let lowered = id.lowercased()
        if entersFromTheSide { return true }
        guard !lowered.contains("vertical") else { return false }
        return lowered.hasPrefix("connector_usb:") || lowered.contains("barreljack") || lowered.contains("barrel_jack")
    }
}

/// A connector a cable can't reach, or reaches only through the board.
public struct ConnectorAccessIssue: Hashable, Sendable {
    public var part: ID<Part>
    public var message: String
}

extension Design {
    /// How near an edge a connector's courtyard is to count as at it.
    static let edgeConnectorReach = Length.mm(3)

    /// Turns the AI's connectors at an edge so cables reach them: one
    /// entered from the side (a screw terminal, a socket) faces the edge,
    /// and a row of pins plugged from above (a vertical JST or header) runs
    /// along it. Each stays as near where it was as there's room. The
    /// user's own parts and locked ones stay. Returns the references of the
    /// parts turned.
    @discardableResult
    public mutating func turnEdgeConnectorsOutward() -> [String] {
        let bounds = board.bounds
        var turned: [String] = []
        for index in parts.indices {
            let part = parts[index]
            guard part.origin == .ai, !part.locked, Self.looksLikeConnector(part),
                  let footprint = footprint(of: part),
                  let courtyard = courtyard(of: part)?.bounds
            else { continue }
            guard let nearest = Self.nearestEdge(of: courtyard, in: bounds), nearest.0 <= Self.edgeConnectorReach else { continue }
            guard footprint.entersFromTheSide else {
                if let placement = alongEdge(part, footprint: footprint, courtyard: courtyard, edge: nearest.1, gap: nearest.0) {
                    parts[index].placement = placement
                    turned.append(part.reference)
                }
                continue
            }
            guard Self.degreesOff(part, footprint: footprint, from: nearest.2) > 1 else { continue }
            let others = parts.filter { $0.id != part.id }
            let occupied = Arranger.obstacles(of: others, in: self)
            let item = Arranger.Item(footprint: footprint, anchor: .point(courtyard.center), atEdge: true, side: part.placement.side)
            guard let placement = Arranger.fit(item, on: board, avoiding: part.placement.side == .top ? occupied.top : occupied.back) else { continue }
            parts[index].placement = placement
            turned.append(part.reference)
        }
        return turned
    }

    /// Slides each of the AI's connectors that's alone at an edge to the
    /// middle of that edge, or as near it as there's room: the AI places a
    /// connector by its first pin, which leaves it off center. Nothing it
    /// wasn't already near comes within `gap` of it. The user's own parts,
    /// locked ones and edges shared by two connectors stay. Returns the
    /// references of the parts moved.
    @discardableResult
    public mutating func centerEdgeConnectors(gap: Length = .mm(1)) -> [String] {
        guard case .rectangle = board.outline else { return [] }
        let bounds = board.bounds
        let atEdges: [(index: Int, edge: Arranger.Anchor, courtyard: Rect)] = parts.indices.compactMap { index in
            let part = parts[index]
            guard Self.looksLikeConnector(part), let courtyard = courtyard(of: part)?.bounds,
                  let nearest = Self.nearestEdge(of: courtyard, in: bounds), nearest.0 <= Self.edgeConnectorReach
            else { return nil }
            return (index, nearest.1, courtyard)
        }
        var moved: [String] = []
        for (index, edge, courtyard) in atEdges {
            let part = parts[index]
            guard part.origin == .ai, !part.locked, atEdges.filter({ $0.edge == edge }).count == 1 else { continue }
            let alongX = edge == .top || edge == .bottom
            let offset = alongX ? bounds.center.x - courtyard.center.x : bounds.center.y - courtyard.center.y
            guard offset.magnitude >= .mm(0.25) else { continue }
            // The parts it's near, and how badly it's placed, before.
            func near(_ design: Design) -> Set<ID<Part>> {
                guard let box = design.courtyard(of: design.parts[index])?.bounds else { return [] }
                let grown = Rect(box.min - Point(x: gap, y: gap), box.max + Point(x: gap, y: gap))
                return Set(design.parts.filter { other in
                    guard other.id != part.id, other.placement.side == part.placement.side,
                          let theirs = design.courtyard(of: other)?.bounds else { return false }
                    return grown.min.x < theirs.max.x && theirs.min.x < grown.max.x && grown.min.y < theirs.max.y && theirs.min.y < grown.max.y
                }.map(\.id))
            }
            let nearBefore = near(self)
            let issuesBefore = placementIssues().filter { $0.parts.contains(part.id) }.count
            let allIssuesBefore = placementIssues().count
            /// The connector moved by `delta` alone, if that crowds nothing.
            func alone(_ delta: Point) -> Design? {
                var trial = self
                trial.parts[index].placement.position = part.placement.position + delta
                guard near(trial).isSubset(of: nearBefore),
                      trial.placementIssues().filter({ $0.parts.contains(part.id) }).count <= issuesBefore else { return nil }
                return trial
            }
            /// The connector moved by `delta` with the few small parts in its
            /// way (a diode, a resistor beside it) pushed along by as much,
            /// when the board's placement is no worse for it.
            func pushing(_ delta: Point) -> Design? {
                var group: Set<Int> = [index]
                for _ in 0..<5 {
                    var trial = self
                    for member in group { trial.parts[member].placement.position = parts[member].placement.position + delta }
                    var inTheWay: Set<Int> = []
                    for member in group {
                        guard let box = trial.courtyard(of: trial.parts[member])?.bounds,
                              let was = self.courtyard(of: parts[member])?.bounds else { continue }
                        let grown = Rect(box.min - Point(x: gap, y: gap), box.max + Point(x: gap, y: gap))
                        let grownBefore = Rect(was.min - Point(x: gap, y: gap), was.max + Point(x: gap, y: gap))
                        for other in parts.indices where !group.contains(other) && parts[other].placement.side == part.placement.side {
                            guard let theirs = self.courtyard(of: parts[other])?.bounds,
                                  Arranger.overlaps(grown, theirs),
                                  !Arranger.overlaps(grownBefore, theirs) || Arranger.overlaps(box, theirs) else { continue }
                            inTheWay.insert(other)
                        }
                    }
                    if inTheWay.isEmpty {
                        return group.count > 1 && trial.placementIssues().count <= allIssuesBefore ? trial : nil
                    }
                    // Only the AI's own small parts move: never another
                    // connector, nor anything the user placed or locked.
                    guard inTheWay.allSatisfy({ parts[$0].origin == .ai && !parts[$0].locked && !Self.looksLikeConnector(parts[$0]) }),
                          group.count + inTheWay.count <= 5 else { return nil }
                    group.formUnion(inTheWay)
                }
                return nil
            }
            /// The connector moved by `delta`, and the few small parts it
            /// would then crowd put in the nearest free spot (within 8 mm),
            /// when the board's placement is no worse for it.
            func making(room delta: Point) -> Design? {
                var trial = self
                trial.parts[index].placement.position = part.placement.position + delta
                guard let box = trial.courtyard(of: trial.parts[index])?.bounds,
                      let was = self.courtyard(of: part)?.bounds else { return nil }
                let grown = Rect(box.min - Point(x: gap, y: gap), box.max + Point(x: gap, y: gap))
                let grownBefore = Rect(was.min - Point(x: gap, y: gap), was.max + Point(x: gap, y: gap))
                // Newly near, or now overlapped; not those it was as near before.
                let crowded = parts.indices.filter { other in
                    guard other != index, parts[other].placement.side == part.placement.side,
                          let theirs = self.courtyard(of: parts[other])?.bounds else { return false }
                    return Arranger.overlaps(grown, theirs) && (!Arranger.overlaps(grownBefore, theirs) || Arranger.overlaps(box, theirs))
                }
                guard !crowded.isEmpty, crowded.count <= 3,
                      crowded.allSatisfy({ parts[$0].origin == .ai && !parts[$0].locked && !Self.looksLikeConnector(parts[$0]) })
                else { return nil }
                for other in crowded {
                    guard let footprint = trial.footprint(of: trial.parts[other]) else { return nil }
                    let rest = trial.parts.indices.filter { $0 != other }.map { trial.parts[$0] }
                    let occupied = Arranger.obstacles(of: rest, in: trial)
                    // Kept clear of the connector by the same gap.
                    let avoid = (part.placement.side == .top ? occupied.top : occupied.back) + [grown]
                    let item = Arranger.Item(footprint: footprint, anchor: .point(trial.parts[other].placement.position), rotation: trial.parts[other].placement.rotation, side: part.placement.side)
                    guard let spot = Arranger.fit(item, on: trial.board, avoiding: avoid), spot.side == part.placement.side,
                          spot.position.distance(to: parts[other].placement.position) <= .mm(8) else { return nil }
                    trial.parts[other].placement = spot
                }
                return trial.placementIssues().count <= allIssuesBefore ? trial : nil
            }
            // The middle first, then back toward where it is, half a
            // millimetre at a time.
            let sign: Length = offset > .zero ? .mm(0.5) : .mm(-0.5)
            var shift = offset
            while shift.magnitude >= .mm(0.25) {
                let delta = alongX ? Point(x: shift, y: .zero) : Point(x: .zero, y: shift)
                if let trial = alone(delta) ?? pushing(delta) ?? making(room: delta) {
                    parts = trial.parts
                    moved.append(part.reference)
                    break
                }
                shift = shift - sign
                if (shift > .zero) != (offset > .zero) { break }
            }
        }
        return moved
    }

    /// The edge of `bounds` nearest `courtyard`: the gap to it, the edge,
    /// and the way facing it points.
    static func nearestEdge(of courtyard: Rect, in bounds: Rect) -> (Length, Arranger.Anchor, Double)? {
        let distances: [(Length, Arranger.Anchor, Double)] = [
            (courtyard.min.x - bounds.min.x, .left, 180),
            (bounds.max.x - courtyard.max.x, .right, 0),
            (courtyard.min.y - bounds.min.y, .bottom, 270),
            (bounds.max.y - courtyard.max.y, .top, 90),
        ]
        return distances.min(by: { $0.0 < $1.0 })
    }

    /// How far, in degrees (0…180), a placed part faces from `direction`.
    static func degreesOff(_ part: Part, footprint: Footprint, from direction: Double) -> Double {
        let facing = (Arranger.facing(of: footprint, side: part.placement.side) + part.placement.rotation.degrees).truncatingRemainder(dividingBy: 360)
        return abs((facing - direction + 540).truncatingRemainder(dividingBy: 360) - 180)
    }

    /// Connectors a cable can't reach on a rectangular board: one plugged
    /// from the side (a screw terminal, a USB socket, a barrel jack) that
    /// isn't at an edge, or a screw terminal or right-angle connector at an
    /// edge whose openings face into the board.
    public func connectorAccessIssues() -> [ConnectorAccessIssue] {
        guard case .rectangle = board.outline else { return [] }
        let bounds = board.bounds
        var issues: [ConnectorAccessIssue] = []
        for part in parts where Self.looksLikeConnector(part) {
            guard let footprint = footprint(of: part), footprint.takesCableFromTheSide,
                  let courtyard = courtyard(of: part)?.bounds,
                  let (gap, edge, direction) = Self.nearestEdge(of: courtyard, in: bounds)
            else { continue }
            let name = switch edge {
            case .left: "left"
            case .right: "right"
            case .bottom: "bottom"
            default: "top"
            }
            if gap > Self.edgeConnectorReach {
                issues.append(ConnectorAccessIssue(part: part.id, message: "\(part.reference) takes its cable from the side but sits \(String(format: "%.1f", gap.millimeters)) mm in from the nearest (\(name)) edge, so a plug or wire can't reach it past the parts in front. Move it to an edge with its opening facing out."))
            } else if footprint.entersFromTheSide, Self.degreesOff(part, footprint: footprint, from: direction) > 1 {
                issues.append(ConnectorAccessIssue(part: part.id, message: "\(part.reference) is at the \(name) edge but its openings face into the board, so wires would have to cross it. Turn it so they face the \(name) edge."))
            }
        }
        return issues
    }

    /// Where a single row of pins plugged from above goes so it runs along
    /// `edge` rather than across it: a quarter turn, the same gap from the
    /// edge, as near as there's room. Nil when it already runs along it,
    /// isn't one row, or there's no room.
    private func alongEdge(_ part: Part, footprint: Footprint, courtyard: Rect, edge: Arranger.Anchor, gap: Length) -> Placement? {
        let pads = footprint.pads.filter(\.kind.hasCopper)
        guard pads.count >= 2, let first = pads.first?.position else { return nil }
        let row: Point
        if pads.allSatisfy({ ($0.position.y - first.y).magnitude < .mm(0.01) }) { row = .mm(1, 0) }
        else if pads.allSatisfy({ ($0.position.x - first.x).magnitude < .mm(0.01) }) { row = .mm(0, 1) }
        else { return nil }
        let turn = Placement(rotation: part.placement.rotation, side: part.placement.side)
        let direction = turn.apply(to: row)
        let runsAcross = direction.x.magnitude > direction.y.magnitude ? (edge == .left || edge == .right) : (edge == .top || edge == .bottom)
        guard runsAcross else { return nil }
        var turned = part.placement
        turned.rotation = (part.placement.rotation + .degrees(90)).normalized
        var probe = part
        probe.placement = turned
        guard let after = self.courtyard(of: probe)?.bounds else { return nil }
        let bounds = board.bounds
        // The same gap from the edge as before.
        let shift: Point = switch edge {
        case .left: Point(x: bounds.min.x + gap - after.min.x, y: .zero)
        case .right: Point(x: bounds.max.x - gap - after.max.x, y: .zero)
        case .bottom: Point(x: .zero, y: bounds.min.y + gap - after.min.y)
        default: Point(x: .zero, y: bounds.max.y - gap - after.max.y)
        }
        // Right there, or slid along the edge until it's clear of the rest.
        let along: Point = edge == .left || edge == .right ? .mm(0, 1) : .mm(1, 0)
        let before = placementIssues().filter { $0.parts.contains(part.id) }.count
        for step in [0.0, 0.5, -0.5, 1, -1, 1.5, -1.5, 2, -2, 3, -3, 4, -4, 5, -5, 6, -6] {
            var trial = self
            guard let index = trial.parts.firstIndex(where: { $0.id == part.id }) else { break }
            trial.parts[index].placement = turned
            trial.parts[index].placement.position = turned.position + shift + Point(x: along.x * step, y: along.y * step)
            if trial.placementIssues().filter({ $0.parts.contains(part.id) }).count <= before {
                return trial.parts[index].placement
            }
        }
        let others = parts.filter { $0.id != part.id }
        let occupied = Arranger.obstacles(of: others, in: self)
        let item = Arranger.Item(footprint: footprint, anchor: .point(turned.position + shift), rotation: turned.rotation, side: part.placement.side)
        return Arranger.fit(item, on: board, avoiding: part.placement.side == .top ? occupied.top : occupied.back)
    }

    /// Cuts the empty margins off a rectangular board, keeping `margin`
    /// around everything on it (parts with their keep-outs, copper, text)
    /// and leaving edges with parts at them where they are. Mounting holes
    /// keep to their corners; where a hole would then land on something,
    /// less is cut. Sides with less than `least` to spare stay. A connector
    /// in the middle of its edge stays there: the two sides along that edge
    /// lose the same. Returns whether the board got smaller.
    @discardableResult
    public mutating func trimEmptyMargins(margin: Length = .mm(1.5), least: Length = .mm(2)) -> Bool {
        guard case .rectangle = board.outline, board.cutouts.isEmpty else { return false }
        let bounds = board.bounds
        guard let used = usedArea() else { return false }
        let keep = board.rules.edgeClearance + margin
        func trim(_ spare: Length) -> Length { spare >= least ? spare : .zero }
        var cuts = (
            left: trim(used.min.x - keep - bounds.min.x),
            right: trim(bounds.max.x - used.max.x - keep),
            bottom: trim(used.min.y - keep - bounds.min.y),
            top: trim(bounds.max.y - used.max.y - keep)
        )
        // Connectors centred on an edge (within a quarter millimetre).
        var centred = (alongX: false, alongY: false)
        for part in parts where Self.looksLikeConnector(part) {
            guard let courtyard = courtyard(of: part)?.bounds,
                  let nearest = Self.nearestEdge(of: courtyard, in: bounds), nearest.0 <= Self.edgeConnectorReach else { continue }
            if nearest.1 == .top || nearest.1 == .bottom {
                if (courtyard.center.x - bounds.center.x).magnitude < .mm(0.25) { centred.alongX = true }
            } else if (courtyard.center.y - bounds.center.y).magnitude < .mm(0.25) {
                centred.alongY = true
            }
        }
        if centred.alongX { cuts.left = min(cuts.left, cuts.right); cuts.right = cuts.left }
        if centred.alongY { cuts.bottom = min(cuts.bottom, cuts.top); cuts.top = cuts.bottom }
        while cuts.left + cuts.right + cuts.bottom + cuts.top > .zero {
            let frame = Rect(
                Point(x: bounds.min.x + cuts.left, y: bounds.min.y + cuts.bottom),
                Point(x: bounds.max.x - cuts.right, y: bounds.max.y - cuts.top)
            )
            var trimmed = self
            if (try? DesignEdit.resizeBoard(to: frame).apply(to: &trimmed)) != nil, trimmed.holesAreClear() {
                self = trimmed
                return true
            }
            // A hole lands on something: cut a millimeter less on each side.
            let less = { (cut: Length) in cut > .mm(1) ? cut - .mm(1) : .zero }
            cuts = (less(cuts.left), less(cuts.right), less(cuts.bottom), less(cuts.top))
        }
        return false
    }

    /// How full the busier side of the board is: the area its parts claim
    /// (courtyards and keep-outs) over the board's.
    public func partDensity() -> Double {
        let occupied = Arranger.obstacles(of: parts, in: self)
        let bounds = board.bounds
        // The area covered, counted once where claims overlap (a module's
        // pins inside its courtyard, its antenna keep-out beside it), on a
        // quarter-millimeter grid.
        let cell = 0.25
        let columns = Int((bounds.width.millimeters / cell).rounded(.up)), rows = Int((bounds.height.millimeters / cell).rounded(.up))
        guard columns > 0, rows > 0 else { return 0 }
        func covered(_ rects: [Rect]) -> Int {
            var grid = [Bool](repeating: false, count: columns * rows)
            for rect in rects {
                let x0 = max(0, Int(((rect.min.x - bounds.min.x).millimeters / cell).rounded(.down)))
                let x1 = min(columns, Int(((rect.max.x - bounds.min.x).millimeters / cell).rounded(.up)))
                let y0 = max(0, Int(((rect.min.y - bounds.min.y).millimeters / cell).rounded(.down)))
                let y1 = min(rows, Int(((rect.max.y - bounds.min.y).millimeters / cell).rounded(.up)))
                guard x0 < x1, y0 < y1 else { continue }
                for y in y0..<y1 { for x in x0..<x1 { grid[y * columns + x] = true } }
            }
            return grid.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        return Double(max(covered(occupied.top), covered(occupied.back))) / Double(columns * rows)
    }

    /// Draws the AI's layout together on a rectangular board whose size it
    /// picked, before anything is routed, and shrinks the board to match:
    /// parts the AI spread to the corners come in. Parts close together
    /// move as one (a chip and its capacitors keep their places around
    /// it); a connector or button at an edge, or a module's antenna, stays
    /// at its edge as the edge comes in; mounting holes keep to the
    /// corners. Each group keeps `gap` from the others for the tracks
    /// between them (more where a current needs wide tracks), and it
    /// stops once the parts would claim more than `density` of the board.
    /// Returns whether the board got smaller.
    @discardableResult
    public mutating func compactParts(gap: Length = .mm(1), density limit: Double = 0.6) -> Bool {
        guard case .rectangle = board.outline, board.cutouts.isEmpty, tracks.isEmpty, vias.isEmpty, !parts.isEmpty,
              parts.allSatisfy({ $0.origin == .ai && !$0.locked }), parts.allSatisfy({ courtyard(of: $0) != nil })
        else { return false }
        let original = self
        let start = board.bounds
        // Room between groups for the widest track a current needs (ground
        // is poured), with clearance either side.
        let widest = nets.filter { $0.netClass != .ground && !$0.name.uppercased().contains("GND") }
            .compactMap(\.current).map { ConductorRules.trackWidth(forCurrent: $0, stackup: board.stackup) }.max() ?? .zero
        let gap = max(gap, widest + board.rules.minClearance * 2 + .mm(0.3))
        let reach = Self.edgeConnectorReach
        let boxes = parts.map { courtyard(of: $0)!.bounds }

        // Which edges each part keeps to.
        struct Edges { var left = false, right = false, bottom = false, top = false }
        let edges = boxes.map { box in
            Edges(left: box.min.x - start.min.x <= reach, right: start.max.x - box.max.x <= reach,
                  bottom: box.min.y - start.min.y <= reach, top: start.max.y - box.max.y <= reach)
        }
        // Groups: parts within reach of each other, joined. A connector or
        // button at an edge keeps to it on its own, so the parts beside it
        // don't tie the two sides of the board together.
        let near = Length.mm(1.5)
        let loose = parts.indices.map { index -> Bool in
            let e = edges[index], part = parts[index]
            let prefix = part.reference.prefix(while: \.isLetter).uppercased()
            return (e.left || e.right || e.bottom || e.top) && (Self.looksLikeConnector(part) || prefix == "SW" || prefix == "S" || prefix == "BTN")
        }
        var link = Array(parts.indices)
        func root(_ i: Int) -> Int { var i = i; while link[i] != i { i = link[i] }; return i }
        for i in parts.indices where !loose[i] {
            for j in parts.indices where j > i && !loose[j] {
                let (a, b) = (boxes[i], boxes[j])
                if a.min.x - near < b.max.x && b.min.x - near < a.max.x && a.min.y - near < b.max.y && b.min.y - near < a.max.y {
                    link[root(j)] = root(i)
                }
            }
        }
        let groups = Dictionary(grouping: parts.indices, by: root).values.map { $0.sorted() }.sorted { $0[0] < $1[0] }
        let groupOf = Dictionary(uniqueKeysWithValues: groups.enumerated().flatMap { g, members in members.map { ($0, g) } })
        let keeps = groups.map { members in
            members.reduce(Edges()) { e, i in
                Edges(left: e.left || edges[i].left, right: e.right || edges[i].right, bottom: e.bottom || edges[i].bottom, top: e.top || edges[i].top)
            }
        }

        /// What's too close: parts of different groups nearer than `gap`
        /// or touching (keep-outs included, side by side), parts past the
        /// edge, and mounting holes on something. Nothing that wasn't so at
        /// the start is allowed.
        enum Crowding: Hashable { case near(Int, Int), overlap(Int, Int), outside(Int), holes }
        func crowding(_ design: Design) -> Set<Crowding> {
            var found: Set<Crowding> = []
            let bounds = design.board.bounds
            let inset = design.board.rules.edgeClearance
            var top: [(Rect, Int)] = [], back: [(Rect, Int)] = []
            for (index, part) in design.parts.enumerated() {
                let occupied = Arranger.obstacles(of: [part], in: design)
                top += occupied.top.map { ($0, index) }
                back += occupied.back.map { ($0, index) }
                if let box = design.courtyard(of: part)?.bounds,
                   box.min.x < bounds.min.x + inset - .mm(0.01) || box.max.x > bounds.max.x - inset + .mm(0.01)
                    || box.min.y < bounds.min.y + inset - .mm(0.01) || box.max.y > bounds.max.y - inset + .mm(0.01) {
                    found.insert(.outside(index))
                }
            }
            for list in [top, back] {
                for a in list.indices {
                    for b in list.indices where b > a && list[a].1 != list[b].1 {
                        let (p, q) = (list[a].0, list[b].0)
                        let (i, j) = (min(list[a].1, list[b].1), max(list[a].1, list[b].1))
                        if p.min.x < q.max.x && q.min.x < p.max.x && p.min.y < q.max.y && q.min.y < p.max.y { found.insert(.overlap(i, j)) }
                        if groupOf[i] != groupOf[j], p.min.x - gap < q.max.x && q.min.x - gap < p.max.x && p.min.y - gap < q.max.y && q.min.y - gap < p.max.y {
                            found.insert(.near(i, j))
                        }
                    }
                }
            }
            if !design.holesAreClear() { found.insert(.holes) }
            return found
        }
        let allowed = crowding(self)
        func holds(_ design: Design) -> Bool { crowding(design).isSubset(of: allowed) }

        // The AI's notes go with the part they're beside (the nearest within
        // 4 mm), as a button's name does.
        let noteGroups: [Int?] = texts.map { text in
            guard text.origin == .ai else { return nil }
            let center = text.bounds.center
            func distance(_ box: Rect) -> Double {
                let dx = max(box.min.x.millimeters - center.x.millimeters, 0, center.x.millimeters - box.max.x.millimeters)
                let dy = max(box.min.y.millimeters - center.y.millimeters, 0, center.y.millimeters - box.max.y.millimeters)
                return (dx * dx + dy * dy).squareRoot()
            }
            guard let nearest = boxes.indices.min(by: { distance(boxes[$0]) < distance(boxes[$1]) }), distance(boxes[nearest]) <= 4 else { return nil }
            return groupOf[nearest]
        }

        func moved(_ design: Design, group: Int, by move: Point) -> Design {
            var trial = design
            for index in groups[group] { trial.parts[index].placement.position = trial.parts[index].placement.position + move }
            for index in trial.texts.indices where noteGroups[index] == group {
                trial.texts[index].position = trial.texts[index].position + move
            }
            return trial
        }

        /// The board with one edge brought in by `distance`, the parts kept
        /// to it coming along.
        func edgeIn(_ design: Design, _ side: Arranger.Anchor, by distance: Length) -> Design? {
            let bounds = design.board.bounds
            var trial = design
            let move: Point
            var frame = bounds
            switch side {
            case .left: move = Point(x: distance, y: .zero); frame = Rect(Point(x: bounds.min.x + distance, y: bounds.min.y), bounds.max)
            case .right: move = Point(x: .zero - distance, y: .zero); frame = Rect(bounds.min, Point(x: bounds.max.x - distance, y: bounds.max.y))
            case .bottom: move = Point(x: .zero, y: distance); frame = Rect(Point(x: bounds.min.x, y: bounds.min.y + distance), bounds.max)
            default: move = Point(x: .zero, y: .zero - distance); frame = Rect(bounds.min, Point(x: bounds.max.x, y: bounds.max.y - distance))
            }
            for (g, keep) in keeps.enumerated() {
                let kept = switch side {
                case .left: keep.left
                case .right: keep.right
                case .bottom: keep.bottom
                default: keep.top
                }
                if kept { trial = moved(trial, group: g, by: move) }
            }
            guard (try? DesignEdit.resizeBoard(to: frame).apply(to: &trial)) != nil else { return nil }
            return trial
        }

        let steps: [Length] = [.mm(4), .mm(2), .mm(1), .mm(0.5)]
        var changed = true
        var rounds = 0
        while changed && rounds < 30 {
            changed = false
            rounds += 1
            // Each group slides toward the middle, nearest first, as far as
            // it goes.
            let center = board.bounds.center
            let order = groups.indices.sorted { a, b in
                let ca = parts[groups[a][0]].placement.position, cb = parts[groups[b][0]].placement.position
                return ca.distance(to: center) < cb.distance(to: center)
            }
            for g in order {
                let anchor = parts[groups[g][0]].placement.position
                for horizontal in [true, false] {
                    if horizontal && (keeps[g].left || keeps[g].right) { continue }
                    if !horizontal && (keeps[g].bottom || keeps[g].top) { continue }
                    var offset = horizontal ? center.x - anchor.x : center.y - anchor.y
                    for step in steps {
                        while offset.magnitude >= step {
                            let delta = offset > .zero ? step : .zero - step
                            let trial = moved(self, group: g, by: horizontal ? Point(x: delta, y: .zero) : Point(x: .zero, y: delta))
                            guard holds(trial) else { break }
                            self = trial
                            offset = offset - delta
                            changed = true
                        }
                    }
                }
            }
            // Then each edge comes in as far as it can.
            for side in [Arranger.Anchor.left, .right, .bottom, .top] {
                for step in steps {
                    while let trial = edgeIn(self, side, by: step), holds(trial), trial.partDensity() <= limit {
                        self = trial
                        changed = true
                    }
                }
            }
        }
        // Whatever else the placement check finds stays as it was.
        guard board.bounds.width < start.width || board.bounds.height < start.height,
              placementIssues().count <= original.placementIssues().count
        else {
            self = original
            return false
        }
        return true
    }

    /// The area everything on the board covers: parts' courtyards and
    /// keep-outs, tracks, vias and text (pours that fill the board don't
    /// count). Nil for an empty board.
    func usedArea() -> Rect? {
        var area: Rect?
        func add(_ rect: Rect) { area = area?.union(rect) ?? rect }
        let occupied = Arranger.obstacles(of: parts, in: self)
        (occupied.top + occupied.back).forEach(add)
        for track in tracks {
            let half = track.width / 2
            add(Rect(Point(x: min(track.start.x, track.end.x) - half, y: min(track.start.y, track.end.y) - half),
                     Point(x: max(track.start.x, track.end.x) + half, y: max(track.start.y, track.end.y) + half)))
        }
        for via in vias {
            let radius = via.diameter / 2
            add(Rect(via.position - Point(x: radius, y: radius), via.position + Point(x: radius, y: radius)))
        }
        texts.map(\.bounds).forEach(add)
        let outline = board.outline.contour
        for zone in zones where zone.outline != outline { add(zone.outline.bounds) }
        return area
    }

    /// Whether each mounting hole, with the room it keeps around it, is
    /// clear of parts, copper and text.
    func holesAreClear() -> Bool {
        let occupied = Arranger.obstacles(of: parts, in: self)
        let rects = occupied.top + occupied.back + texts.map(\.bounds)
        for hole in board.holes {
            let radius = hole.keepoutDiameter / 2
            let circle = Contour.circle(center: hole.position, radius: radius)
            let box = Rect(hole.position - Point(x: radius, y: radius), hole.position + Point(x: radius, y: radius))
            for rect in rects where rect.min.x < box.max.x && box.min.x < rect.max.x && rect.min.y < box.max.y && box.min.y < rect.max.y {
                if circle.intersects(.rectangle(rect)) { return false }
            }
            for track in tracks where distance(from: hole.position, toSegment: track.start, track.end) < radius + track.width / 2 { return false }
            for via in vias where via.position.distance(to: hole.position) < radius + via.diameter / 2 { return false }
        }
        return true
    }
}

/// The distance from `point` to the segment from `a` to `b`.
private func distance(from point: Point, toSegment a: Point, _ b: Point) -> Length {
    let (ax, ay, bx, by, px, py) = (a.x.millimeters, a.y.millimeters, b.x.millimeters, b.y.millimeters, point.x.millimeters, point.y.millimeters)
    let (dx, dy) = (bx - ax, by - ay)
    let lengthSquared = dx * dx + dy * dy
    let t = lengthSquared == 0 ? 0 : min(max(((px - ax) * dx + (py - ay) * dy) / lengthSquared, 0), 1)
    let (cx, cy) = (ax + t * dx - px, ay + t * dy - py)
    return .mm((cx * cx + cy * cy).squareRoot())
}
