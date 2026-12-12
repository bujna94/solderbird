import PCBCore

/// What a board manufacturer can build without a surcharge.
///
/// Presets carry the manufacturer's published minimums. Where a capability
/// page lists both an absolute minimum and a preferred or standard value, the
/// presets take the preferred one, and where a page doesn't state a value the
/// preset uses a conservative guess that is called out in a comment. Always
/// confirm against the manufacturer before ordering: capabilities change.
public struct FabProfile: Identifiable, Hashable, Sendable, Codable {
    /// Stable key, e.g. "jlcpcb-2layer".
    public var id: String
    public var name: String

    public var minTrackWidth: Length
    /// Copper-to-copper spacing between different nets.
    public var minClearance: Length
    public var minViaDrill: Length
    /// Smallest via pad: at least the minimum drill plus twice the minimum
    /// annular ring.
    public var minViaDiameter: Length
    /// Copper left around a plated hole: (pad diameter − drill) / 2.
    public var minAnnularRing: Length
    /// Smallest plated hole (through-hole pads and vias).
    public var minHoleSize: Length
    /// Smallest unplated hole (mounting holes, locating pegs).
    public var minNonPlatedHoleSize: Length
    /// Largest hole that is drilled; larger ones are routed or refused.
    public var maxHoleSize: Length
    /// Wall-to-wall spacing between holes.
    public var minHoleToHole: Length
    /// Wall-to-wall spacing between two vias, which fabs often allow closer
    /// than component holes.
    public var minViaHoleToHole: Length
    /// Copper and holes to the routed board edge, outline and cutouts alike.
    public var edgeClearance: Length
    public var minSilkscreenWidth: Length
    public var minSilkscreenHeight: Length
    public var supportedLayerCounts: [Int]
    public var boardThicknesses: [Length]
    /// Where the numbers come from.
    public var source: String

    public init(
        id: String,
        name: String,
        minTrackWidth: Length,
        minClearance: Length,
        minViaDrill: Length,
        minViaDiameter: Length,
        minAnnularRing: Length,
        minHoleSize: Length,
        minNonPlatedHoleSize: Length,
        maxHoleSize: Length,
        minHoleToHole: Length,
        minViaHoleToHole: Length? = nil,
        edgeClearance: Length,
        minSilkscreenWidth: Length,
        minSilkscreenHeight: Length,
        supportedLayerCounts: [Int],
        boardThicknesses: [Length],
        source: String = ""
    ) {
        self.id = id
        self.name = name
        self.minTrackWidth = minTrackWidth
        self.minClearance = minClearance
        self.minViaDrill = minViaDrill
        self.minViaDiameter = minViaDiameter
        self.minAnnularRing = minAnnularRing
        self.minHoleSize = minHoleSize
        self.minNonPlatedHoleSize = minNonPlatedHoleSize
        self.maxHoleSize = maxHoleSize
        self.minHoleToHole = minHoleToHole
        self.minViaHoleToHole = minViaHoleToHole ?? minHoleToHole
        self.edgeClearance = edgeClearance
        self.minSilkscreenWidth = minSilkscreenWidth
        self.minSilkscreenHeight = minSilkscreenHeight
        self.supportedLayerCounts = supportedLayerCounts
        self.boardThicknesses = boardThicknesses
        self.source = source
    }

    /// The subset of the profile the design model stores with the board.
    public func designRules() -> DesignRules {
        DesignRules(
            minTrackWidth: minTrackWidth,
            minClearance: minClearance,
            minViaDrill: minViaDrill,
            minViaDiameter: minViaDiameter,
            edgeClearance: edgeClearance
        )
    }

    public static let presets: [FabProfile] = [.jlcpcb2Layer, .jlcpcb4Layer, .pcbwayStandard, .oshPark2Layer, .oshPark4Layer]
}

// Values checked against the manufacturers' capability pages on 2026-10-29.

extension FabProfile {
    /// JLCPCB standard 1–2 layer FR-4, 1 oz copper.
    ///
    /// https://jlcpcb.com/capabilities/pcb-capabilities (2026-10-29):
    /// - track/space 0.10/0.10 mm (1–2 layers, 1 oz)
    /// - via hole/diameter 0.15/0.25 mm absolute; "preferred min via hole 0.2 mm".
    ///   We use the preferred 0.2 mm drill and a 0.1 mm via ring (twice the
    ///   0.05 mm the absolute minimum implies), giving a 0.4 mm via.
    /// - PTH annular ring ≥ 0.20 mm preferred (0.18 mm absolute on 2 layers) for
    ///   component holes. `minAnnularRing` is the via ring; component pads are
    ///   checked for clearance, not ring.
    /// - PTH hole 0.15 mm absolute; we use the 0.2 mm preferred via hole.
    /// - drill range 0.15–6.3 mm; non-plated holes ≥ 0.50 mm.
    /// - pad hole-to-hole 0.45 mm; via hole-to-hole 0.2 mm.
    /// - copper to routed edge ≥ 0.2 mm, to V-cut edge ≥ 0.4 mm. We use 0.4 mm so a
    ///   panelized (V-cut) order passes too. The page states no general
    ///   hole-to-edge rule, so holes use the same 0.4 mm.
    /// - silkscreen line ≥ 0.15 mm, text height ≥ 1.0 mm.
    /// - FR-4 thickness 0.4/0.6/0.8/1.0/1.2/1.6/2.0 mm.
    public static let jlcpcb2Layer = FabProfile(
        id: "jlcpcb-2layer",
        name: "JLCPCB 2-layer",
        minTrackWidth: .mm(0.10),
        minClearance: .mm(0.10),
        minViaDrill: .mm(0.20),
        minViaDiameter: .mm(0.40),
        minAnnularRing: .mm(0.10),
        minHoleSize: .mm(0.20),
        minNonPlatedHoleSize: .mm(0.50),
        maxHoleSize: .mm(6.3),
        minHoleToHole: .mm(0.45),
        minViaHoleToHole: .mm(0.20),
        edgeClearance: .mm(0.40),
        minSilkscreenWidth: .mm(0.15),
        minSilkscreenHeight: .mm(1.0),
        supportedLayerCounts: [1, 2],
        boardThicknesses: [0.4, 0.6, 0.8, 1.0, 1.2, 1.6, 2.0].map { .mm($0) },
        source: "https://jlcpcb.com/capabilities/pcb-capabilities (checked 2026-10-29)"
    )

    /// JLCPCB 4-layer FR-4, 1 oz outer copper.
    ///
    /// Same page as `jlcpcb2Layer`. Multilayer track/space is published as
    /// 0.09/0.09 mm; we round up to 0.10 mm. Multilayer PTH ring absolute
    /// minimum for component holes is 0.15 mm. The page lists one set of FR-4 thicknesses for all
    /// layer counts; we leave out 0.4 mm because 4-layer availability at that
    /// thickness isn't stated (unverified, conservative).
    public static let jlcpcb4Layer = FabProfile(
        id: "jlcpcb-4layer",
        name: "JLCPCB 4-layer",
        minTrackWidth: .mm(0.10),
        minClearance: .mm(0.10),
        minViaDrill: .mm(0.20),
        minViaDiameter: .mm(0.40),
        minAnnularRing: .mm(0.10),
        minHoleSize: .mm(0.20),
        minNonPlatedHoleSize: .mm(0.50),
        maxHoleSize: .mm(6.3),
        minHoleToHole: .mm(0.45),
        minViaHoleToHole: .mm(0.20),
        edgeClearance: .mm(0.40),
        minSilkscreenWidth: .mm(0.15),
        minSilkscreenHeight: .mm(1.0),
        supportedLayerCounts: [4],
        boardThicknesses: [0.6, 0.8, 1.0, 1.2, 1.6, 2.0].map { .mm($0) },
        source: "https://jlcpcb.com/capabilities/pcb-capabilities (checked 2026-10-29)"
    )

    /// PCBWay standard (quick-turn) PCB.
    ///
    /// https://www.pcbway.com/capabilities.html (2026-10-29):
    /// - track 0.1 mm (4 mil), spacing 0.1 mm (4 mil)
    /// - CNC drill 0.15–6.0 mm; the advanced table lists NC drill ≥ 0.20 mm,
    ///   which we use.
    /// - min annular ring 0.15 mm (6 mil) → 0.5 mm minimum via with a 0.2 mm drill.
    /// - hole-to-hole: component holes ≥ 16 mil (0.41 mm), vias ≥ 11 mil (0.28 mm).
    /// - line to board edge (CNC milling) 0.25 mm.
    /// - legend character width ≥ 0.15 mm, height ≥ 0.8 mm.
    /// - 1–14 layers; thickness 0.2–3.2 mm in the listed steps.
    /// - Minimum unplated hole isn't stated; we use 0.5 mm (unverified,
    ///   matches JLCPCB).
    public static let pcbwayStandard = FabProfile(
        id: "pcbway-standard",
        name: "PCBWay standard",
        minTrackWidth: .mm(0.10),
        minClearance: .mm(0.10),
        minViaDrill: .mm(0.20),
        minViaDiameter: .mm(0.50),
        minAnnularRing: .mm(0.15),
        minHoleSize: .mm(0.20),
        minNonPlatedHoleSize: .mm(0.50),
        maxHoleSize: .mm(6.0),
        minHoleToHole: .mil(16),
        minViaHoleToHole: .mil(11),
        edgeClearance: .mm(0.25),
        minSilkscreenWidth: .mm(0.15),
        minSilkscreenHeight: .mm(0.8),
        supportedLayerCounts: [1, 2, 4, 6, 8, 10, 12, 14],
        boardThicknesses: [0.2, 0.4, 0.6, 0.8, 1.0, 1.2, 1.6, 2.0, 2.4, 2.6, 2.8, 3.0, 3.2].map { .mm($0) },
        source: "https://www.pcbway.com/capabilities.html (checked 2026-10-29)"
    )

    /// OSH Park 2-layer prototype service.
    ///
    /// https://docs.oshpark.com/services/two-layer/ (2026-10-29):
    /// - trace 6 mil, space 6 mil, drill ≥ 10 mil, annular ring ≥ 5 mil
    ///   (→ 20 mil minimum via).
    /// - "Max drill: none"; drills above 250 mil (6.35 mm) are milled with
    ///   larger tolerances, so we cap drilled holes there.
    /// - board edge keepout 15 mil; 5 mil recommended between holes.
    /// - silkscreen 5 mil recommended minimum. No text height is published;
    ///   we use 1.0 mm (unverified, conservative).
    /// - 1.6 mm standard, 0.8 mm on the 2 oz thin service
    ///   (https://docs.oshpark.com/services/).
    public static let oshPark2Layer = FabProfile(
        id: "oshpark-2layer",
        name: "OSH Park 2-layer",
        minTrackWidth: .mil(6),
        minClearance: .mil(6),
        minViaDrill: .mil(10),
        minViaDiameter: .mil(20),
        minAnnularRing: .mil(5),
        minHoleSize: .mil(10),
        minNonPlatedHoleSize: .mil(10),
        maxHoleSize: .mil(250),
        minHoleToHole: .mil(5),
        edgeClearance: .mil(15),
        minSilkscreenWidth: .mil(5),
        minSilkscreenHeight: .mm(1.0),
        supportedLayerCounts: [2],
        boardThicknesses: [.mm(1.6), .mm(0.8)],
        source: "https://docs.oshpark.com/services/two-layer/ (checked 2026-10-29)"
    )

    /// OSH Park 4-layer prototype service.
    ///
    /// https://docs.oshpark.com/services/four-layer/ (2026-10-29): trace and
    /// space 5 mil, drill ≥ 10 mil, annular ring ≥ 4 mil (→ 18 mil via), board
    /// edge keepout 15 mil, 5 mil between holes, 1.6 mm only. It also asks
    /// for 10 mil from plated drills to inner-layer copper, which the generic
    /// clearance check doesn't model separately. Text height: as 2-layer.
    public static let oshPark4Layer = FabProfile(
        id: "oshpark-4layer",
        name: "OSH Park 4-layer",
        minTrackWidth: .mil(5),
        minClearance: .mil(5),
        minViaDrill: .mil(10),
        minViaDiameter: .mil(18),
        minAnnularRing: .mil(4),
        minHoleSize: .mil(10),
        minNonPlatedHoleSize: .mil(10),
        maxHoleSize: .mil(250),
        minHoleToHole: .mil(5),
        edgeClearance: .mil(15),
        minSilkscreenWidth: .mil(5),
        minSilkscreenHeight: .mm(1.0),
        supportedLayerCounts: [4],
        boardThicknesses: [.mm(1.6)],
        source: "https://docs.oshpark.com/services/four-layer/ (checked 2026-10-29)"
    )
}

extension Board {
    /// The smallest plated hole the board's fab drills, as the design rule
    /// check judges a footprint's own holes (thermal vias, say).
    public var smallestHole: Length {
        let profile = FabProfile.presets.first { $0.id == fabProfileID }
        return Limits(rules: rules, profile: profile).minHoleSize
    }
}
