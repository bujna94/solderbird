/// Finds a sensible first position for parts from rough hints, so a described
/// board appears with its parts already laid out, ready to be moved by hand.
public enum Arranger {
    public enum Anchor: Hashable, Sendable {
        case center, top, bottom, left, right, topLeft, topRight, bottomLeft, bottomRight
        /// No preference: near the center, but placed after the parts that
        /// asked for a place, so a small part can't take the spot a large one
        /// needed.
        case anywhere
        /// As close as possible to a specific point, e.g. the pin a
        /// decoupling capacitor serves.
        case point(Point)
    }

    public struct Item: Sendable {
        public var footprint: Footprint
        public var anchor: Anchor
        /// Push to the nearest edge and turn so the body faces outward.
        public var atEdge: Bool
        /// The turn of a part away from the edge, such as the one it has now
        /// when it's being moved.
        public var rotation: Angle
        /// The side to place it on.
        public var side: BoardSide
        /// Whether it may go on the other side when its own is full.
        public var mayFlip: Bool

        /// A part with an antenna keep-out (an RF module) always goes at an
        /// edge, its antenna area toward it.
        public init(footprint: Footprint, anchor: Anchor, atEdge: Bool = false, rotation: Angle = .zero, side: BoardSide = .top, mayFlip: Bool = false) {
            self.footprint = footprint
            self.anchor = anchor
            self.atEdge = atEdge || footprint.hasAntennaKeepout
            self.rotation = rotation
            self.side = side
            self.mayFlip = mayFlip
        }

        /// Where its plated holes come out on the far side, as placed with
        /// `turn`: through-hole pins take room there, the body doesn't.
        func throughPads(_ turn: Placement) -> [Rect] {
            Arranger.throughPads(of: footprint, placed: turn)
        }

        /// Whether it's an RF module with an antenna keep-out.
        var hasAntenna: Bool { footprint.hasAntennaKeepout }
    }

    /// Where the footprint's keep-out areas keep other parts out, placed with
    /// `placement`: on the part's own side, and on the far side (an antenna
    /// area covers both).
    public static func keepoutAreas(of footprint: Footprint, placed placement: Placement) -> (own: [Rect], far: [Rect]) {
        var own: [Rect] = [], far: [Rect] = []
        for keepout in footprint.keepouts where keepout.forbids(.footprints) && keepout.outline.count >= 3 {
            let shape = rectangles(of: keepout.contour(placedBy: placement))
            if keepout.layers.front { own += shape }
            if keepout.layers.back { far += shape }
        }
        return (own, far)
    }

    /// What the footprint puts on the far side of the board: its holes
    /// (plated or not) and any copper on the footprint's back, like a
    /// thermal pad's bottom copper.
    public static func throughPads(of footprint: Footprint, placed placement: Placement) -> [Rect] {
        footprint.pads
            .filter { $0.drill != nil || ($0.kind == .smd && $0.side == .bottom) }
            .map { $0.contour.transformed(by: placement).bounds }
    }

    /// Space kept between parts.
    static let spacing = Length.mm(1.5)
    static let step = Length.mm(1)
    /// Small parts (passives, SOT-23s) pack closer and are searched on a finer
    /// grid near their target, so a decoupling capacitor lands next to its pin.
    static let smallPartSize = Length.mm(4)
    static let smallSpacing = Length.mm(0.4)
    static let fineStep = Length.mm(0.25)
    static let fineRadius = Length.mm(10)

    /// Placements for `items`, in the same order, avoiding `occupied` areas
    /// (courtyards already on the top, and `occupiedBack` on the bottom) and
    /// each other. Items that don't fit anywhere wait in a column beside the
    /// board, where they can't short anything and the placement check flags
    /// them.
    public static func arrange(_ items: [Item], on board: Board, avoiding occupied: [Rect] = [], avoidingBack occupiedBack: [Rect] = []) -> [Placement] {
        search(items, on: board, avoiding: occupied, back: occupiedBack).map(\.placement)
    }

    /// Like `arrange`, saying for each item whether it found room on the
    /// board or waits beside it.
    public static func arrangement(_ items: [Item], on board: Board, avoiding occupied: [Rect] = [], avoidingBack occupiedBack: [Rect] = []) -> [(placement: Placement, fits: Bool)] {
        let first = search(items, on: board, avoiding: occupied, back: occupiedBack)
        guard first.contains(where: { !$0.fits }) else { return first }
        // A module in the middle can leave no edge deep enough for a
        // connector; with the edge parts down first it moves aside instead.
        let edgeFirst = search(items, on: board, avoiding: occupied, back: occupiedBack, edgeFirst: true)
        return edgeFirst.count(where: \.fits) > first.count(where: \.fits) ? edgeFirst : first
    }

    /// The areas `parts` take on each side, for `arrange`: the courtyard on
    /// the part's own side, its plated holes on the other, and its keep-out
    /// areas that don't allow parts on the sides they cover.
    public static func obstacles(of parts: [Part], in design: Design) -> (top: [Rect], back: [Rect]) {
        var top: [Rect] = [], back: [Rect] = []
        for part in parts {
            guard let footprint = design.footprint(of: part), let courtyard = design.courtyard(of: part) else { continue }
            let shape = rectangles(of: courtyard)
            let holes = throughPads(of: footprint, placed: part.placement)
            let areas = keepoutAreas(of: footprint, placed: part.placement)
            if part.placement.side == .top {
                top += shape + areas.own
                back += holes + areas.far
            } else {
                back += shape + areas.own
                top += holes + areas.far
            }
        }
        return (top, back)
    }

    /// Whether a shape (as from `rectangles(of:)`) overlaps any of `occupied`.
    public static func overlaps(_ shape: [Rect], _ occupied: [Rect]) -> Bool {
        shape.contains { mine in occupied.contains { overlaps(mine, $0) } }
    }

    /// Where `item` fits without overlapping `occupied` or the board's holes
    /// and cutouts, or nil when there's no room.
    public static func fit(_ item: Item, on board: Board, avoiding occupied: [Rect] = []) -> Placement? {
        let result = search([item], on: board, avoiding: occupied, back: [])[0]
        return result.fits ? result.placement : nil
    }

    private static func search(_ items: [Item], on board: Board, avoiding occupied: [Rect], back occupiedBack: [Rect], edgeFirst: Bool = false) -> [(placement: Placement, fits: Bool)] {
        let bounds = board.bounds
        let inset = board.rules.edgeClearance + .mm(0.5)
        let usable = Rect(
            Point(x: bounds.min.x + inset, y: bounds.min.y + inset),
            Point(x: bounds.max.x - inset, y: bounds.max.y - inset)
        )
        let contour = board.outline.contour
        let keepouts = board.holes.map { hole -> Rect in
            let radius = hole.keepoutDiameter / 2
            return Rect(hole.position - Point(x: radius, y: radius), hole.position + Point(x: radius, y: radius))
        } + board.cutouts.map(\.bounds)

        var taken: [BoardSide: [Rect]] = [.top: occupied, .bottom: occupiedBack]
        // The waiting column for parts that don't fit, right of the board.
        var waitingTop = bounds.max.y
        var results = [(placement: Placement, fits: Bool)?](repeating: nil, count: items.count)
        // Center-anchored parts claim space first, then parts with a side,
        // then parts with no preference, and parts tied to a point (support
        // parts) last; larger parts before smaller ones.
        func priority(_ anchor: Anchor) -> Int {
            switch anchor {
            case .center: 0
            case .anywhere: 2
            case .point: 3
            default: 1
            }
        }
        // Large parts go first whatever their hint: a small regulator asked
        // for the middle mustn't take the spot a big module needs.
        func isLarge(_ item: Item) -> Bool { area(item.footprint) >= 300 }
        let order = items.indices.sorted { a, b in
            if edgeFirst, items[a].atEdge != items[b].atEdge { return items[a].atEdge }
            let (la, lb) = (isLarge(items[a]), isLarge(items[b]))
            if la != lb { return la }
            let (pa, pb) = (priority(items[a].anchor), priority(items[b].anchor))
            if pa != pb { return pa < pb }
            return area(items[a].footprint) > area(items[b].footprint)
        }

        for index in order {
            let item = items[index]
            // Where to try, in order. An edge part tries its own edge, then the
            // neighbouring edges, then the opposite one (turned to face out at
            // each), and only then moves inward; anything else has one try.
            struct Attempt {
                var rotation: Angle
                var local: Rect
                /// The courtyard as rectangles, around the part's origin.
                var shape: [Rect]
                /// Its plated holes, which take room on the other side.
                var holes: [Rect]
                /// Its keep-out areas that keep other parts out, on its own
                /// side and the far side.
                var areas: (own: [Rect], far: [Rect])
                var target: Point
                /// The edge to slide along, or nil to search all around.
                var edge: Anchor?
                var side: BoardSide
            }
            func attempt(at edge: Anchor?, from anchor: Anchor, side: BoardSide) -> Attempt {
                let rotation = item.atEdge ? edgeRotation(for: item.footprint, edge: edge ?? self.edge(for: anchor), side: side) : item.rotation
                let turn = Placement(rotation: rotation, side: side)
                let outline = item.footprint.outline.transformed(by: turn)
                let local = outline.bounds
                let shape = rectangles(of: outline)
                var target = anchorPoint(anchor, in: usable)
                if item.atEdge {
                    // The body sits at the edge, but copper keeps the edge clearance.
                    let copper = item.footprint.pads.filter(\.kind.hasCopper)
                        .map { $0.contour.transformed(by: turn).bounds }
                        .reduce(nil as Rect?) { $0?.union($1) ?? $1 }
                    target = edgePoint(target, edge: edge ?? self.edge(for: anchor), local: local, copper: copper, bounds: bounds, clearance: board.rules.edgeClearance + .mm(0.05))
                }
                return Attempt(rotation: rotation, local: local, shape: shape, holes: item.throughPads(turn), areas: keepoutAreas(of: item.footprint, placed: turn), target: target, edge: edge, side: side)
            }
            func attempts(onSide side: BoardSide) -> [Attempt] {
                guard item.atEdge else { return [attempt(at: nil, from: item.anchor, side: side)] }
                // An RF module, or a part kept near a point, goes to the
                // nearest edge.
                let nearPoint = if case .point = item.anchor { true } else { false }
                let own = item.hasAntenna || nearPoint ? antennaEdge(for: item.anchor, in: usable) : edge(for: item.anchor)
                let others: [Anchor] = switch own {
                case .top: [.left, .right, .bottom]
                case .left: [.top, .bottom, .right]
                case .right: [.top, .bottom, .left]
                default: [.left, .right, .top]
                }
                let edges = [attempt(at: own, from: item.anchor, side: side)] + others.map { attempt(at: $0, from: $0, side: side) }
                // An antenna away from the edge doesn't work well: a module
                // that finds no edge waits beside the board (and a planned
                // board grows) rather than going inward.
                return item.hasAntenna ? edges : edges + [attempt(at: nil, from: item.anchor, side: side)]
            }
            // The other side only once every spot on its own side is taken.
            let otherSide: BoardSide = item.side == .top ? .bottom : .top
            let attempts = attempts(onSide: item.side) + (item.mayFlip ? attempts(onSide: otherSide) : [])

            let size = attempts[0].local
            let small = size.width <= smallPartSize && size.height <= smallPartSize
            let gap = small ? smallSpacing : spacing

            /// The rectangles the part would cover at `position`, if they fit.
            func fits(_ position: Point, _ attempt: Attempt) -> [Rect]? {
                let rect = Rect(position + attempt.local.min, position + attempt.local.max)
                let limits = item.atEdge ? Rect(bounds.min + Point.mm(0.05, 0.05), bounds.max - Point.mm(0.05, 0.05)) : usable
                guard limits.contains(rect.min), limits.contains(rect.max) else { return nil }
                guard [rect.min, rect.max, Point(x: rect.min.x, y: rect.max.y), Point(x: rect.max.x, y: rect.min.y)].allSatisfy(contour.contains) else { return nil }
                let pieces = attempt.shape.map { Rect(position + $0.min, position + $0.max) }
                for piece in pieces {
                    let padded = Rect(piece.min - Point(x: gap, y: gap), piece.max + Point(x: gap, y: gap))
                    if keepouts.contains(where: { overlaps($0, piece) }) || taken[attempt.side, default: []].contains(where: { overlaps($0, padded) }) { return nil }
                }
                // Through-hole pins need the far side clear where they come out.
                let far = taken[attempt.side == .top ? .bottom : .top, default: []]
                for hole in attempt.holes {
                    let piece = Rect(position + hole.min - Point(x: smallSpacing, y: smallSpacing), position + hole.max + Point(x: smallSpacing, y: smallSpacing))
                    if far.contains(where: { overlaps($0, piece) }) { return nil }
                }
                // Its keep-out areas must be free of parts already placed.
                for area in attempt.areas.own where taken[attempt.side, default: []].contains(where: { overlaps($0, Rect(position + area.min, position + area.max)) }) {
                    return nil
                }
                for area in attempt.areas.far where far.contains(where: { overlaps($0, Rect(position + area.min, position + area.max)) }) {
                    return nil
                }
                return pieces
            }

            var placed: (point: Point, pieces: [Rect], attempt: Attempt)?
            let maxRing = Int(max(bounds.width, bounds.height) / step) + 1
            // Small parts look closely around their target first.
            let passes: [(stride: Length, rings: Int)] = small
                ? [(fineStep, Int(fineRadius / fineStep)), (step, maxRing)]
                : [(step, maxRing)]
            search: for try_ in attempts {
                for (stride, rings) in passes {
                    for ring in 0...rings {
                        for offset in ringOffsets(ring) {
                            var candidate = Point(x: try_.target.x + stride * offset.0, y: try_.target.y + stride * offset.1)
                            switch try_.edge {
                            case .top?, .bottom?: candidate.y = try_.target.y
                            case .left?, .right?: candidate.x = try_.target.x
                            default: break
                            }
                            if let pieces = fits(candidate, try_) {
                                placed = (candidate, pieces, try_)
                                break search
                            }
                        }
                    }
                }
            }
            let rotation = placed?.attempt.rotation ?? attempts[0].rotation
            let target = attempts[0].target
            var position = placed?.point ?? target
            if placed == nil {
                let local = attempts[0].local
                position = Point(x: bounds.max.x + .mm(4) - local.min.x, y: waitingTop - local.max.y)
                waitingTop = waitingTop - local.height - .mm(2)
            }
            let side = placed?.attempt.side ?? item.side
            let pieces = placed?.pieces ?? attempts[0].shape.map { Rect(position + $0.min, position + $0.max) }
            taken[side, default: []] += pieces
            let chosen = placed?.attempt ?? attempts[0]
            let holes = chosen.holes.map { Rect(position + $0.min, position + $0.max) }
            taken[side == .top ? .bottom : .top, default: []] += holes
            // Its keep-out areas stay free of the parts placed after it.
            taken[side, default: []] += chosen.areas.own.map { Rect(position + $0.min, position + $0.max) }
            taken[side == .top ? .bottom : .top, default: []] += chosen.areas.far.map { Rect(position + $0.min, position + $0.max) }
            results[index] = (Placement(position: position, rotation: rotation, side: side), placed != nil)
        }
        return results.map { $0 ?? (Placement(), false) }
    }

    /// A shape as axis-aligned rectangles: a rectilinear outline (like a
    /// module whose antenna keep-out is wider than its body) splits into
    /// slabs, so parts can use the room its bounding box would waste; any
    /// other shape is its bounding box.
    public static func rectangles(of contour: Contour) -> [Rect] {
        let points = contour.flattened(tolerance: .mm(0.05))
        guard points.count >= 4 else { return [contour.bounds] }
        let edges = zip(points, points.dropFirst() + [points[0]]).filter { $0 != $1 }
        guard edges.allSatisfy({ $0.0.x == $0.1.x || $0.0.y == $0.1.y }) else { return [contour.bounds] }
        let ys = Set(points.map(\.y)).sorted()
        var result: [Rect] = []
        for (low, high) in zip(ys, ys.dropFirst()) {
            let middle = Length.nm((low.nanometers + high.nanometers) / 2)
            let xs = edges.filter { $0.0.x == $0.1.x && min($0.0.y, $0.1.y) < middle && max($0.0.y, $0.1.y) > middle }
                .map(\.0.x).sorted()
            for pair in stride(from: 0, to: xs.count - 1, by: 2) {
                result.append(Rect(Point(x: xs[pair], y: low), Point(x: xs[pair + 1], y: high)))
            }
        }
        return result.isEmpty ? [contour.bounds] : result
    }

    private static func area(_ footprint: Footprint) -> Double {
        let bounds = footprint.outline.bounds
        return bounds.width.millimeters * bounds.height.millimeters
    }

    static func overlaps(_ a: Rect, _ b: Rect) -> Bool {
        a.min.x < b.max.x && b.min.x < a.max.x && a.min.y < b.max.y && b.min.y < a.max.y
    }

    /// Grid offsets on the square ring at distance `ring`, nearest first.
    private static func ringOffsets(_ ring: Int) -> [(Int, Int)] {
        guard ring > 0 else { return [(0, 0)] }
        var offsets: [(Int, Int)] = []
        for x in -ring...ring {
            offsets.append((x, ring))
            offsets.append((x, -ring))
        }
        for y in (-ring + 1)..<ring {
            offsets.append((ring, y))
            offsets.append((-ring, y))
        }
        return offsets.sorted { abs($0.0) + abs($0.1) < abs($1.0) + abs($1.1) }
    }

    private static func anchorPoint(_ anchor: Anchor, in rect: Rect) -> Point {
        let center = rect.center
        let quarterX = rect.width / 4, quarterY = rect.height / 4
        return switch anchor {
        case .center, .anywhere: center
        case .top: Point(x: center.x, y: rect.max.y - quarterY / 2)
        case .bottom: Point(x: center.x, y: rect.min.y + quarterY / 2)
        case .left: Point(x: rect.min.x + quarterX / 2, y: center.y)
        case .right: Point(x: rect.max.x - quarterX / 2, y: center.y)
        case .topLeft: Point(x: rect.min.x + quarterX / 2, y: rect.max.y - quarterY / 2)
        case .topRight: Point(x: rect.max.x - quarterX / 2, y: rect.max.y - quarterY / 2)
        case .bottomLeft: Point(x: rect.min.x + quarterX / 2, y: rect.min.y + quarterY / 2)
        case .bottomRight: Point(x: rect.max.x - quarterX / 2, y: rect.min.y + quarterY / 2)
        case .point(let point): point
        }
    }

    /// The edge an edge-mounted part goes to: the one its anchor names, or the
    /// bottom.
    private static func edge(for anchor: Anchor) -> Anchor {
        switch anchor {
        case .top, .topLeft, .topRight: .top
        case .left: .left
        case .right: .right
        default: .bottom
        }
    }

    /// The edge an RF module goes to: the one its anchor names, the one
    /// nearest a point it's anchored to, or the top (the usual place, as
    /// Espressif's layouts have it).
    private static func antennaEdge(for anchor: Anchor, in usable: Rect) -> Anchor {
        switch anchor {
        case .top, .topLeft, .topRight: return .top
        case .bottom, .bottomLeft, .bottomRight: return .bottom
        case .left: return .left
        case .right: return .right
        case .center, .anywhere: return .top
        case .point(let point):
            let distances: [(Length, Anchor)] = [
                (usable.max.y - point.y, .top),
                (point.y - usable.min.y, .bottom),
                (point.x - usable.min.x, .left),
                (usable.max.x - point.x, .right),
            ]
            return distances.min { $0.0 < $1.0 }!.1
        }
    }

    /// Where an edge part's body meets the edge, moved inward if its copper
    /// would otherwise come closer to the edge than `clearance`.
    private static func edgePoint(_ point: Point, edge: Anchor, local: Rect, copper: Rect?, bounds: Rect, clearance: Length) -> Point {
        let gap = Length.mm(0.05)
        let copper = copper ?? local
        return switch edge {
        case .top: Point(x: point.x, y: min(bounds.max.y - gap - local.max.y, bounds.max.y - clearance - copper.max.y))
        case .left: Point(x: max(bounds.min.x + gap - local.min.x, bounds.min.x + clearance - copper.min.x), y: point.y)
        case .right: Point(x: min(bounds.max.x - gap - local.max.x, bounds.max.x - clearance - copper.max.x), y: point.y)
        default: Point(x: point.x, y: max(bounds.min.y + gap - local.min.y, bounds.min.y + clearance - copper.min.y))
        }
    }

    /// Turns a connector so its body faces `edge`. The body side is where the
    /// courtyard reaches furthest beyond the pads: a USB socket's mouth, a
    /// barrel jack's opening; a screw terminal's wire entries are known by
    /// its library (`facing`). An RF module faces its antenna keep-out to
    /// the edge. On the bottom the part is mirrored first.
    static func edgeRotation(for footprint: Footprint, edge: Anchor, side: BoardSide = .top) -> Angle {
        guard !footprint.pads.isEmpty else { return .zero }
        let facing = facing(of: footprint, side: side)
        let wanted: Double = switch edge {
        case .right: 0
        case .top: 90
        case .left: 180
        default: 270
        }
        return Angle.degrees(wanted - facing).normalized
    }

    /// The way `footprint` faces, as an angle (0° is +x, 90° +y) in its own
    /// coordinates, mirrored first on the bottom: where a plug or wire goes
    /// in, or an RF module's antenna points.
    static func facing(of footprint: Footprint, side: BoardSide = .top) -> Double {
        guard !footprint.pads.isEmpty else { return 0 }
        let count = Int64(footprint.pads.count)
        let mirror = Placement(side: side)
        let centroid = mirror.apply(to: Point(
            x: .nm(footprint.pads.map(\.position.x.nanometers).reduce(0, +) / count),
            y: .nm(footprint.pads.map(\.position.y.nanometers).reduce(0, +) / count)
        ))
        func angle(of direction: Point) -> Double {
            let point = mirror.apply(to: direction)
            let (dx, dy) = (point.x.millimeters, point.y.millimeters)
            return abs(dx) >= abs(dy) ? (dx >= 0 ? 0 : 180) : (dy >= 0 ? 90 : 270)
        }
        if let antenna = footprint.keepouts.first(where: \.isAntenna), let area = Rect.bounding(antenna.outline.map(mirror.apply(to:))) {
            let dx = (area.center.x - centroid.x).millimeters, dy = (area.center.y - centroid.y).millimeters
            return abs(dx) >= abs(dy) ? (dx >= 0 ? 0 : 180) : (dy >= 0 ? 90 : 270)
        }
        // A screw terminal sits almost centred on its pins, so its reach
        // says little. KiCad draws horizontal ones with the wire entries
        // toward the bottom of the footprint (its +y, our -y).
        if footprint.isHorizontalTerminalBlock { return angle(of: .mm(0, -1)) }
        let bounds = footprint.outline.transformed(by: mirror).bounds
        // Reach in each direction, as the angle that direction points at.
        let reaches: [(Length, Double)] = [
            (bounds.max.x - centroid.x, 0),
            (bounds.max.y - centroid.y, 90),
            (centroid.x - bounds.min.x, 180),
            (centroid.y - bounds.min.y, 270),
        ]
        return reaches.max { $0.0 < $1.0 }!.1
    }
}
