import Synchronization
import Foundation
import PCBCore
import PCBLibrary
import Testing
@testable import PCBAI

/// The AI's board notes, and the connector labels the board pipeline adds.
struct BoardTextToolTests {
    let library = MockNetworkTests.CircuitDesignerTests.library

    /// An MCU wired to a two-pin power connector.
    func wiredBoard() throws -> Design {
        var design = Design(board: .rectangular(width: .mm(50), height: .mm(30)))
        try DesignEdit.place(library.part(id: "mcu")!, at: Placement(position: .mm(30, 15))).apply(to: &design)
        try DesignEdit.place(library.part(id: "conn")!, at: Placement(position: .mm(10, 15))).apply(to: &design)
        let u1 = design.parts[0].id, j1 = design.parts[1].id
        design.nets = [
            Net(name: "+5V", netClass: .power, pins: [PinReference(part: u1, pad: "1"), PinReference(part: j1, pad: "1")]),
            Net(name: "GND", netClass: .ground, pins: [PinReference(part: u1, pad: "2"), PinReference(part: j1, pad: "2")]),
        ]
        return design
    }

    @Test func addsANoteBesideAPartOrAtAPoint() throws {
        let session = CircuitSession(design: try wiredBoard(), library: library)
        let beside = session.handle(name: "add_text", input: ["text": "LOW VOLTAGE ONLY", "near": "J1", "x": nil, "y": nil, "side": "top", "height_mm": nil, "rotation": nil])
        #expect(!beside.isError)
        let note = try #require(session.design.texts.first)
        #expect(note.text == "LOW VOLTAGE ONLY" && note.origin == .ai && note.height == .mm(1))
        #expect(session.design.textIssues().isEmpty)

        let placed = session.handle(name: "add_text", input: ["text": "5V IN", "near": nil, "x": 40, "y": 5, "side": "bottom", "height_mm": 2, "rotation": nil])
        #expect(!placed.isError)
        let second = try #require(session.design.texts.last)
        #expect(second.position == .mm(40, 5) && second.side == .bottom && second.height == .mm(2))

        // Nowhere to put it, or nothing to say: an error back to the AI.
        #expect(session.handle(name: "add_text", input: ["text": "X", "near": nil, "x": nil, "y": nil, "side": "top", "height_mm": nil, "rotation": nil]).isError)
        #expect(session.handle(name: "add_text", input: ["text": "  ", "near": "J1", "x": nil, "y": nil, "side": "top", "height_mm": nil, "rotation": nil]).isError)
        #expect(session.handle(name: "add_text", input: ["text": "X", "near": "Q9", "x": nil, "y": nil, "side": "top", "height_mm": nil, "rotation": nil]).isError)
        #expect(session.design.texts.count == 2)
    }

    /// A note turned to read upward fits a gap too narrow for it level.
    @Test func printsANoteTurned() throws {
        let session = CircuitSession(design: try wiredBoard(), library: library)
        let turned = session.handle(name: "add_text", input: ["text": "BOOT", "near": nil, "x": 1.5, "y": 25, "side": "top", "height_mm": nil, "rotation": 90])
        #expect(!turned.isError && turned.text.contains("upward"))
        let note = try #require(session.design.texts.first)
        #expect(note.rotation == .degrees(90))
        #expect(note.bounds.width < .mm(1.5) && note.bounds.height > .mm(2.5))
        // Level, the same note runs off the edge.
        #expect(session.handle(name: "add_text", input: ["text": "RESET", "near": nil, "x": 1.5, "y": 10, "side": "top", "height_mm": nil, "rotation": nil]).isError)
        // Any angle.
        let slanted = session.handle(name: "add_text", input: ["text": "RST", "near": nil, "x": 30, "y": 25, "side": "top", "height_mm": nil, "rotation": 45])
        #expect(!slanted.isError && slanted.text.contains("45°"))
    }

    /// A note that would run past the edge or over pads isn't printed: the
    /// AI hears why and tries elsewhere, so none is left for the user.
    @Test func refusesANoteOffTheBoardOrOverPads() throws {
        let session = CircuitSession(design: try wiredBoard(), library: library)
        let offEdge = session.handle(name: "add_text", input: ["text": "LOW VOLTAGE ONLY 30V DC MAX", "near": nil, "x": 49, "y": 15, "side": "top", "height_mm": 2, "rotation": nil])
        #expect(offEdge.isError && offEdge.text.contains("board edge"))
        // J1 sits at (10, 15).
        let overPads = session.handle(name: "add_text", input: ["text": "POWER IN", "near": nil, "x": 10, "y": 15, "side": "top", "height_mm": nil, "rotation": nil])
        #expect(overPads.isError && overPads.text.contains("pads"))
        #expect(session.design.texts.isEmpty)
        // Over a note already printed.
        #expect(!session.handle(name: "add_text", input: ["text": "30V DC 4A MAX", "near": nil, "x": 30, "y": 25, "side": "top", "height_mm": nil, "rotation": nil]).isError)
        let overNote = session.handle(name: "add_text", input: ["text": "LOW VOLTAGE ONLY", "near": nil, "x": 30, "y": 25, "side": "top", "height_mm": nil, "rotation": nil])
        #expect(overNote.isError && overNote.text.contains("printed over"))
        #expect(session.design.texts.map(\.text) == ["30V DC 4A MAX"])
        // On U1 (at 30, 15): over its pads, and hidden once built.
        let underPart = session.handle(name: "add_text", input: ["text": "HI", "near": nil, "x": 30, "y": 15, "side": "top", "height_mm": nil, "rotation": nil])
        #expect(underPart.isError && underPart.text.contains("U1"), "\(underPart.text)")
    }

    /// The AI can take any unlocked text off: its notes, pin labels, the
    /// user's text when they ask; one of several alike by where it is.
    /// Locked text stays.
    @Test func removesTextButNotLockedText() throws {
        var design = try wiredBoard()
        let j1 = design.parts[1].id
        let style = (height: Length.mm(1), stroke: BoardText.strokeWidth(forHeight: .mm(1)))
        try DesignEdit.addText(BoardText(text: "MY NOTE", position: .mm(40, 25), side: .top, height: style.height, strokeWidth: style.stroke)).apply(to: &design)
        try DesignEdit.addText(BoardText(text: "KEEP", position: .mm(40, 30), side: .top, height: style.height, strokeWidth: style.stroke, locked: true)).apply(to: &design)
        var label = BoardText(text: "+", position: .mm(10, 25), side: .top, height: style.height, strokeWidth: style.stroke, origin: .ai)
        label.pin = PinReference(part: j1, pad: "1")
        try DesignEdit.addText(label).apply(to: &design)
        try DesignEdit.addText(BoardText(text: "+", position: .mm(45, 5), side: .top, height: style.height, strokeWidth: style.stroke, origin: .ai)).apply(to: &design)
        let session = CircuitSession(design: design, library: library)

        #expect(session.handle(name: "remove_text", input: ["text": "KEEP"]).isError)
        #expect(session.handle(name: "remove_text", input: ["text": "NOPE"]).isError)
        #expect(!session.handle(name: "remove_text", input: ["text": "my note"]).isError)
        // The "+" near (44, 6), not the pin label.
        #expect(!session.handle(name: "remove_text", input: ["text": "+", "at_x": 44, "at_y": 6]).isError)
        #expect(session.design.texts.map(\.text).sorted() == ["+", "KEEP"])
        #expect(session.design.texts.first { $0.text == "+" }?.pin != nil)
    }

    /// edit_text rewords, moves, turns and resizes a text, keeping whose it
    /// is; one that would be spoiled is left as it was.
    @Test func editsAnyText() throws {
        var design = try wiredBoard()
        try DesignEdit.addText(BoardText(text: "B", position: .mm(40, 25), side: .top, height: .mm(1), strokeWidth: BoardText.strokeWidth(forHeight: .mm(1)), origin: .ai)).apply(to: &design)
        let session = CircuitSession(design: design, library: library)
        func edit(_ changes: [String: JSONValue]) -> CircuitSession.Outcome {
            var input: [String: JSONValue] = ["text": "B"]
            for (key, value) in changes { input[key] = value }
            return session.handle(name: "edit_text", input: .object(input))
        }
        let turned = edit(["new_text": "BOOT", "x": 1.5, "y": 25, "rotation": 90])
        #expect(!turned.isError && turned.text.contains("upward"), "\(turned.text)")
        let text = try #require(session.design.texts.first)
        #expect(text.text == "BOOT" && text.rotation == .degrees(90) && text.position == .mm(1.5, 25) && text.origin == .ai)
        // Level, it runs off the edge: refused, and left turned.
        let level = edit(["text": "BOOT", "rotation": 0])
        #expect(level.isError && level.text.contains("edge"), "\(level.text)")
        #expect(session.design.texts.first?.rotation == .degrees(90))
        #expect(!edit(["text": "BOOT", "x": 40, "y": 25, "rotation": 0, "height_mm": 2, "side": "bottom"]).isError)
        let moved = try #require(session.design.texts.first)
        #expect(moved.height == .mm(2) && moved.side == .bottom && moved.rotation == .zero)
        #expect(edit(["text": "BOOT"]).isError, "nothing to change")
        // The brief lists it.
        #expect(session.brief().contains("\"BOOT\" at (40, 25), bottom, 2 mm, a note you printed"))
    }

    /// The double-check's footnote names the parts its fixing moved: the
    /// AI's reply, written before, would still say where they were.
    @Test func doubleCheckSaysWhatItMoved() throws {
        let before = try wiredBoard()
        var after = before
        after.parts[0].placement.position = .mm(32, 15.5)
        after.parts[1].placement.side = .bottom
        let changes = DoubleCheck.partChanges(from: before, to: after)
        #expect(changes == ["put J1 on the bottom side at (10, 15)", "moved U1 to (32, 15.5)"])
        var check = DoubleCheck()
        check.found = ["a", "b"]
        check.changes = changes
        #expect(check.summary == "Double-checked: fixed all 2 problems the checks found. Doing so, it put J1 on the bottom side at (10, 15) and moved U1 to (32, 15.5).")
        #expect(DoubleCheck.partChanges(from: before, to: before).isEmpty)
    }

    /// Start labels the connector's pins once the board is routed and
    /// checked: "+" and "−" at a two-pin power input.
    @Test func startLabelsConnectorPins() async throws {
        let design = try wiredBoard()
        let outcome = try #require(try await StartPipeline.run(
            Design(board: design.board),
            complete: { _ in (CircuitResult(design: design, summary: "", notes: [], addedParts: []), ClaudeUsage()) },
            revise: { _, _ in throw ClaudeError.overloaded },
            status: { _ in },
            routingProgress: { _ in }
        ))
        let j1 = try #require(outcome.design.parts.first { $0.reference == "J1" })
        let labels = outcome.design.texts.filter { $0.pin?.part == j1.id }
        #expect(labels.sorted { $0.pin!.pad < $1.pin!.pad }.map(\.text) == ["+", "−"])
        #expect(labels.allSatisfy { $0.origin == .ai })
    }

    /// Start hands over the wired board before routing, unrouted, so it can
    /// be kept if routing is cut off.
    @Test func startHandsOverTheWiredBoardBeforeRouting() async throws {
        let design = try wiredBoard()
        let handed = Mutex<Design?>(nil)
        _ = try await StartPipeline.run(
            Design(board: design.board),
            complete: { _ in (CircuitResult(design: design, summary: "", notes: [], addedParts: []), ClaudeUsage()) },
            revise: { _, _ in throw ClaudeError.overloaded },
            status: { _ in },
            routingProgress: { _ in },
            wired: { board, _ in handed.withLock { $0 = board } }
        )
        let wired = try #require(handed.withLock { $0 })
        #expect(wired.nets.count == design.nets.count && wired.tracks.isEmpty)
    }
}
