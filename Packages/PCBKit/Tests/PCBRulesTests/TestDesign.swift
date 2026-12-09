import Foundation
import PCBCore

/// Builds small designs in code for rule tests.
struct TestDesign {
    var design: Design

    init(board: Board = .rectangular(width: .mm(50), height: .mm(30))) {
        design = Design(board: board)
    }

    /// A 1 × 1 mm square SMD pad numbered "1".
    static let squarePad = Footprint(
        id: "Test:Square1x1",
        pads: [Pad(number: "1", kind: .smd, shape: .rectangle, position: .zero, size: .mm(1, 1))]
    )

    /// A 1.6 mm round through-hole pad with a 0.8 mm drill, numbered "1".
    static let throughHole = Footprint(
        id: "Test:THT1.6",
        pads: [Pad(number: "1", kind: .throughHole, shape: .circle, position: .zero, size: .mm(1.6, 1.6), drill: .round(.mm(0.8)))]
    )

    @discardableResult
    mutating func place(
        _ footprint: Footprint = squarePad,
        at position: Point,
        side: BoardSide = .top,
        reference: String? = nil
    ) -> ID<Part> {
        design.footprints[footprint.id] = footprint
        let part = Part(
            reference: reference ?? "P\(design.parts.count + 1)",
            library: LibraryReference(footprint: footprint.id),
            placement: Placement(position: position, side: side)
        )
        design.parts.append(part)
        return part.id
    }

    @discardableResult
    mutating func net(_ name: String, _ parts: ID<Part>..., pad: String = "1") -> ID<Net> {
        let net = Net(name: name, pins: parts.map { PinReference(part: $0, pad: pad) })
        design.nets.append(net)
        return net.id
    }

    @discardableResult
    mutating func track(
        _ net: ID<Net>?,
        from start: Point,
        to end: Point,
        width: Length = .mm(0.2),
        layer: CopperLayer = .top
    ) -> ID<Track> {
        let track = Track(net: net, layer: layer, start: start, end: end, width: width)
        design.tracks.append(track)
        return track.id
    }

    @discardableResult
    mutating func via(
        _ net: ID<Net>?,
        at position: Point,
        drill: Length = .mm(0.3),
        diameter: Length = .mm(0.6),
        span: ClosedRange<CopperLayer>? = nil
    ) -> ID<Via> {
        let via = Via(
            net: net,
            position: position,
            drill: drill,
            diameter: diameter,
            span: span ?? .top ... .bottom(of: design.board.stackup)
        )
        design.vias.append(via)
        return via.id
    }
}
