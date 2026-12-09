import PCBCore

extension Design {
    /// The shorts on the board: copper of different nets touching.
    public var shorts: [DRCViolation] {
        DesignRuleChecker(profile: FabProfile.presets.first { $0.id == board.fabProfileID })
            .check(self).violations.filter { $0.kind == .short }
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
