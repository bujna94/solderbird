import Foundation
import PCBCore
import Testing
@testable import PCBLibrary

/// Imports one of the real KiCad footprints in `Fixtures`.
private func fixture(_ name: String, library: String) throws -> Footprint {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "kicad_mod", subdirectory: "Fixtures"))
    return try KiCadFootprintImporter.footprint(from: String(contentsOf: url, encoding: .utf8), library: library)
}

/// One pad in a minimal KiCad 10 footprint.
private func importPad(_ text: String) throws -> Pad {
    let footprint = try KiCadFootprintImporter.footprint(from: "(footprint \"Test\" (version 20260206) (layer \"F.Cu\")\n\(text)\n)", library: "Lib")
    return try #require(footprint.pads.first)
}

private func pad(_ footprint: Footprint, _ number: String) throws -> Pad {
    try #require(footprint.pads.first { $0.number == number })
}

/// The pad's outline in its own frame.
private func outline(_ pad: Pad) throws -> [Point] {
    try #require(pad.polygonPoints)
}

private func area(_ points: [Point]) -> Double {
    Contour.polygon(points).area
}

/// Whether the pad-local point lies inside the outline.
private func covers(_ points: [Point], _ point: Point) -> Bool {
    Contour.polygon(points).contains(point)
}

/// Trapezoid and custom pads, from KiCad's own library and from hand-written
/// pads that use every primitive.
struct PolygonPadImportTests {
    // MARK: Trapezoids

    /// The universal SMA/SMB footprint's pads narrow toward the body: 3.6 mm
    /// long, 1.7 mm tall, with `(rect_delta 0.6 0)` making the outer end 2.3
    /// mm and the inner end 1.1 mm.
    @Test func diodeTrapezoids() throws {
        let footprint = try fixture("D_SMA-SMB_Universal_Handsoldering", library: "Diode_SMD")
        let one = try pad(footprint, "1")
        #expect(one.kind == .smd)
        #expect(one.position == .mm(-2.9, 0))
        #expect(one.rotation == .zero)
        #expect(try outline(one) == [.mm(-1.8, -1.15), .mm(1.8, -0.55), .mm(1.8, 0.55), .mm(-1.8, 1.15)])
        #expect(one.size == .mm(3.6, 2.3))
        #expect(abs(area(try outline(one)) - 3.6 * 1.7) < 1e-9)

        // Pad 2 is the same pad turned 180°, so its wide end is outside too.
        let two = try pad(footprint, "2")
        #expect(two.rotation == .degrees(180))
        let bounds = two.contour.bounds
        #expect(bounds.min.x == .mm(1.1) && bounds.max.x == .mm(4.7))
        // The outer (right) end is the tall one.
        #expect(two.contour.contains(.mm(4.6, 1.1)))
        #expect(!two.contour.contains(.mm(1.2, 1.1)))
    }

    /// The TI 868/915 MHz antenna feeds through a small trapezoid pad turned
    /// 180°: 0.4 × 0.8 mm with `(rect_delta 0 0.3)`.
    @Test func antennaFeedTrapezoid() throws {
        let footprint = try fixture("Texas_SWRA416_868MHz_915MHz", library: "RF_Antenna")
        let feed = try pad(footprint, "1")
        #expect(feed.position == .mm(-9, -5.9))
        #expect(feed.rotation == .degrees(180))
        // KiCad's bottom (on screen) widens by 0.3 mm: that's y < 0 here.
        #expect(try outline(feed) == [.mm(-0.35, -0.4), .mm(0.35, -0.4), .mm(0.05, 0.4), .mm(-0.05, 0.4)])
        #expect(feed.size == .mm(0.7, 0.8))
    }

    @Test func trapezoidWithoutDeltaIsARectangle() throws {
        let pad = try importPad("(pad \"1\" smd trapezoid (at 0 0) (size 1 2) (layers \"F.Cu\"))")
        #expect(pad.shape == .rectangle)
        #expect(pad.size == .mm(1, 2))
    }

    // MARK: Custom pads from the library

    /// SOT-89's tab: a rectangular anchor joined to the big thermal polygon,
    /// one T-shaped outline of 8 corners.
    @Test func sot89ThermalTab() throws {
        let footprint = try fixture("SOT-89-3", library: "Package_TO_SOT_SMD")
        let tab = try pad(footprint, "2")
        #expect(tab.kind == .smd)
        #expect(tab.position == .mm(-1.8625, 0))
        let points = try outline(tab)
        #expect(points.count == 8)
        #expect(Set(points) == [
            .mm(-0.7375, -0.45), .mm(0.7375, -0.45), .mm(0.7375, -0.8665), .mm(3.8625, -0.8665),
            .mm(3.8625, 0.8665), .mm(0.7375, 0.8665), .mm(0.7375, 0.45), .mm(-0.7375, 0.45),
        ])
        #expect(abs(area(points) - (1.475 * 0.9 + 3.125 * 1.733)) < 1e-9)
        #expect(tab.size == .mm(4.6, 1.733))
        #expect(tab.paste)
        // The other pads are untouched.
        #expect(try pad(footprint, "1").shape == .roundedRectangle(ratio: 0.25))
        // The anchor, where tracks connect, is inside the copper; the
        // footprint's outline covers the whole tab.
        #expect(covers(points, .zero))
    }

    /// The rounded solder jumper: a square anchor, two filled circles and a
    /// rectangle make one D-shaped pad; the two pads face each other.
    @Test func solderJumperRoundedPads() throws {
        let footprint = try fixture("SolderJumper-2_P1.3mm_Open_RoundedPad1.0x1.5mm", library: "Jumper")
        let one = try pad(footprint, "1")
        let points = try outline(one)
        // Half a 1 × 1.5 stadium plus a 0.5 × 1.5 rectangle; arcs are
        // flattened inward by at most 5 µm.
        let expected = 0.5 * 0.5 + .pi * 0.25 / 2 + 0.75
        #expect(area(points) <= expected && area(points) > expected - 0.01)
        #expect(abs(one.size.width.millimeters - 1) < 0.01 && abs(one.size.height.millimeters - 1.5) < 0.01)
        // Round on the outside (left), square toward the gap (right).
        #expect(covers(points, .mm(0.49, 0.74)))
        #expect(!covers(points, .mm(-0.49, 0.74)))
        #expect(covers(points, .mm(-0.49, 0)))

        let two = try pad(footprint, "2")
        #expect(covers(try outline(two), .mm(-0.49, 0.74)))
        #expect(!covers(try outline(two), .mm(0.49, 0.74)))
        // Mask but no paste, as KiCad has them.
        #expect(!one.paste)
    }

    // MARK: Every primitive

    @Test func anchorDefaultsToACircle() throws {
        let pad = try importPad("""
            (pad "1" smd custom (at 0 0) (size 1 1) (layers "F.Cu")
                (primitives (gr_line (start 0 0) (end 2 0) (width 0.2))))
            """)
        let points = try outline(pad)
        // A 1 mm disk and a 0.2 mm wide line to (2, 0) with a round end.
        #expect(abs(pad.size.width.millimeters - 2.6) < 0.01)
        #expect(abs(pad.size.height.millimeters - 1) < 0.01)
        #expect(covers(points, .mm(2.05, 0)))
        #expect(!covers(points, .mm(0.45, 0.45)))
    }

    @Test func rectAnchorFromOptions() throws {
        let pad = try importPad("""
            (pad "1" smd custom (at 0 0) (size 1 0.6) (layers "F.Cu")
                (options (clearance outline) (anchor rect))
                (primitives))
            """)
        #expect(Set(try outline(pad)) == [.mm(-0.5, -0.3), .mm(0.5, -0.3), .mm(0.5, 0.3), .mm(-0.5, 0.3)])
        #expect(pad.size == .mm(1, 0.6))
    }

    @Test func arcsInBothFileFormats() throws {
        // KiCad 7 on: three points; a half circle of radius 1 above the
        // anchor (on screen), so below it here.
        let modern = try importPad("""
            (pad "1" smd custom (at 0 0) (size 0.2 0.2) (layers "F.Cu")
                (primitives (gr_arc (start -1 0) (mid 0 1) (end 1 0) (width 0.2))))
            """)
        #expect(covers(try outline(modern), .mm(0, -1)))
        #expect(!covers(try outline(modern), .mm(0, 1)))
        #expect(abs(modern.contour.bounds.min.y.millimeters + 1.1) < 0.001)

        // KiCad 6: `start` is the center, `end` where the arc begins, and a
        // positive angle runs clockwise on screen: from (1, 0) through
        // (0, 1) on screen to (-1, 0), the same half circle.
        let legacy = try importPad("""
            (pad "1" smd custom (at 0 0) (size 0.2 0.2) (layers "F.Cu")
                (primitives (gr_arc (start 0 0) (end 1 0) (angle 180) (width 0.2))))
            """)
        #expect(covers(try outline(legacy), .mm(0, -1)))
        #expect(!covers(try outline(legacy), .mm(0, 1)))
    }

    /// An unfilled circle is a ring. The anchor sits on the ring, so the
    /// copper has a hole: it's cut into the outline, which still covers
    /// exactly the ring's area.
    @Test func ringWithHoleBecomesOneOutline() throws {
        let pad = try importPad("""
            (pad "1" smd custom (at 0 0) (size 0.4 0.4) (layers "F.Cu")
                (primitives (gr_circle (center 1 0) (end 2 0) (width 0.4) (fill none))))
            """)
        let points = try outline(pad)
        #expect(!covers(points, .mm(1, 0)))
        #expect(covers(points, .mm(2, 0)))
        #expect(covers(points, .zero))
        let ring = Double.pi * (1.2 * 1.2 - 0.8 * 0.8)
        #expect(abs(area(points) - ring) < 0.01)
        // Rebuilt as a region, the outline is the ring with its hole.
        let region = PolygonSet(rings: [points], fillRule: .nonZero)
        #expect(region.polygons.count == 1)
        #expect(region.polygons.first?.holes.count == 1)
    }

    @Test func filledCircleRectAndPolygonWithWidth() throws {
        let pad = try importPad("""
            (pad "1" smd custom (at 0 0) (size 0.2 0.2) (layers "F.Cu")
                (primitives
                    (gr_circle (center 0 0) (end 0.5 0) (width 0.2) (fill yes))
                    (gr_rect (start 0 -0.2) (end 2 0.2) (width 0) (fill yes))
                    (gr_poly (pts (xy 2 -1) (xy 3 -1) (xy 3 1) (xy 2 1)) (stroke (width 0.2) (type solid)) (fill yes))))
            """)
        let points = try outline(pad)
        // The filled circle grows by half its width: radius 0.6.
        #expect(covers(points, .mm(-0.58, 0)))
        // The polygon grows by half its stroke.
        #expect(covers(points, .mm(3.08, 0)))
        #expect(!covers(points, .mm(3.12, 0)))
        #expect(covers(points, .mm(1, 0.1)))
    }

    @Test func separatePiecesAreJoinedWithoutArea() throws {
        let pad = try importPad("""
            (pad "1" smd custom (at 0 0) (size 1 1) (layers "F.Cu")
                (options (anchor rect))
                (primitives (gr_rect (start 2 -0.5) (end 3 0.5) (fill yes))))
            """)
        let points = try outline(pad)
        #expect(abs(area(points) - 2) < 1e-9)
        #expect(covers(points, .mm(2.5, 0)))
        #expect(!covers(points, .mm(1.5, 0.25)))
        #expect(PolygonSet(rings: [points], fillRule: .nonZero).polygons.count == 2)
    }

    @Test func convexHullClearanceIsKept() throws {
        let pad = try importPad("""
            (pad "1" smd custom (at 0 0) (size 1 1) (layers "F.Cu")
                (options (clearance convexhull) (anchor rect))
                (primitives (gr_poly (pts (xy 0.5 -0.5) (xy 2 -0.5) (xy 2 2) (xy 1.5 2) (xy 1.5 0) (xy 0.5 0)) (width 0))))
            """)
        #expect(pad.convexClearance)
        // The hull fills the L's inside corner; the copper doesn't.
        let notch = Point.mm(0.9, -1.5)
        #expect(!pad.contour.contains(notch))
        #expect(pad.clearanceContour.contains(notch))
    }

    /// A drill offset moves the custom shape with the anchor.
    @Test func throughHoleCustomPadWithOffset() throws {
        let pad = try importPad("""
            (pad "1" thru_hole custom (at 1 1 90) (size 1.5 1.5) (drill 0.8 (offset 0.5 0)) (layers "*.Cu" "*.Mask")
                (options (anchor circle))
                (primitives (gr_poly (pts (xy 0 -0.3) (xy 2 -0.3) (xy 2 0.3) (xy 0 0.3)) (width 0))))
            """)
        #expect(pad.kind == .throughHole)
        // The copper center moved 0.5 mm along the turned X axis (up the
        // screen, so +Y here) from the hole.
        #expect(pad.position == .mm(1, -0.5))
        #expect(pad.drillCenter == .mm(1, -1))
        #expect(pad.contour.contains(.mm(1, -1)))
        // The finger runs along the pad's turned X axis.
        #expect(pad.contour.contains(.mm(1, 1.4)))
    }

    // MARK: Persistence

    @Test func polygonPadsRoundTripAndOldPadsStillDecode() throws {
        let pad = try importPad("""
            (pad "1" smd custom (at 0 0) (size 1 1) (layers "F.Cu")
                (options (clearance convexhull) (anchor rect))
                (primitives (gr_poly (pts (xy 0 0) (xy 2 0) (xy 2 2)) (width 0))))
            """)
        let data = try JSONEncoder().encode(pad)
        #expect(try JSONDecoder().decode(Pad.self, from: data) == pad)

        // A pad written before polygon pads existed decodes as it was, and
        // encodes without the new key.
        let old = Pad(number: "1", kind: .smd, shape: .oval, position: .mm(1, 2), size: .mm(1, 0.5))
        let oldData = try JSONEncoder().encode(old)
        #expect(!String(decoding: oldData, as: UTF8.self).contains("convexClearance"))
        let decoded = try JSONDecoder().decode(Pad.self, from: oldData)
        #expect(decoded == old)
        #expect(!decoded.convexClearance)
    }
}
