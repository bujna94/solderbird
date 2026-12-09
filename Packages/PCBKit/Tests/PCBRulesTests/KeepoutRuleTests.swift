import Foundation
import PCBCore
import Testing
@testable import PCBRules

/// A module like an ESP32's: two pads, and above them an antenna area that
/// keeps everything out of every copper layer.
private let module = Footprint(
    id: "Test:Module",
    pads: [
        Pad(number: "1", kind: .smd, shape: .rectangle, position: .mm(-5, 0), size: .mm(1, 1)),
        Pad(number: "2", kind: .smd, shape: .rectangle, position: .mm(5, 0), size: .mm(1, 1)),
    ],
    courtyard: .rectangle(Rect(.mm(-7, -3), .mm(7, 12))),
    keepouts: [Keepout(outline: [.mm(-7, 5), .mm(7, 5), .mm(7, 12), .mm(-7, 12)], antenna: true)]
)

/// A connector with a keep-out on its own side's copper only, which allows
/// parts.
private let connector = Footprint(
    id: "Test:Connector",
    pads: [Pad(number: "1", kind: .smd, shape: .rectangle, position: .zero, size: .mm(1, 1))],
    courtyard: .rectangle(Rect(.mm(-2, -2), .mm(6, 2))),
    keepouts: [Keepout(outline: [.mm(2, -1), .mm(5, -1), .mm(5, 1), .mm(2, 1)], layers: .front, rules: [.tracks, .vias, .pads, .copperPour])]
)

/// The module U1 at (25, 10): its antenna area spans x 18…32, y 15…22.
private func moduleDesign() -> (TestDesign, ID<Part>) {
    var test = TestDesign()
    let id = test.place(module, at: .mm(25, 10), reference: "U1")
    return (test, id)
}

struct KeepoutRuleTests {
    let checker = DesignRuleChecker()

    @Test func trackUnderTheAntennaIsAnError() throws {
        var (test, u1) = moduleDesign()
        let net = test.net("A")
        let track = test.track(net, from: .mm(10, 18), to: .mm(40, 18), layer: .bottom(of: test.design.board.stackup))

        let violation = try #require(checker.check(test.design).violations(of: .keepoutArea).only)
        #expect(violation.message == "Copper under U1's antenna keep-out: Track (A) on the bottom layer. Move it out, or the antenna won't work well.")
        #expect(violation.tracks == [track])
        #expect(violation.parts == [u1])
        #expect(violation.layer == CopperLayer(index: 1))

        let analysis = DesignAnalysis(design: test.design, revision: 0, knowledge: [:])
        let problem = try #require(analysis.problems.first { $0.message.hasPrefix("Copper under U1") })
        #expect(problem.severity == .error)
        #expect(analysis.problemParts.contains(u1))
    }

    @Test func viaAndAnotherPartsPadUnderTheAntenna() throws {
        var (test, _) = moduleDesign()
        let via = test.via(nil, at: .mm(20, 20))
        let other = test.place(at: .mm(30, 16))
        let report = checker.check(test.design)
        let found = report.violations(of: .keepoutArea)
        #expect(found.contains { $0.vias == [via] && $0.message.contains("Via (no net) on every layer") })
        #expect(found.contains { $0.pins.first?.part == other && $0.message.hasPrefix("Copper under U1's antenna keep-out: P2 pad 1") })
        // The pad's part sits in the area too: a placement issue, and an
        // error in the design check.
        let issue = try #require(test.design.placementIssues().first { if case .partInKeepout = $0 { true } else { false } })
        #expect(issue.parts == [other, test.design.parts[0].id])
        let message = "P2 sits in U1's antenna keep-out: move it out, or the antenna won't work well."
        #expect(issue.message(in: test.design) == message)
        let analysis = DesignAnalysis(design: test.design, revision: 0, knowledge: [:])
        #expect(analysis.problems.first { $0.message == message }?.severity == .error)
        #expect(analysis.problemParts.contains(other))
    }

    @Test func partsUnderTheAntennaOnTheOtherSide() {
        var (test, _) = moduleDesign()
        // On the bottom, under the antenna: the area covers both sides.
        let under = test.place(at: .mm(25, 18), side: .bottom)
        #expect(test.design.placementIssues().contains(.partInKeepout(under, test.design.parts[0].id)))
        // The connector's area covers its own side only and allows parts.
        var other = TestDesign()
        other.place(connector, at: .mm(10, 10), reference: "J1")
        other.place(at: .mm(13, 10), side: .bottom)
        other.place(at: .mm(14, 10))
        #expect(!other.design.placementIssues().contains { if case .partInKeepout = $0 { true } else { false } })
    }

    @Test func copperBesideTheAreaIsFine() {
        var (test, _) = moduleDesign()
        let net = test.net("A")
        test.track(net, from: .mm(10, 23), to: .mm(40, 23))
        test.via(net, at: .mm(35, 18))
        // A part right beside the area, its courtyard touching it.
        test.place(Footprint(id: "Test:Box", pads: [Pad(number: "1", kind: .smd, shape: .rectangle, position: .zero, size: .mm(1, 1))], courtyard: .rectangle(Rect(.mm(-1, -1), .mm(1, 1)))), at: .mm(33, 18))
        // The module's own pads are never a problem.
        #expect(checker.check(test.design).violations(of: .keepoutArea).isEmpty)
    }

    @Test func poursLeaveTheAreaEmpty() throws {
        var (test, u1) = moduleDesign()
        let ground = test.net("GND", u1)
        for layer in [CopperLayer.top, .bottom(of: test.design.board.stackup)] {
            test.design.zones.append(Zone(net: ground, layer: layer, outline: test.design.board.outline.contour, removeIslands: false))
        }
        let fills = ZoneFiller.fill(test.design)
        for zone in test.design.zones {
            let fill = try #require(fills[zone.id])
            #expect(!fill.isEmpty)
            #expect(!fill.contains(.mm(25, 18)))
            #expect(!fill.contains(.mm(18.2, 15.2)))
            #expect(fill.contains(.mm(25, 24)))
            #expect(fill.contains(.mm(16, 18)))
        }
        #expect(checker.check(test.design, fills: fills).violations(of: .keepoutArea).isEmpty)

        // Stale fills that do cover it are reported.
        let bottom = try #require(test.design.zones.last)
        let stale = fills.merging([bottom.id: PolygonSet(test.design.board.outline.contour)]) { $1 }
        let violation = try #require(checker.check(test.design, fills: stale).violations(of: .keepoutArea).only)
        #expect(violation.message == "Copper under U1's antenna keep-out: the GND pour on the bottom layer. Move it out, or the antenna won't work well.")
    }

    @Test func frontOnlyAreaFollowsThePartsSide() throws {
        var test = TestDesign()
        test.place(connector, at: .mm(10, 10), reference: "J1")
        let net = test.net("A")
        let bottom = CopperLayer.bottom(of: test.design.board.stackup)
        test.track(net, from: .mm(13, 5), to: .mm(13, 15), layer: bottom)
        #expect(checker.check(test.design).violations(of: .keepoutArea).isEmpty)

        test.track(net, from: .mm(13.5, 5), to: .mm(13.5, 15))
        let violation = try #require(checker.check(test.design).violations(of: .keepoutArea).only)
        #expect(violation.message == "Track (A) on the top layer is inside J1's keep-out area, where tracks aren't allowed. Move it out.")

        // Parts are allowed in this one.
        test.place(at: .mm(14, 10))
        #expect(checker.check(test.design).violations(of: .keepoutArea).filter { $0.message.contains("sits in") }.isEmpty)

        // On the bottom, the area is on the bottom layer.
        test.design.parts[0].placement.side = .bottom
        test.design.parts[0].placement.position = .mm(16, 10)
        let flipped = checker.check(test.design).violations(of: .keepoutArea)
        #expect(flipped.contains { $0.layer == bottom && $0.message.hasPrefix("Track (A) on the bottom layer") })
    }

    @Test func designsWithoutAreasCheckAsBefore() {
        var test = TestDesign()
        let a = test.place(at: .mm(10, 10))
        test.net("A", a)
        #expect(test.design.placedKeepouts().isEmpty)
        #expect(checker.check(test.design).isClean)
    }
}
