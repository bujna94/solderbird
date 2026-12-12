/// What a part's datasheet and its maker's design guides say a board needs
/// around it: support parts, layout rules and pin notes, each citing where it
/// comes from. Written in our own words by `Tools/knowledge` from the
/// documents, checked by a person, and shipped with the library; the AI
/// designs with it and the design guidelines check boards against it.
public struct ComponentKnowledge: Hashable, Sendable, Codable {
    /// A document the knowledge comes from.
    public struct Source: Hashable, Sendable, Codable {
        public var title: String
        public var url: String
        /// The document's revision or date, as printed on it.
        public var revision: String?

        public init(title: String, url: String, revision: String? = nil) {
            self.title = title
            self.url = url
            self.revision = revision
        }
    }

    /// A part the chip needs next to it.
    public struct SupportPart: Hashable, Sendable, Codable {
        public enum Kind: String, Hashable, Sendable, Codable, CaseIterable {
            case capacitor, resistor, inductor, diode, ferriteBead, crystal, other
        }

        /// What it does, e.g. "VS decoupling" or "charge pump capacitor".
        public var role: String
        public var kind: Kind
        /// The value and rating, e.g. "100 nF, X7R, ≥ 50 V".
        public var value: String
        /// The chip's pins (by symbol pin name) it connects to.
        public var pins: [String]
        /// What its other end connects to: "GND", another of the chip's pin
        /// names, "supply", or nil when it's in series or varies.
        public var otherEnd: String?
        /// Where it goes, in words, e.g. "as close as possible to pin 23".
        public var placement: String?
        /// How far from the pin it may be, when the source gives a number.
        public var maxDistanceMM: Double?
        /// False for parts the source suggests but doesn't require.
        public var required: Bool
        /// Where the source says so, e.g. "datasheet rev 1.09, §5.1, p. 12".
        public var cite: String

        public init(role: String, kind: Kind, value: String, pins: [String], otherEnd: String? = nil, placement: String? = nil, maxDistanceMM: Double? = nil, required: Bool = true, cite: String) {
            self.role = role
            self.kind = kind
            self.value = value
            self.pins = pins
            self.otherEnd = otherEnd
            self.placement = placement
            self.maxDistanceMM = maxDistanceMM
            self.required = required
            self.cite = cite
        }
    }

    /// A rule for placing or routing around the chip.
    public struct LayoutRule: Hashable, Sendable, Codable {
        public enum Kind: String, Hashable, Sendable, Codable, CaseIterable {
            case placement, routing, thermal, keepout, grounding, other
        }

        public var rule: String
        public var kind: Kind
        /// The chip's pins (by symbol pin name) the rule is about.
        public var pins: [String]
        public var cite: String

        public init(rule: String, kind: Kind, pins: [String] = [], cite: String) {
            self.rule = rule
            self.kind = kind
            self.pins = pins
            self.cite = cite
        }
    }

    /// Something to know about one pin: a strapping pin's boot level, a
    /// voltage limit, a pin that must not float.
    public struct PinNote: Hashable, Sendable, Codable {
        public var pin: String
        public var note: String
        public var cite: String
        /// The source says the pin may be left unconnected (for a default
        /// setting, say): the electrical check doesn't call it floating.
        public var mayLeaveOpen: Bool?

        public init(pin: String, note: String, cite: String, mayLeaveOpen: Bool? = nil) {
            self.pin = pin
            self.note = note
            self.cite = cite
            self.mayLeaveOpen = mayLeaveOpen
        }
    }

    /// The pins (by symbol pin name) the sources say may be left unconnected.
    public var openPins: Set<String> {
        Set(pinNotes.filter { $0.mayLeaveOpen == true }.map(\.pin))
    }

    /// The KiCad symbols this applies to, e.g. "Driver_Motor:TMC2209-LA".
    public var symbols: [String]
    /// The part's name, e.g. "TMC2209".
    public var part: String
    public var sources: [Source]
    /// The few things that matter most, in two or three sentences.
    public var summary: String
    public var supportParts: [SupportPart]
    public var layout: [LayoutRule]
    public var pinNotes: [PinNote]
    /// Mistakes the sources warn about.
    public var mistakes: [String]

    public init(symbols: [String], part: String, sources: [Source], summary: String, supportParts: [SupportPart] = [], layout: [LayoutRule] = [], pinNotes: [PinNote] = [], mistakes: [String] = []) {
        self.symbols = symbols
        self.part = part
        self.sources = sources
        self.summary = summary
        self.supportParts = supportParts
        self.layout = layout
        self.pinNotes = pinNotes
        self.mistakes = mistakes
    }

    /// The knowledge as the AI reads it: compact lines, each with its source.
    public var guide: String {
        var lines = ["\(part), from \(sources.map { $0.title + ($0.revision.map { " (\($0))" } ?? "") }.joined(separator: "; ")):", summary]
        if !supportParts.isEmpty {
            lines.append("Support parts:")
            for support in supportParts {
                var line = "- \(support.required ? "" : "(optional) ")\(support.role): \(support.kind.rawValue) \(support.value), on \(support.pins.joined(separator: "/"))"
                if let other = support.otherEnd { line += " to \(other)" }
                if let placement = support.placement { line += "; \(placement)" }
                if let distance = support.maxDistanceMM { line += " (within \(distance) mm)" }
                lines.append(line + " [\(support.cite)]")
            }
        }
        if !layout.isEmpty {
            lines.append("Layout:")
            lines += layout.map { "- \($0.rule) [\($0.cite)]" }
        }
        if !pinNotes.isEmpty {
            lines.append("Pins:")
            lines += pinNotes.map { "- \($0.pin): \($0.note) [\($0.cite)]" }
        }
        if !mistakes.isEmpty {
            lines.append("Common mistakes:")
            lines += mistakes.map { "- \($0)" }
        }
        return lines.joined(separator: "\n")
    }
}
