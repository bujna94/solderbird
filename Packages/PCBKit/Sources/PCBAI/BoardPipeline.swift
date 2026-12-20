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
        let checker = DesignRuleChecker(profile: FabProfile.presets.first { $0.id == design.board.fabProfileID })
        func openElsewhere(_ design: Design) -> [ID<Net>: Int] {
            Dictionary(grouping: checker.ratsnest(for: design).filter { !nets.contains($0.net) }, by: \.net).mapValues(\.count)
        }
        let before = openElsewhere(pruned)
        var routed = await route(pruned, nets: nets, progress: progress)
        guard !routed.cancelled else { return (design, 0, 0, true, false) }
        // A new track can cut another net's pour in two, leaving that net a
        // connection short: those nets are routed too, and counted.
        if !routed.tooLarge {
            let cut = Set(openElsewhere(routed.design).filter { $0.value > before[$0.key, default: 0] }.keys)
            if !cut.isEmpty {
                let rest = await route(routed.design, nets: cut, progress: progress)
                guard !rest.cancelled else { return (design, 0, 0, true, false) }
                routed = (rest.design, routed.unrouted + rest.unrouted, false, rest.tooLarge)
            }
        }
        return (routed.design, routed.unrouted, dead.tracks.count + dead.vias.count, false, routed.tooLarge)
    }

    /// How many connections the whole board still lacks.
    public static func unroutedCount(_ design: Design) -> Int {
        DesignRuleChecker(profile: FabProfile.presets.first { $0.id == design.board.fabProfileID }).ratsnest(for: design).count
    }

    /// `design` with the tracks and vias that short or crowd another net
    /// lifted and their nets routed again (the whole board too, if they
    /// don't all fit). nil when nothing crowds, or routing again leaves as
    /// many conflicts or more shorts. `left`, the conflicts still there.
    public static func rerouteCrowded(_ design: Design, progress: (@Sendable (String) -> Void)? = nil) async -> (design: Design?, unrouted: Int, left: Int, cancelled: Bool) {
        var cleared = design
        let before = design.copperConflicts.count, shorts = design.shorts.count
        let nets = cleared.removeConflictingCopper()
        guard !nets.isEmpty else { return (nil, 0, before, false) }
        let first = await reroute(cleared, nets: nets, progress: progress)
        guard !first.cancelled else { return (nil, 0, before, true) }
        let done = first.tooLarge || first.unrouted == 0
            ? (design: first.design, unrouted: first.unrouted, cancelled: false, wholeBoard: false)
            : await finish(first.design, unrouted: first.unrouted, progress: progress)
        guard !done.cancelled else { return (nil, 0, before, true) }
        let left = done.design.copperConflicts.count
        guard left < before, done.design.shorts.count <= shorts else { return (nil, 0, before, false) }
        return (done.design, done.unrouted, left, false)
    }

    /// The nets with connections still to make.
    public static func unroutedNets(_ design: Design) -> Set<ID<Net>> {
        let checker = DesignRuleChecker(profile: FabProfile.presets.first { $0.id == design.board.fabProfileID })
        return Set(checker.ratsnest(for: design).map(\.net))
    }

    /// The connections routing left, named for the user: "GND (C3 pin 2 to
    /// U4 pin 2), +5V (L2 pin 1 to C12 pin 1)". At most `limit`, then how
    /// many more.
    public static func unroutedConnections(_ design: Design, limit: Int = 4) -> String {
        let checker = DesignRuleChecker(profile: FabProfile.presets.first { $0.id == design.board.fabProfileID })
        func name(_ pin: PinReference) -> String { "\(design.part(pin.part)?.reference ?? "?") pin \(pin.pad)" }
        let lines = checker.ratsnest(for: design)
        var named = lines.prefix(limit).map { "\(design.net($0.net)?.name ?? "a net") (\(name($0.from)) to \(name($0.to)))" }
        if lines.count > limit { named.append("\(lines.count - limit) more") }
        return named.joined(separator: ", ")
    }

    /// Routes the whole board again: the router's own tracks and vias come
    /// up (the user's and locked ones stay) and every connection is routed
    /// afresh. For when copper laid earlier boxes in the last few.
    public static func routeAgain(_ design: Design, progress: (@Sendable (String) -> Void)? = nil) async -> (design: Design, unrouted: Int, cancelled: Bool, tooLarge: Bool) {
        var lifted = design
        lifted.tracks.removeAll { $0.origin == .ai && !$0.locked }
        lifted.vias.removeAll { $0.origin == .ai && !$0.locked }
        return await route(lifted, progress: progress)
    }

    /// After routing left connections, tries harder: their nets again with
    /// loose ends lifted, then the whole board from scratch. Keeps the try
    /// that leaves the fewest unrouted without adding shorts; `wholeBoard`
    /// says the board was routed again from scratch.
    public static func finish(_ routed: Design, unrouted: Int, progress: (@Sendable (String) -> Void)? = nil) async -> (design: Design, unrouted: Int, cancelled: Bool, wholeBoard: Bool) {
        guard unrouted > 0 else { return (routed, 0, false, false) }
        let shorts = routed.shorts.count
        var best = (design: routed, unrouted: unrouted), wholeBoard = false
        let again = await reroute(routed, nets: unroutedNets(routed), progress: progress)
        guard !again.cancelled else { return (routed, unrouted, true, false) }
        if again.unrouted < best.unrouted, again.design.shorts.count <= shorts { best = (again.design, again.unrouted) }
        if best.unrouted > 0 {
            let fresh = await routeAgain(best.design, progress: progress)
            guard !fresh.cancelled else { return (routed, unrouted, true, false) }
            if fresh.unrouted < best.unrouted, fresh.design.shorts.count <= shorts {
                best = (fresh.design, fresh.unrouted)
                wholeBoard = true
            }
        }
        return (best.design, best.unrouted, false, wholeBoard)
    }

    /// The board on four copper layers, routed again from scratch, when two
    /// layers left connections and four make every one: nil when four
    /// don't, or the board already has four or more. The ground pour gets
    /// a plane on the first inner layer too, as Start gives a four-layer
    /// board. Nothing is changed; the caller offers it.
    public static func onFourLayers(_ design: Design, progress: (@Sendable (String) -> Void)? = nil) async -> (design: Design?, cancelled: Bool) {
        guard design.board.stackup.copperLayerCount < 4 else { return (nil, false) }
        var stackup = design.board.stackup
        stackup.copperLayerCount = 4
        var four = design
        guard (try? DesignEdit.setStackup(stackup).apply(to: &four)) != nil else { return (nil, false) }
        let bottom = CopperLayer.bottom(of: stackup)
        let inner = CopperLayer(index: 1)
        if !four.zones.contains(where: { $0.layer == inner }),
           let ground = four.zones.first(where: { $0.layer == bottom && $0.net.flatMap(four.net)?.netClass == .ground })?.net
            ?? four.zones.first(where: { $0.layer == bottom })?.net {
            four.zones.append(Zone(net: ground, layer: inner, outline: four.board.outline.contour, origin: .ai))
        }
        let routed = await routeAgain(four, progress: progress)
        guard !routed.cancelled else { return (nil, true) }
        guard routed.unrouted == 0, !routed.tooLarge, routed.design.shorts.count <= design.shorts.count else { return (nil, false) }
        return (routed.design, false)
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

    // The engineering review, after the checks.

    /// Whether it ran.
    public var reviewed = false
    /// What it found to fix the first time, and what a second look after
    /// the fixing still finds (or, the fix not kept, the same).
    public var reviewFound: [EngineeringReview.Finding] = []
    public var reviewLeft: [EngineeringReview.Finding] = []
    /// Its fixing made other problems, so it was undone.
    public var reviewFixUndone = false
    /// How many of `reviewFound` were fixed and kept.
    public var reviewFixed = 0
    /// What depends on the user.
    public var decisions: [EngineeringReview.Finding] = []
    /// The checks' findings it says are wrong for this board, left out of
    /// `remaining`.
    public var falseAlarms: [EngineeringReview.FalseAlarm] = []
    /// What it made of the safety review's points, for the board as the
    /// double-check leaves it. Empty when no look at that board finished.
    public var points: [PointCheck] = []
    public var datasheetsRead: [String] = []
    public var datasheetProblems: [String] = []
    /// Why it couldn't finish (the network, its service).
    public var reviewStoppedEarly: String?
    /// The job's spending limit, in dollars, when reaching it is what
    /// stopped the fixing or the review.
    public var limitReached: Double?
    /// The review was left for later: the change kept the circuit as it
    /// was, and the review comes before the board is exported or ordered.
    public var reviewDeferred = false
    var reviewLog: [String] = []
    /// Connections that didn't fit were routed again, the whole board if
    /// need be.
    public var routedAgain = false

    /// The engineering review: reads the datasheets not read yet, then
    /// reviews the board with the checks' findings.
    public typealias Review = @Sendable (Design, [String], @escaping @Sendable (PipelineStatus) -> Void) async throws -> ReviewPass

    public struct ReviewPass: Sendable {
        public var result: EngineeringReview.Result
        public var usage: ClaudeUsage
        public var datasheetsRead: [String]
        public var datasheetProblems: [String]

        public init(result: EngineeringReview.Result, usage: ClaudeUsage = ClaudeUsage(), datasheetsRead: [String] = [], datasheetProblems: [String] = []) {
            self.result = result
            self.usage = usage
            self.datasheetsRead = datasheetsRead
            self.datasheetProblems = datasheetProblems
        }
    }

    /// The review's questions for the user, with answers to pick from:
    /// they go with the board, under Questions.
    public var questions: [Decision] {
        decisions.compactMap(\.asQuestion)
    }

    /// What the review leaves for the user, for the conversation: problems
    /// it couldn't fix, choices, checks it overruled, datasheets unread.
    public var reviewMessages: [String] {
        reviewLeft.map(\.text)
            + decisions.filter { $0.asQuestion == nil }.map { "Your call: \($0.text)" }
            + falseAlarms.map { "Not a problem: \($0.check) \($0.why)" }
            + datasheetProblems
    }

    /// "your $5 spending limit", when that's what stopped the job.
    private var theLimit: String? {
        limitReached.map { "your \(SpendingLimitReached.format($0)) spending limit" }
    }

    /// How to go on after the limit stopped the job.
    static let afterTheLimit = "Raise the limit in Settings, or ask again to carry on."

    private var reviewOutcome: String? {
        if reviewDeferred, !reviewed, reviewStoppedEarly == nil {
            return "Engineering review: not run, as the circuit is as it was. It runs before you export or order."
        }
        guard reviewed || reviewStoppedEarly != nil else { return nil }
        var text: String
        if reviewStoppedEarly != nil, !reviewed, let theLimit {
            text = "Engineering review: not run, as the job had reached \(theLimit). It runs before you export or order."
            // Said once, with the checks' fixing, when that stopped there too.
            if stoppedEarly == nil { text += " " + Self.afterTheLimit }
            return text
        } else if let reviewStoppedEarly, !reviewed {
            text = "The engineering review couldn't run: \(reviewStoppedEarly)."
        } else if reviewFound.isEmpty {
            text = reviewLeft.isEmpty ? "Engineering review: no problems." : "Engineering review: \(Self.count(reviewLeft.count, "problem")), listed below."
        } else if reviewFixed == 0 && reviewFixUndone {
            text = "Engineering review: found \(Self.count(reviewFound.count, "problem")), listed below; fixing them made other problems, so that was undone."
        } else if reviewLeft.isEmpty {
            text = "Engineering review: found and fixed \(Self.count(reviewFixed, "problem"))."
        } else if reviewFixUndone {
            text = "Engineering review: fixed \(Self.count(reviewFixed, "problem")); fixing \(reviewLeft.count == 1 ? "1 more" : "\(reviewLeft.count) more") made other problems, so that was undone. \(reviewLeft.count == 1 ? "It's" : "They're") listed below."
        } else {
            text = "Engineering review: fixed \(Self.count(reviewFixed, "problem")); a last look finds \(reviewLeft.count) more, listed below."
        }
        if reviewed, reviewStoppedEarly != nil, let theLimit {
            text += " It stopped at \(theLimit) before finishing. " + Self.afterTheLimit
        } else if reviewed, let reviewStoppedEarly {
            text += " It couldn't finish: \(reviewStoppedEarly)."
        }
        if !questions.isEmpty { text += questions.count == 1 ? " It has a question for you, under Questions." : " It has \(questions.count) questions for you, under Questions." }
        if !datasheetsRead.isEmpty { text += " It read the datasheet\(datasheetsRead.count == 1 ? "" : "s") of \(Self.list(datasheetsRead))." }
        return text
    }

    static func count(_ number: Int, _ noun: String) -> String {
        number == 1 ? "1 \(noun)" : "\(number) \(noun)s"
    }

    static func list(_ items: [String]) -> String {
        items.count <= 1 ? items.joined() : items.dropLast().joined(separator: ", ") + " and " + items.last!
    }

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
        var lines = [found.isEmpty ? "Double-check: no problems." : "Double-check: \(found.count) found, \(remaining.count) left."]
        for (index, round) in rounds.enumerated() {
            var line = "Round \(index + 1): \(round.findings.count) going in; AI \(Self.duration(round.aiSeconds)), \(round.usage.tokensForLog)"
            if round.routingSeconds > 0 { line += "; routing \(Self.duration(round.routingSeconds))" }
            if let left = round.left { line += "; \(left) left, \(round.kept ? "kept" : "dropped")" }
            lines.append(line)
            lines += round.findings.prefix(15).map { "  - \($0)" }
            if round.findings.count > 15 { lines.append("  - … \(round.findings.count - 15) more") }
        }
        if let stoppedEarly { lines.append("Stopped early: \(stoppedEarly)") }
        lines += reviewLog
        return lines.joined(separator: "\n")
    }

    /// "4 min 10 s", "35 s".
    public static func duration(_ seconds: Double) -> String {
        let whole = Int(seconds.rounded())
        return whole >= 60 ? "\(whole / 60) min \(whole % 60) s" : "\(whole) s"
    }

    /// Rounds of fixing, at most. Each is a full AI call and a reroute.
    public static let maxRounds = 5
    /// Rounds of fixing what the engineering review finds, each followed by
    /// another look, until a look finds nothing.
    public static let maxReviewRounds = 3

    public init() {}

    /// For the footnote under the AI's reply.
    public var summary: String {
        var text = outcome
        if !changes.isEmpty {
            let shown = changes.count > 4 ? changes.prefix(3) + ["\(changes.count - 3) more changes"] : changes[...]
            text += " Doing so, it " + Self.list(Array(shown)) + "."
        }
        if let reviewOutcome { text += "\n" + reviewOutcome }
        return text
    }

    /// The checks' findings the review overruled.
    public var dismissed = 0

    /// The engineering review looked at the final board and left nothing
    /// for the AI to fix (choices for the user aside).
    public var reviewPassed: Bool {
        reviewed && reviewStoppedEarly == nil && reviewLeft.isEmpty
    }

    /// What the review is to leave on the board's record, once the board
    /// is in place: that it passed, and the points it answered. Nil when
    /// it didn't run.
    public var record: DesignEdit? {
        guard reviewed else { return nil }
        return .engineeringReview(passed: reviewPassed, points: points)
    }

    private var outcome: String {
        if found.isEmpty { return "Double-checked: no problems found." }
        let fixed = found.count - remaining.count - dismissed
        if dismissed > 0, remaining.isEmpty {
            return fixed > 0
                ? "Double-checked: fixed \(Self.count(fixed, "problem")) the checks found; the review says the other \(dismissed == 1 ? "isn't one" : "\(dismissed) aren't problems")."
                : "Double-checked: the review says what the checks found \(dismissed == 1 ? "isn't a problem" : "aren't problems") on this board."
        }
        if stoppedEarly != nil, let theLimit {
            return "Double-checked: fixed \(max(fixed, 0)) of \(found.count) problems the checks found, then stopped at \(theLimit). " + Self.afterTheLimit
        }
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
        review: Review? = nil,
        reviewIf: (@Sendable (Design) -> Bool)? = nil,
        status: @escaping @Sendable (PipelineStatus) -> Void,
        routingProgress: @escaping @Sendable (String) -> Void
    ) async throws -> (design: Design, check: DoubleCheck) {
        status(PipelineStatus("Double-checking…"))
        var check = DoubleCheck()
        check.found = await Task.detached { DesignReview.findings(in: design) }.value
        var current = design
        var findings = check.found

        // Copper shorted or crowded by a part that moved: lifting it and
        // routing again takes seconds, where the AI, which doesn't see the
        // copper, takes minutes and guesses.
        let first = try await withConflictsRerouted(current, findings: findings, status: status, routingProgress: routingProgress)
        if first.rerouted {
            check.reviewLog.append("Copper too close rerouted first: \(findings.count) → \(first.findings.count) problems")
            (current, findings) = (first.design, first.findings)
        }

        // Tracks too narrow for their current are the router's to widen: the
        // AI can't set a track's width, and spent rounds of minutes trying.
        if findings.contains(where: Self.isTrackWidth) {
            status(PipelineStatus("Routing again for the current…"))
            let unroutedBefore = await Task.detached { [current] in Routing.unroutedNets(current).count }.value
            let shortsBefore = await Task.detached { [current] in current.shorts.count }.value
            let again = await Routing.routeAgain(current, progress: routingProgress)
            try Task.checkCancellation()
            if !again.cancelled {
                let (after, shorts) = await Task.detached { (DesignReview.findings(in: again.design), again.design.shorts.count) }.value
                let better = after.count < findings.count && shorts <= shortsBefore && again.unrouted <= unroutedBefore
                check.reviewLog.append("Routed again for track widths: \(findings.count) → \(after.count) problems, \(better ? "kept" : "no better")")
                if better {
                    current = again.design
                    findings = after
                }
            }
        }
        // What only routing can change isn't asked of the AI: track widths,
        // and copper too close to another net that rerouting didn't clear.
        // It can't see the copper, and spent an hour and a half guessing at
        // one via.
        for round in 1...maxRounds {
            let routing = await Task.detached { [current] in Set(current.copperConflicts.map(\.message)) }.value
            let askable = findings.filter { !Self.isTrackWidth($0) && !routing.contains($0) }
            guard !askable.isEmpty else { break }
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
                (revised, usage) = try await revise(current, DesignReview.request(for: askable))
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                check.stoppedEarly = error.localizedDescription
                check.limitReached = (error as? SpendingLimitReached)?.limit
                round.aiSeconds = Self.seconds(clock.now - asked)
                check.rounds.append(round)
                break
            }
            round.aiSeconds = Self.seconds(clock.now - asked)
            round.usage = usage
            check.usage = check.usage + usage
            try Task.checkCancellation()
            var fixed = revised
            if fixed.clearCopper(changedSince: current) && !fixed.nets.isEmpty {
                status(PipelineStatus("Routing the fixes…"))
                let routed = clock.now
                let routing = await Routing.route(fixed, progress: routingProgress)
                round.routingSeconds = Self.seconds(clock.now - routed)
                try Task.checkCancellation()
                if !routing.cancelled { fixed = routing.design }
            }
            let fixedDesign = fixed
            var remaining = await Task.detached { DesignReview.findings(in: fixedDesign) }.value
            // A part the fix moved can crowd copper that stayed: the router's.
            let crowded = try await withConflictsRerouted(fixed, findings: remaining, status: status, routingProgress: routingProgress)
            if crowded.rerouted { (fixed, remaining) = (crowded.design, crowded.findings) }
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
        // The review reads the circuit. A change that left it as it was (a
        // part moved, a track rerouted) waits for the review every board
        // gets before it's exported or ordered, rather than paying for one
        // after each such change.
        if let review {
            let checked = current
            if await Task.detached(operation: { reviewIf?(checked) ?? true }).value {
                (current, findings) = try await check.review(current, findings: findings, review: review, revise: revise, status: status, routingProgress: routingProgress)
            } else {
                check.reviewDeferred = true
                check.reviewLog.append("Engineering review: left for export or order, the circuit being as it was")
            }
        }

        // The router keeps the copper it laid before, which can box in the
        // last few connections: route them, then the whole board, again.
        if let again = try await Self.routeAgain(current, findings: findings, status: status, routingProgress: routingProgress) {
            check.reviewLog.append(again.log)
            if again.kept {
                check.routedAgain = true
                (current, findings) = (again.design, again.findings)
            }
        }

        let final = current
        check.shorts = await Task.detached { final.shorts.count }.value
        check.remaining = findings.filter { finding in !check.falseAlarms.contains { Self.same($0.check, finding) } }
        check.dismissed = findings.count - check.remaining.count
        check.changes = Self.partChanges(from: design, to: current)
        return (current, check)
    }

    /// The engineering review of the checked board: what it finds to fix
    /// goes to the AI once, and a second look says what's left. The fix is
    /// kept only if the checks find no more than before.
    mutating func review(
        _ design: Design,
        findings: [String],
        review: Review,
        revise: Revise,
        status: @escaping @Sendable (PipelineStatus) -> Void,
        routingProgress: @escaping @Sendable (String) -> Void
    ) async throws -> (Design, [String]) {
        var current = design, findings = findings
        let clock = ContinuousClock()
        func absorb(_ pass: ReviewPass, _ label: String, since start: ContinuousClock.Instant) {
            reviewed = true
            // Kept from each look, so a later step failing doesn't lose them.
            decisions = pass.result.decisions
            falseAlarms = pass.result.falseAlarms
            points = EngineeringReview.pointChecks(pass.result.points, on: current)
            usage = usage + pass.usage
            datasheetsRead += pass.datasheetsRead
            datasheetProblems += pass.datasheetProblems
            reviewLog.append("\(label): \(Self.duration(Self.seconds(clock.now - start))), \(pass.usage.tokensForLog); \(pass.result.fixes.count) to fix, \(pass.result.decisions.count) to decide, \(pass.result.falseAlarms.count) false alarms")
            if !pass.datasheetsRead.isEmpty { reviewLog.append("  read: \(pass.datasheetsRead.joined(separator: ", "))") }
            reviewLog += pass.datasheetProblems.map { "  - \($0)" }
            reviewLog += pass.result.findings.map { "  - [\($0.severity.rawValue)] \($0.text)" }
            reviewLog += pass.result.falseAlarms.map { "  - [false alarm] \($0.check) \($0.why)" }
            reviewLog += pass.result.points.map { "  - [point \($0.id): \($0.verdict.rawValue)] \($0.note)" }
        }
        do {
            status(PipelineStatus("Engineering review…", detail: "Checking the board against the datasheets"))
            var started = clock.now
            var pass = try await review(current, findings, status)
            absorb(pass, "Engineering review", since: started)
            reviewFound = pass.result.fixes
            reviewLeft = pass.result.fixes
            var cycle = 0
            while !pass.result.fixes.isEmpty, cycle < Self.maxReviewRounds {
                cycle += 1
                let toFix = pass.result.fixes
                if cycle > 1 { reviewFound += toFix }
                status(PipelineStatus("Fixing what the review found…", detail: Self.count(toFix.count, "problem")))
                started = clock.now
                let (revised, fixUsage) = try await revise(current, EngineeringReview.request(for: toFix))
                usage = usage + fixUsage
                var line = "Review fix \(cycle): AI \(Self.duration(Self.seconds(clock.now - started))), \(fixUsage.tokensForLog)"
                try Task.checkCancellation()
                var fixed = revised
                if fixed.clearCopper(changedSince: current) && !fixed.nets.isEmpty {
                    status(PipelineStatus("Routing the fixes…"))
                    let routed = clock.now
                    let routing = await Routing.route(fixed, progress: routingProgress)
                    line += "; routing \(Self.duration(Self.seconds(clock.now - routed)))"
                    try Task.checkCancellation()
                    if !routing.cancelled { fixed = routing.design }
                }
                let shortsBefore = await Task.detached { [current] in current.shorts.count }.value
                func judge(_ design: Design) async -> (findings: [String], fine: Bool) {
                    let (found, shorts) = await Task.detached { (DesignReview.findings(in: design), design.shorts.count) }.value
                    return (found, found.count <= findings.count && shorts <= shortsBefore)
                }
                var (afterFindings, kept) = await judge(fixed)
                reviewLog.append(line + "; checks find \(afterFindings.count) (were \(findings.count))")
                reviewLog += afterFindings.prefix(15).map { "  - \($0)" }
                // Moving parts often leaves copper in their way: lift and
                // reroute it, then let the AI tidy what's left, keeping
                // the review's fixes.
                if !kept, let rerouted = try await Self.rerouteShorts(fixed, status: status, routingProgress: routingProgress) {
                    fixed = rerouted
                    (afterFindings, kept) = await judge(fixed)
                    reviewLog.append("Copper too close rerouted: checks find \(afterFindings.count)")
                }
                if !kept {
                    status(PipelineStatus("Tidying up after the review's fixes…", detail: Self.count(afterFindings.count, "problem")))
                    started = clock.now
                    let tidyRequest = DesignReview.request(for: afterFindings) + "\nThey came from fixing what an engineering review found: keep those fixes."
                    let (tidied, tidyUsage) = try await revise(fixed, tidyRequest)
                    usage = usage + tidyUsage
                    var tidy = tidied
                    var tidyLine = "Tidy-up: AI \(Self.duration(Self.seconds(clock.now - started))), \(tidyUsage.tokensForLog)"
                    try Task.checkCancellation()
                    if tidy.clearCopper(changedSince: fixed) && !tidy.nets.isEmpty {
                        status(PipelineStatus("Routing the fixes…"))
                        let routed = clock.now
                        let routing = await Routing.route(tidy, progress: routingProgress)
                        tidyLine += "; routing \(Self.duration(Self.seconds(clock.now - routed)))"
                        try Task.checkCancellation()
                        if !routing.cancelled { tidy = routing.design }
                    }
                    let tidyJudged = await judge(tidy)
                    reviewLog.append(tidyLine + "; checks find \(tidyJudged.findings.count)")
                    reviewLog += tidyJudged.findings.prefix(15).map { "  - \($0)" }
                    if tidyJudged.fine { (fixed, afterFindings, kept) = (tidy, tidyJudged.findings, true) }
                }
                reviewLog.append(kept ? "Review fix \(cycle) kept" : "Review fix \(cycle) undone")
                if kept {
                    current = fixed
                    // The points were answered for the board before the fix.
                    points = []
                    findings = afterFindings
                    reviewFixed += toFix.count
                    status(PipelineStatus("Checking the review's fixes…", detail: cycle == 1 ? nil : "Look \(cycle + 1)"))
                    started = clock.now
                    pass = try await review(current, findings, status)
                    absorb(pass, cycle == 1 ? "Second look" : "Look \(cycle + 1)", since: started)
                    reviewLeft = pass.result.fixes
                } else {
                    reviewFixUndone = true
                    break
                }
            }
        } catch {
            try Task.checkCancellation()
            if error is CancellationError { throw error }
            reviewStoppedEarly = error.localizedDescription
            if let limit = (error as? SpendingLimitReached)?.limit { limitReached = limit }
            reviewLog.append("Review stopped: \(error.localizedDescription)")
        }
        return (current, findings)
    }

    /// `design` with its unrouted connections routed again: first just
    /// their nets, loose ends lifted; then, if some still don't fit, the
    /// whole board. Kept only when the checks find less and no more shorts.
    /// nil when everything is routed.
    static func routeAgain(_ design: Design, findings: [String], status: @Sendable (PipelineStatus) -> Void, routingProgress: @escaping @Sendable (String) -> Void) async throws -> (design: Design, findings: [String], kept: Bool, log: String)? {
        let nets = await Task.detached { [design] in Routing.unroutedNets(design) }.value
        guard !nets.isEmpty else { return nil }
        let clock = ContinuousClock(), started = clock.now
        let shortsBefore = await Task.detached { [design] in design.shorts.count }.value
        func judge(_ candidate: Design) async -> (findings: [String], better: Bool, unrouted: Bool) {
            let (found, shorts, left) = await Task.detached {
                (DesignReview.findings(in: candidate), candidate.shorts.count, !Routing.unroutedNets(candidate).isEmpty)
            }.value
            return (found, found.count < findings.count && shorts <= shortsBefore, left)
        }
        status(PipelineStatus("Routing what didn't fit…", detail: count(nets.count, "net")))
        var best: (design: Design, findings: [String])?
        var how = ""
        let rerouted = await Routing.reroute(design, nets: nets, progress: routingProgress)
        try Task.checkCancellation()
        var stillUnrouted = true
        if !rerouted.cancelled {
            let judged = await judge(rerouted.design)
            stillUnrouted = judged.unrouted
            if judged.better { (best, how) = ((rerouted.design, judged.findings), "those nets") }
        }
        if stillUnrouted {
            status(PipelineStatus("Routing the whole board again…", detail: "Some connections are boxed in"))
            let again = await Routing.routeAgain(best?.design ?? design, progress: routingProgress)
            try Task.checkCancellation()
            if !again.cancelled {
                let judged = await judge(again.design)
                if judged.better, judged.findings.count < (best?.findings.count ?? findings.count) {
                    (best, how) = ((again.design, judged.findings), how.isEmpty ? "the whole board" : "those nets, then the whole board")
                }
            }
        }
        let took = duration(seconds(clock.now - started))
        guard let best else {
            return (design, findings, false, "Routing again (\(count(nets.count, "unrouted net"))): \(took); no better, left as it was")
        }
        return (best.design, best.findings, true, "Routed \(how) again: \(took); \(findings.count) → \(best.findings.count) problems")
    }

    /// `design` with the tracks and vias that short or come too close to
    /// another net lifted, and their nets routed again; nil when there are
    /// none, or routing again adds shorts.
    static func rerouteShorts(_ design: Design, status: @Sendable (PipelineStatus) -> Void, routingProgress: @escaping @Sendable (String) -> Void) async throws -> Design? {
        let before = design
        let (cleared, nets) = await Task.detached { () -> (Design, Set<ID<Net>>) in
            var cleared = before
            let nets = cleared.removeConflictingCopper()
            return (cleared, nets)
        }.value
        guard cleared != design else { return nil }
        status(PipelineStatus("Rerouting what's too close…"))
        let routing = await Routing.reroute(cleared, nets: nets, progress: routingProgress).design
        try Task.checkCancellation()
        let after = routing
        let worse = await Task.detached { after.shorts.count > before.shorts.count }.value
        return worse ? nil : after
    }

    /// `design` with its conflicting copper rerouted when that leaves the
    /// checks fewer problems and no more shorts; otherwise as it was.
    static func withConflictsRerouted(_ design: Design, findings: [String], status: @Sendable (PipelineStatus) -> Void, routingProgress: @escaping @Sendable (String) -> Void) async throws -> (design: Design, findings: [String], rerouted: Bool) {
        guard let rerouted = try await rerouteShorts(design, status: status, routingProgress: routingProgress) else { return (design, findings, false) }
        let after = await Task.detached { DesignReview.findings(in: rerouted) }.value
        return after.count < findings.count ? (rerouted, after, true) : (design, findings, false)
    }

    /// The same finding, as the review quoted it.
    static func same(_ quoted: String, _ finding: String) -> Bool {
        func plain(_ text: String) -> String {
            text.trimmingCharacters(in: CharacterSet(charactersIn: " .\"“”\n")).lowercased()
        }
        let (a, b) = (plain(quoted), plain(finding))
        return !a.isEmpty && (a == b || a.contains(b) || b.contains(a))
    }

    /// A track narrower than its net's current needs (DesignGuidelines'
    /// trackWidthForCurrent): routing sets widths, not the AI.
    static func isTrackWidth(_ finding: String) -> Bool {
        finding.contains(" carries ") && finding.contains("tracks need to be at least")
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
        review: DoubleCheck.Review? = nil,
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

        var (checked, check) = try await DoubleCheck.run(completed, revise: revise, review: review, status: status, routingProgress: routingProgress)
        // With the parts where they'll stay, each connector's pins get their
        // nets printed beside them.
        checked.labelConnectorPins()
        // The AI's notes were printed before the parts settled: any now over
        // pads or past the edge move beside the nearest part with room.
        checked.moveAINotesClear()
        return Outcome(design: checked, circuit: result, tooLargeToRoute: routing.tooLarge, check: check, usage: usage + check.usage)
    }
}
