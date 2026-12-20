import Foundation
import PCBCore
import PCBLibrary
import PCBRules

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
        /// For one to decide: a short key ("battery-capacity"), the
        /// question put to the user, its likely answers and the one
        /// recommended (an index into them).
        public var id: String
        public var question: String
        public var options: [Choice]
        public var recommended: Int

        /// A likely answer: what it is, what it means for the board, and
        /// what to change for it (empty when the board suits it already).
        public struct Choice: Codable, Hashable, Sendable {
            public var title: String
            public var detail: String
            public var change: String

            public init(title: String, detail: String = "", change: String = "") {
                self.title = title
                self.detail = detail
                self.change = change
            }
        }

        public init(severity: Severity, parts: [String], problem: String, fix: String, basis: String, id: String = "", question: String = "", options: [Choice] = [], recommended: Int = 0) {
            self.severity = severity
            self.parts = parts
            self.problem = problem
            self.fix = fix
            self.basis = basis
            self.id = id
            self.question = question
            self.options = options
            self.recommended = recommended
        }

        enum CodingKeys: String, CodingKey { case severity, parts, problem, fix, basis, id, question, options, recommended }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            severity = try container.decode(Severity.self, forKey: .severity)
            parts = try container.decode([String].self, forKey: .parts)
            problem = try container.decode(String.self, forKey: .problem)
            fix = try container.decode(String.self, forKey: .fix)
            basis = try container.decode(String.self, forKey: .basis)
            id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
            question = try container.decodeIfPresent(String.self, forKey: .question) ?? ""
            options = try container.decodeIfPresent([Choice].self, forKey: .options) ?? []
            recommended = try container.decodeIfPresent(Int.self, forKey: .recommended) ?? 0
        }

        /// A "decide" finding as a question for the user, with its answers
        /// to pick from; nil when it has fewer than two.
        public var asQuestion: Decision? {
            let choices = options.prefix(4).filter { !$0.title.isEmpty }
            guard severity == .decide, choices.count >= 2 else { return nil }
            let picked = choices.enumerated().map { index, choice in
                Decision.Option(id: "option-\(index + 1)", title: choice.title, detail: choice.detail, change: choice.change.isEmpty ? nil : choice.change)
            }
            let asked = question.isEmpty ? fix : question
            let key = id.isEmpty ? "review-" + (parts.isEmpty ? problem : parts.joined(separator: "-")).lowercased() : "review-" + id
            return Decision(
                id: key,
                question: "\(parts.isEmpty ? "" : parts.joined(separator: ", ") + ": ")\(problem) \(asked)",
                options: picked,
                recommended: picked[min(max(recommended, 0), picked.count - 1)].id,
                stage: .review
            )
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

    /// The review's answer to one point of the safety review the user
    /// goes through before the board is made.
    public struct PointAnswer: Codable, Hashable, Sendable {
        public enum Verdict: String, Codable, Hashable, Sendable {
            /// Checked on this board, and it holds.
            case verified
            /// It doesn't hold.
            case problem
            /// Only the user can know.
            case user
        }

        /// The point, as the brief numbered it: "lithium-2".
        public var id: String
        public var verdict: Verdict
        public var note: String

        public init(id: String, verdict: Verdict, note: String) {
            self.id = id
            self.verdict = verdict
            self.note = note
        }
    }

    public struct Result: Codable, Hashable, Sendable {
        public var findings: [Finding]
        public var falseAlarms: [FalseAlarm]
        public var points: [PointAnswer]

        public init(findings: [Finding] = [], falseAlarms: [FalseAlarm] = [], points: [PointAnswer] = []) {
            self.findings = findings
            self.falseAlarms = falseAlarms
            self.points = points
        }

        enum CodingKeys: String, CodingKey { case findings, falseAlarms, points }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            findings = try container.decode([Finding].self, forKey: .findings)
            falseAlarms = try container.decode([FalseAlarm].self, forKey: .falseAlarms)
            points = try container.decodeIfPresent([PointAnswer].self, forKey: .points) ?? []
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
        let points = SafetyReview.points(in: design)
        if !points.isEmpty {
            text += "\n\nPoints the user confirms before the board is made (answer each in points, by its id):\n"
                + points.map { "- \($0.ref) (\($0.hazard)): \($0.check.text)\($0.check.personal ? " [only the user can confirm this: say what to look at]" : "")" }.joined(separator: "\n")
        }
        return text + "\n\nReview the board."
    }

    /// The review's answers as they're kept with `design`, the board it
    /// reviewed: by each point's key, one answer a point. A point only a
    /// person can confirm stays the user's whatever the review said of it,
    /// and so does one called verified without saying what was checked;
    /// answers to points the board doesn't have are dropped.
    public static func pointChecks(_ answers: [PointAnswer], on design: Design) -> [PointCheck] {
        SafetyReview.points(in: design).compactMap { point in
            guard let answer = answers.first(where: { $0.id == point.ref }) else { return nil }
            let note = answer.note.trimmingCharacters(in: .whitespacesAndNewlines)
            let verdict: PointCheck.Verdict = switch answer.verdict {
            case .problem: .problem
            case .user: .yours
            case .verified: point.check.personal || note.isEmpty ? .yours : .verified
            }
            return PointCheck(point: point.key, verdict: verdict, note: note)
        }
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
    - What the user asked for: the board does it. Changes they asked for since (listed in the \
    brief) win over the description and the decisions; never report one as a problem.

    Report only real problems: what would stop the board working, damage a part, break a \
    datasheet requirement, or miss what the user asked for. Not style, not optional \
    improvements, nothing that's fine. Each finding names the parts (references), says the \
    problem in a sentence or two, the fix, and its basis: the datasheet and section from the \
    notes, or your calculation. severity "fix" when you're sure the board needs changing; \
    "decide" when the right answer depends on something only the user knows (which battery, how \
    much current). Plain words, no markdown.

    The user answers a "decide" finding by picking from its options, so give it: id, a short \
    kebab-case key for the question ("battery-capacity"); question, the one question as you'd \
    put it to the user ("What capacity is the LiPo cell you'll fit?"), never "ask the user"; \
    options, two to four likely answers, each with a short title (the answer: "150 to 300 \
    mAh"), detail (what it means for the board: "R4 becomes 5.9 kΩ, charging at 150 mA") and \
    change (what to change on the board for that answer, as a request to the designer; empty \
    when the board suits it as it is); and recommended, the index from 0 of the option you'd \
    pick for this board as the user described it. Its fix says what the answer decides. A \
    "fix" finding has an empty id and question, no options, and recommended 0. Questions under \
    "Decisions made" were asked already: don't raise them again.

    For each of the automatic checks' findings that's wrong for this board (a pin the datasheet \
    says may be left open, say), add it to falseAlarms, quoted exactly, with why. Don't repeat \
    the checks' other findings: they're being fixed anyway.

    The brief ends with the points the user is asked to confirm before the board is made. \
    Answer every one in points, by its id, so they only have to confirm what you can't. verdict \
    "verified" when you checked it on this board, in full, and it holds: the note says what you \
    checked, with the parts and numbers ("F1, a 2 A fuse, sits 3 mm from BT1's + pad"). \
    "problem" when it doesn't hold: the note says what's wrong, and it's a finding too. "user" \
    when it rests on something the board can't show (which pack, motor or plug they'll fit, who \
    has looked at the board, how they'll use it), or you could check only part of it: the note \
    says exactly what to look at on this board, with the numbers they need ("Charges to 4.2 V \
    at 297 mA: right for a single LiPo cell of 300 mAh or more"; "BT1's + pad is the one nearer \
    the board edge: your pack's red lead goes there"). Never "verified" on a guess: the user \
    won't look at that point again. Notes are one or two plain sentences, and name parts, never \
    the points' ids: the user doesn't see those.

    A good board gets no findings. Don't invent problems to have something to say.
    """

    static let schema: JSONValue = [
        "type": "object",
        "additionalProperties": false,
        "required": ["findings", "falseAlarms", "points"],
        "properties": [
            "findings": ["type": "array", "items": [
                "type": "object", "additionalProperties": false,
                "required": ["severity", "parts", "problem", "fix", "basis", "id", "question", "options", "recommended"],
                "properties": [
                    "severity": ["type": "string", "enum": ["fix", "decide"]],
                    "parts": ["type": "array", "items": ["type": "string"]],
                    "problem": ["type": "string"],
                    "fix": ["type": "string"],
                    "basis": ["type": "string"],
                    "id": ["type": "string"],
                    "question": ["type": "string"],
                    "options": ["type": "array", "items": [
                        "type": "object", "additionalProperties": false,
                        "required": ["title", "detail", "change"],
                        "properties": ["title": ["type": "string"], "detail": ["type": "string"], "change": ["type": "string"]],
                    ]],
                    "recommended": ["type": "integer"],
                ],
            ]],
            "falseAlarms": ["type": "array", "items": [
                "type": "object", "additionalProperties": false,
                "required": ["check", "why"],
                "properties": ["check": ["type": "string"], "why": ["type": "string"]],
            ]],
            "points": ["type": "array", "items": [
                "type": "object", "additionalProperties": false,
                "required": ["id", "verdict", "note"],
                "properties": [
                    "id": ["type": "string"],
                    "verdict": ["type": "string", "enum": ["verified", "problem", "user"]],
                    "note": ["type": "string"],
                ],
            ]],
        ],
    ]
}
