/// The copper pads and markings of a package, in footprint coordinates: origin
/// at the footprint's anchor, Y up, as seen from the top with the part on the
/// top side. `Placement` maps these to board coordinates.
public struct Footprint: Identifiable, Hashable, Sendable, Codable {
    /// Library-qualified name, e.g. "Resistor_SMD:R_0603_1608Metric".
    public var id: String
    public var summary: String
    public var pads: [Pad]
    public var graphics: [FootprintGraphic]
    /// The area the part needs, including clearance. Parts whose courtyards
    /// overlap collide.
    public var courtyard: Contour?
    /// Height of the tallest point above the board, used for 3D collision
    /// checks and keepouts.
    public var height: Length
    public var model: ModelReference?
    /// Areas other things must stay out of, such as the copper-free area
    /// under an RF module's antenna.
    public var keepouts: [Keepout]

    public init(
        id: String,
        summary: String = "",
        pads: [Pad] = [],
        graphics: [FootprintGraphic] = [],
        courtyard: Contour? = nil,
        height: Length = .zero,
        model: ModelReference? = nil,
        keepouts: [Keepout] = []
    ) {
        self.id = id
        self.summary = summary
        self.pads = pads
        self.graphics = graphics
        self.courtyard = courtyard
        self.height = height
        self.model = model
        self.keepouts = keepouts
    }

    private enum CodingKeys: String, CodingKey {
        case id, summary, pads, graphics, courtyard, height, model, keepouts
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(summary, forKey: .summary)
        try container.encode(pads, forKey: .pads)
        try container.encode(graphics, forKey: .graphics)
        try container.encodeIfPresent(courtyard, forKey: .courtyard)
        try container.encode(height, forKey: .height)
        try container.encodeIfPresent(model, forKey: .model)
        // Written only when there are some, so other footprints encode as
        // they always have.
        if !keepouts.isEmpty {
            try container.encode(keepouts, forKey: .keepouts)
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        summary = try container.decode(String.self, forKey: .summary)
        pads = try container.decode([Pad].self, forKey: .pads)
        graphics = try container.decode([FootprintGraphic].self, forKey: .graphics)
        courtyard = try container.decodeIfPresent(Contour.self, forKey: .courtyard)
        height = try container.decode(Length.self, forKey: .height)
        model = try container.decodeIfPresent(ModelReference.self, forKey: .model)
        // Added later; older designs and libraries have none.
        keepouts = try container.decodeIfPresent([Keepout].self, forKey: .keepouts) ?? []
    }

    /// The courtyard, or the pads' bounding box when there isn't one.
    public var outline: Contour {
        if let courtyard { return courtyard }
        // Each pad as it lies, turned pads included.
        let corners = pads.flatMap { pad in
            let bounds = pad.contour.bounds
            return [bounds.min, bounds.max]
        }
        let bounds = Rect.bounding(corners) ?? Rect(.zero, .zero)
        return .rectangle(bounds)
    }
}

public struct Size: Hashable, Sendable, Codable {
    public var width: Length
    public var height: Length

    public init(width: Length, height: Length) {
        self.width = width
        self.height = height
    }

    public static func mm(_ width: Double, _ height: Double) -> Size {
        Size(width: .mm(width), height: .mm(height))
    }
}

public struct Pad: Hashable, Sendable, Codable {
    public enum Kind: String, Hashable, Sendable, Codable {
        /// Surface-mount copper on one side.
        case smd
        /// Plated through-hole.
        case throughHole
        /// Unplated hole, e.g. a locating peg.
        case mechanical
        /// A solder paste opening with no copper of its own, e.g. the
        /// windowed paste on a QFN's exposed pad. Only the paste layer uses it.
        case paste

        /// Whether the pad is copper (and so is connected, checked and routed).
        public var hasCopper: Bool {
            self == .smd || self == .throughHole
        }
    }

    public enum Shape: Hashable, Sendable, Codable {
        case circle
        case rectangle
        /// Rectangle with corners rounded by `ratio` × the shorter side (0…0.5).
        case roundedRectangle(ratio: Double)
        /// Stadium: a rectangle with fully rounded short ends.
        case oval
        /// Any outline, as KiCad's custom and trapezoid pads: a simple
        /// polygon (no holes, either direction) in the pad's own frame, around
        /// `Pad.position` and before `Pad.rotation`. The pad's position is its
        /// anchor, where tracks connect, and always lies inside the outline;
        /// `Pad.size` is the outline's bounding box.
        case polygon(points: [Point])
    }

    public struct Drill: Hashable, Sendable, Codable {
        /// Round holes have equal width and height; slots don't.
        public var size: Size
        /// Where the hole sits relative to the pad's copper center, in the
        /// pad's own frame (before `Pad.rotation` is applied).
        public var offset: Point

        public init(size: Size, offset: Point = .zero) {
            self.size = size
            self.offset = offset
        }

        public static func round(_ diameter: Length) -> Drill {
            Drill(size: Size(width: diameter, height: diameter))
        }
    }

    /// Pin number or name, e.g. "1" or "A5". Empty for mechanical pads.
    public var number: String
    public var kind: Kind
    public var shape: Shape
    public var position: Point
    public var rotation: Angle
    public var size: Size
    public var drill: Drill?
    /// The side an SMD pad is on, as defined in the footprint (before the part
    /// is flipped). Ignored for through-hole and mechanical pads.
    public var side: BoardSide
    /// Whether solder paste is printed on the pad. Exposed pads often have
    /// none of their own; separate `.paste` pads window it instead.
    public var paste: Bool
    /// Whether other nets keep their clearance from the convex hull of the
    /// copper rather than its outline (KiCad's `(clearance convexhull)` on a
    /// custom pad). Only matters for polygon pads.
    public var convexClearance: Bool

    public init(
        number: String,
        kind: Kind,
        shape: Shape,
        position: Point,
        rotation: Angle = .zero,
        size: Size,
        drill: Drill? = nil,
        side: BoardSide = .top,
        paste: Bool? = nil,
        convexClearance: Bool = false
    ) {
        self.number = number
        self.kind = kind
        self.shape = shape
        self.position = position
        self.rotation = rotation
        self.size = size
        self.drill = drill
        self.side = side
        self.paste = paste ?? (kind == .smd || kind == .paste)
        self.convexClearance = convexClearance
    }

    private enum CodingKeys: String, CodingKey {
        case number, kind, shape, position, rotation, size, drill, side, paste, convexClearance
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(number, forKey: .number)
        try container.encode(kind, forKey: .kind)
        try container.encode(shape, forKey: .shape)
        try container.encode(position, forKey: .position)
        try container.encode(rotation, forKey: .rotation)
        try container.encode(size, forKey: .size)
        try container.encodeIfPresent(drill, forKey: .drill)
        try container.encode(side, forKey: .side)
        try container.encode(paste, forKey: .paste)
        // Written only when set, so pads without it encode as they always have.
        if convexClearance {
            try container.encode(true, forKey: .convexClearance)
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        number = try container.decode(String.self, forKey: .number)
        kind = try container.decode(Kind.self, forKey: .kind)
        shape = try container.decode(Shape.self, forKey: .shape)
        position = try container.decode(Point.self, forKey: .position)
        rotation = try container.decode(Angle.self, forKey: .rotation)
        size = try container.decode(Size.self, forKey: .size)
        drill = try container.decodeIfPresent(Drill.self, forKey: .drill)
        side = try container.decode(BoardSide.self, forKey: .side)
        // Added after the first library; SMD pads used to always get paste.
        paste = try container.decodeIfPresent(Bool.self, forKey: .paste) ?? (kind == .smd || kind == .paste)
        convexClearance = try container.decodeIfPresent(Bool.self, forKey: .convexClearance) ?? false
    }

    /// The hole's center in footprint coordinates, if the pad has one.
    public var drillCenter: Point? {
        drill.map { position + Placement(rotation: rotation).apply(to: $0.offset) }
    }

    /// The pad's copper outline in footprint coordinates.
    public var contour: Contour {
        let half = Point(x: size.width / 2, y: size.height / 2)
        let local: Contour
        switch shape {
        case .circle:
            local = .circle(center: .zero, radius: min(size.width, size.height) / 2)
        case .rectangle:
            local = .rectangle(Rect(.zero - half, half))
        case .roundedRectangle(let ratio):
            local = .rectangle(Rect(.zero - half, half), cornerRadius: min(size.width, size.height) * ratio)
        case .oval:
            local = .rectangle(Rect(.zero - half, half), cornerRadius: min(size.width, size.height) / 2)
        case .polygon(let points):
            local = .polygon(points)
        }
        return local.transformed(by: Placement(position: position, rotation: rotation))
    }

    /// The outline other nets keep their clearance from, in footprint
    /// coordinates: the copper's convex hull when `convexClearance` is set,
    /// otherwise the copper itself.
    public var clearanceContour: Contour {
        convexClearance ? contour.convexHull : contour
    }

    /// The polygon's points when the pad is a polygon pad.
    public var polygonPoints: [Point]? {
        if case .polygon(let points) = shape { points } else { nil }
    }
}

/// A non-copper marking that belongs to a footprint.
public struct FootprintGraphic: Hashable, Sendable, Codable {
    public enum Layer: String, Hashable, Sendable, Codable {
        /// Printed on the board.
        case silkscreen
        /// The component body outline, for assembly drawings.
        case fabrication
        case courtyard
    }

    public enum Shape: Hashable, Sendable, Codable {
        case line(from: Point, to: Point)
        case arc(center: Point, from: Point, to: Point, clockwise: Bool)
        case circle(center: Point, radius: Length)
        case polygon([Point])
    }

    public var layer: Layer
    public var side: BoardSide
    public var shape: Shape
    public var strokeWidth: Length
    public var filled: Bool

    public init(layer: Layer, side: BoardSide = .top, shape: Shape, strokeWidth: Length, filled: Bool = false) {
        self.layer = layer
        self.side = side
        self.shape = shape
        self.strokeWidth = strokeWidth
        self.filled = filled
    }
}

/// A 3D model and how it sits relative to the footprint.
public struct ModelReference: Hashable, Sendable, Codable {
    /// Name of a mesh asset in the library, e.g. "R_0603_1608Metric".
    public var name: String
    /// Offset in millimeters along x, y and z (z up from the board surface).
    public var offset: [Double]
    /// Rotation in degrees about x, y and z.
    public var rotation: [Double]
    public var scale: [Double]

    public init(name: String, offset: [Double] = [0, 0, 0], rotation: [Double] = [0, 0, 0], scale: [Double] = [1, 1, 1]) {
        self.name = name
        self.offset = offset
        self.rotation = rotation
        self.scale = scale
    }
}

extension Contour {
    /// The contour with every point mapped through `placement`. Arcs stay arcs:
    /// their direction flips when the placement mirrors (bottom side).
    public func transformed(by placement: Placement) -> Contour {
        let mirrors = placement.side == .bottom
        return Contour(
            start: placement.apply(to: start),
            segments: segments.map { segment in
                switch segment {
                case .line(let end):
                    .line(to: placement.apply(to: end))
                case .arc(let center, let end, let clockwise):
                    .arc(center: placement.apply(to: center), to: placement.apply(to: end), clockwise: clockwise != mirrors)
                }
            }
        )
    }
}

extension Footprint {
    /// Just copper on the board, with nothing standing on it: a test point,
    /// wire pads, a mounting hole. Text beside its pads isn't hidden.
    public var isBareCopper: Bool {
        height == .zero && ["TestPoint:", "Connector_Wire:", "MountingHole:"].contains { id.hasPrefix($0) }
    }
}
