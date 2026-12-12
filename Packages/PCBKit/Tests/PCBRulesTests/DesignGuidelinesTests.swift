import Foundation
import PCBCore
import Testing
@testable import PCBRules

struct DesignGuidelinesTests {
    static let chip = ERCFixture.symbol("MCU", pins: [("1", "VDD", .powerIn), ("2", "GND", .powerIn), ("3", "SDA", .bidirectional), ("4", "SCL", .bidirectional), ("5", "XIN", .input), ("6", "XOUT", .output)])
    static let twoPin = ERCFixture.symbol("Two", pins: [("1", "~", .passive), ("2", "~", .passive)])
    static let usbC = ERCFixture.symbol("USB_C_Receptacle", pins: [("A4", "VBUS", .passive), ("A1", "GND", .passive), ("A5", "CC1", .bidirectional), ("B5", "CC2", .bidirectional), ("A6", "D+", .bidirectional), ("A7", "D-", .bidirectional)])

    private func rules(_ design: Design) -> [DesignGuidelines.Finding.Rule] {
        DesignGuidelines.check(design).map(\.rule)
    }

    @Test func trackWidthsFollowIPC2221() {
        // 1 A on 1 oz outer copper with a 10 °C rise: about 0.30 mm.
        #expect(abs(ConductorRules.trackWidth(forCurrent: 1, copper: ConductorRules.outerCopper).millimeters - 0.30) < 0.01)
        #expect(abs(ConductorRules.trackWidth(forCurrent: 3, copper: ConductorRules.outerCopper).millimeters - 1.37) < 0.01)
        // Inner layers' half-ounce copper needs twice the width.
        #expect(ConductorRules.trackWidth(forCurrent: 2, stackup: .fourLayer) > ConductorRules.trackWidth(forCurrent: 2, stackup: .twoLayer) * 1.9)
        #expect(ConductorRules.spacing(forVoltage: 12) == .mm(0.1))
        #expect(ConductorRules.spacing(forVoltage: 48) == .mm(0.6))
        #expect(ConductorRules.spacing(forVoltage: 230) == .mm(1.25))
    }

    @Test func narrowTracksOnACurrentNetAreFound() {
        var board = TestDesign()
        let a = board.place(at: .mm(5, 10)), b = board.place(at: .mm(30, 10))
        let net = board.net("+VM", a, b)
        board.design.nets[0].current = 3
        board.track(net, from: .mm(5, 10), to: .mm(30, 10), width: .mm(0.5))
        let findings = DesignGuidelines.check(board.design)
        #expect(findings.map(\.rule) == [.trackWidthForCurrent])
        #expect(findings.first?.message.contains("+VM carries 3 A") == true)

        board.design.tracks[0].width = .mm(1.4)
        #expect(DesignGuidelines.check(board.design).isEmpty)
        board.design.nets[0].current = nil
        board.design.nets[0].netClass = .highCurrent
        #expect(rules(board.design) == [.currentNotSet])
    }

    @Test func everyChipSupplyNeedsANearbyCapacitor() throws {
        var fixture = ERCFixture()
        let mcu = fixture.add(Self.chip)
        fixture.net("+3V3", (mcu, "1"))
        fixture.net("GND", (mcu, "2"))
        #expect(rules(fixture.design) == [.decoupling])

        let capacitor = fixture.add(Self.twoPin, prefix: "C")
        fixture.design.nets[0].pins.append(PinReference(part: capacitor, pad: "1"))
        fixture.design.nets[1].pins.append(PinReference(part: capacitor, pad: "2"))
        let far = try #require(DesignGuidelines.check(fixture.design).first)
        #expect(far.message.contains("too far away"))

        let index = try #require(fixture.design.parts.firstIndex { $0.id == capacitor })
        fixture.design.parts[index].placement.position = .mm(10, 32)
        #expect(rules(fixture.design).isEmpty)

        // A ground pin on a net not named GND (a protection IC on BAT-) needs none.
        fixture.design.nets[1].name = "BAT-"
        fixture.design.nets[1].netClass = .power
        #expect(DesignGuidelines.check(fixture.design).allSatisfy { !$0.message.contains("GND (BAT-)") })
    }

    @Test func usbCNeedsCCResistorsESDAndAPair() {
        var fixture = ERCFixture()
        let connector = fixture.add(Self.usbC, prefix: "J")
        fixture.net("GND", (connector, "A1"))
        fixture.net("USB_D+", (connector, "A6"))
        fixture.net("USB_D-", (connector, "A7"))
        #expect(rules(fixture.design) == [.usbCC, .usbCC, .usbESD, .usbPair])

        for (pad, name) in [("A5", "CC1"), ("B5", "CC2")] {
            let resistor = fixture.add(Self.twoPin, prefix: "R")
            let index = fixture.design.parts.firstIndex { $0.id == resistor }!
            fixture.design.parts[index].value = "5.1k"
            fixture.net(name, (connector, pad), (resistor, "1"))
            fixture.design.nets[0].pins.append(PinReference(part: resistor, pad: "2"))
        }
        for index in fixture.design.nets.indices where fixture.design.nets[index].name.hasPrefix("USB_") {
            fixture.design.nets[index].netClass = .differentialPair
        }
        #expect(rules(fixture.design) == [.usbESD])
    }

    @Test func i2cAndCrystalsNeedTheirResistorsAndCapacitors() {
        var fixture = ERCFixture()
        let mcu = fixture.add(Self.chip)
        let sensor = fixture.add(Self.twoPin, prefix: "U")
        let crystal = fixture.add(Self.twoPin, prefix: "Y")
        fixture.net("SDA", (mcu, "3"), (sensor, "1"))
        fixture.net("XIN", (mcu, "5"), (crystal, "1"))
        #expect(rules(fixture.design) == [.i2cPullUp, .crystalLoad])
    }

    @Test func datasheetSupportPartsAreChecked() throws {
        var fixture = ERCFixture()
        let buck = ERCFixture.symbol("Buck", pins: [("1", "IN", .powerIn), ("2", "GND", .powerIn), ("3", "SW", .output), ("4", "BST", .passive), ("5", "FB", .input)])
        let chip = fixture.add(buck)
        fixture.net("VIN", (chip, "1"))
        fixture.net("GND", (chip, "2"))
        let knowledge = ComponentKnowledge(symbols: ["Buck"], part: "Buck", sources: [], summary: "", supportParts: [
            .init(role: "input capacitor", kind: .capacitor, value: "10 µF", pins: ["IN"], otherEnd: "GND", maxDistanceMM: 3, cite: "p. 13"),
            .init(role: "second input capacitor", kind: .capacitor, value: "100 nF", pins: ["IN"], otherEnd: "GND", cite: "p. 13"),
            .init(role: "bootstrap capacitor", kind: .capacitor, value: "100 nF", pins: ["BST"], otherEnd: "SW", cite: "p. 14"),
        ])
        let index = try #require(fixture.design.parts.firstIndex { $0.id == chip })
        fixture.design.parts[index].library.symbol = "Buck"
        let check = { DesignGuidelines.check(fixture.design, knowledge: ["Buck": knowledge]).filter { $0.rule == .datasheet } }
        // BST and SW aren't wired yet, so only the input needs its parts.
        #expect(check().map(\.message) == ["U1 (Buck) IN is missing its input capacitor (capacitor 10 µF to GND) and its second input capacitor (capacitor 100 nF to GND)."])

        for _ in 0..<2 {
            let capacitor = fixture.add(Self.twoPin, prefix: "C")
            fixture.design.nets[0].pins.append(PinReference(part: capacitor, pad: "1"))
            fixture.design.nets[1].pins.append(PinReference(part: capacitor, pad: "2"))
        }
        // Both are there, but 15 mm and more from the pin.
        #expect(check().first?.message.contains("the datasheet wants it within 3 mm") == true)
    }

    /// A capacitor the datasheet puts "next to" an output pin, with no
    /// number, is held to 5 mm (a charger's VBAT capacitor, say).
    @Test func aNextToCapacitorIsHeldToFiveMillimetres() throws {
        var fixture = ERCFixture()
        let charger = ERCFixture.symbol("Charger", pins: [("1", "VDD", .powerIn), ("2", "VSS", .powerIn), ("3", "VBAT", .output)])
        let chip = fixture.add(charger)
        fixture.net("VBAT", (chip, "3"))
        fixture.net("GND", (chip, "2"))
        let knowledge = ComponentKnowledge(symbols: ["Charger"], part: "MCP73831", sources: [], summary: "", supportParts: [
            .init(role: "output capacitor", kind: .capacitor, value: "4.7 µF", pins: ["VBAT"], otherEnd: "VSS", placement: "Next to the VBAT pin", cite: "p. 11"),
        ])
        let index = try #require(fixture.design.parts.firstIndex { $0.id == chip })
        fixture.design.parts[index].library.symbol = "Charger"
        let capacitor = fixture.add(Self.twoPin, prefix: "C")
        fixture.design.nets[0].pins.append(PinReference(part: capacitor, pad: "1"))
        fixture.design.nets[1].pins.append(PinReference(part: capacitor, pad: "2"))
        let found = DesignGuidelines.check(fixture.design, knowledge: ["Charger": knowledge]).filter { $0.rule == .datasheet }
        #expect(found.first?.message.contains("the datasheet wants it next to the pin, so within 5 mm") == true, "\(found.map(\.message))")
    }

    @Test func resistorValuesAreRead() {
        #expect(DesignGuidelines.Board.ohms("5.1k") == 5_100)
        #expect(DesignGuidelines.Board.ohms("5k1") == 5_100)
        #expect(DesignGuidelines.Board.ohms("4.7 kΩ") == 4_700)
        #expect(DesignGuidelines.Board.ohms("100R") == 100)
        #expect(DesignGuidelines.Board.ohms("1M") == 1_000_000)
    }

    @Test func higherVoltagesNeedMoreSpace() {
        var board = TestDesign()
        let a = board.place(at: .mm(10, 10)), b = board.place(at: .mm(10, 10.5 + 0.3))
        let high = board.net("+48V", a)
        let low = board.net("GND", b)
        board.track(high, from: .mm(10, 10), to: .mm(30, 10), width: .mm(0.3))
        board.track(low, from: .mm(10, 10.8), to: .mm(30, 10.8), width: .mm(0.3))
        let violations = DesignRuleChecker().check(board.design).violations.filter { $0.kind == .clearance }
        #expect(violations.contains { $0.message.contains("48 V between them (IPC-2221)") })

        board.design.nets[0].name = "+5V"
        #expect(DesignRuleChecker().check(board.design).violations.allSatisfy { $0.kind != .clearance })
    }
}
