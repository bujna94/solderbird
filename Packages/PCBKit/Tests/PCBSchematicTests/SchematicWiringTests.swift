import Foundation
import Testing
import PCBCore
import PCBLibrary
@testable import PCBSchematic

struct SchematicWiringTests {
    /// Parts with no connections still get symbols, and each drawn pin can
    /// be found at its wire end, so the user can wire them in the schematic.
    @Test func unconnectedPartsCanBeWiredPinToPin() throws {
        var design = Design(board: .rectangular(width: .mm(60), height: .mm(40)))
        for (id, x) in [("led-0603", 20.0), ("r-0603", 40)] {
            try DesignEdit.place(try #require(PartLibrary.builtIn.part(id: id)), at: Placement(position: .mm(x, 20))).apply(to: &design)
        }
        let sheet = try #require(SchematicGenerator.generate(for: design).sheets.first)
        #expect(sheet.symbols.count == 2)

        var ends: [(PinReference, Point)] = []
        for placed in sheet.symbols {
            let part = try #require(design.part(placed.part))
            for pin in SchematicSymbols.symbol(for: part, in: design).pins where !pin.hidden {
                ends.append((PinReference(part: part.id, pad: pin.number), placed.apply(to: pin.position)))
            }
        }
        for (pin, end) in ends {
            let found = try #require(sheet.pin(at: end + .mm(0.3, 0.2), reach: .mm(1.2), design: design))
            #expect(found.pin == pin)
        }
        #expect(sheet.pin(at: .mm(-50, -50), reach: .mm(1.2), design: design) == nil)

        try DesignEdit.connect(ends[0].0, ends[2].0).apply(to: &design)
        #expect(design.nets.count == 1)
    }
}
