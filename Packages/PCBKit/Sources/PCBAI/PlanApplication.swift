import Foundation
import PCBCore
import PCBLibrary
import PCBRules

extension DesignPlan {
    /// A stand-in for a part the library doesn't have yet: a body of the right
    /// size with no pads, so the board can be arranged before the footprint
    /// exists.
    public static func placeholder(for missing: MissingPart) -> LibraryPart {
        let slug = missing.name.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }
        let half = Point(x: missing.size.width / 2, y: missing.size.height / 2)
        let footprint = Footprint(
            id: "Placeholder:\(String(slug))",
            summary: "Placeholder for \(missing.name) — not in the library yet",
            courtyard: .rectangle(Rect(.zero - half, half)),
            height: missing.height
        )
        return LibraryPart(
            id: "placeholder-\(String(slug))",
            name: missing.name,
            summary: missing.purpose,
            category: .other,
            referencePrefix: "U",
            footprint: footprint
        )
    }

    /// The edit that turns this plan into a board with its parts arranged.
    /// Parts from an earlier plan (AI-placed and unlocked) are replaced;
    /// everything else stays and the new parts are arranged around it.
    public func edit(library: PartLibrary, description: String) -> DesignEdit {
        let plan = self
        return DesignEdit(name: "Create Board from Description") { design in
            let size = plan.boardSize(fitting: plan.parts.compactMap { library.part(id: $0.libraryID) }.map(\.footprint), rules: design.board.rules)
            // A plan that gives up on the size the user set is checked first:
            // if everything fits on it after all, the user's size stays and
            // the question about it goes.
            // A request that gives a size ("30x30mm board") has the last
            // word over the size the board had: a plan at another size that
            // asks nothing about it took it from there, and it stays as
            // the user's.
            if design.intent.boardSize != nil, design.intent.boardSize != size, Self.givesSize(description),
               !plan.decisions.contains(where: { $0.id == "board-size" }) {
                design.intent.boardSize = nil
                _ = try plan.arrange(on: size, library: library, description: description, in: &design)
                design.intent.boardSize = Size(width: design.board.bounds.width, height: design.board.bounds.height)
                return
            }
            if let userSize = design.intent.boardSize, userSize != size {
                var kept = design
                if try plan.arrange(on: userSize, library: library, description: description, dropping: ["board-size"], in: &kept) {
                    design = kept
                    return
                }
                // If it has to grow, only as far as the parts need: the
                // smallest step from the user's size towards the plan's.
                for step in 1..<10 {
                    let t = Double(step) / 10
                    let between = Size(
                        width: .mm((userSize.width.millimeters + t * (size.width.millimeters - userSize.width.millimeters)).rounded(.up)),
                        height: .mm((userSize.height.millimeters + t * (size.height.millimeters - userSize.height.millimeters)).rounded(.up))
                    )
                    guard between.width <= size.width, between.height <= size.height, between != size else { break }
                    var grown = design
                    if try plan.arrange(on: between, library: library, description: description, dropping: ["board-size"], in: &grown) {
                        let planned = plan.decisions.first { $0.id == "board-size" }
                        var question = Self.sizeQuestion(user: userSize, board: between, planned: planned)
                        // An answer given before stays.
                        if let earlier = design.intent.decisions.first(where: { $0.id == "board-size" }), let chosen = earlier.chosen,
                           chosen == Decision.ownAnswer || question.options.contains(where: { $0.id == chosen }) {
                            question.chosen = chosen
                            question.ownAnswer = earlier.ownAnswer
                        }
                        grown.intent.decisions.append(question)
                        design = grown
                        return
                    }
                }
            }
            _ = try plan.arrange(on: size, library: library, description: description, in: &design)
        }
    }

    /// A title fit for a file name: one line, no slashes or colons, and
    /// not too long.
    public static func fileTitle(_ text: String) -> String {
        let cleaned = text
            .components(separatedBy: .newlines).first ?? ""
        let safe = cleaned.map { "/\\:".contains($0) ? "-" : $0 }
        return String(String(safe).trimmingCharacters(in: .whitespacesAndNewlines).prefix(40)).trimmingCharacters(in: .whitespaces)
    }

    /// Whether a description says how big the board is: "30x30mm",
    /// "60 × 40 mm", "100*80 mm".
    static func givesSize(_ description: String) -> Bool {
        description.range(of: #"\d+(?:[.,]\d+)?\s*(?:mm)?\s*[x×*]\s*\d+(?:[.,]\d+)?\s*mm"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The question after a board had to grow past the user's size: the
    /// size it grew to, or the user's size with the plan's way of fitting.
    static func sizeQuestion(user: Size, board: Size, planned: Decision?) -> Decision {
        func format(_ size: Size) -> String {
            String(format: "%g × %g mm", size.width.millimeters, size.height.millimeters)
        }
        let keep = planned?.options.first { $0.id != planned?.recommended }
            ?? .init(id: "keep", title: "Keep \(format(user))", detail: "Leave out or shrink parts until everything fits.")
        return Decision(
            id: "board-size",
            question: "Not everything fits on \(format(user)), so the board is \(format(board)) for now.",
            options: [.init(id: "grow", title: format(board), detail: "Room for every part."), keep],
            recommended: "grow"
        )
    }

    /// Lays the plan out on a board of `size`, and says whether every part
    /// found room on it.
    private func arrange(on size: Size, library: PartLibrary, description: String, dropping dropped: Set<String> = [], in design: inout Design) throws -> Bool {
        let plan = self
        let original = design
        // The size the user gave stays theirs, whatever the plan chose.
        let userSize = design.intent.boardSize
        // The plan's corner and holes were chosen for the plan's size; on a
        // smaller one they're kept to what that board can have.
        let shorter = min(size.width, size.height)
        let radius = min(max(plan.board.cornerRadius, .zero), shorter * 0.5)
        try DesignEdit.setOutline(.rectangle(width: size.width, height: size.height, cornerRadius: radius)).apply(to: &design)
        design.intent.boardSize = userSize
        var stackup = design.board.stackup
        stackup.copperLayerCount = plan.board.copperLayers
        try DesignEdit.setStackup(stackup).apply(to: &design)
        // Mounting holes belong to the board. A plan that also lists
        // mounting-hole parts would put a second set wherever there's room.
        func isMountingHole(_ id: String) -> Bool {
            library.part(id: id)?.footprint.id.hasPrefix("MountingHole") ?? false
        }
        let listedHoles = plan.parts.filter { isMountingHole($0.libraryID) }.reduce(0) { $0 + $1.quantity }
        let diameter = min(max(plan.board.holeDiameter, .mm(1)), .mm(10))
        // A hole keeps a millimeter of board around it, and the four stay
        // apart; a board too small for that has none.
        let nearest = diameter * 0.5 + .mm(1)
        if plan.board.holeCount >= 4 || listedHoles >= 4, shorter >= nearest * 4 {
            let inset = min(max(plan.board.holeInset, nearest), shorter * 0.5 - nearest)
            try DesignEdit.placeCornerHoles(inset: inset, diameter: diameter).apply(to: &design)
        } else if plan.board.holeCount == 0 || shorter < nearest * 4 {
            design.board.holes = []
        }

        let replaced = Set(design.parts.filter { $0.origin == .ai && !$0.locked }.map(\.id))
        if !replaced.isEmpty {
            try DesignEdit.removeParts(replaced).apply(to: &design)
            // Their copper goes with them, and so do the nets left with no
            // pins (a pour keeps its net).
            _ = design.clearCopper(invalidatedSince: original)
            let poured = Set(design.zones.compactMap(\.net))
            design.nets.removeAll { $0.pins.isEmpty && !poured.contains($0.id) }
        }

        design.intent.description = description
        if !plan.title.isEmpty { design.intent.title = plan.title }
        design.intent.decisions = Self.merge(plan.decisions.filter { !dropped.contains($0.id) }, into: design.intent.decisions.filter { !dropped.contains($0.id) })

        var parts: [(part: LibraryPart, hint: PlacementHint, atEdge: Bool, side: BoardSide)] = []
        var labels: [String] = [], ringOf: [String?] = []
        for planned in plan.parts where !isMountingHole(planned.libraryID) {
            guard let part = library.part(id: planned.libraryID) else { continue }
            parts += Array(repeating: (part, planned.placement, planned.atEdge, planned.side), count: planned.quantity)
            labels += Array(repeating: planned.label, count: planned.quantity)
            ringOf += Array(repeating: planned.ringAround, count: planned.quantity)
        }
        for missing in plan.missingParts {
            parts.append((DesignPlan.placeholder(for: missing), missing.placement, missing.atEdge, missing.side))
            labels.append(missing.name)
            ringOf.append(nil)
        }
        let rings = Self.rings(parts: parts.map(\.part), labels: labels, ringOf: ringOf)

        // A plan with parts on the back may put any part there once the top
        // is full, and so may a board whose size the user fixed; otherwise
        // everything stays on the top.
        let twoSided = parts.contains { $0.side == .bottom } || userSize != nil
        let occupied = Arranger.obstacles(of: design.parts, in: design)
        // A ring and its centre part are arranged as one round block.
        let inRing = Set(rings.flatMap { [$0.center] + $0.members })
        let units: [[Int]] = parts.indices.filter { !inRing.contains($0) }.map { [$0] } + rings.map { [$0.center] + $0.members }
        let items = units.map { unit in
            let first = parts[unit[0]]
            let footprint = rings.first { $0.center == unit[0] }?.footprint ?? first.part.footprint
            return Arranger.Item(footprint: footprint, anchor: first.hint.anchor, atEdge: unit.count == 1 && first.atEdge, side: first.side, mayFlip: twoSided)
        }
        var arranged = Arranger.arrangement(items, on: design.board, avoiding: occupied.top, avoidingBack: occupied.back)
        // A size the plan chose grows, a little at a time, until every
        // part has room; one the user fixed stays, and what doesn't fit
        // waits beside it.
        if userSize == nil, case .rectangle(let width, let height, let radius) = design.board.outline {
            let longer = max(width, height).millimeters
            for step in 1...12 where arranged.contains(where: { !$0.fits }) {
                let grow = Double(2 * step) / longer
                let size = (width: Length.mm((width.millimeters * (1 + grow)).rounded()), height: Length.mm((height.millimeters * (1 + grow)).rounded()))
                try DesignEdit.setOutline(.rectangle(width: size.width, height: size.height, cornerRadius: radius)).apply(to: &design)
                let occupied = Arranger.obstacles(of: design.parts, in: design)
                arranged = Arranger.arrangement(items, on: design.board, avoiding: occupied.top, avoidingBack: occupied.back)
            }
            design.intent.boardSize = nil
        }
        var placements = [Placement?](repeating: nil, count: parts.count)
        for (unit, spot) in zip(units, arranged.map(\.placement)) {
            placements[unit[0]] = spot
            guard let ring = rings.first(where: { $0.center == unit[0] }) else { continue }
            // Round the middle of the centre part's body, which needn't be
            // its origin (a through-hole button's is its first pin).
            let middle = spot.apply(to: ring.middle)
            for (index, member) in ring.members.enumerated() {
                // Evenly round, from the top, each turned along the circle.
                let angle = Double.pi / 2 + 2 * Double.pi * Double(index) / Double(ring.members.count)
                let target = middle + Point(x: .mm(ring.radius * cos(angle)), y: .mm(ring.radius * sin(angle)))
                var placement = Placement(rotation: spot.rotation + .degrees(angle * 180 / .pi - 90), side: spot.side)
                placement.position = target - placement.apply(to: ring.memberMiddle)
                placements[member] = placement
            }
        }
        for (part, placement) in zip(parts.map(\.part), placements) {
            guard let placement else { continue }
            try DesignEdit.place(library.withThermalVias(part, smallestHole: design.board.smallestHole), at: placement, origin: .ai).apply(to: &design)
        }
        return arranged.allSatisfy(\.fits)
    }

    /// Copies that go round another part in a circle.
    struct Ring {
        var center: Int
        var members: [Int]
        /// Millimeters from the centre part to each copy.
        var radius: Double
        /// The middles of the centre part's body and a copy's, in their own
        /// footprints.
        var middle: Point
        var memberMiddle: Point
        /// The block the centre part and its circle take, for the arranger.
        var footprint: Footprint
    }

    /// The rings in a plan: three or more copies around a part named by
    /// its label.
    static func rings(parts: [LibraryPart], labels: [String], ringOf: [String?]) -> [Ring] {
        var rings: [Ring] = []
        for label in Set(ringOf.compactMap { $0 }).sorted() {
            let members = ringOf.indices.filter { ringOf[$0] == label }
            guard members.count >= 3,
                  let center = labels.indices.first(where: { labels[$0].caseInsensitiveCompare(label) == .orderedSame && ringOf[$0] == nil }),
                  !rings.contains(where: { $0.center == center })
            else { continue }
            let member = parts[members[0]].footprint.claimedBounds, middle = parts[center].footprint.claimedBounds
            // Reach from each body's middle.
            let memberReach = hypot(member.width.millimeters, member.height.millimeters) / 2
            let middleReach = hypot(middle.width.millimeters, middle.height.millimeters) / 2
            // Clear of the centre part, and with room between neighbours.
            // Neighbours a chord apart, measured by their full reach, as a
            // part turned on the circle takes more room than square on.
            let around = (2 * memberReach + 0.3) / (2 * sin(.pi / Double(members.count)))
            let radius = (max(middleReach + memberReach + 0.4, around) * 10).rounded(.up) / 10
            let half = Length.mm(radius + memberReach)
            // The centre part with room for its circle: its pins stay, so a
            // through-hole part still keeps the back clear under them.
            var footprint = parts[center].footprint
            footprint.id = "Ring:\(label)"
            footprint.courtyard = .rectangle(Rect(middle.center - Point(x: half, y: half), middle.center + Point(x: half, y: half)))
            footprint.height = max(footprint.height, parts[members[0]].footprint.height)
            rings.append(Ring(center: center, members: members, radius: radius, middle: middle.center, memberMiddle: member.center, footprint: footprint))
        }
        return rings
    }
}

extension DesignPlan {
    /// The questions after a new plan: one asked before keeps its wording
    /// and answer, an answered one stays even if the plan left it out, and
    /// new ones follow.
    static func merge(_ new: [Decision], into earlier: [Decision]) -> [Decision] {
        let returned = Set(new.map(\.id))
        let kept = earlier.filter { returned.contains($0.id) || $0.chosen != nil }
        let keptIDs = Set(kept.map(\.id))
        return kept + new.filter { !keptIDs.contains($0.id) }
    }

    /// The planned board size, grown where needed so each part fits on it
    /// on its own: a board no bigger than its module leaves the module
    /// nowhere to go, since parts keep clear of the edge.
    func boardSize(fitting footprints: [Footprint], rules: DesignRules) -> Size {
        // Room kept at each edge: the arranger's inset, and enough that a
        // corner of the part clears a rounded board corner.
        let margin = max(rules.edgeClearance + .mm(0.6), board.cornerRadius * 0.3 + .mm(0.1))
        var width = board.width, height = board.height
        for footprint in footprints {
            let body = footprint.claimedBounds
            let needed = (width: body.width + margin * 2, height: body.height + margin * 2)
            // A part that fits turned a quarter turn is left to the arranger.
            let fits = (needed.width <= width && needed.height <= height) || (needed.height <= width && needed.width <= height)
            guard !fits else { continue }
            width = max(width, needed.width)
            height = max(height, needed.height)
        }
        // Whole millimeters, like a size the user would type.
        return Size(width: .mm(width.millimeters.rounded(.up)), height: .mm(height.millimeters.rounded(.up)))
    }
}

extension DesignPlan.PlacementHint {
    var anchor: Arranger.Anchor {
        switch self {
        case .center: .center
        case .anywhere: .anywhere
        case .top: .top
        case .bottom: .bottom
        case .left: .left
        case .right: .right
        case .topLeft: .topLeft
        case .topRight: .topRight
        case .bottomLeft: .bottomLeft
        case .bottomRight: .bottomRight
        }
    }
}
