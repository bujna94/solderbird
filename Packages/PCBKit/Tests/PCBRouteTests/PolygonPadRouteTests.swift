import Foundation
import PCBCore
import PCBRules
import Testing
@testable import PCBRoute

/// Routing to and around polygon pads (KiCad custom and trapezoid pads).
struct PolygonPadRouteTests {
    /// A 1 × 1 mm anchor with a 3 mm arm reaching up and then back over it,
    /// like a hook: the copper's corners average to a point outside it.
    static let hook = Footprint(
        id: "Test:Hook",
        pads: [Pad(
            number: "1", kind: .smd,
            shape: .polygon(points: [.mm(-0.5, -0.5), .mm(1.5, -0.5), .mm(1.5, 2.5), .mm(-1.5, 2.5), .mm(-1.5, 1.5), .mm(0.5, 1.5), .mm(0.5, 0.5), .mm(-0.5, 0.5)]),
            position: .zero, size: .mm(3, 3)
        )]
    )

    static let square = Footprint(
        id: "Test:Square",
        pads: [Pad(number: "1", kind: .smd, shape: .rectangle, position: .zero, size: .mm(1, 1))]
    )

    static func design() -> (Design, net: ID<Net>, other: ID<Net>) {
        var design = Design(board: .rectangular(width: .mm(30), height: .mm(20)))
        design.board.stackup = Stackup(copperLayerCount: 2)
        design.footprints = [hook.id: hook, square.id: square]
        let hookPart = Part(reference: "J1", library: LibraryReference(footprint: hook.id), placement: Placement(position: .mm(10, 8)))
        let near = Part(reference: "P1", library: LibraryReference(footprint: square.id), placement: Placement(position: .mm(20, 8)))
        // Another net's pads to the hook's left and right, so routes must
        // respect the real outline.
        let a = Part(reference: "P2", library: LibraryReference(footprint: square.id), placement: Placement(position: .mm(5, 4)))
        let b = Part(reference: "P3", library: LibraryReference(footprint: square.id), placement: Placement(position: .mm(5, 16)))
        design.parts = [hookPart, near, a, b]
        let net = Net(name: "RF", pins: [PinReference(part: hookPart.id, pad: "1"), PinReference(part: near.id, pad: "1")])
        let other = Net(name: "N2", pins: [PinReference(part: a.id, pad: "1"), PinReference(part: b.id, pad: "1")])
        design.nets = [net, other]
        return (design, net.id, other.id)
    }

    @Test func routesToAndAroundAPolygonPad() async throws {
        let (design, net, other) = Self.design()
        let routed = try await route(design)
        #expect(routed.result.unrouted.isEmpty, "unrouted: \(routed.result.unrouted)")
        #expect(routed.unroutedInReport == 0)
        #expect(routed.copperViolations.isEmpty, "\(describe(routed.copperViolations))")
        // The track into the hook ends on its anchor.
        let ends = routed.tracks(of: net).flatMap { [$0.start, $0.end] }
        #expect(ends.contains(.mm(10, 8)))
        #expect(!routed.tracks(of: other).isEmpty)
    }

    @Test func padCoreIsTheOutline() {
        let (design, _, _) = Self.design()
        let problem = RoutingProblem(design: design, viaDrill: .mm(0.3), viaDiameter: .mm(0.6))
        let pad = problem.pads[0]
        #expect(pad.blob.core.count == 8)
        #expect(pad.blob.radius == 0)
        // The hook's corners average outside the copper; the probe is inside.
        let probe = pad.blob.probes[0]
        #expect(polygonContains(pad.blob.core, probe))
        #expect(distance(from: Vector(.mm(10, 9)), to: pad.blob.core) > 0)
    }
}
