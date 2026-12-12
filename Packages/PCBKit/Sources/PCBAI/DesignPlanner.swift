import Foundation
import PCBCore
import PCBLibrary

/// What the planner proposes from a description: the board, the main parts,
/// and the questions that change the hardware.
public struct DesignPlan: Hashable, Sendable {
    public struct Board: Hashable, Sendable {
        public var width: Length
        public var height: Length
        public var cornerRadius: Length
        public var copperLayers: Int
        public var holeCount: Int
        public var holeDiameter: Length
        public var holeInset: Length

        public init(width: Length, height: Length, cornerRadius: Length, copperLayers: Int, holeCount: Int, holeDiameter: Length, holeInset: Length) {
            self.width = width
            self.height = height
            self.cornerRadius = cornerRadius
            self.copperLayers = copperLayers
            self.holeCount = holeCount
            self.holeDiameter = holeDiameter
            self.holeInset = holeInset
        }
    }

    /// Where a part should go, roughly. The arrangement algorithm turns it into
    /// a position.
    public enum PlacementHint: String, Hashable, Sendable, CaseIterable {
        case center, top, bottom, left, right, topLeft, topRight, bottomLeft, bottomRight, anywhere
    }

    public struct PlannedPart: Hashable, Sendable {
        public var libraryID: String
        public var quantity: Int
        public var label: String
        public var purpose: String
        public var placement: PlacementHint
        /// Whether the part should sit at the board edge (connectors, switches).
        public var atEdge: Bool
        public var side: BoardSide
        /// The label of the part these copies go round in a circle (LEDs
        /// around a button), if they do.
        public var ringAround: String?

        public init(libraryID: String, quantity: Int = 1, label: String, purpose: String = "", placement: PlacementHint = .anywhere, atEdge: Bool = false, side: BoardSide = .top, ringAround: String? = nil) {
            self.libraryID = libraryID
            self.quantity = quantity
            self.label = label
            self.purpose = purpose
            self.placement = placement
            self.atEdge = atEdge
            self.side = side
            self.ringAround = ringAround
        }
    }

    /// Something the description needs that the library doesn't have.
    public struct MissingPart: Hashable, Sendable {
        public var name: String
        public var purpose: String
        public var size: Size
        public var height: Length
        public var placement: PlacementHint
        public var atEdge: Bool
        public var side: BoardSide

        public init(name: String, purpose: String = "", size: Size, height: Length, placement: PlacementHint = .anywhere, atEdge: Bool = false, side: BoardSide = .top) {
            self.name = name
            self.purpose = purpose
            self.size = size
            self.height = height
            self.placement = placement
            self.atEdge = atEdge
            self.side = side
        }
    }

    public var summary: String
    /// A short name for the board, for its file.
    public var title = ""
    public var board: Board
    public var parts: [PlannedPart]
    public var missingParts: [MissingPart]
    public var decisions: [Decision]

    public init(summary: String, board: Board, parts: [PlannedPart], missingParts: [MissingPart] = [], decisions: [Decision] = []) {
        self.summary = summary
        self.board = board
        self.parts = parts
        self.missingParts = missingParts
        self.decisions = decisions
    }
}

/// Turns a plain-language description into a `DesignPlan`.
public struct DesignPlanner: Sendable {
    public var client: any AIClient
    public var model: AIModel
    public var library: PartLibrary

    public init(client: any AIClient, model: AIModel, library: PartLibrary) {
        self.client = client
        self.model = model
        self.library = library
    }

    /// Plans from `description`. `decisions` are the questions an earlier
    /// plan asked, with the user's answers, so none is asked twice;
    /// `boardSize` is a size the user gave the board, which the plan keeps.
    public func plan(
        description: String,
        decisions: [Decision] = [],
        boardSize: Size? = nil,
        onEvent: (@Sendable (ClaudeStreamEvent) -> Void)? = nil
    ) async throws -> (plan: DesignPlan, usage: ClaudeUsage) {
        var request = request(description: description, decisions: decisions, boardSize: boardSize)
        var usage = ClaudeUsage()
        var askedForJSON = false
        // Claude may search the whole library before answering with the plan.
        for _ in 0..<Self.maxSearchTurns {
            try Task.checkCancellation()
            let message = try await client.send(request, onEvent: onEvent)
            usage = usage + message.usage
            let calls = message.toolUses
            guard !calls.isEmpty else {
                guard message.stopReason != "max_tokens" else { throw ClaudeError.truncated }
                guard let json = Self.jsonObject(in: message.text) else {
                    // Some models finish thinking and answer with nothing, or
                    // ignore the answer format; ask once for the plan itself.
                    guard !askedForJSON else { throw ClaudeError.malformedResponse("The plan wasn't valid JSON.") }
                    askedForJSON = true
                    request.messages.append(message.asHistory)
                    request.messages.append(["role": "user", "content": "Your reply had no plan in it. Answer now with only the plan: one JSON object in the format asked for, and no other text."])
                    continue
                }
                return (try parse(json), usage)
            }
            request.messages.append(message.asHistory)
            var results: [JSONValue] = calls.map { call in
                [
                    "type": "tool_result",
                    "tool_use_id": .string(call.toolUseID ?? ""),
                    "content": .string(search(call.toolInput?["query"]?.stringValue ?? "")),
                ]
            }
            // The last turn has to be the plan.
            if request.messages.count / 2 >= Self.maxSearchTurns - 1 {
                results.append(["type": "text", "text": "That was the last search. Give the plan now; anything still not found goes in missing_parts."])
                // With the tool off, the only answer left is the plan.
                request.toolsOff = true
            }
            request.messages.append(["role": "user", "content": .array(results)])
        }
        throw ClaudeError.malformedResponse("Claude kept searching the library without making a plan.")
    }

    public static let maxSearchTurns = 6

    /// Searching beyond the curated list, for parts it doesn't have.
    public static let tools: [JSONValue] = [
        [
            "name": "search_library",
            "description": "Search the whole parts library (tens of thousands of KiCad parts beyond the curated list) by kind, size, package or part number. Returns ids to use in parts.",
            "strict": true,
            "input_schema": [
                "type": "object",
                "properties": ["query": ["type": "string", "description": "A few words, e.g. \"tactile switch 12x12\", \"JST PH 2-pin\", \"buzzer 12mm\"."]],
                "required": ["query"],
                "additionalProperties": false,
            ],
        ],
    ]

    /// Search results as the planner sees them: id, name, summary and size.
    public func search(_ query: String) -> String {
        let results = library.search(query, limit: 12)
        guard !results.isEmpty else { return "No parts match \"\(query)\". Try fewer or more general words." }
        return results.map(line).joined(separator: "\n")
    }

    /// The planning request, without sending it.
    public func request(description: String, decisions: [Decision] = [], boardSize: Size? = nil) -> ClaudeRequest {
        var prompt = "Design request:\n\(description)"
        let matches = libraryMatches(for: description)
        if !matches.isEmpty {
            prompt += "\n\nMore library parts matching part numbers in the request (beyond the curated list; use these ids exactly too):\n"
            prompt += matches.map(line).joined(separator: "\n")
        }
        if let boardSize {
            let size = String(format: "%g × %g mm", boardSize.width.millimeters, boardSize.height.millimeters)
            prompt += "\n\nThe user has set the board to \(size). Keep exactly this size unless the design request or an answer below gives another one. "
            prompt += "Fit the parts at this size, putting support parts, and small main parts when needed, on the back. "
            prompt += "Only if the main parts can't fit even on both sides, plan the smallest board that holds them and ask a question with id \"board-size\" that says why, with that board as the recommended option and keeping \(size) with fewer or smaller parts as the alternative."
        }
        if !decisions.isEmpty {
            prompt += "\n\nYou asked these questions before. Plan with their answers. Return every one of them in decisions with the same id, question and options, and never ask any of them again in other words. The user has been through the questions already, so ask no new ones, unless one of these answers opens a choice that wasn't there before.\n"
            prompt += decisions.map(Self.line).joined(separator: "\n")
        }
        return ClaudeRequest(
            model: model,
            system: [Self.instructions, catalog()],
            messages: [["role": "user", "content": .string(prompt)]],
            tools: Self.tools,
            maxTokens: 64_000,
            effort: "xhigh",
            outputSchema: Self.schema
        )
    }

    /// An earlier question with its options and answer, for the prompt.
    static func line(_ decision: Decision) -> String {
        let options = decision.options.map { "\"\($0.id)\" \($0.title)" }.joined(separator: "; ")
        let answer: String
        if decision.chosen == nil {
            answer = "not answered yet, so plan with the recommended option \"\(decision.recommended)\""
        } else if decision.effectiveChoice == Decision.ownAnswer {
            answer = "none of the options; the user's own answer: \"\(decision.ownAnswer ?? "")\""
        } else {
            answer = "the user chose \"\(decision.effectiveChoice)\" \(decision.answerText)"
        }
        return "- id \"\(decision.id)\": \(decision.question) Options: \(options). Answer: \(answer)."
    }

    /// The curated library as the model sees it: one line per part. The
    /// extended library (thousands of KiCad parts) is too big for a prompt;
    /// the request carries the parts matching its part numbers instead (see
    /// `libraryMatches(for:)`).
    ///
    /// Modules (dev boards and hobby breakouts placed on the board as a
    /// whole) get a short line each, name and size, since there are many
    /// and their names say what they are.
    func catalog() -> String {
        let sorted = library.parts.sorted(by: { $0.id < $1.id })
        var lines = ["Parts library (use these ids exactly):"]
        for part in sorted where part.category != .modules {
            lines.append(line(part))
        }
        lines.append("Modules: boards and breakouts soldered onto this board on their pins, as one part (use these ids exactly too):")
        for part in sorted where part.category == .modules {
            lines.append(moduleLine(part))
        }
        return lines.joined(separator: "\n")
    }

    private func moduleLine(_ part: LibraryPart) -> String {
        let bounds = part.footprint.outline.bounds
        return "- \(part.id): \(part.name), " + String(format: "%.0f×%.0f mm", bounds.width.millimeters, bounds.height.millimeters)
    }

    private func line(_ part: LibraryPart) -> String {
        var line = "- \(part.id): \(part.name) — \(part.summary) [\(part.category.rawValue)]"
        let bounds = part.footprint.outline.bounds
        line += String(format: " %.1f×%.1f mm", bounds.width.millimeters, bounds.height.millimeters)
        if let mpn = part.mpn { line += ", MPN \(mpn)" }
        return line
    }

    /// Extended-library parts named like a part number in `description`
    /// ("NE555", "BME680", "STM32F103"), a few per number, so the planner can
    /// use parts outside the curated list without the whole library in its
    /// prompt.
    func libraryMatches(for description: String, perTerm: Int = 4, limit: Int = 40) -> [LibraryPart] {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_+./"))
        let terms = description.unicodeScalars
            .split { !allowed.contains($0) }
            .map { String(String.UnicodeScalarView($0)).trimmingCharacters(in: CharacterSet(charactersIn: "-_+./")) }
        var seenTerms: Set<String> = []
        var seenParts: Set<String> = []
        var matches: [LibraryPart] = []
        for term in terms where term.count >= 3 && seenTerms.insert(term.lowercased()).inserted {
            // Part numbers mix letters and digits; plain quantities ("3.3V",
            // "100nF", "200x100") would match half the library.
            guard term.contains(where: \.isLetter), term.contains(where: \.isNumber),
                  term.range(of: #"^[0-9.,]+(x[0-9.,]+)?[a-zµ°Ω]{0,3}$"#, options: [.regularExpression, .caseInsensitive]) == nil
            else { continue }
            let compact = term.lowercased().filter { $0.isLetter || $0.isNumber }
            let found = library.search(term, limit: 40).filter { part in
                !library.isCurated(part.id) && part.name.lowercased().filter { $0.isLetter || $0.isNumber }.contains(compact)
            }
            for part in found.prefix(perTerm) where seenParts.insert(part.id).inserted {
                matches.append(part)
                if matches.count >= limit { return matches }
            }
        }
        return matches
    }

    /// The JSON object in a reply: the whole text, or, from models that
    /// wrap it in a code fence or a sentence, the outermost `{…}` in it.
    static func jsonObject(in text: String) -> JSONValue? {
        if let json = try? JSONValue.decode(Data(text.utf8)), json.objectValue != nil { return json }
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else { return nil }
        guard let json = try? JSONValue.decode(Data(text[start...end].utf8)), json.objectValue != nil else { return nil }
        return json
    }

    public func parse(_ json: JSONValue) throws -> DesignPlan {
        // Whatever the model wrote, a size the board can have: one out of
        // range would fail the whole plan when the board is made.
        func length(_ value: JSONValue?, _ fallback: Double, _ range: ClosedRange<Double>) -> Length {
            let number = value?.doubleValue ?? fallback
            return .mm(min(max(number.isFinite ? number : fallback, range.lowerBound), range.upperBound))
        }
        func hint(_ value: JSONValue?) -> DesignPlan.PlacementHint {
            value?.stringValue.flatMap(DesignPlan.PlacementHint.init(rawValue:)) ?? .anywhere
        }
        func side(_ value: JSONValue?) -> BoardSide {
            value?.stringValue == "bottom" ? .bottom : .top
        }

        let board = json["board"]
        let layers = board?["copper_layers"]?.intValue ?? 2
        let largest = Board.largestSide.millimeters
        let width = length(board?["width_mm"], 100, 5...largest)
        let height = length(board?["height_mm"], 80, 5...largest)
        let plan = DesignPlan.Board(
            width: width,
            height: height,
            cornerRadius: length(board?["corner_radius_mm"], 1, 0...min(width, height).millimeters / 2),
            copperLayers: Stackup.supportedLayerCounts.contains(layers) ? layers : 2,
            holeCount: max(0, board?["mounting_holes"]?["count"]?.intValue ?? 0),
            holeDiameter: length(board?["mounting_holes"]?["diameter_mm"], 3.2, 1...10),
            holeInset: length(board?["mounting_holes"]?["inset_mm"], 4, 1...largest)
        )

        var parts: [DesignPlan.PlannedPart] = []
        var missing: [DesignPlan.MissingPart] = []
        for item in json["parts"]?.arrayValue ?? [] {
            let id = item["library_id"]?.stringValue ?? ""
            let label = item["label"]?.stringValue ?? id
            if library.part(id: id) != nil {
                parts.append(DesignPlan.PlannedPart(
                    libraryID: id,
                    quantity: max(1, min(item["quantity"]?.intValue ?? 1, 50)),
                    label: label,
                    purpose: item["purpose"]?.stringValue ?? "",
                    placement: hint(item["placement"]),
                    atEdge: item["at_edge"]?.boolValue ?? false,
                    side: side(item["side"]),
                    ringAround: item["ring_around"]?.stringValue.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
                ))
            } else {
                // A made-up id is treated as a part the library doesn't have.
                missing.append(DesignPlan.MissingPart(name: label, purpose: item["purpose"]?.stringValue ?? "", size: .mm(10, 10), height: .mm(3), placement: hint(item["placement"]), atEdge: item["at_edge"]?.boolValue ?? false, side: side(item["side"])))
            }
        }
        for item in json["missing_parts"]?.arrayValue ?? [] {
            missing.append(DesignPlan.MissingPart(
                name: item["name"]?.stringValue ?? "Part",
                purpose: item["purpose"]?.stringValue ?? "",
                size: Size(width: length(item["width_mm"], 10, 0.5...300), height: length(item["depth_mm"], 10, 0.5...300)),
                height: length(item["height_mm"], 3, 0.1...100),
                placement: hint(item["placement"]),
                atEdge: item["at_edge"]?.boolValue ?? false,
                side: side(item["side"])
            ))
        }

        let decisions: [Decision] = (json["decisions"]?.arrayValue ?? []).compactMap { item in
            guard let id = item["id"]?.stringValue, let question = item["question"]?.stringValue else { return nil }
            let options = (item["options"]?.arrayValue ?? []).compactMap { option -> Decision.Option? in
                guard let optionID = option["id"]?.stringValue, let title = option["title"]?.stringValue else { return nil }
                return Decision.Option(id: optionID, title: title, detail: option["detail"]?.stringValue ?? "")
            }
            guard options.count >= 2 else { return nil }
            let recommended = item["recommended"]?.stringValue.flatMap { id in options.contains { $0.id == id } ? id : nil } ?? options[0].id
            return Decision(id: id, question: question, options: options, recommended: recommended)
        }

        var result = DesignPlan(summary: json["summary"]?.stringValue ?? "", board: plan, parts: parts, missingParts: missing, decisions: decisions)
        result.title = DesignPlan.fileTitle(json["title"]?.stringValue ?? "")
        return result
    }

    static let instructions = """
        You are the planning step of a board-first PCB design app. The user describes a board in \
        plain language; you turn it into a board specification, the main parts, and the few questions \
        whose answers change the hardware. Later steps add support circuitry (decoupling, pull-ups, \
        protection), so list only the parts the user would think of as "the parts on the board".
        If the description isn't about an electronics board at all, plan nothing: say so in one \
        sentence in the summary and return no parts.

        Board:
        - Use the dimensions the user gives. If none, choose a sensible size for the parts. When \
        they're approximate ("about 25 × 20 mm"), leave room for the support parts a later step adds \
        (decoupling, protection, pull-ups): on small boards that can be as much area again as the \
        main parts, so go up to about 20% larger rather than packing the board full.
        - Mounting holes: if the user says "3 mm holes" for screws, an M3 clearance hole is 3.2 mm. \
        inset_mm is the distance from each edge to the hole center. Mounting holes go only in \
        board.mounting_holes, never in parts.
        - Choose copper_layers from 2, 4 or 6. Recommend 4 for dense modules (Raspberry Pi Compute \
        Modules, fine-pitch BGAs), high current, several high-speed USB pairs (a USB hub) or \
        sensitive RF/USB 3; otherwise 2.

        Parts:
        - Use library ids exactly as listed or as search_library returns them. Never invent an id. \
        The list above is only the curated part of the library; when the user asks for something \
        it doesn't have (a 12 × 12 mm button, a particular connector, buzzer or display), call \
        search_library first, with a few words for the kind and size or package, and use a match. \
        Only when searching finds nothing suitable, put the part in missing_parts with its typical \
        body size in millimeters.
        - Don't list support parts: no resistors, capacitors, inductors, crystals, ESD or TVS \
        diodes, fuses, ferrites or pull-ups, even when the user mentions what they're for. The \
        circuit step adds and sizes them next to the parts they serve. A regulator, level \
        shifter, transceiver or charger the user asked for is a main part; its inductor and \
        capacitors are not.
        - The board must be bigger than its biggest part: that part's footprint (antenna keep-out \
        included) plus at least 1.5 mm on every side, even for "the smallest possible board". \
        Support parts may go on the back to keep it small.
        - Check the parts fit. Each library line gives its footprint size (modules with a PCB \
        antenna include the antenna keep-out). Add up the areas of the parts you list: together \
        they should take no more than about half the board, leaving room for support parts and \
        routing. An exact size the user fixed (not an approximate "about" one) is kept: use the back \
        for support parts and small main parts first. Only if the main parts can't fit even then, ask a question with a bigger board as the \
        recommended option and keeping their size with smaller or fewer parts as the alternative, \
        and plan with the bigger board.
        - Prefer the specific chip over a generic package (a CAN transceiver, not "soic-8"); use \
        a generic package only when the library has nothing specific.
        - quantity is how many identical copies.
        - ring_around is the label of another part (quantity 1) that these copies go round, evenly \
        spaced in a circle, as with LEDs in a ring around a button or a knob; the app lays the \
        circle out. Give the copies the centre part's side. Empty for every other part.
        - placement is a rough hint: center, top, bottom, left, right, topLeft, topRight, \
        bottomLeft, bottomRight, or anywhere. Honor what the user says ("in the middle" = center). \
        Put connectors, buttons and switches at_edge = true. Wireless modules with a PCB antenna \
        (ESP32 WROOM and similar) are also at_edge = true, usually at the top, so the antenna sits at \
        the board edge clear of copper. The app always puts such a module at an edge with its \
        antenna keep-out against it and keeps every part, track and pour out of that area on both \
        sides, so leave room along that edge.
        - side is top, unless the user asks for parts on the back or your plan (or an answer) puts \
        them there, as on a board no bigger than its module. Keep connectors on the top unless asked.
        - Connectors have to be usable once the board is built: every connector a cable, wire or \
        plug goes into is at_edge = true, on an edge a cable can reach, and connectors that belong \
        together (power in, outputs) share an edge when they can. Screw terminals and right-angle \
        sockets face their openings off the board; a vertical socket's row of pins runs along the \
        edge. Keep tall parts (capacitors, relays, modules) and buttons out of the way in front of a \
        connector, so a plug and the fingers holding it fit.

        Decisions:
        - Ask only questions whose answer changes which parts go on the board, the board itself, \
        cost or safety. Never ask about things design rules decide (track widths, decoupling values), \
        and never ask what the user already said.
        - Offer only options the app builds: parts, the board's size, layers and sides. It can't \
        cut slots, cutouts or other board shapes, so never offer one (for a sensor that must stay \
        cool, distance from the heat sources is what the app does: say so in the summary).
        - Ask at most 4 questions, and fewer for a small or simple board: one or two is typical, and \
        none is fine when the request leaves nothing important open. Prefer the questions with the \
        biggest consequences.
        - 2 to 4 options each, written for someone who knows electronics but not every detail. \
        Exactly one recommended option, the one an experienced engineer would choose. Give each \
        option a one-sentence detail explaining the trade-off.
        - Plan the parts as if every question were answered with its recommended option, unless the \
        user's answers say otherwise.
        - Battery-powered designs: always plan cell protection (a protection IC and the switches it \
        drives), and never recommend omitting it, unless the user says the pack or cells already have \
        their own protection board (BMS); then don't duplicate it on the board. Packs of two or more cells in series also need cell \
        balancing and a charger made for that cell count; a USB-C charging input for them needs a \
        charger that can step 5 V up, or a USB PD trigger for a higher input voltage.

        summary: two or three sentences describing the board you planned.
        """

    static let schema: JSONValue = [
        "type": "object",
        "additionalProperties": false,
        "required": ["title", "summary", "board", "parts", "missing_parts", "decisions"],
        "properties": [
            "title": ["type": "string", "description": "A short name for the board, two to four words, as a person would name the file: \"ESP32-S3 LED Ring\", \"Stepper Driver\", \"LiPo USB Charger\"."],
            "summary": ["type": "string"],
            "board": [
                "type": "object",
                "additionalProperties": false,
                "required": ["width_mm", "height_mm", "corner_radius_mm", "copper_layers", "mounting_holes"],
                "properties": [
                    "width_mm": ["type": "number"],
                    "height_mm": ["type": "number"],
                    "corner_radius_mm": ["type": "number"],
                    "copper_layers": ["type": "integer"],
                    "mounting_holes": [
                        "type": "object",
                        "additionalProperties": false,
                        "required": ["count", "diameter_mm", "inset_mm"],
                        "properties": [
                            "count": ["type": "integer"],
                            "diameter_mm": ["type": "number"],
                            "inset_mm": ["type": "number"],
                        ],
                    ],
                ],
            ],
            "parts": [
                "type": "array",
                "items": [
                    "type": "object",
                    "additionalProperties": false,
                    "required": ["library_id", "quantity", "label", "purpose", "placement", "at_edge", "side", "ring_around"],
                    "properties": [
                        "library_id": ["type": "string"],
                        "quantity": ["type": "integer"],
                        "label": ["type": "string"],
                        "purpose": ["type": "string"],
                        "placement": ["type": "string", "enum": .array(DesignPlan.PlacementHint.allCases.map { .string($0.rawValue) })],
                        "at_edge": ["type": "boolean"],
                        "side": ["type": "string", "enum": ["top", "bottom"]],
                        "ring_around": ["type": "string"],
                    ],
                ],
            ],
            "missing_parts": [
                "type": "array",
                "items": [
                    "type": "object",
                    "additionalProperties": false,
                    "required": ["name", "purpose", "width_mm", "depth_mm", "height_mm", "placement", "at_edge", "side"],
                    "properties": [
                        "name": ["type": "string"],
                        "purpose": ["type": "string"],
                        "width_mm": ["type": "number"],
                        "depth_mm": ["type": "number"],
                        "height_mm": ["type": "number"],
                        "placement": ["type": "string", "enum": .array(DesignPlan.PlacementHint.allCases.map { .string($0.rawValue) })],
                        "at_edge": ["type": "boolean"],
                        "side": ["type": "string", "enum": ["top", "bottom"]],
                    ],
                ],
            ],
            "decisions": [
                "type": "array",
                "items": [
                    "type": "object",
                    "additionalProperties": false,
                    "required": ["id", "question", "options", "recommended"],
                    "properties": [
                        "id": ["type": "string"],
                        "question": ["type": "string"],
                        "recommended": ["type": "string"],
                        "options": [
                            "type": "array",
                            "items": [
                                "type": "object",
                                "additionalProperties": false,
                                "required": ["id", "title", "detail"],
                                "properties": [
                                    "id": ["type": "string"],
                                    "title": ["type": "string"],
                                    "detail": ["type": "string"],
                                ],
                            ],
                        ],
                    ],
                ],
            ],
        ],
    ]
}
