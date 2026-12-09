import Foundation
import PCBCore
import Testing
@testable import PCBRules

/// Design checks and pours on polygon pads (KiCad custom and trapezoid pads)
/// follow the real outline, not the pad's bounding box.
struct PolygonPadRuleTests {
    let checker = DesignRuleChecker()

    /// An L: a 1 mm square around the anchor with an arm 2 mm right and
    /// 1 mm up. The notch above the square, left of the arm, is not copper.
    static func lPad(convexClearance: Bool = false) -> Footprint {
        let outline: [Point] = [.mm(-0.5, -0.5), .mm(2.5, -0.5), .mm(2.5, 1.5), .mm(1.5, 1.5), .mm(1.5, 0.5), .mm(-0.5, 0.5)]
        return Footprint(
            id: convexClearance ? "Test:LHull" : "Test:L",
            pads: [Pad(number: "1", kind: .smd, shape: .polygon(points: outline), position: .zero, size: .mm(3, 2), convexClearance: convexClearance)]
        )
    }

    @Test func trackInTheNotchIsClear() {
        var test = TestDesign()
        let l = test.place(Self.lPad(), at: .mm(10, 10))
        test.net("A", l)
        let other = test.net("B")
        // 0.4 mm from the arm and 0.6 mm from the square; well inside the
        // pad's bounding box.
        test.track(other, from: .mm(7, 11.2), to: .mm(11, 11.2))
        let report = checker.check(test.design)
        #expect(report.violations.filter { $0.kind == .short || $0.kind == .clearance }.isEmpty, "\(report.violations.map(\.message))")
    }

    @Test func trackOverTheArmShorts() throws {
        var test = TestDesign()
        let l = test.place(Self.lPad(), at: .mm(10, 10))
        test.net("A", l)
        let other = test.net("B")
        test.track(other, from: .mm(11.8, 13), to: .mm(11.8, 11.2))
        let report = checker.check(test.design)
        #expect(report.violations.contains { $0.kind == .short })
    }

    @Test func convexHullClearanceCrowdsTheNotchWithoutShorting() throws {
        var test = TestDesign()
        let l = test.place(Self.lPad(convexClearance: true), at: .mm(10, 10))
        test.net("A", l)
        let other = test.net("B")
        test.track(other, from: .mm(7, 11.2), to: .mm(11, 11.2))
        let report = checker.check(test.design)
        let violation = try #require(report.violations.first { $0.kind == .clearance || $0.kind == .short })
        #expect(violation.kind == .clearance)
        #expect(!report.violations.contains { $0.kind == .short })
    }

    /// A track reaching only the far end of the arm connects the pad.
    @Test func connectsAnywhereOnTheOutline() {
        var test = TestDesign()
        let l = test.place(Self.lPad(), at: .mm(10, 10))
        let square = test.place(at: .mm(20, 11))
        let net = test.net("A", l, square)
        test.track(net, from: .mm(12.3, 11.3), to: .mm(20, 11))
        let report = checker.check(test.design)
        #expect(report.violations(of: .unrouted).isEmpty, "\(report.violations.map(\.message))")
    }

    @Test func pourFillsTheNotchAndKeepsClearOfTheCopper() throws {
        for hull in [false, true] {
            var test = TestDesign()
            let l = test.place(Self.lPad(convexClearance: hull), at: .mm(10, 10))
            test.net("A", l)
            let ground = test.net("GND")
            var zone = Zone(net: ground, layer: .top, outline: .rectangle(Rect(.mm(2, 2), .mm(48, 28))))
            // No ground pad to anchor the pour: keep it whole.
            zone.removeIslands = false
            test.design.zones.append(zone)
            let fill = try #require(ZoneFiller.fill(test.design)[zone.id])
            let pad = try #require(test.design.padInstances().first)
            #expect(fill.distance(to: PolygonSet(pad.contour)) >= test.design.board.rules.minClearance - .nm(10))
            // The middle of the notch is 0.5 mm from the copper on both
            // sides: poured for the outline, kept clear for the hull.
            #expect(!fill.isEmpty)
            #expect(fill.contains(.mm(10.5, 11.0)) != hull)
            #expect(!fill.contains(.mm(12, 11)))
        }
    }

    /// Pour membership probes a point inside the copper even when the
    /// outline's corners average to a point outside it, as for a U.
    @Test func concavePadsAreProbedInside() {
        let u: [Vec] = [Point.mm(0, 0), .mm(3, 0), .mm(3, 3), .mm(2, 3), .mm(2, 1), .mm(1, 1), .mm(1, 3), .mm(0, 3)].map(Vec.init)
        let shape = Shape(core: u, radius: 0)
        let probe = shape.probes[0]
        #expect(polygonContains(u, probe))
        // A square's probe is still its middle.
        let square = Shape(core: [Point.mm(0, 0), .mm(2, 0), .mm(2, 2), .mm(0, 2)].map(Vec.init), radius: 0)
        #expect(square.probes == [Vec(.mm(1, 1))])
    }
}
