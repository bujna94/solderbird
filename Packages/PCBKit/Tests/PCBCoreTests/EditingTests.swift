import Foundation
import Testing
@testable import PCBCore

struct DesignEditTests {
    let led = Part(reference: "D1", library: LibraryReference(footprint: "LED_SMD:LED_0603_1608Metric"))

    func designWithNet() -> (Design, Net) {
        let resistor = Part(reference: "R1", library: LibraryReference(footprint: "Resistor_SMD:R_0603_1608Metric"))
        let net = Net(name: "LED_K", pins: [PinReference(part: led.id, pad: "1"), PinReference(part: resistor.id, pad: "2")])
        return (Design(parts: [led, resistor], nets: [net]), net)
    }

    @Test func setOutlineRejectsInvalidSizes() {
        var design = Design()
        let original = design
        #expect(throws: DesignEditError.self) {
            try DesignEdit.setOutline(.rectangle(width: .zero, height: .mm(10), cornerRadius: .zero)).apply(to: &design)
        }
        #expect(throws: DesignEditError.self) {
            try DesignEdit.setOutline(.rectangle(width: .mm(10), height: .mm(10), cornerRadius: .mm(6))).apply(to: &design)
        }
        #expect(throws: DesignEditError.self) {
            try DesignEdit.setOutline(.rectangle(width: .mm(2500), height: .mm(10), cornerRadius: .zero)).apply(to: &design)
        }
        #expect(design == original)
    }

    @Test func resizingKeepsHolesAtTheirCorners() throws {
        var design = Design.Examples.cm5MotorController
        try DesignEdit.setOutline(.rectangle(width: .mm(150), height: .mm(120), cornerRadius: .mm(1))).apply(to: &design)
        #expect(design.board.holes.map(\.position) == [.mm(10, 10), .mm(140, 10), .mm(140, 110), .mm(10, 110)])
        #expect(design.board.validate().isEmpty)
    }

    @Test func placeCornerHolesReplacesExistingHoles() throws {
        var design = Design(board: .rectangular(width: .mm(200), height: .mm(100)))
        try DesignEdit.addMountingHoles([MountingHole(position: .mm(50, 50), diameter: .mm(2))]).apply(to: &design)
        try DesignEdit.placeCornerHoles(inset: .mm(10), diameter: .mm(3.2)).apply(to: &design)
        #expect(design.board.holes.map(\.position) == [.mm(10, 10), .mm(190, 10), .mm(190, 90), .mm(10, 90)])
    }

    @Test func updateAndRemoveMountingHole() throws {
        var design = Design()
        let hole = MountingHole(position: .mm(5, 5), diameter: .mm(3.2))
        try DesignEdit.addMountingHoles([hole]).apply(to: &design)
        try DesignEdit.updateMountingHole(hole.id) { $0.position = .mm(6, 6) }.apply(to: &design)
        #expect(design.board.holes.first?.position == .mm(6, 6))
        try DesignEdit.removeMountingHoles([hole.id]).apply(to: &design)
        #expect(design.board.holes.isEmpty)
        #expect(throws: DesignEditError.holeNotFound(hole.id)) {
            try DesignEdit.removeMountingHoles([hole.id]).apply(to: &design)
        }
    }

    @Test func addPartRejectsDuplicates() throws {
        var design = Design()
        try DesignEdit.addPart(led).apply(to: &design)
        #expect(throws: DesignEditError.duplicatePart(led.id)) {
            try DesignEdit.addPart(led).apply(to: &design)
        }
        #expect(design.parts.count == 1)
    }

    @Test func lockedPartsCantBeMovedOrDeleted() throws {
        var (design, _) = designWithNet()
        try DesignEdit.setPartLocked(led.id, true).apply(to: &design)
        let locked = design
        #expect(throws: DesignEditError.partLocked(led.id)) {
            try DesignEdit.movePart(led.id, to: Placement(position: .mm(5, 5))).apply(to: &design)
        }
        #expect(throws: DesignEditError.partLocked(led.id)) {
            try DesignEdit.removePart(led.id).apply(to: &design)
        }
        #expect(design == locked)
    }

    @Test func removePartDisconnectsItsPins() throws {
        var (design, net) = designWithNet()
        try DesignEdit.removePart(led.id).apply(to: &design)
        #expect(design.part(led.id) == nil)
        #expect(design.nets.first { $0.id == net.id }?.pins.map(\.pad) == ["2"])
    }

    @Test func chooseValidatesTheOption() throws {
        var design = Design.Examples.cm5MotorController
        try DesignEdit.choose("plated-ground", for: "mounting-hole-size").apply(to: &design)
        #expect(design.intent.decisions.first?.effectiveChoice == "plated-ground")
        #expect(throws: DesignEditError.self) {
            try DesignEdit.choose("nonsense", for: "mounting-hole-size").apply(to: &design)
        }
        try DesignEdit.choose(nil, for: "mounting-hole-size").apply(to: &design)
        #expect(design.intent.decisions.first?.effectiveChoice == "m3-clearance")
    }
}

@MainActor
final class TestDocument: DesignContainer {
    var design = Design()
}

@MainActor
struct UndoTests {
    func makeUndoManager() -> UndoManager {
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        return undoManager
    }

    func perform(_ edit: DesignEdit, on document: TestDocument, _ undoManager: UndoManager) throws {
        undoManager.beginUndoGrouping()
        defer { undoManager.endUndoGrouping() }
        try document.perform(edit, undoManager: undoManager)
    }

    @Test func undoAndRedoRestoreEachStep() throws {
        let document = TestDocument()
        let undoManager = makeUndoManager()
        let initial = document.design

        try perform(.setOutline(.rectangle(width: .mm(200), height: .mm(100), cornerRadius: .zero)), on: document, undoManager)
        let resized = document.design
        try perform(.placeCornerHoles(inset: .mm(10), diameter: .mm(3.2)), on: document, undoManager)
        let withHoles = document.design

        #expect(undoManager.undoActionName == "Place Corner Holes")
        undoManager.undo()
        #expect(document.design == resized)
        #expect(undoManager.undoActionName == "Change Board Shape")
        undoManager.undo()
        #expect(document.design == initial)
        #expect(!undoManager.canUndo)

        undoManager.redo()
        #expect(document.design == resized)
        undoManager.redo()
        #expect(document.design == withHoles)
        #expect(!undoManager.canRedo)
    }

    @Test func failedEditRegistersNothing() {
        let document = TestDocument()
        let undoManager = makeUndoManager()
        // No undo group is open, so any registration would raise an exception.
        #expect(throws: DesignEditError.self) {
            try document.perform(.setOutline(.rectangle(width: .zero, height: .zero, cornerRadius: .zero)), undoManager: undoManager)
        }
        #expect(!undoManager.canUndo)
        #expect(document.design == Design())
    }
}
