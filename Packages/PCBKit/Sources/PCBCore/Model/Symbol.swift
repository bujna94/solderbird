/// A schematic symbol: the part's pins (number, name, electrical type) and the
/// graphics drawn for it.
///
/// Coordinates are in the symbol's own frame: origin at the symbol's anchor,
/// Y *up*, the same convention as `Point` everywhere else in the model (and
/// the one KiCad's `.kicad_sym` files are written in).
public struct Symbol: Identifiable, Hashable, Sendable, Codable {
    /// Library-qualified name, e.g. "Device:R".
    public var id: String
    public var summary: String
    public var keywords: [String]
    public var datasheet: String?
    /// The footprint the library suggests, e.g.
    /// "Package_TO_SOT_SMD:SOT-223-3_TabPin2". Generic symbols such as a
    /// resistor have none.
    public var defaultFootprint: String?
    /// Glob patterns for footprints that fit, e.g. "SOT?223*TabPin2*".
    public var footprintFilters: [String]
    /// Reference designator prefix, e.g. "U" or "R". Power symbols use
    /// "#PWR", which marks them as not being real parts.
    public var referencePrefix: String
    /// The symbol this one was derived from in its library ("Lib:Name"), if
    /// any. Its pins and graphics are already copied in.
    public var derivedFrom: String?
    /// A power symbol (GND, +3V3 …): its single pin names a net instead of
    /// being a part's pin.
    public var isPower: Bool
    /// One entry per unit, in unit order. Most parts have a single unit; a
    /// quad op-amp has one per amplifier plus one for the supply pins.
    public var units: [SymbolUnit]
    /// How far pin names sit inside the body from the pin's inner end. Zero
    /// means names are drawn above the pin line, outside the body.
    public var pinNamesOffset: Length
    public var showPinNumbers: Bool
    public var showPinNames: Bool

    public init(
        id: String,
        summary: String = "",
        keywords: [String] = [],
        datasheet: String? = nil,
        defaultFootprint: String? = nil,
        footprintFilters: [String] = [],
        referencePrefix: String,
        derivedFrom: String? = nil,
        isPower: Bool = false,
        units: [SymbolUnit] = [],
        pinNamesOffset: Length = .mm(0.508),
        showPinNumbers: Bool = true,
        showPinNames: Bool = true
    ) {
        self.id = id
        self.summary = summary
        self.keywords = keywords
        self.datasheet = datasheet
        self.defaultFootprint = defaultFootprint
        self.footprintFilters = footprintFilters
        self.referencePrefix = referencePrefix
        self.derivedFrom = derivedFrom
        self.isPower = isPower
        self.units = units
        self.pinNamesOffset = pinNamesOffset
        self.showPinNumbers = showPinNumbers
        self.showPinNames = showPinNames
    }

    /// The symbol's name without its library, e.g. "R" for "Device:R".
    public var name: String {
        id.firstIndex(of: ":").map { String(id[id.index(after: $0)...]) } ?? id
    }

    /// Every pin of the part once. Pins shared by all units (`unit == 0`) are
    /// repeated in each `SymbolUnit` for drawing, but listed only once here.
    public var pins: [SymbolPin] {
        units.flatMap { $0.pins.filter { $0.unit != 0 } } + (units.first?.pins.filter { $0.unit == 0 } ?? [])
    }

    /// Pins keyed by number. When several pins share a number, as stacked
    /// pins on a connector sometimes do, the first one in `pins` wins.
    public func pinMap() -> [String: SymbolPin] {
        Dictionary(pins.map { ($0.number, $0) }, uniquingKeysWith: { first, _ in first })
    }
}

/// One drawable section of a symbol, e.g. amplifier "B" of a quad op-amp.
public struct SymbolUnit: Hashable, Sendable, Codable {
    /// 1-based unit number.
    public var number: Int
    /// The unit's name, when the library gives one.
    public var name: String?
    /// Graphics of this unit, including the ones shared by every unit.
    public var graphics: [SymbolGraphic]
    /// Pins of this unit, including the ones shared by every unit.
    public var pins: [SymbolPin]

    public init(number: Int, name: String? = nil, graphics: [SymbolGraphic] = [], pins: [SymbolPin] = []) {
        self.number = number
        self.name = name
        self.graphics = graphics
        self.pins = pins
    }
}

public struct SymbolPin: Hashable, Sendable, Codable {
    /// What the pin does electrically, used by the electrical rule check and
    /// to decide what may be connected to what.
    public enum ElectricalType: String, CaseIterable, Hashable, Sendable, Codable {
        case input
        case output
        case bidirectional
        case tristate
        case passive
        /// Not internally connected; may be tied to anything.
        case free
        case unspecified
        case powerIn
        case powerOut
        case openCollector
        case openEmitter
        /// Must be left unconnected.
        case noConnect
    }

    /// The direction the pin points from its connection point toward the
    /// symbol's body. A pin on the left edge of a box points right.
    public enum Orientation: String, Hashable, Sendable, Codable {
        case right
        case up
        case left
        case down
    }

    /// How the pin's line is decorated (inversion bubble, clock wedge …).
    public enum Shape: String, Hashable, Sendable, Codable {
        case line
        case inverted
        case clock
        case invertedClock
        case inputLow
        case clockLow
        case outputLow
        case fallingEdgeClock
        case nonLogic
    }

    /// Another function the same pin can be switched to, such as a
    /// microcontroller pin that can be GPIO, UART TX or an ADC input.
    public struct Alternate: Hashable, Sendable, Codable {
        public var name: String
        public var electricalType: ElectricalType
        public var shape: Shape

        public init(name: String, electricalType: ElectricalType, shape: Shape = .line) {
            self.name = name
            self.electricalType = electricalType
            self.shape = shape
        }
    }

    /// The footprint pad this pin connects to, e.g. "1" or "A5".
    public var number: String
    /// May be empty, as for a passive's pins.
    public var name: String
    public var electricalType: ElectricalType
    public var shape: Shape
    /// Where a wire connects, in symbol coordinates.
    public var position: Point
    public var orientation: Orientation
    public var length: Length
    /// Hidden pins aren't drawn. In KiCad a hidden power-input pin also joins
    /// the net named after the pin, which is how power symbols work.
    public var hidden: Bool
    /// The unit the pin belongs to, or 0 when it's shared by every unit.
    public var unit: Int
    public var alternates: [Alternate]

    public init(
        number: String,
        name: String,
        electricalType: ElectricalType,
        shape: Shape = .line,
        position: Point,
        orientation: Orientation,
        length: Length,
        hidden: Bool = false,
        unit: Int = 1,
        alternates: [Alternate] = []
    ) {
        self.number = number
        self.name = name
        self.electricalType = electricalType
        self.shape = shape
        self.position = position
        self.orientation = orientation
        self.length = length
        self.hidden = hidden
        self.unit = unit
        self.alternates = alternates
    }

    /// The inner end of the pin, where it meets the body.
    public var bodyEnd: Point {
        switch orientation {
        case .right: Point(x: position.x + length, y: position.y)
        case .up: Point(x: position.x, y: position.y + length)
        case .left: Point(x: position.x - length, y: position.y)
        case .down: Point(x: position.x, y: position.y - length)
        }
    }
}

/// A line, shape or label that makes up a symbol's body.
public struct SymbolGraphic: Hashable, Sendable, Codable {
    public enum Shape: Hashable, Sendable, Codable {
        case rectangle(Rect)
        /// An open path; it's closed when the last point repeats the first.
        case polyline([Point])
        case circle(center: Point, radius: Length)
        case arc(center: Point, from: Point, to: Point, clockwise: Bool)
        /// Text anchored at its center. `size` is the character height.
        case text(String, position: Point, rotation: Angle, size: Length)
    }

    public enum Fill: String, Hashable, Sendable, Codable {
        case none
        /// Filled with the stroke color, as for a diode's triangle.
        case outline
        /// Filled with the body background color, as for an IC's box.
        case background
    }

    public var shape: Shape
    /// Zero means the schematic's default line width.
    public var strokeWidth: Length
    public var fill: Fill

    public init(shape: Shape, strokeWidth: Length = .zero, fill: Fill = .none) {
        self.shape = shape
        self.strokeWidth = strokeWidth
        self.fill = fill
    }
}
