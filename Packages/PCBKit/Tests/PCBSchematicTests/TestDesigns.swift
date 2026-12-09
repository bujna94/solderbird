import Foundation
import PCBCore
import PCBLibrary
import Testing

/// Real KiCad symbols from `Fixtures`, by library-qualified name.
enum Fixtures {
    static func symbol(_ id: String) throws -> Symbol {
        let library = id.prefix { $0 != ":" }
        let folder = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil)).appending(path: "\(library).kicad_symdir")
        let symbols = try KiCadSymbolImporter.symbols(contentsOf: folder)
        return try #require(symbols.first { $0.id == id }, "no symbol \(id)")
    }
}

/// Builds designs in code: parts from fixture symbols with a matching
/// footprint (one pad per pin number), and named nets.
struct DesignBuilder {
    var design = Design()

    @discardableResult
    mutating func add(_ reference: String, _ symbol: Symbol, value: String? = nil, at position: Point = .zero, reason: String? = nil) -> ID<Part> {
        design.symbols[symbol.id] = symbol
        let footprintID = "Test:\(symbol.name)"
        if design.footprints[footprintID] == nil {
            var numbers: [String] = []
            for pin in symbol.pins where !numbers.contains(pin.number) {
                numbers.append(pin.number)
            }
            let pads = numbers.enumerated().map { index, number in
                Pad(number: number, kind: .smd, shape: .rectangle, position: .mm(Double(index) * 1.27, 0), size: .mm(0.6, 1.0))
            }
            design.footprints[footprintID] = Footprint(id: footprintID, pads: pads)
        }
        let part = Part(
            reference: reference,
            library: LibraryReference(footprint: footprintID, symbol: symbol.id),
            value: value,
            placement: Placement(position: position),
            reason: reason
        )
        design.parts.append(part)
        return part.id
    }

    mutating func connect(_ name: String, _ netClass: NetClass = .signal, _ pins: [(ID<Part>, String)]) {
        design.nets.append(Net(name: name, netClass: netClass, pins: pins.map { PinReference(part: $0.0, pad: $0.1) }))
    }

    func id(_ reference: String) -> ID<Part> {
        design.parts.first { $0.reference == reference }!.id
    }
}

enum TestDesigns {
    /// An AMS1117 with input and output capacitors.
    static func regulator() throws -> Design {
        var b = DesignBuilder()
        let ldo = try Fixtures.symbol("Regulator_Linear:AMS1117-3.3")
        let cap = try Fixtures.symbol("Device:C")
        let u1 = b.add("U1", ldo, at: .mm(20, 20))
        let c1 = b.add("C1", cap, value: "10uF", at: .mm(15, 20))
        let c2 = b.add("C2", cap, value: "10uF", at: .mm(25, 20))
        b.connect("+5V", .power, [(u1, "3"), (c1, "1")])
        b.connect("+3V3", .power, [(u1, "2"), (c2, "1")])
        b.connect("GND", .ground, [(u1, "1"), (c1, "2"), (c2, "2")])
        return b.design
    }

    /// A USB-C receptacle with its CC pull-down resistors.
    static func usbC() throws -> Design {
        var b = DesignBuilder()
        let usb = try Fixtures.symbol("Connector:USB_C_Receptacle_USB2.0_16P")
        let r = try Fixtures.symbol("Device:R")
        let j1 = b.add("J1", usb, value: "USB-C", at: .mm(10, 10))
        let r1 = b.add("R1", r, value: "5.1k", at: .mm(15, 12))
        let r2 = b.add("R2", r, value: "5.1k", at: .mm(15, 8))
        b.connect("VBUS", .power, [(j1, "A4"), (j1, "A9"), (j1, "B4"), (j1, "B9")])
        b.connect("GND", .ground, [(j1, "A1"), (j1, "A12"), (j1, "B1"), (j1, "B12"), (j1, "SH"), (r1, "2"), (r2, "2")])
        b.connect("CC1", .signal, [(j1, "A5"), (r1, "1")])
        b.connect("CC2", .signal, [(j1, "B5"), (r2, "1")])
        b.connect("USB_DP", .signal, [(j1, "A6"), (j1, "B6")])
        b.connect("USB_DN", .signal, [(j1, "A7"), (j1, "B7")])
        return b.design
    }

    /// An ESP32-S3 board: USB-C power through an LDO, decoupling, EN RC,
    /// BOOT button, I²C pull-ups to a sensor header, a status LED and a
    /// power LED.
    static func esp32() throws -> Design {
        var b = DesignBuilder()
        let ldo = try Fixtures.symbol("Regulator_Linear:AMS1117-3.3")
        let esp = try Fixtures.symbol("RF_Module:ESP32-S3-WROOM-1")
        let usb = try Fixtures.symbol("Connector:USB_C_Receptacle_USB2.0_16P")
        let header = try Fixtures.symbol("Connector_Generic:Conn_01x04")
        let r = try Fixtures.symbol("Device:R")
        let c = try Fixtures.symbol("Device:C")
        let led = try Fixtures.symbol("Device:LED")
        let button = try Fixtures.symbol("Switch:SW_Push")

        let j1 = b.add("J1", usb, value: "USB-C", at: .mm(5, 50))
        let r4 = b.add("R4", r, value: "5.1k", at: .mm(9, 55))
        let r5 = b.add("R5", r, value: "5.1k", at: .mm(9, 45))
        let u1 = b.add("U1", ldo, at: .mm(20, 30))
        let c1 = b.add("C1", c, value: "10uF", at: .mm(16, 30))
        let c2 = b.add("C2", c, value: "10uF", at: .mm(24, 30))
        let u2 = b.add("U2", esp, at: .mm(50, 40))
        let c3 = b.add("C3", c, value: "10uF", at: .mm(55, 48))
        let c4 = b.add("C4", c, value: "100nF", at: .mm(52, 48), reason: "Decoupling for U2")
        let r1 = b.add("R1", r, value: "10k", at: .mm(42, 45))
        let c5 = b.add("C5", c, value: "1uF", at: .mm(42, 42))
        let sw1 = b.add("SW1", button, value: "BOOT", at: .mm(40, 35))
        let r2 = b.add("R2", r, value: "4.7k", at: .mm(62, 32))
        let r3 = b.add("R3", r, value: "4.7k", at: .mm(62, 30))
        let j2 = b.add("J2", header, value: "I2C sensor", at: .mm(72, 30))
        let r6 = b.add("R6", r, value: "1k", at: .mm(60, 50))
        let d1 = b.add("D1", led, value: "Status", at: .mm(62, 52))
        let r7 = b.add("R7", r, value: "1k", at: .mm(30, 12))
        let d2 = b.add("D2", led, value: "Power", at: .mm(32, 12))

        b.connect("VBUS", .power, [(j1, "A4"), (j1, "A9"), (j1, "B4"), (j1, "B9"), (u1, "3"), (c1, "1")])
        b.connect("+3V3", .power, [(u1, "2"), (c2, "1"), (u2, "2"), (c3, "1"), (c4, "1"), (r1, "1"), (r2, "1"), (r3, "1"), (j2, "1"), (r7, "1")])
        b.connect("GND", .ground, [
            (j1, "A1"), (j1, "A12"), (j1, "B1"), (j1, "B12"), (j1, "SH"), (r4, "2"), (r5, "2"),
            (u1, "1"), (c1, "2"), (c2, "2"), (u2, "1"), (u2, "40"), (u2, "41"), (c3, "2"), (c4, "2"),
            (c5, "2"), (sw1, "2"), (j2, "2"), (d1, "1"), (d2, "1"),
        ])
        b.connect("CC1", .signal, [(j1, "A5"), (r4, "1")])
        b.connect("CC2", .signal, [(j1, "B5"), (r5, "1")])
        b.connect("USB_DP", .signal, [(j1, "A6"), (j1, "B6"), (u2, "14")])
        b.connect("USB_DN", .signal, [(j1, "A7"), (j1, "B7"), (u2, "13")])
        b.connect("EN", .signal, [(u2, "3"), (r1, "2"), (c5, "1")])
        b.connect("BOOT", .signal, [(u2, "27"), (sw1, "1")])
        b.connect("I2C_SDA", .signal, [(u2, "12"), (r2, "2"), (j2, "4")])
        b.connect("I2C_SCL", .signal, [(u2, "17"), (r3, "2"), (j2, "3")])
        b.connect("LED_STATUS", .signal, [(u2, "4"), (r6, "1")])
        b.connect("LED_STATUS_A", .signal, [(r6, "2"), (d1, "2")])
        b.connect("PWR_LED_A", .signal, [(r7, "2"), (d2, "2")])
        return b.design
    }

    /// Two amplifiers of a quad op-amp, with feedback resistors.
    static func opAmp() throws -> Design {
        var b = DesignBuilder()
        let amp = try Fixtures.symbol("Amplifier_Operational:LM324")
        let r = try Fixtures.symbol("Device:R")
        let header = try Fixtures.symbol("Connector_Generic:Conn_01x04")
        let u1 = b.add("U1", amp, at: .mm(30, 30))
        let ra = b.add("R1", r, value: "10k", at: .mm(25, 30))
        let rb = b.add("R2", r, value: "100k", at: .mm(35, 30))
        let rc = b.add("R3", r, value: "10k", at: .mm(25, 25))
        let rd = b.add("R4", r, value: "100k", at: .mm(35, 25))
        let j1 = b.add("J1", header, value: "Signals", at: .mm(10, 30))
        // Amplifier A: inverting, gain −10. Amplifier B: the same on another channel.
        b.connect("IN_A", .signal, [(j1, "1"), (ra, "1")])
        b.connect("FB_A", .signal, [(ra, "2"), (rb, "1"), (u1, "2")])
        b.connect("OUT_A", .signal, [(rb, "2"), (u1, "1"), (j1, "2")])
        b.connect("IN_B", .signal, [(j1, "3"), (rc, "1")])
        b.connect("FB_B", .signal, [(rc, "2"), (rd, "1"), (u1, "6")])
        b.connect("OUT_B", .signal, [(rd, "2"), (u1, "7"), (j1, "4")])
        b.connect("GND", .ground, [(u1, "3"), (u1, "5"), (u1, "11")])
        b.connect("+5V", .power, [(u1, "4")])
        return b.design
    }

    /// Several copies of the ESP32 board's MCU section, too much for one page.
    static func large() throws -> Design {
        var b = DesignBuilder()
        let esp = try Fixtures.symbol("RF_Module:ESP32-S3-WROOM-1")
        let amp = try Fixtures.symbol("Amplifier_Operational:LM324")
        let c = try Fixtures.symbol("Device:C")
        let r = try Fixtures.symbol("Device:R")
        var power: [(ID<Part>, String)] = []
        var ground: [(ID<Part>, String)] = []
        var bus: [(ID<Part>, String)] = []
        for index in 1...20 {
            let x = Double(index) * 40
            let u = b.add("U\(index)", esp, at: .mm(x, 40))
            let cap = b.add("C\(index)", c, value: "100nF", at: .mm(x + 3, 45))
            let pullUp = b.add("R\(index)", r, value: "10k", at: .mm(x - 3, 45))
            power += [(u, "2"), (cap, "1"), (pullUp, "1")]
            ground += [(u, "1"), (u, "40"), (u, "41"), (cap, "2")]
            b.connect("EN\(index)", .signal, [(u, "3"), (pullUp, "2")])
            bus.append((u, "4"))
        }
        let amp1 = b.add("U21", amp, at: .mm(10, 10))
        power.append((amp1, "4"))
        ground.append((amp1, "11"))
        bus.append((amp1, "1"))
        b.connect("SYNC", .signal, bus)
        b.connect("+3V3", .power, power)
        b.connect("GND", .ground, ground)
        return b.design
    }
}
