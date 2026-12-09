import Foundation
import PCBCore
@testable import PCBExport

/// A 50 × 40 mm board exercising every export path: SMD and through-hole
/// pads, a rotated part, a bottom-side part, rounded and rotated pads, a
/// drilled slot, a mechanical hole, plated and unplated mounting holes, a
/// cutout, a track and a via.
enum Fixture {
    static let width = Length.mm(50)
    static let height = Length.mm(40)

    static let chip = Footprint(
        id: "Test:R_0603",
        pads: [
            Pad(number: "1", kind: .smd, shape: .rectangle, position: .mm(-0.8, 0), size: .mm(0.9, 0.95)),
            Pad(number: "2", kind: .smd, shape: .rectangle, position: .mm(0.8, 0), size: .mm(0.9, 0.95)),
        ],
        graphics: [
            FootprintGraphic(layer: .silkscreen, shape: .line(from: .mm(-0.2, 0.6), to: .mm(0.2, 0.6)), strokeWidth: .mm(0.12)),
            FootprintGraphic(layer: .fabrication, shape: .line(from: .mm(-0.8, -0.4), to: .mm(0.8, -0.4)), strokeWidth: .mm(0.1)),
        ],
        courtyard: .rectangle(Rect(.mm(-1.5, -0.8), .mm(1.5, 0.8)))
    )

    static let connector = Footprint(
        id: "Test:Conn_TH",
        pads: [
            Pad(number: "1", kind: .throughHole, shape: .rectangle, position: .mm(0, 0), size: .mm(1.7, 1.7), drill: .round(.mm(1))),
            Pad(number: "2", kind: .throughHole, shape: .circle, position: .mm(2.54, 0), size: .mm(1.7, 1.7), drill: .round(.mm(1))),
            Pad(number: "3", kind: .throughHole, shape: .oval, position: .mm(5.08, 0), size: .mm(1.2, 2.4), drill: Pad.Drill(size: .mm(0.6, 1.8))),
            Pad(number: "", kind: .mechanical, shape: .circle, position: .mm(2.54, 3), size: .mm(1, 1), drill: .round(.mm(1))),
        ],
        graphics: [
            FootprintGraphic(layer: .silkscreen, shape: .circle(center: .mm(-1.2, 1.2), radius: .mm(0.2)), strokeWidth: .mm(0.1), filled: true),
            FootprintGraphic(layer: .silkscreen, shape: .arc(center: .mm(2.54, 0), from: .mm(1.04, 1.5), to: .mm(4.04, 1.5), clockwise: true), strokeWidth: .mm(0.12)),
            FootprintGraphic(layer: .silkscreen, shape: .polygon([.mm(-1.4, -1.9), .mm(6.4, -1.9), .mm(6.4, -1.7), .mm(-1.4, -1.7)]), strokeWidth: .zero, filled: true),
        ],
        courtyard: .rectangle(Rect(.mm(-1.5, -2), .mm(6.5, 4.5)))
    )

    static let package = Footprint(
        id: "Test:QFN",
        pads: [
            Pad(number: "1", kind: .smd, shape: .roundedRectangle(ratio: 0.25), position: .mm(-1, 0), size: .mm(0.3, 0.8)),
            Pad(number: "2", kind: .smd, shape: .roundedRectangle(ratio: 0.25), position: .mm(1, 0), size: .mm(0.3, 0.8)),
            Pad(number: "3", kind: .smd, shape: .rectangle, position: .mm(0, 1), rotation: .degrees(45), size: .mm(0.5, 0.5)),
            // Defined on the far side of the footprint, so it lands opposite the part.
            Pad(number: "4", kind: .smd, shape: .oval, position: .mm(0, -1), size: .mm(0.6, 0.3), side: .bottom),
        ],
        courtyard: .rectangle(Rect(.mm(-2, -2), .mm(2, 2)))
    )

    static func design(layerCount: Int = 2) -> Design {
        var board = Board.rectangular(width: width, height: height, cornerRadius: .mm(2))
        board.stackup = Stackup(copperLayerCount: layerCount)
        board.cutouts = [.circle(center: .mm(40, 30), radius: .mm(3))]
        board.holes = [
            MountingHole(position: .mm(5, 5), diameter: .mm(3.2)),
            MountingHole(position: .mm(45, 5), diameter: .mm(3.2)),
            MountingHole(position: .mm(5, 35), diameter: .mm(3.2), plated: true),
        ]

        let r1 = Part(reference: "R1", library: LibraryReference(footprint: chip.id), value: "10k", placement: Placement(position: .mm(10, 10)))
        let r2 = Part(reference: "R2", library: LibraryReference(footprint: chip.id), value: "10k", placement: Placement(position: .mm(20, 10), rotation: .degrees(90), side: .bottom))
        let c10 = Part(reference: "C10", library: LibraryReference(footprint: chip.id), mpn: "CL10B104KB8NNNC", value: "100nF", placement: Placement(position: .mm(10, 20)))
        let c2 = Part(reference: "C2", library: LibraryReference(footprint: chip.id), mpn: "CL10B104KB8NNNC", value: "100nF", placement: Placement(position: .mm(14, 20)))
        let j1 = Part(reference: "J1", library: LibraryReference(footprint: connector.id), placement: Placement(position: .mm(25, 25)))
        let u1 = Part(reference: "U1", library: LibraryReference(footprint: package.id), mpn: "ABC123", placement: Placement(position: .mm(35, 15), rotation: .degrees(30)))

        let ground = Net(name: "GND", netClass: .ground, pins: [
            PinReference(part: r1.id, pad: "1"),
            PinReference(part: j1.id, pad: "1"),
        ])
        let bottom = CopperLayer(index: layerCount - 1)
        return Design(
            board: board,
            parts: [r1, r2, c10, c2, j1, u1],
            footprints: [chip.id: chip, connector.id: connector, package.id: package],
            nets: [ground],
            tracks: [
                Track(net: ground.id, layer: .top, start: .mm(9.2, 10), end: .mm(15, 10), width: .mm(0.25)),
                Track(net: ground.id, layer: bottom, start: .mm(15, 10), end: .mm(15, 15), width: .mm(0.25)),
            ],
            vias: [
                Via(net: ground.id, position: .mm(15, 10), drill: .mm(0.3), diameter: .mm(0.6), span: CopperLayer.top...bottom),
            ]
        )
    }

    /// Fixed so the output is the same on every run.
    static let options = ExportOptions(
        creationDate: Date(timeIntervalSince1970: 1_790_000_000),
        timeZone: TimeZone(secondsFromGMT: 3600)!
    )

    static func files(layerCount: Int = 2, options: ExportOptions = options) throws -> [String: String] {
        try ManufacturingExport.files(for: design(layerCount: layerCount), options: options)
            .mapValues { String(decoding: $0, as: UTF8.self) }
    }
}

/// A flash in a Gerber file, with the definition of the aperture it used.
struct Flash: Hashable {
    var aperture: String
    var x: Int64
    var y: Int64
}

/// Reads the flashes out of a Gerber file, following aperture selection.
func flashes(in gerber: String) -> [Flash] {
    var definitions: [String: String] = [:]
    var current: String?
    var result: [Flash] = []
    for line in gerber.split(separator: "\n").map(String.init) {
        if let match = line.wholeMatch(of: /%ADD(\d+)(.+)\*%/) {
            definitions[String(match.1)] = String(match.2)
        } else if let match = line.wholeMatch(of: /D(\d+)\*/) {
            current = definitions[String(match.1)]
        } else if let match = line.wholeMatch(of: /X(-?\d+)Y(-?\d+)D03\*/), let current {
            result.append(Flash(aperture: current, x: Int64(match.1)!, y: Int64(match.2)!))
        }
    }
    return result
}
