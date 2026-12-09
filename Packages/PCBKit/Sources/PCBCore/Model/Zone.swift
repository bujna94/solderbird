/// A copper pour: an area on one layer flooded with copper for a net
/// (usually ground), keeping clear of everything on other nets.
///
/// The design stores only the outline and settings; the actual copper is
/// computed by `ZoneFiller`, so it never goes stale after an edit.
public struct Zone: Identifiable, Hashable, Sendable, Codable {
    public enum PadConnection: String, Hashable, Sendable, Codable {
        /// Spokes join the pad, so it can still be soldered by hand.
        case thermalRelief
        /// The pour merges with the pad completely.
        case solid
        /// The pour keeps clear of same-net pads too.
        case none
    }

    public var id: PCBCore.ID<Zone>
    public var net: PCBCore.ID<Net>?
    public var layer: CopperLayer
    public var outline: Contour
    /// Higher-priority zones fill first; lower ones keep clear of them.
    public var priority: Int
    /// Clearance to other nets, or the design rule's when nil.
    public var clearance: Length?
    /// Copper narrower than this is removed.
    public var minWidth: Length
    public var padConnection: PadConnection
    public var thermalGap: Length
    public var thermalSpokeWidth: Length
    /// Drop pieces of the pour that touch nothing on its net.
    public var removeIslands: Bool
    public var locked: Bool
    public var origin: Origin

    public init(
        id: PCBCore.ID<Zone> = PCBCore.ID(),
        net: PCBCore.ID<Net>?,
        layer: CopperLayer,
        outline: Contour,
        priority: Int = 0,
        clearance: Length? = nil,
        minWidth: Length = .mm(0.25),
        padConnection: PadConnection = .thermalRelief,
        thermalGap: Length = .mm(0.5),
        thermalSpokeWidth: Length = .mm(0.5),
        removeIslands: Bool = true,
        locked: Bool = false,
        origin: Origin = .user
    ) {
        self.id = id
        self.net = net
        self.layer = layer
        self.outline = outline
        self.priority = priority
        self.clearance = clearance
        self.minWidth = minWidth
        self.padConnection = padConnection
        self.thermalGap = thermalGap
        self.thermalSpokeWidth = thermalSpokeWidth
        self.removeIslands = removeIslands
        self.locked = locked
        self.origin = origin
    }
}

extension Design {
    /// What Start adds after the circuit: a ground pour on the bottom (2
    /// layers) or on inner layer 1 and the bottom (4+ layers), when the
    /// design has a ground net and no pours yet.
    public mutating func addGroundPours() {
        guard zones.isEmpty,
              let ground = nets.first(where: { $0.netClass == .ground }) ?? nets.first(where: { $0.name.uppercased() == "GND" })
        else { return }
        let stackup = board.stackup
        var layers = [CopperLayer.bottom(of: stackup)]
        if stackup.copperLayerCount >= 4 { layers.insert(CopperLayer(index: 1), at: 0) }
        for layer in layers {
            zones.append(Zone(net: ground.id, layer: layer, outline: board.outline.contour, origin: .ai))
        }
    }
}
