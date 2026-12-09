import Foundation
import Testing
@testable import PCBCore

struct SymbolTests {
    /// Two op-amp units sharing a pair of supply pins in the common unit.
    func dualOpAmp() -> Symbol {
        let supply = [
            SymbolPin(number: "8", name: "V+", electricalType: .powerIn, position: .mm(0, 5), orientation: .down, length: .mm(2.54), unit: 0),
            SymbolPin(number: "4", name: "V-", electricalType: .powerIn, position: .mm(0, -5), orientation: .up, length: .mm(2.54), unit: 0),
        ]
        func amplifier(_ unit: Int, _ numbers: [String]) -> SymbolUnit {
            SymbolUnit(
                number: unit,
                graphics: [SymbolGraphic(shape: .polyline([.mm(-5, 5), .mm(5, 0), .mm(-5, -5), .mm(-5, 5)]), strokeWidth: .mm(0.254), fill: .background)],
                pins: supply + [
                    SymbolPin(number: numbers[0], name: "", electricalType: .output, position: .mm(7.62, 0), orientation: .left, length: .mm(2.54), unit: unit),
                    SymbolPin(number: numbers[1], name: "-", electricalType: .input, position: .mm(-7.62, -2.54), orientation: .right, length: .mm(2.54), unit: unit),
                    SymbolPin(
                        number: numbers[2], name: "+", electricalType: .input, position: .mm(-7.62, 2.54), orientation: .right, length: .mm(2.54), unit: unit,
                        alternates: [SymbolPin.Alternate(name: "ALT", electricalType: .bidirectional, shape: .inverted)]
                    ),
                ]
            )
        }
        return Symbol(
            id: "Amplifier_Operational:LM358",
            summary: "Dual op-amp",
            keywords: ["dual", "opamp"],
            datasheet: "https://example.com/lm358.pdf",
            defaultFootprint: "Package_SO:SOIC-8_3.9x4.9mm_P1.27mm",
            footprintFilters: ["SOIC*"],
            referencePrefix: "U",
            units: [amplifier(1, ["1", "2", "3"]), amplifier(2, ["7", "6", "5"])]
        )
    }

    @Test func sharedPinsAreListedOnce() {
        let symbol = dualOpAmp()
        #expect(symbol.name == "LM358")
        #expect(symbol.pins.map(\.number) == ["1", "2", "3", "7", "6", "5", "8", "4"])
        let map = symbol.pinMap()
        #expect(map.count == 8)
        #expect(map["8"]?.name == "V+")
        #expect(map["8"]?.unit == 0)
        #expect(map["6"]?.unit == 2)
    }

    @Test func pinMapKeepsTheFirstOfStackedPins() {
        let symbol = Symbol(id: "Lib:Stacked", referencePrefix: "J", units: [
            SymbolUnit(number: 1, pins: [
                SymbolPin(number: "1", name: "GND", electricalType: .passive, position: .zero, orientation: .up, length: .mm(1)),
                SymbolPin(number: "1", name: "GND_HIDDEN", electricalType: .passive, position: .zero, orientation: .up, length: .mm(1), hidden: true),
            ]),
        ])
        #expect(symbol.pins.count == 2)
        #expect(symbol.pinMap()["1"]?.name == "GND")
    }

    @Test func pinBodyEnd() {
        func end(_ orientation: SymbolPin.Orientation) -> Point {
            SymbolPin(number: "1", name: "", electricalType: .passive, position: .mm(1, 1), orientation: orientation, length: .mm(2)).bodyEnd
        }
        #expect(end(.right) == .mm(3, 1))
        #expect(end(.up) == .mm(1, 3))
        #expect(end(.left) == .mm(-1, 1))
        #expect(end(.down) == .mm(1, -1))
    }

    @Test func codableRoundTrip() throws {
        var symbol = dualOpAmp()
        symbol.units[0].graphics += [
            SymbolGraphic(shape: .rectangle(Rect(.mm(-1, -1), .mm(1, 1))), fill: .outline),
            SymbolGraphic(shape: .circle(center: .mm(0, 0), radius: .mm(0.5))),
            SymbolGraphic(shape: .arc(center: .zero, from: .mm(1, 0), to: .mm(-1, 0), clockwise: false), strokeWidth: .mm(0.1)),
            SymbolGraphic(shape: .text("A", position: .mm(1, 2), rotation: .degrees(90), size: .mm(1.27))),
        ]
        let data = try JSONEncoder().encode(symbol)
        #expect(try JSONDecoder().decode(Symbol.self, from: data) == symbol)
    }

    // MARK: LibraryPart

    func part(symbol: Symbol?) -> LibraryPart {
        LibraryPart(
            id: "lm358-soic8",
            name: "LM358",
            summary: "Dual op-amp",
            category: .other,
            keywords: ["opamp"],
            referencePrefix: "U",
            footprint: Footprint(id: "Package_SO:SOIC-8_3.9x4.9mm_P1.27mm"),
            mpn: "LM358DR",
            value: nil,
            symbol: symbol
        )
    }

    @Test func libraryPartWithSymbolRoundTrips() throws {
        let original = part(symbol: dualOpAmp())
        let decoded = try JSONDecoder().decode(LibraryPart.self, from: JSONEncoder().encode(original))
        #expect(decoded == original)
        #expect(decoded.pinMap()["3"]?.alternates.first?.name == "ALT")
    }

    @Test func libraryPartWithoutSymbolStillDecodes() throws {
        // Libraries written before parts had symbols have no "symbol" key.
        let original = part(symbol: nil)
        let data = try JSONEncoder().encode(original)
        let json = try #require(String(data: data, encoding: .utf8))
        #expect(!json.contains("\"symbol\""))
        let decoded = try JSONDecoder().decode(LibraryPart.self, from: data)
        #expect(decoded == original)
        #expect(decoded.symbol == nil)
        #expect(decoded.pinMap().isEmpty)

        // A minimal old entry, with the optional fields left out entirely.
        let old = """
        {"id":"r","name":"R","summary":"Resistor","category":"passives","keywords":[],"referencePrefix":"R",
         "footprint":{"id":"Resistor_SMD:R_0603_1608Metric","summary":"","pads":[],"graphics":[],"height":0}}
        """
        let part = try JSONDecoder().decode(LibraryPart.self, from: Data(old.utf8))
        #expect(part.symbol == nil)
        #expect(part.mpn == nil)
        #expect(part.footprint.id == "Resistor_SMD:R_0603_1608Metric")
    }
}
