import Synchronization

/// Broad groups used to browse the parts library.
public enum PartCategory: String, CaseIterable, Hashable, Sendable, Codable {
    case modules
    case microcontrollers
    /// Integrated circuits other than processors: amplifiers, logic,
    /// interface, memory, data converters, timers and the like.
    case ics
    case power
    case connectors
    case passives
    case discretes
    case leds
    case sensors
    case switches
    case mechanical
    case other

    public var title: String {
        switch self {
        case .modules: "Modules"
        case .microcontrollers: "Microcontrollers"
        case .ics: "ICs"
        case .power: "Power"
        case .connectors: "Connectors"
        case .passives: "Passives"
        case .discretes: "Diodes & Transistors"
        case .leds: "LEDs"
        case .sensors: "Sensors"
        case .switches: "Switches"
        case .mechanical: "Mechanical"
        case .other: "Other"
        }
    }
}

/// A part the user can place: what it is, plus its footprint and 3D model.
///
/// The footprint and symbol can be loaded lazily: a library of thousands of
/// parts keeps only the descriptive fields in memory and decodes a part's
/// footprint and symbol the first time either is read. Copies share what was
/// loaded.
public struct LibraryPart: Identifiable, Hashable, Sendable, Codable {
    public var id: String
    public var name: String
    public var summary: String
    public var category: PartCategory
    public var keywords: [String]
    /// Reference designator prefix, e.g. "R", "C", "U", "J".
    public var referencePrefix: String
    public var mpn: String?
    public var manufacturer: String?
    /// Default value for passives, e.g. "10k".
    public var value: String?
    /// The footprint's id, known without loading the footprint.
    public private(set) var footprintID: String
    private var content: Content

    public var footprint: Footprint {
        get { content.value.footprint }
        set {
            content = Content(footprint: newValue, symbol: content.value.symbol)
            footprintID = newValue.id
        }
    }

    /// The schematic symbol, with the pin names and electrical types the
    /// netlist is built from. Nil for parts that don't have one yet.
    public var symbol: Symbol? {
        get { content.value.symbol }
        set { content = Content(footprint: content.value.footprint, symbol: newValue) }
    }

    public init(
        id: String,
        name: String,
        summary: String,
        category: PartCategory,
        keywords: [String] = [],
        referencePrefix: String,
        footprint: Footprint,
        mpn: String? = nil,
        manufacturer: String? = nil,
        value: String? = nil,
        symbol: Symbol? = nil
    ) {
        self.id = id
        self.name = name
        self.summary = summary
        self.category = category
        self.keywords = keywords
        self.referencePrefix = referencePrefix
        self.mpn = mpn
        self.manufacturer = manufacturer
        self.value = value
        footprintID = footprint.id
        content = Content(footprint: footprint, symbol: symbol)
    }

    /// A part whose footprint and symbol are produced by `load` when first
    /// needed. `load` runs at most once for this part and its copies, and the
    /// footprint it returns must have the id `footprintID`.
    public init(
        id: String,
        name: String,
        summary: String,
        category: PartCategory,
        keywords: [String] = [],
        referencePrefix: String,
        footprintID: String,
        mpn: String? = nil,
        manufacturer: String? = nil,
        value: String? = nil,
        load: @escaping @Sendable () -> (footprint: Footprint, symbol: Symbol?)
    ) {
        self.id = id
        self.name = name
        self.summary = summary
        self.category = category
        self.keywords = keywords
        self.referencePrefix = referencePrefix
        self.mpn = mpn
        self.manufacturer = manufacturer
        self.value = value
        self.footprintID = footprintID
        content = Content(load: load)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, summary, category, keywords, referencePrefix, footprint, mpn, manufacturer, value, symbol
    }

    // Written out so libraries saved before symbols existed still load.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        summary = try container.decode(String.self, forKey: .summary)
        category = try container.decode(PartCategory.self, forKey: .category)
        keywords = try container.decode([String].self, forKey: .keywords)
        referencePrefix = try container.decode(String.self, forKey: .referencePrefix)
        let footprint = try container.decode(Footprint.self, forKey: .footprint)
        mpn = try container.decodeIfPresent(String.self, forKey: .mpn)
        manufacturer = try container.decodeIfPresent(String.self, forKey: .manufacturer)
        value = try container.decodeIfPresent(String.self, forKey: .value)
        let symbol = try container.decodeIfPresent(Symbol.self, forKey: .symbol)
        footprintID = footprint.id
        content = Content(footprint: footprint, symbol: symbol)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(summary, forKey: .summary)
        try container.encode(category, forKey: .category)
        try container.encode(keywords, forKey: .keywords)
        try container.encode(referencePrefix, forKey: .referencePrefix)
        try container.encode(footprint, forKey: .footprint)
        try container.encodeIfPresent(mpn, forKey: .mpn)
        try container.encodeIfPresent(manufacturer, forKey: .manufacturer)
        try container.encodeIfPresent(value, forKey: .value)
        try container.encodeIfPresent(symbol, forKey: .symbol)
    }

    public static func == (lhs: LibraryPart, rhs: LibraryPart) -> Bool {
        lhs.id == rhs.id && lhs.name == rhs.name && lhs.summary == rhs.summary && lhs.category == rhs.category
            && lhs.keywords == rhs.keywords && lhs.referencePrefix == rhs.referencePrefix && lhs.mpn == rhs.mpn
            && lhs.manufacturer == rhs.manufacturer && lhs.value == rhs.value && lhs.footprintID == rhs.footprintID
            && (lhs.content === rhs.content || lhs.content.value == rhs.content.value)
    }

    // Only fields that never need loading, so hashing stays cheap; equal parts
    // still hash alike.
    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(name)
        hasher.combine(footprintID)
    }

    /// The symbol's pins keyed by pad number; empty without a symbol.
    public func pinMap() -> [String: SymbolPin] {
        symbol?.pinMap() ?? [:]
    }
}

extension LibraryPart {
    /// The footprint and symbol, loaded at most once and shared by copies.
    private final class Content: Sendable {
        struct Value: Hashable, Sendable {
            var footprint: Footprint
            var symbol: Symbol?
        }

        private enum State {
            case loaded(Value)
            case pending(@Sendable () -> (footprint: Footprint, symbol: Symbol?))
        }

        private let state: Mutex<State>

        init(footprint: Footprint, symbol: Symbol?) {
            state = Mutex(.loaded(Value(footprint: footprint, symbol: symbol)))
        }

        init(load: @escaping @Sendable () -> (footprint: Footprint, symbol: Symbol?)) {
            state = Mutex(.pending(load))
        }

        var value: Value {
            state.withLock { state in
                switch state {
                case .loaded(let value):
                    return value
                case .pending(let load):
                    let loaded = load()
                    let value = Value(footprint: loaded.footprint, symbol: loaded.symbol)
                    state = .loaded(value)
                    return value
                }
            }
        }
    }
}
