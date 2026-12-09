import Foundation
import PCBCore
import Testing
@testable import PCBExport

/// Polygon pads (KiCad's custom and trapezoid pads) in the manufacturing
/// files: flashed with an outline macro of their exact shape.
struct PolygonPadExportTests {
    /// An L: a 1 mm square anchor with an arm running 2 mm right and then
    /// 1 mm up, in the pad's own frame.
    static let outline: [Point] = [
        .mm(-0.5, -0.5), .mm(2.5, -0.5), .mm(2.5, 1.5), .mm(1.5, 1.5), .mm(1.5, 0.5), .mm(-0.5, 0.5),
    ]

    static let footprint = Footprint(
        id: "Test:Custom",
        pads: [
            Pad(number: "1", kind: .smd, shape: .polygon(points: outline), position: .mm(0, 0), size: .mm(3, 2)),
            Pad(number: "2", kind: .smd, shape: .rectangle, position: .mm(-3, 0), size: .mm(1, 1)),
        ],
        courtyard: .rectangle(Rect(.mm(-4, -1), .mm(3, 2)))
    )

    static func design() -> Design {
        var board = Board.rectangular(width: .mm(40), height: .mm(30))
        board.stackup = Stackup(copperLayerCount: 2)
        let top = Part(reference: "U1", library: LibraryReference(footprint: footprint.id), placement: Placement(position: .mm(10, 10)))
        let bottom = Part(reference: "U2", library: LibraryReference(footprint: footprint.id), placement: Placement(position: .mm(25, 15), rotation: .degrees(90), side: .bottom))
        let net = Net(name: "RF", pins: [PinReference(part: top.id, pad: "1")])
        return Design(board: board, parts: [top, bottom], footprints: [footprint.id: footprint], nets: [net])
    }

    static func files(options: ExportOptions = Fixture.options) throws -> [String: String] {
        try ManufacturingExport.files(for: design(), options: options).mapValues { String(decoding: $0, as: UTF8.self) }
    }

    /// The outline macros of a Gerber file by name: each primitive's
    /// exposure and points in nanometers.
    static func macros(in gerber: String) -> [String: [(exposure: Int, points: [Point])]] {
        var result: [String: [(Int, [Point])]] = [:]
        var name: String?
        var body = ""
        for line in gerber.split(separator: "\n").map(String.init) {
            if let match = line.wholeMatch(of: /%AM(PadOutline\d+)\*/) {
                name = String(match.1)
                body = ""
                continue
            }
            guard let current = name else { continue }
            body += line
            guard line.hasSuffix("%") else { continue }
            var primitives: [(Int, [Point])] = []
            for statement in body.dropLast().split(separator: "*") where statement.hasPrefix("4,") {
                let numbers = statement.split(separator: ",").compactMap { Double($0) }
                let count = Int(numbers[2])
                var points: [Point] = []
                for index in 0...count {
                    points.append(Point(x: .nm(Int64((numbers[3 + index * 2] * 1e6).rounded())), y: .nm(Int64((numbers[4 + index * 2] * 1e6).rounded()))))
                }
                #expect(numbers.count == 3 + (count + 1) * 2 + 1, "outline \(current) has n + 1 points and a rotation")
                #expect(points.first == points.last, "outline \(current) closes")
                primitives.append((Int(numbers[1]), Array(points.dropLast())))
            }
            result[current] = primitives
            name = nil
        }
        return result
    }

    @Test func copperFlashesTheExactOutline() throws {
        let copper = try Self.files()["simplePCB-F_Cu.gbr"]!
        let flash = try #require(flashes(in: copper).first { $0.x == 10_000_000 && $0.y == 10_000_000 })
        let macros = Self.macros(in: copper)
        let shape = try #require(macros[flash.aperture])
        #expect(shape.count == 1)
        #expect(shape[0].exposure == 1)
        // Relative to the flash point, as the pad lies: the same ring.
        #expect(Set(shape[0].points) == Set(Self.outline))
        // The pad keeps its X2 identity, as a flashed SMD pad.
        #expect(copper.contains("%TA.AperFunction,SMDPad,CuDef*%\n%ADD10PadOutline1*%"))
        #expect(copper.contains("%TO.P,U1,1*%\n%TO.N,RF*%\n%TO.C,U1*%"))
        // The rectangle next to it is still a standard aperture.
        #expect(flashes(in: copper).contains(Flash(aperture: "R,1X1", x: 7_000_000, y: 10_000_000)))
    }

    @Test func bottomPartsMirrorTheOutline() throws {
        let copper = try Self.files()["simplePCB-B_Cu.gbr"]!
        let flash = try #require(flashes(in: copper).first { $0.x == 25_000_000 && $0.y == 15_000_000 })
        let shape = try #require(Self.macros(in: copper)[flash.aperture])
        // Flipped (x → -x) and then turned 90°: (x, y) → (-y, -x).
        let expected = Set(Self.outline.map { Point(x: .zero - $0.y, y: .zero - $0.x) })
        #expect(Set(shape[0].points) == expected)
    }

    @Test func maskOpeningGrowsAndPasteShrinks() throws {
        var options = Fixture.options
        options.solderMaskExpansion = .mm(0.1)
        options.pasteExpansion = .mm(-0.05)
        let files = try Self.files(options: options)

        func region(_ name: String) throws -> PolygonSet {
            let gerber = try #require(files[name])
            let flash = try #require(flashes(in: gerber).first { $0.x == 10_000_000 && $0.y == 10_000_000 })
            let shape = try #require(Self.macros(in: gerber)[flash.aperture])
            return PolygonSet(rings: shape.map(\.points), fillRule: .evenOdd)
        }
        let copper = PolygonSet(rings: [Self.outline])
        let mask = try region("simplePCB-F_Mask.gbr")
        let paste = try region("simplePCB-F_Paste.gbr")
        // Grown evenly by 0.1 mm with round corners: the copper's 4 mm² plus
        // its 10 mm perimeter × 0.1, a quarter circle at each of the five
        // outside corners, less the strips' overlap at the inside corner.
        let grown = 4 + 10 * 0.1 + 5 * .pi * 0.01 / 4 - 0.01
        #expect(abs(mask.area - grown) < 0.01)
        #expect(mask.subtracting(copper.offset(by: .mm(0.1))).area < 1e-4)
        #expect(copper.subtracting(mask).isEmpty)
        // Shrunk by 0.05 mm: inside the copper, smaller by about the perimeter × 0.05.
        #expect(paste.subtracting(copper).area < 1e-6)
        #expect(abs(copper.area - paste.area - 10 * 0.05) < 0.02)
    }

    @Test func everyFileStaysWellFormed() throws {
        for (name, text) in try Self.files() where name.hasSuffix(".gbr") {
            #expect(text.filter { $0 == "%" }.count.isMultiple(of: 2), "\(name) has unbalanced %")
            var defined: Set<Int> = []
            for line in text.split(separator: "\n").map(String.init) {
                if let match = line.firstMatch(of: /^%ADD(\d+)/) {
                    defined.insert(Int(match.1)!)
                } else if let match = line.wholeMatch(of: /D(\d+)\*/) {
                    #expect(defined.contains(Int(match.1)!), "\(name) uses D\(match.1) before defining it")
                }
            }
            // Each macro is defined once, before the apertures that use it.
            for match in text.matches(of: /%ADD\d+(PadOutline\d+)\*%/) {
                let definition = try #require(text.range(of: "%AM\(match.1)*"))
                #expect(definition.lowerBound < match.range.lowerBound)
            }
        }
    }

    @Test func pickAndPlaceUsesTheAnchors() throws {
        let placement = try #require(try Self.files()["simplePCB-cpl.csv"])
        #expect(placement.contains("U1"))
        #expect(placement.contains("U2"))
    }
}
