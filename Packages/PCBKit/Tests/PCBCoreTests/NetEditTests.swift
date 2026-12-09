import Foundation
import Testing
@testable import PCBCore

struct NetEditTests {
    /// Three two-pad parts in a row.
    func design() throws -> (Design, [ID<Part>]) {
        var design = Design()
        let ids = [ID<Part>(), ID<Part>(), ID<Part>()]
        for (index, id) in ids.enumerated() {
            try DesignEdit.place(testLibraryPart(), at: Placement(position: .mm(10 + Double(index) * 10, 10)), id: id).apply(to: &design)
        }
        return (design, ids)
    }

    @Test func connectCreatesThenGrowsANet() throws {
        var (design, ids) = try design()
        try DesignEdit.connect(PinReference(part: ids[0], pad: "2"), PinReference(part: ids[1], pad: "1")).apply(to: &design)
        #expect(design.nets.count == 1)
        #expect(design.nets[0].name == "N1")
        try DesignEdit.connect(PinReference(part: ids[1], pad: "1"), PinReference(part: ids[2], pad: "1")).apply(to: &design)
        #expect(design.nets.count == 1)
        #expect(design.nets[0].pins.count == 3)
    }

    @Test func mergingKeepsTheUserNameAndMovesCopper() throws {
        var (design, ids) = try design()
        try DesignEdit.connect(PinReference(part: ids[0], pad: "1"), PinReference(part: ids[1], pad: "1")).apply(to: &design)
        try DesignEdit.connect(PinReference(part: ids[0], pad: "2"), PinReference(part: ids[1], pad: "2")).apply(to: &design)
        let first = design.nets[0].id, second = design.nets[1].id
        try DesignEdit.renameNet(second, to: "GND").apply(to: &design)
        let track = Track(net: first, layer: .top, start: .mm(10, 10), end: .mm(20, 10), width: .mm(0.25))
        try DesignEdit.addCopper(tracks: [track]).apply(to: &design)

        try DesignEdit.connect(PinReference(part: ids[0], pad: "1"), PinReference(part: ids[0], pad: "2")).apply(to: &design)
        #expect(design.nets.count == 1)
        #expect(design.nets[0].name == "GND")
        #expect(design.nets[0].pins.count == 4)
        #expect(design.tracks[0].net == design.nets[0].id)
    }

    @Test func mergingKeepsPoursAndWhatTheNetsCarry() throws {
        var (design, ids) = try design()
        try DesignEdit.connect(PinReference(part: ids[0], pad: "1"), PinReference(part: ids[1], pad: "1")).apply(to: &design)
        try DesignEdit.connect(PinReference(part: ids[0], pad: "2"), PinReference(part: ids[1], pad: "2")).apply(to: &design)
        design.nets[0].voltage = 24
        design.nets[0].current = 2
        design.nets[1].netClass = .ground
        // A pour on each net: whichever net goes, its pour must follow.
        for net in design.nets {
            try DesignEdit.addZone(Zone(net: net.id, layer: .top, outline: .rectangle(Rect(.zero, .mm(20, 20))))).apply(to: &design)
        }

        try DesignEdit.connect(PinReference(part: ids[0], pad: "1"), PinReference(part: ids[0], pad: "2")).apply(to: &design)
        #expect(design.nets.count == 1)
        let net = try #require(design.nets.first)
        #expect(design.zones.count == 2)
        #expect(design.zones.allSatisfy { $0.net == net.id })
        #expect(net.netClass == NetClass.ground)
        #expect(net.voltage == 24)
        #expect(net.current == 2)
    }

    @Test func changingTheLayerCountMovesCopperWithItsLayer() throws {
        var (design, ids) = try design()
        try DesignEdit.connect(PinReference(part: ids[0], pad: "1"), PinReference(part: ids[1], pad: "1")).apply(to: &design)
        let net = design.nets[0].id
        var four = design.board.stackup
        four.copperLayerCount = 4
        try DesignEdit.setStackup(four).apply(to: &design)
        let layers = [0, 1, 2, 3].map(CopperLayer.init(index:))
        design.tracks = layers.map { Track(net: net, layer: $0, start: .mm(10, 10), end: .mm(20, 10), width: .mm(0.25)) }
        design.vias = [Via(net: net, position: .mm(15, 10), drill: .mm(0.3), diameter: .mm(0.6), span: .top...layers[3])]
        design.zones = [1, 3].map { Zone(net: net, layer: layers[$0], outline: .rectangle(Rect(.zero, .mm(20, 20)))) }

        // Down to two layers: the bottom stays the bottom, inner copper goes.
        var two = four
        two.copperLayerCount = 2
        try DesignEdit.setStackup(two).apply(to: &design)
        #expect(design.tracks.map(\.layer.index) == [0, 1])
        #expect(design.zones.map(\.layer.index) == [1])
        #expect(design.vias[0].span == .top...layers[1])

        // And back up: the bottom is the fourth layer again.
        try DesignEdit.setStackup(four).apply(to: &design)
        #expect(design.tracks.map(\.layer.index) == [0, 3])
        #expect(design.zones.map(\.layer.index) == [3])
        #expect(design.vias[0].span == .top...layers[3])
    }

    @Test func resizingTheBoardReshapesStartsPoursBesideTheUsers() throws {
        var (design, ids) = try design()
        design.board = .rectangular(width: .mm(50), height: .mm(30))
        try DesignEdit.connect(PinReference(part: ids[0], pad: "1"), PinReference(part: ids[1], pad: "1")).apply(to: &design)
        try DesignEdit.renameNet(design.nets[0].id, to: "GND").apply(to: &design)
        design.addGroundPours()
        let mine = Zone(net: design.nets[0].id, layer: .top, outline: .rectangle(Rect(.zero, .mm(10, 10))))
        design.zones.append(mine)
        let original = design

        design.board = .rectangular(width: .mm(60), height: .mm(40))
        let cleared = design.clearCopper(invalidatedSince: original)
        #expect(cleared)
        #expect(design.zones.count == 2)
        let poured = try #require(design.zones.first(where: { $0.origin == .ai }))
        #expect(poured.outline == design.board.outline.contour)
        #expect(design.zones.first(where: { $0.id == mine.id }) == mine)
    }

    @Test func disconnectRemovesEmptyNets() throws {
        var (design, ids) = try design()
        let a = PinReference(part: ids[0], pad: "1"), b = PinReference(part: ids[1], pad: "1")
        try DesignEdit.connect(a, b).apply(to: &design)
        try DesignEdit.disconnect(a).apply(to: &design)
        #expect(design.nets.first?.pins == [b])
        try DesignEdit.disconnect(b).apply(to: &design)
        #expect(design.nets.isEmpty)
    }

    @Test func connectRejectsUnknownPads() throws {
        var (design, ids) = try design()
        #expect(throws: DesignEditError.self) {
            try DesignEdit.connect(PinReference(part: ids[0], pad: "9"), PinReference(part: ids[1], pad: "1")).apply(to: &design)
        }
    }

    @Test func renameRejectsDuplicates() throws {
        var (design, ids) = try design()
        try DesignEdit.connect(PinReference(part: ids[0], pad: "1"), PinReference(part: ids[1], pad: "1")).apply(to: &design)
        try DesignEdit.connect(PinReference(part: ids[0], pad: "2"), PinReference(part: ids[1], pad: "2")).apply(to: &design)
        try DesignEdit.renameNet(design.nets[0].id, to: "VCC").apply(to: &design)
        #expect(throws: DesignEditError.self) {
            try DesignEdit.renameNet(design.nets[1].id, to: "VCC").apply(to: &design)
        }
    }

    @Test func padInstancesFollowSideAndNet() throws {
        var (design, ids) = try design()
        try DesignEdit.flipParts([ids[2]]).apply(to: &design)
        try DesignEdit.connect(PinReference(part: ids[0], pad: "1"), PinReference(part: ids[2], pad: "2")).apply(to: &design)
        let pads = design.padInstances()
        #expect(pads.count == 6)
        let flipped = pads.filter { $0.part == ids[2] }
        #expect(flipped.allSatisfy { $0.layers == [.bottom(of: design.board.stackup)] })
        // Mirrored: pad 1 (left in the footprint) ends up on the right.
        #expect(flipped.first { $0.pad.number == "1" }?.center == .mm(30.75, 10))
        #expect(pads.first { $0.part == ids[0] && $0.pad.number == "1" }?.net == design.nets[0].id)
    }

    @Test func addCopperValidates() throws {
        var (design, _) = try design()
        #expect(throws: DesignEditError.self) {
            try DesignEdit.addCopper(tracks: [Track(net: nil, layer: CopperLayer(index: 5), start: .zero, end: .mm(1, 0), width: .mm(0.2))]).apply(to: &design)
        }
        let via = Via(net: nil, position: .mm(5, 5), drill: .mm(0.3), diameter: .mm(0.6), span: .top ... .bottom(of: design.board.stackup))
        try DesignEdit.addCopper(tracks: [], vias: [via]).apply(to: &design)
        try DesignEdit.removeCopper(tracks: [], vias: [via.id]).apply(to: &design)
        #expect(design.vias.isEmpty)
    }
}
