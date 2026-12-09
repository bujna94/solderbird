/// Where the user put symbols on the schematic by hand. Everything else on
/// the schematic is generated from the design, so this is all that needs
/// saving for schematic edits to survive.
public struct SchematicLayout: Hashable, Sendable, Codable {
    public struct Placement: Hashable, Sendable, Codable {
        public var part: PCBCore.ID<Part>
        /// 1-based unit of a multi-unit symbol.
        public var unit: Int
        public var position: Point
        /// Counter-clockwise quarter turns, 0–3.
        public var quarterTurns: Int

        public init(part: PCBCore.ID<Part>, unit: Int = 1, position: Point, quarterTurns: Int = 0) {
            self.part = part
            self.unit = unit
            self.position = position
            self.quarterTurns = ((quarterTurns % 4) + 4) % 4
        }
    }

    public var placements: [Placement]

    public init(placements: [Placement] = []) {
        self.placements = placements
    }

    public func placement(of part: PCBCore.ID<Part>, unit: Int) -> Placement? {
        placements.first { $0.part == part && $0.unit == unit }
    }
}

extension DesignEdit {
    /// Pins a schematic symbol where the user put it.
    public static func placeSchematicSymbol(_ placement: SchematicLayout.Placement) -> DesignEdit {
        DesignEdit(name: "Move Symbol") { design in
            guard design.part(placement.part) != nil else { throw DesignEditError.partNotFound(placement.part) }
            design.schematicLayout.placements.removeAll { $0.part == placement.part && $0.unit == placement.unit }
            design.schematicLayout.placements.append(placement)
        }
    }

    /// Forgets every hand placement, so the whole schematic is laid out again.
    public static func resetSchematicLayout() -> DesignEdit {
        DesignEdit(name: "Tidy Up Schematic") { design in
            design.schematicLayout = SchematicLayout()
        }
    }
}
