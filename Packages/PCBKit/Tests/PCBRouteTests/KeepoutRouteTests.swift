import Foundation
import PCBCore
import PCBRules
import Testing
@testable import PCBRoute

/// Footprint keep-out areas are obstacles for the router.
struct KeepoutRouteTests {
    /// Adds a part with only a keep-out area, 10 × 24 mm around `center`.
    private func addArea(to design: inout Design, at center: Point, layers: Keepout.Layers = .all, rules: Set<Keepout.Rule> = Set(Keepout.Rule.allCases)) {
        let footprint = Footprint(
            id: "Test:Area\(design.footprints.count)",
            keepouts: [Keepout(outline: [.mm(-5, -12), .mm(5, -12), .mm(5, 12), .mm(-5, 12)], layers: layers, rules: rules)]
        )
        design.footprints[footprint.id] = footprint
        design.parts.append(Part(reference: "U\(design.parts.count + 1)", library: LibraryReference(footprint: footprint.id), placement: Placement(position: center)))
    }

    @Test func tracksGoAroundAnAreaOnEveryLayer() async throws {
        var board = TestBoard(width: 40, height: 30)
        let r1 = board.place("r-0603", at: 10, 15)
        let r2 = board.place("r-0603", at: 30, 15)
        let net = board.net("N1", .signal, (r1, "2"), (r2, "1"))
        addArea(to: &board.design, at: .mm(20, 15))

        let routed = try await route(board.design)
        #expect(routed.result.unrouted.isEmpty)
        #expect(routed.report.violations(of: .keepoutArea).isEmpty, "\(describe(routed.report.violations(of: .keepoutArea)))")
        #expect(routed.copperViolations.isEmpty, "\(describe(routed.copperViolations))")
        let area = Contour.rectangle(Rect(.mm(15, 3), .mm(25, 27)))
        for track in routed.tracks(of: net) {
            #expect(!area.contains(track.start) && !area.contains(track.end))
        }
        #expect(routed.result.vias.allSatisfy { !area.contains($0.position) })
        let length = routed.tracks(of: net).reduce(0.0) { $0 + $1.start.distance(to: $1.end).millimeters }
        #expect(length > 30, "the track should go around the area, not through it")
    }

    @Test func topOnlyAreaIsCrossedUnderneath() async throws {
        var board = TestBoard(width: 40, height: 30)
        let r1 = board.place("r-0603", at: 10, 15)
        let r2 = board.place("r-0603", at: 30, 15)
        let net = board.net("N1", .signal, (r1, "2"), (r2, "1"))
        // Floor to ceiling on the top layer: the only way is the bottom.
        let footprint = Footprint(
            id: "Test:Wall",
            keepouts: [Keepout(outline: [.mm(-2, -16), .mm(2, -16), .mm(2, 16), .mm(-2, 16)], layers: .front, rules: [.tracks])]
        )
        board.design.footprints[footprint.id] = footprint
        board.design.parts.append(Part(reference: "U9", library: LibraryReference(footprint: footprint.id), placement: Placement(position: .mm(20, 15))))

        let routed = try await route(board.design)
        #expect(routed.result.unrouted.isEmpty)
        #expect(routed.report.violations(of: .keepoutArea).isEmpty, "\(describe(routed.report.violations(of: .keepoutArea)))")
        #expect(routed.tracks(of: net).contains { $0.layer == .bottom(of: board.design.board.stackup) })
        #expect(!routed.result.vias.isEmpty)
    }
}
