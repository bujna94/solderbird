import Foundation
import PCBCore
import Testing
@testable import PCBExport

struct DrillTests {
    @Test func platedDrillFile() throws {
        let drill = try Fixture.files()["simplePCB-PTH.drl"]!
        let lines = drill.split(separator: "\n").map(String.init)
        #expect(lines.first == "M48")
        #expect(lines.last == "M30")
        #expect(lines.contains("FMAT,2"))
        #expect(lines.contains("METRIC"))
        #expect(lines.contains("; #@! TF.FileFunction,Plated,1,2,PTH"))

        let tools = lines.filter { $0.wholeMatch(of: /T\d+C[\d.]+/) != nil }
        #expect(tools == ["T1C0.3", "T2C0.6", "T3C1.0", "T4C3.2"])
        #expect(lines.contains("; #@! TA.AperFunction,Plated,PTH,ViaDrill"))
        #expect(lines.contains("; #@! TA.AperFunction,Plated,PTH,MechanicalDrill"))

        let holes = lines.filter { $0.hasPrefix("X") }
        #expect(holes.count == 5) // via, slot, two round pads, plated mounting hole
        // J1 pad 3: a 0.6 × 1.8 mm slot centered at (30.08, 25), running along Y.
        #expect(holes.contains("X30.08Y24.4G85X30.08Y25.6"))
        #expect(holes.contains("X15.0Y10.0"))
        #expect(holes.contains("X5.0Y35.0"))
        // Tools are declared before the header ends and used after it.
        let headerEnd = try #require(lines.firstIndex(of: "%"))
        #expect(lines.firstIndex(of: "T1C0.3")! < headerEnd)
        #expect(lines.firstIndex(of: "T1")! > headerEnd)
    }

    @Test func unplatedDrillFile() throws {
        let lines = try Fixture.files()["simplePCB-NPTH.drl"]!.split(separator: "\n").map(String.init)
        #expect(lines.contains("; #@! TF.FileFunction,NonPlated,1,2,NPTH"))
        #expect(lines.filter { $0.wholeMatch(of: /T\d+C[\d.]+/) != nil } == ["T1C1.0", "T2C3.2"])
        #expect(lines.filter { $0.hasPrefix("X") } == ["X27.54Y28.0", "X5.0Y5.0", "X45.0Y5.0"])
    }

    @Test func slotsTurnWithTheirPad() throws {
        var design = Fixture.design()
        let index = try #require(design.parts.firstIndex { $0.reference == "J1" })
        design.parts[index].placement = Placement(position: .mm(25, 25), rotation: .degrees(90), side: .bottom)
        let drill = String(decoding: try ManufacturingExport.files(for: design, options: Fixture.options)["simplePCB-PTH.drl"]!, as: UTF8.self)
        // Pad 3 at (5.08, 0) mirrors to (-5.08, 0) and turns to (0, -5.08);
        // the slot along the pad's Y now runs along board X.
        #expect(drill.contains("X25.6Y19.92G85X24.4Y19.92"))
    }
}

struct AssemblyTests {
    @Test func jlcpcbBOMGroupsAndSortsNaturally() throws {
        var options = Fixture.options
        options.lcscPartNumbers = ["CL10B104KB8NNNC": "C1525"]
        let bom = try Fixture.files(options: options)["simplePCB-bom.csv"]!
        #expect(bom == """
            Comment,Designator,Footprint,LCSC Part #\r
            100nF,"C2,C10",R_0603,C1525\r
            ,J1,Conn_TH,\r
            10k,"R1,R2",R_0603,\r
            ABC123,U1,QFN,\r

            """)
    }

    @Test func partsWithNoValueAreToldApartByWhatTheyAre() throws {
        var design = Fixture.design()
        design.parts = ["Q1": "Transistor_FET:BSS138", "Q2": "Transistor_FET:BSS138", "D1": "Diode:BAT54"].sorted { $0.key < $1.key }.map { reference, symbol in
            Part(reference: reference, library: LibraryReference(footprint: Fixture.chip.id, symbol: symbol), placement: Placement(position: .mm(10, 10)))
        }
        design.nets = []
        design.tracks = []
        design.vias = []
        let bom = try #require(try ManufacturingExport.files(for: design, options: Fixture.options)["simplePCB-bom.csv"])
        #expect(String(decoding: bom, as: UTF8.self) == """
            Comment,Designator,Footprint,LCSC Part #\r
            BAT54,D1,R_0603,\r
            BSS138,"Q1,Q2",R_0603,\r

            """)
    }

    @Test func genericBOM() throws {
        var options = Fixture.options
        options.bomFormat = .generic
        options.manufacturers = ["CL10B104KB8NNNC": "Samsung"]
        let rows = try Fixture.files(options: options)["simplePCB-bom.csv"]!.components(separatedBy: "\r\n")
        #expect(rows[0] == "Designator,Quantity,Value,Footprint,MPN,Manufacturer")
        #expect(rows[1] == "\"C2,C10\",2,100nF,R_0603,CL10B104KB8NNNC,Samsung")
        #expect(rows[3] == "\"R1,R2\",2,10k,R_0603,,")
    }

    @Test func pickAndPlace() throws {
        let cpl = try Fixture.files()["simplePCB-cpl.csv"]!
        // Parts are listed at the middle of their pads: J1's origin is its
        // pin 1, but it's placed by its center between pins 1 and 3.
        #expect(cpl == """
            Designator,Mid X,Mid Y,Layer,Rotation\r
            C2,14mm,20mm,Top,0\r
            C10,10mm,20mm,Top,0\r
            J1,27.54mm,25mm,Top,0\r
            R1,10mm,10mm,Top,0\r
            R2,20mm,10mm,Bottom,90\r
            U1,35mm,15mm,Top,30\r

            """)

        var design = Fixture.design()
        design.parts[0].placement = Placement(position: .mm(12.5, 3.25), rotation: .degrees(-90.5))
        let moved = String(decoding: try ManufacturingExport.files(for: design)["simplePCB-cpl.csv"]!, as: UTF8.self)
        #expect(moved.contains("R1,12.5mm,3.25mm,Top,269.5\r\n"))
    }

    @Test func naturalOrder() {
        let sorted = ["C10", "R1", "C2", "C1", "U10", "U9", "c3", "C02", "J1A", "J1"].sorted(by: naturalLess)
        #expect(sorted == ["C1", "C02", "C2", "c3", "C10", "J1", "J1A", "R1", "U9", "U10"])
    }

    @Test func csvQuoting() {
        #expect(csvText([["a", "b,c", "say \"hi\""]]) == "a,\"b,c\",\"say \"\"hi\"\"\"\r\n")
    }
}
