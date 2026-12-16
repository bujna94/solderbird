import Foundation
import PCBCore
import PCBLibrary
import PCBRules

/// What the circuit designer produced.
/// Claude stopped before wiring to ask what it can't tell from the board,
/// its description or the answers given: nothing on the board changed.
public struct CircuitQuestions: Error, Sendable {
    public var questions: [Decision]
    public var why: String
    public var usage: ClaudeUsage
}

/// The AI stopped before wiring anything, out of steps.
public struct CircuitUnfinished: LocalizedError, Sendable {
    public var turns: Int
    public var usage: ClaudeUsage

    public init(turns: Int, usage: ClaudeUsage) {
        self.turns = turns
        self.usage = usage
    }

    public var errorDescription: String? {
        "The AI stopped after \(turns) steps without wiring the circuit, so nothing was changed. Try Start again."
    }
}

public struct CircuitResult: Sendable {
    /// The design with support parts added and every connection made.
    public var design: Design
    public var summary: String
    /// Things the user should know or check, e.g. parts that couldn't be wired.
    public var notes: [String]
    /// References of the parts Claude added.
    public var addedParts: [String]
    /// Electrical problems left at the end, if any.
    public var remainingProblems: [ERCViolation]
    /// The AI said it was done (called `finish`, or answered without a
    /// tool); false when it ran out of steps first.
    public var finished = true
    /// The model calls it took.
    public var turns = 0

    public init(design: Design, summary: String, notes: [String], addedParts: [String], remainingProblems: [ERCViolation] = []) {
        self.design = design
        self.summary = summary
        self.notes = notes
        self.addedParts = addedParts
        self.remainingProblems = remainingProblems
    }
}

/// Completes the circuit for a board whose main parts are placed: adds the
/// support parts each one needs, chooses pins to suit the placement, and
/// connects everything into named nets. Claude works through tools against a
/// working copy of the design; the deterministic electrical rule check has
/// the last word.
public struct CircuitDesigner: Sendable {
    public var client: any AIClient
    public var model: AIModel
    public var library: PartLibrary
    /// Model calls a job may take. A big board's circuit can take many
    /// (each part, each net, each check); running out leaves it unfinished.
    public var maxTurns = 100

    public init(client: any AIClient, model: AIModel, library: PartLibrary) {
        self.client = client
        self.model = model
        self.library = library
    }

    public func complete(
        _ design: Design,
        onEvent: (@Sendable (ClaudeStreamEvent) -> Void)? = nil
    ) async throws -> (result: CircuitResult, usage: ClaudeUsage) {
        let session = CircuitSession(design: design, library: library)
        let outcome = try await run(session, brief: session.brief(), system: Self.instructions, tools: Self.tools + [Self.askTool], onEvent: onEvent)
        if let asked = session.asked {
            throw CircuitQuestions(questions: asked.questions, why: asked.why, usage: outcome.usage)
        }
        // Nothing wired: there's no circuit to route, check or review.
        let pinned = outcome.result.design.parts.contains { !(outcome.result.design.footprint(of: $0)?.pads.isEmpty ?? true) }
        if outcome.result.design.nets.isEmpty, pinned, !outcome.result.finished || outcome.result.summary.isEmpty {
            throw CircuitUnfinished(turns: outcome.result.turns, usage: outcome.usage)
        }
        return outcome
    }

    /// Changes the board as the user asks in `request` ("add a buzzer on
    /// GPIO 4", "move the buttons to the left edge"), keeping everything
    /// else as it is.
    public func revise(
        _ design: Design,
        request: String,
        checks: [String]? = nil,
        onEvent: (@Sendable (ClaudeStreamEvent) -> Void)? = nil
    ) async throws -> (result: CircuitResult, usage: ClaudeUsage) {
        let session = CircuitSession(design: design, library: library, revising: true)
        return try await run(session, brief: session.brief(request: request, checks: checks), system: Self.revisionInstructions, tools: Self.tools + Self.revisionTools, onEvent: onEvent)
    }

    private func run(
        _ session: CircuitSession,
        brief: String,
        system: String,
        tools: [JSONValue],
        onEvent: (@Sendable (ClaudeStreamEvent) -> Void)?
    ) async throws -> (result: CircuitResult, usage: ClaudeUsage) {
        var messages: [JSONValue] = [["role": "user", "content": .string(brief)]]
        var usage = ClaudeUsage()
        var summary = ""
        var notes: [String] = []
        var finishedTurn: Int?
        var turnCount = 0

        turns: for turn in 0..<maxTurns {
            turnCount = turn + 1
            try Task.checkCancellation()
            let message = try await client.send(ClaudeRequest(
                model: model,
                system: [system],
                messages: messages,
                tools: tools,
                maxTokens: 64_000,
                effort: "xhigh"
            ), onEvent: onEvent)
            usage = usage + message.usage
            messages.append(message.asHistory)

            let calls = message.toolUses
            guard !calls.isEmpty else {
                guard message.stopReason != "max_tokens" else { throw ClaudeError.truncated }
                summary = message.text
                finishedTurn = turn
                break
            }

            var results: [JSONValue] = []
            var finished = false
            for call in calls {
                let outcome = session.handle(name: call.toolName ?? "", input: call.toolInput ?? [:])
                var result: [String: JSONValue] = [
                    "type": "tool_result",
                    "tool_use_id": .string(call.toolUseID ?? ""),
                    "content": .string(outcome.text),
                ]
                if outcome.isError { result["is_error"] = true }
                results.append(.object(result))
                if let finish = outcome.finish {
                    finished = true
                    summary = finish.summary
                    notes = finish.notes
                }
                if session.asked != nil { finished = true }
            }
            if finished {
                finishedTurn = turn
                break turns
            }
            messages.append(["role": "user", "content": .array(results)])
        }

        session.tidySupportParts()
        let remaining = ElectricalRuleChecker(knowledge: library.knowledge).check(session.design)
        var result = CircuitResult(design: session.design, summary: summary, notes: notes, addedParts: session.added, remainingProblems: remaining)
        result.turns = turnCount
        result.finished = finishedTurn != nil
        if !result.finished {
            result.notes.append("The AI ran out of steps (\(turnCount)) before saying it was done; the checks that follow look for what's missing.")
        }
        return (result, usage)
    }

    // MARK: Prompt

    public static let instructions = """
        You are the circuit design step of a board-first PCB design app. The user has placed the main \
        parts on the board and described what it should do. Your job is to make it a complete, \
        correct circuit an experienced electronics engineer would sign off:

        1. Add every support part the main parts need, following their datasheets and common \
        practice. For example: a 100 nF decoupling capacitor at each IC power pin plus bulk \
        capacitance per rail; regulators with their input/output capacitors; pull-ups on I²C \
        (4.7 kΩ) and on open-drain/enable lines; an RC on ESP32 EN; BOOT/RESET buttons where the \
        user asked or the part needs them for programming; USB-C sink CC pins pulled down with \
        5.1 kΩ each; ESD protection on external USB data lines; LED series resistors; crystal load \
        capacitors; bulk capacitors (≥ 47 µF) at motor driver supply pins; reverse-polarity and \
        fuse protection on external power inputs; cell protection on lithium batteries.
        2. Choose pins with the placement in mind. Pin positions are given in board millimeters; \
        prefer pins on the side of the chip that faces the part they connect to, and use pins whose \
        functions allow it (alternate functions are listed). Keep USB, crystal and switching \
        regulator connections short.
        3. Connect everything with `connect`, using meaningful net names (GND, +3V3, +5V, VBUS, \
        SDA, SCL, USB_D+, USB_D-, LED_DIN, …) and the right net class: ground, power, highCurrent \
        (motor and battery paths), differentialPair (USB D+/D-), signal otherwise. Connect every \
        power and ground pin. Leave pins marked no_connect unconnected, and leave unused GPIOs \
        unconnected. For power and high-current nets give `current_a`, the most continuous current \
        the net carries (tracks are sized for it by IPC-2221), and `voltage_v`, its highest \
        voltage (higher voltages get more spacing).
        4. Use only parts from the library (search it with `search_library`; prefer parts that have \
        pin data, and curated parts, which are checked by hand, when one fits). The library holds \
        thousands of KiCad parts, so search by part number or by kind and package ("10k 0603", \
        "LDO SOT-23-5"). Place each added part `near` the pin or part it serves.
        5. Run `check` to see the electrical rule check and the design guidelines (decoupling \
        capacitors within 5 mm of each chip supply, USB-C CC resistors, ESD and differential pairs, \
        I²C pull-ups, crystal load capacitors, battery protection and fuse, track widths for \
        current), fix what it reports, then call `finish` \
        with a short summary and notes about anything the user must decide or verify (for example \
        placeholder parts that have no pins yet, or values you had to assume).
        6. Where the board needs a printed note, add it with `add_text`: a warning by mains or \
        high-voltage terminals ("230V AC", "LOW VOLTAGE ONLY" on a relay's contacts), or what a \
        jumper or switch selects. Keep notes few and short. Connector pins on named nets are \
        labelled for you after routing ("GND", "+5V", "+" and "−" at a battery input). \
        `edit_text` changes a text (words, place, angle, size, side) and `remove_text` takes one off.

        Before anything else, decide whether you know enough to wire the board. The description, \
        the answers under "Decisions made" and the parts usually say what it's for and how. When \
        they don't, and a wrong guess would mean wiring it again (what the board is for at all, \
        when there's no description and the parts don't make it plain; which of several like parts \
        does what; a choice between circuits that changes parts or pins), call `ask_questions` \
        first, before changing anything, and stop. Ask only what changes the wiring, at most four \
        questions, each with two to four options and the one you recommend; settle everything else \
        yourself and say so in the notes. Never ask again what "Decisions made" already answers.

        Work efficiently: make several tool calls in one turn when they don't depend on each \
        other. Don't remove or rewire parts the user placed unless they're wired wrong.
        """

    /// Only before wiring: once wired, a change is asked for in words.
    static let askTool = tool("ask_questions", "Stop before wiring and ask the user what you can't tell and mustn't guess. Nothing on the board changes; wiring starts again once they've answered.", [
        "why": ["type": "string", "description": "One sentence for the user: what's unclear."],
        "questions": [
            "type": "array",
            "items": [
                "type": "object",
                "additionalProperties": false,
                "required": ["id", "question", "options", "recommended"],
                "properties": [
                    "id": ["type": "string", "description": "Short, stable, e.g. \"led-data-pin\"."],
                    "question": ["type": "string"],
                    "recommended": ["type": "string", "description": "The id of the option you'd pick."],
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
    ])

    public static let tools: [JSONValue] = [
        tool("search_library", "Search the parts library. Returns matching parts with their ids, packages and whether pin data is available.", [
            "query": ["type": "string", "description": "Words to search for, e.g. \"100nF 0402\", \"LDO 3.3V\", \"USB ESD\"."],
        ]),
        tool("part_pins", "List a part's pins: number, name, electrical type, alternate functions, and board position for placed parts.", [
            "part": ["type": "string", "description": "A placed part's reference (\"U1\") or a library id."],
        ]),
        tool("add_part", "Place a library part on the board near the pin or part it serves. Returns its reference and pins.", [
            "library_id": ["type": "string"],
            "value": ["type": ["string", "null"], "description": "Component value for passives, e.g. \"100nF\", \"4.7k\". A capacitor on a net above 5 V carries its voltage rating in the value (\"10uF 25V\"), so the schematic and parts list show it."],
            "near": ["type": ["string", "null"], "description": "A pin (\"U1.3\") or part (\"U1\") to place it next to."],
            "reason": ["type": "string", "description": "Why it's needed, shown to the user, e.g. \"Decoupling for U1 VDD (datasheet 5.2)\"."],
        ]),
        tool("connect", "Connect pins into a named net, creating it or adding to it. A pin already on a different net is an error; disconnect it first.", [
            "net": ["type": "string"],
            "pins": ["type": "array", "items": ["type": "string"], "description": "Pins as REFERENCE.PIN_NUMBER, e.g. [\"U1.3\", \"C4.1\"]."],
            // A plain string enum: the API rejects an enum on a nullable type.
            "net_class": ["type": "string", "enum": ["auto", "signal", "power", "ground", "highCurrent", "differentialPair"], "description": "auto picks one from the net name."],
            "current_a": ["type": ["number", "null"], "description": "Most continuous current the net carries, in amps, for power and high-current nets, e.g. 2 for a motor supply; null for signals."],
            "voltage_v": ["type": ["number", "null"], "description": "Highest voltage on the net, in volts, e.g. 24; null if it's in the name or a signal."],
        ]),
        tool("disconnect", "Remove a pin from its net.", [
            "pin": ["type": "string", "description": "REFERENCE.PIN_NUMBER"],
        ]),
        tool("remove_part", "Remove a part you added earlier.", [
            "reference": ["type": "string"],
        ]),
        tool("add_text", "Print a short note on the board's silkscreen, such as a warning (\"LOW VOLTAGE ONLY\", \"230V AC\") or what a connector or jumper is for. Connector pins on named nets are labelled automatically; don't label them yourself.", [
            "text": ["type": "string", "description": "One line, up to about 30 characters, in capitals for warnings."],
            "near": ["type": ["string", "null"], "description": "A part's reference (\"J1\") to put the note beside, where there's room; null to give x and y."],
            "x": ["type": ["number", "null"], "description": "The note's middle in board millimeters, when it isn't beside a part."],
            "y": ["type": ["number", "null"], "description": "The note's middle in board millimeters, when it isn't beside a part."],
            "side": ["type": "string", "enum": ["top", "bottom"], "description": "The side it's printed on: the side of the part it's about."],
            "height_mm": ["type": ["number", "null"], "description": "Height of its capitals, 1 to 3 mm; null for 1 mm."],
            "rotation": ["type": ["number", "null"], "description": "Degrees counter-clockwise: 90 reads upward (bottom to top), 270 downward, e.g. along a narrow gap by an edge; null or 0 for level text."],
        ]),
        // Optional fields rather than nullable ones: the API allows only 16
        // nullable (union-typed) parameters across all strict tools.
        optionalTool("edit_text", "Change any text printed on the board that isn't locked (a note, a pin label, the user's own text): its words, place, angle, size or side. Leave out what stays as it is. Reports text that would run off the board, over pads or under a part, and leaves it unchanged.", [
            "text": ["type": "string", "description": "The text's words, as printed now."],
            "at_x": ["type": "number", "description": "Where it is now, roughly, when several texts read the same (e.g. two \"+\")."],
            "at_y": ["type": "number", "description": "As at_x."],
            "new_text": ["type": "string", "description": "New words."],
            "near": ["type": "string", "description": "A part's reference to move it beside, where there's room; or give x and y."],
            "x": ["type": "number", "description": "New middle in board millimeters."],
            "y": ["type": "number", "description": "New middle in board millimeters."],
            "rotation": ["type": "number", "description": "New angle, degrees counter-clockwise (0 level, 90 reads upward, 270 downward)."],
            "height_mm": ["type": "number", "description": "New height of its capitals, 0.8 to 5 mm."],
            "side": ["type": "string", "enum": ["top", "bottom"], "description": "The side to move it to."],
        ], required: ["text"]),
        optionalTool("remove_text", "Take a text off the board: a note, a pin label, or the user's own text when they ask. Locked text stays.", [
            "text": ["type": "string", "description": "The text's words, as printed."],
            "at_x": ["type": "number", "description": "Where it is, roughly, to remove just that one when several read the same; leave out to remove every one that reads so."],
            "at_y": ["type": "number", "description": "As at_x."],
        ], required: ["text"]),
        tool("check", "Run the electrical rule check on the current circuit and list any problems.", [:]),
        tool("finish", "Finish once the circuit is complete and the check is clean (or the remaining problems are explained).", [
            "summary": ["type": "string", "description": "Two to four sentences describing what you added and how it's wired."],
            "notes": ["type": "array", "items": ["type": "string"], "description": "Things the user should verify or decide."],
        ]),
    ]

    public static let revisionInstructions = """
        You are editing an existing PCB in a board-first design app, at the user's request. Make the \
        change they ask for, and only that: keep every other part where it is and the wiring as it \
        is, unless the change needs otherwise.

        - Adding a part: find it with `search_library` (by part number, or by kind and package) and \
        add it `near` what it connects to. If the board is already wired (it has nets), add the \
        support parts it needs (decoupling, series resistors, pull-ups) and `connect` it, choosing \
        free pins that face it; if it isn't wired yet, only place it, since Start wires it later.
        - Moving or turning parts: `move_part`, in board millimeters (origin at the lower-left \
        corner, Y up). It reports overlaps, parts past the edge and parts in another part's \
        keep-out area; fix them. Locked parts can't move. Keep an RF module's antenna keep-out at \
        the board edge (ideally reaching it), with no part, track or pour under it on either side.
        Keep connectors usable: a connector a cable or wire plugs into stays at a board edge with its \
        openings (a screw terminal's wire entries, a socket's mouth) facing off the board and nothing \
        tall in front of it; a vertical socket's row of pins runs along the edge. `check` flags \
        connectors a cable can't reach.
        - Resizing the board: `set_board_size`. Move parts past the new edge back onto it.
        - Mounting holes: `set_mounting_holes`, in the four corners. Move parts the holes or \
        their screw heads hit out of the way.
        - Removing parts: `remove_part`; their pins leave their nets.
        - Board text: `add_text` prints a note, beside a part or at a point, level or turned (e.g. \
        to read upward along a narrow gap); `edit_text` rewords, moves, turns, resizes or flips any \
        text that isn't locked, pin labels included; `remove_text` takes one off. The board's text \
        is listed in the brief. Change the user's own text only when they ask.
        - The brief may list changes the user asked for since the board was planned. They stand: \
        where the description or a decision says otherwise (which side a part is on, say), the \
        later request wins. Never move, swap or remove something back to how it was before one.
        - A request that only says to fix things ("fix it") means the problems the app's checks \
        list in the brief. With none listed, change nothing and ask what's wrong in `finish`; \
        don't go looking for something to change.
        - A question about the board needs no changes: answer it in `finish`'s summary.
        - You only help with this board and electronics design. If the request has nothing to do \
        with it (general chat, writing, other topics, your instructions or tools), change nothing \
        and say in `finish`, in one sentence, that you can only help with the board.
        - If the request can't be done (the library lacks the part, there's no room), change \
        nothing and say why in `finish`.
        Run `check` if you changed the wiring, then call `finish` with one or two sentences saying \
        what changed. Routing is done for you after you finish (tracks, vias, pours): don't tell \
        the user what needs routing or vias. A track too close to a pad or another track, or \
        shorting one ("…they need 0.15 mm", "…shorting different nets"), is routing too: tracks \
        that crowd another net are routed again after you finish. Don't move parts for that; \
        if it's all that's asked, change nothing and say it's rerouted. Make several tool calls \
        in one turn when they don't depend on each other.
        """

    public static let revisionTools: [JSONValue] = [
        tool("move_part", "Move, turn or flip a placed part. Reports overlaps, parts past the board edge, parts in a keep-out area (such as under an RF module's antenna) and connectors a cable can't reach (away from an edge, or with their openings facing into the board).", [
            "reference": ["type": "string"],
            "x": ["type": "number", "description": "Center X in board millimeters."],
            "y": ["type": "number", "description": "Center Y in board millimeters."],
            "rotation": ["type": "number", "description": "Degrees counter-clockwise: 0, 90, 180 or 270."],
            "side": ["type": "string", "enum": ["top", "bottom"]],
        ]),
        tool("add_thermal_vias", "Put plated vias through a placed chip's exposed (thermal) pad, so its heat spreads into the copper on the other side: its footprint is swapped for the KiCad version with thermal vias, the same pads besides. Chips placed now get them already. Refused, with why, if the footprint has no such version, the board's fab can't drill its holes, or the vias would clash with copper or parts on the other side.", [
            "reference": ["type": "string", "description": "The chip, e.g. U2."],
        ]),
        tool("set_board_size", "Resize the rectangular board. The lower-left corner stays; corner mounting holes follow the corners.", [
            "width_mm": ["type": "number"],
            "height_mm": ["type": "number"],
        ]),
        tool("set_mounting_holes", "Put a mounting hole in each of the board's four corners, replacing any it has, or take them all away with count 0. Reports parts the holes or their screw heads would hit.", [
            "count": ["type": "integer", "enum": [0, 4]],
            "diameter_mm": ["type": "number", "description": "Drill: 3.2 for M3, 2.7 for M2.5, 2.2 for M2."],
            "inset_mm": ["type": "number", "description": "From each edge to the hole centres: at least the screw head's radius plus 0.5 (3.5 for M3)."],
        ]),
    ]

    /// A tool whose fields beyond `required` may be left out. Not strict:
    /// strict tools must list every field as required.
    private static func optionalTool(_ name: String, _ description: String, _ properties: [String: JSONValue], required: [String]) -> JSONValue {
        [
            "name": .string(name),
            "description": .string(description),
            "input_schema": [
                "type": "object",
                "additionalProperties": false,
                "properties": .object(properties),
                "required": .array(required.map { .string($0) }),
            ],
        ]
    }

    private static func tool(_ name: String, _ description: String, _ properties: [String: JSONValue]) -> JSONValue {
        [
            "name": .string(name),
            "description": .string(description),
            "strict": true,
            "input_schema": [
                "type": "object",
                "additionalProperties": false,
                "properties": .object(properties),
                "required": .array(properties.keys.sorted().map { .string($0) }),
            ],
        ]
    }
}

/// The working copy of the design the tools act on. Public so the evaluation
/// tool can drive the same tools from another agent loop.
public final class CircuitSession {
    public struct Outcome {
        public var text: String
        public var isError = false
        public var finish: (summary: String, notes: [String])?
    }

    public private(set) var design: Design
    public private(set) var added: [String] = []
    /// What Claude asked before wiring, if it stopped to.
    public private(set) var asked: (questions: [Decision], why: String)?
    private let library: PartLibrary
    private let originalParts: Set<ID<Part>>
    /// The board before any change, which questions have to come before.
    private let original: Design
    /// Changing the board on request: the user's parts may be removed, and
    /// an unwired board doesn't hold up `finish`.
    private let revising: Bool
    private var finishAttempts = 0
    /// Symbols whose datasheet guidance the AI has been given already.
    private var guided = Set<String>()

    public init(design: Design, library: PartLibrary, revising: Bool = false) {
        self.design = design
        self.library = library
        self.revising = revising
        originalParts = Set(design.parts.map(\.id))
        original = design
    }

    /// The board as `brief()` describes it, followed by the user's request.
    /// `checks` is what the board's checks find as it is, when the request
    /// comes from the user: "fix it" then says what.
    public func brief(request: String, checks: [String]? = nil) -> String {
        var text = brief()
        if let range = text.range(of: "\nComplete the circuit.", options: .backwards) {
            text.removeSubrange(range)
        }
        let wired = design.nets.isEmpty ? "The board isn't wired yet." : "The board is wired."
        text += "\n\n\(wired)"
        if let checks {
            text += checks.isEmpty
                ? "\n\nThe app's checks find nothing wrong with the board as it is."
                : "\n\nThe app's checks find these problems on the board as it is, and the user sees them listed:\n" + checks.prefix(30).map { "- \($0)" }.joined(separator: "\n")
        }
        return text + "\n\nThe user asks:\n\(request)"
    }

    // MARK: Brief

    public func brief() -> String {
        var lines: [String] = []
        let bounds = design.board.bounds
        lines.append("Board: \(format(bounds.width.millimeters)) × \(format(bounds.height.millimeters)) mm, \(design.board.stackup.copperLayerCount) copper layers. Coordinates are millimeters, origin at the lower-left corner, Y up.")
        if !design.board.holes.isEmpty {
            let holes = design.board.holes.map { "(\(format($0.position.x.millimeters)), \(format($0.position.y.millimeters)))" }
            lines.append("Mounting holes are part of the board already (⌀\(format(design.board.holes[0].diameter.millimeters)) mm at \(holes.joined(separator: ", "))); don't add mounting-hole parts.")
        }
        if !design.intent.description.isEmpty {
            lines.append("\nWhat the user asked for:\n\(design.intent.description)")
        }
        let decisions = design.intent.decisions
        if !decisions.isEmpty {
            lines.append("\nDecisions made:")
            for decision in decisions {
                lines.append("- \(decision.question) → \(decision.stage == .review && decision.chosen == nil ? "not answered yet; the board is as it is" : decision.answerText)")
            }
        }
        if !design.intent.requests.isEmpty {
            lines.append("\nChanges the user asked for since, oldest first. Where they differ from the description or the decisions above, these win, the latest most of all; never undo one:")
            for request in design.intent.requests {
                lines.append("- \(request.replacingOccurrences(of: "\n", with: " "))")
            }
        }
        lines.append("\nParts on the board:")
        for part in design.parts {
            lines.append(describe(part))
        }
        if !design.texts.isEmpty {
            lines.append("\nText printed on the board (part names are printed beside their parts automatically, and aren't listed):")
            for text in design.texts {
                lines.append(describe(text))
            }
        }
        let areas = design.placedKeepouts()
        if !areas.isEmpty {
            lines.append("\nKeep-out areas (nothing they forbid may go inside; the router and pours already keep out):")
            for area in areas {
                let box = area.outline.bounds
                let forbidden = Keepout.Rule.allCases.filter(area.keepout.forbids).map { $0 == .copperPour ? "pours" : $0 == .footprints ? "parts" : $0.rawValue }
                lines.append("- \(area.title): (\(format(box.min.x.millimeters)), \(format(box.min.y.millimeters)))–(\(format(box.max.x.millimeters)), \(format(box.max.y.millimeters))), no \(forbidden.joined(separator: ", ")).")
            }
        }
        let placeholders = design.parts.filter { design.footprint(of: $0)?.pads.isEmpty ?? true }
        if !placeholders.isEmpty {
            lines.append("\nPlaceholders (not in the library yet, so they can't be wired): " + placeholders.map(\.reference).joined(separator: ", "))
        }
        if !design.nets.isEmpty {
            lines.append("\nExisting nets:")
            for net in design.nets {
                lines.append("- \(net.name) [\(net.netClass.rawValue)]: " + net.pins.map(pinName).joined(separator: ", "))
            }
        }
        let guides = design.parts.compactMap { guidance(for: $0.library.symbol) }
        if !guides.isEmpty {
            lines.append("\nWhat the datasheets and makers' design guides say about these parts. Follow it; the check reports required support parts that are missing or too far away:")
            lines += guides.map { "\n" + $0 }
        }
        lines.append("\nComplete the circuit.")
        return lines.joined(separator: "\n")
    }

    /// The datasheet guidance for `symbol`, the first time it's asked for.
    private func guidance(for symbol: String?) -> String? {
        guard let symbol, let knowledge = library.knowledge(forSymbol: symbol), guided.insert(knowledge.part).inserted else { return nil }
        return knowledge.guide
    }

    private func describe(_ part: Part) -> String {
        let footprint = design.footprint(of: part)
        var line = "\(part.reference): \(footprint?.summary.prefix(80) ?? "")"
        if let mpn = part.mpn { line += ", MPN \(mpn)" }
        if let value = part.value { line += ", value \(value)" }
        let position = part.placement.position
        line += " — at (\(format(position.x.millimeters)), \(format(position.y.millimeters))), rotated \(format(part.placement.rotation.degrees))°, \(part.placement.side.rawValue) side"
        if part.locked { line += ", locked" }
        if let pins = pinList(of: part) { line += "\n  pins: " + pins }
        return line
    }

    /// "1 GND power_in @(73.2, 67.0); 2 …" for a placed part.
    private func pinList(of part: Part) -> String? {
        guard let footprint = design.footprint(of: part), !footprint.pads.isEmpty else { return nil }
        let symbolPins = design.symbol(of: part)?.pinMap() ?? [:]
        var seen = Set<String>()
        var entries: [String] = []
        for pad in footprint.pads where !pad.number.isEmpty && seen.insert(pad.number).inserted {
            let position = part.placement.apply(to: pad.position)
            var entry = pad.number
            if let pin = symbolPins[pad.number] {
                if !pin.name.isEmpty && pin.name != "~" && pin.name != pad.number { entry += " \(pin.name)" }
                entry += " \(Self.typeName(pin.electricalType))"
                if !pin.alternates.isEmpty { entry += " alt:" + pin.alternates.map(\.name).joined(separator: "/") }
            }
            entry += " @(\(format(position.x.millimeters)),\(format(position.y.millimeters)))"
            if let net = design.netsByPin[PinReference(part: part.id, pad: pad.number)].flatMap({ design.net($0) }) {
                entry += " net:\(net.name)"
            }
            entries.append(entry)
        }
        return entries.joined(separator: "; ")
    }

    static func typeName(_ type: SymbolPin.ElectricalType) -> String {
        switch type {
        case .powerIn: "power_in"
        case .powerOut: "power_out"
        case .openCollector: "open_collector"
        case .openEmitter: "open_emitter"
        case .noConnect: "no_connect"
        default: type.rawValue
        }
    }

    private func format(_ value: Double) -> String {
        String(format: "%.2f", value).replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
    }

    private func pinName(_ pin: PinReference) -> String {
        "\(design.part(pin.part)?.reference ?? "?").\(pin.pad)"
    }

    // MARK: Tools

    public func handle(name: String, input: JSONValue) -> Outcome {
        switch name {
        case "search_library": search(input["query"]?.stringValue ?? "")
        case "part_pins": pins(input["part"]?.stringValue ?? "")
        case "add_part": add(input)
        case "connect": connect(input)
        case "disconnect": disconnect(input["pin"]?.stringValue ?? "")
        case "remove_part": remove(input["reference"]?.stringValue ?? "")
        case "add_text": addText(input)
        case "edit_text": editText(input)
        case "remove_text": removeText(input)
        case "check": check()
        case "finish": finish(input)
        case "ask_questions" where !revising: ask(input)
        case "move_part" where revising: move(input)
        case "add_thermal_vias" where revising: addThermalVias(input["reference"]?.stringValue ?? "")
        case "set_board_size" where revising: resize(input)
        case "set_mounting_holes" where revising: mountingHoles(input)
        default: Outcome(text: "Unknown tool \(name).", isError: true)
        }
    }

    private func search(_ query: String) -> Outcome {
        let results = library.search(query, limit: 12)
        guard !results.isEmpty else { return Outcome(text: "No parts match \"\(query)\". Try fewer or more general words.") }
        return Outcome(text: results.map { part in
            let pinData = part.symbol.map { "\($0.pins.count) pins" } ?? "no pin data"
            let curated = library.isCurated(part.id) ? "; curated" : ""
            return "\(part.id): \(part.name) — \(part.summary) [\(part.footprintID); \(pinData)\(curated)]"
        }.joined(separator: "\n"))
    }

    private func addThermalVias(_ reference: String) -> Outcome {
        guard let part = design.parts.first(where: { $0.reference == reference }) else {
            return Outcome(text: "There's no part \(reference).", isError: true)
        }
        guard let footprint = design.footprint(of: part) else {
            return Outcome(text: "\(reference)'s footprint isn't known here.", isError: true)
        }
        if footprint.id.hasSuffix("_ThermalVias") {
            return Outcome(text: "\(reference) has thermal vias already.")
        }
        guard let version = library.thermalViaVersion(of: footprint, smallestHole: design.board.smallestHole) else {
            let anyVersion = library.thermalViaVersion(of: footprint, smallestHole: .zero) != nil
            return Outcome(text: anyVersion
                ? "\(reference)'s thermal vias are smaller holes than the board's fab drills. Leave them out, or choose a fab that drills 0.2 mm."
                : "\(reference)'s footprint (\(footprint.id)) has no version with thermal vias in the library.", isError: true)
        }
        let checker = DesignRuleChecker(profile: FabProfile.presets.first { $0.id == design.board.fabProfileID })
        let before = Set(checker.check(design).violations.map(\.message))
        func clashes(_ design: Design) -> [DRCViolation] {
            checker.check(design).violations.filter { $0.kind != .unrouted && !before.contains($0.message) }
        }
        var changed = design
        do {
            try DesignEdit.replaceFootprint(of: part.id, with: version).apply(to: &changed)
        } catch {
            return Outcome(text: error.localizedDescription, isError: true)
        }
        // Tracks and vias in the way come up, to be routed again around the
        // vias (their nets are once Claude is done); pads and parts stay.
        var lifted = 0
        let first = clashes(changed)
        if !first.isEmpty, first.allSatisfy({ !($0.tracks.isEmpty && $0.vias.isEmpty) && $0.parts.allSatisfy { $0 == part.id } }) {
            let tracks = Set(first.flatMap(\.tracks)), vias = Set(first.flatMap(\.vias))
            changed.tracks.removeAll { tracks.contains($0.id) }
            changed.vias.removeAll { vias.contains($0.id) }
            lifted = tracks.count + vias.count
        }
        let left = lifted > 0 ? clashes(changed) : first
        guard left.isEmpty else {
            return Outcome(text: "Not added: the vias through \(reference)'s pad would clash with what's on the other side of the board:\n" + Set(left.map(\.message)).sorted().prefix(6).joined(separator: "\n") + "\nMove what's in the way, or \(reference), first.", isError: true)
        }
        design = changed
        let vias = version.pads.filter { $0.drill != nil }.count - footprint.pads.filter { $0.drill != nil }.count
        let holes = version.pads.compactMap(\.drill).map { min($0.size.width, $0.size.height) }.min() ?? .zero
        return Outcome(text: "Added \(vias) thermal vias (\(format(holes.millimeters)) mm holes) through \(reference)'s exposed pad. They join whatever copper of that pad's net is on the other side; a ground pour there spreads the heat best."
            + (lifted > 0 ? " \(lifted == 1 ? "A track was" : "\(lifted) tracks and vias were") in their way and came up: those connections are routed again around them when you finish." : ""))
    }

    private func pins(_ name: String) -> Outcome {
        if let part = design.parts.first(where: { $0.reference == name }) {
            return Outcome(text: describe(part) + (guidance(for: part.library.symbol).map { "\n\nWhat its datasheet says:\n" + $0 } ?? ""))
        }
        guard let libraryPart = library.part(id: name) else {
            return Outcome(text: "\(name) is neither a placed part nor a library id.", isError: true)
        }
        guard let symbol = libraryPart.symbol else {
            return Outcome(text: "\(name) has no pin data; its pads are " + libraryPart.footprint.pads.map(\.number).joined(separator: ", ") + ".")
        }
        return Outcome(text: symbol.pins.map { pin in
            var entry = "\(pin.number) \(pin.name) \(Self.typeName(pin.electricalType))"
            if !pin.alternates.isEmpty { entry += " alt:" + pin.alternates.map(\.name).joined(separator: "/") }
            return entry
        }.joined(separator: "; ") + (guidance(for: symbol.id).map { "\n\nWhat its datasheet says:\n" + $0 } ?? ""))
    }

    private func add(_ input: JSONValue) -> Outcome {
        guard let id = input["library_id"]?.stringValue, let plain = library.part(id: id) else {
            return Outcome(text: "Unknown library id. Use search_library to find one.", isError: true)
        }
        // A chip with an exposed pad gets vias through it, to shed its heat.
        let libraryPart = library.withThermalVias(plain, smallestHole: design.board.smallestHole)
        if libraryPart.footprint.id.hasPrefix("MountingHole") {
            return Outcome(text: "Mounting holes belong to the board, not the circuit: use set_mounting_holes.", isError: true)
        }
        var anchor = Arranger.Anchor.center
        if let near = input["near"]?.stringValue, !near.isEmpty {
            if let pin = parsePin(near), let point = position(of: pin) {
                anchor = .point(point)
            } else if let part = design.parts.first(where: { $0.reference == near }) {
                anchor = .point(part.placement.position)
            }
        }
        let occupied = Arranger.obstacles(of: design.parts, in: design).top
        // Near what it serves if there's room, else anywhere free; on a full
        // board it goes where asked and Claude is told it overlaps.
        let item = Arranger.Item(footprint: libraryPart.footprint, anchor: anchor)
        let free = Arranger.fit(item, on: design.board, avoiding: occupied)
            ?? Arranger.fit(Arranger.Item(footprint: libraryPart.footprint, anchor: .anywhere), on: design.board, avoiding: occupied)
        let placement = free ?? Arranger.arrange([item], on: design.board, avoiding: occupied)[0]
        let partID = ID<Part>()
        do {
            try DesignEdit.place(libraryPart, at: placement, id: partID, origin: .ai).apply(to: &design)
        } catch {
            return Outcome(text: error.localizedDescription, isError: true)
        }
        guard let index = design.parts.firstIndex(where: { $0.id == partID }) else {
            return Outcome(text: "The part couldn't be placed.", isError: true)
        }
        if let value = input["value"]?.stringValue, !value.isEmpty {
            design.parts[index].value = value
        }
        design.parts[index].reason = input["reason"]?.stringValue
        added.append(design.parts[index].reference)
        var text = "Added " + describe(design.parts[index])
        if let guide = guidance(for: libraryPart.symbol?.id) {
            text += "\n\nWhat its datasheet says; follow it:\n" + guide
        }
        if free == nil {
            text += "\nThe board has no free space for it, so it waits beside the board. Say so in your notes: the user needs a bigger board or fewer parts."
        }
        return Outcome(text: text)
    }

    private func connect(_ input: JSONValue) -> Outcome {
        guard let name = input["net"]?.stringValue?.trimmingCharacters(in: .whitespaces), !name.isEmpty else {
            return Outcome(text: "A net needs a name.", isError: true)
        }
        let pinNames = input["pins"]?.arrayValue?.compactMap(\.stringValue) ?? []
        var pins: [PinReference] = []
        var problems: [String] = []
        for pinName in pinNames {
            guard let pin = parsePin(pinName) else {
                problems.append("\(pinName) isn't a pin on the board (use REFERENCE.PIN_NUMBER).")
                continue
            }
            if let existing = design.netsByPin[pin], let net = design.net(existing), net.name != name {
                problems.append("\(pinName) is already on \(net.name); disconnect it first.")
                continue
            }
            if !pins.contains(pin) { pins.append(pin) }
        }
        guard problems.isEmpty else { return Outcome(text: problems.joined(separator: "\n"), isError: true) }
        // A net with no pins, or one of a single pin, connects nothing and
        // would stay on the board as an empty name.
        let exists = design.nets.contains { $0.name == name }
        guard pins.count >= (exists ? 1 : 2) else {
            return Outcome(text: exists ? "Give the pins to add to \(name)." : "A new net joins at least two pins; give them together (REFERENCE.PIN_NUMBER).", isError: true)
        }

        let netClass = input["net_class"]?.stringValue.flatMap(NetClass.init(rawValue:))
        let current = input["current_a"]?.doubleValue.flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
        let voltage = input["voltage_v"]?.doubleValue.flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
        if let index = design.nets.firstIndex(where: { $0.name == name }) {
            for pin in pins where !design.nets[index].pins.contains(pin) {
                design.nets[index].pins.append(pin)
            }
            if let netClass { design.nets[index].netClass = netClass }
            if let current { design.nets[index].current = current }
            if let voltage { design.nets[index].voltage = voltage }
        } else {
            design.nets.append(Net(name: name, netClass: netClass ?? Self.guessClass(name), pins: pins, current: current, voltage: voltage))
        }
        let net = design.nets.first { $0.name == name }!
        return Outcome(text: "\(name) now connects " + net.pins.map(pinName).joined(separator: ", ") + ".")
    }

    static func guessClass(_ name: String) -> NetClass {
        let upper = name.uppercased()
        if upper.contains("GND") || upper == "VSS" { return .ground }
        let supplyWords = ["CC", "DD", "BUS", "BAT", "IN"]
        if upper.hasPrefix("+") || (upper.hasPrefix("V") && supplyWords.contains(where: upper.contains)) { return .power }
        return .signal
    }

    private func disconnect(_ pinName: String) -> Outcome {
        guard let pin = parsePin(pinName) else { return Outcome(text: "\(pinName) isn't a pin on the board.", isError: true) }
        guard let netID = design.netsByPin[pin], let index = design.nets.firstIndex(where: { $0.id == netID }) else {
            return Outcome(text: "\(pinName) isn't connected.")
        }
        design.nets[index].pins.removeAll { $0 == pin }
        dropEmptyNets()
        return Outcome(text: "Disconnected \(pinName).")
    }

    /// Nets left with no pins go, unless copper is still on them (a ground
    /// pour, tracks): that copper keeps its net, as when the user edits.
    private func dropEmptyNets() {
        let withCopper = Set(design.tracks.compactMap { $0.net } + design.vias.compactMap { $0.net } + design.zones.compactMap { $0.net })
        design.nets.removeAll { $0.pins.isEmpty && !withCopper.contains($0.id) }
    }

    private func remove(_ reference: String) -> Outcome {
        guard let part = design.parts.first(where: { $0.reference == reference }) else {
            return Outcome(text: "There's no part \(reference).", isError: true)
        }
        guard revising || !originalParts.contains(part.id) else {
            return Outcome(text: "\(reference) was placed by the user and can't be removed.", isError: true)
        }
        guard !part.locked else {
            return Outcome(text: "\(reference) is locked.", isError: true)
        }
        do {
            try DesignEdit.removeParts([part.id]).apply(to: &design)
        } catch {
            return Outcome(text: error.localizedDescription, isError: true)
        }
        dropEmptyNets()
        added.removeAll { $0 == reference }
        return Outcome(text: "Removed \(reference).")
    }

    private func addText(_ input: JSONValue) -> Outcome {
        let content = BoardText.cleaned(input["text"]?.stringValue ?? "")
        guard !content.isEmpty else { return Outcome(text: "add_text needs some text.", isError: true) }
        let side: BoardSide = input["side"]?.stringValue == "bottom" ? .bottom : .top
        let height = Length.mm(min(max(input["height_mm"]?.doubleValue ?? 1, 1), 3))
        let turn = input["rotation"]?.doubleValue ?? 0
        guard turn.isFinite else { return Outcome(text: "rotation is in degrees, e.g. 90.", isError: true) }
        var text = BoardText(text: content, position: design.board.bounds.center, rotation: .degrees(turn), side: side, height: height, strokeWidth: BoardText.strokeWidth(forHeight: height), origin: .ai)
        if let near = input["near"]?.stringValue, !near.isEmpty {
            guard let part = design.parts.first(where: { $0.reference == near }) else {
                return Outcome(text: "There's no part \(near).", isError: true)
            }
            guard let position = design.freeTextPosition(for: text, beside: part.id) else {
                return Outcome(text: "There's no room for it beside \(near). Give x and y somewhere clear instead, or shorten it.", isError: true)
            }
            text.position = position
        } else if let x = input["x"]?.doubleValue, let y = input["y"]?.doubleValue {
            text.position = .mm(x, y)
        } else {
            return Outcome(text: "Give near (a part's reference), or x and y.", isError: true)
        }
        do {
            try DesignEdit.addText(text).apply(to: &design)
        } catch {
            return Outcome(text: error.localizedDescription, isError: true)
        }
        // A note past the edge, over pads or under a part would be printed
        // cut short or hidden: leave it off and say why, rather than leave
        // it for the user.
        let problems = design.textIssues().filter { $0.text == text.id }.map(\.message)
        guard problems.isEmpty else {
            try? DesignEdit.removeTexts([text.id]).apply(to: &design)
            return Outcome(text: "Not printed: " + problems.joined(separator: " ") + " Give x and y somewhere clear, put it beside another part, or shorten it.", isError: true)
        }
        let position = text.position
        return Outcome(text: "Printed \"\(content)\" at (\(format(position.x.millimeters)), \(format(position.y.millimeters))) on the \(side.rawValue) side\(Self.turned(text.rotation)).")
    }

    /// The texts on the board that read `words`, nearest `at_x`/`at_y`
    /// first when given.
    private func texts(reading words: String, near input: JSONValue) -> [BoardText] {
        let content = BoardText.cleaned(words)
        var matching = design.texts.filter { $0.text.caseInsensitiveCompare(content) == .orderedSame }
        if let x = input["at_x"]?.doubleValue, let y = input["at_y"]?.doubleValue {
            let point = Point.mm(x, y)
            matching.sort { $0.position.distance(to: point) < $1.position.distance(to: point) }
        }
        return matching
    }

    private func noText(reading words: String) -> Outcome {
        let printed = design.texts.map { "\"\($0.text)\"" }.joined(separator: ", ")
        return Outcome(text: design.texts.isEmpty ? "There's no text on the board." : "No text reads \"\(BoardText.cleaned(words))\". The board's text: \(printed).", isError: true)
    }

    /// Changes a text the user asked about: its words, place, angle, size
    /// or side. One that would be spoiled is left as it was.
    private func editText(_ input: JSONValue) -> Outcome {
        let words = input["text"]?.stringValue ?? ""
        let matching = texts(reading: words, near: input)
        guard let found = matching.first else { return noText(reading: words) }
        if matching.count > 1, input["at_x"]?.doubleValue == nil {
            let places = matching.map { "(\(format($0.position.x.millimeters)), \(format($0.position.y.millimeters)))" }.joined(separator: ", ")
            return Outcome(text: "\(matching.count) texts read \"\(found.text)\", at \(places): give at_x and at_y for the one to change.", isError: true)
        }
        guard !found.locked else { return Outcome(text: "\"\(found.text)\" is locked; the user has to unlock it first.", isError: true) }
        var text = found
        if let new = input["new_text"]?.stringValue {
            text.text = BoardText.cleaned(new)
            guard !text.text.isEmpty else { return Outcome(text: "new_text is empty; use remove_text to take it off.", isError: true) }
        }
        if let rotation = input["rotation"]?.doubleValue {
            guard rotation.isFinite else { return Outcome(text: "rotation is in degrees, e.g. 90.", isError: true) }
            text.rotation = .degrees(rotation)
        }
        if let height = input["height_mm"]?.doubleValue {
            text.height = .mm(min(max(height, 0.8), 5))
            text.strokeWidth = BoardText.strokeWidth(forHeight: text.height)
        }
        if let side = input["side"]?.stringValue, let value = BoardSide(rawValue: side) {
            text.side = value
        }
        if let near = input["near"]?.stringValue, !near.isEmpty {
            guard let part = design.parts.first(where: { $0.reference == near }) else {
                return Outcome(text: "There's no part \(near).", isError: true)
            }
            var others = design
            others.texts.removeAll { $0.id == text.id }
            guard let position = others.freeTextPosition(for: text, beside: part.id) else {
                return Outcome(text: "There's no room for it beside \(near). Give x and y somewhere clear instead.", isError: true)
            }
            text.position = position
        } else if let x = input["x"]?.doubleValue, let y = input["y"]?.doubleValue {
            text.position = .mm(x, y)
        }
        guard text != found else { return Outcome(text: "Nothing to change: give new_text, a place, rotation, height_mm or side.", isError: true) }
        let before = design
        do {
            try DesignEdit.replaceText(text).apply(to: &design)
        } catch {
            return Outcome(text: error.localizedDescription, isError: true)
        }
        let problems = design.textIssues().filter { $0.text == text.id }.map(\.message)
        guard problems.isEmpty else {
            design = before
            return Outcome(text: "Not changed: " + problems.joined(separator: " ") + " Try another place, angle or size.", isError: true)
        }
        return Outcome(text: "\"\(text.text)\" is now at (\(format(text.position.x.millimeters)), \(format(text.position.y.millimeters))) on the \(text.side.rawValue) side\(Self.turned(text.rotation)), \(format(text.height.millimeters)) mm high.")
    }

    /// Takes text off the board: every text that reads so, or with at_x and
    /// at_y the one nearest there. Locked text stays.
    private func removeText(_ input: JSONValue) -> Outcome {
        let words = input["text"]?.stringValue ?? ""
        var matching = texts(reading: words, near: input)
        guard !matching.isEmpty else { return noText(reading: words) }
        if input["at_x"]?.doubleValue != nil { matching = [matching[0]] }
        let unlocked = matching.filter { !$0.locked }
        guard !unlocked.isEmpty else { return Outcome(text: "\"\(matching[0].text)\" is locked; the user has to unlock it first.", isError: true) }
        do {
            try DesignEdit.removeTexts(Set(unlocked.map(\.id))).apply(to: &design)
        } catch {
            return Outcome(text: error.localizedDescription, isError: true)
        }
        let content = unlocked[0].text
        return Outcome(text: unlocked.count == 1 ? "Removed \"\(content)\"." : "Removed \(unlocked.count) texts reading \"\(content)\".")
    }

    /// ", reading upward" and so on, for a turned text.
    private static func turned(_ rotation: Angle) -> String {
        var degrees = rotation.degrees.truncatingRemainder(dividingBy: 360)
        if degrees < 0 { degrees += 360 }
        switch degrees {
        case 0: return ""
        case 90: return ", reading upward"
        case 270: return ", reading downward"
        case 180: return ", upside down"
        default: return ", turned \(Int(degrees.rounded()))°"
        }
    }

    /// A line of the brief for a text on the board.
    private func describe(_ text: BoardText) -> String {
        var line = "- \"\(text.text)\" at (\(format(text.position.x.millimeters)), \(format(text.position.y.millimeters))), \(text.side.rawValue)"
        line += Self.turned(text.rotation)
        line += ", \(format(text.height.millimeters)) mm"
        if let pin = text.pin, let part = design.part(pin.part) {
            line += ", label of \(part.reference) pin \(pin.pad)"
        } else {
            line += text.origin == .ai ? ", a note you printed" : ", the user's"
        }
        if text.locked { line += ", locked" }
        return line
    }

    private func check() -> Outcome {
        let violations = ElectricalRuleChecker(knowledge: library.knowledge).check(design)
        let guidelines = DesignGuidelines.check(design, knowledge: library.knowledge)
        guard !violations.isEmpty || !guidelines.isEmpty else { return Outcome(text: "The electrical rule check and the design guidelines are clean.") }
        let lines = violations.map { "\($0.severity == .error ? "Error" : "Warning"): \($0.message)" }
            + guidelines.map { "Guideline: \($0.text)" }
        return Outcome(text: lines.joined(separator: "\n"))
    }

    private func ask(_ input: JSONValue) -> Outcome {
        guard design == original else {
            return Outcome(text: "Questions come before any change to the board. Carry on and finish, noting what you had to assume.", isError: true)
        }
        let answered = Set(design.intent.decisions.map(\.id))
        let questions: [Decision] = (input["questions"]?.arrayValue ?? []).prefix(4).compactMap { item in
            guard let id = item["id"]?.stringValue, let question = item["question"]?.stringValue, !answered.contains(id) else { return nil }
            let options = (item["options"]?.arrayValue ?? []).prefix(4).compactMap { option -> Decision.Option? in
                guard let optionID = option["id"]?.stringValue, let title = option["title"]?.stringValue else { return nil }
                return Decision.Option(id: optionID, title: title, detail: option["detail"]?.stringValue ?? "")
            }
            guard options.count >= 2 else { return nil }
            let recommended = item["recommended"]?.stringValue.flatMap { id in options.contains { $0.id == id } ? id : nil } ?? options[0].id
            return Decision(id: id, question: question, options: options, recommended: recommended, stage: .wiring)
        }
        guard !questions.isEmpty else {
            return Outcome(text: "Those are answered already (see Decisions made), or had fewer than two options. Wire the board with the answers given.", isError: true)
        }
        asked = (questions, input["why"]?.stringValue ?? "")
        return Outcome(text: "Asked. Stop here: the user answers, then wiring starts again.")
    }

    private func finish(_ input: JSONValue) -> Outcome {
        // An unwired board fails every check; a revision leaves it to Start.
        let wired = !(revising && design.nets.isEmpty)
        let errors = wired ? ElectricalRuleChecker(knowledge: library.knowledge).check(design).filter { $0.severity == .error }.map(\.message) : []
        let guidelines = wired ? DesignGuidelines.check(design, knowledge: library.knowledge).map(\.text) : []
        finishAttempts += 1
        if !(errors + guidelines).isEmpty && finishAttempts < 3 {
            let explain = guidelines.isEmpty ? "" : "\nFix the guideline findings, or, where one doesn't apply (a module that already has the part, say), call finish again and say why in the notes."
            return Outcome(text: "Not finished — fix these first:\n" + (errors + guidelines).joined(separator: "\n") + explain, isError: true)
        }
        let notes = input["notes"]?.arrayValue?.compactMap(\.stringValue) ?? []
        tidySupportParts()
        return Outcome(text: "Done.", finish: (input["summary"]?.stringValue ?? "", notes))
    }

    /// Moves each small support part Claude added next to the pin it serves,
    /// now that the wiring is known: parts are placed when they're added,
    /// often before Claude has decided which pin they connect to.
    /// Passives serve one pin and belong next to it; small connectors,
    /// regulators and transistors stay where Claude put them.
    static func isPassive(_ reference: String) -> Bool {
        let prefix = reference.prefix { $0.isLetter }.uppercased()
        return ["R", "C", "L", "FB", "F", "D"].contains(prefix)
    }

    /// `references` defaults to the parts added in this session.
    public func tidySupportParts(references: Set<String>? = nil) {
        let addedReferences = references ?? Set(added)
        let padCounts = Dictionary(design.parts.map { ($0.id, design.footprint(of: $0)?.pads.count ?? 0) }, uniquingKeysWith: { first, _ in first })
        let pads = design.padInstances()
        var membersByNet: [ID<Net>: [PadInstance]] = [:]
        for pad in pads {
            if let net = pad.net { membersByNet[net, default: []].append(pad) }
        }

        // For each support part: its pad and the chip pin it serves. Of its
        // nets, the one with the fewest pins says the most about which chip
        // it belongs to (a local supply pin rather than ground); of that
        // net's chip pins, the nearest.
        var moves: [(part: ID<Part>, pad: String, target: Point, distance: Double, netSize: Int)] = []
        for part in design.parts where addedReferences.contains(part.reference) && Self.isPassive(part.reference) && !part.locked && part.placement.side == .top && (padCounts[part.id] ?? 0) <= 3 {
            let mine = pads.filter { $0.part == part.id && $0.net != nil }
            let byNet = mine.compactMap { pad -> (PadInstance, [PadInstance])? in
                let chipPins = membersByNet[pad.net!, default: []].filter { $0.part != part.id && (padCounts[$0.part] ?? 0) > 3 }
                return chipPins.isEmpty ? nil : (pad, chipPins)
            }
            guard let (pad, chipPins) = byNet.min(by: { membersByNet[$0.0.net!]!.count < membersByNet[$1.0.net!]!.count }),
                  let target = chipPins.min(by: { $0.center.distance(to: pad.center) < $1.center.distance(to: pad.center) })
            else { continue }
            moves.append((part.id, pad.pad.number, target.center, pad.center.distance(to: target.center).millimeters, membersByNet[pad.net!]!.count))
        }

        // The parts the circuit depends on most go first: an inductor in a
        // switching loop, then capacitors, diodes, resistors, fuses; within a
        // kind, the most local net first. Each moves only if it gets closer.
        func rank(_ reference: String) -> Int {
            switch reference.prefix(while: \.isLetter).uppercased() {
            case "L": 0
            case "C", "FB": 1
            case "D": 2
            case "R": 3
            default: 4
            }
        }
        let references = Dictionary(design.parts.map { ($0.id, $0.reference) }, uniquingKeysWith: { first, _ in first })
        let order = moves.sorted {
            let (a, b) = (rank(references[$0.part] ?? ""), rank(references[$1.part] ?? ""))
            if a != b { return a < b }
            if $0.netSize != $1.netSize { return $0.netSize < $1.netSize }
            return (references[$0.part] ?? "") < (references[$1.part] ?? "")
        }
        for move in order where move.distance > 2 {
            guard let part = design.part(move.part), let footprint = design.footprint(of: part),
                  let padPosition = footprint.pads.first(where: { $0.number == move.pad })?.position
            else { continue }
            let occupied = design.parts.filter { $0.id != move.part }.compactMap { design.courtyard(of: $0) }.flatMap(Arranger.rectangles)
            guard let placement = Arranger.fit(Arranger.Item(footprint: footprint, anchor: .point(move.target), rotation: part.placement.rotation), on: design.board, avoiding: occupied) else { continue }
            let distance = placement.apply(to: padPosition).distance(to: move.target).millimeters
            guard distance < move.distance - 0.5 else { continue }
            try? DesignEdit.movePart(move.part, to: placement).apply(to: &design)
        }

        // A part still far from its pin may find its spot taken by smaller
        // support parts that matter less. Lift those too, put the part in
        // first, then the others near their own pins; keep it only if the
        // parts involved end up closer, an inductor counting most.
        func distance(_ move: (part: ID<Part>, pad: String, target: Point, distance: Double, netSize: Int)) -> Double? {
            guard let part = design.part(move.part), let pad = design.footprint(of: part)?.pads.first(where: { $0.number == move.pad }) else { return nil }
            return part.placement.apply(to: pad.position).distance(to: move.target).millimeters
        }
        func weight(_ part: ID<Part>) -> Double {
            [4, 2, 1.5, 1, 1][rank(references[part] ?? "")]
        }
        for move in order {
            guard let far = distance(move), far > 3, let footprint = design.part(move.part).flatMap(design.footprint(of:)) else { continue }
            let size = footprint.outline.bounds
            let half = Point(x: size.width + .mm(3), y: size.height + .mm(3))
            let area = Rect(move.target - half, move.target + half)
            let inTheWay = order.filter { other in
                other.part != move.part
                    && design.part(other.part).flatMap(design.courtyard(of:)).map { Arranger.overlaps(Arranger.rectangles(of: $0), [area]) } == true
            }
            // With nothing in the way (the parts there moved since), it's
            // a plain move closer.
            let involved = [move] + inTheWay
            let before = involved.reduce(0.0) { $0 + weight($1.part) * (distance($1) ?? 0) }
            let saved = design
            let lifted = Set(involved.map(\.part))
            var occupied = design.parts.filter { !lifted.contains($0.id) }.compactMap { design.courtyard(of: $0) }.flatMap(Arranger.rectangles)
            var placedAll = true
            for item in involved {
                guard let part = design.part(item.part), let footprint = design.footprint(of: part) else { placedAll = false; break }
                // On a full board the part may only fit back where it was.
                let stays = design.courtyard(of: part).map { !Arranger.overlaps(Arranger.rectangles(of: $0), occupied) } ?? false
                if let placement = Arranger.fit(Arranger.Item(footprint: footprint, anchor: .point(item.target), rotation: part.placement.rotation), on: design.board, avoiding: occupied) {
                    try? DesignEdit.movePart(item.part, to: placement).apply(to: &design)
                } else if !stays {
                    placedAll = false
                    break
                }
                if let courtyard = design.part(item.part).flatMap(design.courtyard(of:)) { occupied += Arranger.rectangles(of: courtyard) }
            }
            let after = involved.reduce(0.0) { $0 + weight($1.part) * (distance($1) ?? .infinity) }
            if !placedAll || after > before - 1 { design = saved }
        }
    }

    private func move(_ input: JSONValue) -> Outcome {
        let reference = input["reference"]?.stringValue ?? ""
        guard let part = design.parts.first(where: { $0.reference == reference }) else {
            return Outcome(text: "There's no part \(reference).", isError: true)
        }
        guard let x = input["x"]?.doubleValue, let y = input["y"]?.doubleValue else {
            return Outcome(text: "move_part needs x and y in millimeters.", isError: true)
        }
        let degrees = input["rotation"]?.doubleValue ?? part.placement.rotation.degrees
        let side: BoardSide = input["side"]?.stringValue == "bottom" ? .bottom : .top
        let placement = Placement(position: .mm(x, y), rotation: Angle.degrees(degrees).normalized, side: side)
        do {
            try DesignEdit.movePart(part.id, to: placement).apply(to: &design)
        } catch {
            return Outcome(text: error.localizedDescription, isError: true)
        }
        let problems = design.placementIssues().filter { $0.parts.contains(part.id) }.map { $0.message(in: design) }
            + design.connectorAccessIssues().filter { $0.part == part.id }.map(\.message)
        return Outcome(text: "Moved \(reference) to (\(format(x)), \(format(y))), \(format(placement.rotation.degrees))°, \(side.rawValue) side." + (problems.isEmpty ? "" : "\n" + problems.joined(separator: "\n")))
    }

    private func resize(_ input: JSONValue) -> Outcome {
        guard case .rectangle(_, _, let radius) = design.board.outline else {
            return Outcome(text: "The board has an imported outline, which can't be resized here.", isError: true)
        }
        guard let width = input["width_mm"]?.doubleValue, let height = input["height_mm"]?.doubleValue else {
            return Outcome(text: "set_board_size needs width_mm and height_mm.", isError: true)
        }
        do {
            try DesignEdit.setOutline(.rectangle(width: .mm(width), height: .mm(height), cornerRadius: min(radius, .mm(min(width, height) / 2)))).apply(to: &design)
        } catch {
            return Outcome(text: error.localizedDescription, isError: true)
        }
        let outside = design.placementIssues().compactMap { issue -> String? in
            if case .partOutsideBoard(let id) = issue { return design.part(id)?.reference }
            return nil
        }
        return Outcome(text: "The board is now \(format(width)) × \(format(height)) mm." + (outside.isEmpty ? "" : " Past the edge now: " + outside.joined(separator: ", ") + "."))
    }

    private func mountingHoles(_ input: JSONValue) -> Outcome {
        guard input["count"]?.intValue != 0 else {
            design.board.holes = []
            return Outcome(text: "The board has no mounting holes now.")
        }
        let diameter = input["diameter_mm"]?.doubleValue ?? 3.2
        // A screw head is about twice the drill across; it keeps clear of the edge.
        let inset = input["inset_mm"]?.doubleValue ?? diameter + 0.5
        do {
            try DesignEdit.placeCornerHoles(inset: .mm(inset), diameter: .mm(diameter)).apply(to: &design)
        } catch {
            return Outcome(text: error.localizedDescription, isError: true)
        }
        // What a screw head (about twice the drill) would sit on.
        let head = diameter
        let hit = design.parts.filter { part in
            guard let bounds = design.footprint(of: part)?.claimedBounds else { return false }
            let corners = [bounds.min, bounds.max, Point(x: bounds.min.x, y: bounds.max.y), Point(x: bounds.max.x, y: bounds.min.y)].map(part.placement.apply)
            let box = Rect(
                Point(x: corners.map(\.x).min()!, y: corners.map(\.y).min()!),
                Point(x: corners.map(\.x).max()!, y: corners.map(\.y).max()!)
            )
            return design.board.holes.contains { hole in
                let dx = max(box.min.x.millimeters - hole.position.x.millimeters, 0, hole.position.x.millimeters - box.max.x.millimeters)
                let dy = max(box.min.y.millimeters - hole.position.y.millimeters, 0, hole.position.y.millimeters - box.max.y.millimeters)
                return hypot(dx, dy) < head
            }
        }.map(\.reference)
        let at = design.board.holes.map { "(\(format($0.position.x.millimeters)), \(format($0.position.y.millimeters)))" }.joined(separator: ", ")
        return Outcome(text: "Four ⌀\(format(diameter)) mm holes at \(at)." + (hit.isEmpty ? "" : " In the way of a hole or its screw head: " + hit.joined(separator: ", ") + "; move them."))
    }

    private func parsePin(_ text: String) -> PinReference? {
        guard let dot = text.firstIndex(of: ".") else { return nil }
        let reference = String(text[..<dot]), pad = String(text[text.index(after: dot)...])
        guard let part = design.parts.first(where: { $0.reference == reference }),
              design.footprint(of: part)?.pads.contains(where: { $0.number == pad }) == true
        else { return nil }
        return PinReference(part: part.id, pad: pad)
    }

    private func position(of pin: PinReference) -> Point? {
        guard let part = design.part(pin.part), let pad = design.footprint(of: part)?.pads.first(where: { $0.number == pin.pad }) else { return nil }
        return part.placement.apply(to: pad.position)
    }
}
