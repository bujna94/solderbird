import Testing
@testable import PCBCore

/// Each part's name is printed beside it, where nothing hides or cuts it.
struct PartNameTests {
    @Test func namesSitAboveTheirPartsClearOfEverything() throws {
        let design = PinLabelTests.board()
        let names = design.partNames()
        #expect(names.count == design.parts.count)
        let r1 = try #require(design.parts.first { $0.reference == "R1" })
        let name = try #require(names[r1.id]?.text)
        #expect(name.text == "R1")
        #expect(name.height == BoardText.defaultHeight)
        #expect(name.rotation == .zero)
        // Above the part, centered on it.
        let courtyard = try #require(design.courtyard(of: r1)?.bounds)
        #expect(name.bounds.min.y >= courtyard.max.y)
        #expect(name.position.x == courtyard.center.x)
        // Clear of everything else, the other names included.
        for (id, other) in names {
            var printed = design
            printed.texts = names.filter { $0.key != id }.map { $0.value.text }
            let obstacles = LabelObstacles(design: printed)
            #expect(obstacles.parts(under: other.text.bounds, side: other.text.side).allSatisfy { $0 == id })
            #expect(!obstacles.spoils(other.text.bounds, side: other.text.side), "\(other.text.text)")
        }
    }

    /// A part with text where its name would go has it below instead; one
    /// boxed in on every side goes without.
    @Test func namesMakeRoomOrGoWithout() throws {
        var design = PinLabelTests.board()
        let r1 = try #require(design.parts.first { $0.reference == "R1" })
        let courtyard = try #require(design.courtyard(of: r1)?.bounds)
        design.texts = [BoardText(text: "NOTE", position: Point(x: courtyard.center.x, y: courtyard.max.y + .mm(0.8)))]
        let below = try #require(design.partNames()[r1.id]?.text)
        #expect(below.bounds.max.y <= courtyard.min.y)

        design.board = .rectangular(width: courtyard.width + .mm(0.3), height: courtyard.height + .mm(0.3))
        design.parts = [r1]
        design.parts[0].placement.position = Point(x: courtyard.width / 2 + .mm(0.15), y: courtyard.height / 2 + .mm(0.15))
        design.texts = []
        #expect(design.partNames()[r1.id] == nil)
    }

    /// The name follows its part while it's dragged.
    @Test func nameFollowsItsPart() throws {
        let design = PinLabelTests.board()
        let r1 = try #require(design.parts.first { $0.reference == "R1" })
        let name = try #require(design.partNames()[r1.id])
        var moved = r1.placement
        moved.position = moved.position + .mm(3, 1)
        #expect(name.text(at: moved)?.position == name.text.position + .mm(3, 1))
        moved.side = BoardSide.bottom
        #expect(name.text(at: moved) == nil)
    }

    /// An AI note a moved part now covers moves clear; the user's text stays.
    @Test func aiNotesMoveClearWhenPartsMove() throws {
        var design = PinLabelTests.board()
        let r1 = try #require(design.parts.first { $0.reference == "R1" })
        let note = BoardText(text: "3V3 ONLY", position: .mm(45, 10), origin: .ai)
        let mine = BoardText(text: "MINE", position: .mm(45, 14))
        design.texts = [note, mine]
        try DesignEdit(name: "Move") { $0.parts[$0.parts.firstIndex { $0.id == r1.id }!].placement.position = .mm(45, 11) }.apply(to: &design)
        let after: [String: BoardText] = Dictionary(uniqueKeysWithValues: design.texts.map { ($0.text, $0) })
        #expect(after["3V3 ONLY"]?.position != note.position)
        #expect(design.partsUnder(try #require(after["3V3 ONLY"])).isEmpty)
        #expect(after["MINE"]?.position == mine.position)
    }
}
