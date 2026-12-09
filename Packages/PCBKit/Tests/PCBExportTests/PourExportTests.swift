import Foundation
import Testing
@testable import PCBCore
@testable import PCBExport

struct PourExportTests {
    @Test func poursBecomeRegionsWithClearedHoles() throws {
        var design = Design(board: .rectangular(width: .mm(40), height: .mm(30)))
        let footprint = Footprint(
            id: "Test:Pad",
            pads: [Pad(number: "1", kind: .smd, shape: .rectangle, position: .zero, size: .mm(2, 2))],
            courtyard: .rectangle(Rect(.mm(-1.5, -1.5), .mm(1.5, 1.5)))
        )
        let part = LibraryPart(id: "pad", name: "Pad", summary: "", category: .other, referencePrefix: "TP", footprint: footprint)
        let a = ID<Part>(), b = ID<Part>()
        try DesignEdit.place(part, at: Placement(position: .mm(10, 15)), id: a).apply(to: &design)
        try DesignEdit.place(part, at: Placement(position: .mm(30, 15)), id: b).apply(to: &design)
        // a is on GND (the pour's net); b is on its own net, so the pour must clear it.
        design.nets = [Net(name: "GND", netClass: .ground, pins: [PinReference(part: a, pad: "1")]), Net(name: "SIG", pins: [PinReference(part: b, pad: "1")])]
        try DesignEdit.addZone(Zone(net: design.nets[0].id, layer: .top, outline: design.board.outline.contour)).apply(to: &design)

        let files = try ManufacturingExport.files(for: design)
        let copper = String(decoding: try #require(files["simplePCB-F_Cu.gbr"]), as: UTF8.self)
        #expect(copper.contains("G36*"))
        #expect(copper.contains("%LPC*%"))
        #expect(copper.contains("%TO.N,GND*%"))
        // Pour regions come before the pads, and polarity returns to dark.
        let region = try #require(copper.range(of: "G36*"))
        let flash = try #require(copper.range(of: "D03*"))
        #expect(region.lowerBound < flash.lowerBound)
        let lastClear = try #require(copper.range(of: "%LPC*%", options: .backwards))
        #expect(copper[lastClear.upperBound...].contains("%LPD*%"))
        // The bottom layer has no pour.
        let bottom = String(decoding: try #require(files["simplePCB-B_Cu.gbr"]), as: UTF8.self)
        #expect(!bottom.contains("G36*"))
    }

    /// A thin ground frame around another net's pour has less copper than
    /// the pour, but its cleared middle must still be drawn first, or it
    /// erases the pour inside it.
    @Test func aFrameIsDrawnBeforeThePourInsideIt() throws {
        var design = Design(board: .rectangular(width: .mm(40), height: .mm(30)))
        design.nets = [Net(name: "GND", netClass: .ground), Net(name: "+5V", netClass: .power)]
        let frame = Zone(net: design.nets[0].id, layer: .top, outline: design.board.outline.contour, removeIslands: false)
        let middle = Zone(net: design.nets[1].id, layer: .top, outline: .rectangle(Rect(.mm(3, 3), .mm(37, 27))), priority: 1, removeIslands: false)
        try DesignEdit.addZone(frame).apply(to: &design)
        try DesignEdit.addZone(middle).apply(to: &design)
        let fills = ZoneFiller.fill(design)
        let frameFill = try #require(fills[frame.id]), middleFill = try #require(fills[middle.id])
        #expect(frameFill.area < middleFill.area)

        let files = try ManufacturingExport.files(for: design)
        let copper = String(decoding: try #require(files["simplePCB-F_Cu.gbr"]), as: UTF8.self)
        let ground = try #require(copper.range(of: "%TO.N,GND*%"))
        let clear = try #require(copper.range(of: "%LPC*%"))
        let supply = try #require(copper.range(of: "%TO.N,+5V*%"))
        #expect(ground.lowerBound < clear.lowerBound)
        #expect(clear.lowerBound < supply.lowerBound)
        // Nothing is cleared after the inner pour is drawn.
        #expect(!copper[supply.upperBound...].contains("%LPC*%"))
    }

    @Test func aPourOnAMissingLayerStopsTheExport() throws {
        var design = Design(board: .rectangular(width: .mm(40), height: .mm(30)))
        design.zones = [Zone(net: nil, layer: CopperLayer(index: 2), outline: design.board.outline.contour)]
        #expect(throws: ExportError.self) { try ManufacturingExport.files(for: design) }
    }
}
