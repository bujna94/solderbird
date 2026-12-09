import Testing
import PCBCore
@testable import PCBRules

struct BrokenConnectionsTests {
    func analyze(_ design: Design) -> DesignAnalysis {
        DesignAnalysis(design: design, revision: 0, knowledge: [:])
    }

    @Test func movingARoutedPartBreaksItsNetsOnly() throws {
        var test = TestDesign()
        let a = test.place(at: .mm(10, 10)), b = test.place(at: .mm(30, 10))
        let c = test.place(at: .mm(10, 20)), d = test.place(at: .mm(30, 20))
        let moving = test.net("A", a, b)
        let other = test.net("B", c, d)
        test.track(moving, from: .mm(10, 10), to: .mm(30, 10))
        test.track(other, from: .mm(10, 20), to: .mm(30, 20))
        var design = test.design
        #expect(analyze(design).brokenConnections(in: design, moved: []).isEmpty)

        try DesignEdit.moveParts([a], by: .mm(0, 5)).apply(to: &design)
        let analysis = analyze(design)
        let broken = analysis.brokenConnections(in: design, moved: [a])
        #expect(broken.nets == [moving])
        #expect(broken.connections == 1)
        #expect(broken.tracks == [design.tracks[0].id])
        #expect(broken.parts == [a])
        // The dead copper shows even without knowing what moved.
        #expect(analysis.deadCopper.tracks == [design.tracks[0].id])
    }

    @Test func aCornerLeftBehindStillCountsAsBroken() throws {
        // A chain b – a – c meeting at a's pad: once a moves, the two tracks
        // still meet each other, so nothing dangles, but a lost its connection.
        var test = TestDesign()
        let a = test.place(at: .mm(20, 10)), b = test.place(at: .mm(10, 10)), c = test.place(at: .mm(30, 10))
        let net = test.net("N", a, b, c)
        test.track(net, from: .mm(10, 10), to: .mm(20, 10))
        test.track(net, from: .mm(20, 10), to: .mm(30, 10))
        var design = test.design
        try DesignEdit.moveParts([a], by: .mm(0, 6)).apply(to: &design)
        let analysis = analyze(design)
        #expect(analysis.deadCopper.isEmpty)
        let broken = analysis.brokenConnections(in: design, moved: [a])
        #expect(broken.nets == [net])
        #expect(broken.connections == 1)
        #expect(broken.parts == [a])
    }

    @Test func deletingEveryPartLeavesItsCopperToRemove() throws {
        var test = TestDesign()
        let a = test.place(at: .mm(10, 10)), b = test.place(at: .mm(30, 10))
        let net = test.net("A", a, b)
        test.track(net, from: .mm(10, 10), to: .mm(30, 10))
        var design = test.design
        try DesignEdit.removeParts([a, b]).apply(to: &design)
        let broken = analyze(design).brokenConnections(in: design, moved: [])
        // Nothing left to connect: offered as loose copper to remove.
        #expect(broken.nets == [net])
        #expect(broken.connections == 0)
        #expect(broken.tracks == [design.tracks[0].id])
    }

    @Test func deadCopperOnNoNetIsBrokenToo() throws {
        var test = TestDesign()
        _ = test.place(at: .mm(10, 10))
        var design = test.design
        design.tracks = [Track(net: nil, layer: .top, start: .mm(40, 40), end: .mm(45, 40), width: .mm(0.25))]
        let broken = analyze(design).brokenConnections(in: design, moved: [])
        #expect(!broken.isEmpty)
        #expect(broken.nets.isEmpty && broken.connections == 0)
        #expect(broken.tracks == [design.tracks[0].id])
    }

    @Test func aNetNeverRoutedIsNotBroken() throws {
        var test = TestDesign()
        let a = test.place(at: .mm(10, 10)), b = test.place(at: .mm(30, 10))
        test.net("A", a, b)
        var design = test.design
        try DesignEdit.moveParts([a], by: .mm(0, 5)).apply(to: &design)
        #expect(analyze(design).brokenConnections(in: design, moved: [a]).isEmpty)
    }
}
