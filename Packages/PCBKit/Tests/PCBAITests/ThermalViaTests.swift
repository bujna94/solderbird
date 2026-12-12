import PCBCore
import PCBLibrary
import PCBRules
import Testing
@testable import PCBAI

/// Chips with an exposed pad get vias through it, to shed their heat.
struct ThermalViaTests {
    let library = PartLibrary.builtIn
    let charger = "Battery_Management:BQ24074RGT"

    func board(fab: String? = nil) -> Design {
        var design = Design(board: .rectangular(width: .mm(30), height: .mm(30)))
        design.board.fabProfileID = fab
        return design
    }

    @Test func aFootprintsThermalViaVersion() throws {
        let plain = try #require(library.part(id: charger)).footprint
        #expect(!plain.id.hasSuffix("_ThermalVias"))
        let version = try #require(library.thermalViaVersion(of: plain, smallestHole: .mm(0.2)))
        #expect(version.id == plain.id + "_ThermalVias")
        #expect(version.pads.filter { $0.drill != nil }.count == 4)
        // OSH Park drills 0.254 mm at the smallest: its 0.2 mm holes won't do.
        #expect(library.thermalViaVersion(of: plain, smallestHole: .mil(10)) == nil)
        #expect(library.thermalViaVersion(of: version, smallestHole: .mm(0.2)) == nil)
    }

    @Test func aChipAddedGetsThermalVias() throws {
        let session = CircuitSession(design: board(), library: library)
        let added = session.handle(name: "add_part", input: ["library_id": .string(charger), "near": nil, "value": nil, "reason": nil])
        #expect(!added.isError, "\(added.text)")
        let footprint = try #require(session.design.parts.first.flatMap { session.design.footprint(of: $0) })
        #expect(footprint.id.hasSuffix("_ThermalVias"))

        let osh = CircuitSession(design: board(fab: "oshpark-2layer"), library: library)
        _ = osh.handle(name: "add_part", input: ["library_id": .string(charger), "near": nil, "value": nil, "reason": nil])
        #expect(osh.design.parts.first.flatMap { osh.design.footprint(of: $0) }?.id.hasSuffix("_ThermalVias") == false)
    }

    /// A chip placed before gets them on request, unless something on the
    /// other side is in the way.
    @Test func addsThermalViasToAPlacedChip() throws {
        var design = board()
        let plain = try #require(library.part(id: charger))
        try DesignEdit.place(plain, at: Placement(position: .mm(15, 15))).apply(to: &design)
        var blocked = design
        try DesignEdit.place(plain, at: Placement(position: .mm(15, 15), side: .bottom)).apply(to: &blocked)
        // The top chip's pad on ground, the bottom one's on another net.
        let (top, bottom) = (blocked.parts[0].id, blocked.parts[1].id)
        blocked.nets = [
            Net(name: "GND", netClass: .ground, pins: [PinReference(part: top, pad: "17"), PinReference(part: top, pad: "8")]),
            Net(name: "VBUS", netClass: .power, pins: [PinReference(part: bottom, pad: "17"), PinReference(part: bottom, pad: "13")]),
        ]

        let session = CircuitSession(design: design, library: library, revising: true)
        let outcome = session.handle(name: "add_thermal_vias", input: ["reference": "U1"])
        #expect(!outcome.isError && outcome.text.contains("4 thermal vias"), "\(outcome.text)")
        #expect(session.design.parts.first.flatMap { session.design.footprint(of: $0) }?.id.hasSuffix("_ThermalVias") == true)
        #expect(session.handle(name: "add_thermal_vias", input: ["reference": "U1"]).text.contains("already"))

        // Another chip right under it, on the bottom.
        let underneath = CircuitSession(design: blocked, library: library, revising: true)
        let refused = underneath.handle(name: "add_thermal_vias", input: ["reference": "U1"])
        #expect(refused.isError && refused.text.contains("Not added"), "\(refused.text)")
        #expect(underneath.design.parts.first.flatMap { underneath.design.footprint(of: $0) }?.id.hasSuffix("_ThermalVias") == false)
    }
}

extension ThermalViaTests {
    /// A track in the vias' way comes up, and its net is routed again once
    /// Claude is done; the rest of the copper stays.
    @Test func aTrackInTheWayComesUpAndIsRoutedAgain() throws {
        var design = board()
        let plain = try #require(library.part(id: charger))
        try DesignEdit.place(plain, at: Placement(position: .mm(15, 15), side: .bottom)).apply(to: &design)
        let chip = design.parts[0].id
        design.nets = [
            Net(name: "GND", netClass: .ground, pins: [PinReference(part: chip, pad: "17"), PinReference(part: chip, pad: "8")]),
            Net(name: "TS", netClass: .signal, pins: [PinReference(part: chip, pad: "1")]),
            Net(name: "OTHER", netClass: .signal, pins: []),
        ]
        let ts = design.nets[1].id, other = design.nets[2].id
        // On the top, right across where the vias come through, and one well clear.
        design.tracks = [
            Track(net: ts, layer: .top, start: .mm(10, 15.55), end: .mm(20, 15.55), width: .mm(0.2)),
            Track(net: other, layer: .top, start: .mm(2, 2), end: .mm(8, 2), width: .mm(0.2)),
        ]
        let original = design
        let session = CircuitSession(design: design, library: library, revising: true)
        let outcome = session.handle(name: "add_thermal_vias", input: ["reference": "U1"])
        #expect(!outcome.isError && outcome.text.contains("came up"), "\(outcome.text)")
        var changed = session.design
        #expect(changed.tracks.map(\.net) == [other])
        let reroutes = changed.clearCopper(invalidatedSince: original)
        #expect(reroutes)
        #expect(changed.tracks.map(\.net) == [other], "the other net keeps its copper")
    }
}

/// Inputs a datasheet says may be left open aren't called floating.
struct OpenPinTests {
    @Test func theChargersTimerAndTerminationPinsMayBeLeftOpen() throws {
        let library = PartLibrary.builtIn
        var design = Design(board: .rectangular(width: .mm(30), height: .mm(30)))
        try DesignEdit.place(try #require(library.part(id: "Battery_Management:BQ24074RGT")), at: Placement(position: .mm(15, 15))).apply(to: &design)
        let floating = { (checker: ElectricalRuleChecker) in
            Set(checker.check(design).filter { $0.kind == .floatingInput }.compactMap { $0.message.split(separator: "(").dropFirst().first?.split(separator: ")").first.map(String.init) })
        }
        #expect(floating(ElectricalRuleChecker()).isSuperset(of: ["TMR", "ITERM", "EN1"]))
        let known = floating(ElectricalRuleChecker(knowledge: library.knowledge))
        #expect(!known.contains("TMR") && !known.contains("ITERM"))
        #expect(known.contains("EN1"), "EN1 must not float")
    }
}

extension ThermalViaTests {
    /// Thermal vias under another part's body are fine; on its pads, not.
    @Test func thermalViasCountOnlyUnderPads() throws {
        let plain = try #require(library.part(id: charger))
        let vias = library.withThermalVias(plain, smallestHole: .mm(0.2))
        var design = board()
        try DesignEdit.place(vias, at: Placement(position: .mm(15, 15))).apply(to: &design)
        // A plain chip right under it: its exposed pad meets the vias.
        var onPads = design
        try DesignEdit.place(plain, at: Placement(position: .mm(15, 15), side: .bottom)).apply(to: &onPads)
        #expect(onPads.placementIssues().contains { if case .partOverPins = $0 { true } else { false } })
        // A part whose body, not its pads, is over them.
        var underBody = design
        let body = try #require(library.search("ESP32-S3-MINI-1", limit: 1).first)
        try DesignEdit.place(body, at: Placement(position: .mm(15, 15), side: .bottom)).apply(to: &underBody)
        let overPins = underBody.placementIssues().filter { if case .partOverPins = $0 { true } else { false } }
        let touchesPad = underBody.footprint(of: underBody.parts[1]).map { footprint in
            footprint.pads.contains { pad in pad.contour.transformed(by: underBody.parts[1].placement).bounds.contains(.mm(15.55, 15.55)) || pad.contour.transformed(by: underBody.parts[1].placement).bounds.contains(.mm(14.45, 14.45)) }
        } ?? true
        #expect(touchesPad || overPins.isEmpty, "\(overPins.map { $0.message(in: underBody) })")
    }
}
