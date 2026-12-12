/// A placement problem: something that can't be manufactured or assembled as
/// laid out.
public enum PlacementIssue: Hashable, Sendable {
    case partOutsideBoard(ID<Part>)
    case partsOverlap(ID<Part>, ID<Part>)
    case partOverHole(ID<Part>, ID<MountingHole>)
    /// A part on one side covers holes or back copper that another part, on
    /// the other side, brings through the board.
    case partOverPins(ID<Part>, ID<Part>)
    /// A part's body inside another part's keep-out area that doesn't
    /// allow parts, such as an RF module's antenna area.
    case partInKeepout(ID<Part>, ID<Part>)
    case missingFootprint(ID<Part>)

    public var parts: [ID<Part>] {
        switch self {
        case .partOutsideBoard(let part), .partOverHole(let part, _), .missingFootprint(let part):
            [part]
        case .partsOverlap(let a, let b), .partOverPins(let a, let b), .partInKeepout(let a, let b):
            [a, b]
        }
    }

    public func message(in design: Design) -> String {
        func name(_ id: ID<Part>) -> String { design.part(id)?.reference ?? "A part" }
        return switch self {
        case .partOutsideBoard(let part):
            "\(name(part)) extends past the board edge."
        case .partsOverlap(let a, let b):
            "\(name(a)) and \(name(b)) overlap."
        case .partOverHole(let part, _):
            "\(name(part)) covers a mounting hole's keepout."
        case .partOverPins(let part, let other):
            "\(name(part)) covers pins of \(name(other)) that come through to its side."
        case .partInKeepout(let part, let owner):
            if let footprint = design.part(owner).flatMap(design.footprint(of:)), footprint.keepouts.contains(where: { $0.forbids(.footprints) && $0.isAntenna }) {
                "\(name(part)) sits in \(name(owner))'s antenna keep-out: move it out, or the antenna won't work well."
            } else {
                "\(name(part)) sits in \(name(owner))'s keep-out area, where parts aren't allowed. Move it out."
            }
        case .missingFootprint(let part):
            "\(name(part)) has no footprint."
        }
    }
}

extension Design {
    /// The part's courtyard in board coordinates.
    public func courtyard(of part: Part) -> Contour? {
        footprint(of: part)?.outline.transformed(by: part.placement)
    }

    /// What a pin or peg poking through from the other side would touch: the
    /// part's pads and its body, as its fabrication drawing outlines it.
    /// The courtyard is wider than both (an assembly margin), so a pin
    /// beside a part isn't under it. Without a drawing, the courtyard.
    static func underside(of footprint: Footprint, placed placement: Placement) -> [Contour] {
        var points: [Point] = []
        for graphic in footprint.graphics where graphic.layer == .fabrication {
            switch graphic.shape {
            case .line(let from, let to): points += [from, to]
            case .arc(let center, let from, let to, _):
                let radius = center.distance(to: from)
                points += [from, to, center + Point(x: radius, y: radius), center - Point(x: radius, y: radius)]
            case .circle(let center, let radius): points += [center + Point(x: radius, y: radius), center - Point(x: radius, y: radius)]
            case .polygon(let corners): points += corners
            }
        }
        let pads = footprint.pads.filter { $0.kind == .smd || $0.drill != nil }.map { Contour.rectangle($0.contour.bounds) }
        guard let drawn = Rect.bounding(points) else {
            return [footprint.outline.transformed(by: placement)]
        }
        return ([Contour.rectangle(drawn)] + pads).map { $0.transformed(by: placement) }
    }

    /// What comes through to the other side: soldered pins and legs (and
    /// copper on the back), which matter under another part's pads or body,
    /// and locating pegs, short posts in plain holes that matter only on
    /// another part's pads. Each with room for its solder.
    static func throughHoles(of footprint: Footprint, placed placement: Placement) -> (pins: [Contour], pegs: [Contour]) {
        var pins: [Contour] = [], pegs: [Contour] = []
        // Thermal vias through an exposed pad, and that pad's copy on the
        // back, carry no lead: under another part's body they're fine (the
        // copper checks keep them off its pads' nets); they only count where
        // they'd touch its pads, which would wick their solder away.
        let exposed = Set(footprint.pads.filter { $0.kind == .smd && $0.side == .top }.map(\.number))
        for pad in footprint.pads where pad.drill != nil || (pad.kind == .smd && pad.side == .bottom) {
            let box = pad.contour.transformed(by: placement).bounds
            let viaOrBackCopper = exposed.contains(pad.number)
                && (pad.kind == .smd || (pad.kind == .throughHole && pad.drill.map { min($0.size.width, $0.size.height) <= thermalViaDrill } == true))
            if viaOrBackCopper {
                pegs.append(.rectangle(box))
                continue
            }
            let grown = Contour.rectangle(Rect(box.min - Point(x: solderFillet, y: solderFillet), box.max + Point(x: solderFillet, y: solderFillet)))
            if pad.kind == .mechanical { pegs.append(grown) } else { pins.append(grown) }
        }
        return (pins, pegs)
    }

    /// The part's copper pads, on its own side.
    static func copper(of footprint: Footprint, placed placement: Placement) -> [Contour] {
        footprint.pads.filter { $0.kind == .smd || $0.kind == .throughHole }.map { Contour.rectangle($0.contour.transformed(by: placement).bounds) }
    }

    /// Room around a pin through the board for its solder.
    static let solderFillet = Length.mm(0.2)
    /// The largest hole taken for a thermal via rather than a pin's.
    static let thermalViaDrill = Length.mm(0.4)

    /// Checks every part against the board edge, mounting-hole keepouts and the
    /// other parts on the same side. Parts on opposite sides may overlap,
    /// except over holes and back copper that come through to the other side,
    /// and except in a keep-out area (such as an RF module's antenna area)
    /// that covers both sides.
    public func placementIssues() -> [PlacementIssue] {
        var issues: [PlacementIssue] = []
        let boardContour = board.outline.contour
        var placed: [(part: Part, courtyard: Contour, through: [Contour], pegs: [Contour], body: [Contour], pads: [Contour])] = []

        for part in parts {
            guard let courtyard = courtyard(of: part) else {
                issues.append(.missingFootprint(part.id))
                continue
            }
            let inside = boardContour.encloses(courtyard)
                && !board.cutouts.contains { $0.intersects(courtyard) }
            if !inside {
                issues.append(.partOutsideBoard(part.id))
            }
            for hole in board.holes where courtyard.intersects(.circle(center: hole.position, radius: hole.keepoutDiameter / 2)) {
                issues.append(.partOverHole(part.id, hole.id))
            }
            let footprint = footprint(of: part)
            let (through, pegs) = footprint.map { Self.throughHoles(of: $0, placed: part.placement) } ?? ([], [])
            let body = footprint.map { Self.underside(of: $0, placed: part.placement) } ?? [courtyard]
            let pads = footprint.map { Self.copper(of: $0, placed: part.placement) } ?? []
            func hits(_ pins: [Contour], _ pegs: [Contour], body: [Contour], pads: [Contour]) -> Bool {
                pins.contains { pin in body.contains(where: pin.intersects) } || pegs.contains { peg in pads.contains(where: peg.intersects) }
            }
            for other in placed {
                if other.part.placement.side == part.placement.side {
                    if other.courtyard.intersects(courtyard) { issues.append(.partsOverlap(other.part.id, part.id)) }
                } else if hits(other.through, other.pegs, body: body, pads: pads) {
                    issues.append(.partOverPins(part.id, other.part.id))
                } else if hits(through, pegs, body: other.body, pads: other.pads) {
                    issues.append(.partOverPins(other.part.id, part.id))
                }
            }
            placed.append((part, courtyard, through, pegs, body, pads))
        }

        // Other parts' bodies in keep-out areas that don't allow parts. Less
        // overlap than this (mm²) is rounding: a part may touch the area.
        let slight = 0.001
        let areas = placedKeepouts().filter { $0.keepout.forbids(.footprints) }
        if !areas.isEmpty {
            for part in parts {
                guard let courtyard = courtyard(of: part) else { continue }
                var shape: PolygonSet?
                for area in areas where area.part != part.id && area.forbidsParts(on: part.placement.side, stackup: board.stackup) {
                    guard courtyard.intersects(area.outline) else { continue }
                    if shape == nil { shape = PolygonSet(courtyard, tolerance: .mm(0.01)) }
                    if shape!.intersection(PolygonSet(area.outline, tolerance: .mm(0.01))).area > slight {
                        issues.append(.partInKeepout(part.id, area.part))
                        break
                    }
                }
            }
        }
        return issues
    }

    /// The next free reference designator with `prefix`, e.g. "C4" when C1–C3
    /// are taken.
    public func nextReference(prefix: String) -> String {
        let used = Set(parts.compactMap { part -> Int? in
            guard part.reference.hasPrefix(prefix) else { return nil }
            return Int(part.reference.dropFirst(prefix.count))
        })
        var number = 1
        while used.contains(number) { number += 1 }
        return "\(prefix)\(number)"
    }
}

extension Contour {
    /// Whether `other` lies wholly within this shape. Touching the edge from
    /// inside counts, on every side alike; an edge of `other` that leaves
    /// and comes back (across a notch) doesn't, even with every corner in.
    public func encloses(_ other: Contour) -> Bool {
        let outer = flattened()
        let inner = other.flattened()
        func within(_ point: Point) -> Bool {
            contains(point) || distance(from: point) <= .nm(1_000)
        }
        for (p1, p2) in zip(inner, inner.dropFirst() + inner.prefix(1)) {
            guard within(p1), within(Point(x: (p1.x + p2.x) / 2, y: (p1.y + p2.y) / 2)) else { return false }
            for (q1, q2) in zip(outer, outer.dropFirst() + outer.prefix(1)) where segmentsCross(p1, p2, q1, q2) {
                return false
            }
        }
        return true
    }

    /// Whether two shapes share any area (touching edges count).
    public func intersects(_ other: Contour) -> Bool {
        let a = flattened()
        let b = other.flattened()
        guard let boundsA = Rect.bounding(a), let boundsB = Rect.bounding(b),
              boundsA.min.x <= boundsB.max.x, boundsB.min.x <= boundsA.max.x,
              boundsA.min.y <= boundsB.max.y, boundsB.min.y <= boundsA.max.y
        else { return false }

        if let first = b.first, contains(first) { return true }
        if let first = a.first, other.contains(first) { return true }
        for (p1, p2) in zip(a, a.dropFirst() + a.prefix(1)) {
            for (q1, q2) in zip(b, b.dropFirst() + b.prefix(1)) where segmentsIntersect(p1, p2, q1, q2) {
                return true
            }
        }
        return false
    }
}

/// Whether each segment passes from one side of the other to the other side:
/// a crossing, not a touch.
private func segmentsCross(_ p1: Point, _ p2: Point, _ q1: Point, _ q2: Point) -> Bool {
    func side(_ a: Point, _ b: Point, _ c: Point) -> Double {
        Double(b.x.nanometers - a.x.nanometers) * Double(c.y.nanometers - a.y.nanometers)
            - Double(b.y.nanometers - a.y.nanometers) * Double(c.x.nanometers - a.x.nanometers)
    }
    return side(p1, p2, q1) * side(p1, p2, q2) < 0 && side(q1, q2, p1) * side(q1, q2, p2) < 0
}

private func segmentsIntersect(_ p1: Point, _ p2: Point, _ q1: Point, _ q2: Point) -> Bool {
    func orientation(_ a: Point, _ b: Point, _ c: Point) -> Int {
        let value = Double(b.x.nanometers - a.x.nanometers) * Double(c.y.nanometers - a.y.nanometers)
            - Double(b.y.nanometers - a.y.nanometers) * Double(c.x.nanometers - a.x.nanometers)
        return value > 0 ? 1 : value < 0 ? -1 : 0
    }
    func onSegment(_ a: Point, _ b: Point, _ c: Point) -> Bool {
        min(a.x, b.x) <= c.x && c.x <= max(a.x, b.x) && min(a.y, b.y) <= c.y && c.y <= max(a.y, b.y)
    }
    let o1 = orientation(p1, p2, q1), o2 = orientation(p1, p2, q2)
    let o3 = orientation(q1, q2, p1), o4 = orientation(q1, q2, p2)
    if o1 != o2 && o3 != o4 { return true }
    if o1 == 0 && onSegment(p1, p2, q1) { return true }
    if o2 == 0 && onSegment(p1, p2, q2) { return true }
    if o3 == 0 && onSegment(q1, q2, p1) { return true }
    if o4 == 0 && onSegment(q1, q2, p2) { return true }
    return false
}
