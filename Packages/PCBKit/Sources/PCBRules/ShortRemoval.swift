import PCBCore

extension Design {
    /// The shorts on the board: copper of different nets touching.
    public var shorts: [DRCViolation] {
        DesignRuleChecker(profile: FabProfile.presets.first { $0.id == board.fabProfileID })
            .check(self).violations.filter { $0.kind == .short }
    }

    /// Routed copper that shorts or comes too close to another net's copper:
    /// shorts and clearance problems with a track or via in them. The
    /// router makes room for them in seconds; the AI doesn't see the
    /// copper, and can only guess.
    public var copperConflicts: [DRCViolation] {
        DesignRuleChecker(profile: FabProfile.presets.first { $0.id == board.fabProfileID })
            .check(self).violations.filter { ($0.kind == .short || $0.kind == .clearance) && (!$0.tracks.isEmpty || !$0.vias.isEmpty) }
    }

    /// Removes the tracks and vias in `copperConflicts` (locked ones stay),
    /// so those connections show as unrouted, for routing again. Returns
    /// the nets of what went; empty when nothing did.
    @discardableResult
    public mutating func removeConflictingCopper() -> Set<ID<Net>> {
        let conflicts = copperConflicts
        let tracks = Set(conflicts.flatMap(\.tracks)), vias = Set(conflicts.flatMap(\.vias))
        let lifted = self.tracks.filter { tracks.contains($0.id) && !$0.locked }
        let liftedVias = self.vias.filter { vias.contains($0.id) && !$0.locked }
        guard !lifted.isEmpty || !liftedVias.isEmpty else { return [] }
        let gone = Set(lifted.map(\.id)), goneVias = Set(liftedVias.map(\.id))
        self.tracks.removeAll { gone.contains($0.id) }
        self.vias.removeAll { goneVias.contains($0.id) }
        return Set(lifted.compactMap(\.net) + liftedVias.compactMap(\.net))
    }

    /// Clears the copper a change of `original` made wrong, for routing
    /// again: what `clearCopper(invalidatedSince:)` takes (the nets of parts
    /// that moved), and the copper of other nets that now shorts or crowds
    /// something, such as a via where a moved part's pad landed, with the
    /// pieces that leaves dangling. Returns whether there's routing to do.
    public mutating func clearCopper(changedSince original: Design) -> Bool {
        let stale = clearCopper(invalidatedSince: original)
        let crowded = removeConflictingCopper()
        guard !crowded.isEmpty else { return stale }
        removeDeadCopper(on: crowded, fills: zones.isEmpty ? nil : ZoneFiller.fill(self))
        return true
    }

    /// Removes the tracks and vias in shorts, so those connections show as
    /// unrouted instead. Shorts between pads (parts too close) stay. Returns
    /// whether anything was removed.
    @discardableResult
    public mutating func removeShortingCopper() -> Bool {
        let shorts = shorts
        let tracks = Set(shorts.flatMap(\.tracks)), vias = Set(shorts.flatMap(\.vias))
        guard !tracks.isEmpty || !vias.isEmpty else { return false }
        self.tracks.removeAll { tracks.contains($0.id) }
        self.vias.removeAll { vias.contains($0.id) }
        return true
    }
}
