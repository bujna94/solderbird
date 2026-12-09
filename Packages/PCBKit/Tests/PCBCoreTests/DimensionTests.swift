import Foundation
import Testing
@testable import PCBCore

struct DimensionTests {
    /// A 100 × 80 board with one 3 × 2 mm part (courtyard) at (50, 40).
    func board() throws -> (Design, ID<Part>) {
        var design = Design(board: .rectangular(width: .mm(100), height: .mm(80)))
        try DesignEdit.place(testLibraryPart(), at: Placement(position: .mm(50, 40))).apply(to: &design)
        return (design, design.parts[0].id)
    }

    func left(of id: ID<Part>, in design: Design) -> Double {
        design.dimensionBounds(of: id)!.min.x.millimeters
    }

    @Test func settingAValueMovesThePart() throws {
        var (design, id) = try board()
        // Left edge of the part 12.5 mm from the board's left edge.
        try DesignEdit.addDimension(PlacementDimension(axis: .x, part: id, anchor: .min, reference: .board(.min)), offset: .mm(12.5)).apply(to: &design)
        #expect(abs(left(of: id, in: design) - 12.5) < 1e-6)

        try DesignEdit.setDimension(design.dimensions[0].id, offset: .mm(20)).apply(to: &design)
        #expect(abs(left(of: id, in: design) - 20) < 1e-6)
        #expect(design.isSatisfied(design.dimensions[0]))
    }

    @Test func partsFollowTheBoardEdgeTheyAreDimensionedTo() throws {
        var (design, id) = try board()
        // Right edge 5 mm in from the board's right edge.
        try DesignEdit.addDimension(PlacementDimension(axis: .x, part: id, anchor: .max, reference: .board(.max)), offset: .mm(-5)).apply(to: &design)
        try DesignEdit.setOutline(.rectangle(width: .mm(120), height: .mm(80), cornerRadius: .zero)).apply(to: &design)
        #expect(abs(design.dimensionBounds(of: id)!.max.x.millimeters - 115) < 1e-6)
    }

    @Test func draggingTheLowerLeftCornerKeepsEverythingWhereItIs() throws {
        var (design, id) = try board()
        try DesignEdit.place(testLibraryPart(), at: Placement(position: .mm(70, 40))).apply(to: &design)
        let follower = design.parts[1].id
        // The second part's left edge 8 mm from the board's left edge.
        try DesignEdit.addDimension(PlacementDimension(axis: .x, part: follower, anchor: .min, reference: .board(.min)), offset: .mm(8)).apply(to: &design)
        try DesignEdit.addMountingHoles([MountingHole(position: .mm(5, 5), diameter: .mm(3)), MountingHole(position: .mm(95, 75), diameter: .mm(3))]).apply(to: &design)
        design.tracks = [Track(net: nil, layer: .top, start: .mm(10, 10), end: .mm(20, 10), width: .mm(0.25))]
        design.vias = [Via(net: nil, position: .mm(30, 30), drill: .mm(0.3), diameter: .mm(0.6), span: CopperLayer(index: 0)...CopperLayer(index: 1))]
        design.zones = [Zone(net: nil, layer: .bottom(of: design.board.stackup), outline: design.board.outline.contour)]
        let before = design.part(id)!.placement.position

        // Out 10 mm to the left and 6 mm down.
        try DesignEdit.resizeBoard(to: Rect(.mm(-10, -6), .mm(100, 80))).apply(to: &design)

        #expect(design.board.bounds.width == .mm(110) && design.board.bounds.height == .mm(86))
        #expect(design.part(id)!.placement.position == before + .mm(10, 6))
        #expect(design.tracks[0].start == .mm(20, 16) && design.vias[0].position == .mm(40, 36))
        // The corner hole went with its corner; the far one stayed put.
        #expect(design.board.holes.map(\.position) == [.mm(5, 5), .mm(105, 81)])
        #expect(design.zones[0].outline == design.board.outline.contour)
        #expect(abs(left(of: follower, in: design) - 8) < 1e-6)
        #expect(design.isSatisfied(design.dimensions[0]))
    }

    @Test func growingTheBoardGrowsAWholeBoardPour() throws {
        var (design, _) = try board()
        design.zones = [Zone(net: nil, layer: .bottom(of: design.board.stackup), outline: design.board.outline.contour)]
        try DesignEdit.resizeBoard(to: Rect(.zero, .mm(120, 90))).apply(to: &design)
        #expect(design.zones[0].outline.bounds == Rect(.zero, .mm(120, 90)))
    }

    @Test func movingThePartByHandChangesTheValue() throws {
        var (design, id) = try board()
        try DesignEdit.addDimension(PlacementDimension(axis: .x, part: id, anchor: .min, reference: .board(.min)), offset: .mm(10)).apply(to: &design)
        try DesignEdit.moveParts([id], by: .mm(3, 0)).apply(to: &design)
        #expect(abs(design.dimensions[0].offset.millimeters - 13) < 1e-6)
    }

    @Test func partsFollowOtherParts() throws {
        var (design, first) = try board()
        try DesignEdit.place(testLibraryPart(), at: Placement(position: .mm(70, 40))).apply(to: &design)
        let second = design.parts[1].id
        // Second part's left edge 4 mm right of the first part's right edge.
        try DesignEdit.addDimension(PlacementDimension(axis: .x, part: second, anchor: .min, reference: .part(first, .max)), offset: .mm(4)).apply(to: &design)
        try DesignEdit.moveParts([first], by: .mm(-10, 0)).apply(to: &design)
        let gap = design.dimensionBounds(of: second)!.min.x - design.dimensionBounds(of: first)!.max.x
        #expect(abs(gap.millimeters - 4) < 1e-6)
    }

    @Test func lockedPartsStayAndShowTheMismatch() throws {
        var (design, id) = try board()
        try DesignEdit.addDimension(PlacementDimension(axis: .x, part: id, anchor: .max, reference: .board(.max)), offset: .mm(-5)).apply(to: &design)
        try DesignEdit.setPartLocked(id, true).apply(to: &design)
        let before = design.part(id)!.placement
        try DesignEdit.setOutline(.rectangle(width: .mm(120), height: .mm(80), cornerRadius: .zero)).apply(to: &design)
        #expect(design.part(id)!.placement == before)
        #expect(!design.isSatisfied(design.dimensions[0]))
        #expect(throws: DesignEditError.self) {
            try DesignEdit.setDimension(design.dimensions[0].id, offset: .mm(-8)).apply(to: &design)
        }
    }

    @Test func dimensionsGoWithTheirPart() throws {
        var (design, id) = try board()
        try DesignEdit.addDimension(PlacementDimension(axis: .y, part: id, anchor: .center, reference: .board(.center)), offset: .zero).apply(to: &design)
        try DesignEdit.removeParts([id]).apply(to: &design)
        #expect(design.dimensions.isEmpty)
    }

    @Test func onePerAxis() throws {
        var (design, id) = try board()
        try DesignEdit.addDimension(PlacementDimension(axis: .x, part: id, anchor: .min, reference: .board(.min)), offset: .mm(10)).apply(to: &design)
        try DesignEdit.addDimension(PlacementDimension(axis: .x, part: id, anchor: .max, reference: .board(.max)), offset: .mm(-10)).apply(to: &design)
        try DesignEdit.addDimension(PlacementDimension(axis: .y, part: id, anchor: .min, reference: .board(.min)), offset: .mm(10)).apply(to: &design)
        #expect(design.dimensions.count == 2)
        #expect(abs(design.dimensionBounds(of: id)!.max.x.millimeters - 90) < 1e-6)
    }

    @Test func savedAndReopened() throws {
        var (design, id) = try board()
        try DesignEdit.addDimension(PlacementDimension(axis: .x, part: id, anchor: .min, reference: .board(.min)), offset: .mm(10)).apply(to: &design)
        let data = try JSONEncoder().encode(design)
        #expect(try JSONDecoder().decode(Design.self, from: data) == design)
        // Files from before dimensions existed still open.
        var json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        json["dimensions"] = nil
        let old = try JSONDecoder().decode(Design.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.dimensions.isEmpty)
    }

    func three() throws -> (Design, ID<Part>, ID<Part>, ID<Part>) {
        var design = Design(board: .rectangular(width: .mm(150), height: .mm(80)))
        for x in [30.0, 60.0, 90.0] {
            try DesignEdit.place(testLibraryPart(), at: Placement(position: .mm(x, 40))).apply(to: &design)
        }
        return (design, design.parts[0].id, design.parts[1].id, design.parts[2].id)
    }

    /// Two parts positioned from each other would chase each other forever.
    @Test func loopsAreRefused() throws {
        var (design, a, b, _) = try three()
        try DesignEdit.addDimension(PlacementDimension(axis: .x, part: b, anchor: .min, reference: .part(a, .max)), offset: .mm(20)).apply(to: &design)
        #expect(throws: DesignEditError.self) {
            try DesignEdit.addDimension(PlacementDimension(axis: .x, part: a, anchor: .max, reference: .part(b, .min)), offset: .mm(-20)).apply(to: &design)
        }
        // The other axis is independent.
        try DesignEdit.addDimension(PlacementDimension(axis: .y, part: a, anchor: .min, reference: .part(b, .min)), offset: .zero).apply(to: &design)
    }

    /// A positioned from B, B from C; moving A and C together leaves every
    /// dimension met, and nothing moves on the next unrelated edit.
    @Test func movingAPartAndItsReferenceTogetherSettles() throws {
        var (design, a, b, c) = try three()
        try DesignEdit.addDimension(PlacementDimension(axis: .x, part: b, anchor: .min, reference: .part(c, .min)), offset: .mm(-30)).apply(to: &design)
        try DesignEdit.addDimension(PlacementDimension(axis: .x, part: a, anchor: .min, reference: .part(b, .min)), offset: .mm(-30)).apply(to: &design)
        try DesignEdit.moveParts([a, c], by: .mm(5, 0)).apply(to: &design)
        #expect(design.dimensions.allSatisfy(design.isSatisfied))
        let settled = design.parts.map(\.placement)
        try DesignEdit.setPartValue(c, to: "x").apply(to: &design)
        #expect(design.parts.map(\.placement) == settled)
    }

    @Test func longChainsSettleInOneEdit() throws {
        var design = Design(board: .rectangular(width: .mm(200), height: .mm(80)))
        for i in 0..<8 {
            try DesignEdit.place(testLibraryPart(), at: Placement(position: .mm(10 + Double(i) * 20, 40))).apply(to: &design)
        }
        let ids = design.parts.map(\.id)
        for i in 1..<ids.count {
            try DesignEdit.addDimension(PlacementDimension(axis: .x, part: ids[i], anchor: .min, reference: .part(ids[i - 1], .min)), offset: .mm(20)).apply(to: &design)
        }
        try DesignEdit.moveParts([ids[0]], by: .mm(7, 0)).apply(to: &design)
        #expect(design.dimensions.allSatisfy(design.isSatisfied))
        #expect(abs(design.dimensionBounds(of: ids[7])!.min.x.millimeters - design.dimensionBounds(of: ids[0])!.min.x.millimeters - 140) < 1e-6)
    }

    /// Rotating a part keeps the distance typed for it.
    @Test func rotatingKeepsTheDistance() throws {
        var (design, id) = try board()
        try DesignEdit.addDimension(PlacementDimension(axis: .x, part: id, anchor: .min, reference: .board(.min)), offset: .mm(12)).apply(to: &design)
        try DesignEdit.rotateParts([id], by: .degrees(90)).apply(to: &design)
        #expect(abs(design.dimensions[0].offset.millimeters - 12) < 1e-6)
        #expect(abs(left(of: id, in: design) - 12) < 1e-6)
    }
}
