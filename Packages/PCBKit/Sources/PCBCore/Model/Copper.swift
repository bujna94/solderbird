/// A copper layer, numbered from the top (0) downward.
public struct CopperLayer: Hashable, Comparable, Sendable {
    public var index: Int

    public init(index: Int) {
        self.index = index
    }

    public static let top = CopperLayer(index: 0)

    public static func bottom(of stackup: Stackup) -> CopperLayer {
        CopperLayer(index: stackup.copperLayerCount - 1)
    }

    public static func < (lhs: CopperLayer, rhs: CopperLayer) -> Bool {
        lhs.index < rhs.index
    }
}

extension CopperLayer: Codable {
    public init(from decoder: any Decoder) throws {
        index = try decoder.singleValueContainer().decode(Int.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(index)
    }
}

/// A straight piece of copper trace.
public struct Track: Identifiable, Hashable, Sendable, Codable {
    public var id: PCBCore.ID<Track>
    public var net: PCBCore.ID<Net>?
    public var layer: CopperLayer
    public var start: Point
    public var end: Point
    public var width: Length
    public var locked: Bool
    public var origin: Origin

    public init(
        id: PCBCore.ID<Track> = PCBCore.ID(),
        net: PCBCore.ID<Net>?,
        layer: CopperLayer,
        start: Point,
        end: Point,
        width: Length,
        locked: Bool = false,
        origin: Origin = .user
    ) {
        self.id = id
        self.net = net
        self.layer = layer
        self.start = start
        self.end = end
        self.width = width
        self.locked = locked
        self.origin = origin
    }
}

/// A plated hole connecting copper layers.
public struct Via: Identifiable, Hashable, Sendable, Codable {
    public var id: PCBCore.ID<Via>
    public var net: PCBCore.ID<Net>?
    public var position: Point
    public var drill: Length
    public var diameter: Length
    /// The top-most and bottom-most layers the via connects.
    public var span: ClosedRange<CopperLayer>
    public var locked: Bool
    public var origin: Origin

    public init(
        id: PCBCore.ID<Via> = PCBCore.ID(),
        net: PCBCore.ID<Net>?,
        position: Point,
        drill: Length,
        diameter: Length,
        span: ClosedRange<CopperLayer>,
        locked: Bool = false,
        origin: Origin = .user
    ) {
        self.id = id
        self.net = net
        self.position = position
        self.drill = drill
        self.diameter = diameter
        self.span = span
        self.locked = locked
        self.origin = origin
    }
}
