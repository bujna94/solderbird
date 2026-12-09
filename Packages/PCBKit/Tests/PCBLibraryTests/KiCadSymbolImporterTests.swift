import Foundation
import PCBCore
import Testing
@testable import PCBLibrary

/// Imports a library from `Fixtures`: a `.kicad_symdir` folder of real KiCad
/// 10 symbols, or a trimmed KiCad 6 `.kicad_sym` file.
private func library(_ name: String) throws -> [Symbol] {
    let fixtures = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
    return try KiCadSymbolImporter.symbols(contentsOf: fixtures.appending(path: name))
}

private func symbol(_ id: String, in symbols: [Symbol]) throws -> Symbol {
    try #require(symbols.first { $0.id == id })
}

/// One symbol from a KiCad 10 `.kicad_symdir` fixture, e.g. "Device:R".
private func symbol(_ id: String) throws -> Symbol {
    let libraryName = id.prefix { $0 != ":" }
    return try symbol(id, in: library("\(libraryName).kicad_symdir"))
}

private func pin(_ symbol: Symbol, _ number: String) throws -> SymbolPin {
    try #require(symbol.pins.first { $0.number == number })
}

/// Wraps symbol text in a minimal KiCad 10 library.
private func inline(_ body: String) throws -> [Symbol] {
    try KiCadSymbolImporter.symbols(from: "(kicad_symbol_lib (version 20251024) (generator \"test\")\n\(body)\n)", library: "Lib")
}

private extension SymbolGraphic.Shape {
    var isArc: Bool {
        if case .arc = self { true } else { false }
    }

    var isCircle: Bool {
        if case .circle = self { true } else { false }
    }
}

struct KiCadSymbolImporterTests {
    // MARK: Derived symbols

    @Test func ams1117InheritsItsParentsPinsAndBody() throws {
        let symbols = try library("Regulator_Linear.kicad_symdir")
        #expect(symbols.map(\.id) == ["Regulator_Linear:AMS1117-3.3", "Regulator_Linear:AP1117-15"])

        let regulator = try symbol("Regulator_Linear:AMS1117-3.3", in: symbols)
        #expect(regulator.name == "AMS1117-3.3")
        #expect(regulator.derivedFrom == "Regulator_Linear:AP1117-15")
        #expect(regulator.referencePrefix == "U")
        #expect(regulator.defaultFootprint == "Package_TO_SOT_SMD:SOT-223-3_TabPin2")
        #expect(regulator.footprintFilters == ["SOT?223*TabPin2*"])
        // The derived symbol's own properties win over the parent's.
        #expect(regulator.summary == "1A Low Dropout regulator, positive, 3.3V fixed output, SOT-223")
        #expect(regulator.datasheet == "http://www.advanced-monolithic.com/pdf/ds1117.pdf")
        #expect(regulator.keywords == ["linear", "regulator", "ldo", "fixed", "positive"])
        #expect(!regulator.isPower)

        #expect(regulator.pins.count == 3)
        let ground = try pin(regulator, "1")
        #expect(ground.name == "GND")
        #expect(ground.electricalType == .powerIn)
        #expect(try pin(regulator, "2").name == "VO")
        #expect(try pin(regulator, "2").electricalType == .powerOut)
        #expect(try pin(regulator, "3").name == "VI")
        #expect(try pin(regulator, "3").electricalType == .powerIn)

        // Graphics come from the parent too.
        let unit = try #require(regulator.units.first)
        #expect(regulator.units.count == 1)
        #expect(unit.number == 1)
        #expect(unit.graphics == [
            SymbolGraphic(shape: .rectangle(Rect(.mm(-5.08, -5.08), .mm(5.08, 1.905))), strokeWidth: .mm(0.254), fill: .background),
        ])
        let parent = try symbol("Regulator_Linear:AP1117-15", in: symbols)
        #expect(parent.derivedFrom == nil)
        #expect(parent.units == regulator.units)
    }

    @Test func symbolFilesAreYUp() throws {
        // The regulator's GND pin hangs below the body and points up into it;
        // input on the left points right, output on the right points left.
        let regulator = try symbol("Regulator_Linear:AMS1117-3.3")
        let ground = try pin(regulator, "1")
        #expect(ground.position == .mm(0, -7.62))
        #expect(ground.orientation == .up)
        #expect(ground.length == .mm(2.54))
        #expect(ground.bodyEnd == .mm(0, -5.08))
        #expect(try pin(regulator, "3").position == .mm(-7.62, 0))
        #expect(try pin(regulator, "3").orientation == .right)
        #expect(try pin(regulator, "2").position == .mm(7.62, 0))
        #expect(try pin(regulator, "2").orientation == .left)

        // Each pin's inner end lands on the body's edge.
        guard case .rectangle(let body) = try #require(regulator.units.first?.graphics.first).shape else {
            Issue.record("expected the body rectangle")
            return
        }
        let input = try pin(regulator, "3")
        let output = try pin(regulator, "2")
        #expect(body.min.y == ground.bodyEnd.y)
        #expect(body.min.x == input.bodyEnd.x)
        #expect(body.max.x == output.bodyEnd.x)

        // A supply pin on top of an IC sits at positive Y.
        let rp2040 = try symbol("MCU_RaspberryPi:RP2040")
        #expect(try pin(rp2040, "1").position == .mm(-2.54, 45.72))
        #expect(try pin(rp2040, "1").orientation == .down)
        #expect(try pin(rp2040, "57").position == .mm(0, -45.72))
        #expect(try pin(rp2040, "57").orientation == .up)
    }

    @Test func derivedSymbolInheritsPinNameVisibility() throws {
        let mosfet = try symbol("Transistor_FET:2N7002")
        #expect(mosfet.derivedFrom == "Transistor_FET:Q_NMOS_GSD")
        #expect(mosfet.referencePrefix == "Q")
        #expect(mosfet.defaultFootprint == "Package_TO_SOT_SMD:SOT-23")
        #expect(!mosfet.showPinNames)
        #expect(mosfet.showPinNumbers)
        #expect(mosfet.pinNamesOffset == .zero)
        #expect(mosfet.pins.map(\.number) == ["1", "2", "3"])
        #expect(mosfet.pins.map(\.name) == ["G", "S", "D"])
        #expect(mosfet.pins.map(\.electricalType) == [.input, .passive, .passive])
        // The generic parent has no footprint of its own.
        #expect(try symbol("Transistor_FET:Q_NMOS_GSD").defaultFootprint == nil)
    }

    @Test func parentMustBeInTheLibrary() throws {
        let fixtures = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        let file = fixtures.appending(path: "Regulator_Linear.kicad_symdir/AMS1117-3.3.kicad_sym")
        // On its own, a symdir file that extends another can't be resolved.
        #expect(throws: KiCadImportError.self) {
            try KiCadSymbolImporter.symbols(from: String(contentsOf: file, encoding: .utf8), library: "Regulator_Linear")
        }
        // Read together with its parent's file, it can, in either order.
        let parentFile = fixtures.appending(path: "Regulator_Linear.kicad_symdir/AP1117-15.kicad_sym")
        let symbols = try KiCadSymbolImporter.symbols(
            fromFiles: [String(contentsOf: file, encoding: .utf8), String(contentsOf: parentFile, encoding: .utf8)],
            library: "Regulator_Linear"
        )
        #expect(symbols.map(\.name) == ["AMS1117-3.3", "AP1117-15"])
        #expect(symbols[0].pins.count == 3)
    }

    // MARK: KiCad 6 single-file libraries

    @Test func kicad6LibraryMatchesKiCad10() throws {
        let old = try KiCadSymbolImporter.symbols(
            from: String(contentsOf: #require(Bundle.module.url(forResource: "Regulator_Linear_KiCad6", withExtension: "kicad_sym", subdirectory: "Fixtures")), encoding: .utf8),
            library: "Regulator_Linear"
        )
        #expect(old.map(\.id) == ["Regulator_Linear:AP1117-15", "Regulator_Linear:AMS1117-3.3"])
        let regulator = try symbol("Regulator_Linear:AMS1117-3.3", in: old)
        let current = try symbol("Regulator_Linear:AMS1117-3.3")
        #expect(regulator.derivedFrom == "Regulator_Linear:AP1117-15")
        // KiCad 6 kept the description in `ki_description`.
        #expect(regulator.summary == current.summary)
        #expect(regulator.defaultFootprint == current.defaultFootprint)
        #expect(regulator.datasheet == current.datasheet)
        #expect(regulator.pins == current.pins)
        #expect(regulator.units == current.units)
        // KiCad 6 wrote the offset that KiCad 10 leaves to its default.
        #expect(regulator.pinNamesOffset == .mm(0.254))
        #expect(current.pinNamesOffset == .mm(0.508))
    }

    @Test func kicad6PowerSymbols() throws {
        let symbols = try library("power_KiCad6.kicad_sym")
        let ground = try symbol("power_KiCad6:GND", in: symbols)
        #expect(ground.isPower)
        #expect(ground.referencePrefix == "#PWR")
        let pin = try #require(ground.pins.first)
        #expect(ground.pins.count == 1)
        // KiCad 6 power pins are hidden and named after the net.
        #expect(pin.name == "GND")
        #expect(pin.hidden)
        #expect(pin.electricalType == .powerIn)
        #expect(pin.position == .zero)
        #expect(pin.orientation == .down)
        #expect(pin.length == .zero)

        let supply = try symbol("power_KiCad6:+3V3", in: symbols)
        #expect(supply.isPower)
        #expect(supply.pins.first?.orientation == .up)
        #expect(supply.units.first?.graphics.count == 3)
    }

    @Test func kicad10PowerSymbol() throws {
        let ground = try symbol("power:GND")
        // `(power global)` from KiCad 9 on.
        #expect(ground.isPower)
        #expect(ground.referencePrefix == "#PWR")
        #expect(!ground.showPinNames)
        #expect(!ground.showPinNumbers)
        #expect(ground.pins.count == 1)
        guard case .polyline(let points) = try #require(ground.units.first?.graphics.first).shape else {
            Issue.record("expected the ground polyline")
            return
        }
        // The ground triangle is drawn below the connection point.
        #expect(points.allSatisfy { $0.y <= .zero })
        #expect(points.contains(.mm(0, -2.54)))
    }

    // MARK: Multi-unit symbols

    @Test func quadOpAmpSplitsIntoUnits() throws {
        let opAmp = try symbol("Amplifier_Operational:LM324")
        #expect(opAmp.derivedFrom == "Amplifier_Operational:LM2902")
        #expect(opAmp.defaultFootprint == nil)
        #expect(opAmp.units.map(\.number) == [1, 2, 3, 4, 5])
        #expect(opAmp.pins.count == 14)
        #expect(Set(opAmp.pins.map(\.number)) == Set((1...14).map(String.init)))

        let pinsPerUnit = opAmp.units.map { Set($0.pins.map(\.number)) }
        #expect(pinsPerUnit == [["1", "2", "3"], ["5", "6", "7"], ["8", "9", "10"], ["12", "13", "14"], ["4", "11"]])
        for unit in opAmp.units {
            #expect(unit.pins.allSatisfy { $0.unit == unit.number })
        }

        // Each amplifier is a triangle; the supply unit has pins only.
        let triangle = SymbolGraphic(
            shape: .polyline([.mm(-5.08, 5.08), .mm(5.08, 0), .mm(-5.08, -5.08), .mm(-5.08, 5.08)]),
            strokeWidth: .mm(0.254),
            fill: .background
        )
        #expect(opAmp.units[0..<4].allSatisfy { $0.graphics == [triangle] })
        #expect(opAmp.units[4].graphics.isEmpty)

        let first = opAmp.units[0]
        let output = try #require(first.pins.first { $0.number == "1" })
        #expect(output.name == "")
        #expect(output.electricalType == .output)
        #expect(output.position == .mm(7.62, 0))
        #expect(first.pins.first { $0.number == "2" }?.name == "-")
        #expect(first.pins.first { $0.number == "3" }?.name == "+")
        #expect(try pin(opAmp, "4").name == "V+")
        #expect(try pin(opAmp, "4").electricalType == .powerIn)
        #expect(try pin(opAmp, "11").name == "V-")
        #expect(try pin(opAmp, "11").unit == 5)
    }

    @Test func kicad6QuadOpAmpMatchesKiCad10() throws {
        let old = try symbol("Amplifier_Operational_KiCad6:LM324", in: library("Amplifier_Operational_KiCad6.kicad_sym"))
        let current = try symbol("Amplifier_Operational:LM324")
        #expect(old.units.count == 5)
        // KiCad 6 sorted some pins differently; compare by number.
        #expect(old.pins.sorted { $0.number < $1.number } == current.pins.sorted { $0.number < $1.number })
    }

    // MARK: Real parts

    @Test func passives() throws {
        let resistor = try symbol("Device:R")
        #expect(resistor.referencePrefix == "R")
        #expect(resistor.summary == "Resistor")
        #expect(resistor.defaultFootprint == nil)
        #expect(resistor.datasheet == nil)
        #expect(resistor.footprintFilters == ["R_*"])
        #expect(!resistor.showPinNumbers)
        #expect(resistor.pinNamesOffset == .zero)
        #expect(resistor.pins.map(\.number) == ["1", "2"])
        #expect(resistor.pins.allSatisfy { $0.electricalType == .passive && $0.name.isEmpty })
        #expect(try pin(resistor, "1").position == .mm(0, 3.81))
        #expect(try pin(resistor, "1").orientation == .down)
        #expect(try pin(resistor, "2").position == .mm(0, -3.81))
        #expect(try pin(resistor, "2").orientation == .up)
        #expect(resistor.units.first?.graphics.first?.shape == .rectangle(Rect(.mm(-1.016, -2.54), .mm(1.016, 2.54))))

        let capacitor = try symbol("Device:C")
        #expect(capacitor.referencePrefix == "C")
        #expect(capacitor.pins.count == 2)
        #expect(capacitor.footprintFilters == ["C_*"])

        let polarized = try symbol("Device:C_Polarized")
        #expect(polarized.summary == "Polarized capacitor")
        #expect(polarized.footprintFilters == ["CP_*"])

        let led = try symbol("Device:LED")
        #expect(led.referencePrefix == "D")
        #expect(!led.showPinNames)
        #expect(try pin(led, "1").name == "K")
        #expect(try pin(led, "2").name == "A")
        #expect(try pin(led, "1").position == .mm(-3.81, 0))
        #expect(try pin(led, "1").orientation == .right)
    }

    @Test func rp2040() throws {
        let mcu = try symbol("MCU_RaspberryPi:RP2040")
        #expect(mcu.defaultFootprint == "Package_DFN_QFN:QFN-56-1EP_7x7mm_P0.4mm_EP3.2x3.2mm")
        #expect(mcu.datasheet == "https://datasheets.raspberrypi.com/rp2040/rp2040-datasheet.pdf")
        // 56 package pins plus the exposed pad, which is GND.
        #expect(mcu.pins.count == 57)
        #expect(mcu.pinMap().count == 57)
        #expect(try pin(mcu, "57").name == "GND")
        #expect(try pin(mcu, "57").electricalType == .powerIn)
        #expect(try pin(mcu, "2").name == "GPIO0")
        #expect(try pin(mcu, "2").electricalType == .bidirectional)
        #expect(try pin(mcu, "38").name == "GPIO26/ADC0")
        #expect(try pin(mcu, "20").name == "XIN")
        #expect(try pin(mcu, "21").electricalType == .output)
        #expect(try pin(mcu, "45").name == "VREG_VOUT")
        #expect(try pin(mcu, "45").electricalType == .powerOut)
        #expect(try pin(mcu, "56").name == "~{QSPI_SS}")
        #expect(mcu.pins.filter { $0.name.hasPrefix("GPIO") }.count == 30)

        // Extra supply pins are hidden and stacked on the visible one.
        let iovdd = mcu.pins.filter { $0.name == "IOVDD" }
        #expect(iovdd.count == 6)
        #expect(iovdd.filter { !$0.hidden }.map(\.number) == ["1"])
        #expect(Set(iovdd.map(\.position)).count == 1)
        #expect(iovdd.filter(\.hidden).allSatisfy { $0.electricalType == .passive })
        // The KiCad library doesn't list the RP2040's pin functions.
        #expect(mcu.pins.allSatisfy { $0.alternates.isEmpty })
    }

    @Test func esp32S3AlternatesAndText() throws {
        let module = try symbol("RF_Module:ESP32-S3-WROOM-1")
        #expect(module.defaultFootprint == "RF_Module:ESP32-S3-WROOM-1")
        #expect(module.pins.count == 41)
        let dMinus = try pin(module, "13")
        #expect(dMinus.name == "USB_D-")
        #expect(dMinus.alternates == [SymbolPin.Alternate(name: "IO19", electricalType: .bidirectional, shape: .line)])
        #expect(try pin(module, "14").alternates.map(\.name) == ["IO20"])
        #expect(module.pins.filter { !$0.alternates.isEmpty }.count == 2)

        // Text angles are in tenths of a degree: 900 is a quarter turn.
        let texts = module.units.flatMap(\.graphics).compactMap { graphic -> (String, Angle)? in
            if case .text(let text, _, let rotation, _) = graphic.shape { (text, rotation) } else { nil }
        }
        #expect(texts.count == 1)
        #expect(texts.first?.0 == "PSRAM")
        #expect(texts.first?.1 == .degrees(90))
    }

    @Test func esp32C3Module() throws {
        let module = try symbol("RF_Module:ESP32-C3-WROOM-02")
        #expect(module.defaultFootprint == "RF_Module:ESP32-C3-WROOM-02")
        #expect(module.pins.count == 19)
        #expect(try pin(module, "1").name == "3V3")
        #expect(try pin(module, "1").electricalType == .powerIn)
        #expect(try pin(module, "2").name == "EN")
        #expect(try pin(module, "2").electricalType == .input)
        #expect(try pin(module, "11").name == "IO20/RXD")
        #expect(try pin(module, "12").name == "IO21/TXD")
        #expect(try pin(module, "18").name == "IO0")
        #expect(try pin(module, "9").name == "GND")
        // The exposed pad is a hidden GND stacked on pin 9.
        let pad = try pin(module, "19")
        #expect(pad.name == "GND")
        #expect(pad.hidden)
        #expect(try pad.position == pin(module, "9").position)
    }

    @Test func bme280() throws {
        let sensor = try symbol("Sensor:BME280")
        #expect(sensor.defaultFootprint == "Package_LGA:Bosch_LGA-8_2.5x2.5mm_P0.65mm_ClockwisePinNumbering")
        #expect(sensor.pins.map(\.name) == ["GND", "CSB", "SDI", "SCK", "SDO", "VDDIO", "GND", "VDD"])
        #expect(sensor.pins.map(\.electricalType) == [.powerIn, .input, .bidirectional, .input, .bidirectional, .powerIn, .powerIn, .powerIn])
    }

    @Test func usbCReceptacle() throws {
        let connector = try symbol("Connector:USB_C_Receptacle_USB2.0_16P")
        #expect(connector.referencePrefix == "J")
        #expect(connector.defaultFootprint == nil)
        #expect(connector.footprintFilters == ["USB*C*Receptacle*"])
        // 16 contacts plus the shield.
        #expect(connector.pins.count == 17)
        #expect(try pin(connector, "A6").name == "D+")
        #expect(try pin(connector, "B6").name == "D+")
        #expect(try pin(connector, "A7").name == "D-")
        #expect(try pin(connector, "A5").name == "CC1")
        #expect(try pin(connector, "B5").name == "CC2")
        #expect(try pin(connector, "A5").electricalType == .bidirectional)
        #expect(try pin(connector, "SH").name == "SHIELD")
        let vbus = connector.pins.filter { $0.name == "VBUS" }
        #expect(vbus.map(\.number) == ["A4", "A9", "B4", "B9"])
        #expect(vbus.filter { !$0.hidden }.map(\.number) == ["A4"])

        // The plug outline is drawn with arcs and circles.
        let graphics = try #require(connector.units.first).graphics
        #expect(graphics.count == 27)
        #expect(graphics.filter(\.shape.isArc).count == 6)
        #expect(graphics.filter(\.shape.isCircle).count == 2)
        // The arc over the top of the plug runs clockwise from left to right.
        let arc = try #require(graphics.first { $0.shape.isArc })
        guard case .arc(let center, let from, let to, let clockwise) = arc.shape else { return }
        #expect(from == .mm(-7.62, 3.81))
        #expect(to == .mm(-6.35, 3.81))
        #expect(clockwise)
        #expect(center.x == .mm(-6.985))
        #expect(center.y < .mm(3.81))
    }

    @Test func ch340c() throws {
        let bridge = try symbol("Interface_USB:CH340C")
        #expect(bridge.defaultFootprint == "Package_SO:SOIC-16_3.9x9.9mm_P1.27mm")
        #expect(bridge.pins.count == 16)
        let expected: [(String, String, SymbolPin.ElectricalType)] = [
            ("1", "GND", .powerIn), ("2", "TXD", .output), ("3", "RXD", .input), ("4", "V3", .powerOut),
            ("5", "UD+", .bidirectional), ("6", "UD-", .bidirectional), ("16", "VCC", .powerIn),
        ]
        for (number, name, type) in expected {
            #expect(try pin(bridge, number).name == name)
            #expect(try pin(bridge, number).electricalType == type)
        }
        #expect(try pin(bridge, "7").electricalType == .noConnect)
        #expect(try pin(bridge, "7").hidden)
    }

    @Test func tmc2208() throws {
        let driver = try symbol("Driver_Motor:TMC2208-LA")
        #expect(driver.defaultFootprint == "Package_DFN_QFN:QFN-28-1EP_5x5mm_P0.5mm_EP3.1x3.1mm_ThermalVias")
        #expect(driver.pins.count == 29)
        #expect(try pin(driver, "2").name == "~{EN}")
        #expect(try pin(driver, "8").name == "5VOUT")
        #expect(try pin(driver, "8").electricalType == .powerOut)
        #expect(try pin(driver, "16").name == "STEP")
        #expect(try pin(driver, "19").name == "DIR")
        #expect(try pin(driver, "22").name == "VS")
        #expect(try pin(driver, "22").electricalType == .powerIn)
        #expect(try pin(driver, "14").name == "~{PD}/UART")
        #expect(try pin(driver, "14").electricalType == .bidirectional)
        #expect(driver.pins.filter { $0.electricalType == .noConnect }.map(\.number) == ["7", "20", "25"])
    }

    @Test func ws2812b() throws {
        let led = try symbol("LED:WS2812B")
        #expect(led.referencePrefix == "D")
        #expect(led.defaultFootprint == "LED_SMD:LED_WS2812B_PLCC4_5.0x5.0mm_P3.2mm")
        #expect(led.pins.map(\.name) == ["VDD", "DOUT", "VSS", "DIN"])
        #expect(led.pins.map(\.electricalType) == [.powerIn, .output, .powerIn, .input])
        // The label is in body style 0, which every body style shares.
        let label = try #require(led.units.first?.graphics.first { if case .text = $0.shape { true } else { false } })
        #expect(label.shape == .text("RGB", position: .mm(2.286, -4.191), rotation: .zero, size: .mm(0.762)))
    }

    // MARK: Format details

    @Test func sharedUnitIsCopiedIntoEveryUnit() throws {
        let symbols = try inline("""
        (symbol "Dual" (property "Reference" "U" (at 0 0 0))
          (symbol "Dual_0_1" (rectangle (start -1 -1) (end 1 1) (stroke (width 0.1)) (fill (type outline))))
          (symbol "Dual_0_1"
            (pin power_in line (at 0 5 270) (length 2) (name "VCC") (number "8")))
          (symbol "Dual_1_1" (unit_name "A")
            (pin input line (at -5 0 0) (length 2) (name "IN") (number "1")))
          (symbol "Dual_1_2"
            (pin input inverted (at -5 0 0) (length 2) (name "IN") (number "1")))
          (symbol "Dual_2_1"
            (pin input line (at -5 0 0) (length 2) (name "IN") (number "2")))
        )
        """)
        let dual = try #require(symbols.first)
        #expect(dual.units.map(\.number) == [1, 2])
        #expect(dual.units.map(\.name) == ["A", nil])
        // The shared rectangle and VCC pin appear in both units…
        for unit in dual.units {
            #expect(unit.graphics.count == 1)
            #expect(unit.graphics.first?.fill == .outline)
            #expect(unit.pins.map(\.number).sorted() == [unit.number == 1 ? "1" : "2", "8"])
        }
        // …but only once in the part's pin list. The De Morgan style is dropped.
        #expect(dual.pins.map(\.number) == ["1", "2", "8"])
        #expect(try pin(dual, "8").unit == 0)
        #expect(try pin(dual, "1").shape == .line)
        #expect(try pin(dual, "8").orientation == .down)
    }

    @Test func pinDetails() throws {
        let symbols = try inline("""
        (symbol "Part" (pin_names (offset 0.762) hide) (pin_numbers hide)
          (property "Reference" "IC" (at 0 0 0))
          (property "Datasheet" "~" (at 0 0 0))
          (property "Footprint" "" (at 0 0 0))
          (symbol "Part_1_1"
            (pin bidirectional clock (at 1 2 180) (length 2.54) hide
              (name "~" (effects (font (size 1.27 1.27))))
              (number "A1" (effects (font (size 1.27 1.27))))
              (alternate "SDA" open_collector inverted)
              (alternate "TX" output line))
            (pin made_up_type edge_clock_high (at 0 0 -90) (length 1) (hide no) (name "~{CS}") (number "2"))
            (pin tri_state non_logic (at 0 0 45) (length 1) (name "X") (number "3"))
          )
        )
        """)
        let part = try #require(symbols.first)
        #expect(part.referencePrefix == "IC")
        #expect(part.datasheet == nil)
        #expect(part.defaultFootprint == nil)
        #expect(part.pinNamesOffset == .mm(0.762))
        #expect(!part.showPinNames)
        #expect(!part.showPinNumbers)

        let first = try pin(part, "A1")
        #expect(first.name == "")
        #expect(first.hidden)
        #expect(first.shape == .clock)
        #expect(first.position == .mm(1, 2))
        #expect(first.orientation == .left)
        #expect(first.bodyEnd == .mm(-1.54, 2))
        #expect(first.alternates == [
            SymbolPin.Alternate(name: "SDA", electricalType: .openCollector, shape: .inverted),
            SymbolPin.Alternate(name: "TX", electricalType: .output, shape: .line),
        ])

        let second = try pin(part, "2")
        #expect(second.name == "~{CS}")
        #expect(!second.hidden)
        #expect(second.electricalType == .unspecified)
        #expect(second.shape == .fallingEdgeClock)
        #expect(second.orientation == .down)

        let third = try pin(part, "3")
        #expect(third.electricalType == .tristate)
        #expect(third.shape == .nonLogic)
        #expect(third.orientation == .up)
    }

    @Test func graphicsDetails() throws {
        let symbols = try inline("""
        (symbol "Shapes"
          (symbol "Shapes_1_1"
            (circle (center 1 2) (radius 3) (stroke (width 0.2)) (fill (type background)))
            (arc (start 1 0) (mid 0 1) (end -1 0) (stroke (width 0)) (fill (type none)))
            (bezier (pts (xy 0 0) (xy 0 1) (xy 1 1) (xy 1 0)) (fill (type color) (color 1 2 3 1)))
            (polyline (pts (xy 0 0) (xy 1 1)))
            (text "Hi" (at 1 1 0))
            (text_box "ignored" (at 0 0 0) (size 1 1))
          )
        )
        """)
        let graphics = try #require(symbols.first?.units.first).graphics
        #expect(graphics.count == 5)
        #expect(graphics[0] == SymbolGraphic(shape: .circle(center: .mm(1, 2), radius: .mm(3)), strokeWidth: .mm(0.2), fill: .background))
        // Over the top from right to left: counter-clockwise, Y up.
        #expect(graphics[1].shape == .arc(center: .zero, from: .mm(1, 0), to: .mm(-1, 0), clockwise: false))
        guard case .polyline(let curve) = graphics[2].shape else {
            Issue.record("expected the Bézier as a polyline")
            return
        }
        #expect(curve.first == .zero)
        #expect(curve.last == .mm(1, 0))
        #expect(curve.count == 17)
        #expect(curve[8] == .mm(0.5, 0.75))
        #expect(graphics[2].fill == .background)
        #expect(graphics[3] == SymbolGraphic(shape: .polyline([.zero, .mm(1, 1)])))
        // Text without a font size gets KiCad's default.
        #expect(graphics[4].shape == .text("Hi", position: .mm(1, 1), rotation: .zero, size: .mm(1.27)))
    }

    @Test func deepInheritanceAndOverrides() throws {
        let symbols = try inline("""
        (symbol "Base" (power) (property "Reference" "U" (at 0 0 0)) (property "Description" "base" (at 0 0 0))
          (property "ki_keywords" "a b" (at 0 0 0))
          (symbol "Base_1_1" (pin passive line (at 0 0 0) (length 1) (name "P") (number "1"))))
        (symbol "Middle" (extends "Base") (property "Description" "middle" (at 0 0 0)))
        (symbol "Leaf" (extends "Middle") (property "Footprint" "Lib:FP" (at 0 0 0)))
        """)
        let leaf = try symbol("Lib:Leaf", in: symbols)
        #expect(leaf.derivedFrom == "Lib:Middle")
        #expect(leaf.summary == "middle")
        #expect(leaf.keywords == ["a", "b"])
        #expect(leaf.defaultFootprint == "Lib:FP")
        #expect(leaf.isPower)
        #expect(leaf.pins.map(\.name) == ["P"])
        #expect(try symbol("Lib:Middle", in: symbols).defaultFootprint == nil)
    }

    @Test func malformedLibraries() throws {
        #expect(throws: KiCadImportError.self) {
            try KiCadSymbolImporter.symbols(from: "(footprint \"R\")", library: "Lib")
        }
        #expect(throws: SExpressionParseError.self) {
            try KiCadSymbolImporter.symbols(from: "(kicad_symbol_lib (symbol \"R\"", library: "Lib")
        }
        // A cycle of `extends`.
        #expect(throws: KiCadImportError.self) {
            try inline("(symbol \"A\" (extends \"B\")) (symbol \"B\" (extends \"A\"))")
        }
        // A unit whose name doesn't end in _unit_style.
        #expect(throws: KiCadImportError.self) {
            try inline("(symbol \"A\" (symbol \"A_body\"))")
        }
        // A pin without a position.
        #expect(throws: KiCadImportError.self) {
            try inline("(symbol \"A\" (symbol \"A_1_1\" (pin input line (number \"1\"))))")
        }
        #expect(throws: KiCadImportError.self) {
            try KiCadSymbolImporter.symbols(contentsOf: URL(filePath: "/nonexistent/Lib.kicad_sym"))
        }
    }

    @Test func emptyLibrary() throws {
        #expect(try inline("").isEmpty)
        // A symbol with nothing drawn still has one unit.
        let symbols = try inline("(symbol \"Empty\")")
        #expect(symbols.first?.units == [SymbolUnit(number: 1)])
        #expect(symbols.first?.referencePrefix == "U")
    }

    /// KiCad 10 stacks pins: one drawn pin numbered "[1,15,38,39]" for
    /// several pads (e.g. an ESP32-WROOM-32E's grounds).
    @Test func stackedPinsBecomeOnePinPerPad() throws {
        let symbols = try inline("""
            (symbol "M" (symbol "M_1_1"
              (pin power_in line (at 0 -10 90) (length 2.54) (name "GND") (number "[1,15,38-39]"))
              (pin input line (at -10 0 0) (length 2.54) (name "EN") (number "3"))))
            """)
        let pins = try #require(symbols.first?.units.first?.pins)
        #expect(pins.map(\.number) == ["1", "15", "38", "39", "3"])
        #expect(pins.filter { $0.name == "GND" }.count == 4)
        #expect(pins.map(\.hidden) == [false, true, true, true, false])
        #expect(Set(pins.prefix(4).map(\.position)).count == 1)
    }

    @Test func unitNames() {
        #expect(KiCadSymbolImporter.unitAndBodyStyle("USB_C_Receptacle_USB2.0_16P_0_1")! == (0, 1))
        #expect(KiCadSymbolImporter.unitAndBodyStyle("LM2902_5_1")! == (5, 1))
        #expect(KiCadSymbolImporter.unitAndBodyStyle("R") == nil)
        #expect(KiCadSymbolImporter.unitAndBodyStyle("R_1") == nil)
        #expect(KiCadSymbolImporter.unitAndBodyStyle("R_-1_1") == nil)
    }
}
