extension Design {
    /// Removes the tracks, vias and ground pours that changes since
    /// `original` made wrong: the copper of every net whose pins changed or
    /// moved, and pours that no longer match the board. Returns whether a
    /// routed board has connections to route again.
    public mutating func clearCopper(invalidatedSince original: Design) -> Bool {
        guard !original.tracks.isEmpty || !original.vias.isEmpty || !original.zones.isEmpty else { return false }
        let before = Dictionary(original.parts.map { ($0.id, $0.placement) }, uniquingKeysWith: { first, _ in first })
        let earlier = Dictionary(original.parts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // A part given another footprint counts as moved when its pads
        // changed; one that only gained some (thermal vias) keeps its wiring.
        func padsChanged(_ part: Part) -> Bool {
            guard let old = earlier[part.id], old.library.footprint != part.library.footprint else { return false }
            // Where each pad's copper is: paste openings and other details
            // may differ between a footprint's versions.
            struct Spot: Hashable { let number: String, position: Point, size: Size, side: BoardSide }
            func spots(_ footprint: Footprint?) -> Set<Spot> {
                Set((footprint?.pads ?? []).filter(\.kind.hasCopper).map { Spot(number: $0.number, position: $0.position, size: $0.size, side: $0.side) })
            }
            return !spots(original.footprint(of: old)).isSubset(of: spots(footprint(of: part)))
        }
        let moved = Set(parts.filter { before[$0.id] != $0.placement || padsChanged($0) }.map(\.id))
            .union(Set(before.keys).subtracting(parts.map(\.id)))
        // A net some of whose copper was taken up (in the way of something)
        // is routed again whole, rather than left part-routed.
        let trackIDs = Set(tracks.map(\.id)), viaIDs = Set(vias.map(\.id))
        let trimmed = Set(original.tracks.filter { !trackIDs.contains($0.id) }.compactMap(\.net))
            .union(original.vias.filter { !viaIDs.contains($0.id) }.compactMap(\.net))
        let oldPins = Dictionary(original.nets.map { ($0.id, Set($0.pins)) }, uniquingKeysWith: { first, _ in first })
        let stale = Set(nets.filter { net in
            oldPins[net.id] != Set(net.pins) || net.pins.contains { moved.contains($0.part) } || trimmed.contains(net.id)
        }.map(\.id)).union(Set(oldPins.keys).subtracting(nets.map(\.id)))
        let boardChanged = board.outline != original.board.outline
        tracks.removeAll { $0.net.map(stale.contains) ?? false }
        vias.removeAll { $0.net.map(stale.contains) ?? false }
        if boardChanged {
            // The ground pours Start added cover the whole board: they take
            // the new shape, beside any pour the user drew.
            let old = original.board.outline.contour
            for index in zones.indices where zones[index].origin == .ai && zones[index].outline == old {
                zones[index].outline = board.outline.contour
            }
        }
        return !stale.isEmpty || boardChanged
    }
}
