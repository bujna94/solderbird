import Foundation
import Testing
@testable import PCBCore

struct ZoneFillerTests {
    /// A 50 × 30 mm board with two chip parts: R1 pad 1 on GND, everything
    /// else on SIG.
    func design() throws -> (Design, gnd: ID<Net>, sig: ID<Net>, parts: [ID<Part>]) {
        var design = Design(board: .rectangular(width: .mm(50), height: .mm(30)))
        let r1 = ID<Part>(), r2 = ID<Part>()
        try DesignEdit.place(testLibraryPart(), at: Placement(position: .mm(15, 15)), id: r1).apply(to: &design)
        try DesignEdit.place(testLibraryPart(), at: Placement(position: .mm(35, 15)), id: r2).apply(to: &design)
        try DesignEdit.connect(PinReference(part: r1, pad: "2"), PinReference(part: r2, pad: "1")).apply(to: &design)
        let sig = design.nets[0].id
        try DesignEdit.renameNet(sig, to: "SIG").apply(to: &design)
        try DesignEdit.connect(PinReference(part: r1, pad: "1"), PinReference(part: r2, pad: "2")).apply(to: &design)
        let gnd = design.nets.first { $0.id != sig }!.id
        try DesignEdit.renameNet(gnd, to: "GND").apply(to: &design)
        return (design, gnd, sig, [r1, r2])
    }

    func boardZone(net: ID<Net>?, priority: Int = 0) -> Zone {
        Zone(net: net, layer: .top, outline: .rectangle(Rect(.zero, .mm(50, 30))), priority: priority)
    }

    @Test func groundPourKeepsClearOfOtherNets() throws {
        var (design, gnd, sig, _) = try design()
        let zone = boardZone(net: gnd)
        try DesignEdit.addZone(zone).apply(to: &design)
        let fill = try #require(ZoneFiller.fill(design)[zone.id])

        #expect(fill.area > 1300)
        #expect(fill.area < 1500)
        let clearance = design.board.rules.minClearance
        for pad in design.padInstances() where pad.net == sig {
            let distance = fill.distance(to: PolygonSet(pad.contour))
            #expect(distance >= clearance - .nm(10))
        }
        for pad in design.padInstances() where pad.net == gnd {
            #expect(fill.intersects(PolygonSet(pad.contour)))
        }
    }

    @Test func pourStaysInsideTheBoardAndOffHoles() throws {
        var (design, gnd, _, _) = try design()
        try DesignEdit.placeCornerHoles(inset: .mm(4), diameter: .mm(3.2)).apply(to: &design)
        let zone = boardZone(net: gnd)
        try DesignEdit.addZone(zone).apply(to: &design)
        let fill = try #require(ZoneFiller.fill(design)[zone.id])
        let bounds = try #require(fill.bounds)
        let edge = design.board.rules.edgeClearance
        #expect(bounds.min.x >= edge - .nm(10))
        #expect(bounds.max.x <= .mm(50) - edge + .nm(10))
        for hole in design.board.holes {
            #expect(!fill.contains(hole.position))
        }
    }

    @Test func pourKeepsOutOfAHolesKeepoutAndOffAPlatedRing() throws {
        var (design, gnd, _, _) = try design()
        design.board.holes = [
            // A screw head's keepout.
            MountingHole(position: .mm(8, 8), diameter: .mm(3.2), keepoutDiameter: .mm(7)),
            // A plated hole: its copper ring has no net.
            MountingHole(position: .mm(42, 8), diameter: .mm(3.2), plated: true, keepoutDiameter: .mm(3.2)),
        ]
        let zone = boardZone(net: gnd)
        try DesignEdit.addZone(zone).apply(to: &design)
        let fill = try #require(ZoneFiller.fill(design)[zone.id])
        let keepout = PolygonSet.circle(center: .mm(8, 8), radius: .mm(3.5))
        #expect(fill.distance(to: keepout) >= .zero)
        #expect(!fill.intersects(keepout))
        let ring = PolygonSet.circle(center: .mm(42, 8), radius: .mm(1.6) + MountingHole.platedRing)
        #expect(fill.distance(to: ring) >= design.board.rules.minClearance - .nm(10))
    }

    @Test func pourKeepsOffAnUnplatedSlot() throws {
        var (design, gnd, _, _) = try design()
        // A 4 × 1 mm slot, turned a quarter, in a part of its own.
        let slotted = Footprint(id: "Test:Slot", pads: [
            Pad(number: "", kind: .mechanical, shape: .oval, position: .zero, rotation: .degrees(90), size: .mm(4, 1), drill: Pad.Drill(size: .mm(4, 1))),
        ])
        design.footprints[slotted.id] = slotted
        design.parts.append(Part(reference: "H1", library: LibraryReference(footprint: slotted.id), placement: Placement(position: .mm(25, 22))))
        let zone = boardZone(net: gnd)
        try DesignEdit.addZone(zone).apply(to: &design)
        let fill = try #require(ZoneFiller.fill(design)[zone.id])
        // The slot runs along y after the turn: 1 mm wide, 4 mm long.
        let slot = PolygonSet.stroke(path: [.mm(25, 20.5), .mm(25, 23.5)], width: .mm(1))
        #expect(fill.distance(to: slot) >= design.board.rules.edgeClearance - .nm(10))
        // And no further than it has to: copper comes back within a millimetre.
        #expect(fill.distance(to: slot) < .mm(1))
    }

    @Test func pourKeepsTheSpaceAHighVoltageNeeds() throws {
        var (design, gnd, sig, _) = try design()
        try DesignEdit.renameNet(sig, to: "+48V").apply(to: &design)
        let zone = boardZone(net: gnd)
        try DesignEdit.addZone(zone).apply(to: &design)
        let fill = try #require(ZoneFiller.fill(design)[zone.id])
        // 48 V from ground: 0.6 mm (IPC-2221), not the 0.15 mm clearance.
        for pad in design.padInstances() where pad.net == sig {
            #expect(fill.distance(to: PolygonSet(pad.contour)) >= .mm(0.6) - .nm(10))
        }
    }

    @Test func thermalReliefLeavesAGapWithSpokes() throws {
        var (design, gnd, _, parts) = try design()
        let zone = boardZone(net: gnd)
        try DesignEdit.addZone(zone).apply(to: &design)
        let fill = try #require(ZoneFiller.fill(design)[zone.id])
        let pad = try #require(design.padInstances().first { $0.part == parts[0] && $0.net == gnd })
        // Just outside the pad's corner, inside the relief gap, there's no copper.
        let corner = pad.contour.bounds.max
        #expect(!fill.contains(corner + .mm(0.25, 0.25)))

        try DesignEdit.updateZone(zone.id) { $0.padConnection = .solid }.apply(to: &design)
        let solid = try #require(ZoneFiller.fill(design)[zone.id])
        #expect(solid.contains(corner + .mm(0.25, 0.25)))
    }

    @Test func islandsWithoutTheNetAreRemoved() throws {
        var (design, _, _, _) = try design()
        let unconnected = Zone(net: nil, layer: .top, outline: .rectangle(Rect(.zero, .mm(50, 30))))
        try DesignEdit.addZone(unconnected).apply(to: &design)
        #expect(ZoneFiller.fill(design)[unconnected.id]?.isEmpty == true)
    }

    @Test func lowerPriorityZonesAvoidHigherOnes() throws {
        var (design, gnd, sig, _) = try design()
        let high = Zone(net: sig, layer: .top, outline: .rectangle(Rect(.mm(20, 0), .mm(30, 30))), priority: 1, removeIslands: false)
        let low = boardZone(net: gnd)
        try DesignEdit.addZone(low).apply(to: &design)
        try DesignEdit.addZone(high).apply(to: &design)
        let fills = ZoneFiller.fill(design)
        let highFill = try #require(fills[high.id]), lowFill = try #require(fills[low.id])
        #expect(!highFill.isEmpty)
        #expect(lowFill.distance(to: highFill) >= design.board.rules.minClearance - .nm(10))
    }

    @Test func zonesOnOtherLayersIgnoreTopOnlyPads() throws {
        var (design, gnd, _, _) = try design()
        let bottom = Zone(net: gnd, layer: .bottom(of: design.board.stackup), outline: .rectangle(Rect(.zero, .mm(50, 30))), removeIslands: false)
        try DesignEdit.addZone(bottom).apply(to: &design)
        let fill = try #require(ZoneFiller.fill(design)[bottom.id])
        // Nothing on the bottom: the pour covers the board minus the edge
        // clearance and the filler's safety margin.
        let edge = (design.board.rules.edgeClearance + ZoneFiller.margin).millimeters
        #expect(abs(fill.area - (50 - 2 * edge) * (30 - 2 * edge)) < 0.5)
    }
}
