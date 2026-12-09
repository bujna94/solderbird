import Foundation
import Testing
@testable import PCBCore
@testable import PCBExport

struct KeepoutExportTests {
    /// A footprint keep-out area adds no copper of its own, and the pours
    /// in the Gerbers leave it empty.
    @Test func keepoutsMakeNoCopperAndEmptyThePour() throws {
        let pad = Pad(number: "1", kind: .smd, shape: .rectangle, position: .zero, size: .mm(2, 2))
        let plain = Footprint(id: "Test:Module", pads: [pad], courtyard: .rectangle(Rect(.mm(-5, -2), .mm(5, 10))))
        var withArea = plain
        withArea.keepouts = [Keepout(name: "Antenna", outline: [.mm(-5, 3), .mm(5, 3), .mm(5, 10), .mm(-5, 10)])]

        func files(_ footprint: Footprint, pour: Bool) throws -> [String: Data] {
            var design = Design(board: .rectangular(width: .mm(40), height: .mm(30)))
            let part = LibraryPart(id: "m", name: "Module", summary: "", category: .modules, referencePrefix: "U", footprint: footprint)
            let id = ID<Part>()
            try DesignEdit.place(part, at: Placement(position: .mm(20, 10)), id: id).apply(to: &design)
            design.nets = [Net(name: "GND", netClass: .ground, pins: [PinReference(part: id, pad: "1")])]
            if pour {
                try DesignEdit.addZone(Zone(net: design.nets[0].id, layer: .top, outline: design.board.outline.contour)).apply(to: &design)
            }
            // One timestamp for every export, so they compare byte for byte.
            return try ManufacturingExport.files(for: design, options: ExportOptions(creationDate: Date(timeIntervalSince1970: 1_800_000_000)))
        }

        // Without pours, the files are the same with and without the area.
        let before = try files(plain, pour: false), after = try files(withArea, pour: false)
        #expect(Set(before.keys) == Set(after.keys))
        for name in before.keys where name.hasSuffix(".gbr") || name.hasSuffix(".drl") {
            #expect(before[name] == after[name], "\(name) changed")
        }

        // With a pour, the area is cut out of it: the top copper differs.
        let pouredPlain = try files(plain, pour: true), pouredArea = try files(withArea, pour: true)
        #expect(pouredPlain["simplePCB-F_Cu.gbr"] != pouredArea["simplePCB-F_Cu.gbr"])
        #expect(pouredPlain["simplePCB-B_Cu.gbr"] == pouredArea["simplePCB-B_Cu.gbr"])
    }
}
