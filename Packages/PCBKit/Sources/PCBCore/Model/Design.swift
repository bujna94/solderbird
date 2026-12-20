/// The complete design: the single source of truth that the board, 3D and
/// schematic views all show and edit.
public struct Design: Hashable, Sendable, Codable {
    public var board: Board
    public var parts: [Part]
    /// Footprints used by the parts, keyed by footprint ID. Stored in the
    /// design so it opens without the library that supplied them.
    public var footprints: [String: Footprint]
    /// Schematic symbols used by the parts, keyed by symbol ID, for pin names
    /// and electrical types.
    public var symbols: [String: Symbol]
    public var nets: [Net]
    public var tracks: [Track]
    public var vias: [Via]
    public var zones: [Zone]
    public var schematicLayout: SchematicLayout
    public var intent: Intent
    /// Distances the user set between parts and the board.
    public var dimensions: [PlacementDimension]
    /// Text printed on the silkscreen, apart from the parts' own markings.
    public var texts: [BoardText]

    public init(
        board: Board = .rectangular(width: .mm(100), height: .mm(80)),
        parts: [Part] = [],
        footprints: [String: Footprint] = [:],
        symbols: [String: Symbol] = [:],
        nets: [Net] = [],
        tracks: [Track] = [],
        vias: [Via] = [],
        zones: [Zone] = [],
        schematicLayout: SchematicLayout = SchematicLayout(),
        intent: Intent = Intent(),
        dimensions: [PlacementDimension] = [],
        texts: [BoardText] = []
    ) {
        self.board = board
        self.parts = parts
        self.footprints = footprints
        self.symbols = symbols
        self.nets = nets
        self.tracks = tracks
        self.vias = vias
        self.zones = zones
        self.schematicLayout = schematicLayout
        self.intent = intent
        self.dimensions = dimensions
        self.texts = texts
    }

    private enum CodingKeys: String, CodingKey {
        case board, parts, footprints, symbols, nets, tracks, vias, zones, schematicLayout, intent, dimensions, texts
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(board, forKey: .board)
        try container.encode(parts, forKey: .parts)
        try container.encode(footprints, forKey: .footprints)
        try container.encode(symbols, forKey: .symbols)
        try container.encode(nets, forKey: .nets)
        try container.encode(tracks, forKey: .tracks)
        try container.encode(vias, forKey: .vias)
        try container.encode(zones, forKey: .zones)
        try container.encode(schematicLayout, forKey: .schematicLayout)
        try container.encode(intent, forKey: .intent)
        try container.encode(dimensions, forKey: .dimensions)
        // Written only when there is some, so boards without text encode as
        // they always have.
        if !texts.isEmpty {
            try container.encode(texts, forKey: .texts)
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        board = try container.decode(Board.self, forKey: .board)
        parts = try container.decode([Part].self, forKey: .parts)
        // Footprints, symbols, zones and the schematic layout were added after
        // format 1 was first written; older files have none.
        footprints = try container.decodeIfPresent([String: Footprint].self, forKey: .footprints) ?? [:]
        symbols = try container.decodeIfPresent([String: Symbol].self, forKey: .symbols) ?? [:]
        nets = try container.decode([Net].self, forKey: .nets)
        tracks = try container.decode([Track].self, forKey: .tracks)
        vias = try container.decode([Via].self, forKey: .vias)
        zones = try container.decodeIfPresent([Zone].self, forKey: .zones) ?? []
        schematicLayout = try container.decodeIfPresent(SchematicLayout.self, forKey: .schematicLayout) ?? SchematicLayout()
        intent = try container.decode(Intent.self, forKey: .intent)
        dimensions = try container.decodeIfPresent([PlacementDimension].self, forKey: .dimensions) ?? []
        // Added later; older files have none.
        texts = try container.decodeIfPresent([BoardText].self, forKey: .texts) ?? []
    }

    public func part(_ id: ID<Part>) -> Part? {
        parts.first { $0.id == id }
    }

    public func footprint(of part: Part) -> Footprint? {
        footprints[part.library.footprint]
    }

    public func symbol(of part: Part) -> Symbol? {
        part.library.symbol.flatMap { symbols[$0] }
    }
}

/// What the user wants the board to do, and the choices made along the way.
public struct Intent: Hashable, Sendable, Codable {
    /// The user's own description, e.g. "USB-C powered, ESP32 reads a BME280".
    public var description: String
    public var decisions: [Decision]
    /// The size the user gave the board (in the inspector, by dragging a
    /// corner or typing it), which planning keeps. Nil when the board still
    /// has the size it started with or that planning chose.
    public var boardSize: Size?
    /// Whether the AI has changed the board (planned it, completed it or
    /// edited it on request), and whether the user has reviewed the board
    /// for safety since the AI's last change. Exporting and ordering an AI
    /// board waits for the review.
    public var aiChanged: Bool
    public var reviewed: Bool
    /// Whether the AI's engineering review has looked at the board as it
    /// is, leaving nothing it says to fix. Any change to the board clears
    /// it (Undo brings it back with the board it was for); exporting and
    /// ordering run the review first while it's false.
    public var engineeringReviewed: Bool
    /// A short name for the board from its plan ("ESP32-S3 LED Ring"), for
    /// a file the user hasn't named.
    public var title: String?
    /// What the user asked the assistant to change since the board was
    /// planned, oldest first, in their words. They override the
    /// description and the decisions where they differ: without them, a
    /// later fix reads "LED on the button side" in the decisions and
    /// undoes the user's "put the LED on the other side".
    public var requests: [String] = []
    /// What the assistant's engineering review made of the points of the
    /// safety review, for the board as it is: the ones it verified aren't
    /// asked of the user again. Any change to the board empties it, as it
    /// clears `engineeringReviewed`.
    public var pointChecks: [PointCheck] = []

    public init(description: String = "", decisions: [Decision] = [], boardSize: Size? = nil, aiChanged: Bool = false, reviewed: Bool = false, engineeringReviewed: Bool = false, title: String? = nil) {
        self.description = description
        self.decisions = decisions
        self.boardSize = boardSize
        self.aiChanged = aiChanged
        self.reviewed = reviewed
        self.engineeringReviewed = engineeringReviewed
        self.title = title
    }

    private enum CodingKeys: String, CodingKey {
        case description, decisions, boardSize, aiChanged, reviewed, engineeringReviewed, title, requests, pointChecks
    }

    /// Keeps a change the user asked for, for later requests and reviews
    /// to respect: the last twenty, each cut to a few lines.
    public mutating func remember(_ request: String) {
        let text = String(request.trimmingCharacters(in: .whitespacesAndNewlines).prefix(400))
        guard !text.isEmpty, requests.last != text else { return }
        requests = Array((requests + [text]).suffix(20))
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        description = try container.decode(String.self, forKey: .description)
        decisions = try container.decode([Decision].self, forKey: .decisions)
        boardSize = try container.decodeIfPresent(Size.self, forKey: .boardSize)
        // Added later; older files predate the review.
        aiChanged = try container.decodeIfPresent(Bool.self, forKey: .aiChanged) ?? false
        reviewed = try container.decodeIfPresent(Bool.self, forKey: .reviewed) ?? false
        engineeringReviewed = try container.decodeIfPresent(Bool.self, forKey: .engineeringReviewed) ?? false
        title = try container.decodeIfPresent(String.self, forKey: .title)
        requests = try container.decodeIfPresent([String].self, forKey: .requests) ?? []
        pointChecks = try container.decodeIfPresent([PointCheck].self, forKey: .pointChecks) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(description, forKey: .description)
        try container.encode(decisions, forKey: .decisions)
        try container.encodeIfPresent(boardSize, forKey: .boardSize)
        try container.encode(aiChanged, forKey: .aiChanged)
        try container.encode(reviewed, forKey: .reviewed)
        try container.encode(engineeringReviewed, forKey: .engineeringReviewed)
        try container.encodeIfPresent(title, forKey: .title)
        // Left out while empty, so files without any read the same as before.
        if !requests.isEmpty { try container.encode(requests, forKey: .requests) }
        if !pointChecks.isEmpty { try container.encode(pointChecks, forKey: .pointChecks) }
    }
}

/// What the assistant's review made of one point of the safety review.
public struct PointCheck: Hashable, Sendable, Codable {
    public enum Verdict: String, Hashable, Sendable, Codable {
        /// Checked on this board, and it holds.
        case verified
        /// Checked, and it doesn't hold.
        case problem
        /// Rests on what the board can't show (which pack, what plugs in):
        /// the user confirms it.
        case yours
    }

    /// The point, by its key in the safety review.
    public var point: String
    public var verdict: Verdict
    /// What was checked, with the parts and numbers; or, for one left to
    /// the user, what to look at on this board.
    public var note: String

    public init(point: String, verdict: Verdict, note: String) {
        self.point = point
        self.verdict = verdict
        self.note = note
    }
}

extension Design {
    /// Whether the board needs the user's safety review before it's
    /// exported or ordered: the AI changed it, or added parts to it, since
    /// the last review.
    public var needsReview: Bool {
        (intent.aiChanged || parts.contains { $0.origin == .ai }) && !intent.reviewed
    }

    /// Whether the circuit differs from `other`'s: a part added, taken away
    /// or swapped for another, a value changed, or a pin connected
    /// differently. Where the parts sit, the copper and the texts aren't the
    /// circuit: a board with only those changed is wired as it was.
    public func circuitDiffers(from other: Design) -> Bool {
        struct Component: Hashable {
            var id: ID<Part>, reference: String, library: LibraryReference, mpn: String?, value: String?
        }
        struct Connection: Hashable {
            var name: String, netClass: NetClass, pins: Set<PinReference>, current: Double?, voltage: Double?
        }
        func components(_ design: Design) -> Set<Component> {
            Set(design.parts.map { Component(id: $0.id, reference: $0.reference, library: $0.library, mpn: $0.mpn, value: $0.value) })
        }
        func connections(_ design: Design) -> Set<Connection> {
            Set(design.nets.map { Connection(name: $0.name, netClass: $0.netClass, pins: Set($0.pins), current: $0.current, voltage: $0.voltage) })
        }
        return components(self) != components(other) || connections(self) != connections(other)
    }
}

/// A multiple-choice question the app asked, with its recommended answer and
/// the user's choice. Stored so regenerating the design never asks twice.
public struct Decision: Identifiable, Hashable, Sendable, Codable {
    public struct Option: Identifiable, Hashable, Sendable, Codable {
        public var id: String
        public var title: String
        public var detail: String
        /// For a review's question: what to change on the board for this
        /// answer, as a request to the designer; nil or empty when the
        /// board suits it already.
        public var change: String?

        public init(id: String, title: String, detail: String = "", change: String? = nil) {
            self.id = id
            self.title = title
            self.detail = detail
            self.change = change
        }
    }

    /// Stable key for the question, e.g. "mounting-hole-size".
    public var id: String
    public var question: String
    public var options: [Option]
    public var recommended: Option.ID
    public var chosen: Option.ID?
    /// The user's own answer, kept while they try the listed options; it
    /// applies when `chosen` is `Decision.ownAnswer`.
    public var ownAnswer: String?
    /// When it was asked; nil for a plan's.
    public var stage: Stage?

    public enum Stage: String, Hashable, Sendable, Codable {
        /// Before the circuit was wired, about how: answering it doesn't
        /// re-plan the board, wiring again uses it.
        case wiring
        /// Left by the engineering review, about the board as it is: no
        /// answer applies until the user picks one, and picking one asks
        /// the designer for its change.
        case review
    }

    /// The choice that stands for the user's own answer.
    public static let ownAnswer = "own-answer"

    public init(id: String, question: String, options: [Option], recommended: Option.ID, chosen: Option.ID? = nil, ownAnswer: String? = nil, stage: Stage? = nil) {
        self.id = id
        self.question = question
        self.options = options
        self.recommended = recommended
        self.chosen = chosen
        self.ownAnswer = ownAnswer
        self.stage = stage
    }

    /// The user's choice, or the recommended option if they haven't chosen.
    public var effectiveChoice: Option.ID {
        chosen ?? recommended
    }

    /// The option shown picked: a review's question has none until the
    /// user picks one, since the board doesn't follow its recommendation.
    public var shownChoice: Option.ID? {
        stage == .review ? chosen : effectiveChoice
    }

    /// The answer in words: the chosen option's title, or the user's own.
    public var answerText: String {
        if effectiveChoice == Self.ownAnswer { return ownAnswer ?? "" }
        return options.first { $0.id == effectiveChoice }?.title ?? effectiveChoice
    }
}

extension Intent {
    /// Adds the engineering review's questions. One the user answered
    /// already stays as it is; an unanswered one is asked anew.
    public mutating func ask(_ questions: [Decision]) {
        for question in questions {
            if let index = decisions.firstIndex(where: { $0.id == question.id }) {
                if decisions[index].chosen == nil { decisions[index] = question }
            } else {
                decisions.append(question)
            }
        }
    }
}
