import PCBCore
import PCBLibrary
import PCBRules
import Testing
@testable import PCBAI

struct RerouteTests {
    /// Four resistors: R1–R2 on one net, R3–R4 on another, both routed.
    func routedBoard() async throws -> (Design, [ID<Part>], moved: ID<Net>, other: ID<Net>) {
        var design = Design(board: .rectangular(width: .mm(50), height: .mm(40)))
        let resistor = try #require(PartLibrary.builtIn.part(id: "r-0603"))
        let ids = (0..<4).map { _ in ID<Part>() }
        for (index, id) in ids.enumerated() {
            try DesignEdit.place(resistor, at: Placement(position: .mm(index % 2 == 0 ? 10 : 30, index < 2 ? 12 : 28)), id: id).apply(to: &design)
        }
        try DesignEdit.connect(PinReference(part: ids[0], pad: "2"), PinReference(part: ids[1], pad: "1")).apply(to: &design)
        try DesignEdit.connect(PinReference(part: ids[2], pad: "2"), PinReference(part: ids[3], pad: "1")).apply(to: &design)
        let routed = await Routing.route(design)
        #expect(routed.unrouted == 0)
        return (routed.design, ids, routed.design.nets[0].id, routed.design.nets[1].id)
    }

    @Test func reroutesOnlyTheBrokenNet() async throws {
        var (design, ids, moved, other) = try await routedBoard()
        let otherCopper = design.tracks.filter { $0.net == other }
        try DesignEdit.moveParts([ids[0]], by: .mm(4, -6)).apply(to: &design)
        let before = DesignAnalysis(design: design, revision: 0, knowledge: [:]).brokenConnections(in: design, moved: [ids[0]])
        #expect(before.nets == [moved])
        #expect(before.connections == 1)
        #expect(!before.tracks.isEmpty)

        let result = await Routing.reroute(design, nets: before.nets)
        #expect(!result.cancelled)
        #expect(result.unrouted == 0)
        #expect(result.removed == before.tracks.count + before.vias.count)
        let after = DesignAnalysis(design: result.design, revision: 1, knowledge: [:])
        #expect(after.ratsnest.isEmpty)
        #expect(after.deadCopper.isEmpty)
        // The other net's copper is exactly as it was.
        #expect(result.design.tracks.filter { $0.net == other } == otherCopper)
    }

    @Test func unknownNetsChangeNothing() async throws {
        let (design, _, _, _) = try await routedBoard()
        let result = await Routing.reroute(design, nets: [ID<Net>()])
        #expect(result.design == design)
        #expect(result.removed == 0)
    }
}
