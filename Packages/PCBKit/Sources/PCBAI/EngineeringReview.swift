import Foundation
import PCBCore
import PCBLibrary

/// A second AI looking over a finished board the way a hardware engineer
/// reviews one before it's ordered: every chip's pins against its
/// datasheet, the support parts' values and distances, the power budget,
/// what the user asked for. What it finds goes back to the designer to fix,
/// like the automatic checks' problems.
public struct EngineeringReview: Sendable {
    public var client: any AIClient
    public var model: AIModel
    public var library: PartLibrary

    public init(client: any AIClient, model: AIModel, library: PartLibrary) {
        self.client = client
        self.model = model
        self.library = library
    }

    /// One problem the review found.
    public struct Finding: Codable, Hashable, Sendable {
        public enum Severity: String, Codable, Hashable, Sendable {
            /// Sure to need changing on the board.
            case fix
            /// Depends on something only the user knows.
            case decide
        }

        public var severity: Severity
        public var parts: [String]
        public var problem: String
        public var fix: String
        /// The datasheet and section, or the calculation, it rests on.
        public var basis: String

        public init(severity: Severity, parts: [String], problem: String, fix: String, basis: String) {
            self.severity = severity
            self.parts = parts
            self.problem = problem
            self.fix = fix
            self.basis = basis
        }

        /// For the conversation and the designer.
        public var text: String {
            "\(parts.isEmpty ? "" : parts.joined(separator: ", ") + ": ")\(problem) \(fix) (\(basis))"
        }
    }

    /// An automatic check's finding the review says is wrong for this board.
    public struct FalseAlarm: Codable, Hashable, Sendable {
        public var check: String
        public var why: String

        public init(check: String, why: String) {
            self.check = check
            self.why = why
        }
    }

    public struct Result: Codable, Hashable, Sendable {
        public var findings: [Finding]
        public var falseAlarms: [FalseAlarm]

        public init(findings: [Finding] = [], falseAlarms: [FalseAlarm] = []) {
            self.findings = findings
            self.falseAlarms = falseAlarms
        }

        public var fixes: [Finding] { findings.filter { $0.severity == .fix } }
        public var decisions: [Finding] { findings.filter { $0.severity == .decide } }
    }

    /// Reviews `design`. `request` is what the user just asked for, if
    /// anything; `checks`, what the automatic checks still find.
    public func review(_ design: Design, request: String?, checks: [String], onEvent: (@Sendable (ClaudeStreamEvent) -> Void)? = nil) async throws -> (result: Result, usage: ClaudeUsage) {
        let message = try await client.send(ClaudeRequest(
            model: model,
            system: [Self.instructions],
            messages: [["role": "user", "content": .string(brief(design, request: request, checks: checks))]],
            maxTokens: 128_000,
            effort: "xhigh",
            outputSchema: Self.schema
        ), onEvent: onEvent)
        guard message.stopReason != "max_tokens" else { throw ClaudeError.truncated }
        guard let json = DesignPlanner.jsonObject(in: message.text) else {
            throw ClaudeError.malformedResponse("the review wasn't JSON")
        }
        return (try json.decode(as: Result.self), message.usage)
    }

    func brief(_ design: Design, request: String?, checks: [String]) -> String {
        var text = CircuitSession(design: design, library: library, revising: true).brief()
        if let range = text.range(of: "\nComplete the circuit.", options: .backwards) { text.removeSubrange(range) }
        let unknown = design.parts.filter { part in
            DatasheetReader.needsDatasheet(part, in: design) && library.knowledge(forSymbol: part.library.symbol) == nil
        }
        if !unknown.isEmpty {
            text += "\n\nNo datasheet notes for: \(unknown.map(\.reference).joined(separator: ", ")). Review those from what you reliably know about the part, and say so in the basis."
        }
        if let request, !request.isEmpty {
            text += "\n\nThe user's latest request, just carried out:\n\(request)"
        }
        text += checks.isEmpty
            ? "\n\nThe automatic checks find nothing."
            : "\n\nThe automatic checks still find:\n" + checks.map { "- \($0)" }.joined(separator: "\n")
        return text + "\n\nReview the board."
    }

    /// What the designer is asked to fix.
    public static func request(for findings: [Finding]) -> String {
        """
        An engineering review of the board found these problems:
        \(findings.map { "- \($0.text)" }.joined(separator: "\n"))
        Fix them on the board: values, parts, wiring, placement. Change nothing else. If one is \
        wrong, leave it and say why in a note.
        """
    }

    static let instructions = """
    You are a senior hardware engineer reviewing a PCB that another AI designed, before it's \
    ordered. It must work the first time. You get the board: every part with its position, side \
    and pins with their nets, the nets, what the user asked for, and the datasheet notes for its \
    chips, each citing its source.

    Go through it part by part and check:
    - Every pin of every chip against its datasheet notes: mode, enable and strapping pins and the \
    level each is tied to (work out what that level selects), pins that must not float and pins \
    that may be left open, open-drain outputs and their pull-ups, unused pins.
    - Support parts: present, connected to the right pins, values right (work out what they set: \
    charge and limit currents, output voltages, LED currents, timing), ratings enough, and close \
    enough to the pins they serve. Positions are in mm: measure.
    - Power: each rail's source, its voltage against every chip's range on it, the current budget \
    against regulator, charger and connector limits, heat in linear parts.
    - Interfaces: USB-C CC resistors, ESD, polarity, battery protection, logic levels between \
    chips, I2C pull-ups, antenna keep-outs.
    - What the user asked for: the board does it.

    Report only real problems: what would stop the board working, damage a part, break a \
    datasheet requirement, or miss what the user asked for. Not style, not optional \
    improvements, nothing that's fine. Each finding names the parts (references), says the \
    problem in a sentence or two, the fix, and its basis: the datasheet and section from the \
    notes, or your calculation. severity "fix" when you're sure the board needs changing; \
    "decide" when the right answer depends on something only the user knows (which battery, how \
    much current). The user reads a "decide" finding as it is, so its fix speaks to them: the \
    question, as you'd put it to them ("What capacity is the cell you'll fit?"), then what each \
    answer means for the board. Never "ask the user". Plain words, no markdown.

    For each of the automatic checks' findings that's wrong for this board (a pin the datasheet \
    says may be left open, say), add it to falseAlarms, quoted exactly, with why. Don't repeat \
    the checks' other findings: they're being fixed anyway.

    A good board gets no findings. Don't invent problems to have something to say.
    """

    static let schema: JSONValue = [
        "type": "object",
        "additionalProperties": false,
        "required": ["findings", "falseAlarms"],
        "properties": [
            "findings": ["type": "array", "items": [
                "type": "object", "additionalProperties": false,
                "required": ["severity", "parts", "problem", "fix", "basis"],
                "properties": [
                    "severity": ["type": "string", "enum": ["fix", "decide"]],
                    "parts": ["type": "array", "items": ["type": "string"]],
                    "problem": ["type": "string"],
                    "fix": ["type": "string"],
                    "basis": ["type": "string"],
                ],
            ]],
            "falseAlarms": ["type": "array", "items": [
                "type": "object", "additionalProperties": false,
                "required": ["check", "why"],
                "properties": ["check": ["type": "string"], "why": ["type": "string"]],
            ]],
        ],
    ]
}
