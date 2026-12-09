/// A pad as placed on the board: where its copper is and which net it's on.
public struct PadInstance: Hashable, Sendable {
    public var part: ID<Part>
    public var pad: Pad
    /// The pad's center in board coordinates.
    public var center: Point
    /// The copper outline in board coordinates.
    public var contour: Contour
    /// Copper layers the pad is on.
    public var layers: Set<CopperLayer>
    public var net: ID<Net>?

    public var pin: PinReference { PinReference(part: part, pad: pad.number) }

    /// The outline other nets keep clear of, in board coordinates: the
    /// contour, or its convex hull for a pad with `convexClearance`.
    public var clearanceContour: Contour {
        pad.convexClearance ? contour.convexHull : contour
    }
}

extension Design {
    /// Which net each pin is on.
    public var netsByPin: [PinReference: ID<Net>] {
        var result: [PinReference: ID<Net>] = [:]
        for net in nets {
            for pin in net.pins { result[pin] = net.id }
        }
        return result
    }

    /// Every copper pad on the board, in part order.
    public func padInstances() -> [PadInstance] {
        let netsByPin = netsByPin
        let bottom = CopperLayer.bottom(of: board.stackup)
        let allLayers = Set((0..<board.stackup.copperLayerCount).map(CopperLayer.init(index:)))
        var result: [PadInstance] = []
        for part in parts {
            guard let footprint = footprint(of: part) else { continue }
            for pad in footprint.pads where pad.kind.hasCopper {
                let layers: Set<CopperLayer>
                switch pad.kind {
                case .throughHole:
                    layers = allLayers
                default:
                    // A footprint's top pads end up on the bottom when the part is flipped.
                    let onTop = (pad.side == .top) == (part.placement.side == .top)
                    layers = [onTop ? .top : bottom]
                }
                result.append(PadInstance(
                    part: part.id,
                    pad: pad,
                    center: part.placement.apply(to: pad.position),
                    contour: pad.contour.transformed(by: part.placement),
                    layers: layers,
                    net: netsByPin[PinReference(part: part.id, pad: pad.number)]
                ))
            }
        }
        return result
    }

    public func net(_ id: ID<Net>) -> Net? {
        nets.first { $0.id == id }
    }

    /// A net name like "N7" that isn't taken.
    public func nextNetName() -> String {
        let used = Set(nets.map(\.name))
        var number = 1
        while used.contains("N\(number)") { number += 1 }
        return "N\(number)"
    }
}
