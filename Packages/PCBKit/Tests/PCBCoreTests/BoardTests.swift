import Foundation
import Testing
@testable import PCBCore

struct BoardTests {
    @Test func cm5ExampleMatchesTheSpec() {
        let board = Design.Examples.cm5MotorController.board
        #expect(board.bounds == Rect(origin: .zero, width: .mm(200), height: .mm(100)))
        #expect(board.holes.map(\.position) == [.mm(10, 10), .mm(190, 10), .mm(190, 90), .mm(10, 90)])
        #expect(board.holes.allSatisfy { $0.diameter == .mm(3.2) && !$0.plated && $0.keepoutDiameter == .mm(6.4) })
        #expect(board.stackup.copperLayerCount == 4)
        #expect(board.validate().isEmpty)
    }

    @Test func holeOutsideTheBoard() {
        var board = Board.rectangular(width: .mm(50), height: .mm(30))
        let hole = MountingHole(position: .mm(60, 10), diameter: .mm(3.2))
        board.holes = [hole]
        #expect(board.validate() == [.holeOutsideBoard(hole.id)])
    }

    @Test func holeTooCloseToTheEdge() {
        var board = Board.rectangular(width: .mm(50), height: .mm(30))
        let hole = MountingHole(position: .mm(2, 15), diameter: .mm(3.2))
        board.holes = [hole]
        #expect(board.validate() == [.holeTooCloseToEdge(hole.id, edgeDistance: .mm(0.4), required: .mm(0.5))])
    }

    @Test func holeInsideACutoutIsOutsideTheBoard() {
        var board = Board.rectangular(width: .mm(50), height: .mm(30))
        board.cutouts = [.rectangle(Rect(origin: .mm(20, 10), width: .mm(10), height: .mm(10)))]
        let hole = MountingHole(position: .mm(25, 15), diameter: .mm(1))
        board.holes = [hole]
        #expect(board.validate() == [.holeOutsideBoard(hole.id)])
    }

    @Test func holeNearACutoutEdge() {
        var board = Board.rectangular(width: .mm(50), height: .mm(30))
        board.cutouts = [.rectangle(Rect(origin: .mm(20, 10), width: .mm(10), height: .mm(10)))]
        let hole = MountingHole(position: .mm(18, 15), diameter: .mm(3.2))
        board.holes = [hole]
        #expect(board.validate() == [.holeTooCloseToEdge(hole.id, edgeDistance: .mm(0.4), required: .mm(0.5))])
    }

    @Test func overlappingHoles() {
        var board = Board.rectangular(width: .mm(50), height: .mm(30))
        let a = MountingHole(position: .mm(10, 10), diameter: .mm(3.2))
        let b = MountingHole(position: .mm(12, 10), diameter: .mm(3.2))
        board.holes = [a, b]
        #expect(board.validate() == [.holesOverlap(a.id, b.id)])
    }

    @Test func openOutline() {
        let board = Board(outline: .custom(Contour(start: .zero, segments: [.line(to: .mm(10, 0)), .line(to: .mm(10, 10))])))
        #expect(board.validate() == [.outlineNotClosed])
    }
}
