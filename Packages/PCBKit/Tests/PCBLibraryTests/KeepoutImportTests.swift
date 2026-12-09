import Foundation
import PCBCore
import Testing
@testable import PCBLibrary

/// Imports one of the real KiCad footprints in `Fixtures`.
private func fixture(_ name: String, library: String) throws -> Footprint {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "kicad_mod", subdirectory: "Fixtures"))
    return try KiCadFootprintImporter.footprint(from: String(contentsOf: url, encoding: .utf8), library: library)
}

/// A footprint with one rule area, written in KiCad 10's form.
private func area(layers: String, rules: String = "(tracks not_allowed) (vias allowed) (pads allowed) (copperpour not_allowed) (footprints allowed)", library: String = "Lib", name: String = "Test") throws -> Footprint {
    try KiCadFootprintImporter.footprint(from: """
    (footprint "\(name)" (version 20260206) (layer "F.Cu")
      (zone \(layers) (hatch full 0.5) (keepout \(rules))
        (polygon (pts (xy 0 0) (xy 2 0) (xy 2 -1) (xy 0 -1))))
    )
    """, library: library)
}

/// Footprint rule areas (`zone` with `keepout`), such as RF modules'
/// antenna keep-outs.
struct KeepoutImportTests {
    @Test func esp32C3AntennaKeepout() throws {
        let footprint = try fixture("ESP32-C3-WROOM-02", library: "RF_Module")
        #expect(footprint.keepouts.count == 1)
        let keepout = try #require(footprint.keepouts.first)
        // KiCad's Y runs down the screen: the antenna area at y -7.1…-18.1
        // there is above the pins here, at y 7.1…18.1, as the courtyard.
        #expect(keepout.outline == [.mm(-14, 7.1), .mm(14, 7.1), .mm(14, 18.1), .mm(-14, 18.1)])
        let courtyard = try #require(footprint.courtyard)
        #expect(courtyard.bounds.max.y == .mm(18.35))
        #expect(Rect.bounding(keepout.outline).map { courtyard.bounds.contains($0.min) && courtyard.bounds.contains($0.max) } == true)
        // F.Cu, B.Cu and In1…In30, listed one by one.
        #expect(keepout.layers == .all)
        #expect(keepout.rules == Set(Keepout.Rule.allCases))
        #expect(keepout.name.isEmpty)
        // Unnamed, but an RF module's area on both sides: its antenna's.
        #expect(keepout.antenna && keepout.isAntenna)
        #expect(footprint.hasAntennaKeepout)
    }

    @Test func picoKeepsTheAntennaAreaAndSkipsTheCourtyardArea() throws {
        let footprint = try fixture("RaspberryPi_Pico_Common_THT", library: "Module")
        // The "USB Cable" area is on the courtyard layer and allows
        // everything: not a keep-out.
        #expect(footprint.keepouts.count == 1)
        let keepout = try #require(footprint.keepouts.first)
        #expect(keepout.name == "Antenna Copper Keep Out")
        #expect(keepout.isAntenna)
        // Paste layers in the list are ignored.
        #expect(keepout.layers == .all)
        #expect(keepout.rules == [.tracks, .vias, .pads, .copperPour])
        #expect(!keepout.forbids(.footprints))
        #expect(keepout.outline.count == 8)
        #expect(keepout.outline.first == .mm(6.49, -49.119895))
        // Parts may go there, so the Pico isn't pushed to an edge for it.
        #expect(!footprint.hasAntennaKeepout)
    }

    @Test func onlyRadioAreasAreAntennas() throws {
        let everything = "(tracks not_allowed) (vias not_allowed) (pads not_allowed) (copperpour not_allowed) (footprints not_allowed)"
        #expect(try area(layers: "(layers \"*.Cu\")", rules: everything, library: "RF_Module").keepouts.first?.antenna == true)
        #expect(try area(layers: "(layers \"*.Cu\")", rules: everything, library: "Module", name: "Olimex_MOD-WIFI-ESP8266-DEV").keepouts.first?.antenna == true)
        // A power module's isolation area or a card edge covers both sides
        // too, but is no antenna.
        #expect(try area(layers: "(layers \"*.Cu\")", rules: everything, library: "Transistor_Power_Module").keepouts.first?.antenna == false)
        #expect(try area(layers: "(layers \"*.Cu\")", rules: everything, library: "Connector_PCBEdge").keepouts.first?.isAntenna == false)
        // One side only: not an antenna's, even on an RF footprint.
        #expect(try area(layers: "(layer \"F.Cu\")", rules: everything, library: "RF_Module").keepouts.first?.antenna == false)
    }

    @Test func microSDFrontOnlyAreas() throws {
        let footprint = try fixture("microSD_HC_Hirose_DM3AT-SF-PEJM5", library: "Connector_Card")
        #expect(footprint.keepouts.count == 5)
        for keepout in footprint.keepouts {
            #expect(keepout.layers == .front)
            #expect(keepout.rules == Set(Keepout.Rule.allCases))
            #expect(!keepout.isAntenna)
        }
        #expect(footprint.keepouts[0].outline == [.mm(-6.475, 4.025), .mm(-7.225, 4.025), .mm(-7.225, 7.275), .mm(-6.475, 7.275)])
    }

    @Test func layerLists() throws {
        #expect(try area(layers: "(layers \"*.Cu\")").keepouts.first?.layers == .all)
        #expect(try area(layers: "(layers \"F&B.Cu\")").keepouts.first?.layers == Keepout.Layers(front: true, back: true))
        #expect(try area(layers: "(layer \"B.Cu\")").keepouts.first?.layers == Keepout.Layers(front: false, back: true))
        #expect(try area(layers: "(layers \"F.Cu\" \"In2.Cu\" \"In1.Cu\")").keepouts.first?.layers == Keepout.Layers(front: true, back: false, inner: [1, 2]))
        #expect(try area(layers: "(layers \"In1.Cu\")").keepouts.first?.layers == Keepout.Layers(front: false, back: false, inner: [1]))
        // KiCad 5 wrote bare names.
        #expect(try area(layers: "(layers *.Cu)").keepouts.first?.layers == .all)
        // No copper layer: nothing to keep out.
        #expect(try area(layers: "(layer \"F.CrtYd\")").keepouts.isEmpty)
    }

    @Test func rulesAndOutline() throws {
        let keepout = try #require(try area(layers: "(layer \"F.Cu\")").keepouts.first)
        #expect(keepout.rules == [.tracks, .copperPour])
        #expect(keepout.outline == [.mm(0, 0), .mm(2, 0), .mm(2, 1), .mm(0, 1)])
        // Everything allowed: not a keep-out.
        let open = try area(layers: "(layer \"F.Cu\")", rules: "(tracks allowed) (vias allowed) (pads allowed) (copperpour allowed) (footprints allowed)")
        #expect(open.keepouts.isEmpty)
        // A copper zone, not a rule area.
        let zone = try KiCadFootprintImporter.footprint(from: """
        (footprint "Test" (layer "F.Cu") (zone (layer "F.Cu") (polygon (pts (xy 0 0) (xy 1 0) (xy 1 1)))))
        """, library: "Lib")
        #expect(zone.keepouts.isEmpty)
    }

    @Test func layersOnTheBoard() {
        let all = Keepout(outline: [.zero, .mm(1, 0), .mm(1, 1)], layers: .all)
        #expect(all.copperLayers(side: .top, stackup: .twoLayer) == [CopperLayer(index: 0), CopperLayer(index: 1)])
        #expect(all.copperLayers(side: .top, stackup: .fourLayer).count == 4)
        let front = Keepout(outline: [.zero, .mm(1, 0), .mm(1, 1)], layers: .front)
        #expect(front.copperLayers(side: .top, stackup: .fourLayer) == [.top])
        #expect(front.copperLayers(side: .bottom, stackup: .fourLayer) == [CopperLayer(index: 3)])
        // Inner 1 is just below the part's side: just above the bottom for
        // a part on the bottom. Inner layers the board lacks are left out.
        let inner = Keepout(outline: [.zero, .mm(1, 0), .mm(1, 1)], layers: Keepout.Layers(front: false, back: false, inner: [1, 5]))
        #expect(inner.copperLayers(side: .top, stackup: .fourLayer) == [CopperLayer(index: 1)])
        #expect(inner.copperLayers(side: .bottom, stackup: .fourLayer) == [CopperLayer(index: 2)])
        #expect(inner.copperLayers(side: .top, stackup: .twoLayer).isEmpty)
    }

    @Test func roundTripsAndOldFootprintsDecode() throws {
        let footprint = try fixture("ESP32-C3-WROOM-02", library: "RF_Module")
        let data = try JSONEncoder().encode(footprint)
        #expect(try JSONDecoder().decode(Footprint.self, from: data) == footprint)

        // A footprint without areas encodes no `keepouts` key, as before.
        var plain = footprint
        plain.keepouts = []
        let plainJSON = try #require(String(data: try JSONEncoder().encode(plain), encoding: .utf8))
        #expect(!plainJSON.contains("keepouts"))
        #expect(try JSONDecoder().decode(Footprint.self, from: Data(plainJSON.utf8)).keepouts.isEmpty)
    }
}
