import Foundation
import Testing
@testable import PCBCore

struct TwoSidedPlacementTests {
    let board = Board.rectangular(width: .mm(20), height: .mm(12))
    var wholeBoard: Rect { board.bounds }

    /// A part whose own side is full goes on the other side if it may, and
    /// otherwise waits beside the board.
    @Test func aFullTopSendsPartsToTheBack() throws {
        let part = testLibraryPart()
        let flipping = Arranger.arrangement([Arranger.Item(footprint: part.footprint, anchor: .center, mayFlip: true)], on: board, avoiding: [wholeBoard])[0]
        #expect(flipping.fits)
        #expect(flipping.placement.side == .bottom)

        let staying = Arranger.arrangement([Arranger.Item(footprint: part.footprint, anchor: .center)], on: board, avoiding: [wholeBoard])[0]
        #expect(!staying.fits)
        #expect(staying.placement.position.x > board.bounds.max.x)
    }

    /// Through-hole pins come out underneath, so a full back keeps them off
    /// the top too; a surface-mount part still fits.
    @Test func throughHolePartsNeedBothSides() {
        let header = Footprint(
            id: "Test:Header",
            pads: [Pad(number: "1", kind: .throughHole, shape: .circle, position: .zero, size: .mm(1.7, 1.7), drill: Pad.Drill(size: .mm(1, 1)))],
            courtyard: .rectangle(Rect(.mm(-1.5, -1.5), .mm(1.5, 1.5)))
        )
        let result = Arranger.arrangement([
            Arranger.Item(footprint: header, anchor: .center),
            Arranger.Item(footprint: testLibraryPart().footprint, anchor: .center),
        ], on: board, avoidingBack: [wholeBoard])
        #expect(!result[0].fits)
        #expect(result[1].fits)
    }

    /// An edge part on the back is mirrored, then still turned to face out.
    @Test func edgePartsOnTheBackFaceOutward() throws {
        let connector = Footprint(
            id: "Test:Connector",
            pads: [
                Pad(number: "1", kind: .smd, shape: .rectangle, position: .mm(-1, -2), size: .mm(0.6, 1)),
                Pad(number: "2", kind: .smd, shape: .rectangle, position: .mm(1, -2), size: .mm(0.6, 1)),
            ],
            courtyard: .rectangle(Rect(.mm(-4, -3), .mm(4, 5)))
        )
        var design = Design(board: .rectangular(width: .mm(60), height: .mm(40)))
        let part = LibraryPart(id: "c", name: "Connector", summary: "", category: .connectors, referencePrefix: "J", footprint: connector)
        let placement = Arranger.arrange([Arranger.Item(footprint: connector, anchor: .right, atEdge: true, side: .bottom)], on: design.board)[0]
        #expect(placement.side == .bottom)
        try DesignEdit.place(part, at: placement).apply(to: &design)
        let courtyard = try #require(design.courtyard(of: design.parts[0])?.bounds)
        #expect(abs((courtyard.max.x - .mm(60)).millimeters) < 0.1)
        // The body, not the pads, reaches the edge.
        let pads = design.padInstances().map(\.center.x)
        #expect(pads.allSatisfy { $0 < courtyard.max.x - .mm(3) })
    }

    @Test func obstaclesCountThroughHolePartsOnBothSides() throws {
        var design = Design(board: board)
        let header = LibraryPart(id: "h", name: "Header", summary: "", category: .connectors, referencePrefix: "J", footprint: Footprint(
            id: "Test:Header",
            pads: [Pad(number: "1", kind: .throughHole, shape: .circle, position: .zero, size: .mm(1.7, 1.7), drill: Pad.Drill(size: .mm(1, 1)))],
            courtyard: .rectangle(Rect(.mm(-1.5, -1.5), .mm(1.5, 1.5)))
        ))
        try DesignEdit.place(header, at: Placement(position: .mm(5, 5))).apply(to: &design)
        try DesignEdit.place(testLibraryPart(), at: Placement(position: .mm(15, 5), side: .bottom)).apply(to: &design)
        let obstacles = Arranger.obstacles(of: design.parts, in: design)
        #expect(obstacles.top.count == 1)
        #expect(obstacles.back.count == 2)
        // On the back, the header takes only its pad, not its body.
        #expect(obstacles.back.contains { $0.width < .mm(2) })
    }

    /// A module whose ground pad has thermal vias still leaves the back free
    /// around them (seen in an evaluation: it blocked the whole back).
    @Test func viasInAPadDontBlockTheWholeBack() {
        let module = Footprint(
            id: "Test:ModuleWithVias",
            pads: [Pad(number: "19", kind: .throughHole, shape: .circle, position: .zero, size: .mm(0.6, 0.6), drill: Pad.Drill(size: .mm(0.3, 0.3)))],
            courtyard: .rectangle(Rect(.mm(-8, -5), .mm(8, 5)))
        )
        let result = Arranger.arrangement([
            Arranger.Item(footprint: module, anchor: .center),
            Arranger.Item(footprint: testLibraryPart().footprint, anchor: .center, side: .bottom),
        ], on: board)
        #expect(result.allSatisfy { $0.fits })
        #expect(result[1].placement.side == .bottom)
        // Beside the via, not on it.
        #expect(result[1].placement.position.distance(to: result[0].placement.position) > .mm(1))
    }
}

struct OwnAnswerTests {
    func design() -> Design {
        var design = Design()
        design.intent.decisions = [Decision(id: "power", question: "Power?", options: [
            .init(id: "usb", title: "USB-C"),
            .init(id: "header", title: "Pin header"),
        ], recommended: "usb")]
        return design
    }

    @Test func anOwnAnswerIsChosenAndKept() throws {
        var design = design()
        try DesignEdit.answer("  A 2-pin JST for a LiPo  ", for: "power").apply(to: &design)
        var decision = design.intent.decisions[0]
        #expect(decision.effectiveChoice == Decision.ownAnswer)
        #expect(decision.answerText == "A 2-pin JST for a LiPo")

        // Trying a listed option keeps the text to come back to.
        try DesignEdit.choose("header", for: "power").apply(to: &design)
        decision = design.intent.decisions[0]
        #expect(decision.answerText == "Pin header")
        try DesignEdit.choose(Decision.ownAnswer, for: "power").apply(to: &design)
        #expect(design.intent.decisions[0].answerText == "A 2-pin JST for a LiPo")

        // Clearing it goes back to the recommendation.
        try DesignEdit.answer("", for: "power").apply(to: &design)
        #expect(design.intent.decisions[0].effectiveChoice == "usb")
        #expect(design.intent.decisions[0].ownAnswer == nil)
    }

    @Test func choosingAnOwnAnswerNeedsText() {
        var design = design()
        #expect(throws: DesignEditError.self) {
            try DesignEdit.choose(Decision.ownAnswer, for: "power").apply(to: &design)
        }
    }

    @Test func boardsSavedBeforeColorsStillOpen() throws {
        var design = Design(board: .rectangular(width: .mm(30), height: .mm(20)))
        #expect(design.board.solderMask == .black)
        // A board saved before there was a choice has no color, and stays green.
        var old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(design)) as! [String: Any]
        var oldBoard = old["board"] as! [String: Any]
        oldBoard["solderMaskColor"] = nil
        old["board"] = oldBoard
        #expect(try JSONDecoder().decode(Design.self, from: JSONSerialization.data(withJSONObject: old)).board.solderMask == .green)
        try DesignEdit.setSolderMask(.matteBlack).apply(to: &design)
        let saved = try JSONDecoder().decode(Design.self, from: JSONEncoder().encode(design))
        #expect(saved.board.solderMask == .matteBlack)
        #expect(saved.board.mesh().submeshes[0].material.roughness > 0.5)
    }
}

struct CopperInvalidationTests {
    /// Moving a part clears the copper of its nets and leaves the rest.
    @Test func movedPartsLoseTheirTracks() throws {
        var design = Design(board: .rectangular(width: .mm(40), height: .mm(20)))
        for x in [5.0, 15, 25, 35] {
            try DesignEdit.place(testLibraryPart(), at: Placement(position: .mm(x, 10))).apply(to: &design)
        }
        let ids = design.parts.map(\.id)
        let a = Net(name: "A", pins: [PinReference(part: ids[0], pad: "2"), PinReference(part: ids[1], pad: "1")])
        let b = Net(name: "B", pins: [PinReference(part: ids[2], pad: "2"), PinReference(part: ids[3], pad: "1")])
        design.nets = [a, b]
        design.tracks = [
            Track(net: a.id, layer: .top, start: .mm(5.75, 10), end: .mm(14.25, 10), width: .mm(0.25)),
            Track(net: b.id, layer: .top, start: .mm(25.75, 10), end: .mm(34.25, 10), width: .mm(0.25)),
        ]
        let original = design
        var unchanged = design
        let reroute = unchanged.clearCopper(invalidatedSince: original)
        #expect(!reroute)
        #expect(unchanged.tracks.count == 2)

        try DesignEdit.movePart(ids[1], to: Placement(position: .mm(15, 15))).apply(to: &design)
        let rerouteMoved = design.clearCopper(invalidatedSince: original)
        #expect(rerouteMoved)
        #expect(design.tracks.map(\.net) == [b.id])
    }
}
