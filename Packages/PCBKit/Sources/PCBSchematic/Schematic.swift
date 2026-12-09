import PCBCore

/// The schematic view of a design: sheets of placed symbols, wires and labels.
///
/// The schematic doesn't own any connectivity. Parts and nets live in the
/// `Design`; the schematic only says where each part's symbol is drawn and how
/// its pins are shown to be connected, so the board and the schematic can never
/// disagree about what is connected to what. `SchematicGenerator` builds it
/// from the design, and edits made by hand (`PlacedSymbol.userPlaced`) survive
/// regeneration.
///
/// Sheet coordinates are millimeters as `Length`, origin at the sheet's
/// lower-left corner, Y up: the same convention as symbols and the board.
public struct Schematic: Hashable, Sendable, Codable {
    /// Every pin end, wire vertex and label anchor sits on this 50 mil grid.
    public static let grid = Length.mm(1.27)

    public var sheets: [Sheet]

    public init(sheets: [Sheet] = []) {
        self.sheets = sheets
    }

    /// Where a part's unit is drawn, as (sheet index, symbol index).
    public func location(of part: ID<Part>, unit: Int) -> (sheet: Int, symbol: Int)? {
        for (sheetIndex, sheet) in sheets.enumerated() {
            if let symbolIndex = sheet.symbols.firstIndex(where: { $0.part == part && $0.unit == unit }) {
                return (sheetIndex, symbolIndex)
            }
        }
        return nil
    }

    /// Snaps a length to the nearest grid line.
    public static func snap(_ value: Length) -> Length {
        let step = grid.nanometers
        let quotient = (Double(value.nanometers) / Double(step)).rounded()
        return Length(nanometers: Int64(quotient) * step)
    }

    public static func snap(_ point: Point) -> Point {
        Point(x: snap(point.x), y: snap(point.y))
    }

    public static func isOnGrid(_ point: Point) -> Bool {
        point.x.nanometers % grid.nanometers == 0 && point.y.nanometers % grid.nanometers == 0
    }
}

/// One page of the schematic.
public struct Sheet: Hashable, Sendable, Codable {
    /// Landscape paper sizes, smallest first. A2 and larger are only for a
    /// block too big for an A3 page, so nothing is drawn off the sheet.
    public enum PaperSize: String, Hashable, Sendable, Codable, CaseIterable {
        case a4
        case a3
        case a2
        case a1
        case a0

        public var width: Length {
            switch self {
            case .a4: .mm(297)
            case .a3: .mm(420)
            case .a2: .mm(594)
            case .a1: .mm(841)
            case .a0: .mm(1189)
            }
        }

        public var height: Length {
            switch self {
            case .a4: .mm(210)
            case .a3: .mm(297)
            case .a2: .mm(420)
            case .a1: .mm(594)
            case .a0: .mm(841)
            }
        }

        public var bounds: Rect {
            Rect(origin: .zero, width: width, height: height)
        }
    }

    public var title: String
    public var size: PaperSize
    public var blocks: [Block]
    public var symbols: [PlacedSymbol]
    public var wires: [Wire]
    /// Dots where three or more wires or pins meet.
    public var junctions: [Point]
    public var labels: [NetLabel]
    /// Pins that must stay unconnected, marked with a cross.
    public var noConnects: [Point]
    public var notes: [TextNote]

    public init(
        title: String,
        size: PaperSize = .a4,
        blocks: [Block] = [],
        symbols: [PlacedSymbol] = [],
        wires: [Wire] = [],
        junctions: [Point] = [],
        labels: [NetLabel] = [],
        noConnects: [Point] = [],
        notes: [TextNote] = []
    ) {
        self.title = title
        self.size = size
        self.blocks = blocks
        self.symbols = symbols
        self.wires = wires
        self.junctions = junctions
        self.labels = labels
        self.noConnects = noConnects
        self.notes = notes
    }

    /// The area inside the drawing border, where everything must stay.
    public var drawingArea: Rect {
        Rect(
            Point(x: SheetFrame.border, y: SheetFrame.border),
            Point(x: size.width - SheetFrame.border, y: size.height - SheetFrame.border)
        )
    }

    /// The title block in the lower-right corner.
    public var titleBlock: Rect {
        let area = drawingArea
        return Rect(
            Point(x: area.max.x - SheetFrame.titleBlockWidth, y: area.min.y),
            Point(x: area.max.x, y: area.min.y + SheetFrame.titleBlockHeight)
        )
    }
}

/// Fixed proportions of the page frame and title block.
public enum SheetFrame {
    public static let border = Length.mm(10)
    public static let titleBlockWidth = Length.mm(110)
    public static let titleBlockHeight = Length.mm(24)
}

/// A titled frame around parts that work together, such as a regulator and its
/// capacitors.
public struct Block: Hashable, Sendable, Codable {
    public enum Category: String, Hashable, Sendable, Codable {
        case power
        case controller
        case function
        case interface
    }

    public var title: String
    public var category: Category
    public var frame: Rect
    public var parts: [ID<Part>]

    public init(title: String, category: Category, frame: Rect, parts: [ID<Part>]) {
        self.title = title
        self.category = category
        self.frame = frame
        self.parts = parts
    }
}

/// Where one unit of a part's symbol is drawn.
///
/// A point `p` in symbol coordinates lands at
/// `position + rotate(mirrored ? (-p.x, p.y) : p, by: rotation)` on the sheet:
/// mirroring flips the symbol left to right before it's turned.
public struct PlacedSymbol: Hashable, Sendable, Codable {
    /// Counter-clockwise quarter turns.
    public enum Rotation: Int, Hashable, Sendable, Codable, CaseIterable {
        case r0 = 0
        case r90 = 90
        case r180 = 180
        case r270 = 270

        public var quarterTurns: Int { rawValue / 90 }

        public init(quarterTurns: Int) {
            self = Rotation(rawValue: ((quarterTurns % 4 + 4) % 4) * 90)!
        }

        public func adding(_ other: Rotation) -> Rotation {
            Rotation(quarterTurns: quarterTurns + other.quarterTurns)
        }
    }

    public var part: ID<Part>
    /// 1-based unit number of a multi-unit symbol; 1 for ordinary parts.
    public var unit: Int
    public var position: Point
    public var rotation: Rotation
    public var mirrored: Bool
    /// The user moved or turned this symbol by hand; regeneration keeps it.
    public var userPlaced: Bool
    /// Where the reference designator ("R3") is drawn.
    public var referenceText: FieldText
    /// Where the value ("10k") is drawn, if the part has one.
    public var valueText: FieldText?

    public init(
        part: ID<Part>,
        unit: Int = 1,
        position: Point,
        rotation: Rotation = .r0,
        mirrored: Bool = false,
        userPlaced: Bool = false,
        referenceText: FieldText,
        valueText: FieldText? = nil
    ) {
        self.part = part
        self.unit = unit
        self.position = position
        self.rotation = rotation
        self.mirrored = mirrored
        self.userPlaced = userPlaced
        self.referenceText = referenceText
        self.valueText = valueText
    }

    /// Maps a point from symbol coordinates to sheet coordinates.
    public func apply(to local: Point) -> Point {
        let flipped = mirrored ? Point(x: -local.x, y: local.y) : local
        return position + Self.turn(flipped, by: rotation.quarterTurns)
    }

    /// Maps a pin orientation (or any direction) from symbol to sheet.
    public func apply(to direction: Direction) -> Direction {
        let flipped = mirrored && (direction == .left || direction == .right) ? direction.opposite : direction
        return flipped.turned(by: rotation.quarterTurns)
    }

    static func turn(_ point: Point, by quarterTurns: Int) -> Point {
        switch (quarterTurns % 4 + 4) % 4 {
        case 1: Point(x: -point.y, y: point.x)
        case 2: Point(x: -point.x, y: -point.y)
        case 3: Point(x: point.y, y: -point.x)
        default: point
        }
    }
}

/// A line of text drawn beside a symbol, horizontal and centered vertically on
/// `position`.
public struct FieldText: Hashable, Sendable, Codable {
    public enum Alignment: String, Hashable, Sendable, Codable {
        case left
        case center
        case right
    }

    public var position: Point
    public var alignment: Alignment

    public init(position: Point, alignment: Alignment = .left) {
        self.position = position
        self.alignment = alignment
    }
}

/// One of the four grid directions.
public enum Direction: String, Hashable, Sendable, Codable, CaseIterable {
    case right
    case up
    case left
    case down

    public var opposite: Direction {
        switch self {
        case .right: .left
        case .up: .down
        case .left: .right
        case .down: .up
        }
    }

    /// Turned counter-clockwise by quarter turns.
    public func turned(by quarterTurns: Int) -> Direction {
        let order: [Direction] = [.right, .up, .left, .down]
        let index = order.firstIndex(of: self)!
        return order[((index + quarterTurns) % 4 + 4) % 4]
    }

    public var isHorizontal: Bool { self == .left || self == .right }

    /// A step of `length` in this direction.
    public func offset(_ length: Length) -> Point {
        switch self {
        case .right: Point(x: length, y: .zero)
        case .up: Point(x: .zero, y: length)
        case .left: Point(x: -length, y: .zero)
        case .down: Point(x: .zero, y: -length)
        }
    }

    init(_ orientation: SymbolPin.Orientation) {
        switch orientation {
        case .right: self = .right
        case .up: self = .up
        case .left: self = .left
        case .down: self = .down
        }
    }
}

/// A wire: a polyline whose vertices all sit on the grid. Wires connect to pins,
/// labels and each other only at their end points, or where an end point
/// touches another wire.
public struct Wire: Hashable, Sendable, Codable {
    public var points: [Point]
    public var net: ID<Net>

    public init(points: [Point], net: ID<Net>) {
        self.points = points
        self.net = net
    }

    /// Each straight piece of the wire.
    public var segments: [(Point, Point)] {
        zip(points, points.dropFirst()).map { ($0, $1) }
    }
}

/// A name attached to a wire or pin end. Everything carrying the same name is
/// connected: local labels within a sheet, global labels and power symbols
/// across all sheets.
public struct NetLabel: Hashable, Sendable, Codable {
    public enum Kind: Hashable, Sendable, Codable {
        /// Plain text on the wire, for a net that stays within its block.
        case local
        /// A flag-shaped label, for a net that crosses blocks or sheets.
        case global
        /// A power symbol (GND, +3V3 …).
        case power(PowerStyle)
    }

    public enum PowerStyle: String, Hashable, Sendable, Codable {
        /// A bar, drawn pointing up.
        case supply
        /// The ground triangle, drawn pointing down.
        case ground
    }

    public var kind: Kind
    /// The text shown, normally the net's name.
    public var name: String
    public var net: ID<Net>
    /// The connection point.
    public var position: Point
    /// The direction the label extends from its connection point.
    public var direction: Direction

    public init(kind: Kind, name: String, net: ID<Net>, position: Point, direction: Direction) {
        self.kind = kind
        self.name = name
        self.net = net
        self.position = position
        self.direction = direction
    }

    /// Labels that connect across sheets.
    public var isSheetWide: Bool {
        if case .local = kind { false } else { true }
    }
}

/// Free text on the sheet.
public struct TextNote: Hashable, Sendable, Codable {
    public var text: String
    /// Left end of the text's baseline.
    public var position: Point
    public var size: Length

    public init(text: String, position: Point, size: Length = .mm(1.27)) {
        self.text = text
        self.position = position
        self.size = size
    }
}
