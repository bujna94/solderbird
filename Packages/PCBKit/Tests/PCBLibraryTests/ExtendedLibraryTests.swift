import Foundation
import PCBCore
import Testing
import PCBLibrary

/// The bundled library as a whole: the curated parts are all still there and
/// first, the extended KiCad parts load fast, and searching for things people
/// look for finds them.
@Suite struct ExtendedLibraryTests {
    let library = PartLibrary.builtIn

    static let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    static let resources = repository.appending(path: "Packages/PCBKit/Sources/PCBLibrary/Resources")

    private func top(_ query: String, _ count: Int = 10, category: PartCategory? = nil) -> [LibraryPart] {
        library.search(query, category: category, limit: count)
    }

    @Test func curatedPartsAreUnchangedAndCurated() throws {
        struct Catalog: Decodable {
            struct Entry: Decodable { var id: String; var name: String }
            var parts: [Entry]
        }
        let catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: Self.repository.appending(path: "Tools/libpipeline/catalog.json")))
        #expect(library.parts.count == catalog.parts.count)
        for entry in catalog.parts {
            let part = try #require(library.part(id: entry.id), "missing curated part \(entry.id)")
            #expect(part.name == entry.name)
            #expect(library.isCurated(entry.id))
        }
        // Browsing without a query shows the curated parts only.
        #expect(Set(library.search("").map(\.id)) == Set(catalog.parts.map(\.id)))
    }

    @Test func extendedLibraryIsLargeAndLoadsQuickly() throws {
        #expect(library.allParts.count >= 20_000)
        #expect(Set(library.allParts.map(\.id)).count == library.allParts.count, "duplicate part ids")
        let clock = ContinuousClock()
        let started = clock.now
        let loaded = try PartLibrary.load(from: Self.resources)
        let elapsed = clock.now - started
        print("Library: \(loaded.allParts.count) parts (\(loaded.parts.count) curated) loaded in \(elapsed)")
        #expect(loaded.allParts.count == library.allParts.count)
        #expect(elapsed < .seconds(3))
    }

    @Test func searchFindsCommonParts() throws {
        func first(_ query: String) throws -> LibraryPart { try #require(top(query, 1).first, "nothing for \(query)") }
        func names(_ query: String) -> [String] { top(query).map(\.name) }

        #expect(try first("LM358").name.hasPrefix("LM358"))
        #expect(try first("NE555").name.hasPrefix("NE555"))
        #expect(try first("AMS1117").id == "ams1117-3.3")
        #expect(names("AMS1117").contains { $0.hasPrefix("AMS1117-5.0") })
        #expect(try first("USB-C").id == "usb-c-16p")
        #expect(top("USB-C", 30).contains { !library.isCurated($0.id) && $0.name.contains("USB") && $0.name.contains("C") })
        #expect(try first("JST PH").id.hasPrefix("jst-ph"))
        #expect(names("JST PH").contains { $0.hasPrefix("JST PH") && $0.contains("1x04") })
        #expect(try first("ESP32").id.hasPrefix("esp32"))
        #expect(names("ESP32 WROOM").contains { $0.hasPrefix("ESP32-WROOM") })
        // A curated board built on a chip (the Blue Pill) leads, then the chips.
        #expect(try first("STM32F103").id == "stm32-bluepill")
        #expect(names("STM32F103").contains { $0.hasPrefix("STM32F103") })
        #expect(try first("0805 capacitor").id == "c-0805")
        let mosfets = top("SOT-23 MOSFET", 20)
        #expect(mosfets.first.map { library.isCurated($0.id) } == true)
        #expect(mosfets.contains { !library.isCurated($0.id) && $0.footprintID.contains("SOT-23") })
        #expect(try first("TPS62").name.hasPrefix("TPS62"))
        #expect(try first("CH340").id == "ch340c")
        #expect(names("CH340").contains { $0.hasPrefix("CH340G") })
        #expect(try first("10k 0603 resistor").id == "r-0603")
        // The curated breakout leads, then the bare sensor.
        #expect(try first("BME680").id == "adafruit-bme680")
        #expect(top("BME680", 3).contains { $0.name == "BME680" })
        // The curated ATmega328P boards (Nano, Pro Mini) lead, then the chips.
        let atmega = top("ATmega328P", 8)
        let firstChip = try #require(atmega.firstIndex { $0.name.hasPrefix("ATmega328P") })
        #expect(atmega.prefix(firstChip).allSatisfy { library.isCurated($0.id) && $0.category == .modules })
        #expect(firstChip <= 4)
        #expect(try first("LM358 SOIC").name == "LM358 SOIC-8")
        #expect(try first("74HC595").name.hasPrefix("74HC595"))
        #expect(try first("CD4017").name.hasPrefix("4017"))
        #expect(try first("header 2x20").id == "header-2x20")
        #expect(try first("pin header 1x10").name.contains("1x10"))
    }

    @Test func searchIsFast() {
        let queries = ["LM358", "NE555", "AMS1117", "USB-C", "JST PH", "ESP32", "STM32F103", "0805 capacitor",
                       "SOT-23 MOSFET", "TPS62", "CH340", "connector", "c", "resistor 0603", "usb"]
        let clock = ContinuousClock()
        // The index is built once, in the background after loading; time searches, not that.
        _ = library.search("warm up")
        var slowest = Duration.zero
        var total = Duration.zero
        for query in queries {
            // The best of three, so other tests running alongside don't count.
            let elapsed = (0..<3).map { _ in
                let started = clock.now
                _ = library.search(query)
                return clock.now - started
            }.min()!
            slowest = max(slowest, elapsed)
            total += elapsed
        }
        print("Search: \(queries.count) queries, average \(total / queries.count), slowest \(slowest)")
        #expect(slowest < .milliseconds(250))
    }

    @Test func categories() throws {
        func category(_ id: String) throws -> PartCategory { try #require(library.part(id: id), "missing \(id)").category }
        #expect(try category("Amplifier_Operational:LM358@Package_SO:SOIC-8_3.9x4.9mm_P1.27mm") == .ics)
        #expect(try category("Timer:NE555P") == .ics)
        #expect(try category("MCU_ST_STM32F1:STM32F103C8Tx") == .microcontrollers)
        #expect(try category("Regulator_Linear:AMS1117-5.0") == .power)
        #expect(try category("RF_Module:ESP32-WROOM-32") == .modules)
        #expect(try category("Interface_USB:CH340G") == .ics)
        #expect(try category("Device:R@Resistor_SMD:R_0201_0603Metric") == .passives)
        #expect(try category("Connector_Generic:Conn_01x04@Connector_JST:JST_PH_S4B-PH-K_1x04_P2.00mm_Horizontal") == .connectors)
        // No junk: power flags, simulation models and graphics aren't parts.
        #expect(!library.allParts.contains { $0.id.hasPrefix("power:") || $0.id.hasPrefix("Simulation_SPICE:") || $0.id.hasPrefix("Graphic:") })
    }

    /// A sample of the extended parts (every part is checked when the pipeline
    /// writes the pack): footprints and symbols decode, every visible pin has
    /// a pad, and each has a 3D model or a generated body.
    @Test func extendedPartsAreUsable() throws {
        let extended = library.allParts.dropFirst(library.parts.count)
        var withMesh = 0, sampled = 0
        for part in extended.enumerated().filter({ $0.offset % 17 == 0 }).map(\.element) {
            sampled += 1
            let footprint = part.footprint
            #expect(footprint.id == part.footprintID)
            #expect(!footprint.pads.isEmpty, "\(part.id): no pads")
            let symbol = try #require(part.symbol, "\(part.id): no symbol")
            let pads = Set(footprint.pads.map(\.number))
            let missing = symbol.pins.filter { !$0.hidden && !pads.contains($0.number) }.map(\.number)
            #expect(missing.isEmpty, "\(part.id): pins \(missing) have no pad")
            let model = try #require(footprint.model, "\(part.id): no 3D model")
            #expect(library.mesh(named: model.name) != nil, "\(part.id): mesh \(model.name) missing")
            #expect(footprint.height > .zero)
            if GeneratedBody(name: model.name) == nil { withMesh += 1 }
        }
        print("Sampled \(sampled) extended parts; \(withMesh) with a converted 3D model")
        #expect(withMesh > 0)
    }
}
