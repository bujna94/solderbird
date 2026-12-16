import PCBCore

/// Everything derived from a design that the editor shows: zone fills, design
/// rule results, airwires and placement problems. Computed once per document
/// revision.
public struct DesignAnalysis: Sendable {
    public struct Problem: Identifiable, Sendable {
        public enum Severity: Int, Comparable, Sendable {
            case error, warning, todo
            public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
        }

        public let id: Int
        public let severity: Severity
        public let message: String
        public let parts: [PCBCore.ID<Part>]
        public let location: Point?
        /// The text it's about, for a text the fab would spoil: it can be
        /// moved clear.
        public var text: PCBCore.ID<BoardText>? = nil
        /// Routed copper shorting or too close to another net's: routing it
        /// again puts it right.
        public var reroutes = false
    }

    public let revision: Int
    /// The quick part of the check, which the rest builds on.
    public let connections: Connections
    public var fills: [ID<Zone>: PolygonSet] { connections.fills }
    public let drc: DRCReport
    public let ratsnest: [RatsnestLine]
    /// Track pieces that lead nowhere, such as those a moved part left
    /// behind.
    public let deadCopper: DeadCopper
    public let placementIssues: [PlacementIssue]
    public let problems: [Problem]

    /// Parts to outline in red on the canvas.
    public let problemParts: Set<ID<Part>>
    /// Each part's name as it's printed, beside the part.
    public let partNames: [ID<Part>: PartName]

    public var unroutedCount: Int { ratsnest.count }

    /// `knowledge` is the datasheet knowledge by KiCad symbol, as the
    /// library has it, for the design guidelines.
    ///
    /// Pass the `connections` already worked out for this same design (the
    /// quick check right after an edit) to not work them out again, or
    /// else the check of the design before an edit as `previous`, to fill
    /// again only the pours the edit changed something for. The result is
    /// the same either way.
    public init(
        design: Design,
        revision: Int,
        knowledge: [String: ComponentKnowledge],
        connections: Connections? = nil,
        previous: DesignAnalysis? = nil
    ) {
        self.revision = revision
        let connections = connections ?? Connections(design: design, previous: previous?.connections)
        self.connections = connections
        let profile = FabProfile.presets.first { $0.id == design.board.fabProfileID }
        let checker = DesignRuleChecker(profile: profile)
        drc = checker.check(design, connections: connections.copper)
        ratsnest = connections.ratsnest
        deadCopper = connections.deadCopper
        placementIssues = design.placementIssues()

        var problems: [Problem] = []
        func add(_ severity: Problem.Severity, _ message: String, parts: [ID<Part>] = [], location: Point? = nil, text: ID<BoardText>? = nil, reroutes: Bool = false) {
            problems.append(Problem(id: problems.count, severity: severity, message: message, parts: parts, location: location, text: text, reroutes: reroutes))
        }
        for issue in design.board.validate() {
            add(.error, issue.message)
        }
        for issue in placementIssues {
            // A part in a keep-out area (an antenna's) spoils the board.
            if case .partInKeepout = issue {
                add(.error, issue.message(in: design), parts: issue.parts)
            } else {
                add(.warning, issue.message(in: design), parts: issue.parts)
            }
        }
        for violation in drc.violations where violation.kind != .unrouted {
            let severity: Problem.Severity = violation.kind == .short || violation.kind == .keepoutArea ? .error : .warning
            let routed = (violation.kind == .short || violation.kind == .clearance) && (!violation.tracks.isEmpty || !violation.vias.isEmpty)
            add(severity, violation.message, parts: violation.parts, location: violation.location, reroutes: routed)
        }
        // Text the fab would cut short, as a part past the edge is a warning.
        for issue in design.textIssues(profile: profile) {
            add(.warning, issue.message, parts: issue.parts, location: issue.location, text: issue.kind == .tooSmall ? nil : issue.text)
        }
        // Good practice the board doesn't follow yet. A net's current is set
        // by the AI; the user can't act on it here.
        if !design.nets.isEmpty {
            for finding in DesignGuidelines.check(design, knowledge: knowledge) where finding.rule != .currentNotSet {
                add(.warning, finding.text, parts: finding.parts, location: finding.location)
            }
        }
        if !ratsnest.isEmpty {
            add(.todo, ratsnest.count == 1 ? "1 connection isn't routed yet." : "\(ratsnest.count) connections aren't routed yet.")
        }
        // The same message from several places (e.g. every thermal via of one
        // pad) reads better once, with a count.
        var grouped: [Problem] = []
        var indexByMessage: [String: Int] = [:]
        var counts: [Int] = []
        for problem in problems {
            if let index = indexByMessage[problem.message] {
                counts[index] += 1
                let existing = grouped[index]
                grouped[index] = Problem(id: existing.id, severity: min(existing.severity, problem.severity), message: existing.message, parts: Array(Set(existing.parts + problem.parts)), location: existing.location, text: existing.text, reroutes: existing.reroutes && problem.reroutes)
            } else {
                indexByMessage[problem.message] = grouped.count
                grouped.append(problem)
                counts.append(1)
            }
        }
        for index in grouped.indices where counts[index] > 1 {
            let problem = grouped[index]
            grouped[index] = Problem(id: problem.id, severity: problem.severity, message: "\(problem.message) (×\(counts[index]))", parts: problem.parts, location: problem.location, text: problem.text, reroutes: problem.reroutes)
        }
        self.problems = grouped.sorted { $0.severity < $1.severity }
        partNames = design.partNames()
        problemParts = Set(placementIssues.flatMap(\.parts))
            .union(drc.violations.filter { $0.kind == .short || $0.kind == .keepoutArea }.flatMap(\.parts))
    }
}

/// What moving parts broke: the routed nets that lost a connection, with
/// the copper left dangling on them, to re-route just those nets.
public struct BrokenConnections: Hashable, Sendable {
    public var nets: Set<ID<Net>> = []
    /// Connections (ratsnest lines) missing on those nets.
    public var connections = 0
    public var tracks: Set<ID<Track>> = []
    public var vias: Set<ID<Via>> = []
    /// The moved parts on those nets: where to offer re-routing.
    public var parts: Set<ID<Part>> = []

    public init() {}

    public var isEmpty: Bool { nets.isEmpty && tracks.isEmpty && vias.isEmpty }
}

extension DesignAnalysis {
    /// What copper joins up, and so the airwires and what an edit broke:
    /// the part of the check the editor shows first after an edit, since
    /// it takes a fraction of the time of the whole. It's the same as the
    /// whole check finds.
    public struct Connections: Sendable {
        public let ratsnest: [RatsnestLine]
        public let deadCopper: DeadCopper
        let zoneFills: ZoneFiller.Fills
        let copper: CopperConnections

        public var fills: [ID<Zone>: PolygonSet] { zoneFills.fills }
        public var unroutedCount: Int { ratsnest.count }

        /// Pass the connections of the design before an edit as `previous`
        /// to fill again only the pours the edit changed something for.
        /// The result is the same either way.
        public init(design: Design, previous: Connections? = nil) {
            zoneFills = ZoneFiller.fill(design, reusing: previous?.zoneFills)
            copper = CopperConnections(design: design, fills: zoneFills.fills)
            ratsnest = copper.ratsnest()
            deadCopper = design.deadCopper(fills: zoneFills.fills)
        }

        /// As `DesignAnalysis.brokenConnections(in:moved:)`.
        public func brokenConnections(in design: Design, moved: Set<ID<Part>>) -> BrokenConnections {
            BrokenConnections(design: design, moved: moved, ratsnest: ratsnest, deadCopper: deadCopper)
        }
    }

    /// The broken connections after `moved` parts moved: nets with dead
    /// copper, and nets that had copper and lost a connection to a moved
    /// part (its pad may have left a corner of the net's copper behind,
    /// which still joins the rest).
    public func brokenConnections(in design: Design, moved: Set<ID<Part>>) -> BrokenConnections {
        BrokenConnections(design: design, moved: moved, ratsnest: ratsnest, deadCopper: deadCopper)
    }
}

extension BrokenConnections {
    init(design: Design, moved: Set<ID<Part>>, ratsnest: [RatsnestLine], deadCopper: DeadCopper) {
        var broken = BrokenConnections()
        broken.nets = deadCopper.nets
        if !moved.isEmpty {
            let routed = Set(design.tracks.compactMap(\.net))
            for line in ratsnest where routed.contains(line.net) && (moved.contains(line.from.part) || moved.contains(line.to.part)) {
                broken.nets.insert(line.net)
            }
        }
        // Dead copper on no net counts too: it has no net to name.
        if !broken.nets.isEmpty || !deadCopper.isEmpty {
            broken.connections = ratsnest.filter { broken.nets.contains($0.net) }.count
            broken.tracks = deadCopper.tracks
            broken.vias = deadCopper.vias
            for net in design.nets where broken.nets.contains(net.id) {
                for pin in net.pins where moved.contains(pin.part) { broken.parts.insert(pin.part) }
            }
        }
        self = broken
    }
}
