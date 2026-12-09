import Foundation
import Testing
@testable import PCBCore

/// Values typed into a dimension, as the web editor's Dimension tool sends them.
struct DimensionValueTests {
    func board() throws -> (Design, ID<Part>) {
        var design = Design(board: .rectangular(width: .mm(100), height: .mm(80)))
        try DesignEdit.place(testLibraryPart(), at: Placement(position: .mm(50, 40))).apply(to: &design)
        return (design, design.parts[0].id)
    }

    @Test func readsTypedMillimeters() {
        #expect(PlacementDimension.millimeters(typed: "12.5") == 12.5)
        #expect(PlacementDimension.millimeters(typed: " 12,5 mm") == 12.5)
        #expect(PlacementDimension.millimeters(typed: "-3MM") == -3)
        #expect(PlacementDimension.millimeters(typed: "twelve") == nil)
        #expect(PlacementDimension.format(12.5) == "12.5")
        #expect(PlacementDimension.format(12) == "12")
        #expect(PlacementDimension.format(12.345) == "12.35" || PlacementDimension.format(12.345) == "12.34")
    }

    @Test func aTypedDistanceKeepsThePartOnItsSide() throws {
        var (design, id) = try board()
        // Right edge measured from the board's right edge: the part is left
        // of it, so 10 means 10 mm in from that edge.
        let dimension = PlacementDimension(axis: .x, part: id, anchor: .max, reference: .board(.max))
        try design.dimensionEdit(for: .part(dimension, editing: nil), typed: "10").apply(to: &design)
        #expect(abs(design.dimensionBounds(of: id)!.max.x.millimeters - 90) < 1e-6)
        #expect(design.dimensions[0].offset == .mm(-10))

        // Edited: still on the same side; a minus sign crosses over.
        try design.dimensionEdit(for: .part(design.dimensions[0], editing: design.dimensions[0].id), typed: "4,5").apply(to: &design)
        #expect(abs(design.dimensionBounds(of: id)!.max.x.millimeters - 95.5) < 1e-6)
        #expect(design.dimensions.count == 1)
    }

    @Test func theBoardSizeIsTypedToo() throws {
        var (design, _) = try board()
        try design.dimensionEdit(for: .board(.x), typed: "120 mm").apply(to: &design)
        #expect(design.board.bounds.width == .mm(120) && design.board.bounds.height == .mm(80))
        #expect(throws: DesignEditError.self) { try design.dimensionEdit(for: .board(.y), typed: "0.5") }
        #expect(throws: DesignEditError.self) { try design.dimensionEdit(for: .part(PlacementDimension(axis: .x, part: design.parts[0].id, anchor: .min, reference: .board(.min)), editing: nil), typed: "far") }
    }

    @Test func returnOnTheShownValueMovesNothing() throws {
        var (design, id) = try board()
        var dimension = PlacementDimension(axis: .y, part: id, anchor: .min, reference: .board(.min))
        dimension.offset = design.measure(dimension)!
        let before = design.part(id)!.placement
        try Design.dimensionEditKeepingValue(for: .part(dimension, editing: nil))!.apply(to: &design)
        #expect(design.part(id)!.placement == before)
        #expect(design.dimensions.count == 1)
        #expect(Design.dimensionEditKeepingValue(for: .part(design.dimensions[0], editing: design.dimensions[0].id)) == nil)
        #expect(Design.dimensionEditKeepingValue(for: .board(.x)) == nil)
    }
}
