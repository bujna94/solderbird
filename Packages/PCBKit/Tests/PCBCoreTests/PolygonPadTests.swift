import Foundation
import Testing
@testable import PCBCore

/// Polygon pads (KiCad custom and trapezoid pads) in the model.
struct PolygonPadTests {
    /// An L around the anchor: a 1 mm square with an arm 2 mm right and 1 mm up.
    static let outline: [Point] = [.mm(-0.5, -0.5), .mm(2.5, -0.5), .mm(2.5, 1.5), .mm(1.5, 1.5), .mm(1.5, 0.5), .mm(-0.5, 0.5)]

    static func pad(convexClearance: Bool = false) -> Pad {
        Pad(number: "1", kind: .smd, shape: .polygon(points: outline), position: .mm(5, 5), rotation: .degrees(90), size: .mm(3, 2), convexClearance: convexClearance)
    }

    @Test func contourIsTheOutlinePlacedAndTurned() {
        let contour = Self.pad().contour
        #expect(contour.isClosed)
        #expect(abs(contour.area - 4) < 1e-9)
        // Turned 90°: the arm runs up from the anchor at (5, 5).
        #expect(contour.contains(.mm(5.2, 6)))
        #expect(contour.contains(.mm(4, 7)))
        // The notch beside the arm isn't copper.
        #expect(!contour.contains(.mm(4, 6)))
        #expect(contour.bounds == Rect(.mm(3.5, 4.5), .mm(5.5, 7.5)))
    }

    @Test func clearanceContourIsTheHullOnlyWhenAsked() {
        #expect(Self.pad().clearanceContour == Self.pad().contour)
        let hull = Self.pad(convexClearance: true).clearanceContour
        #expect(abs(hull.area - (4 + 0.5 * 2 * 1)) < 1e-9)
        #expect(Contour.convexHull(of: Self.outline).count == 5)
    }

    @Test func placedPadsUseTheExactOutline() {
        var design = Design(board: .rectangular(width: .mm(20), height: .mm(20)))
        let footprint = Footprint(id: "Test:L", pads: [Self.pad()])
        design.footprints[footprint.id] = footprint
        design.parts.append(Part(reference: "J1", library: LibraryReference(footprint: footprint.id), placement: Placement(position: .mm(10, 10), side: .bottom)))
        let instance = design.padInstances()[0]
        #expect(abs(instance.contour.area - 4) < 1e-9)
        // Mirrored for the bottom side.
        #expect(instance.contour == Self.pad().contour.transformed(by: Placement(position: .mm(10, 10), side: .bottom)))
        #expect(instance.clearanceContour == instance.contour)
    }

    @Test func slabCoversTheOutline() throws {
        let mesh = try #require(Self.pad().polygonSlab(thickness: .mm(0.035), material: .init(red: 1, green: 1, blue: 1)))
        let slab = mesh.submeshes[0]
        // The top faces add up to the copper's area.
        var area: Float = 0
        for triangle in stride(from: 0, to: slab.indices.count, by: 3) {
            let a = slab.positions[Int(slab.indices[triangle])], b = slab.positions[Int(slab.indices[triangle + 1])], c = slab.positions[Int(slab.indices[triangle + 2])]
            guard a.z > 0.01, b.z > 0.01, c.z > 0.01 else { continue }
            area += ((b.x - a.x) * (c.y - a.y) - (c.x - a.x) * (b.y - a.y)) / 2
        }
        #expect(abs(area - 4) < 1e-4)
        #expect(Pad(number: "1", kind: .smd, shape: .rectangle, position: .zero, size: .mm(1, 1)).polygonSlab(thickness: .mm(0.035), material: .init(red: 1, green: 1, blue: 1)) == nil)
    }
}
