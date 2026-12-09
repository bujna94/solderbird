/// A distance the user set, Fusion style, between a feature of a part (an
/// edge or its center) and a reference: an edge or the center of the board, a
/// mounting hole, or a feature of another part.
///
/// A dimension drives its part both ways: changing the value moves the part,
/// moving the reference (resizing the board, moving the other part) moves the
/// part along, and moving the part by hand changes the value.
public struct PlacementDimension: Identifiable, Hashable, Sendable, Codable {
    public enum Axis: String, Hashable, Sendable, Codable {
        /// Measured left to right.
        case x
        /// Measured bottom to top.
        case y
    }

    /// Which side of a part or the board along the axis: left, center or
    /// right for `x`; bottom, center or top for `y`.
    public enum Anchor: String, Hashable, Sendable, Codable {
        case min, center, max
    }

    public enum Reference: Hashable, Sendable, Codable {
        case board(Anchor)
        case hole(ID<MountingHole>)
        case part(ID<Part>, Anchor)
    }

    public var id: ID<PlacementDimension>
    public var axis: Axis
    /// The part this dimension positions.
    public var part: ID<Part>
    public var anchor: Anchor
    public var reference: Reference
    /// The part's feature minus the reference, along the axis. Negative when
    /// the part is left of (or below) the reference.
    public var offset: Length

    public init(id: ID<PlacementDimension> = ID(), axis: Axis, part: ID<Part>, anchor: Anchor, reference: Reference, offset: Length = .zero) {
        self.id = id
        self.axis = axis
        self.part = part
        self.anchor = anchor
        self.reference = reference
        self.offset = offset
    }
}

extension Design {
    /// Where an anchor of `rect` lies along `axis`.
    public static func coordinate(_ anchor: PlacementDimension.Anchor, of rect: Rect, along axis: PlacementDimension.Axis) -> Length {
        let (low, high) = axis == .x ? (rect.min.x, rect.max.x) : (rect.min.y, rect.max.y)
        return switch anchor {
        case .min: low
        case .max: high
        case .center: .nm((low.nanometers + high.nanometers) / 2)
        }
    }

    /// The extent a part's dimension features are measured on: its courtyard.
    public func dimensionBounds(of part: ID<Part>) -> Rect? {
        self.part(part).flatMap { courtyard(of: $0)?.bounds }
    }

    /// Where the reference lies along `axis`, or nil if it's gone.
    public func coordinate(of reference: PlacementDimension.Reference, along axis: PlacementDimension.Axis) -> Length? {
        switch reference {
        case .board(let anchor):
            return Self.coordinate(anchor, of: board.bounds, along: axis)
        case .hole(let id):
            guard let hole = board.holes.first(where: { $0.id == id }) else { return nil }
            return axis == .x ? hole.position.x : hole.position.y
        case .part(let id, let anchor):
            return dimensionBounds(of: id).map { Self.coordinate(anchor, of: $0, along: axis) }
        }
    }

    /// The part feature minus the reference as the board stands now.
    public func measure(_ dimension: PlacementDimension) -> Length? {
        guard let bounds = dimensionBounds(of: dimension.part),
              let reference = coordinate(of: dimension.reference, along: dimension.axis)
        else { return nil }
        return Self.coordinate(dimension.anchor, of: bounds, along: dimension.axis) - reference
    }

    /// Whether the board matches the dimension (it may not when its part is
    /// locked and the reference moved).
    public func isSatisfied(_ dimension: PlacementDimension) -> Bool {
        guard let measured = measure(dimension) else { return false }
        return abs(measured.nanometers - dimension.offset.nanometers) <= 1_000
    }

    /// Brings dimensions and parts back in step after an edit: parts whose
    /// reference moved follow it, then dimensions of parts the edit moved take
    /// their new distance. Dimensions whose part or reference is gone are
    /// removed.
    ///
    /// Only a change of position counts as the user moving a part; rotating or
    /// flipping it keeps the distance and moves it back into place.
    mutating func maintainDimensions(previous: Design) {
        guard !dimensions.isEmpty else { return }
        let current = self
        dimensions.removeAll { dimension in
            guard current.part(dimension.part) != nil else { return true }
            return current.coordinate(of: dimension.reference, along: dimension.axis) == nil
        }

        let before = Dictionary(previous.parts.map { ($0.id, $0.placement.position) }, uniquingKeysWith: { first, _ in first })
        let moved = Set(parts.filter { before[$0.id] != $0.placement.position }.map(\.id))

        // Followers can be others' references; dimensions can't form loops
        // (`addDimension` refuses them), so this settles within one round per
        // link.
        for _ in 0...dimensions.count {
            var changed = false
            for dimension in dimensions where !moved.contains(dimension.part) {
                guard let measured = measure(dimension), !isSatisfied(dimension),
                      let index = parts.firstIndex(where: { $0.id == dimension.part }), !parts[index].locked
                else { continue }
                let delta = dimension.offset - measured
                parts[index].placement.position = parts[index].placement.position + (dimension.axis == .x ? Point(x: delta, y: .zero) : Point(x: .zero, y: delta))
                changed = true
            }
            if !changed { break }
        }

        // Last, so a moved part's new distance is to where its reference ended up.
        for index in dimensions.indices where moved.contains(dimensions[index].part) {
            if let measured = measure(dimensions[index]) { dimensions[index].offset = measured }
        }
    }

    /// Whether positioning `part` from `reference` along `axis` would close a
    /// loop: the reference part already depends on `part` along that axis.
    /// The axes move independently, so only the same axis matters.
    func dimensionLoop(part: ID<Part>, reference: PlacementDimension.Reference, replacing axis: PlacementDimension.Axis) -> Bool {
        guard case .part(let first, _) = reference else { return false }
        var visited: Set<ID<Part>> = []
        let others = dimensions.filter { $0.axis == axis && $0.part != part }
        var frontier = [first]
        while let current = frontier.popLast() {
            if current == part { return true }
            guard visited.insert(current).inserted else { continue }
            for dimension in others where dimension.part == current {
                if case .part(let referencePart, _) = dimension.reference { frontier.append(referencePart) }
            }
        }
        return false
    }
}

extension DesignEdit {
    /// Adds a dimension and moves its part to `offset` from the reference.
    /// A part has at most one dimension per axis; a new one replaces the old.
    public static func addDimension(_ dimension: PlacementDimension, offset: Length) -> DesignEdit {
        DesignEdit(name: "Add Dimension") { design in
            if design.dimensionLoop(part: dimension.part, reference: dimension.reference, replacing: dimension.axis) {
                throw DesignEditError.invalidValue("That part is already positioned from this one, so they'd depend on each other. Measure from the board instead.")
            }
            design.dimensions.removeAll { $0.part == dimension.part && $0.axis == dimension.axis }
            var dimension = dimension
            dimension.offset = offset
            try design.place(dimension)
            design.dimensions.append(dimension)
        }
    }

    /// Changes a dimension's distance, moving its part.
    public static func setDimension(_ id: ID<PlacementDimension>, offset: Length) -> DesignEdit {
        DesignEdit(name: "Change Dimension") { design in
            guard let index = design.dimensions.firstIndex(where: { $0.id == id }) else {
                throw DesignEditError.invalidValue("The dimension no longer exists.")
            }
            design.dimensions[index].offset = offset
            try design.place(design.dimensions[index])
        }
    }

    public static func removeDimensions(_ ids: Set<ID<PlacementDimension>>) -> DesignEdit {
        DesignEdit(name: ids.count == 1 ? "Delete Dimension" : "Delete Dimensions") { design in
            design.dimensions.removeAll { ids.contains($0.id) }
        }
    }
}

extension Design {
    /// Moves the dimension's part so the board matches it.
    fileprivate mutating func place(_ dimension: PlacementDimension) throws {
        guard let index = parts.firstIndex(where: { $0.id == dimension.part }) else {
            throw DesignEditError.partNotFound(dimension.part)
        }
        guard let measured = measure(dimension) else {
            throw DesignEditError.invalidValue("The dimension's reference no longer exists.")
        }
        let delta = dimension.offset - measured
        guard delta != .zero else { return }
        guard !parts[index].locked else { throw DesignEditError.partLocked(dimension.part) }
        parts[index].placement.position = parts[index].placement.position + (dimension.axis == .x ? Point(x: delta, y: .zero) : Point(x: .zero, y: delta))
    }
}
