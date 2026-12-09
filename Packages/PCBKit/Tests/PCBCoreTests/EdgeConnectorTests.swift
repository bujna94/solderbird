import Testing
@testable import PCBCore

/// Connectors facing the edge they're at, and boards trimmed to their parts.
struct EdgeConnectorTests {
    /// A two-way screw terminal as KiCad draws it (Phoenix MKDS 1,5,
    /// 5.08 mm): its courtyard reaches about as far either side of the pins,
    /// and its wire entries are toward the footprint's -y.
    static let terminal = Footprint(
        id: "TerminalBlock_Phoenix:TerminalBlock_Phoenix_MKDS-1,5-2-5.08_1x02_P5.08mm_Horizontal",
        pads: [
            Pad(number: "1", kind: .throughHole, shape: .rectangle, position: .mm(0, 0), size: .mm(2.6, 2.6), drill: .round(.mm(1.3))),
            Pad(number: "2", kind: .throughHole, shape: .circle, position: .mm(5.08, 0), size: .mm(2.6, 2.6), drill: .round(.mm(1.3))),
        ],
        courtyard: .rectangle(Rect(.mm(-3.04, -5.1), .mm(8.13, 5.71)))
    )

    static let header = PinLabelTests.header(2)

    /// A small part, as a stand-in for the rest of a board.
    static let resistor = Footprint(id: "Resistor_SMD:R_0603", pads: [
        Pad(number: "1", kind: .smd, shape: .rectangle, position: .mm(-0.8, 0), size: .mm(0.9, 0.95)),
        Pad(number: "2", kind: .smd, shape: .rectangle, position: .mm(0.8, 0), size: .mm(0.9, 0.95)),
    ], courtyard: .rectangle(Rect(.mm(-1.5, -0.8), .mm(1.5, 0.8))))

    func design(width: Double, height: Double) -> Design {
        var design = Design(board: .rectangular(width: .mm(width), height: .mm(height)))
        design.footprints = [Self.terminal.id: Self.terminal, Self.header.id: Self.header, Self.resistor.id: Self.resistor]
        return design
    }

    /// The way a placed part faces, as an angle.
    func facing(_ part: Part, in design: Design) -> Double {
        let footprint = design.footprint(of: part)!
        return (Arranger.facing(of: footprint, side: part.placement.side) + part.placement.rotation.degrees).truncatingRemainder(dividingBy: 360)
    }

    @Test func screwTerminalsFaceTheirWireEntriesOut() {
        #expect(Self.terminal.isHorizontalTerminalBlock && Self.terminal.entersFromTheSide)
        #expect(Arranger.facing(of: Self.terminal) == 270)
        // At the right edge it turns a quarter turn, entries toward +x.
        #expect(Arranger.edgeRotation(for: Self.terminal, edge: .right) == .degrees(90))
        #expect(Arranger.edgeRotation(for: Self.terminal, edge: .left) == .degrees(270))
        #expect(!Self.header.entersFromTheSide)
    }

    /// The boards in the reels: a terminal at the right edge with its
    /// entries toward the parts turns round, and stays at that edge.
    @Test func aTerminalFacingInwardTurnsAround() throws {
        var design = design(width: 45, height: 30)
        let terminal = Part(reference: "J2", library: LibraryReference(footprint: Self.terminal.id), placement: Placement(position: .mm(39.24, 15), rotation: .degrees(270)), origin: .ai)
        let header = Part(reference: "J3", library: LibraryReference(footprint: Self.header.id), placement: Placement(position: .mm(3, 15)), origin: .ai)
        design.parts = [terminal, header]
        #expect(facing(terminal, in: design) == 180)

        let turnedNames = design.turnEdgeConnectorsOutward()
        #expect(turnedNames == ["J2"])
        let turned = try #require(design.parts.first { $0.reference == "J2" })
        #expect(facing(turned, in: design) == 0)
        let courtyard = try #require(design.courtyard(of: turned)).bounds
        #expect(design.board.bounds.max.x - courtyard.max.x <= Design.edgeConnectorReach)
        #expect((turned.placement.position.y - .mm(15)).magnitude < .mm(6))
        // The vertical header already runs along its edge: it stays.
        #expect(design.parts.first { $0.reference == "J3" }?.placement == header.placement)

        // Facing out already, or placed by the user: left alone.
        let again = design.turnEdgeConnectorsOutward()
        #expect(again.isEmpty)
        design.parts[0].placement.rotation = .degrees(270)
        design.parts[0].origin = .user
        let users = design.turnEdgeConnectorsOutward()
        #expect(users.isEmpty)
    }

    /// A vertical battery socket at an edge with its pins running across
    /// it turns a quarter turn, so they run along it.
    @Test func aVerticalRowRunsAlongTheEdge() throws {
        var design = design(width: 28, height: 20)
        // The header's pins run along -y; turned 90° they run along x,
        // across the right edge.
        let socket = Part(reference: "J2", library: LibraryReference(footprint: Self.header.id), placement: Placement(position: .mm(23, 10), rotation: .degrees(90)), origin: .ai)
        design.parts = [socket]
        let gap = design.board.bounds.max.x - design.courtyard(of: socket)!.bounds.max.x
        #expect(gap <= Design.edgeConnectorReach)

        let turnedNames = design.turnEdgeConnectorsOutward()
        #expect(turnedNames == ["J2"])
        let turned = design.parts[0]
        let pads = design.padInstances().map(\.center)
        #expect((pads[0].x - pads[1].x).magnitude < .mm(0.01))
        let after = try #require(design.courtyard(of: turned)).bounds
        #expect(design.board.bounds.max.x - after.max.x <= gap + .mm(1))
    }

    /// Board 3 of the reels: the AI put the terminal's first pin at the
    /// middle of the right edge, so the terminal hung below it. It moves to
    /// the middle; a header alone on the left edge does too.
    @Test func aConnectorAloneAtAnEdgeIsCentered() throws {
        var design = design(width: 34, height: 20)
        design.parts = [
            Part(reference: "J2", library: LibraryReference(footprint: Self.terminal.id), placement: Placement(position: .mm(28.85, 9), rotation: .degrees(90)), origin: .ai),
            Part(reference: "J1", library: LibraryReference(footprint: Self.header.id), placement: Placement(position: .mm(2, 10)), origin: .ai),
            Part(reference: "R1", library: LibraryReference(footprint: Self.resistor.id), placement: Placement(position: .mm(15, 10)), origin: .ai),
        ]
        let before = try #require(design.courtyard(of: design.parts[0])).bounds
        #expect(abs(before.center.y.millimeters - 10) > 1)

        #expect(Set(design.centerEdgeConnectors()) == ["J2", "J1"])
        for part in design.parts where part.reference.hasPrefix("J") {
            let after = try #require(design.courtyard(of: part)).bounds
            #expect(abs(after.center.y.millimeters - 10) < 0.01, "\(part.reference)")
        }
        #expect(design.parts[0].placement.position.x == .mm(28.85))
        #expect(design.placementIssues().isEmpty)
        // Done again, nothing moves.
        #expect(design.centerEdgeConnectors().isEmpty)
    }

    /// A part of the user's in the way stops it short, a gap away; two
    /// connectors sharing an edge, and the user's own, stay where they are.
    @Test func centeringStopsShortAndLeavesSharedEdges() throws {
        var design = design(width: 34, height: 20)
        let terminal = Part(reference: "J2", library: LibraryReference(footprint: Self.terminal.id), placement: Placement(position: .mm(28.85, 9), rotation: .degrees(90)), origin: .ai)
        // Just below where the centred terminal's courtyard would end.
        let blocker = Part(reference: "R1", library: LibraryReference(footprint: Self.resistor.id), placement: Placement(position: .mm(30, 3.5)), origin: .user)
        design.parts = [terminal, blocker]
        #expect(design.centerEdgeConnectors() == ["J2"])
        let after = try #require(design.courtyard(of: design.parts[0])).bounds
        #expect(after.center.y.millimeters > 10.2 && after.center.y.millimeters < 11.6)
        #expect(after.min.y.millimeters >= 4.3 + 1 - 0.01)

        var shared = self.design(width: 34, height: 30)
        shared.parts = [
            Part(reference: "J2", library: LibraryReference(footprint: Self.terminal.id), placement: Placement(position: .mm(28.85, 4), rotation: .degrees(90)), origin: .ai),
            Part(reference: "J3", library: LibraryReference(footprint: Self.header.id), placement: Placement(position: .mm(32, 24), rotation: .degrees(90)), origin: .ai),
        ]
        #expect(shared.centerEdgeConnectors().isEmpty)

        var mine = self.design(width: 34, height: 20)
        mine.parts = [Part(reference: "J2", library: LibraryReference(footprint: Self.terminal.id), placement: Placement(position: .mm(28.85, 9), rotation: .degrees(90)), origin: .user)]
        #expect(mine.centerEdgeConnectors().isEmpty)
    }

    /// The AI's own small part in the way moves aside (along, or to the
    /// nearest free spot) so the connector reaches the middle.
    @Test func centeringMovesTheAIsSmallPartsAside() throws {
        var design = design(width: 34, height: 20)
        design.parts = [
            Part(reference: "J2", library: LibraryReference(footprint: Self.terminal.id), placement: Placement(position: .mm(28.85, 9), rotation: .degrees(90)), origin: .ai),
            Part(reference: "R1", library: LibraryReference(footprint: Self.resistor.id), placement: Placement(position: .mm(30, 3.5)), origin: .ai),
        ]
        #expect(design.centerEdgeConnectors() == ["J2"])
        let after = try #require(design.courtyard(of: design.parts[0])).bounds
        #expect(abs(after.center.y.millimeters - 10) < 0.01)
        #expect(design.parts[1].placement.position != .mm(30, 3.5))
        #expect(design.placementIssues().isEmpty)
    }

    /// Trimming the margins cuts as much from both ends of an edge whose
    /// connector is in its middle, so it stays there.
    @Test func trimmingKeepsACentredConnectorCentred() throws {
        var design = design(width: 34, height: 40)
        design.parts = [
            Part(reference: "J2", library: LibraryReference(footprint: Self.terminal.id), placement: Placement(position: .mm(28.85, 19), rotation: .degrees(90)), origin: .ai),
            // Low on the board: the top has more to spare than the bottom.
            Part(reference: "R1", library: LibraryReference(footprint: Self.resistor.id), placement: Placement(position: .mm(10, 6)), origin: .ai),
        ]
        _ = design.centerEdgeConnectors()
        let centred = try #require(design.courtyard(of: design.parts[0])).bounds
        #expect(abs(centred.center.y.millimeters - 20) < 0.01)
        let trimmed = design.trimEmptyMargins()
        #expect(trimmed)
        let bounds = design.board.bounds
        let after = try #require(design.courtyard(of: design.parts[0])).bounds
        #expect(bounds.height < .mm(40))
        #expect(abs((after.center.y - bounds.center.y).millimeters) < 0.01)
    }

    /// A board with its parts in the lower half loses the empty top; the
    /// corner holes come along, the parts keep their places relative to
    /// each other.
    @Test func emptyMarginsAreTrimmed() throws {
        var design = design(width: 40, height: 52)
        try DesignEdit.placeCornerHoles(inset: .mm(3.5), diameter: .mm(3.2)).apply(to: &design)
        design.parts = [
            Part(reference: "R1", library: LibraryReference(footprint: Self.resistor.id), placement: Placement(position: .mm(12, 10)), origin: .ai),
            Part(reference: "R2", library: LibraryReference(footprint: Self.resistor.id), placement: Placement(position: .mm(28, 22)), origin: .ai),
        ]
        let net = Net(name: "N", pins: [PinReference(part: design.parts[0].id, pad: "2"), PinReference(part: design.parts[1].id, pad: "1")])
        design.nets = [net]
        design.tracks = [Track(net: net.id, layer: .top, start: .mm(12.8, 10), end: .mm(27.2, 22), width: .mm(0.25))]

        let trimmed = design.trimEmptyMargins()
        #expect(trimmed)
        let bounds = design.board.bounds
        #expect(bounds.height < .mm(40) && bounds.width <= .mm(40))
        let r1 = design.parts[0].placement.position, r2 = design.parts[1].placement.position
        #expect(r2 - r1 == Point.mm(16, 12))
        #expect(design.tracks[0].start == r1 + Point.mm(0.8, 0))
        #expect(design.board.holes.count == 4)
        #expect(design.holesAreClear())
        #expect(design.board.holes.allSatisfy { bounds.contains($0.position) })

        // Nothing left to cut.
        let second = design.trimEmptyMargins()
        #expect(!second)
    }

    /// A board already filled, or with parts at every edge, stays.
    @Test func aFullBoardStays() throws {
        var design = design(width: 7, height: 5)
        design.parts = [Part(reference: "R1", library: LibraryReference(footprint: Self.resistor.id), placement: Placement(position: .mm(3.5, 2.5)), origin: .ai)]
        let trimmed = design.trimEmptyMargins()
        #expect(!trimmed)
        #expect(design.board.bounds.width == .mm(7))
    }

    /// A screw terminal facing into the board, or one in the middle of
    /// it, is flagged; turned out at its edge it's clean. Vertical headers
    /// plug from above and are never flagged.
    @Test func unreachableConnectorsAreFlagged() throws {
        var design = design(width: 45, height: 30)
        let inward = Part(reference: "J2", library: LibraryReference(footprint: Self.terminal.id), placement: Placement(position: .mm(39.24, 15), rotation: .degrees(270)), origin: .user)
        let header = Part(reference: "J3", library: LibraryReference(footprint: Self.header.id), placement: Placement(position: .mm(22, 15)), origin: .user)
        design.parts = [inward, header]
        let facingIn = design.connectorAccessIssues()
        #expect(facingIn.map(\.part) == [inward.id])
        #expect(facingIn.first?.message.contains("face into the board") == true)

        design.parts[0].placement.rotation = .degrees(90)
        #expect(design.connectorAccessIssues().isEmpty)

        design.parts[0].placement.position = .mm(20, 15)
        let middle = design.connectorAccessIssues()
        #expect(middle.count == 1)
        #expect(middle.first?.message.contains("Move it to an edge") == true)
    }

    /// Parts the AI spread to the corners of a board it sized come
    /// together: a chip and its capacitor keep their places around it, the
    /// terminal stays at its edge facing out, the holes keep to the corners,
    /// and nothing ends up overlapping.
    @Test func spreadPartsAreDrawnTogether() throws {
        var design = design(width: 60, height: 50)
        try DesignEdit.placeCornerHoles(inset: .mm(3.5), diameter: .mm(3.2)).apply(to: &design)
        design.parts = [
            Part(reference: "R1", library: LibraryReference(footprint: Self.resistor.id), placement: Placement(position: .mm(14, 38)), origin: .ai),
            Part(reference: "C1", library: LibraryReference(footprint: Self.resistor.id), placement: Placement(position: .mm(14, 36)), origin: .ai),
            Part(reference: "R2", library: LibraryReference(footprint: Self.resistor.id), placement: Placement(position: .mm(46, 14)), origin: .ai),
            Part(reference: "J1", library: LibraryReference(footprint: Self.terminal.id), placement: Placement(position: .mm(54.24, 25), rotation: .degrees(90)), origin: .ai),
        ]
        design.texts = [BoardText(text: "IN", position: .mm(46, 11), height: .mm(1), origin: .ai)]
        let before = design.board.bounds
        let pair = design.parts[1].placement.position - design.parts[0].placement.position
        let note = design.texts[0].position - design.parts[2].placement.position
        #expect(design.placementIssues().isEmpty)

        let compacted = design.compactParts()
        #expect(compacted)
        let after = design.board.bounds
        #expect(after.width < before.width * 0.85 && after.height < before.height * 0.85)
        #expect(design.parts[1].placement.position - design.parts[0].placement.position == pair)
        // R2's note came with it.
        #expect(design.texts[0].position - design.parts[2].placement.position == note)
        let terminal = try #require(design.courtyard(of: design.parts[3])).bounds
        #expect(after.max.x - terminal.max.x <= Design.edgeConnectorReach)
        #expect(facing(design.parts[3], in: design) == 0)
        #expect(design.placementIssues().isEmpty)
        #expect(design.holesAreClear())
        #expect(design.partDensity() <= 0.6)

        // Routed already, or placed by the user: left alone.
        var placed = self.design(width: 60, height: 50)
        placed.parts = [Part(reference: "R1", library: LibraryReference(footprint: Self.resistor.id), placement: Placement(position: .mm(14, 38)), origin: .user)]
        let users = placed.compactParts()
        #expect(!users)
    }
}
