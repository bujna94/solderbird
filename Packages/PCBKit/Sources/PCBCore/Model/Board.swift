/// The bare board: its shape, holes, layer stackup and manufacturing rules.
public struct Board: Hashable, Sendable, Codable {
    public enum Outline: Hashable, Sendable, Codable {
        /// A rectangle with its lower-left corner at the origin.
        case rectangle(width: Length, height: Length, cornerRadius: Length)
        /// Any other shape, e.g. imported from DXF.
        case custom(Contour)

        public var contour: Contour {
            switch self {
            case .rectangle(let width, let height, let cornerRadius):
                .rectangle(Rect(origin: .zero, width: width, height: height), cornerRadius: cornerRadius)
            case .custom(let contour):
                contour
            }
        }
    }

    public var outline: Outline
    /// Holes cut through the board inside the outline.
    public var cutouts: [Contour]
    public var holes: [MountingHole]
    public var stackup: Stackup
    public var rules: DesignRules
    /// The manufacturer profile the board is checked against, e.g.
    /// "jlcpcb-2layer", or nil for the board's own rules only.
    public var fabProfileID: String?
    /// The solder mask color chosen; nil is green. Stored as an optional so
    /// boards saved before there was a choice still open (and stay green).
    /// New boards start black: every board house makes it at the standard
    /// price. Pink, Solderbird's color, is the premium option.
    public var solderMaskColor: SolderMask?

    public var solderMask: SolderMask {
        solderMaskColor ?? .green
    }

    public init(
        outline: Outline,
        cutouts: [Contour] = [],
        holes: [MountingHole] = [],
        stackup: Stackup = .twoLayer,
        rules: DesignRules = .standard
    ) {
        self.outline = outline
        self.cutouts = cutouts
        self.holes = holes
        self.stackup = stackup
        self.rules = rules
        solderMaskColor = .black
    }

    /// The longest side a board may have.
    public static let largestSide = Length.mm(2000)

    /// A corner radius that suits a board this size: 5% of the shorter side,
    /// 1 to 5 mm, to the half millimeter.
    public static func suggestedCornerRadius(width: Length, height: Length) -> Length {
        let shorter = min(width, height).millimeters
        return .mm((min(max(shorter * 0.05, 1), 5) * 2).rounded() / 2)
    }

    /// A rectangular outline at a new size. A corner radius left at the
    /// suggested value for the old size moves to the one for the new size;
    /// one the user chose stays. Nil for an imported outline.
    public func resizedRectangle(width newWidth: Length? = nil, height newHeight: Length? = nil) -> Outline? {
        guard case .rectangle(let width, let height, let radius) = outline else { return nil }
        let (w, h) = (newWidth ?? width, newHeight ?? height)
        let follows = radius == Self.suggestedCornerRadius(width: width, height: height)
        return .rectangle(width: w, height: h, cornerRadius: follows ? Self.suggestedCornerRadius(width: w, height: h) : radius)
    }

    public static func rectangular(width: Length, height: Length, cornerRadius: Length = .zero) -> Board {
        Board(outline: .rectangle(width: width, height: height, cornerRadius: cornerRadius))
    }

    public var bounds: Rect {
        outline.contour.bounds
    }

    /// Centers for four holes, each `inset` from the two nearest edges of the
    /// board's bounding box, counter-clockwise from the lower-left corner.
    public func cornerHolePositions(inset: Length) -> [Point] {
        let bounds = bounds
        return [
            Point(x: bounds.min.x + inset, y: bounds.min.y + inset),
            Point(x: bounds.max.x - inset, y: bounds.min.y + inset),
            Point(x: bounds.max.x - inset, y: bounds.max.y - inset),
            Point(x: bounds.min.x + inset, y: bounds.max.y - inset),
        ]
    }
}

/// Solder mask colors, as PCBWay offers them.
public enum SolderMask: String, CaseIterable, Hashable, Sendable, Codable {
    // In the order the pickers show them: black, the default, first; pink,
    // the premium color, last.
    case black, matteBlack, green, matteGreen, red, blue, yellow, purple, white, pink

    /// The name PCBWay's order page uses.
    public var title: String {
        switch self {
        case .pink: "Pink"
        case .green: "Green"
        case .red: "Red"
        case .yellow: "Yellow"
        case .blue: "Blue"
        case .white: "White"
        case .black: "Black"
        case .purple: "Purple"
        case .matteBlack: "Matt Black"
        case .matteGreen: "Matt Green"
        }
    }

    /// The color as seen on a finished board, in sRGB.
    public var red: Double { rgb.0 }
    public var green: Double { rgb.1 }
    public var blue: Double { rgb.2 }

    private var rgb: (Double, Double, Double) {
        switch self {
        case .pink: (0.86, 0.20, 0.47)
        case .green: (0.10, 0.36, 0.20)
        case .red: (0.62, 0.10, 0.10)
        case .yellow: (0.86, 0.72, 0.14)
        case .blue: (0.07, 0.22, 0.55)
        case .white: (0.93, 0.93, 0.91)
        case .black: (0.07, 0.07, 0.08)
        case .purple: (0.32, 0.13, 0.45)
        case .matteBlack: (0.11, 0.11, 0.11)
        case .matteGreen: (0.13, 0.30, 0.19)
        }
    }

    public var isMatte: Bool { self == .matteBlack || self == .matteGreen }

    /// Only on PCBWay's Advanced PCB order page, which costs more and takes
    /// longer; JLCPCB doesn't make it at all.
    public var isPCBWayAdvanced: Bool { self == .pink }

    /// A note for the color picker: where the color can be ordered.
    public var availability: String? {
        isPCBWayAdvanced ? "Premium: only on PCBWay's Advanced PCB order, which costs more and takes longer. Ordering saves the files for you to upload there. JLCPCB doesn't make it." : nil
    }

    /// Fabs print black silkscreen on white mask and white on the rest.
    public var hasBlackSilkscreen: Bool { self == .white }
}

public struct MountingHole: Identifiable, Hashable, Sendable, Codable {
    public var id: PCBCore.ID<MountingHole>
    public var position: Point
    /// Finished hole diameter.
    public var diameter: Length
    public var plated: Bool
    /// Diameter of the area around the hole kept clear of parts and copper,
    /// e.g. for a screw head or washer.
    public var keepoutDiameter: Length

    /// Creates a hole. The keepout defaults to twice the hole diameter, which
    /// clears a standard screw head.
    public init(
        id: PCBCore.ID<MountingHole> = PCBCore.ID(),
        position: Point,
        diameter: Length,
        plated: Bool = false,
        keepoutDiameter: Length? = nil
    ) {
        self.id = id
        self.position = position
        self.diameter = diameter
        self.plated = plated
        self.keepoutDiameter = keepoutDiameter ?? diameter * 2
    }

    /// The width of the copper ring a plated hole gets around it on every
    /// layer. The ring has no net.
    public static let platedRing = Length.mm(0.5)

    /// How far all other copper stays from the hole's wall: outside the
    /// keepout, an edge clearance from an unplated hole (it's a board edge),
    /// and a clearance from a plated hole's ring, whose plating would
    /// otherwise join whatever touches it on any layer.
    public func copperClearance(_ rules: DesignRules) -> Length {
        let keepout = (keepoutDiameter - diameter) / 2
        let ring = plated ? Self.platedRing + rules.minClearance : .zero
        return max(keepout, rules.edgeClearance, ring)
    }
}

public struct Stackup: Hashable, Sendable, Codable {
    public var copperLayerCount: Int
    public var thickness: Length

    public init(copperLayerCount: Int, thickness: Length = .mm(1.6)) {
        self.copperLayerCount = copperLayerCount
        self.thickness = thickness
    }

    public static let twoLayer = Stackup(copperLayerCount: 2)
    public static let fourLayer = Stackup(copperLayerCount: 4)

    public static let supportedLayerCounts = [2, 4, 6]
}

/// Minimum sizes and spacings the design must respect.
public struct DesignRules: Hashable, Sendable, Codable {
    public var minTrackWidth: Length
    public var minClearance: Length
    public var minViaDrill: Length
    public var minViaDiameter: Length
    /// Minimum distance from copper and holes to the board edge.
    public var edgeClearance: Length

    public init(minTrackWidth: Length, minClearance: Length, minViaDrill: Length, minViaDiameter: Length, edgeClearance: Length) {
        self.minTrackWidth = minTrackWidth
        self.minClearance = minClearance
        self.minViaDrill = minViaDrill
        self.minViaDiameter = minViaDiameter
        self.edgeClearance = edgeClearance
    }

    /// Conservative values that common low-cost fabs build without surcharge.
    /// Fab-specific presets replace these in Phase 2.
    public static let standard = DesignRules(
        minTrackWidth: .mm(0.15),
        minClearance: .mm(0.15),
        minViaDrill: .mm(0.3),
        minViaDiameter: .mm(0.6),
        edgeClearance: .mm(0.5)
    )
}
