import PCBCore

/// One design rule broken at one place.
public struct DRCViolation: Hashable, Sendable {
    /// Ordered roughly by how badly they break the board; reports sort by it.
    public enum Kind: String, CaseIterable, Comparable, Sendable {
        /// Copper of different nets touches.
        case short
        /// Copper of different nets is closer than the minimum clearance.
        case clearance
        /// A net's pads aren't all connected by copper.
        case unrouted
        case trackWidth
        case viaDrill
        case viaDiameter
        case annularRing
        /// Copper too close to the board outline or a cutout.
        case copperToEdge
        /// A hole too close to the board outline or a cutout.
        case holeToEdge
        case holeToHole
        case holeTooSmall
        case holeTooLarge
        /// Copper inside a mounting hole's keepout.
        case keepout
        /// Copper, a pour or a part inside a footprint's keep-out area, such
        /// as an RF module's antenna area.
        case keepoutArea
        /// The layer count or board thickness isn't offered by the fab.
        case stackup

        public static func < (lhs: Kind, rhs: Kind) -> Bool {
            allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
        }
    }

    public var kind: Kind
    public var message: String
    public var parts: [ID<Part>]
    /// The specific pads involved, when any are.
    public var pins: [PinReference]
    public var tracks: [ID<Track>]
    public var vias: [ID<Via>]
    public var holes: [ID<MountingHole>]
    public var nets: [ID<Net>]
    /// Where to show the problem: the middle of the gap for spacing problems.
    public var location: Point
    /// The copper layer, when the problem is on exactly one.
    public var layer: CopperLayer?
    public var measured: Length?
    public var required: Length?
    /// For `unrouted`: how many connections are still missing.
    public var missingConnections: Int?

    public init(
        kind: Kind,
        message: String,
        parts: [ID<Part>] = [],
        pins: [PinReference] = [],
        tracks: [ID<Track>] = [],
        vias: [ID<Via>] = [],
        holes: [ID<MountingHole>] = [],
        nets: [ID<Net>] = [],
        location: Point,
        layer: CopperLayer? = nil,
        measured: Length? = nil,
        required: Length? = nil,
        missingConnections: Int? = nil
    ) {
        self.kind = kind
        self.message = message
        self.parts = parts
        self.pins = pins
        self.tracks = tracks
        self.vias = vias
        self.holes = holes
        self.nets = nets
        self.location = location
        self.layer = layer
        self.measured = measured
        self.required = required
        self.missingConnections = missingConnections
    }
}

/// The result of a design rule check.
public struct DRCReport: Hashable, Sendable {
    /// Sorted by kind, then location, so repeated checks list the same problems
    /// in the same order.
    public var violations: [DRCViolation]

    public init(violations: [DRCViolation]) {
        self.violations = violations
    }

    public var isClean: Bool { violations.isEmpty }

    public var counts: [DRCViolation.Kind: Int] {
        violations.reduce(into: [:]) { $0[$1.kind, default: 0] += 1 }
    }

    public func violations(of kind: DRCViolation.Kind) -> [DRCViolation] {
        violations.filter { $0.kind == kind }
    }
}

/// A straight "airwire" between two pads of a net that copper doesn't connect
/// yet.
public struct RatsnestLine: Hashable, Sendable {
    public var net: ID<Net>
    public var from: PinReference
    public var to: PinReference
    public var start: Point
    public var end: Point

    public init(net: ID<Net>, from: PinReference, to: PinReference, start: Point, end: Point) {
        self.net = net
        self.from = from
        self.to = to
        self.start = start
        self.end = end
    }

    public var length: Length { start.distance(to: end) }
}
