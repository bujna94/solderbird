import Foundation
import Testing
@testable import PCBCore

/// A 2 × 1 mm two-pad part with a 3 × 2 mm courtyard, centered on its origin.
func testLibraryPart(prefix: String = "R") -> LibraryPart {
    let footprint = Footprint(
        id: "Test:Chip_2x1",
        pads: [
            Pad(number: "1", kind: .smd, shape: .rectangle, position: .mm(-0.75, 0), size: .mm(0.5, 1)),
            Pad(number: "2", kind: .smd, shape: .rectangle, position: .mm(0.75, 0), size: .mm(0.5, 1)),
        ],
        courtyard: .rectangle(Rect(.mm(-1.5, -1), .mm(1.5, 1))),
        height: .mm(0.5)
    )
    return LibraryPart(id: "test-chip", name: "Test Chip", summary: "", category: .passives, referencePrefix: prefix, footprint: footprint, value: "10k")
}

struct PartPlacementTests {
    @Test func placeAssignsReferencesAndStoresFootprint() throws {
        var design = Design()
        try DesignEdit.place(testLibraryPart(), at: Placement(position: .mm(10, 10))).apply(to: &design)
        try DesignEdit.place(testLibraryPart(), at: Placement(position: .mm(20, 10))).apply(to: &design)
        #expect(design.parts.map(\.reference) == ["R1", "R2"])
        #expect(design.footprints.keys.sorted() == ["Test:Chip_2x1"])
        #expect(design.parts.first?.value == "10k")
    }

    @Test func nextReferenceFillsGaps() {
        let library = LibraryReference(footprint: "x")
        let design = Design(parts: [
            Part(reference: "C1", library: library),
            Part(reference: "C3", library: library),
            Part(reference: "CN1", library: library),
        ])
        #expect(design.nextReference(prefix: "C") == "C2")
        #expect(design.nextReference(prefix: "U") == "U1")
    }

    @Test func rotateAndFlip() throws {
        var design = Design()
        let id = ID<Part>()
        try DesignEdit.place(testLibraryPart(), at: Placement(position: .mm(10, 10), rotation: .degrees(30)), id: id).apply(to: &design)
        try DesignEdit.rotateParts([id], by: .degrees(90)).apply(to: &design)
        #expect(design.part(id)?.placement.rotation == .degrees(120))
        try DesignEdit.flipParts([id]).apply(to: &design)
        #expect(design.part(id)?.placement.side == .bottom)
        #expect(design.part(id)?.placement.rotation == .degrees(240))
        try DesignEdit.moveParts([id], by: .mm(1, -2)).apply(to: &design)
        #expect(design.part(id)?.placement.position == .mm(11, 8))
    }

    @Test func removingTheLastUserOfAFootprintDropsIt() throws {
        var design = Design()
        let id = ID<Part>()
        try DesignEdit.place(testLibraryPart(), at: Placement(position: .mm(10, 10)), id: id).apply(to: &design)
        try DesignEdit.removeParts([id]).apply(to: &design)
        #expect(design.footprints.isEmpty)
    }

    @Test func placementIssues() throws {
        var design = Design(board: .rectangular(width: .mm(50), height: .mm(30)))
        try DesignEdit.placeCornerHoles(inset: .mm(4), diameter: .mm(3.2)).apply(to: &design)
        let inside = ID<Part>(), overlapping = ID<Part>(), outside = ID<Part>(), overHole = ID<Part>(), underneath = ID<Part>()
        let part = testLibraryPart()
        try DesignEdit.place(part, at: Placement(position: .mm(25, 15)), id: inside).apply(to: &design)
        try DesignEdit.place(part, at: Placement(position: .mm(26, 15)), id: overlapping).apply(to: &design)
        try DesignEdit.place(part, at: Placement(position: .mm(25, 15), side: .bottom), id: underneath).apply(to: &design)
        try DesignEdit.place(part, at: Placement(position: .mm(49.5, 15)), id: outside).apply(to: &design)
        try DesignEdit.place(part, at: Placement(position: .mm(6, 6)), id: overHole).apply(to: &design)

        let issues = design.placementIssues()
        #expect(issues.contains(.partsOverlap(inside, overlapping)))
        #expect(issues.contains(.partOutsideBoard(outside)))
        #expect(issues.contains { if case .partOverHole(overHole, _) = $0 { true } else { false } })
        #expect(!issues.contains { $0.parts.contains(underneath) })
        #expect(issues.count == 3)
    }

    @Test func aPartAgainstTheEdgeIsOnTheBoardOnEverySide() throws {
        var design = Design(board: .rectangular(width: .mm(50), height: .mm(30)))
        // The courtyard is 3 × 2 mm: flush with each edge in turn.
        for position in [Point.mm(1.5, 15), .mm(48.5, 15), .mm(25, 1), .mm(25, 29)] {
            try DesignEdit.place(testLibraryPart(), at: Placement(position: position)).apply(to: &design)
        }
        #expect(design.placementIssues().isEmpty)
    }

    @Test func aPartAcrossANotchIsOffTheBoard() throws {
        // A board with a 2 mm slot cut in from the top edge; the part
        // straddles it with all four corners on the board.
        var design = Design(board: .rectangular(width: .mm(50), height: .mm(30)))
        design.board.outline = .custom(Contour(start: .zero, segments: [
            .line(to: .mm(50, 0)), .line(to: .mm(50, 30)), .line(to: .mm(26, 30)), .line(to: .mm(26, 10)),
            .line(to: .mm(24, 10)), .line(to: .mm(24, 30)), .line(to: .mm(0, 30)), .line(to: .zero),
        ]))
        let across = ID<Part>(), beside = ID<Part>()
        try DesignEdit.place(testLibraryPart(), at: Placement(position: .mm(25, 20)), id: across).apply(to: &design)
        try DesignEdit.place(testLibraryPart(), at: Placement(position: .mm(22.5, 25)), id: beside).apply(to: &design)
        #expect(design.placementIssues() == [.partOutsideBoard(across)])
    }

    @Test func aFootprintWithNoCourtyardCoversItsTurnedPads() {
        // A 0.5 × 3 mm pad turned a quarter lies 3 mm wide, not 0.5.
        let footprint = Footprint(id: "Test:Turned", pads: [
            Pad(number: "1", kind: .smd, shape: .rectangle, position: .zero, rotation: .degrees(90), size: .mm(0.5, 3)),
        ])
        let bounds = footprint.outline.bounds
        #expect(abs((bounds.max.x - bounds.min.x).millimeters - 3) < 0.001)
        #expect(abs((bounds.max.y - bounds.min.y).millimeters - 0.5) < 0.001)
    }

    @Test func partsUnderPinsFromTheOtherSideAreFlagged() throws {
        var design = Design(board: .rectangular(width: .mm(50), height: .mm(30)))
        // A through-hole pin and an exposed pad with copper on the back.
        let header = LibraryPart(id: "test-header", name: "Header", summary: "", category: .connectors, referencePrefix: "J", footprint: Footprint(
            id: "Test:Header",
            pads: [
                Pad(number: "1", kind: .throughHole, shape: .circle, position: .mm(-3, 0), size: .mm(1.7, 1.7), drill: Pad.Drill(size: .mm(1, 1))),
                Pad(number: "2", kind: .smd, shape: .rectangle, position: .mm(3, 0), size: .mm(2, 2), side: .bottom),
            ],
            courtyard: .rectangle(Rect(.mm(-5, -2), .mm(5, 2)))
        ))
        let header1 = ID<Part>(), underPin = ID<Part>(), underPad = ID<Part>(), clear = ID<Part>()
        try DesignEdit.place(header, at: Placement(position: .mm(25, 15)), id: header1).apply(to: &design)
        try DesignEdit.place(testLibraryPart(), at: Placement(position: .mm(22, 15), side: .bottom), id: underPin).apply(to: &design)
        try DesignEdit.place(testLibraryPart(), at: Placement(position: .mm(28, 15), side: .bottom), id: underPad).apply(to: &design)
        // Under the header's body, between its pins: allowed.
        try DesignEdit.place(testLibraryPart(), at: Placement(position: .mm(25, 22), side: .bottom), id: clear).apply(to: &design)

        let issues = design.placementIssues()
        #expect(issues.contains(.partOverPins(underPin, header1)))
        #expect(issues.contains(.partOverPins(underPad, header1)))
        #expect(issues.count == 2)
        #expect(issues[0].message(in: design) == "R1 covers pins of J1 that come through to its side.")
    }

    @Test func padContourFollowsRotation() {
        let pad = Pad(number: "1", kind: .smd, shape: .rectangle, position: .mm(1, 0), rotation: .degrees(90), size: .mm(2, 1))
        #expect(pad.contour.bounds == Rect(.mm(0.5, -1), .mm(1.5, 1)))
    }

    @Test func mirroredContourKeepsArcsOnTheSameCircle() {
        let circle = Contour.circle(center: .mm(1, 0), radius: .mm(1))
        let mirrored = circle.transformed(by: Placement(side: .bottom))
        #expect(abs(mirrored.area - Double.pi) < 0.001)
        #expect(mirrored.contains(.mm(-1, 0)))
    }

    @Test func contourIntersection() {
        let a = Contour.rectangle(Rect(.mm(0, 0), .mm(10, 10)))
        #expect(a.intersects(.rectangle(Rect(.mm(5, 5), .mm(15, 15)))))
        #expect(a.intersects(.rectangle(Rect(.mm(2, 2), .mm(3, 3)))))
        #expect(a.intersects(.rectangle(Rect(.mm(10, 0), .mm(20, 10)))))
        #expect(!a.intersects(.rectangle(Rect(.mm(11, 0), .mm(20, 10)))))
        #expect(!a.intersects(.circle(center: .mm(12, 12), radius: .mm(2))))
    }
}

struct MeshAssetTests {
    let mesh = MeshAsset(submeshes: [
        .init(
            name: "body",
            material: .init(red: 0.1, green: 0.1, blue: 0.1, metallic: 0, roughness: 0.6),
            positions: [[0, 0, 0], [1, 0, 0], [0, 1, 0]],
            normals: [[0, 0, 1], [0, 0, 1], [0, 0, 1]],
            indices: [0, 1, 2]
        ),
        .init(
            name: "pins",
            material: .init(red: 0.8, green: 0.8, blue: 0.8, metallic: 1, roughness: 0.3),
            positions: [[0, 0, 1], [2, 0, 1], [0, 3, 1.5]],
            normals: [[0, 0, 1], [0, 0, 1], [0, 0, 1]],
            indices: [0, 1, 2]
        ),
    ])

    @Test func roundTrip() throws {
        #expect(try MeshAsset(data: mesh.encoded()) == mesh)
    }

    @Test func bounds() throws {
        let bounds = try #require(mesh.bounds)
        #expect(bounds.min == [0, 0, 0])
        #expect(bounds.max == [2, 3, 1.5])
    }

    @Test func rejectsBadData() {
        #expect(throws: MeshAsset.DecodingError.notAMesh) { try MeshAsset(data: Data("nope".utf8)) }
        #expect(throws: MeshAsset.DecodingError.truncated) { try MeshAsset(data: mesh.encoded().dropLast(5)) }
        // A count far beyond what the file holds: refused, not taken as a size.
        var damaged = mesh.encoded()
        let vertexCount = 12 + 4 + mesh.submeshes[0].name.utf8.count + 24
        damaged.replaceSubrange(vertexCount..<(vertexCount + 4), with: [0xFF, 0xFF, 0xFF, 0xFF])
        #expect(throws: MeshAsset.DecodingError.truncated) { try MeshAsset(data: damaged) }
    }
}
