import PCBCore
import PCBLibrary
import Testing

/// A pin or peg through the board matters to a part on the other side
/// only where it meets that part's pads or body, not its courtyard margin.
struct ThroughPinTests {
    func board(buttonAt position: Point) throws -> Design {
        let library = PartLibrary.builtIn
        var design = Design(board: .rectangular(width: .mm(30), height: .mm(30)))
        try DesignEdit.place(try #require(library.part(id: "usb-c-16p")), at: Placement(position: .mm(15, 4.2))).apply(to: &design)
        try DesignEdit.place(try #require(library.part(id: "sw-tl3342")), at: Placement(position: position, rotation: .degrees(90), side: .bottom)).apply(to: &design)
        return design
    }

    func overPins(_ design: Design) -> Bool {
        design.placementIssues().contains { if case .partOverPins = $0 { true } else { false } }
    }

    /// From testing on iPhone: a button under a USB-C socket, between the
    /// socket's locating pegs, which are beside it but in its courtyard.
    @Test func pegsBesideAButtonAreFine() throws {
        #expect(!overPins(try board(buttonAt: .mm(15, 5.5))))
    }

    /// The same button over a shell leg is still caught.
    @Test func aShellLegUnderAButtonIsCaught() throws {
        #expect(overPins(try board(buttonAt: .mm(12, 5.5))))
    }
}
