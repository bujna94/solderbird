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
        #expect(session.handle(name: "add_text", input: ["text": "RST", "near": nil, "x": 30, "y": 25, "side": "top", "height_mm": nil, "rotation": 45]).isError)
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

    /// The AI can take back its own notes, never the user's or the pin labels.
    @Test func removesOnlyItsOwnNotes() throws {
        var design = try wiredBoard()
        let j1 = design.parts[1].id
        try DesignEdit.addText(BoardText(text: "MY NOTE", position: .mm(40, 25), side: .top, height: .mm(1), strokeWidth: BoardText.strokeWidth(forHeight: .mm(1)))).apply(to: &design)
        var label = BoardText(text: "+", position: .mm(10, 25), side: .top, height: .mm(1), strokeWidth: BoardText.strokeWidth(forHeight: .mm(1)), origin: .ai)
        label.pin = PinReference(part: j1, pad: "1")
        try DesignEdit.addText(label).apply(to: &design)
        let session = CircuitSession(design: design, library: library)
        #expect(!session.handle(name: "add_text", input: ["text": "COM NO NC", "near": nil, "x": 40, "y": 5, "side": "top", "height_mm": nil, "rotation": nil]).isError)

        #expect(session.handle(name: "remove_text", input: ["text": "MY NOTE"]).isError)
        #expect(session.handle(name: "remove_text", input: ["text": "+"]).isError)
        let removed = session.handle(name: "remove_text", input: ["text": "com no nc"])
        #expect(!removed.isError)
        #expect(session.design.texts.map(\.text).sorted() == ["+", "MY NOTE"])
        #expect(session.handle(name: "remove_text", input: ["text": "COM NO NC"]).isError)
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
