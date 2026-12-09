/// Finding room for parts on the board: what Auto Place and Grow Board do,
/// in the Mac app and the web app alike.
extension Design {
    /// Where a part goes, and whether it fits there.
    public struct AutoPlaceMove: Hashable, Sendable {
        public var part: ID<Part>
        public var placement: Placement
        public var fits: Bool
    }

    /// Parts waiting beside the board, clear of it, as parts that didn't fit
    /// are left.
    public var partsOffBoard: [Part] {
        let board = board.bounds
        return parts.filter { part in
            guard let courtyard = courtyard(of: part)?.bounds else { return false }
            return !Arranger.overlaps([courtyard], [board])
        }
    }

    /// Where `parts` would go on the board, around everything else. Parts on
    /// the board stay near where they are; parts beside it go anywhere, with
    /// connectors and switches at an edge. RF modules with an antenna
    /// keep-out always go to an edge, the antenna area toward it (the
    /// nearest edge for one on the board). On a board that already has parts
    /// on the back, either side will do. Nil if a part has no footprint.
    public func autoPlacement(of parts: [Part]) -> [AutoPlaceMove]? {
        let moving = Set(parts.map(\.id))
        let obstacles = Arranger.obstacles(of: self.parts.filter { !moving.contains($0.id) }, in: self)
        let twoSided = self.parts.contains { $0.placement.side == .bottom }
        let bounds = board.bounds
        let items = parts.compactMap { part -> Arranger.Item? in
            guard let footprint = footprint(of: part) else { return nil }
            let onBoard = bounds.contains(part.placement.position)
            let prefix = part.reference.prefix { $0.isLetter }.uppercased()
            let atEdge = !onBoard && ["J", "SW", "P", "CN", "USB"].contains(prefix)
            return Arranger.Item(
                footprint: footprint,
                anchor: onBoard ? .point(part.placement.position) : .anywhere,
                atEdge: atEdge,
                rotation: atEdge ? .zero : part.placement.rotation,
                side: part.placement.side,
                mayFlip: twoSided
            )
        }
        guard items.count == parts.count else { return nil }
        return zip(parts, Arranger.arrangement(items, on: board, avoiding: obstacles.top, avoidingBack: obstacles.back)).map {
            AutoPlaceMove(part: $0.id, placement: $1.placement, fits: $1.fits)
        }
    }

    /// The smallest rectangular board, grown in 1 mm steps keeping its
    /// proportions up to twice its size, on which `parts` all fit. Larger
    /// boards fit at least as well, so the steps are bisected rather than
    /// tried one by one. `progress` hears each size tried, in millimeters.
    public func smallestBoard(
        fitting parts: [Part], width: Length, height: Length, cornerRadius: Length,
        progress: (Double, Double) -> Void = { _, _ in }
    ) -> (width: Length, height: Length, moves: [AutoPlaceMove])? {
        let longer = max(width, height).millimeters
        func trial(_ step: Int) -> (width: Length, height: Length, moves: [AutoPlaceMove])? {
            let grow = Double(step) / longer
            let size = (width: Length.mm((width.millimeters * (1 + grow)).rounded()), height: Length.mm((height.millimeters * (1 + grow)).rounded()))
            progress(size.width.millimeters, size.height.millimeters)
            var grown = self
            guard (try? DesignEdit.setOutline(.rectangle(width: size.width, height: size.height, cornerRadius: cornerRadius)).apply(to: &grown)) != nil,
                  let moves = grown.autoPlacement(of: parts),
                  moves.allSatisfy(\.fits)
            else { return nil }
            return (size.width, size.height, moves)
        }
        var low = 0, high = max(1, Int(longer))
        guard var best = trial(high) else { return nil }
        while high - low > 1 {
            let middle = (low + high) / 2
            if let fits = trial(middle) {
                best = fits
                high = middle
            } else {
                low = middle
            }
        }
        return best
    }
}
