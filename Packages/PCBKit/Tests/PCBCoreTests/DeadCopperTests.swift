import Foundation
import Testing
@testable import PCBCore

struct DeadCopperTests {
    /// Three two-pad parts in a row at x = 10, 20, 30 (pads 0.75 mm either
    /// side of the center), with their pads 2 on one net.
    func design() throws -> (Design, [ID<Part>], ID<Net>) {
        var design = Design(board: .rectangular(width: .mm(60), height: .mm(40)))
        let ids = [ID<Part>(), ID<Part>(), ID<Part>()]
        for (index, id) in ids.enumerated() {
            try DesignEdit.place(testLibraryPart(), at: Placement(position: .mm(10 + Double(index) * 10, 10)), id: id).apply(to: &design)
        }
        try DesignEdit.connect(PinReference(part: ids[0], pad: "2"), PinReference(part: ids[1], pad: "2")).apply(to: &design)
        try DesignEdit.connect(PinReference(part: ids[1], pad: "2"), PinReference(part: ids[2], pad: "2")).apply(to: &design)
        return (design, ids, design.nets[0].id)
    }

    func track(_ net: ID<Net>, _ start: Point, _ end: Point, layer: CopperLayer = .top) -> Track {
        Track(net: net, layer: layer, start: start, end: end, width: .mm(0.25))
    }

    @Test func routedCopperIsAlive() throws {
        var (design, _, net) = try design()
        // R1.2 (10.75, 10) up and over to R2.2 (20.75, 10), then on to R3.2.
        design.tracks = [
            track(net, .mm(10.75, 10), .mm(10.75, 14)),
            track(net, .mm(10.75, 14), .mm(20.75, 14)),
            track(net, .mm(20.75, 14), .mm(20.75, 10)),
            track(net, .mm(20.75, 10), .mm(30.75, 10)),
        ]
        #expect(design.deadCopper().isEmpty)
    }

    /// Two ends that miss each other's center line but whose copper still
    /// overlaps (0.2 mm apart, 0.25 mm tracks) are joined, as the rule check
    /// joins them: tidying loose ends must not cut a working connection.
    @Test func endsWhoseCopperOverlapsAreJoined() throws {
        var (design, _, net) = try design()
        design.tracks = [
            track(net, .mm(10.75, 10), .mm(15, 14.2)),
            track(net, .mm(14.9, 14), .mm(20.75, 14)),
            track(net, .mm(20.75, 14), .mm(20.75, 10)),
            track(net, .mm(20.75, 10), .mm(30.75, 10)),
        ]
        #expect(design.deadCopper().isEmpty)
        // Pulled apart so the copper no longer touches, both sides are loose
        // again, the right one back to R2's pad.
        design.tracks[0].end = .mm(15, 14.3)
        #expect(design.deadCopper().tracks == Set(design.tracks.prefix(3).map(\.id)))
    }

    @Test func movingAPartKillsTheWholeBranchBackToTheNextPad() throws {
        var (design, ids, net) = try design()
        design.tracks = [
            track(net, .mm(10.75, 10), .mm(10.75, 14)),
            track(net, .mm(10.75, 14), .mm(20.75, 14)),
            track(net, .mm(20.75, 14), .mm(20.75, 10)),
            track(net, .mm(20.75, 10), .mm(30.75, 10)),
        ]
        try DesignEdit.moveParts([ids[0]], by: .mm(0, -5)).apply(to: &design)

        let dead = design.deadCopper()
        #expect(dead.tracks == Set(design.tracks.prefix(3).map(\.id)))
        #expect(dead.nets == [net])
        let kept = design.tracks[3]
        let removed = design.removeDeadCopper(on: [net])
        #expect(removed == dead)
        #expect(design.tracks == [kept])
        #expect(design.deadCopper().isEmpty)
    }

    /// After a job, the loose ends it left go; a stub the user already had
    /// stays for them to see.
    @Test func aChangeTakesAwayOnlyTheLooseEndsItLeft() throws {
        var (original, ids, net) = try design()
        let usersStub = track(net, .mm(30.75, 16), .mm(34, 18))
        original.tracks = [
            track(net, .mm(10.75, 10), .mm(10.75, 14)),
            track(net, .mm(10.75, 14), .mm(20.75, 14)),
            track(net, .mm(20.75, 14), .mm(20.75, 10)),
            track(net, .mm(20.75, 10), .mm(30.75, 10)),
            usersStub,
        ]
        let before = original.deadCopper()
        #expect(before.tracks == [usersStub.id])

        var changed = original
        try DesignEdit.moveParts([ids[0]], by: .mm(0, -5)).apply(to: &changed)
        // And a new piece leading nowhere, as a reroute can leave.
        changed.tracks.append(track(net, .mm(20.75, 10), .mm(24, 6)))
        let removed = changed.removeDeadCopper(leftSince: original)
        #expect(removed == 4)
        #expect(changed.tracks.map(\.id) == [original.tracks[3].id, usersStub.id])
    }

    @Test func aBranchGoesAndTheTrunkStays() throws {
        var (design, ids, net) = try design()
        // A trunk from R1.2 to R3.2 above the parts, and R2.2 teeing into it.
        design.tracks = [
            track(net, .mm(10.75, 10), .mm(10.75, 14)),
            track(net, .mm(10.75, 14), .mm(30.75, 14)),
            track(net, .mm(30.75, 14), .mm(30.75, 10)),
            track(net, .mm(20.75, 10), .mm(20.75, 14)),
        ]
        try DesignEdit.moveParts([ids[1]], by: .mm(0, -5)).apply(to: &design)
        #expect(design.deadCopper().tracks == [design.tracks[3].id])
    }

    @Test func viasAlongADeadBranchGoToo() throws {
        var (design, ids, net) = try design()
        let first = Via(net: net, position: .mm(12, 14), drill: .mm(0.3), diameter: .mm(0.6), span: .top ... .bottom(of: design.board.stackup))
        let second = Via(net: net, position: .mm(19, 14), drill: .mm(0.3), diameter: .mm(0.6), span: .top ... .bottom(of: design.board.stackup))
        let bottom = CopperLayer.bottom(of: design.board.stackup)
        design.tracks = [
            track(net, .mm(10.75, 10), .mm(12, 14)),
            track(net, .mm(12, 14), .mm(19, 14), layer: bottom),
            track(net, .mm(19, 14), .mm(20.75, 10)),
        ]
        design.vias = [first, second]
        #expect(design.deadCopper().isEmpty)

        try DesignEdit.moveParts([ids[0]], by: .mm(-5, 0)).apply(to: &design)
        let dead = design.deadCopper()
        #expect(dead.tracks == Set(design.tracks.map(\.id)))
        #expect(dead.vias == [first.id, second.id])
    }

    @Test func aShortEscapeDoesNotKeepItselfAlive() throws {
        var (design, ids, net) = try design()
        // A stub shorter than the track is wide, then the run to R2.
        design.tracks = [
            track(net, .mm(10.75, 10), .mm(10.85, 10)),
            track(net, .mm(10.85, 10), .mm(20.75, 10)),
        ]
        #expect(design.deadCopper().isEmpty)
        try DesignEdit.moveParts([ids[0]], by: .mm(0, 5)).apply(to: &design)
        #expect(design.deadCopper().tracks == Set(design.tracks.map(\.id)))
    }

    @Test func anEndInsideAPourOfItsNetIsJoined() throws {
        var (design, _, net) = try design()
        design.tracks = [track(net, .mm(10.75, 10), .mm(10.75, 30))]
        #expect(design.deadCopper().tracks == [design.tracks[0].id])
        design.zones = [Zone(net: net, layer: .top, outline: .rectangle(Rect(.mm(0, 25), .mm(60, 40))))]
        #expect(design.deadCopper().isEmpty)
        // A pour on the other side doesn't reach a top track.
        design.zones[0].layer = .bottom(of: design.board.stackup)
        #expect(!design.deadCopper().isEmpty)
    }

    @Test func onlyTheNetsAskedForAndNeverLockedCopper() throws {
        var (design, ids, net) = try design()
        design.tracks = [track(net, .mm(10.75, 10), .mm(20.75, 10))]
        try DesignEdit.moveParts([ids[0]], by: .mm(0, 5)).apply(to: &design)
        #expect(design.deadCopper(on: [ID<Net>()]).isEmpty)
        #expect(!design.deadCopper(on: [net]).isEmpty)
        design.tracks[0].locked = true
        #expect(design.deadCopper().isEmpty)
    }

    @Test func theEditIsOneUndoableStep() throws {
        var (design, ids, net) = try design()
        design.tracks = [track(net, .mm(10.75, 10), .mm(20.75, 10))]
        try DesignEdit.moveParts([ids[0]], by: .mm(0, 5)).apply(to: &design)
        let edit = DesignEdit.removeDeadCopper(on: [net])
        #expect(edit.name == "Remove Broken Tracks")
        try edit.apply(to: &design)
        #expect(design.tracks.isEmpty)
    }

    @Test func deletingThePartsLeavesTheirCopperDeadPoursAndViasToo() throws {
        var (design, ids, net) = try design()
        let span = CopperLayer.top ... .bottom(of: design.board.stackup)
        design.tracks = [
            track(net, .mm(10.75, 10), .mm(20.75, 10)),
            track(net, .mm(20.75, 10), .mm(30.75, 10)),
        ]
        // A stitching via in a pour of the net, joined to no track.
        let stitch = Via(net: net, position: .mm(40, 30), drill: .mm(0.3), diameter: .mm(0.6), span: span)
        design.vias = [stitch]
        design.zones = [Zone(net: net, layer: .top, outline: .rectangle(Rect(.mm(0, 20), .mm(60, 40))))]
        #expect(design.deadCopper().isEmpty)

        try DesignEdit.removeParts(Set(ids)).apply(to: &design)
        let dead = design.deadCopper()
        #expect(dead.tracks == Set(design.tracks.map(\.id)))
        #expect(dead.vias == [stitch.id])
        #expect(dead.nets == [net])
        design.removeDeadCopper(on: [net])
        #expect(design.tracks.isEmpty && design.vias.isEmpty)
    }

    @Test func copperOnNoNetIsDeadUnlessItJoinsPadsOnNoNet() throws {
        var (design, _, _) = try design()
        let span = CopperLayer.top ... .bottom(of: design.board.stackup)
        // R1.1 and R2.1 (at x − 0.75) are on no net.
        let joined = Track(net: nil, layer: .top, start: .mm(9.25, 10), end: .mm(19.25, 10), width: .mm(0.25))
        let loose = Track(net: nil, layer: .top, start: .mm(5, 30), end: .mm(15, 30), width: .mm(0.25))
        let via = Via(net: nil, position: .mm(50, 30), drill: .mm(0.3), diameter: .mm(0.6), span: span)
        design.tracks = [joined, loose]
        design.vias = [via]
        let dead = design.deadCopper()
        #expect(dead.tracks == [loose.id])
        #expect(dead.vias == [via.id])
        #expect(dead.nets.isEmpty)
        // Whatever nets are asked for.
        #expect(design.deadCopper(on: []).tracks == [loose.id])
        design.vias[0].locked = true
        #expect(design.deadCopper().vias.isEmpty)
        design.removeDeadCopper(on: [])
        #expect(design.tracks == [joined])
    }

    /// The finished example boards have no dead copper: nothing shows as
    /// broken on a board just routed.
    @Test func exampleBoardsHaveNone() throws {
        let folder = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Examples")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let designs = files.filter { $0.lastPathComponent.hasSuffix(".design.json") }
        for file in designs {
            let design = try JSONDecoder().decode(Design.self, from: Data(contentsOf: file))
            #expect(!design.tracks.isEmpty, "\(file.lastPathComponent)")
            let fills = ZoneFiller.fill(design)
            let dead = design.deadCopper(fills: fills)
            #expect(dead.isEmpty, "\(file.lastPathComponent): \(dead.tracks.count) tracks, \(dead.vias.count) vias")
        }
    }
}
