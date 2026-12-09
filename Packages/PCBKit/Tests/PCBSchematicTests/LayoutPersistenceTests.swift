import Foundation
import PCBCore
import Testing
@testable import PCBSchematic

struct LayoutPersistenceTests {
    @Test func handPlacementsInTheDesignSurviveRegeneration() throws {
        let design = try TestDesigns.esp32()
        let free = SchematicGenerator.generate(for: design)
        let part = try #require(design.parts.first { $0.reference == "C5" })
        let location = try #require(free.location(of: part.id, unit: 1))
        let original = free.sheets[location.sheet].symbols[location.symbol].position

        var moved = design
        let target = Schematic.snap(original + Point.mm(-40, -30))
        try DesignEdit.placeSchematicSymbol(SchematicLayout.Placement(part: part.id, position: target, quarterTurns: 1)).apply(to: &moved)

        let schematic = SchematicGenerator.generate(for: moved)
        let placed = try #require(schematic.location(of: part.id, unit: 1).map { schematic.sheets[$0.sheet].symbols[$0.symbol] })
        #expect(placed.position == target)
        #expect(placed.rotation == .r90)
        #expect(placed.userPlaced)
        // Still a complete, correct drawing of the netlist.
        #expect(ConnectivityVerifier.problems(schematic, moved).isEmpty)
        // Deterministic.
        #expect(SchematicGenerator.generate(for: moved) == schematic)
    }
}
