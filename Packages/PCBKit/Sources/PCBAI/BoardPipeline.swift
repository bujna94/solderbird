import Foundation
import PCBCore
import PCBRoute
import PCBRules

/// What a pipeline is doing, for the progress line: a step and, while it
/// runs, a detail such as the routing progress.
public struct PipelineStatus: Hashable, Sendable {
    public var title: String
    public var detail: String?

    public init(_ title: String, detail: String? = nil) {
        self.title = title
        self.detail = detail
    }
}

/// Automatic routing, used by Start, the double-check and Autoroute.
public enum Routing {
    /// Routes every unrouted connection, keeping existing copper. Returns the
    /// design with the new tracks and vias, and how many connections are left.
    public static func route(_ design: Design, nets: Set<ID<Net>>? = nil, progress: (@Sendable (String) -> Void)? = nil) async -> (design: Design, unrouted: Int, cancelled: Bool, tooLarge: Bool) {
        let result = await Autorouter().route(design, nets: nets) { update in
            progress?(describe(update))
        }
        guard !result.isCancelled else { return (design, 0, true, false) }
        var routed = design
        do {
            try result.edit.apply(to: &routed)
        } catch {
            return (design, result.unrouted.count, false, result.isBoardTooLarge)
        }
        return (routed, result.unrouted.count, false, result.isBoardTooLarge)
    }

    /// Re-routes just `nets`, as after a part moved: their copper that
    /// leads nowhere goes, then their missing connections are routed.
    /// Every other net's copper stays as it is. `removed` counts the track
    /// pieces and vias taken away.
    public static func reroute(_ design: Design, nets: Set<ID<Net>>, progress: (@Sendable (String) -> Void)? = nil) async -> (design: Design, unrouted: Int, removed: Int, cancelled: Bool, tooLarge: Bool) {
        let known = Set(design.nets.map(\.id))
        let nets = nets.intersection(known)
        guard !nets.isEmpty else { return (design, 0, 0, false, false) }
        var pruned = design
        let dead = pruned.removeDeadCopper(on: nets, fills: design.zones.isEmpty ? nil : ZoneFiller.fill(design))
        let routed = await route(pruned, nets: nets, progress: progress)
        guard !routed.cancelled else { return (design, 0, 0, true, false) }
        return (routed.design, routed.unrouted, dead.tracks.count + dead.vias.count, false, routed.tooLarge)
    }

    public static let tooLargeMessage = "The board is too large for the autorouter (it handles up to about 490 × 490 mm on four layers). Route it by hand, or split it into smaller boards."

    public static func describe(_ progress: Autorouter.Progress) -> String {
        let text = switch progress.phase {
        case .preparing: "Preparing the board…"
        case .routing: "Routed \(progress.routedNets) of \(progress.totalNets) nets"
        case .resolving: "Untangling \(progress.conflictingNets) crowded net\(progress.conflictingNets == 1 ? "" : "s") (pass \(progress.iteration))"
        case .cleaningUp: "Straightening tracks…"
        case .finished: "Done"
        @unknown default: "Routing…"
        }
        // Later attempts start over; say so, or the count seems to go backwards.
        guard progress.attempt > 1, progress.phase != .finished else { return text }
        return "Trying another way (\(progress.attempt)): \(text.prefix(1).lowercased() + text.dropFirst())"
    }
}

/// After the AI works on the board, every check runs on the result; what
/// they find goes back to the AI to fix, round after round while it makes
/// progress, and the conversation says what was checked and what's left.
public struct DoubleCheck: Sendable {
    /// What the checks found before the AI's second look, and after.
    public var found: [String] = []
    public var remaining: [String] = []
    /// Shorts still on the board at the end. The board can't be ordered
    /// until they're fixed.
    public var shorts = 0
    /// Tracks and vias taken out because they shorted, leaving those
    /// connections to route by hand.
    public var removedShortingCopper = false
    /// Why the fixing stopped early, when the AI couldn't be asked (the
    /// network, its service): the board stands as it was by then.
    public var stoppedEarly: String?
    public var usage = ClaudeUsage()
    /// What the fixing did to the parts ("moved TH1 to (2, 9.9)"): the
    /// AI's reply was written before it, and would say otherwise.
    public var changes: [String] = []
    /// Each round of fixing, for the reply's log.
    public var rounds: [Round] = []

    public struct Round: Sendable {
        /// What the checks found going in.
        public var findings: [String]
        public var aiSeconds: Double = 0
        public var routingSeconds: Double = 0
        public var usage = ClaudeUsage()
        /// How many problems were left after it, when it got that far.
        public var left: Int?
        /// Kept: it left fewer problems than it found.
        public var kept = false
    }

    /// The rounds, for the reply's log.
    public var log: String {
        guard !found.isEmpty else { return "Double-check: no problems." }
        var lines = ["Double-check: \(found.count) found, \(remaining.count) left."]
        for (index, round) in rounds.enumerated() {
            var line = "Round \(index + 1): \(round.findings.count) going in; AI \(Self.duration(round.aiSeconds)), \(round.usage.inputTokens) in / \(round.usage.outputTokens) out tokens"
            if round.routingSeconds > 0 { line += "; routing \(Self.duration(round.routingSeconds))" }
            if let left = round.left { line += "; \(left) left, \(round.kept ? "kept" : "dropped")" }
            lines.append(line)
            lines += round.findings.prefix(15).map { "  - \($0)" }
            if round.findings.count > 15 { lines.append("  - … \(round.findings.count - 15) more") }
        }
        if let stoppedEarly { lines.append("Stopped early: \(stoppedEarly)") }
        return lines.joined(separator: "\n")
    }

    /// "4 min 10 s", "35 s".
    public static func duration(_ seconds: Double) -> String {
        let whole = Int(seconds.rounded())
        return whole >= 60 ? "\(whole / 60) min \(whole % 60) s" : "\(whole) s"
    }

    /// Rounds of fixing, at most. Each is a full AI call and a reroute.
    public static let maxRounds = 3

    public init() {}

    /// For the footnote under the AI's reply.
    public var summary: String {
        let text = outcome
        guard !changes.isEmpty else { return text }
        let shown = changes.count > 4 ? changes.prefix(3) + ["\(changes.count - 3) more changes"] : changes[...]
        let list = shown.count == 1 ? shown[0] : shown.dropLast().joined(separator: ", ") + " and " + shown.last!
        return text + " Doing so, it " + list + "."
    }

    private var outcome: String {
        if found.isEmpty { return "Double-checked: no problems found." }
        let fixed = found.count - remaining.count
        if stoppedEarly != nil {
            return "Double-checked: fixed \(max(fixed, 0)) of \(found.count) problems the checks found, then the AI couldn't be reached. Ask it to fix the rest when you like."
        }
        if remaining.isEmpty { return "Double-checked: fixed \(found.count == 1 ? "the 1 problem" : "all \(found.count) problems") the checks found." }
        return "Double-checked: fixed \(max(fixed, 0)) of \(found.count) problems the checks found."
    }

    /// Said in red when shorts are left: the board isn't finished.
    public var shortsMessage: String? {
        guard shorts > 0 else { return nil }
        return "Not finished: \(shorts == 1 ? "1 short is" : "\(shorts) shorts are") left on the board, so it can't be exported or ordered yet. Move the parts involved apart (they're outlined in red), then route again or ask for a fix."
    }

    /// Asks the AI for a change: the design to change and the request, giving
    /// back the changed design and what the call used.
    public typealias Revise = @Sendable (Design, String) async throws -> (design: Design, usage: ClaudeUsage)

    /// Runs the checks on `design` and, while they find anything, has the AI
    /// fix it and reroutes. A round's fix is kept only if it leaves fewer
    /// problems; the rounds stop when one doesn't. Copper that still shorts
    /// at the end is taken out, so nothing shorted is left routed.
    public static func run(
        _ design: Design,
        revise: Revise,
        status: @escaping @Sendable (PipelineStatus) -> Void,
        routingProgress: @escaping @Sendable (String) -> Void
    ) async throws -> (design: Design, check: DoubleCheck) {
        status(PipelineStatus("Double-checking…"))
        var check = DoubleCheck()
        check.found = await Task.detached { DesignReview.findings(in: design) }.value
        var current = design
        var findings = check.found

        for round in 1...maxRounds where !findings.isEmpty {
            status(PipelineStatus(
                round == 1 ? "Fixing what the checks found…" : "Fixing what's left (round \(round) of \(maxRounds))…",
                detail: findings.count == 1 ? "1 problem" : "\(findings.count) problems"
            ))
            // The board is finished by now. If the AI can't be asked for a
            // fix (the network, its service), the board stands as it is, its
            // problems listed, rather than being lost with the failure.
            let clock = ContinuousClock()
            var round = Round(findings: findings)
            let revised: Design, usage: ClaudeUsage
            let asked = clock.now
            do {
                (revised, usage) = try await revise(current, DesignReview.request(for: findings))
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                check.stoppedEarly = error.localizedDescription
                round.aiSeconds = Self.seconds(clock.now - asked)
                check.rounds.append(round)
                break
            }
            round.aiSeconds = Self.seconds(clock.now - asked)
            round.usage = usage
            check.usage = check.usage + usage
            try Task.checkCancellation()
            var fixed = revised
            if fixed.clearCopper(invalidatedSince: current) && !fixed.nets.isEmpty {
                status(PipelineStatus("Routing the fixes…"))
                let routed = clock.now
                let routing = await Routing.route(fixed, progress: routingProgress)
                round.routingSeconds = Self.seconds(clock.now - routed)
                try Task.checkCancellation()
                if !routing.cancelled { fixed = routing.design }
            }
            let fixedDesign = fixed
            let remaining = await Task.detached { DesignReview.findings(in: fixedDesign) }.value
            round.left = remaining.count
            round.kept = remaining.count < findings.count
            check.rounds.append(round)
            guard remaining.count < findings.count else { break }
            current = fixed
            findings = remaining
        }

        // Shorts the AI couldn't fix: take the copper out rather than leave
        // it shorted, and try routing those connections again.
        if !current.shorts.isEmpty {
            var cleared = current
            if cleared.removeShortingCopper() {
                check.removedShortingCopper = true
                status(PipelineStatus("Rerouting around the shorts…"))
                let routing = await Routing.route(cleared, progress: routingProgress)
                try Task.checkCancellation()
                // Shorts between pads stay either way; keep the reroute
                // unless it added any.
                current = !routing.cancelled && routing.design.shorts.count <= cleared.shorts.count ? routing.design : cleared
            }
            let final = current
            findings = await Task.detached { DesignReview.findings(in: final) }.value
        }
        let final = current
        check.shorts = await Task.detached { final.shorts.count }.value
        check.remaining = findings
        check.changes = Self.partChanges(from: design, to: current)
        return (current, check)
    }

    static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    /// The parts added, taken off, moved, turned or put on the other side
    /// between `before` and `after`, largest first by reference.
    static func partChanges(from before: Design, to after: Design) -> [String] {
        func format(_ value: Length) -> String {
            String(format: "%.2f", value.millimeters).replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
        }
        func at(_ placement: Placement) -> String {
            "(\(format(placement.position.x)), \(format(placement.position.y)))"
        }
        var changes: [(reference: String, text: String)] = []
        let earlier = Dictionary(before.parts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let later = Set(after.parts.map(\.id))
        for part in after.parts {
            guard let old = earlier[part.id] else {
                changes.append((part.reference, "added \(part.reference) at \(at(part.placement))"))
                continue
            }
            let (from, to) = (old.placement, part.placement)
            if from.side != to.side {
                changes.append((part.reference, "put \(part.reference) on the \(to.side.rawValue) side at \(at(to))"))
            } else if from.position.distance(to: to.position) > .mm(0.01) {
                changes.append((part.reference, "moved \(part.reference) to \(at(to))"))
            } else if from.rotation != to.rotation {
                changes.append((part.reference, "turned \(part.reference)"))
            }
        }
        for part in before.parts where !later.contains(part.id) {
            changes.append((part.reference, "took \(part.reference) off"))
        }
        return changes.sorted { $0.reference.localizedStandardCompare($1.reference) == .orderedAscending }.map(\.text)
    }
}

/// Start: the AI completes the circuit, ground pours and routing follow,
/// and the double-check fixes what the checks find.
public enum StartPipeline {
    public struct Outcome: Sendable {
        /// The finished board.
        public var design: Design
        /// What the AI said about completing the circuit.
        public var circuit: CircuitResult
        public var tooLargeToRoute: Bool
        public var check: DoubleCheck
        /// Everything the AI calls used, the double-check's included.
        public var usage: ClaudeUsage
    }

    /// Completes the circuit of a design, giving back what the call used.
    public typealias Complete = @Sendable (Design) async throws -> (result: CircuitResult, usage: ClaudeUsage)

    /// Runs Start on `design`. Nil if routing was cancelled. `wired` gets
    /// the board as soon as the circuit is complete, before routing, so the
    /// AI's work can be kept if what follows is cut off.
    public static func run(
        _ design: Design,
        complete: Complete,
        revise: DoubleCheck.Revise,
        status: @escaping @Sendable (PipelineStatus) -> Void,
        routingProgress: @escaping @Sendable (String) -> Void,
        wired: (@Sendable (Design, CircuitResult) -> Void)? = nil
    ) async throws -> Outcome? {
        status(PipelineStatus("Step 1 of 3 · Completing the circuit…"))
        let (result, usage) = try await complete(design)
        try Task.checkCancellation()

        status(PipelineStatus("Step 2 of 3 · Adding ground pours…"))
        var completed = result.design
        // A connector at an edge faces out, so a cable can reach it.
        completed.turnEdgeConnectorsOutward()
        // On a board whose size the AI picked, the parts come together and
        // the board shrinks around them.
        // An edge that came in may now be at a connector: it turns too.
        if completed.intent.boardSize == nil, completed.parts.allSatisfy({ $0.origin == .ai }), completed.compactParts() {
            completed.turnEdgeConnectorsOutward()
        }
        // A connector alone at its edge sits in the middle of it.
        completed.centerEdgeConnectors()
        // Its pins' labels will have room beside them.
        completed.makeRoomForPinLabels()
        completed.addGroundPours()
        wired?(completed, result)

        status(PipelineStatus("Step 3 of 3 · Routing…"))
        let routing = await Routing.route(completed, progress: routingProgress)
        guard !Task.isCancelled, !routing.cancelled else { return nil }
        completed = routing.design
        // A size the AI picked loses the margins nothing needed; one the
        // user set stays, and so does a board with parts the user placed.
        if completed.intent.boardSize == nil, completed.parts.allSatisfy({ $0.origin == .ai }) { completed.trimEmptyMargins() }

        var (checked, check) = try await DoubleCheck.run(completed, revise: revise, status: status, routingProgress: routingProgress)
        // With the parts where they'll stay, each connector's pins get their
        // nets printed beside them.
        checked.labelConnectorPins()
        // The AI's notes were printed before the parts settled: any now over
        // pads or past the edge move beside the nearest part with room.
        checked.moveAINotesClear()
        return Outcome(design: checked, circuit: result, tooLargeToRoute: routing.tooLarge, check: check, usage: usage + check.usage)
    }
}
