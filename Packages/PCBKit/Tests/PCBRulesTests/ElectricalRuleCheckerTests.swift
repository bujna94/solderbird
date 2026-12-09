import Foundation
import PCBCore
import Testing
@testable import PCBRules

/// Builds small symbol-bearing parts for ERC tests.
struct ERCFixture {
    var design = Design(board: .rectangular(width: .mm(80), height: .mm(60)))
    var nextX = 10.0

    static func symbol(_ id: String, pins: [(String, String, SymbolPin.ElectricalType)]) -> Symbol {
        Symbol(
            id: id,
            referencePrefix: "U",
            units: [SymbolUnit(number: 1, graphics: [], pins: pins.map { number, name, type in
                SymbolPin(number: number, name: name, electricalType: type, position: .zero, orientation: .right, length: .mm(2.54))
            })]
        )
    }

    mutating func add(_ symbol: Symbol, prefix: String = "U") -> ID<Part> {
        let pads = symbol.pins.enumerated().map { index, pin in
            Pad(number: pin.number, kind: .smd, shape: .rectangle, position: .mm(Double(index), 0), size: .mm(0.5, 0.5))
        }
        let footprint = Footprint(id: "Test:\(symbol.id)", pads: pads, courtyard: .rectangle(Rect(.mm(-1, -1), .mm(Double(pads.count), 1))))
        let part = LibraryPart(id: symbol.id, name: symbol.id, summary: "", category: .other, referencePrefix: prefix, footprint: footprint, symbol: symbol)
        let id = ID<Part>()
        try! DesignEdit.place(part, at: Placement(position: .mm(nextX, 30)), id: id).apply(to: &design)
        nextX += 15
        return id
    }

    mutating func net(_ name: String, _ pins: (ID<Part>, String)...) {
        design.nets.append(Net(name: name, pins: pins.map { PinReference(part: $0.0, pad: $0.1) }))
    }
}

struct ElectricalRuleCheckerTests {
    static let regulator = ERCFixture.symbol("LDO", pins: [("1", "GND", .powerIn), ("2", "VO", .powerOut), ("3", "VI", .powerIn)])
    static let chip = ERCFixture.symbol("MCU", pins: [("1", "VDD", .powerIn), ("2", "GND", .powerIn), ("3", "GPIO0", .bidirectional), ("4", "EN", .input), ("5", "NC", .noConnect)])
    static let connector = ERCFixture.symbol("CONN", pins: [("1", "Pin_1", .passive), ("2", "Pin_2", .passive)])

    @Test func wellWiredDesignIsClean() {
        var fixture = ERCFixture()
        let ldo = fixture.add(Self.regulator), mcu = fixture.add(Self.chip), usb = fixture.add(Self.connector, prefix: "J")
        fixture.net("VBUS", (usb, "1"), (ldo, "3"))
        fixture.net("GND", (usb, "2"), (ldo, "1"), (mcu, "2"))
        fixture.net("3V3", (ldo, "2"), (mcu, "1"))
        fixture.net("EN", (mcu, "4"), (mcu, "3"))
        #expect(ElectricalRuleChecker().check(fixture.design).isEmpty)
    }

    @Test func unpoweredChip() {
        var fixture = ERCFixture()
        let mcu = fixture.add(Self.chip)
        fixture.net("EN", (mcu, "4"), (mcu, "3"))
        let kinds = ElectricalRuleChecker().check(fixture.design).map(\.kind)
        #expect(kinds.filter { $0 == .unconnectedPowerPin }.count == 2)
    }

    @Test func floatingInputAndNoConnect() {
        var fixture = ERCFixture()
        let mcu = fixture.add(Self.chip), usb = fixture.add(Self.connector, prefix: "J")
        fixture.net("VDD", (usb, "1"), (mcu, "1"))
        fixture.net("GND", (usb, "2"), (mcu, "2"), (mcu, "5"))
        let violations = ElectricalRuleChecker().check(fixture.design)
        #expect(violations.contains { $0.kind == .floatingInput && $0.message.contains("EN") })
        #expect(violations.contains { $0.kind == .noConnectConnected })
    }

    @Test func twoRegulatorsOnOneRail() {
        var fixture = ERCFixture()
        let a = fixture.add(Self.regulator), b = fixture.add(Self.regulator)
        fixture.net("3V3", (a, "2"), (b, "2"))
        #expect(ElectricalRuleChecker().check(fixture.design).contains { $0.kind == .powerOutputConflict && $0.severity == .error })
    }

    @Test func undrivenRail() {
        var fixture = ERCFixture()
        let a = fixture.add(Self.chip), b = fixture.add(Self.chip)
        fixture.net("3V3", (a, "1"), (b, "1"))
        #expect(ElectricalRuleChecker().check(fixture.design).contains { $0.kind == .undrivenPowerNet })
    }

    @Test func singlePinAndUnknownPin() {
        var fixture = ERCFixture()
        let usb = fixture.add(Self.connector, prefix: "J")
        fixture.net("LONELY", (usb, "1"))
        fixture.net("BAD", (usb, "2"), (usb, "9"))
        let kinds = ElectricalRuleChecker().check(fixture.design).map(\.kind)
        #expect(kinds.contains(.singlePinNet))
        #expect(kinds.contains(.unknownPin))
    }
}
