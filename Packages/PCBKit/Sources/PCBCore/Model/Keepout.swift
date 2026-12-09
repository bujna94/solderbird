/// An area of a footprint that some things must stay out of, such as the
/// board under an RF module's antenna: copper there detunes the antenna.
/// KiCad calls these rule areas (a footprint `zone` with `keepout`).
///
/// The outline is in footprint coordinates, like the pads; the layers are
/// the footprint's own (front is the side the part sits on), so a part on
/// the bottom swaps them.
public struct Keepout: Hashable, Sendable, Codable {
    /// Something the area doesn't allow.
    public enum Rule: String, CaseIterable, Hashable, Sendable, Codable, Comparable {
        case tracks
        case vias
        /// Pads of other parts. The footprint's own pads are its maker's
        /// choice and always allowed.
        case pads
        case copperPour
        /// Other parts' bodies (their courtyards).
        case footprints

        public static func < (lhs: Rule, rhs: Rule) -> Bool {
            allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
        }
    }

    /// The copper layers the area covers, as the footprint defines them.
    public struct Layers: Hashable, Sendable, Codable {
        /// The outer layer on the part's side.
        public var front: Bool
        /// The outer layer on the other side.
        public var back: Bool
        /// Every inner layer, however many the board has.
        public var allInner: Bool
        /// Inner layers by number (1 is the one just below the front), when
        /// not all of them.
        public var inner: [Int]

        public init(front: Bool, back: Bool, allInner: Bool = false, inner: [Int] = []) {
            self.front = front
            self.back = back
            self.allInner = allInner
            self.inner = allInner ? [] : inner
        }

        /// Every copper layer.
        public static let all = Layers(front: true, back: true, allInner: true)
        public static let front = Layers(front: true, back: false)

        public var isEmpty: Bool { !front && !back && !allInner && inner.isEmpty }

        private enum CodingKeys: String, CodingKey {
            case front, back, allInner, inner
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(front, forKey: .front)
            try container.encode(back, forKey: .back)
            if allInner { try container.encode(true, forKey: .allInner) }
            if !inner.isEmpty { try container.encode(inner, forKey: .inner) }
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                front: try container.decodeIfPresent(Bool.self, forKey: .front) ?? false,
                back: try container.decodeIfPresent(Bool.self, forKey: .back) ?? false,
                allInner: try container.decodeIfPresent(Bool.self, forKey: .allInner) ?? false,
                inner: try container.decodeIfPresent([Int].self, forKey: .inner) ?? []
            )
        }
    }

    /// The area's name in the footprint, e.g. "Antenna"; often empty.
    public var name: String
    /// A simple polygon in footprint coordinates.
    public var outline: [Point]
    public var layers: Layers
    public var rules: Set<Rule>
    /// Whether the area is under an antenna (an RF module's), where copper
    /// detunes it. The importer sets it for RF footprints' areas.
    public var antenna: Bool

    public init(name: String = "", outline: [Point], layers: Layers = .all, rules: Set<Rule> = Set(Rule.allCases), antenna: Bool = false) {
        self.name = name
        self.outline = outline
        self.layers = layers
        self.rules = rules
        self.antenna = antenna
    }

    public func forbids(_ rule: Rule) -> Bool {
        rules.contains(rule)
    }

    /// Whether the area is under an antenna: marked so, or named so.
    public var isAntenna: Bool {
        antenna || name.lowercased().contains("antenna")
    }

    /// The outline in footprint coordinates.
    public var contour: Contour {
        .polygon(outline)
    }

    /// The outline on the board, for a part at `placement`.
    public func contour(placedBy placement: Placement) -> Contour {
        contour.transformed(by: placement)
    }

    /// The board's copper layers the area covers, for a part on `side`. A
    /// part on the bottom swaps front and back, and the inner layers too
    /// (inner 1 becomes the one just above the bottom), as KiCad flips them.
    public func copperLayers(side: BoardSide, stackup: Stackup) -> Set<CopperLayer> {
        let count = stackup.copperLayerCount
        guard count > 0 else { return [] }
        let top = CopperLayer.top, bottom = CopperLayer.bottom(of: stackup)
        var result: Set<CopperLayer> = []
        if layers.front { result.insert(side == .top ? top : bottom) }
        if layers.back { result.insert(side == .top ? bottom : top) }
        let innerCount = max(count - 2, 0)
        let numbers = layers.allInner ? Array(stride(from: 1, through: innerCount, by: 1)) : layers.inner.filter { $0 >= 1 && $0 <= innerCount }
        for number in numbers {
            result.insert(CopperLayer(index: side == .top ? number : count - 1 - number))
        }
        return result
    }

    private enum CodingKeys: String, CodingKey {
        case name, outline, layers, rules, antenna
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if !name.isEmpty { try container.encode(name, forKey: .name) }
        try container.encode(outline, forKey: .outline)
        try container.encode(layers, forKey: .layers)
        // Sorted, so the same area always encodes the same.
        try container.encode(rules.sorted(), forKey: .rules)
        if antenna { try container.encode(true, forKey: .antenna) }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        outline = try container.decode([Point].self, forKey: .outline)
        layers = try container.decodeIfPresent(Layers.self, forKey: .layers) ?? .all
        // Rules a newer version adds are skipped, not an error.
        let names = try container.decodeIfPresent([String].self, forKey: .rules) ?? []
        rules = Set(names.compactMap(Rule.init(rawValue:)))
        antenna = try container.decodeIfPresent(Bool.self, forKey: .antenna) ?? false
    }
}

/// A footprint's keep-out area as it lies on the board.
public struct PlacedKeepout: Hashable, Sendable {
    public var part: ID<Part>
    /// The part's reference designator, e.g. "U1".
    public var reference: String
    public var keepout: Keepout
    /// The outline in board coordinates.
    public var outline: Contour
    /// The copper layers it covers on this board.
    public var layers: Set<CopperLayer>
    /// The side the part is on: parts on this side (or both, when the area
    /// covers both outer layers) keep their bodies out of it.
    public var side: BoardSide

    /// Whether a part body on `side` is kept out (the area forbids parts
    /// and covers that side's outer layer).
    public func forbidsParts(on side: BoardSide, stackup: Stackup) -> Bool {
        guard keepout.forbids(.footprints) else { return false }
        return layers.contains(side == .top ? .top : .bottom(of: stackup))
    }

    /// What the area is called in messages: "U1's antenna keep-out", or
    /// "U1's keep-out area".
    public var title: String {
        keepout.isAntenna ? "\(reference)'s antenna keep-out" : "\(reference)'s keep-out area"
    }
}

extension Footprint {
    /// Whether the footprint has an antenna keep-out that keeps parts out,
    /// as RF modules with a PCB antenna have: such a part goes at the board
    /// edge, its antenna area toward the edge. (A Raspberry Pi Pico's
    /// antenna area allows parts, and its USB end needs the edge too, so it
    /// isn't pushed there.)
    public var hasAntennaKeepout: Bool {
        keepouts.contains { $0.isAntenna && $0.forbids(.footprints) }
    }

    /// The room the part claims: its outline's bounds, with its keep-out
    /// areas.
    public var claimedBounds: Rect {
        keepouts.reduce(outline.bounds) { bounds, keepout in
            Rect.bounding(keepout.outline).map(bounds.union) ?? bounds
        }
    }
}

extension Design {
    /// Every footprint keep-out area on the board, in part order. Areas that
    /// cover none of the board's copper layers and forbid no parts are left
    /// out.
    public func placedKeepouts() -> [PlacedKeepout] {
        var result: [PlacedKeepout] = []
        for part in parts {
            guard let footprint = footprint(of: part), !footprint.keepouts.isEmpty else { continue }
            for keepout in footprint.keepouts where keepout.outline.count >= 3 && !keepout.rules.isEmpty {
                let layers = keepout.copperLayers(side: part.placement.side, stackup: board.stackup)
                guard !layers.isEmpty else { continue }
                result.append(PlacedKeepout(
                    part: part.id,
                    reference: part.reference,
                    keepout: keepout,
                    outline: keepout.contour(placedBy: part.placement),
                    layers: layers,
                    side: part.placement.side
                ))
            }
        }
        return result
    }
}
