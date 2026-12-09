/// Which library entries make up a part.
public struct LibraryReference: Hashable, Sendable, Codable {
    public var footprint: String
    public var symbol: String?
    public var model3D: String?

    public init(footprint: String, symbol: String? = nil, model3D: String? = nil) {
        self.footprint = footprint
        self.symbol = symbol
        self.model3D = model3D
    }
}

/// A component or module placed on the board.
public struct Part: Identifiable, Hashable, Sendable, Codable {
    public var id: PCBCore.ID<Part>
    /// Reference designator, e.g. "U1" or "C12".
    public var reference: String
    public var library: LibraryReference
    /// Manufacturer part number, when a specific part has been chosen.
    public var mpn: String?
    /// Value for passives, e.g. "100nF".
    public var value: String?
    public var placement: Placement
    /// Locked parts can't be moved, by the user or by the AI.
    public var locked: Bool
    public var origin: Origin
    /// Why the AI added this part, e.g. the datasheet rule behind it.
    public var reason: String?

    public init(
        id: PCBCore.ID<Part> = PCBCore.ID(),
        reference: String,
        library: LibraryReference,
        mpn: String? = nil,
        value: String? = nil,
        placement: Placement = Placement(),
        locked: Bool = false,
        origin: Origin = .user,
        reason: String? = nil
    ) {
        self.id = id
        self.reference = reference
        self.library = library
        self.mpn = mpn
        self.value = value
        self.placement = placement
        self.locked = locked
        self.origin = origin
        self.reason = reason
    }
}
