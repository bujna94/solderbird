import Foundation
import PCBCore
import Testing
import PCBLibrary

/// Checks the bundled library that `Tools/libpipeline` generates, in particular
/// the module footprints that are composed rather than imported, and that
/// every symbol can be wired by pin number onto its footprint.
@Suite struct BuiltInLibraryTests {
    let library = PartLibrary.builtIn

    private func part(_ id: String) throws -> LibraryPart {
        try #require(library.part(id: id), "missing part \(id)")
    }

    private func pad(_ footprint: Footprint, _ number: String) throws -> Pad {
        try #require(footprint.pads.first { $0.number == number }, "missing pad \(number)")
    }

    private func isClose(_ a: Length, _ b: Double, within tolerance: Double = 0.001) -> Bool {
        abs(a.millimeters - b) <= tolerance
    }

    /// Pad number → pin name from the part's symbol.
    private func pinNames(_ part: LibraryPart) -> [String: String] {
        part.pinMap().mapValues(\.name)
    }

    @Test func libraryLoads() {
        #expect(library.parts.count >= 85)
        let modules = Set(library.parts.filter { $0.category == .modules }.map(\.id))
        for id in ["rpi-cm5", "rpi-cm4", "stepstick", "rpi-pico", "arduino-nano", "esp32-c3-devkitm-1"] {
            #expect(modules.contains(id), "\(id) should be a module")
        }
    }

    @Test func everyModelMeshExistsAndDecodes() throws {
        for part in library.parts {
            guard let model = part.footprint.model else { continue }
            let mesh = try #require(library.mesh(named: model.name), "\(part.id): mesh \(model.name) missing or invalid")
            let bounds = try #require(mesh.bounds, "\(part.id): empty mesh")
            #expect(bounds.max.z > bounds.min.z, "\(part.id): flat mesh")
            #expect(part.footprint.height > .zero, "\(part.id): no height recorded")
        }
    }

    @Test(arguments: [("rpi-cm5", 4.94), ("rpi-cm4", 5.078)])
    func computeModule(id: String, mountedHeight: Double) throws {
        let footprint = try part(id).footprint
        let signalPads = footprint.pads.filter { !$0.number.isEmpty }
        let holes = footprint.pads.filter { $0.kind == .mechanical }
        #expect(signalPads.count == 200)
        #expect(Set(signalPads.map(\.number)) == Set((1...200).map(String.init)))
        #expect(signalPads.allSatisfy { $0.kind == .smd && $0.side == .top })

        // Datasheet figure 4, top view: J1 (1–100) 3 mm inside the top edge,
        // J2 (101–200) 3 mm inside the bottom edge, so 34 mm apart; pin 1 and
        // 101 at the right-hand end, odd pins of J1 on the outer row.
        let pin1 = try pad(footprint, "1"), pin2 = try pad(footprint, "2"), pin3 = try pad(footprint, "3")
        let pin99 = try pad(footprint, "99"), pin101 = try pad(footprint, "101"), pin102 = try pad(footprint, "102")
        #expect(isClose(pin1.position.x, 7.3) && isClose(pin1.position.y, 18.54))
        #expect(isClose(pin2.position.x, 7.3) && isClose(pin2.position.y, 15.46))
        #expect(isClose(pin1.position.x - pin3.position.x, 0.4))
        #expect(isClose(pin1.position.x - pin99.position.x, 19.6))
        #expect(isClose(pin101.position.x, 7.3) && isClose(pin101.position.y, -15.46))
        #expect(isClose(pin102.position.y, -18.54))
        let j1 = (pin1.position.y + pin2.position.y) / 2
        let j2 = (pin101.position.y + pin102.position.y) / 2
        #expect(isClose(j1 - j2, 34))
        #expect(isClose(pin1.size.width, 0.2) && isClose(pin1.size.height, 0.7))

        // Four M2.5 holes inset 3.5 mm: 48 × 33 mm apart.
        #expect(holes.count == 4)
        let holeXs = Set(holes.map { $0.position.x.millimeters }), holeYs = Set(holes.map { $0.position.y.millimeters })
        #expect(holeXs == [-24, 24] && holeYs == [-16.5, 16.5])
        #expect(holes.allSatisfy { isClose($0.drill?.size.width ?? .zero, 2.7) })

        let courtyard = try #require(footprint.courtyard).bounds
        #expect(isClose(courtyard.width, 56, within: 0.01) && isClose(courtyard.height, 41, within: 0.01))
        #expect(isClose(footprint.height, mountedHeight, within: 0.01))

        let symbol = try #require(try part(id).symbol)
        let pins = symbol.pinMap()
        #expect(symbol.pins.count == 200 && pins.count == 200)
        // Datasheet pinout: J1 starts GND, GND; the module's own 3.3 V rail is
        // an output a carrier may draw from, its 5 V an input.
        #expect(pins["1"]?.name == "GND" && pins["2"]?.name == "GND" && pins["78"]?.name == "GPIO_VREF")
        #expect(pins["1"]?.electricalType == .powerIn && pins["78"]?.electricalType == .powerIn)
        #expect(pins["77"]?.electricalType == .powerIn && pins["84"]?.electricalType == .powerOut)
        #expect(symbol.pins.count(where: { $0.name == "GND" }) == 51)
        // J1 down the left, J2 down the right.
        #expect(pins["1"]?.orientation == .right && pins["100"]?.orientation == .right)
        #expect(pins["101"]?.orientation == .left && pins["200"]?.orientation == .left)
    }

    @Test func stepStick() throws {
        let part = try part("stepstick")
        let footprint = part.footprint
        #expect(footprint.pads.count == 16)
        #expect(footprint.pads.allSatisfy { $0.kind == .throughHole })
        // Pololu's top view: 1–8 down the left, 9–16 down the right, rows
        // 12.7 mm (0.5 in) apart, 2.54 mm pitch.
        for row in 0..<8 {
            let left = try pad(footprint, String(1 + row)), right = try pad(footprint, String(9 + row))
            #expect(isClose(right.position.x - left.position.x, 12.7))
            #expect(left.position.y == right.position.y)
            #expect(isClose(left.position.y, 8.89 - 2.54 * Double(row)))
        }
        #expect(footprint.pads.filter { $0.shape == .rectangle }.map(\.number) == ["1"])
        let courtyard = try #require(footprint.courtyard).bounds
        #expect(isClose(courtyard.width, 15.24 + 1, within: 0.01) && isClose(courtyard.height, 20.32 + 1, within: 0.01))
        // Tall enough that the 3D check keeps parts out from under the heatsink.
        #expect(footprint.height > .mm(15))

        let names = pinNames(part)
        #expect(names.count == 16)
        #expect(names["1"] == "EN" && names["7"] == "STEP" && names["8"] == "DIR")
        #expect(names["9"] == "VMOT" && names["15"] == "VDD" && names["16"] == "GND")
        let pins = part.pinMap()
        #expect(pins["1"]?.electricalType == .input && pins["7"]?.electricalType == .input)
        #expect(pins["9"]?.electricalType == .powerIn && pins["13"]?.electricalType == .output)
        // Laid out like the board: 1–8 on the left, top to bottom, on the 2.54 mm grid.
        for number in 1...8 {
            let left = try #require(pins[String(number)]), right = try #require(pins[String(number + 8)])
            #expect(left.orientation == .right && right.orientation == .left)
            #expect(left.position.y == right.position.y)
            #expect(isClose(left.position.y - (pins["1"]?.position.y ?? .zero), -2.54 * Double(number - 1)))
        }
    }

    @Test func plainModules() throws {
        let pico = try part("rpi-pico").footprint
        #expect(pico.pads.count == 40)
        // The footprint lists several hidden model variants; the visible one is used.
        #expect(pico.model?.name == "RaspberryPi_Pico_H")
        #expect(try part("arduino-nano").footprint.pads.count == 30)
        #expect(try part("esp32-c3-devkitm-1").footprint.pads.count == 30)
    }

    // MARK: - Symbols

    @Test func symbolPinsMatchFootprintPads() {
        let withSymbols = library.parts.filter { $0.symbol != nil }
        #expect(withSymbols.count >= 45)
        for part in withSymbols {
            let pads = Set(part.footprint.pads.map(\.number))
            let missing = part.symbol!.pins.filter { !$0.hidden && !pads.contains($0.number) }.map(\.number)
            #expect(missing.isEmpty, "\(part.id): pins \(missing) have no pad on \(part.footprint.id)")
        }
    }

    @Test func noPinNameKeywords() {
        for part in library.parts {
            #expect(!part.keywords.contains { $0.hasPrefix("pin:") }, "\(part.id) still carries pin keywords")
        }
    }

    @Test func genericPackagesHaveNoSymbol() throws {
        // A bare package could hold any of several parts with different pinouts.
        for id in ["sot-23", "sot-23-5", "sot-23-6", "sot-223", "to-252", "soic-8", "soic-16", "tssop-20", "qfn-32", "d-sma", "d-smb"] {
            #expect(try part(id).symbol == nil, "\(id) shouldn't have a symbol")
        }
    }

    @Test func regulators() throws {
        let ams1117 = try part("ams1117-3.3")
        #expect(ams1117.symbol?.id == "Regulator_Linear:AMS1117-3.3")
        #expect(ams1117.footprint.id == "Package_TO_SOT_SMD:SOT-223-3_TabPin2")
        let pins = ams1117.pinMap()
        #expect(pins["1"]?.name == "GND" && pins["2"]?.name == "VO" && pins["3"]?.name == "VI")
        #expect(pins["2"]?.electricalType == .powerOut && pins["3"]?.electricalType == .powerIn)
        // The tab is pad 2 as well, so VO reaches both.
        #expect(ams1117.footprint.pads.filter { $0.number == "2" }.count == 2)

        let ap2112 = try part("ap2112k-3.3").pinMap()
        #expect(ap2112["1"]?.name == "VIN" && ap2112["3"]?.name == "EN" && ap2112["5"]?.name == "VOUT")

        // KiCad's subscript markup ("V_{DD}") is replaced by plain names.
        let charger = try part("mcp73831").pinMap()
        #expect(charger["3"]?.name == "VBAT" && charger["4"]?.name == "VDD" && charger["5"]?.name == "PROG")
    }

    @Test func diodePolarity() throws {
        // KiCad's convention, which both footprints and symbols follow: pad 1 is the cathode.
        for id in ["led-0603", "led-0805", "led-5mm", "d-sod123", "ss34", "smaj5.0a"] {
            let pins = try part(id).pinMap()
            #expect(pins["1"]?.name == "K" && pins["2"]?.name == "A", "\(id)")
        }
    }

    @Test func connectorsAndModules() throws {
        let usbC = try part("usb-c-16p").pinMap()
        #expect(usbC["A6"]?.name == "D+" && usbC["A7"]?.name == "D-" && usbC["A5"]?.name == "CC1" && usbC["SH"]?.name == "SHIELD")
        #expect(try part("header-2x20").symbol?.pins.count == 40)
        #expect(try part("rpi-pico").pinMap()["39"]?.name == "VSYS")
        #expect(try part("tmc2209").pinMap()["16"]?.name == "STEP")
        // The DRV8825 carrier's pins, in Pololu's numbering around the board.
        let drv = try part("drv8825-pololu").pinMap()
        #expect(drv["8"]?.name == "VMOT" && drv["15"]?.name == "STEP" && drv["16"]?.name == "DIR")
    }
}
