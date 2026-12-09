extension Design {
    /// Removes the tracks, vias and ground pours that changes since
    /// `original` made wrong: the copper of every net whose pins changed or
    /// moved, and pours that no longer match the board. Returns whether a
    /// routed board has connections to route again.
    public mutating func clearCopper(invalidatedSince original: Design) -> Bool {
        guard !original.tracks.isEmpty || !original.vias.isEmpty || !original.zones.isEmpty else { return false }
        let before = Dictionary(original.parts.map { ($0.id, $0.placement) }, uniquingKeysWith: { first, _ in first })
        let moved = Set(parts.filter { before[$0.id] != $0.placement }.map(\.id))
            .union(Set(before.keys).subtracting(parts.map(\.id)))
        let oldPins = Dictionary(original.nets.map { ($0.id, Set($0.pins)) }, uniquingKeysWith: { first, _ in first })
        let stale = Set(nets.filter { net in
            oldPins[net.id] != Set(net.pins) || net.pins.contains { moved.contains($0.part) }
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
