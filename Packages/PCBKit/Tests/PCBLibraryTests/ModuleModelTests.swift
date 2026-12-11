import PCBCore
import PCBLibrary
import Testing

/// ESP32 modules KiCad has no 3D model of show Espressif's own, placed over
/// their pads, not a plain box.
struct ModuleModelTests {
    @Test(arguments: [("esp32-s3-mini-1", "ESP32-S3-MINI-1", 20.5), ("esp32-s3-mini-1u", "ESP32-S3-MINI-1U", 15.4)])
    func espressifModelsSitOverTheirPads(id: String, model name: String, length: Double) throws {
        let library = PartLibrary.builtIn
        let footprint = try #require(library.part(id: id)).footprint
        let model = try #require(footprint.model)
        #expect(model.name == name)
        let bounds = try #require(library.mesh(named: name)?.bounds)
        // The mesh's outline in footprint coordinates (both Y up).
        let offset = model.offset.map { Float($0) }
        let minX = bounds.min.x + offset[0], maxX = bounds.max.x + offset[0]
        let minY = bounds.min.y + offset[1], maxY = bounds.max.y + offset[1]
        #expect(abs(Double(maxX - minX) - 15.4) < 0.3 && abs(Double(maxY - minY) - length) < 0.3, "\(maxX - minX) × \(maxY - minY)")
        #expect(abs(Double(bounds.min.z + offset[2])) < 0.01, "stands on the board")
        // The pads sit at the end away from the antenna.
        let padsTop = footprint.pads.map { Float($0.contour.bounds.max.y.millimeters) }.max() ?? 0
        let padsBottom = footprint.pads.map { Float($0.contour.bounds.min.y.millimeters) }.min() ?? 0
        #expect(abs(padsBottom - minY) < 0.6, "pads reach the module's far end: \(padsBottom) vs \(minY)")
        if length > 16 { #expect(maxY - padsTop > 4, "antenna clear of pads") }
        for pad in footprint.pads {
            let at = pad.contour.bounds.center
            #expect(Float(at.x.millimeters) > minX - 0.2 && Float(at.x.millimeters) < maxX + 0.2 && Float(at.y.millimeters) > minY - 0.2 && Float(at.y.millimeters) < maxY + 0.2, "pad \(pad.number) at \(at)")
        }
    }
}

/// A board keeps its own copy of each footprint: one made when the module
/// was a plain box takes the library's real model when opened.
struct AdoptLibraryModelsTests {
    @Test func aPlaceholderBoxBecomesTheRealModel() throws {
        let library = PartLibrary.builtIn
        let part = try #require(library.part(id: "esp32-s3-mini-1u"))
        var design = Design(board: .rectangular(width: .mm(30), height: .mm(30)))
        try DesignEdit.place(part, at: Placement(position: .mm(15, 15))).apply(to: &design)
        // As saved from iPhone before the update.
        let id = part.footprint.id
        design.footprints[id]?.model = ModelReference(name: "simplePCB_Body:module:15.4x15.4x3@0,0")
        design.parts[0].library.model3D = "simplePCB_Body:module:15.4x15.4x3@0,0"

        let adopted = design.adoptLibraryModels(from: library)
        #expect(adopted)
        #expect(design.footprints[id]?.model?.name == "ESP32-S3-MINI-1U")
        #expect(design.parts[0].library.model3D == "ESP32-S3-MINI-1U")
        let again = design.adoptLibraryModels(from: library)
        #expect(!again, "nothing more to do")
    }

    @Test func differentPadsKeepTheirOwnModel() throws {
        let library = PartLibrary.builtIn
        let part = try #require(library.part(id: "esp32-s3-mini-1u"))
        var design = Design(board: .rectangular(width: .mm(30), height: .mm(30)))
        try DesignEdit.place(part, at: Placement(position: .mm(15, 15))).apply(to: &design)
        let id = part.footprint.id
        design.footprints[id]?.model = ModelReference(name: "simplePCB_Body:module:15.4x15.4x3@0,0")
        design.footprints[id]?.pads.removeLast()
        let adopted = design.adoptLibraryModels(from: library)
        #expect(!adopted)
    }
}

struct BareCopperTextTests {
    /// Wire pads and test points have nothing on them to hide text.
    @Test func textBesideWirePadsIsntUnderAPart() throws {
        let library = PartLibrary.builtIn
        var design = Design(board: .rectangular(width: .mm(30), height: .mm(30)))
        try DesignEdit.place(try #require(library.part(id: "battery-pads")), at: Placement(position: .mm(15, 15))).apply(to: &design)
        let pads = design.parts[0]
        let courtyard = try #require(design.courtyard(of: pads)?.bounds)
        // In the courtyard, clear of the pads.
        let text = BoardText(text: "BAT", position: Point(x: courtyard.center.x, y: courtyard.max.y - .mm(0.4)), height: .mm(0.6), strokeWidth: .mm(0.1))
        design.texts = [text]
        #expect(design.partsUnder(text).isEmpty)
    }
}
