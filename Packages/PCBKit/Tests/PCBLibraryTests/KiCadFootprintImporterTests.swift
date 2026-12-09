import Foundation
import PCBCore
import Testing
@testable import PCBLibrary

/// Imports one of the real KiCad footprints in `Fixtures`.
private func fixture(_ name: String, library: String) throws -> Footprint {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "kicad_mod", subdirectory: "Fixtures"))
    return try KiCadFootprintImporter.footprint(from: String(contentsOf: url, encoding: .utf8), library: library)
}

/// Wraps footprint body lines in a minimal KiCad 10 footprint.
private func inline(_ body: String) throws -> Footprint {
    try KiCadFootprintImporter.footprint(from: "(footprint \"Test\" (version 20260206) (layer \"F.Cu\")\n\(body)\n)", library: "Lib")
}

private func pad(_ footprint: Footprint, _ number: String) throws -> Pad {
    try #require(footprint.pads.first { $0.number == number })
}

private func isClose(_ a: Point, _ b: Point, within tolerance: Length = .nm(2)) -> Bool {
    (a.x - b.x).magnitude <= tolerance && (a.y - b.y).magnitude <= tolerance
}

private func isClose(_ a: Rect, _ b: Rect, within tolerance: Length = .nm(2)) -> Bool {
    isClose(a.min, b.min, within: tolerance) && isClose(a.max, b.max, within: tolerance)
}

private func isArc(_ shape: FootprintGraphic.Shape) -> Bool {
    if case .arc = shape { true } else { false }
}

/// The same arc always drawn counter-clockwise, so arcs written in opposite
/// directions compare equal.
private func counterClockwise(_ shape: FootprintGraphic.Shape) -> FootprintGraphic.Shape {
    if case .arc(let center, let from, let to, true) = shape {
        return .arc(center: center, from: to, to: from, clockwise: false)
    }
    return shape
}

struct KiCadFootprintImporterTests {
    // MARK: Real footprints

    @Test func resistor0603() throws {
        let footprint = try fixture("R_0603_1608Metric", library: "Resistor_SMD")
        #expect(footprint.id == "Resistor_SMD:R_0603_1608Metric")
        #expect(footprint.summary.hasPrefix("Resistor SMD 0603 (1608 Metric)"))
        #expect(footprint.height == .zero)
        #expect(footprint.pads.count == 2)

        let one = try pad(footprint, "1")
        #expect(one.kind == .smd)
        #expect(one.shape == .roundedRectangle(ratio: 0.25))
        #expect(one.position == .mm(-0.825, 0))
        #expect(one.size == .mm(0.8, 0.95))
        #expect(one.rotation == .zero)
        #expect(one.drill == nil)
        #expect(one.side == .top)
        #expect(try pad(footprint, "2").position == .mm(0.825, 0))

        let courtyard = try #require(footprint.courtyard)
        #expect(courtyard.isClosed)
        #expect(courtyard.bounds == Rect(.mm(-1.48, -0.73), .mm(1.48, 0.73)))

        // Text and property graphics are skipped.
        #expect(footprint.graphics.filter { $0.layer == .silkscreen }.count == 2)
        #expect(footprint.graphics.filter { $0.layer == .fabrication }.count == 1)
        #expect(footprint.graphics.filter { $0.layer == .courtyard }.count == 1)
        let silk = try #require(footprint.graphics.first { $0.layer == .silkscreen })
        #expect(silk.strokeWidth == .mm(0.12))
        #expect(silk.side == .top)
        #expect(silk.shape == .line(from: .mm(-0.237258, 0.5225), to: .mm(0.237258, 0.5225)))

        #expect(footprint.model == ModelReference(name: "R_0603_1608Metric"))
    }

    @Test func sot23ChainsAnUnorderedCourtyard() throws {
        let footprint = try fixture("SOT-23", library: "Package_TO_SOT_SMD")
        #expect(footprint.pads.count == 3)
        // KiCad's pin 1 is at y = -0.95, above the origin on screen; with Y up
        // it's still above.
        #expect(try pad(footprint, "1").position == .mm(-0.9375, 0.95))
        #expect(try pad(footprint, "2").position == .mm(-0.9375, -0.95))
        #expect(try pad(footprint, "3").position == .mm(0.9375, 0))
        #expect(try pad(footprint, "1").size == .mm(1.475, 0.6))

        // 16 separate lines, saved sorted by coordinate rather than in drawing
        // order, joined into the stepped outline around body and leads.
        let courtyard = try #require(footprint.courtyard)
        #expect(courtyard.isClosed)
        #expect(courtyard.segments.count == 16)
        #expect(courtyard.bounds == Rect(.mm(-1.93, -1.7), .mm(1.93, 1.7)))
        let body = 1.8 * 3.4
        let leftLeads = 2 * 1.03 * 1.11
        let rightLead = 1.03 * 1.1
        #expect(abs(courtyard.area - (body + leftLeads + rightLead)) < 1e-9)
        #expect(courtyard.contains(.mm(-1.5, 0.95)))
        #expect(!courtyard.contains(.mm(-1.5, 0)))
        #expect(courtyard.contains(.mm(1.5, 0)))
        #expect(!courtyard.contains(.mm(1.5, 0.95)))

        let marker = try #require(footprint.graphics.first { $0.filled })
        #expect(marker.layer == .silkscreen)
        #expect(marker.shape == .polygon([.mm(-1.3, 0.38), .mm(-1.06, 0.05), .mm(-1.54, 0.05)]))
    }

    @Test func soic8PinsRunCounterClockwiseFromTopLeft() throws {
        let footprint = try fixture("SOIC-8_3.9x4.9mm_P1.27mm", library: "Package_SO")
        #expect(footprint.pads.count == 8)
        #expect(try pad(footprint, "1").position == .mm(-2.475, 1.905))
        #expect(try pad(footprint, "4").position == .mm(-2.475, -1.905))
        #expect(try pad(footprint, "5").position == .mm(2.475, -1.905))
        #expect(try pad(footprint, "8").position == .mm(2.475, 1.905))
        // Seen from the top, pin 1 is top left and numbering runs down the left
        // side: the Y flip must not mirror the package.
        let leftSide = try (1...4).map { try pad(footprint, "\($0)").position.y }
        #expect(leftSide == leftSide.sorted(by: >))
        #expect(footprint.courtyard?.bounds == Rect(.mm(-3.7, -2.7), .mm(3.7, 2.7)))
        #expect(footprint.model?.name == "SOIC-8_3.9x4.9mm_P1.27mm")
    }

    @Test func pinHeaderThroughHolePads() throws {
        let footprint = try fixture("PinHeader_1x04_P2.54mm_Vertical", library: "Connector_PinHeader_2.54mm")
        #expect(footprint.pads.count == 4)
        #expect(footprint.pads.allSatisfy { $0.kind == .throughHole && $0.drill == .round(.mm(1)) && $0.size == .mm(1.7, 1.7) })
        #expect(try pad(footprint, "1").shape == .rectangle)
        #expect(try pad(footprint, "2").shape == .circle)
        #expect(try pad(footprint, "1").position == .zero)
        #expect(try pad(footprint, "4").position == .mm(0, -7.62))
        #expect(footprint.courtyard?.bounds == Rect(.mm(-1.77, -9.39), .mm(1.77, 1.77)))
    }

    @Test func usbCReceptacle() throws {
        let footprint = try fixture("USB_C_Receptacle_GCT_USB4105-xx-A_16P_TopMnt_Horizontal", library: "Connector_USB")
        #expect(footprint.pads.count == 22)

        let pegs = footprint.pads.filter { $0.kind == .mechanical }
        #expect(pegs.count == 2)
        #expect(pegs.allSatisfy { $0.number.isEmpty && $0.shape == .circle && $0.drill == .round(.mm(0.65)) })
        #expect(Set(pegs.map(\.position)) == [.mm(-2.89, 2.605), .mm(2.89, 2.605)])

        #expect(try pad(footprint, "A1").position == .mm(-3.2, 3.68))
        #expect(try pad(footprint, "A5").size == .mm(0.3, 1.15))
        #expect(footprint.pads.filter { $0.kind == .smd }.count == 16)

        let shield = footprint.pads.filter { $0.number == "SH" }
        #expect(shield.count == 4)
        #expect(shield.allSatisfy { $0.kind == .throughHole && $0.shape == .oval })
        let front = try #require(shield.first { $0.position == .mm(-4.32, 3.105) })
        #expect(front.size == .mm(1, 2.1))
        #expect(front.drill == Pad.Drill(size: .mm(0.6, 1.7)))
        let rear = try #require(shield.first { $0.position == .mm(-4.32, -1.075) })
        #expect(rear.drill == Pad.Drill(size: .mm(0.6, 1.4)))

        // The "PCB Edge" line is on Dwgs.User and isn't imported.
        #expect(footprint.graphics.count == 4)
        #expect(footprint.courtyard?.bounds == Rect(.mm(-5.32, -4.18), .mm(5.32, 4.76)))
    }

    @Test func pushButtonWithRotatedPadsAndSplitCourtyard() throws {
        let footprint = try fixture("SW_PUSH_6mm", library: "Button_Switch_THT")
        #expect(footprint.pads.count == 4)
        #expect(footprint.pads.allSatisfy { $0.rotation == .degrees(90) && $0.drill == .round(.mm(1.1)) })
        #expect(footprint.pads.map(\.position) == [.mm(0, 0), .mm(6.5, 0), .mm(0, -4.5), .mm(6.5, -4.5)])
        #expect(footprint.pads.map(\.number) == ["1", "1", "2", "2"])

        // Each side of the rectangle is drawn in several pieces.
        let courtyard = try #require(footprint.courtyard)
        #expect(courtyard.isClosed)
        #expect(courtyard.segments.count == 12)
        #expect(courtyard.bounds == Rect(.mm(-1.5, -6), .mm(8, 1.5)))
        #expect(abs(courtyard.area - 9.5 * 7.5) < 1e-9)

        let circle = try #require(footprint.graphics.first { if case .circle = $0.shape { true } else { false } })
        #expect(circle.layer == .fabrication)
        #expect(circle.shape == .circle(center: .mm(3.25, -2.25), radius: .mm((2.0 * 2.0 + 0.25 * 0.25).squareRoot())))
    }

    @Test func mountingHole() throws {
        let footprint = try fixture("MountingHole_3.2mm_M3", library: "MountingHole")
        #expect(footprint.pads == [
            Pad(number: "", kind: .mechanical, shape: .circle, position: .zero, size: .mm(3.2, 3.2), drill: .round(.mm(3.2))),
        ])
        // The Cmts.User circle is dropped; the courtyard circle stays.
        #expect(footprint.graphics.count == 1)
        let courtyard = try #require(footprint.courtyard)
        #expect(courtyard == .circle(center: .zero, radius: .mm(3.45)))
        #expect(abs(courtyard.area - .pi * 3.45 * 3.45) < 1e-6)
        #expect(footprint.model == nil)
    }

    @Test func crystalCourtyardWithArcs() throws {
        let footprint = try fixture("Crystal_HC49-4H_Vertical", library: "Crystal")
        let courtyard = try #require(footprint.courtyard)
        #expect(courtyard.isClosed)
        #expect(courtyard.segments.count == 4)
        let arcs = courtyard.segments.filter { if case .arc = $0 { true } else { false } }
        #expect(arcs.count == 2)
        // Two straight sides 6.4 mm long with semicircular ends of radius 2.83.
        #expect(abs(courtyard.area - (6.4 * 5.66 + .pi * 2.83 * 2.83)) < 1e-6)
        #expect(isClose(courtyard.bounds, Rect(.mm(-3.59, -2.83), .mm(8.47, 2.83)), within: .mm(0.005)))
        #expect(courtyard.contains(.mm(-3.5, 0)))
        #expect(!courtyard.contains(.mm(-3.5, 2)))

        // The left end: KiCad (start -0.76 2.83) (mid -3.59 0) (end -0.76 -2.83)
        // runs bottom → left → top once Y is flipped, which is clockwise.
        let left = try #require(footprint.graphics.first { $0.layer == .courtyard && isArc($0.shape) })
        guard case .arc(let center, let from, let to, let clockwise) = left.shape else { return }
        #expect(isClose(center, .mm(-0.76, 0)))
        #expect(from == .mm(-0.76, -2.83))
        #expect(to == .mm(-0.76, 2.83))
        #expect(clockwise)
    }

    @Test func kicad5FileMatchesKiCad10Arcs() throws {
        let legacy = try fixture("Crystal_HC49-4H_Vertical_KiCad5", library: "Crystal")
        #expect(legacy.id == "Crystal:Crystal_HC49-4H_Vertical")
        #expect(legacy.summary == "Crystal THT HC-49-4H http://5hertz.com/pdfs/04404_D.pdf")
        // Bare pad numbers and `(width w)` strokes.
        #expect(legacy.pads.map(\.number) == ["1", "2"])
        #expect(try pad(legacy, "2").position == .mm(4.88, 0))
        #expect(legacy.graphics.allSatisfy { $0.strokeWidth > .zero })
        #expect(legacy.courtyard?.bounds == Rect(.mm(-3.6, -2.8), .mm(8.5, 2.8)))
        #expect(legacy.model == ModelReference(name: "Crystal_HC49-4H_Vertical"))

        // KiCad 5 wrote arcs as center + start + sweep; KiCad 10 as three
        // points. The outer fabrication arcs (radius 2.325) are the same shape
        // in both files, which checks the sign of the KiCad 5 sweep.
        let modern = try fixture("Crystal_HC49-4H_Vertical", library: "Crystal")
        func fabArcs(_ footprint: Footprint) -> [FootprintGraphic.Shape] {
            footprint.graphics.compactMap { graphic in
                guard graphic.layer == .fabrication, case .arc(_, let from, _, _) = graphic.shape, abs(from.y.millimeters) == 2.325 else { return nil }
                return counterClockwise(graphic.shape)
            }
        }
        let legacyArcs = fabArcs(legacy)
        let modernArcs = fabArcs(modern)
        #expect(legacyArcs.count == 2)
        #expect(modernArcs.count == 2)
        for (a, b) in zip(legacyArcs, modernArcs) {
            guard case .arc(let centerA, let fromA, let toA, false) = a, case .arc(let centerB, let fromB, let toB, false) = b else {
                Issue.record("expected counter-clockwise arcs, got \(a) and \(b)")
                continue
            }
            #expect(isClose(centerA, centerB))
            #expect(fromA == fromB)
            #expect(toA == toB)
        }
    }

    // MARK: Coordinates

    /// KiCad rotates a pad's local point p by its angle with `RotatePoint`:
    /// (x cos a + y sin a, y cos a − x sin a) in Y-down coordinates, which for
    /// 90° sends (1, 0) to (0, −1), up the screen. So positive is
    /// counter-clockwise on screen, and stays counter-clockwise once Y is
    /// flipped.
    @Test func rotatedPadsKeepTheirAngle() throws {
        let footprint = try inline("""
            (pad "1" smd rect (at 1 2 90) (size 2 1) (layers "F.Cu" "F.Mask"))
            (pad "2" smd rect (at 1 2 30) (size 2 1) (layers "F.Cu" "F.Mask"))
            """)
        let quarter = try pad(footprint, "1")
        #expect(quarter.position == .mm(1, -2))
        #expect(quarter.rotation == .degrees(90))
        // The 2 mm side now runs vertically.
        #expect(quarter.contour.bounds == Rect(.mm(0.5, -3), .mm(1.5, -1)))

        // Where KiCad puts the end of the long axis, local (0.9, 0), for 30°:
        let angle = 30.0 * .pi / 180
        let kicadX = 1 + 0.9 * cos(angle)
        let kicadY = 2 - 0.9 * sin(angle)
        let slanted = try pad(footprint, "2")
        #expect(slanted.rotation == .degrees(30))
        #expect(slanted.contour.contains(.mm(kicadX, -kicadY)))
        // The mirror-image rotation would put it here instead.
        #expect(!slanted.contour.contains(.mm(kicadX, -(2 + 0.9 * sin(angle)))))
    }

    @Test func drillOffsetMovesTheCopperNotTheHole() throws {
        // KiCad's `at` is the hole; `offset` shifts the copper, in the pad's
        // rotated frame.
        let footprint = try inline(#"(pad "1" thru_hole rect (at 0 0 90) (size 2 1) (drill 0.8 (offset 0.5 0.25)) (layers "*.Cu" "*.Mask"))"#)
        let offsetPad = try pad(footprint, "1")
        #expect(offsetPad.position == .mm(0.25, 0.5))
        let drill = try #require(offsetPad.drill)
        #expect(drill.size == .mm(0.8, 0.8))
        #expect(drill.offset == .mm(-0.5, 0.25))
        let hole = Placement(position: offsetPad.position, rotation: offsetPad.rotation).apply(to: drill.offset)
        #expect(hole == .zero)
    }

    // MARK: Pads

    @Test func padVariants() throws {
        let footprint = try inline("""
            (pad "B" smd roundrect (at 0 0) (size 1 1) (layers "B.Cu" "B.Mask" "B.Paste"))
            (pad "E" connect rect (at 1 0) (size 1 2) (layers "F.Cu"))
            (pad 7 thru_hole oval (at 2 0) (size 1.2 2) (drill oval 0.6 1.4) (layers "*.Cu"))
            (pad "" np_thru_hole circle (at 3 0) (size 2 2) (drill 2) (layers "*.Cu" "*.Mask"))
            (pad "C" smd custom (at 4 0) (size 0.5 0.5) (layers "F.Cu")
                (options (clearance outline) (anchor rect))
                (primitives (gr_poly (pts (xy 0 0) (xy 1 0) (xy 1 1)) (width 0) (fill yes))))
            (pad "T" smd trapezoid (at 5 0) (size 1 2) (rect_delta 0 0.4) (layers "F.Cu"))
            (pad "R" smd roundrect (at 6 0) (size 1 1) (roundrect_rratio 0.9) (layers "F.Cu"))
            """)
        #expect(try pad(footprint, "B").side == .bottom)
        #expect(try pad(footprint, "B").shape == .roundedRectangle(ratio: 0.25))
        #expect(try pad(footprint, "E").kind == .smd)
        #expect(try pad(footprint, "E").side == .top)
        let slot = try pad(footprint, "7")
        #expect(slot.kind == .throughHole)
        #expect(slot.drill == Pad.Drill(size: .mm(0.6, 1.4)))
        let hole = try pad(footprint, "")
        #expect(hole.kind == .mechanical)
        #expect(hole.drill == .round(.mm(2)))
        // Custom pads: the anchor square united with the triangle. KiCad's
        // (1, 1) is (1, -1) here.
        let custom = try pad(footprint, "C")
        let outline = try #require(custom.polygonPoints)
        #expect(Set(outline) == [.mm(-0.25, -0.25), .mm(0.25, -0.25), .mm(1, -1), .mm(1, 0), .mm(0.25, 0), .mm(0.25, 0.25), .mm(-0.25, 0.25)])
        #expect(outline.count == 7)
        #expect(custom.size == .mm(1.25, 1.25))
        #expect(custom.position == .mm(4, 0))
        #expect(abs(Contour.polygon(outline).area - 0.71875) < 1e-9)
        #expect(!custom.convexClearance)
        #expect(try pad(footprint, "T").polygonPoints?.count == 4)
        #expect(try pad(footprint, "R").shape == .roundedRectangle(ratio: 0.5))
    }

    // MARK: Graphics

    @Test func graphicLayersSidesStrokesAndFills() throws {
        let footprint = try inline("""
            (fp_line (start 0 0) (end 1 1) (layer "B.SilkS") (width 0.15))
            (fp_line (start 0 0) (end 1 1) (stroke (width 0.2) (type solid)) (layer "F.Fab"))
            (fp_line (start 0 0) (end 1 1) (stroke (width 0.2) (type solid)) (layer "Cmts.User"))
            (fp_line (start 0 0) (end 1 1) (stroke (width 0.2) (type solid)) (layer "F.Cu"))
            (fp_rect (start 0 0) (end 2 1) (stroke (width 0.1)) (fill solid) (layer "B.Fab"))
            (fp_circle (center 0 0) (end 1 0) (stroke (width 0.1)) (fill no) (layer "F.SilkS"))
            (fp_poly (pts (xy 0 0) (xy 2 0) (arc (start 2 0) (mid 3 -1) (end 2 -2)) (xy 0 -2)) (stroke (width 0)) (fill yes) (layer "F.SilkS"))
            (fp_text user "${REFERENCE}" (at 0 0) (layer "F.SilkS"))
            """)
        #expect(footprint.graphics.count == 5)
        let back = footprint.graphics[0]
        #expect(back.layer == .silkscreen && back.side == .bottom)
        #expect(back.strokeWidth == .mm(0.15))
        #expect(back.shape == .line(from: .zero, to: .mm(1, -1)))
        #expect(footprint.graphics[1].layer == .fabrication && footprint.graphics[1].strokeWidth == .mm(0.2))

        let rect = footprint.graphics[2]
        #expect(rect.side == .bottom && rect.filled)
        #expect(rect.shape == .polygon([.zero, .mm(2, 0), .mm(2, -1), .mm(0, -1)]))
        #expect(!footprint.graphics[3].filled)

        // The arc in the polygon outline is flattened into points along it.
        guard case .polygon(let points) = footprint.graphics[4].shape else {
            Issue.record("expected a polygon")
            return
        }
        #expect(footprint.graphics[4].filled)
        #expect(points.count > 6)
        #expect(points.first == .zero)
        #expect(points.last == .mm(0, 2))
        #expect(points.contains(.mm(2, 0)) && points.contains(.mm(2, 2)))
        #expect(points.allSatisfy { $0.x <= .mm(3) })
    }

    @Test func threePointArcConversion() {
        // Counter-clockwise quarter circle around the origin.
        let start = Point.mm(1, 0)
        let mid = Point.mm(0.5.squareRoot(), 0.5.squareRoot())
        let end = Point.mm(0, 1)
        guard case .arc(let center, let from, let to, let clockwise) = KiCadFootprintImporter.arc(start: start, mid: mid, end: end) else {
            Issue.record("expected an arc")
            return
        }
        #expect(isClose(center, .zero))
        #expect(from == start && to == end)
        #expect(!clockwise)

        guard case .arc(let reverseCenter, _, _, let reverseClockwise) = KiCadFootprintImporter.arc(start: end, mid: mid, end: start) else {
            Issue.record("expected an arc")
            return
        }
        #expect(isClose(reverseCenter, .zero))
        #expect(reverseClockwise)

        // A wide arc (270°) with an off-origin center.
        guard case .arc(let wideCenter, _, _, let wideClockwise) = KiCadFootprintImporter.arc(start: .mm(12, 5), mid: .mm(8, 5), end: .mm(10, 3)) else {
            Issue.record("expected an arc")
            return
        }
        #expect(isClose(wideCenter, .mm(10, 5)))
        #expect(!wideClockwise)

        #expect(KiCadFootprintImporter.arc(start: .zero, mid: .mm(1, 1), end: .mm(2, 2)) == .line(from: .zero, to: .mm(2, 2)))
        #expect(KiCadFootprintImporter.arc(start: .mm(1, 0), mid: .mm(-1, 0), end: .mm(1, 0)) == .circle(center: .zero, radius: .mm(1)))
    }

    @Test func legacyArcConversion() {
        // KiCad 5: positive sweeps run clockwise on screen.
        #expect(KiCadFootprintImporter.legacyArc(center: .zero, from: .mm(0, 1), sweep: 90) == .arc(center: .zero, from: .mm(0, 1), to: .mm(1, 0), clockwise: true))
        #expect(KiCadFootprintImporter.legacyArc(center: .zero, from: .mm(0, 1), sweep: -90) == .arc(center: .zero, from: .mm(0, 1), to: .mm(-1, 0), clockwise: false))
        #expect(KiCadFootprintImporter.legacyArc(center: .mm(1, 1), from: .mm(2, 1), sweep: 360) == .circle(center: .mm(1, 1), radius: .mm(1)))
    }

    // MARK: Courtyard

    @Test func courtyardFallsBackToBoundsWhenOpen() throws {
        let open = try inline("""
            (fp_line (start -1 -1) (end 1 -1) (stroke (width 0.05)) (layer "F.CrtYd"))
            (fp_line (start 1 -1) (end 1 1) (stroke (width 0.05)) (layer "F.CrtYd"))
            (fp_line (start 1 1) (end -1 2) (stroke (width 0.05)) (layer "F.CrtYd"))
            """)
        #expect(open.courtyard == .rectangle(Rect(.mm(-1, -2), .mm(1, 1))))

        let twoLoops = try inline("""
            (fp_rect (start 0 0) (end 1 1) (stroke (width 0.05)) (layer "F.CrtYd"))
            (fp_circle (center 5 0) (end 6 0) (stroke (width 0.05)) (layer "F.CrtYd"))
            """)
        #expect(isClose(try #require(twoLoops.courtyard).bounds, Rect(.mm(0, -1), .mm(6, 1)), within: .mm(0.001)))

        let backOnly = try inline(#"(fp_rect (start 0 0) (end 1 1) (stroke (width 0.05)) (layer "B.CrtYd"))"#)
        #expect(backOnly.courtyard == nil)
        #expect(try inline("").courtyard == nil)
    }

    // MARK: 3D model

    @Test func modelReferenceKeepsKiCadValues() throws {
        let footprint = try inline("""
            (model "${KICAD9_3DMODEL_DIR}/Resistor_SMD.3dshapes/R_0603_1608Metric.wrl"
                (offset (xyz 1 -2 0.5)) (scale (xyz 1 1 2)) (rotate (xyz 0 0 -90)))
            (model "${KICAD9_3DMODEL_DIR}/Other.3dshapes/Second.step")
            """)
        #expect(footprint.model == ModelReference(name: "R_0603_1608Metric", offset: [1, -2, 0.5], rotation: [0, 0, -90], scale: [1, 1, 2]))

        // KiCad 5 wrote the offset as `at`, in inches.
        let legacy = try inline(#"(model C:\libs\3d\Part.v2.wrl (at (xyz 0.1 0 -0.05)))"#)
        let model = try #require(legacy.model)
        #expect(model.name == "Part.v2")
        #expect(zip(model.offset, [2.54, 0, -1.27]).allSatisfy { abs($0 - $1) < 1e-9 })
        #expect(model.rotation == [0, 0, 0] && model.scale == [1, 1, 1])
    }

    // MARK: Naming and errors

    @Test func libraryPrefixInTheNameIsReplaced() throws {
        let footprint = try KiCadFootprintImporter.footprint(from: #"(footprint "Old_Lib:Part" (descr "A \"quoted\" part"))"#, library: "New_Lib")
        #expect(footprint.id == "New_Lib:Part")
        #expect(footprint.summary == "A \"quoted\" part")
        #expect(footprint.pads.isEmpty)
    }

    @Test func rejectsFilesThatAreNotFootprints() {
        #expect(throws: KiCadImportError.self) {
            try KiCadFootprintImporter.footprint(from: "(kicad_symbol_lib (version 1))", library: "x")
        }
        #expect(throws: KiCadImportError.self) {
            try KiCadFootprintImporter.footprint(from: "(footprint)", library: "x")
        }
        #expect(throws: KiCadImportError("pad \"1\": missing (size width height)")) {
            try inline(#"(pad "1" smd rect (at 0 0) (layers "F.Cu"))"#)
        }
        #expect(throws: KiCadImportError.self) {
            try inline(#"(fp_line (start 0 0) (layer "F.SilkS"))"#)
        }
        #expect(throws: SExpressionParseError(reason: .unclosedList, line: 2, column: 1)) {
            try inline("(pad (")
        }
    }
}
