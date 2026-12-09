import PCBCore

/// The parts of a DXF file that matter for a board outline.
///
/// Coordinates stay in drawing units as plain `Double`s: until the unit is
/// known (and the user may override it) they can't become `Length`s.
public struct DXFDocument: Hashable, Sendable {
    /// `$ACADVER`, e.g. "AC1009" for R12 or "AC1032" for R2018.
    public var version: String?
    /// `$INSUNITS`, or `.unitless` when the header doesn't say.
    public var unit: DXFUnit
    /// An `$INSUNITS` code this reader doesn't know. `unit` is `.unitless` then.
    public var unknownUnitCode: Int?
    /// Geometric entities of the ENTITIES section, in file order. Entities
    /// inside block definitions aren't included.
    public var entities: [DXFEntity]
    /// Entities the reader saw but skipped, by type, e.g. ["MESH": 2].
    /// Annotation (TEXT, DIMENSION, …) isn't counted.
    public var skippedEntities: [String: Int]

    public init(
        version: String? = nil,
        unit: DXFUnit = .unitless,
        unknownUnitCode: Int? = nil,
        entities: [DXFEntity] = [],
        skippedEntities: [String: Int] = [:]
    ) {
        self.version = version
        self.unit = unit
        self.unknownUnitCode = unknownUnitCode
        self.entities = entities
        self.skippedEntities = skippedEntities
    }

    /// Names of the layers that hold entities, sorted, for a layer picker.
    public var layers: [String] {
        Set(entities.map(\.layer)).sorted(by: naturalOrder)
    }

    /// How many block references (INSERT) the drawing has. Their geometry
    /// isn't imported.
    public var blockReferenceCount: Int {
        entities.count { if case .insert = $0.kind { true } else { false } }
    }
}

/// A point or direction in drawing units.
public struct DXFVector: Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var z: Double

    public init(_ x: Double, _ y: Double, _ z: Double = 0) {
        self.x = x
        self.y = y
        self.z = z
    }

    /// The default extrusion direction: the entity lies in the XY plane,
    /// seen from above.
    public static let up = DXFVector(0, 0, 1)
}

public struct DXFEntity: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case line(start: DXFVector, end: DXFVector)
        /// Angles in degrees, counter-clockwise around `extrusion`. The center
        /// is in the entity's object coordinate system (see `extrusion`).
        case arc(center: DXFVector, radius: Double, startAngle: Double, endAngle: Double, extrusion: DXFVector)
        case circle(center: DXFVector, radius: Double, extrusion: DXFVector)
        /// LWPOLYLINE, or a 2D/3D POLYLINE with its VERTEX entities.
        case polyline(DXFPolyline)
        case spline(DXFSpline)
        case ellipse(DXFEllipse)
        /// A block reference.
        case insert(blockName: String)
    }

    public var layer: String
    public var kind: Kind

    public init(layer: String = "0", kind: Kind) {
        self.layer = layer
        self.kind = kind
    }
}

/// A chain of straight and arc segments.
public struct DXFPolyline: Hashable, Sendable {
    public struct Vertex: Hashable, Sendable {
        public var point: DXFVector
        /// Tangent of a quarter of the arc's included angle for the segment
        /// that starts at this vertex: 0 is straight, 1 a counter-clockwise
        /// half circle, negative clockwise.
        public var bulge: Double

        public init(_ point: DXFVector, bulge: Double = 0) {
            self.point = point
            self.bulge = bulge
        }
    }

    public var vertices: [Vertex]
    /// Whether a segment runs from the last vertex back to the first.
    public var isClosed: Bool
    /// Vertices are in the object coordinate system of this direction.
    public var extrusion: DXFVector

    public init(vertices: [Vertex], isClosed: Bool, extrusion: DXFVector = .up) {
        self.vertices = vertices
        self.isClosed = isClosed
        self.extrusion = extrusion
    }
}

/// A B-spline or NURBS curve, in world coordinates.
public struct DXFSpline: Hashable, Sendable {
    public var degree: Int
    public var knots: [Double]
    public var controlPoints: [DXFVector]
    /// One per control point when the spline is rational, otherwise empty.
    public var weights: [Double]
    /// Points the curve passes through. Some tools write only these.
    public var fitPoints: [DXFVector]
    public var isClosed: Bool

    public init(
        degree: Int,
        knots: [Double] = [],
        controlPoints: [DXFVector] = [],
        weights: [Double] = [],
        fitPoints: [DXFVector] = [],
        isClosed: Bool = false
    ) {
        self.degree = degree
        self.knots = knots
        self.controlPoints = controlPoints
        self.weights = weights
        self.fitPoints = fitPoints
        self.isClosed = isClosed
    }
}

/// An ellipse or elliptical arc, in world coordinates.
public struct DXFEllipse: Hashable, Sendable {
    public var center: DXFVector
    /// End of the major axis, relative to `center`.
    public var majorAxis: DXFVector
    /// Minor axis length divided by major axis length.
    public var ratio: Double
    /// Parameters in radians, counter-clockwise around `extrusion`. 0 and 2π
    /// make a full ellipse.
    public var startParameter: Double
    public var endParameter: Double
    public var extrusion: DXFVector

    public init(
        center: DXFVector,
        majorAxis: DXFVector,
        ratio: Double,
        startParameter: Double = 0,
        endParameter: Double = 2 * .pi,
        extrusion: DXFVector = .up
    ) {
        self.center = center
        self.majorAxis = majorAxis
        self.ratio = ratio
        self.startParameter = startParameter
        self.endParameter = endParameter
        self.extrusion = extrusion
    }
}
