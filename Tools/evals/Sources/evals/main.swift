import Foundation
import PCBAI
import PCBClaudeCode
import PCBCore
import PCBLibrary
import PCBRules

// Line by line even into a log file, so a run's progress survives a crash.
setvbuf(stdout, nil, _IOLBF, 0)

/// Runs the golden design requests in `Evals/cases` through the real AI
/// pipeline and grades the results. See `Evals/README.md`.

struct Case: Decodable {
    struct PlanChecks: Decodable {
        var boardWidthMM: [Double]?
        var boardHeightMM: [Double]?
        var copperLayers: [Int]?
        var holeCount: Int?
        var holeDiameterMM: [Double]?
        var holeInsetMM: [Double]?
        var requiredParts: [String]?
        var requiredQuantities: [String: Int]?
        var requiredAnyOf: [[String]]?
        var centerParts: [String]?
        var minDecisions: Int?
        var maxDecisions: Int?
        /// Parts the library lacks; 0 when the library covers the request.
        var maxMissingParts: Int?
        /// Parts the plan must put on the back.
        var minBackParts: Int?
    }

    /// A follow-up request for the planned board, as typed into Ask Claude.
    struct Revision: Decodable {
        var request: String
        /// Library ids that must be on the board afterwards.
        var requiredParts: [String]?
        /// A library id whose part must end up against this edge: "left",
        /// "right", "top" or "bottom".
        var atEdge: [String]?
        /// How many parts besides those named may move.
        var maxOthersMoved: Int?
    }

    struct StartChecks: Decodable {
        var requiredNets: [String]?
        var requiredNetAnyOf: [[String]]?
        /// Library id and pad numbers that must all be on a net.
        var connectedPins: [[JSONValue]]?
        var minAddedParts: Int?
        /// Placeholder parts (no pins) left in the finished design.
        var maxPlaceholders: Int?
        /// Library parts that mustn't appear, e.g. protection the pack already has.
        var forbiddenParts: [String]?
    }

    var name: String
    var description: String
    /// A size the user set before describing the board, which the plan keeps.
    var userBoardMM: [Double]?
    /// Plans again with every question answered, as Update Board does, and
    /// checks nothing is asked twice and the user's size holds.
    var update: Bool?
    var plan: PlanChecks
    var start: StartChecks?
    var revisions: [Revision]?
}

struct Check {
    var name: String
    var passed: Bool
    var detail: String
}

let arguments = CommandLine.arguments
func option(_ name: String) -> String? {
    arguments.firstIndex(of: name).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
}

// Started by Claude Code as the circuit tools' MCP server.
if let directory = option("--mcp-serve") {
    CircuitToolServer.serve(in: URL(fileURLWithPath: directory), revising: arguments.contains("--revise"), planning: arguments.contains("--plan"))
}

// "api" calls the Messages API with ANTHROPIC_API_KEY and costs money;
// "openai" calls OpenAI's Responses API with OPENAI_API_KEY, also paid;
// "claude-code" runs headless Claude Code on your Claude subscription;
// "local" calls a model running on this Mac through an OpenAI-compatible
// Responses API (LM Studio by default, LOCAL_BASE_URL to change it), free.
let environment = ProcessInfo.processInfo.environment
let key = environment["ANTHROPIC_API_KEY"] ?? ""
let openAIKey = environment["OPENAI_API_KEY"] ?? ""
let via = option("--via") ?? (key.isEmpty ? "claude-code" : "api")
let localBase = URL(string: environment["LOCAL_BASE_URL"] ?? "http://localhost:1234")!
guard via == "claude-code" || via == "local" || !(via == "openai" ? openAIKey : key).isEmpty else {
    print(via == "openai"
        ? "Set OPENAI_API_KEY to run evaluations on OpenAI models (they cost money)."
        : "Set ANTHROPIC_API_KEY to run evaluations on the API (they cost money), or use --via claude-code.")
    exit(1)
}
if via == "openai", arguments.contains("--list-models") {
    for model in try await OpenAIClient(apiKey: openAIKey).designModels() { print(model.id) }
    exit(0)
}
let model = option("--model").map { id in
    AIModel.named(id) ?? AIModel.listed(id, displayName: nil, provider: via == "openai" || via == "local" ? .openAI : .anthropic)
} ?? .opus55
let stage = option("--stage") ?? "start"
let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let caseFiles = try FileManager.default.contentsOfDirectory(at: root.appending(path: "Evals/cases"), includingPropertiesForKeys: nil)
    .filter { $0.pathExtension == "json" }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }
let cases = try caseFiles.map { try JSONDecoder().decode(Case.self, from: Data(contentsOf: $0)) }
    .filter { option("--case") == nil || $0.name == option("--case") }

let client: any AIClient = switch via {
case "openai": OpenAIClient(apiKey: openAIKey)
case "local": OpenAIClient(apiKey: "local", baseURL: localBase)
default: ClaudeClient(apiKey: key)
}
/// Calls the provider's API directly, as the app does.
let viaAPI = via == "api" || via == "openai" || via == "local"
let library = PartLibrary.builtIn

// `--review board.json` runs the engineering review once on a saved board
// (a .spcb's design.json), as the app does before export, and prints what it
// finds and what it makes of the points the user would confirm.
if let path = option("--review") {
    let design = try JSONDecoder().decode(Design.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    let thinker: any AIClient = viaAPI ? client : ClaudeCodeClient()
    let datasheets = URL(fileURLWithPath: option("--datasheets") ?? NSTemporaryDirectory()).appending(path: "datasheets")
    DatasheetReader.loadSaved(into: library, from: datasheets)
    let started = Date()
    let read = try await DatasheetReader(client: thinker, model: model, library: library, directory: datasheets).read(design) { print("  · \($0)") }
    for problem in read.problems { print("  datasheet: \(problem)") }
    let checks = DesignReview.findings(in: design)
    let (result, usage) = try await EngineeringReview(client: thinker, model: model, library: library).review(design, request: nil, checks: checks)
    print("Reviewed in \(Int(Date().timeIntervalSince(started))) s, \((read.usage + usage).tokensForLog)")
    for finding in result.findings { print("  [\(finding.severity.rawValue)] \(finding.text)") }
    for alarm in result.falseAlarms { print("  [false alarm] \(alarm.check) \(alarm.why)") }
    let kept = EngineeringReview.pointChecks(result.points, on: design)
    for point in SafetyReview.points(in: design) {
        let answer = kept.first { $0.point == point.key }
        print("  \(point.ref) [\(answer?.verdict.rawValue ?? "no answer")] \(point.check.text)\n      \(answer?.note ?? "")")
    }
    exit(0)
}

func within(_ value: Double, _ range: [Double]?) -> Bool {
    guard let range, range.count == 2 else { return true }
    return value >= range[0] - 1e-6 && value <= range[1] + 1e-6
}

func gradePlan(_ plan: DesignPlan, _ design: Design, _ checks: Case.PlanChecks) -> [Check] {
    var results: [Check] = []
    let width = design.board.bounds.width.millimeters, height = design.board.bounds.height.millimeters
    results.append(Check(name: "board size", passed: within(width, checks.boardWidthMM) && within(height, checks.boardHeightMM), detail: "\(width) × \(height) mm"))
    if let layers = checks.copperLayers {
        results.append(Check(name: "layers", passed: layers.contains(plan.board.copperLayers), detail: "\(plan.board.copperLayers)"))
    }
    if let count = checks.holeCount {
        results.append(Check(name: "holes", passed: plan.board.holeCount == count && within(plan.board.holeDiameter.millimeters, checks.holeDiameterMM) && within(plan.board.holeInset.millimeters, checks.holeInsetMM), detail: "\(plan.board.holeCount) × \(plan.board.holeDiameter) at \(plan.board.holeInset)"))
    }
    let quantities = Dictionary(plan.parts.map { ($0.libraryID, $0.quantity) }, uniquingKeysWith: +)
    for id in checks.requiredParts ?? [] {
        results.append(Check(name: "has \(id)", passed: quantities[id] != nil, detail: ""))
    }
    for (id, count) in checks.requiredQuantities ?? [:] {
        results.append(Check(name: "\(count)× \(id)", passed: quantities[id] == count, detail: "got \(quantities[id] ?? 0)"))
    }
    for group in checks.requiredAnyOf ?? [] {
        results.append(Check(name: "one of \(group.joined(separator: "/"))", passed: group.contains { quantities[$0] != nil }, detail: ""))
    }
    for id in checks.centerParts ?? [] {
        let center = design.board.bounds.center
        let placed = design.parts.first { part in library.part(id: id)?.footprint.id == part.library.footprint }
        let distance = placed.map { $0.placement.position.distance(to: center).millimeters } ?? .infinity
        results.append(Check(name: "\(id) centered", passed: distance < 15, detail: String(format: "%.1f mm from center", distance)))
    }
    let decisions = plan.decisions.count
    results.append(Check(name: "questions", passed: decisions >= (checks.minDecisions ?? 0) && decisions <= (checks.maxDecisions ?? 10), detail: "\(decisions)"))
    let holeParts = plan.parts.filter { library.part(id: $0.libraryID)?.footprint.id.hasPrefix("MountingHole") ?? false }
    results.append(Check(name: "holes on the board, not as parts", passed: holeParts.isEmpty, detail: holeParts.map(\.libraryID).joined(separator: ", ")))
    if let limit = checks.maxMissingParts {
        results.append(Check(name: "library covers it", passed: plan.missingParts.count <= limit, detail: plan.missingParts.map(\.name).joined(separator: ", ")))
    }
    results.append(Check(name: "no placement problems", passed: design.placementIssues().isEmpty, detail: design.placementIssues().map { $0.message(in: design) }.joined(separator: "; ")))
    if let minimum = checks.minBackParts {
        let back = design.parts.filter { $0.placement.side == .bottom }
        results.append(Check(name: "parts on the back", passed: back.count >= minimum, detail: back.map(\.reference).joined(separator: ", ")))
    }
    return results
}

func gradeRevision(_ before: Design, _ after: Design, _ revision: Case.Revision) -> [Check] {
    var results: [Check] = []
    func parts(_ id: String, in design: Design) -> [Part] {
        let footprintID = library.part(id: id)?.footprint.id
        return design.parts.filter { $0.library.footprint == footprintID }
    }
    var named = Set<ID<Part>>()
    for id in revision.requiredParts ?? [] {
        let found = parts(id, in: after)
        named.formUnion(found.map(\.id))
        results.append(Check(name: "has \(id)", passed: !found.isEmpty, detail: found.map(\.reference).joined(separator: ", ")))
    }
    if let entry = revision.atEdge, entry.count == 2 {
        let found = parts(entry[0], in: after)
        named.formUnion(found.map(\.id))
        let board = after.board.bounds
        let gaps = found.compactMap { after.courtyard(of: $0)?.bounds }.map { body -> Double in
            switch entry[1] {
            case "left": (body.min.x - board.min.x).millimeters
            case "right": (board.max.x - body.max.x).millimeters
            case "top": (board.max.y - body.max.y).millimeters
            default: (body.min.y - board.min.y).millimeters
            }
        }
        results.append(Check(name: "\(entry[0]) at the \(entry[1]) edge", passed: !gaps.isEmpty && gaps.allSatisfy { $0 >= -0.01 && $0 < 2 }, detail: gaps.map { String(format: "%.1f mm in", $0) }.joined(separator: ", ")))
    }
    if let limit = revision.maxOthersMoved {
        let placements = Dictionary(before.parts.map { ($0.id, $0.placement) }, uniquingKeysWith: { first, _ in first })
        let moved = after.parts.filter { part in
            guard !named.contains(part.id), let earlier = placements[part.id] else { return false }
            return earlier != part.placement
        }
        let removed = before.parts.filter { part in !after.parts.contains { $0.id == part.id } }
        results.append(Check(name: "the rest stays", passed: moved.count <= limit && removed.isEmpty, detail: (moved.map(\.reference) + removed.map { "-\($0.reference)" }).joined(separator: ", ")))
    }
    let issues = after.placementIssues()
    results.append(Check(name: "no placement problems after the change", passed: issues.isEmpty, detail: issues.prefix(3).map { $0.message(in: after) }.joined(separator: "; ")))
    return results
}

/// How well the board follows its parts' datasheets and the design
/// guidelines, before the double-check and after, scored against the shipped
/// knowledge whether or not the run had it.
func gradeGuidelines(firstPass: Design, finished: Design) -> [Check] {
    let knowledge = PartLibrary.builtInKnowledge
    let first = DesignGuidelines.check(firstPass, knowledge: knowledge)
    let last = DesignGuidelines.check(finished, knowledge: knowledge)
    let sheetsFirst = first.filter { $0.rule == .datasheet }, sheetsLast = last.filter { $0.rule == .datasheet }
    let otherFirst = first.filter { $0.rule != .datasheet }, otherLast = last.filter { $0.rule != .datasheet }
    for finding in sheetsLast.prefix(8) { print("    datasheet: \(finding.message)") }
    for finding in otherLast.prefix(8) { print("    guideline: \(finding.message)") }
    return [
        Check(name: "follows the datasheets", passed: sheetsLast.isEmpty, detail: "first pass \(sheetsFirst.count), finished \(sheetsLast.count)"),
        Check(name: "follows the design guidelines", passed: otherLast.isEmpty, detail: "first pass \(otherFirst.count), finished \(otherLast.count)"),
    ]
}

func gradeStart(_ design: Design, addedParts: Int, _ checks: Case.StartChecks) -> [Check] {
    var results: [Check] = []
    let netNames = Set(design.nets.map(\.name))
    for net in checks.requiredNets ?? [] {
        results.append(Check(name: "net \(net)", passed: netNames.contains(net), detail: ""))
    }
    for group in checks.requiredNetAnyOf ?? [] {
        results.append(Check(name: "net \(group.joined(separator: "/"))", passed: group.contains(where: netNames.contains), detail: ""))
    }
    let netsByPin = design.netsByPin
    for entry in checks.connectedPins ?? [] {
        guard let id = entry.first?.stringValue, let pads = entry.last?.arrayValue?.compactMap(\.stringValue) else { continue }
        let footprintID = library.part(id: id)?.footprint.id
        let part = design.parts.first { $0.library.footprint == footprintID }
        let missing = pads.filter { pad in part.map { netsByPin[PinReference(part: $0.id, pad: pad)] == nil } ?? true }
        results.append(Check(name: "\(id) pins connected", passed: part != nil && missing.isEmpty, detail: missing.isEmpty ? "" : "missing \(missing.joined(separator: ", "))"))
    }
    let overlaps = design.placementIssues()
    results.append(Check(name: "no placement problems after Start", passed: overlaps.isEmpty, detail: overlaps.prefix(3).map { $0.message(in: design) }.joined(separator: "; ")))
    let errors = ElectricalRuleChecker().check(design).filter { $0.severity == .error }
    results.append(Check(name: "ERC errors", passed: errors.isEmpty, detail: errors.prefix(3).map(\.message).joined(separator: "; ")))
    results.append(Check(name: "support parts", passed: addedParts >= (checks.minAddedParts ?? 0), detail: "\(addedParts) added"))
    for id in checks.forbiddenParts ?? [] {
        let footprintID = library.part(id: id)?.footprint.id
        let mpn = library.part(id: id)?.mpn
        let found = design.parts.filter { $0.library.footprint == footprintID && (mpn == nil || $0.mpn == mpn) }
        results.append(Check(name: "no \(id)", passed: found.isEmpty, detail: found.map(\.reference).joined(separator: ", ")))
    }
    if let limit = checks.maxPlaceholders {
        let placeholders = design.parts.filter { design.footprint(of: $0)?.pads.isEmpty ?? true }
        results.append(Check(name: "no placeholders left", passed: placeholders.count <= limit, detail: placeholders.map(\.reference).joined(separator: ", ")))
    }
    return results
}

var totalCost = 0.0
var totalTokens = 0
var report: [[String: Any]] = []
var passedChecks = 0, totalChecks = 0
print("Model: \(model.displayName), stage: \(stage), via: \(via)\n")

for testCase in cases {
    print("▸ \(testCase.name)")
    var checks: [Check] = []
    var cost = 0.0
    var tokens = 0
    let started = Date()
    do {
        let planner = DesignPlanner(client: client, model: model, library: library)
        let userSize = testCase.userBoardMM.map { Size(width: .mm($0[0]), height: .mm($0[1])) }
        func makePlan(_ decisions: [Decision]) async throws -> DesignPlan {
            if viaAPI {
                let (planned, planUsage) = try await planner.plan(description: testCase.description, decisions: decisions, boardSize: userSize)
                cost += planUsage.cost(for: model) ?? 0
                tokens += planUsage.totalTokens
                return planned
            }
            let request = planner.request(description: testCase.description, decisions: decisions, boardSize: userSize)
            let (planned, run) = try ClaudeCode.plan(request)
            cost += run.equivalentCost
            guard let json = planned else {
                throw ClaudeCode.Failure(errorDescription: "The plan wasn't valid JSON.")
            }
            return try planner.parse(json)
        }
        let plan = try await makePlan([])
        var design = Design()
        if let userSize {
            try DesignEdit.setOutline(.rectangle(width: userSize.width, height: userSize.height, cornerRadius: .zero)).apply(to: &design)
        }
        try plan.edit(library: library, description: testCase.description).apply(to: &design)
        checks += gradePlan(plan, design, testCase.plan)
        if let userSize {
            let kept = design.board.bounds.width == userSize.width && design.board.bounds.height == userSize.height
            let explained = plan.decisions.contains { $0.id == "board-size" }
            checks.append(Check(name: "keeps the user's board size", passed: kept || explained, detail: "\(design.board.bounds.width) × \(design.board.bounds.height)\(explained ? ", asked about it" : "")"))
        }
        if testCase.update == true {
            // Every question answered with its recommended option, as
            // confirming them all would.
            let answered = design.intent.decisions.map { decision in
                var decision = decision
                decision.chosen = decision.recommended
                return decision
            }
            design.intent.decisions = answered
            let updated = try await makePlan(answered)
            try updated.edit(library: library, description: testCase.description).apply(to: &design)
            let earlier = Set(answered.map(\.id))
            let asked = updated.decisions.filter { !earlier.contains($0.id) }
            for decision in asked { print("    new question: \(decision.id): \(decision.question)") }
            checks.append(Check(name: "update asks nothing again", passed: asked.isEmpty, detail: asked.map(\.question).joined(separator: " | ")))
            checks.append(Check(name: "update keeps the answers", passed: answered.allSatisfy { old in design.intent.decisions.contains { $0.id == old.id && $0.chosen == old.chosen } }, detail: ""))
            if let userSize {
                let kept = design.board.bounds.width == userSize.width && design.board.bounds.height == userSize.height
                checks.append(Check(name: "update keeps the board size", passed: kept || answered.contains { $0.id == "board-size" }, detail: "\(design.board.bounds.width) × \(design.board.bounds.height)"))
            }
        }
        if let directory = option("--keep") {
            try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            try? JSONEncoder().encode(design).write(to: URL(fileURLWithPath: directory).appending(path: "\(testCase.name)-plan.json"))
            let holes = design.board.holes.map { "(\($0.position.x.millimeters), \($0.position.y.millimeters)) ⌀\($0.keepoutDiameter.millimeters)" }
            print("  board \(design.board.bounds), holes \(holes.joined(separator: " "))")
            for (planned, part) in zip(plan.parts.flatMap { Array(repeating: $0, count: $0.quantity) }, design.parts) {
                print("  \(part.reference) \(planned.libraryID) \(planned.placement.rawValue)\(planned.atEdge ? " edge" : "") at (\(part.placement.position.x.millimeters), \(part.placement.position.y.millimeters)) rot \(part.placement.rotation)")
            }
        }

        if stage == "revise" {
            for revision in testCase.revisions ?? [] {
                print("  ↳ \(revision.request)")
                let state: ClaudeCode.CircuitState
                if viaAPI {
                    let (result, usage) = try await CircuitDesigner(client: client, model: model, library: library).revise(design, request: revision.request)
                    cost += usage.cost(for: model) ?? 0
                    state = ClaudeCode.CircuitState(design: result.design, added: result.addedParts, summary: result.summary, notes: result.notes, toolCalls: 0)
                } else {
                    let (result, run) = try ClaudeCode.reviseCircuit(design, request: revision.request, model: model, library: library)
                    cost += run.equivalentCost
                    state = result
                }
                checks.append(Check(name: "finished with a summary", passed: state.summary != nil, detail: state.summary ?? ""))
                checks += gradeRevision(design, state.design, revision)
            }
        }

        // The app's whole path, on the API or the subscription: questions answered as
        // recommended and planned again, Start (complete, pours, routing,
        // double-check, datasheets, engineering review), one Ask Claude
        // request as the app runs it, then the review before ordering.
        if stage == "full" {
            // On the subscription the review and datasheets go through
            // `claude -p` and the circuit through Claude Code's tool loop.
            let thinker: any AIClient = viaAPI ? client : ClaudeCodeClient()
            let datasheets = URL(fileURLWithPath: option("--datasheets") ?? NSTemporaryDirectory()).appending(path: "datasheets")
            DatasheetReader.loadSaved(into: library, from: datasheets)
            let designer = CircuitDesigner(client: client, model: model, library: library)
            @Sendable func complete(_ design: Design) async throws -> (result: CircuitResult, usage: ClaudeUsage) {
                if viaAPI { return try await designer.complete(design) }
                let (state, run) = try await Task.detached { try ClaudeCode.completeCircuit(design, model: model, library: library) }.value
                return try ClaudeCode.circuitResult(state, run)
            }
            @Sendable func reviseCircuit(_ design: Design, _ request: String) async throws -> (result: CircuitResult, usage: ClaudeUsage) {
                if viaAPI { return try await designer.revise(design, request: request) }
                let (state, run) = try await Task.detached { try ClaudeCode.reviseCircuit(design, request: request, model: model, library: library) }.value
                return try ClaudeCode.circuitResult(state, run)
            }
            let keep = option("--keep").map { URL(fileURLWithPath: $0) }
            if let keep { try? FileManager.default.createDirectory(at: keep, withIntermediateDirectories: true) }
            func save(_ design: Design, _ step: String) {
                guard let keep else { return }
                try? JSONEncoder().encode(design).write(to: keep.appending(path: "\(testCase.name)-\(step).json"))
            }
            func stamp() -> String { String(format: "%4.0f s", Date().timeIntervalSince(started)) }
            let status: @Sendable (PipelineStatus) -> Void = { status in
                print("    · \(status.title)\(status.detail.map { " — \($0)" } ?? "")")
            }
            let review: DoubleCheck.Review = { design, checks, status in
                let reader = DatasheetReader(client: thinker, model: model, library: library, directory: datasheets)
                let read = try await reader.read(design) { status(PipelineStatus($0)) }
                let (result, usage) = try await EngineeringReview(client: thinker, model: model, library: library)
                    .review(design, request: nil, checks: checks)
                return DoubleCheck.ReviewPass(result: result, usage: read.usage + usage, datasheetsRead: read.read, datasheetProblems: read.problems)
            }
            let revise: DoubleCheck.Revise = { design, request in
                let (result, usage) = try await reviseCircuit(design, request)
                return (result.design, usage)
            }
            func report(_ check: DoubleCheck, _ label: String) {
                print("  [\(label)] \(check.summary.replacingOccurrences(of: "\n", with: " / "))")
                print("    shorts \(check.shorts), remaining \(check.remaining.count), review left \(check.reviewLeft.count), decisions \(check.decisions.count), passed \(check.reviewPassed)")
                for line in check.log.split(separator: "\n") { print("    | \(line)") }
                for problem in check.remaining { print("    ! \(problem)") }
                for message in check.reviewMessages { print("    ? \(message)") }
            }

            if !design.intent.decisions.isEmpty {
                design.intent.decisions = design.intent.decisions.map { decision in
                    var decision = decision
                    decision.chosen = decision.recommended
                    return decision
                }
                let updated = try await makePlan(design.intent.decisions)
                try updated.edit(library: library, description: testCase.description).apply(to: &design)
                print("  \(stamp()) planned again with \(design.intent.decisions.count) answers")
            }
            save(design, "plan")

            print("  \(stamp()) Start")
            guard let outcome = try await StartPipeline.run(design, complete: { try await complete($0) }, revise: revise, review: review, status: status, routingProgress: { _ in }) else {
                throw ClaudeError.malformedResponse("routing was cancelled")
            }
            cost += outcome.usage.cost(for: model) ?? 0
            design = outcome.design
            save(design, "start")
            print("  \(stamp()) Start: \(outcome.circuit.summary)")
            for note in outcome.circuit.notes { print("    note: \(note)") }
            report(outcome.check, "start")
            checks.append(Check(name: "start: no shorts", passed: outcome.check.shorts == 0, detail: "\(outcome.check.shorts)"))
            checks.append(Check(name: "start: all routed", passed: Routing.unroutedNets(design).isEmpty, detail: "\(Routing.unroutedNets(design).count) nets"))
            checks.append(Check(name: "start: checks clean", passed: outcome.check.remaining.isEmpty, detail: outcome.check.remaining.prefix(3).joined(separator: "; ")))
            checks.append(Check(name: "start: review passed", passed: outcome.check.reviewPassed, detail: outcome.check.reviewLeft.map(\.text).prefix(2).joined(separator: "; ")))

            if let request = option("--request-\(testCase.name)") ?? testCase.revisions?.first?.request {
                print("  \(stamp()) Ask: \(request)")
                let (result, usage) = try await reviseCircuit(design, request)
                cost += usage.cost(for: model) ?? 0
                var changed = result.design
                if changed.clearCopper(invalidatedSince: design) && !changed.nets.isEmpty {
                    changed = await Routing.route(changed).design
                }
                print("    reply: \(result.summary)")
                for note in result.notes { print("    note: \(note)") }
                if changed != design {
                    let (checked, check) = try await DoubleCheck.run(changed, revise: revise, review: review, status: status, routingProgress: { _ in })
                    cost += check.usage.cost(for: model) ?? 0
                    report(check, "ask")
                    checks.append(Check(name: "ask: no shorts", passed: check.shorts == 0, detail: "\(check.shorts)"))
                    checks.append(Check(name: "ask: all routed", passed: Routing.unroutedNets(checked).isEmpty, detail: "\(Routing.unroutedNets(checked).count) nets"))
                    checks.append(Check(name: "ask: review passed", passed: check.reviewPassed, detail: check.reviewLeft.map(\.text).prefix(2).joined(separator: "; ")))
                    design = checked
                } else {
                    checks.append(Check(name: "ask: changed the board", passed: false, detail: result.summary))
                }
                save(design, "ask")
            }

            print("  \(stamp()) Review before ordering")
            let (final, check) = try await DoubleCheck.run(design, revise: revise, review: review, status: status, routingProgress: { _ in })
            cost += check.usage.cost(for: model) ?? 0
            report(check, "pre-order")
            save(final, "final")
            checks.append(Check(name: "pre-order: no shorts", passed: check.shorts == 0, detail: "\(check.shorts)"))
            checks.append(Check(name: "pre-order: all routed", passed: Routing.unroutedNets(final).isEmpty, detail: "\(Routing.unroutedNets(final).count) nets"))
            checks.append(Check(name: "pre-order: review passed", passed: check.reviewPassed, detail: check.reviewLeft.map(\.text).prefix(2).joined(separator: "; ")))
            checks.append(Check(name: "pre-order: nothing left", passed: check.remaining.isEmpty, detail: check.remaining.prefix(3).joined(separator: "; ")))
        }

        if stage == "start", let startChecks = testCase.start {
            if viaAPI {
                let designer = CircuitDesigner(client: client, model: model, library: library)
                let (result, usage) = try await designer.complete(design)
                cost += usage.cost(for: model) ?? 0
                tokens += usage.totalTokens
                // The app's double-check: the checks run and the model fixes
                // what they find (routing aside), kept if better.
                var finished = result.design
                var fixNotes: [String] = []
                let found = DesignReview.findings(in: finished, unrouted: false)
                var remaining = found
                if !found.isEmpty {
                    let (fixed, fixUsage) = try await designer.revise(finished, request: DesignReview.request(for: found))
                    cost += fixUsage.cost(for: model) ?? 0
                    tokens += fixUsage.totalTokens
                    let after = DesignReview.findings(in: fixed.design, unrouted: false)
                    if after.count < found.count {
                        finished = fixed.design
                        remaining = after
                        fixNotes = [fixed.summary] + fixed.notes
                    }
                }
                checks.append(Check(name: "double-check leaves no problems", passed: remaining.isEmpty, detail: "found \(found.count), left \(remaining.count)\(remaining.isEmpty ? "" : ": " + remaining.prefix(3).joined(separator: "; "))"))
                checks += gradeStart(finished, addedParts: result.addedParts.count, startChecks)
                checks += gradeGuidelines(firstPass: result.design, finished: finished)
                if let directory = option("--keep") {
                    try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
                    try? JSONEncoder().encode(finished).write(to: URL(fileURLWithPath: directory).appending(path: "\(testCase.name).json"))
                    // The first pass's notes can describe problems the fix round then solved.
                    print("  first pass summary: \(result.summary)\n  first pass notes: \(result.notes.joined(separator: " | "))")
                    if !fixNotes.isEmpty { print("  after the double-check: \(fixNotes.joined(separator: " | "))") }
                }
            } else {
                var (state, run) = try ClaudeCode.completeCircuit(design, model: model, library: library)
                cost += run.equivalentCost
                // As in the app, a final answer without `finish` counts as the summary.
                let summary = state.summary ?? (run.text.isEmpty ? nil : run.text)
                checks.append(Check(name: "finished with a summary", passed: summary != nil, detail: "\(state.toolCalls) tool calls, \(run.turns) turns\(state.summary == nil ? ", no finish call" : "")"))
                // As in the app, the checks run and Claude fixes what they
                // find (routing aside: evals don't route), kept if better.
                let firstPass = state.design
                var fixNotes: [String] = []
                let found = DesignReview.findings(in: state.design, unrouted: false)
                var remaining = found
                if !found.isEmpty {
                    let (fixed, fixRun) = try ClaudeCode.reviseCircuit(state.design, request: DesignReview.request(for: found), model: model, library: library)
                    cost += fixRun.equivalentCost
                    let after = DesignReview.findings(in: fixed.design, unrouted: false)
                    if after.count < found.count {
                        state.design = fixed.design
                        remaining = after
                        fixNotes = (fixed.summary.map { [$0] } ?? []) + fixed.notes
                    }
                }
                checks.append(Check(name: "double-check leaves no problems", passed: remaining.isEmpty, detail: "found \(found.count), left \(remaining.count)\(remaining.isEmpty ? "" : ": " + remaining.prefix(3).joined(separator: "; "))"))
                for finding in found.prefix(12) { print("    found: \(finding)") }
                checks += gradeStart(state.design, addedParts: state.added.count, startChecks)
                checks += gradeGuidelines(firstPass: firstPass, finished: state.design)
                if let directory = option("--keep") {
                    try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
                    try? JSONEncoder().encode(state.design).write(to: URL(fileURLWithPath: directory).appending(path: "\(testCase.name).json"))
                    print("  first pass summary: \(summary ?? "—")\n  first pass notes: \(state.notes.joined(separator: " | "))")
                    if !fixNotes.isEmpty { print("  after the double-check: \(fixNotes.joined(separator: " | "))") }
                }
            }
        }
    } catch {
        checks.append(Check(name: "ran without error", passed: false, detail: error.localizedDescription))
    }
    for check in checks {
        print("  \(check.passed ? "✓" : "✗") \(check.name)\(check.detail.isEmpty ? "" : " — \(check.detail)")")
    }
    let passed = checks.filter(\.passed).count
    passedChecks += passed
    totalChecks += checks.count
    totalCost += cost
    totalTokens += tokens
    let spent = model.price == nil && tokens > 0 ? "\(tokens / 1_000)k tokens" : String(format: "$%.3f", cost)
    print(String(format: "  %d/%d checks, %@, %.0f s\n", passed, checks.count, spent, Date().timeIntervalSince(started)))
    report.append(["case": testCase.name, "passed": passed, "total": checks.count, "cost": cost, "failures": checks.filter { !$0.passed }.map { "\($0.name): \($0.detail)" }])
}

let totalSpent = model.price == nil && totalTokens > 0 ? "\(totalTokens / 1_000)k tokens" : String(format: "$%.2f", totalCost)
print("Total: \(passedChecks)/\(totalChecks) checks passed, \(totalSpent)")
let resultsURL = root.appending(path: "Evals/results")
try? FileManager.default.createDirectory(at: resultsURL, withIntermediateDirectories: true)
let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
let summary: [String: Any] = ["model": model.id, "stage": stage, "passed": passedChecks, "total": totalChecks, "cost": totalCost, "cases": report]
try JSONSerialization.data(withJSONObject: summary, options: [.prettyPrinted, .sortedKeys]).write(to: resultsURL.appending(path: "\(stamp)-\(model.id.replacingOccurrences(of: "/", with: "_")).json"))
