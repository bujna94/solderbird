import Foundation
import PCBCore
import Testing
@testable import PCBExport

struct GerberTests {
    @Test func twoLayerFileSet() throws {
        let names = try Fixture.files(layerCount: 2).keys.sorted()
        #expect(names == [
            "simplePCB-B_Cu.gbr", "simplePCB-B_Mask.gbr", "simplePCB-B_Paste.gbr", "simplePCB-B_Silkscreen.gbr",
            "simplePCB-Edge_Cuts.gbr",
            "simplePCB-F_Cu.gbr", "simplePCB-F_Mask.gbr", "simplePCB-F_Paste.gbr", "simplePCB-F_Silkscreen.gbr",
            "simplePCB-NPTH.drl", "simplePCB-PTH.drl", "simplePCB-bom.csv", "simplePCB-cpl.csv",
        ])
    }

    @Test func fourLayerFileSetAndFunctions() throws {
        var options = Fixture.options
        options.baseName = "board"
        let files = try Fixture.files(layerCount: 4, options: options)
        #expect(files.count == 15)
        #expect(files["board-F_Cu.gbr"]?.contains("%TF.FileFunction,Copper,L1,Top*%") == true)
        #expect(files["board-In1_Cu.gbr"]?.contains("%TF.FileFunction,Copper,L2,Inr*%") == true)
        #expect(files["board-In2_Cu.gbr"]?.contains("%TF.FileFunction,Copper,L3,Inr*%") == true)
        #expect(files["board-B_Cu.gbr"]?.contains("%TF.FileFunction,Copper,L4,Bot*%") == true)
        #expect(files["board-F_Mask.gbr"]?.contains("%TF.FilePolarity,Negative*%") == true)
        #expect(files["board-B_Silkscreen.gbr"]?.contains("%TF.FileFunction,Legend,Bot*%") == true)
        #expect(files["board-Edge_Cuts.gbr"]?.contains("%TF.FileFunction,Profile,NP*%") == true)
        #expect(files["board-PTH.drl"]?.contains("TF.FileFunction,Plated,1,4,PTH") == true)
    }

    @Test(arguments: [2, 4]) func everyGerberIsWellFormed(layerCount: Int) throws {
        let files = try Fixture.files(layerCount: layerCount)
        for (name, text) in files where name.hasSuffix(".gbr") {
            #expect(text.hasSuffix("M02*\n"), "\(name) must end with M02")
            #expect(text.contains("%FSLAX46Y46*%\n%MOMM*%"), "\(name) format and units")
            #expect(text.contains("%TF.GenerationSoftware,Solderbird,Solderbird,0.1*%"))
            #expect(text.contains("%TF.CreationDate,2026-09-21T15:13:20+01:00*%"))
            #expect(text.contains("%TF.SameCoordinates*%"))
            #expect(text.contains("%TF.FileFunction,"))
            #expect(text.contains("%TF.FilePolarity,"))
            #expect(text.filter { $0 == "%" }.count.isMultiple(of: 2), "\(name) has unbalanced %")

            var defined: Set<Int> = []
            var multiQuadrant = false
            for line in text.split(separator: "\n").map(String.init) {
                if let match = line.firstMatch(of: /^%ADD(\d+)/) {
                    defined.insert(Int(match.1)!)
                } else if let match = line.wholeMatch(of: /D(\d+)\*/) {
                    #expect(defined.contains(Int(match.1)!), "\(name) uses D\(match.1) before defining it")
                }
                if line == "G75*" { multiQuadrant = true }
                if line == "G02*" || line == "G03*" {
                    #expect(multiQuadrant, "\(name) draws arcs before G75")
                }
                // Every coordinate lies on the board.
                if !line.hasPrefix("%"), let match = line.firstMatch(of: /X(-?\d+)Y(-?\d+)/) {
                    let x = Int64(match.1)!, y = Int64(match.2)!
                    #expect((0...Fixture.width.nanometers).contains(x) && (0...Fixture.height.nanometers).contains(y), "\(name): \(line)")
                }
            }
        }
    }

    @Test func padFlashesUseBoardCoordinates() throws {
        let files = try Fixture.files()
        let top = flashes(in: files["simplePCB-F_Cu.gbr"]!)
        let bottom = flashes(in: files["simplePCB-B_Cu.gbr"]!)

        // R1 pad 1: footprint (-0.8, 0) at (10, 10), exact nanometers.
        #expect(top.contains(Flash(aperture: "R,0.9X0.95", x: 9_200_000, y: 10_000_000)))
        // R2 is on the bottom, turned 90°: (-0.8, 0) mirrors to (0.8, 0) and
        // turns to (0, 0.8), and the pad's long side now runs along X.
        #expect(bottom.contains(Flash(aperture: "R,0.95X0.9", x: 20_000_000, y: 10_800_000)))
        #expect(!top.contains { $0.x == 20_000_000 && $0.y == 10_800_000 })
        // U1 pad 4 is defined on the bottom of a top-side part.
        #expect(bottom.contains { $0.aperture.hasPrefix("O,") || $0.aperture.hasPrefix("Oval,") })
        #expect(!top.contains { $0.aperture.hasPrefix("Oval,") })
        // Through-hole pads are on both sides; the via too.
        for flashesOnSide in [top, bottom] {
            #expect(flashesOnSide.contains(Flash(aperture: "R,1.7X1.7", x: 25_000_000, y: 25_000_000)))
            #expect(flashesOnSide.contains(Flash(aperture: "C,0.6", x: 15_000_000, y: 10_000_000)))
        }
    }

    @Test func rotatedAndRoundedPadsUseMacros() throws {
        let copper = try Fixture.files()["simplePCB-F_Cu.gbr"]!
        #expect(copper.contains("%AMRoundRect*"))
        #expect(copper.contains("%AMRotRect*"))
        // U1 pad 1 sits at (-1, 0) turned 30° about (35, 15).
        let x = Int64((35 - cos(Double.pi / 6)) * 1e6), y = Int64((15 - sin(Double.pi / 6)) * 1e6)
        let pad = try #require(flashes(in: copper).first { abs($0.x - x) <= 1 && abs($0.y - y) <= 1 })
        #expect(pad.aperture.hasPrefix("RoundRect,0.075X"))
        // The 0.3 × 0.8 mm pad with 0.075 mm corners has corner centers at
        // (±0.075, ±0.325) before turning; check the first one turned 30°.
        let parameters = pad.aperture.dropFirst("RoundRect,".count).split(separator: "X").compactMap { Double($0) }
        #expect(parameters.count == 9)
        let cornerX = -0.075 * cos(Double.pi / 6) + 0.325 * sin(Double.pi / 6)
        #expect(abs(parameters[1] - cornerX) < 1e-6)
    }

    @Test func copperCarriesX2Attributes() throws {
        let files = try Fixture.files(layerCount: 4)
        let top = files["simplePCB-F_Cu.gbr"]!
        #expect(top.contains("%TA.AperFunction,SMDPad,CuDef*%"))
        #expect(top.contains("%TA.AperFunction,ComponentPad*%"))
        #expect(top.contains("%TA.AperFunction,ViaPad*%"))
        #expect(top.contains("%TA.AperFunction,Conductor*%"))
        #expect(top.contains("%TO.P,R1,1*%\n%TO.N,GND*%\n%TO.C,R1*%"))

        // Inner layers carry only what goes through the board.
        let inner = flashes(in: files["simplePCB-In1_Cu.gbr"]!)
        #expect(inner.contains(Flash(aperture: "R,1.7X1.7", x: 25_000_000, y: 25_000_000)))
        #expect(inner.contains(Flash(aperture: "C,0.6", x: 15_000_000, y: 10_000_000)))
        #expect(!inner.contains { $0.x == 9_200_000 && $0.y == 10_000_000 })
        #expect(!files["simplePCB-In1_Cu.gbr"]!.contains("D01*"))
        #expect(!files["simplePCB-In1_Cu.gbr"]!.contains("SMDPad"))
    }

    @Test func solderMaskOpensPadsAndTentsVias() throws {
        let mask = flashes(in: try Fixture.files()["simplePCB-F_Mask.gbr"]!)
        // 0.05 mm expansion on each side.
        #expect(mask.contains(Flash(aperture: "R,1X1.05", x: 9_200_000, y: 10_000_000)))
        #expect(!mask.contains { $0.x == 15_000_000 && $0.y == 10_000_000 })
        // Mechanical holes and mounting holes are opened too.
        #expect(mask.contains(Flash(aperture: "C,1.1", x: 27_540_000, y: 28_000_000)))
        #expect(mask.contains(Flash(aperture: "C,3.3", x: 5_000_000, y: 5_000_000)))
        #expect(mask.contains(Flash(aperture: "C,4.3", x: 5_000_000, y: 35_000_000)))

        var options = Fixture.options
        options.tentVias = false
        options.solderMaskExpansion = .mm(0.1)
        let untented = flashes(in: try Fixture.files(options: options)["simplePCB-B_Mask.gbr"]!)
        #expect(untented.contains(Flash(aperture: "C,0.8", x: 15_000_000, y: 10_000_000)))
    }

    @Test func pasteHasOnlySMDPads() throws {
        let files = try Fixture.files()
        let top = flashes(in: files["simplePCB-F_Paste.gbr"]!)
        #expect(top.contains(Flash(aperture: "R,0.9X0.95", x: 9_200_000, y: 10_000_000)))
        #expect(!top.contains { $0.x == 25_000_000 && $0.y == 25_000_000 })
        #expect(top.count == 2 + 2 + 2 + 3) // R1, C10, C2, U1 pads 1–3
        let bottom = flashes(in: files["simplePCB-B_Paste.gbr"]!)
        #expect(bottom.count == 2 + 1) // R2, U1 pad 4
    }

    @Test func silkscreenHasGraphicsAndReferences() throws {
        let files = try Fixture.files()
        let top = files["simplePCB-F_Silkscreen.gbr"]!
        #expect(top.contains("D01*"))
        #expect(top.contains("G36*")) // filled polygon
        #expect(top.contains("G02*")) // clockwise arc
        #expect(flashes(in: top).contains(Flash(aperture: "C,0.5", x: 23_800_000, y: 26_200_000)))
        // Courtyard-only graphics stay off the silkscreen.
        #expect(!top.contains("X9200000Y9600000"))

        // R2's silkscreen line is mirrored onto the bottom.
        let bottom = files["simplePCB-B_Silkscreen.gbr"]!
        #expect(bottom.contains("X19400000Y10200000D02*\nG01*\nX19400000Y9800000D01*"))

        var options = Fixture.options
        options.referenceText.isEnabled = false
        let withoutText = try Fixture.files(options: options)["simplePCB-F_Silkscreen.gbr"]!
        #expect(withoutText.count < top.count)
    }

    @Test func boardTextIsOnItsSilkscreenMirroredOnTheBottom() throws {
        var design = Fixture.design()
        design.texts = [
            BoardText(text: "1", position: .mm(30, 35)),
            BoardText(text: "1", position: .mm(30, 35), side: .bottom, strokeWidth: .mm(0.2)),
        ]
        let files = try ManufacturingExport.files(for: design, options: Fixture.options).mapValues { String(decoding: $0, as: UTF8.self) }
        let top = files["simplePCB-F_Silkscreen.gbr"]!
        let bottom = files["simplePCB-B_Silkscreen.gbr"]!
        // The "1" starts at its flag: 2.5 font units left of its middle and
        // 6.5 above, at 1 mm per 21 units.
        #expect(top.contains("X29880952Y35309524D02*"))
        #expect(!top.contains("X30119048Y35309524D02*"))
        #expect(top.contains("C,0.15*%"))
        // On the bottom it's mirrored about its middle.
        #expect(bottom.contains("X30119048Y35309524D02*"))
        #expect(!bottom.contains("X29880952Y35309524D02*"))
        #expect(bottom.contains("C,0.2*%"))
    }

    @Test func outlineUsesExactArcs() throws {
        let outline = try Fixture.files()["simplePCB-Edge_Cuts.gbr"]!
        #expect(outline.contains("%TA.AperFunction,Profile*%"))
        #expect(outline.contains("G03*"))
        // The first corner: from (48, 0) a quarter turn about (48, 2) to (50, 2).
        #expect(outline.contains("X50000000Y2000000I0J2000000D01*"))
        // The cutout is a full circle starting and ending at (43, 30).
        #expect(outline.contains("X43000000Y30000000D02*"))
        #expect(outline.contains("X43000000Y30000000I-3000000J0D01*"))
        // Mounting holes are drilled, not routed.
        #expect(!outline.contains("X6600000Y5000000"))
    }

    @Test func invalidDesignsThrow() {
        var missing = Fixture.design()
        missing.footprints.removeValue(forKey: Fixture.package.id)
        #expect(throws: ExportError.missingFootprint(reference: "U1", footprint: "Test:QFN")) {
            try ManufacturingExport.files(for: missing)
        }

        var blind = Fixture.design(layerCount: 4)
        blind.vias[0].span = CopperLayer.top...CopperLayer(index: 1)
        #expect(throws: ExportError.blindOrBuriedVia(at: .mm(15, 10))) {
            try ManufacturingExport.files(for: blind)
        }
    }

    @Test func numbersAreExact() {
        #expect(gerberDecimal(.nm(950_000)) == "0.95")
        #expect(gerberDecimal(.nm(-400_000)) == "-0.4")
        #expect(gerberDecimal(.mm(3)) == "3")
        #expect(gerberDecimal(.nm(1)) == "0.000001")
        #expect(decimalMillimeters(.nm(12_345_650), fractionDigits: 4) == "12.3457")
        #expect(decimalMillimeters(.nm(-12_345_650), fractionDigits: 4) == "-12.3457")
        #expect(decimalMillimeters(.mm(3), fractionDigits: 4, keepDecimalPoint: true) == "3.0")
        #expect(gerberField("A,B*C%D\\") == "A\\u002CB\\u002AC\\u0025D\\u005C")
    }

    @Test func strokeFontCoversPrintableASCII() {
        #expect(StrokeFont.glyphs.count == 95)
        #expect(StrokeFont.polylines("A").count == 3)
        #expect(StrokeFont.polylines(" ").isEmpty)
        // Unknown characters fall back to "?".
        #expect(StrokeFont.polylines("é").count == StrokeFont.polylines("?").count)

    }

    @Test func referenceLabelPlacement() {
        let style = ExportOptions.ReferenceText()
        let board = Rect(.mm(0, 0), .mm(50, 40))
        func place(_ text: String, _ courtyard: Rect, pads: [Rect] = [], side: BoardSide = .top) -> LabelPlacement? {
            ReferenceLabel.placement(text: text, courtyard: courtyard, pads: pads, board: board, side: side, style: style)
        }

        let roomy = Rect(.mm(10, 10), .mm(14, 12))
        #expect(place("R1", roomy) == LabelPlacement(center: .mm(12, 11), vertical: false, mirrored: false))
        // Tall courtyards get vertical text; bottom text is mirrored.
        #expect(place("U1", Rect(.mm(10, 10), .mm(12, 16)), side: .bottom) == LabelPlacement(center: .mm(11, 13), vertical: true, mirrored: true))
        // Over a pad, or too big for the courtyard: just above the courtyard,
        // one stroke width clear of it.
        let above = LabelPlacement(center: .mm(12, 12 + 0.15 + 0.575), vertical: false, mirrored: false)
        #expect(place("R1", roomy, pads: [Rect(.mm(11.5, 10.5), .mm(12.5, 11.5))]) == above)
        #expect(place("R123", Rect(.mm(11.2, 11.6), .mm(12.8, 12))) == above)
        // Never off the board.
        #expect(place("R1", Rect(.mm(10, 38), .mm(11, 39.5))) == nil)
    }
}
