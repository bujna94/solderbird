import Foundation
import Testing
@testable import PCBCore

/// Placement around footprint keep-out areas: RF modules go to an edge with
/// their antenna area toward it, and other parts stay out of the area on
/// both sides.
struct KeepoutPlacementTests {
    /// An ESP32-C3-WROOM-02 as KiCad has it: pins below, the antenna area
    /// (keeping everything out of every layer) above, inside the courtyard.
    let esp = Footprint(
        id: "Test:ESP",
        pads: [
            Pad(number: "1", kind: .smd, shape: .rectangle, position: .mm(-9, -6), size: .mm(1.5, 0.9)),
            Pad(number: "2", kind: .smd, shape: .rectangle, position: .mm(9, -6), size: .mm(1.5, 0.9)),
            Pad(number: "3", kind: .smd, shape: .rectangle, position: .mm(-9, 6), size: .mm(1.5, 0.9)),
            Pad(number: "4", kind: .smd, shape: .rectangle, position: .mm(9, 6), size: .mm(1.5, 0.9)),
        ],
        courtyard: Contour.polygon([.mm(-14.25, 6.85), .mm(-9.75, 6.85), .mm(-9.75, -7.15), .mm(9.75, -7.15), .mm(9.75, 6.85), .mm(14.25, 6.85), .mm(14.25, 18.35), .mm(-14.25, 18.35)]),
        keepouts: [Keepout(outline: [.mm(-14, 7.1), .mm(14, 7.1), .mm(14, 18.1), .mm(-14, 18.1)], antenna: true)]
    )

    let resistor = Footprint(
        id: "Test:R",
        pads: [
            Pad(number: "1", kind: .smd, shape: .rectangle, position: .mm(-0.8, 0), size: .mm(0.8, 0.9)),
            Pad(number: "2", kind: .smd, shape: .rectangle, position: .mm(0.8, 0), size: .mm(0.8, 0.9)),
        ],
        courtyard: .rectangle(Rect(.mm(-1.5, -0.75), .mm(1.5, 0.75)))
    )

    private func libraryPart(_ footprint: Footprint, prefix: String) -> LibraryPart {
        LibraryPart(id: footprint.id, name: footprint.id, summary: "", category: prefix == "U" ? .modules : .passives, referencePrefix: prefix, footprint: footprint)
    }

    /// The antenna area's bounds on the board.
    private func antenna(in design: Design) throws -> Rect {
        try #require(design.placedKeepouts().first).outline.bounds
    }

    @Test func modulesAlwaysGoToAnEdgeAntennaOutward() throws {
        let board = Board.rectangular(width: .mm(60), height: .mm(50))
        // Even asked for the middle, without at_edge, the module goes to the
        // top edge with the antenna area against it.
        for anchor in [Arranger.Anchor.center, .anywhere] {
            var design = Design(board: board)
            let placement = Arranger.arrange([Arranger.Item(footprint: esp, anchor: anchor)], on: design.board)[0]
            try DesignEdit.place(libraryPart(esp, prefix: "U"), at: placement).apply(to: &design)
            let area = try antenna(in: design)
            #expect(placement.rotation == .zero)
            #expect(abs((area.max.y - .mm(50)).millimeters) < 0.5, "the antenna area should reach the top edge")
            #expect(design.placementIssues().isEmpty)
        }
        // Asked for the left, it turns so the antenna faces left.
        var design = Design(board: board)
        let placement = Arranger.arrange([Arranger.Item(footprint: esp, anchor: .left)], on: design.board)[0]
        try DesignEdit.place(libraryPart(esp, prefix: "U"), at: placement).apply(to: &design)
        #expect(placement.rotation == .degrees(90))
        #expect(abs(try antenna(in: design).min.x.millimeters) < 0.5)
    }

    @Test func moduleOnTheBottomStillFacesTheEdge() throws {
        var design = Design(board: .rectangular(width: .mm(60), height: .mm(50)))
        let placement = Arranger.arrange([Arranger.Item(footprint: esp, anchor: .right, side: .bottom)], on: design.board)[0]
        try DesignEdit.place(libraryPart(esp, prefix: "U"), at: placement).apply(to: &design)
        #expect(placement.side == .bottom)
        #expect(abs((try antenna(in: design).max.x - .mm(60)).millimeters) < 0.5)
    }

    @Test func noPartsUnderTheAntennaOnEitherSide() throws {
        var design = Design(board: .rectangular(width: .mm(40), height: .mm(30)))
        let items = [Arranger.Item(footprint: esp, anchor: .top)]
            + (0..<30).map { index in Arranger.Item(footprint: resistor, anchor: .anywhere, side: index.isMultiple(of: 2) ? .top : .bottom, mayFlip: true) }
        let arranged = Arranger.arrangement(items, on: design.board)
        try DesignEdit.place(libraryPart(esp, prefix: "U"), at: arranged[0].placement).apply(to: &design)
        for (placement, fits) in arranged.dropFirst() where fits {
            try DesignEdit.place(libraryPart(resistor, prefix: "R"), at: placement).apply(to: &design)
        }
        let area = try antenna(in: design)
        for part in design.parts.dropFirst() {
            let courtyard = try #require(design.courtyard(of: part)).bounds
            #expect(!Arranger.overlaps(courtyard, area), "\(part.reference) at \(part.placement.position) on the \(part.placement.side) is under the antenna")
        }
        #expect(design.placementIssues().isEmpty)
        #expect(design.parts.contains { $0.placement.side == .bottom })
    }

    @Test func partsAddedLaterAvoidTheAntennaUnderneath() throws {
        var design = Design(board: .rectangular(width: .mm(40), height: .mm(30)))
        try DesignEdit.place(libraryPart(esp, prefix: "U"), at: Placement(position: .mm(20, 10))).apply(to: &design)
        let obstacles = Arranger.obstacles(of: design.parts, in: design)
        // The antenna area (y 17…28) blocks the back as well as the top.
        let spot = Point.mm(20, 22)
        #expect(obstacles.back.contains { $0.contains(spot) })
        let placement = Arranger.arrange([Arranger.Item(footprint: resistor, anchor: .point(spot), side: .bottom)], on: design.board, avoiding: obstacles.top, avoidingBack: obstacles.back)[0]
        try DesignEdit.place(libraryPart(resistor, prefix: "R"), at: placement).apply(to: &design)
        #expect(design.placementIssues().isEmpty, "\(design.placementIssues().map { $0.message(in: design) })")
    }

    @Test func autoPlaceMovesAModuleOnTheBoardToTheNearestEdge() throws {
        var design = Design(board: .rectangular(width: .mm(80), height: .mm(60)))
        try DesignEdit.place(libraryPart(esp, prefix: "U"), at: Placement(position: .mm(60, 30))).apply(to: &design)
        let moves = try #require(design.autoPlacement(of: design.parts))
        try DesignEdit.movePart(design.parts[0].id, to: moves[0].placement).apply(to: &design)
        // Nearest the right edge: turned to face it.
        #expect(moves[0].fits)
        #expect(moves[0].placement.rotation == .degrees(270))
        #expect(abs((try antenna(in: design).max.x - .mm(80)).millimeters) < 0.5)
    }

    @Test func aModuleThatFindsNoEdgeWaitsBesideTheBoard() {
        // Room for the module only in the middle: no edge is free.
        let board = Board.rectangular(width: .mm(46), height: .mm(46))
        let blockers = [
            Rect(.mm(0, 40), .mm(46, 46)), Rect(.mm(0, 0), .mm(46, 6)),
            Rect(.mm(0, 0), .mm(6, 46)), Rect(.mm(40, 0), .mm(46, 46)),
        ]
        let result = Arranger.arrangement([Arranger.Item(footprint: esp, anchor: .center)], on: board, avoiding: blockers)
        #expect(!result[0].fits)
        // Without its antenna area it would go in the middle.
        var plain = esp
        plain.keepouts = []
        #expect(Arranger.arrangement([Arranger.Item(footprint: plain, anchor: .center)], on: board, avoiding: blockers)[0].fits)
    }

    @Test func boardSizeCountsTheKeepout() {
        // A courtyard smaller than its keep-out area still claims the area.
        let small = Footprint(id: "Test:Small", courtyard: .rectangle(Rect(.mm(-1, -1), .mm(1, 1))), keepouts: [Keepout(outline: [.mm(-1, 1), .mm(1, 1), .mm(1, 8), .mm(-1, 8)])])
        #expect(small.claimedBounds == Rect(.mm(-1, -1), .mm(1, 8)))
        #expect(resistor.claimedBounds == resistor.outline.bounds)
    }
}
