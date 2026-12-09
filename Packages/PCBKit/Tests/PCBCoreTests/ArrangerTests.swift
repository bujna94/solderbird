import Foundation
import Testing
@testable import PCBCore

struct ArrangerTests {
    /// A connector-like footprint: pads at the back (low y), body reaching
    /// forward to +y.
    let connector = Footprint(
        id: "Test:Connector",
        pads: [
            Pad(number: "1", kind: .smd, shape: .rectangle, position: .mm(-1, -2), size: .mm(0.6, 1)),
            Pad(number: "2", kind: .smd, shape: .rectangle, position: .mm(1, -2), size: .mm(0.6, 1)),
        ],
        courtyard: .rectangle(Rect(.mm(-4, -3), .mm(4, 5)))
    )

    @Test func partsDoNotOverlapAndStayOnTheBoard() throws {
        var design = Design(board: .rectangular(width: .mm(60), height: .mm(40)))
        try DesignEdit.placeCornerHoles(inset: .mm(4), diameter: .mm(3.2)).apply(to: &design)
        let part = testLibraryPart()
        let items = (0..<20).map { _ in Arranger.Item(footprint: part.footprint, anchor: .center) }
        let placements = Arranger.arrange(items, on: design.board)
        for placement in placements {
            try DesignEdit.place(part, at: placement).apply(to: &design)
        }
        #expect(design.placementIssues().isEmpty)
    }

    @Test func centerAnchorLandsInTheMiddle() {
        let board = Board.rectangular(width: .mm(200), height: .mm(100))
        let placements = Arranger.arrange([Arranger.Item(footprint: testLibraryPart().footprint, anchor: .center)], on: board)
        #expect(placements[0].position == .mm(100, 50))
    }

    @Test func edgePartsFaceOutward() throws {
        var design = Design(board: .rectangular(width: .mm(60), height: .mm(40)))
        let part = LibraryPart(id: "c", name: "Connector", summary: "", category: .connectors, referencePrefix: "J", footprint: connector)
        // The body points +y (90°); on the bottom edge it must point -y (270°).
        let placements = Arranger.arrange([
            Arranger.Item(footprint: connector, anchor: .bottom, atEdge: true),
            Arranger.Item(footprint: connector, anchor: .right, atEdge: true),
            Arranger.Item(footprint: connector, anchor: .top, atEdge: true),
        ], on: design.board)
        #expect(placements[0].rotation == .degrees(180))
        #expect(placements[1].rotation == .degrees(270))
        #expect(placements[2].rotation == .zero)
        for placement in placements {
            try DesignEdit.place(part, at: placement).apply(to: &design)
        }
        // Each sits right at its edge.
        let courtyards = design.parts.compactMap { design.courtyard(of: $0)?.bounds }
        #expect(abs((courtyards[0].min.y - .zero).millimeters) < 0.1)
        #expect(abs((courtyards[1].max.x - .mm(60)).millimeters) < 0.1)
        #expect(abs((courtyards[2].max.y - .mm(40)).millimeters) < 0.1)
        #expect(design.placementIssues().isEmpty)
    }

    /// A module the size of an ESP32-C3-WROOM-02 with its antenna keep-out.
    let module = Footprint(
        id: "Test:Module",
        pads: [Pad(number: "1", kind: .smd, shape: .rectangle, position: .mm(0, -6), size: .mm(1, 1))],
        courtyard: .rectangle(Rect(.mm(-14.25, -7.15), .mm(14.25, 18.35)))
    )

    /// A small part with no preference used to take the center first and
    /// leave a large edge module nowhere to go (seen in an evaluation).
    @Test func partsWithoutPreferenceGoAfterLargeParts() throws {
        var design = Design(board: .rectangular(width: .mm(60), height: .mm(40)))
        try DesignEdit.placeCornerHoles(inset: .mm(3.5), diameter: .mm(3.2)).apply(to: &design)
        let small = testLibraryPart()
        let large = LibraryPart(id: "m", name: "Module", summary: "", category: .modules, referencePrefix: "U", footprint: module)
        let placements = Arranger.arrange([
            Arranger.Item(footprint: small.footprint, anchor: .anywhere),
            Arranger.Item(footprint: module, anchor: .top, atEdge: true),
        ], on: design.board)
        try DesignEdit.place(small, at: placements[0]).apply(to: &design)
        try DesignEdit.place(large, at: placements[1]).apply(to: &design)
        #expect(design.placementIssues().isEmpty)
    }

    /// When its edge is full, an edge part moves inward instead of overlapping.
    @Test func edgePartsMoveInwardWhenTheEdgeIsFull() throws {
        var design = Design(board: .rectangular(width: .mm(80), height: .mm(70)))
        try DesignEdit.placeCornerHoles(inset: .mm(3.5), diameter: .mm(3.2)).apply(to: &design)
        let large = LibraryPart(id: "m", name: "Module", summary: "", category: .modules, referencePrefix: "U", footprint: module)
        let topBand = Rect(.mm(0, 50), .mm(80, 70))
        let placement = Arranger.arrange([Arranger.Item(footprint: module, anchor: .top, atEdge: true)], on: design.board, avoiding: [topBand])[0]
        try DesignEdit.place(large, at: placement).apply(to: &design)
        let courtyard = try #require(design.courtyard(of: design.parts[0])?.bounds)
        #expect(courtyard.max.y <= .mm(50))
        #expect(design.placementIssues().isEmpty)
    }

    /// A decoupling capacitor asked to sit by a pin lands right next to it,
    /// even with other small parts already around (seen in evaluations).
    @Test func smallPartsLandNextToTheirPin() {
        let board = Board.rectangular(width: .mm(40), height: .mm(30))
        let chip = Rect(.mm(15, 10), .mm(25, 20))
        let pin = Point.mm(25, 15)
        var occupied = [chip]
        var distances: [Double] = []
        for _ in 0..<6 {
            let footprint = testLibraryPart().footprint
            let placement = Arranger.arrange([Arranger.Item(footprint: footprint, anchor: .point(pin))], on: board, avoiding: occupied)[0]
            occupied.append(footprint.outline.transformed(by: placement).bounds)
            distances.append(placement.position.distance(to: pin).millimeters)
        }
        // The first touches the chip's edge; the rest pack around it.
        #expect(distances[0] < 2.5)
        #expect(distances.max()! < 6)
    }

    /// Edge parts whose pads reach their outline (a tactile switch) still
    /// keep their copper the edge clearance away from the edge.
    @Test func edgePartsKeepCopperClearOfTheEdge() throws {
        let button = Footprint(
            id: "Test:Button",
            pads: [
                Pad(number: "1", kind: .smd, shape: .rectangle, position: .mm(-1.5, -1.6), size: .mm(1, 0.8)),
                Pad(number: "2", kind: .smd, shape: .rectangle, position: .mm(1.5, -1.6), size: .mm(1, 0.8)),
            ],
            courtyard: .rectangle(Rect(.mm(-2.2, -2.1), .mm(2.2, 2.1)))
        )
        let part = LibraryPart(id: "b", name: "Button", summary: "", category: .switches, referencePrefix: "SW", footprint: button)
        var design = Design(board: .rectangular(width: .mm(60), height: .mm(40)))
        let anchors: [Arranger.Anchor] = [.left, .right, .top, .bottom]
        for placement in Arranger.arrange(anchors.map { Arranger.Item(footprint: button, anchor: $0, atEdge: true) }, on: design.board) {
            try DesignEdit.place(part, at: placement).apply(to: &design)
        }
        let edge = design.board.bounds
        for pad in design.padInstances() {
            let b = pad.contour.bounds
            let distance = [b.min.x - edge.min.x, edge.max.x - b.max.x, b.min.y - edge.min.y, edge.max.y - b.max.y].min()!
            #expect(distance >= design.board.rules.edgeClearance)
        }
    }

    /// Four wide sockets that all asked for the top edge spread around the
    /// board's edges instead of overlapping (seen on a USB hub board).
    @Test func edgePartsSpreadToOtherEdges() throws {
        let socket = Footprint(
            id: "Test:USB_A",
            pads: [Pad(number: "1", kind: .throughHole, shape: .circle, position: .mm(0, -4), size: .mm(1.5, 1.5), drill: .round(.mm(0.9)))],
            courtyard: .rectangle(Rect(.mm(-7, -6), .mm(7, 8)))
        )
        let part = LibraryPart(id: "a", name: "USB-A", summary: "", category: .connectors, referencePrefix: "J", footprint: socket)
        var design = Design(board: .rectangular(width: .mm(60), height: .mm(40)))
        try DesignEdit.placeCornerHoles(inset: .mm(3.5), diameter: .mm(3.2)).apply(to: &design)
        let placements = Arranger.arrange(Array(repeating: Arranger.Item(footprint: socket, anchor: .top, atEdge: true), count: 4), on: design.board)
        for placement in placements {
            try DesignEdit.place(part, at: placement).apply(to: &design)
        }
        #expect(design.placementIssues().isEmpty)
    }

    /// A module whose antenna keep-out is wider than its body (an ESP32-S3
    /// WROOM: 48 mm wide at the top, 19.5 mm below).
    let tModule = Footprint(
        id: "Test:T",
        pads: [Pad(number: "1", kind: .smd, shape: .rectangle, position: .mm(0, -10), size: .mm(1, 1))],
        courtyard: Contour(start: .mm(-24, 27.75), segments: [Point.mm(-24, 6.75), .mm(-9.75, 6.75), .mm(-9.75, -13.45), .mm(9.75, -13.45), .mm(9.75, 6.75), .mm(24, 6.75), .mm(24, 27.75), .mm(-24, 27.75)].map { .line(to: $0) })
    )

    @Test func rectilinearShapesSplitIntoRectangles() {
        let pieces = Arranger.rectangles(of: tModule.outline)
        #expect(Set(pieces) == [Rect(.mm(-9.75, -13.45), .mm(9.75, 6.75)), Rect(.mm(-24, 6.75), .mm(24, 27.75))])
        #expect(Arranger.rectangles(of: .circle(center: .zero, radius: .mm(2))) == [Contour.circle(center: .zero, radius: .mm(2)).bounds])
    }

    /// Parts can go beside the module's body, under the wings of its antenna
    /// keep-out, which its bounding box would have blocked.
    @Test func partsFitBesideANarrowBody() throws {
        var design = Design(board: .rectangular(width: .mm(70), height: .mm(50)))
        let module = LibraryPart(id: "t", name: "Module", summary: "", category: .modules, referencePrefix: "U", footprint: tModule)
        try DesignEdit.place(module, at: Placement(position: .mm(35, 20))).apply(to: &design)
        let occupied = design.parts.compactMap { design.courtyard(of: $0) }.flatMap(Arranger.rectangles)
        // Under the left wing, beside the body.
        let spot = Point.mm(18, 12)
        let placement = try #require(Arranger.fit(Arranger.Item(footprint: testLibraryPart().footprint, anchor: .point(spot)), on: design.board, avoiding: occupied))
        #expect(placement.position.distance(to: spot).millimeters < 2)
        try DesignEdit.place(testLibraryPart(), at: placement).apply(to: &design)
        #expect(design.placementIssues().isEmpty)
    }

    /// Parts that don't fit wait beside the board instead of landing on
    /// another part, where routing could short them.
    @Test func partsThatDontFitWaitBesideTheBoard() throws {
        let board = Board.rectangular(width: .mm(20), height: .mm(15))
        let footprint = testLibraryPart().footprint
        let placements = Arranger.arrange(Array(repeating: Arranger.Item(footprint: footprint, anchor: .center), count: 30), on: board)
        let rects = placements.map { footprint.outline.transformed(by: $0).bounds }
        for (i, a) in rects.enumerated() {
            for b in rects[(i + 1)...] {
                #expect(!(a.min.x < b.max.x && b.min.x < a.max.x && a.min.y < b.max.y && b.min.y < a.max.y))
            }
        }
        let outside = rects.filter { $0.min.x > board.bounds.max.x }
        #expect(!outside.isEmpty)
        #expect(rects.filter { $0.max.x <= board.bounds.max.x }.allSatisfy { board.bounds.contains($0.min) && board.bounds.contains($0.max) })
    }

    @Test func avoidsOccupiedAreas() {
        let board = Board.rectangular(width: .mm(100), height: .mm(100))
        let occupied = Rect(.mm(40, 40), .mm(60, 60))
        let placement = Arranger.arrange([Arranger.Item(footprint: testLibraryPart().footprint, anchor: .center)], on: board, avoiding: [occupied])[0]
        let bounds = testLibraryPart().footprint.outline.transformed(by: placement).bounds
        let clear = bounds.max.x <= occupied.min.x || bounds.min.x >= occupied.max.x || bounds.max.y <= occupied.min.y || bounds.min.y >= occupied.max.y
        #expect(clear)
    }
}
