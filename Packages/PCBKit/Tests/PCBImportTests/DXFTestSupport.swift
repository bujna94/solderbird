import Foundation
import PCBCore
@testable import PCBImport

/// Writes the smallest DXF that real readers accept: a HEADER with the unit
/// and an ENTITIES section. Real CAD output adds much more (see
/// `CADExportTests`); the importer must not depend on any of it.
struct DXFSketch {
    /// `$INSUNITS`, or nil to leave the header variable out.
    var units: Int? = 4
    var lineEnding = "\n"
    private var body: [String] = []

    init(units: Int? = 4) {
        self.units = units
    }

    mutating func line(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, layer: String = "0") {
        entity("LINE", layer: layer, [(10, x1), (20, y1), (30, 0), (11, x2), (21, y2), (31, 0)])
    }

    mutating func arc(center: (Double, Double), radius: Double, from start: Double, to end: Double, mirrored: Bool = false, layer: String = "0") {
        entity("ARC", layer: layer, [(10, center.0), (20, center.1), (30, 0), (40, radius), (50, start), (51, end)] + extrusion(mirrored))
    }

    mutating func circle(center: (Double, Double), radius: Double, mirrored: Bool = false, layer: String = "0") {
        entity("CIRCLE", layer: layer, [(10, center.0), (20, center.1), (30, 0), (40, radius)] + extrusion(mirrored))
    }

    /// Vertices as (x, y, bulge).
    mutating func lwpolyline(_ vertices: [(Double, Double, Double)], closed: Bool, layer: String = "0") {
        var codes: [(Int, Double)] = [(90, Double(vertices.count)), (70, closed ? 1 : 0)]
        for (x, y, bulge) in vertices {
            codes += [(10, x), (20, y)]
            if bulge != 0 { codes.append((42, bulge)) }
        }
        entity("LWPOLYLINE", layer: layer, codes)
    }

    /// An R12-style POLYLINE followed by VERTEX entities and SEQEND.
    mutating func polyline(_ vertices: [(Double, Double, Double)], closed: Bool, layer: String = "0") {
        entity("POLYLINE", layer: layer, [(66, 1), (10, 0), (20, 0), (30, 0), (70, closed ? 1 : 0)])
        for (x, y, bulge) in vertices {
            entity("VERTEX", layer: layer, [(10, x), (20, y), (30, 0), (42, bulge)])
        }
        entity("SEQEND", layer: layer, [])
    }

    mutating func spline(degree: Int, knots: [Double], controlPoints: [(Double, Double)], weights: [Double] = [], closed: Bool = false, layer: String = "0") {
        var codes: [(Int, Double)] = [
            (70, Double((closed ? 1 : 0) | 8 | (weights.isEmpty ? 0 : 4))),
            (71, Double(degree)), (72, Double(knots.count)), (73, Double(controlPoints.count)), (74, 0),
        ]
        codes += knots.map { (40, $0) }
        codes += weights.map { (41, $0) }
        for (x, y) in controlPoints { codes += [(10, x), (20, y), (30, 0)] }
        entity("SPLINE", layer: layer, codes)
    }

    mutating func fitSpline(_ points: [(Double, Double)], closed: Bool, layer: String = "0") {
        var codes: [(Int, Double)] = [(70, Double((closed ? 1 : 0) | 8)), (71, 3), (72, 0), (73, 0), (74, Double(points.count))]
        for (x, y) in points { codes += [(11, x), (21, y), (31, 0)] }
        entity("SPLINE", layer: layer, codes)
    }

    mutating func ellipse(center: (Double, Double), majorAxis: (Double, Double), ratio: Double, layer: String = "0") {
        entity("ELLIPSE", layer: layer, [
            (10, center.0), (20, center.1), (30, 0), (11, majorAxis.0), (21, majorAxis.1), (31, 0),
            (40, ratio), (41, 0), (42, 2 * .pi),
        ])
    }

    mutating func insert(block: String, at point: (Double, Double)) {
        body += ["0", "INSERT", "8", "0", "2", block, "10", "\(point.0)", "20", "\(point.1)", "30", "0"]
    }

    /// An axis-aligned rectangle drawn as four LINEs.
    mutating func rectangle(x: Double, y: Double, width: Double, height: Double, layer: String = "0") {
        line(x, y, x + width, y, layer: layer)
        line(x + width, y, x + width, y + height, layer: layer)
        line(x + width, y + height, x, y + height, layer: layer)
        line(x, y + height, x, y, layer: layer)
    }

    var text: String {
        var lines = ["0", "SECTION", "2", "HEADER", "9", "$ACADVER", "1", "AC1015"]
        if let units { lines += ["9", "$INSUNITS", "70", "\(units)"] }
        lines += ["0", "ENDSEC", "0", "SECTION", "2", "ENTITIES"]
        lines += body
        lines += ["0", "ENDSEC", "0", "EOF"]
        return lines.joined(separator: lineEnding) + lineEnding
    }

    var data: Data { Data(text.utf8) }

    func importBoard(unitOverride: DXFUnit? = nil, options: DXFImportOptions = DXFImportOptions()) throws -> DXFImportResult {
        try DXFBoardImporter.importBoard(from: data, unitOverride: unitOverride, options: options)
    }

    private mutating func entity(_ type: String, layer: String, _ codes: [(Int, Double)]) {
        body += ["0", type, "8", layer]
        for (code, value) in codes {
            body += ["\(code)", Self.format(value, integer: (60...99).contains(code))]
        }
    }

    private func extrusion(_ mirrored: Bool) -> [(Int, Double)] {
        mirrored ? [(210, 0), (220, 0), (230, -1)] : []
    }

    private static func format(_ value: Double, integer: Bool) -> String {
        integer ? "\(Int(value))" : "\(value)"
    }
}

/// A small deterministic generator, so shuffled inputs are the same on every run.
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        // SplitMix64.
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

extension Contour {
    var arcCount: Int {
        segments.count { if case .arc = $0 { true } else { false } }
    }

    var lineCount: Int {
        segments.count { if case .line = $0 { true } else { false } }
    }
}

func isClose(_ a: Double, _ b: Double, within tolerance: Double) -> Bool {
    abs(a - b) <= tolerance
}

func isClose(_ a: Rect, _ b: Rect, within tolerance: Length = .mm(0.005)) -> Bool {
    [(a.min.x, b.min.x), (a.min.y, b.min.y), (a.max.x, b.max.x), (a.max.y, b.max.y)]
        .allSatisfy { ($0 - $1).magnitude <= tolerance }
}
