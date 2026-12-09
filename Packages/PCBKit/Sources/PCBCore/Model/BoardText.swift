/// Text printed on the board's silkscreen: a pin name by a connector, a "+"
/// at a battery input, a note such as "LOW VOLTAGE ONLY".
///
/// The text is drawn with the stroke font, centered on `position`: on its
/// ink from left to right and on its capitals from bottom to top. Text on
/// the bottom is mirrored, so it reads correctly when the board is turned
/// over.
public struct BoardText: Identifiable, Hashable, Sendable {
    public var id: PCBCore.ID<BoardText>
    public var text: String
    public var position: Point
    /// Counter-clockwise as seen from the top, as for parts.
    public var rotation: Angle
    public var side: BoardSide
    /// The height of capitals and digits.
    public var height: Length
    /// The width of the pen that draws the strokes.
    public var strokeWidth: Length
    /// Locked text can't be moved, changed or deleted.
    public var locked: Bool
    public var origin: Origin
    /// The pin a connector label names. Labels made for pins are placed
    /// again when their part moves and go when it's deleted.
    public var pin: PinReference?

    /// About the smallest text fabs print legibly.
    public static let defaultHeight = Length.mm(1)
    public static let defaultStrokeWidth = Length.mm(0.15)
    /// The tallest text the editor accepts.
    public static let largestHeight = Length.mm(20)

    public init(
        id: PCBCore.ID<BoardText> = PCBCore.ID(),
        text: String,
        position: Point,
        rotation: Angle = .zero,
        side: BoardSide = .top,
        height: Length = BoardText.defaultHeight,
        strokeWidth: Length = BoardText.defaultStrokeWidth,
        locked: Bool = false,
        origin: Origin = .user,
        pin: PinReference? = nil
    ) {
        self.id = id
        self.text = text
        self.position = position
        self.rotation = rotation
        self.side = side
        self.height = height
        self.strokeWidth = strokeWidth
        self.locked = locked
        self.origin = origin
        self.pin = pin
    }

    /// The pen width that suits text of `height`: 15% of it, and never
    /// thinner than fabs print.
    public static func strokeWidth(forHeight height: Length) -> Length {
        max(defaultStrokeWidth, height * 0.15)
    }
}

extension BoardText: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, text, position, rotation, side, height, strokeWidth, locked, origin, pin
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(PCBCore.ID<BoardText>.self, forKey: .id)
        text = try container.decode(String.self, forKey: .text)
        position = try container.decode(Point.self, forKey: .position)
        rotation = try container.decodeIfPresent(Angle.self, forKey: .rotation) ?? .zero
        side = try container.decodeIfPresent(BoardSide.self, forKey: .side) ?? .top
        height = try container.decodeIfPresent(Length.self, forKey: .height) ?? Self.defaultHeight
        strokeWidth = try container.decodeIfPresent(Length.self, forKey: .strokeWidth) ?? Self.defaultStrokeWidth
        locked = try container.decodeIfPresent(Bool.self, forKey: .locked) ?? false
        origin = try container.decodeIfPresent(Origin.self, forKey: .origin) ?? .user
        pin = try container.decodeIfPresent(PinReference.self, forKey: .pin)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(text, forKey: .text)
        try container.encode(position, forKey: .position)
        try container.encode(rotation, forKey: .rotation)
        try container.encode(side, forKey: .side)
        try container.encode(height, forKey: .height)
        try container.encode(strokeWidth, forKey: .strokeWidth)
        try container.encode(locked, forKey: .locked)
        try container.encode(origin, forKey: .origin)
        try container.encodeIfPresent(pin, forKey: .pin)
    }
}

extension BoardText {
    /// How the text lies on the board, as a footprint is placed: mirrored on
    /// the bottom, turned, then moved to `position`.
    public var placement: Placement {
        Placement(position: position, rotation: rotation, side: side)
    }

    /// The strokes in the text's own frame, unmirrored and unturned, with
    /// the text's middle at the origin.
    public var localStrokes: [[Point]] {
        let lines = StrokeFont.polylines(text)
        let xs = lines.flatMap { $0.map(\.x) }
        guard let minX = xs.min(), let maxX = xs.max() else { return [] }
        let scale = Double(height.nanometers) / Double(StrokeFont.capHeight)
        // The ink's middle from left to right, the capitals' from bottom to
        // top, so descenders don't push the text off center.
        let centerX = Double(minX + maxX) / 2
        let centerY = Double(StrokeFont.capHeight) / 2
        return lines.map { line in
            line.map { vertex in
                Point(
                    x: .nm(Int64(((Double(vertex.x) - centerX) * scale).rounded())),
                    y: .nm(Int64(((Double(vertex.y) - centerY) * scale).rounded()))
                )
            }
        }
    }

    /// The strokes in board coordinates, each a polyline drawn with a round
    /// pen `strokeWidth` wide.
    public var strokes: [[Point]] {
        let placement = placement
        return localStrokes.map { $0.map(placement.apply(to:)) }
    }

    /// The ink's extent in the text's own frame, the pen's width included.
    /// Nil for text with nothing to print.
    public var localBounds: Rect? {
        guard let ink = Rect.bounding(localStrokes.joined()) else { return nil }
        let pen = strokeWidth / 2
        return Rect(Point(x: ink.min.x - pen, y: ink.min.y - pen), Point(x: ink.max.x + pen, y: ink.max.y + pen))
    }

    /// The area the printed text covers on the board: its ink's rectangle,
    /// turned with the text. A point at `position` when there's no ink.
    public var outline: Contour {
        guard let local = localBounds else { return .polygon([position, position, position]) }
        let corners = [local.min, Point(x: local.max.x, y: local.min.y), local.max, Point(x: local.min.x, y: local.max.y)]
        return .polygon(corners.map(placement.apply(to:)))
    }

    /// The outline's bounding box in board coordinates.
    public var bounds: Rect {
        outline.bounds
    }

    /// The text as it's printed: one line, without surrounding spaces.
    public static func cleaned(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }
}
