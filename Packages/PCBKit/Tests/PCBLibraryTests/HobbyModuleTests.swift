import Foundation
import PCBCore
import Testing
import PCBLibrary

/// The curated hobby modules and breakouts (TP4056 chargers, HC-05, OLEDs,
/// dev boards…): footprints a carrier board solders them onto, composed by
/// `Tools/libpipeline` from `module.pads` in `catalog.json`.
@Suite struct HobbyModuleTests {
    let library = PartLibrary.builtIn

    /// Curated modules whose footprint the pipeline composes.
    var composed: [LibraryPart] {
        library.parts.filter { $0.category == .modules && $0.footprint.id.hasPrefix("simplePCB_Module:") }
    }

    private func part(_ id: String) throws -> LibraryPart {
        try #require(library.part(id: id), "missing part \(id)")
    }

    /// The module's board outline: the bounds of its fabrication layer.
    private func outline(_ footprint: Footprint) -> Rect? {
        let points = footprint.graphics.filter { $0.layer == .fabrication }.flatMap { graphic -> [Point] in
            switch graphic.shape {
            case .line(let from, let to): [from, to]
            case .arc(_, let from, let to, _): [from, to]
            case .circle(let center, let radius): [center - Point(x: radius, y: radius), center + Point(x: radius, y: radius)]
            case .polygon(let points): points
            }
        }
        return Rect.bounding(points)
    }

    private func bounds(of pad: Pad) -> Rect {
        let half = Point(x: pad.size.width / 2, y: pad.size.height / 2)
        return Rect(pad.position - half, pad.position + half)
    }

    @Test func thereAreManyModules() {
        #expect(composed.count >= 250, "only \(composed.count) composed modules")
    }

    @Test func everyModuleIsComplete() throws {
        for part in composed {
            let footprint = part.footprint
            let pins = footprint.pads.filter { !$0.number.isEmpty }
            #expect(!pins.isEmpty, "\(part.id): no pads")
            #expect(Set(pins.map(\.number)).count == pins.count, "\(part.id): repeated pad numbers")
            #expect(footprint.courtyard != nil, "\(part.id): no courtyard")
            let board = try #require(outline(footprint), "\(part.id): no outline")
            #expect(board.width > .mm(5) && board.height > .mm(5), "\(part.id): outline too small")

            for pad in pins {
                #expect(pad.kind == .throughHole || pad.kind == .smd, "\(part.id): pad \(pad.number) is \(pad.kind)")
                if let drill = pad.drill {
                    #expect(drill.size.width < pad.size.width && drill.size.height < pad.size.height, "\(part.id): pad \(pad.number) drill fills the pad")
                }
                // Pins sit on the module, inside its outline.
                let inside = pad.position.x >= board.min.x && pad.position.x <= board.max.x
                    && pad.position.y >= board.min.y && pad.position.y <= board.max.y
                #expect(inside, "\(part.id): pad \(pad.number) outside the module outline")
            }
            for hole in footprint.pads where hole.kind == .mechanical {
                let inside = hole.position.x > board.min.x && hole.position.x < board.max.x
                    && hole.position.y > board.min.y && hole.position.y < board.max.y
                #expect(inside, "\(part.id): mounting hole outside the outline")
            }

            // No two pads overlap, and holes keep clear of pads.
            let all = footprint.pads
            for i in all.indices {
                for j in all.indices where j > i {
                    let a = bounds(of: all[i]), b = bounds(of: all[j])
                    let overlap = a.min.x < b.max.x && b.min.x < a.max.x && a.min.y < b.max.y && b.min.y < a.max.y
                    #expect(!overlap, "\(part.id): pads \(all[i].number) and \(all[j].number) overlap")
                }
            }

            // Every pad has a named pin in the generated symbol.
            let symbol = try #require(part.symbol, "\(part.id): no symbol")
            let pinNumbers = Set(symbol.pins.map(\.number))
            for pad in pins {
                #expect(pinNumbers.contains(pad.number), "\(part.id): pad \(pad.number) has no pin")
            }
            #expect(symbol.pins.allSatisfy { !$0.name.isEmpty }, "\(part.id): unnamed pin")

            // A 3D body, standing on the board.
            let model = try #require(footprint.model, "\(part.id): no 3D model")
            #expect(library.mesh(named: model.name) != nil, "\(part.id): mesh \(model.name) missing")
            #expect(footprint.height > .mm(2), "\(part.id): height \(footprint.height.millimeters) mm")

            #expect(part.keywords.contains("module") || part.keywords.contains("breakout") || part.keywords.contains("board"), "\(part.id): no module/breakout keyword")
        }
    }

    /// Header pins of modules sit on the 2.54 mm grid relative to each other:
    /// a pin's nearest neighbor of the same size is 2.54 mm away (or a whole
    /// multiple, across a gap).
    @Test(arguments: [
        "hc-05-module", "nrf24l01-module", "esp-01-module", "wemos-d1-mini", "esp32-devkitc-38", "esp32-devkit-v1-30",
        "arduino-pro-micro", "seeed-xiao", "ssd1306-oled-i2c", "gy-521-mpu6050", "adafruit-feather", "teensy-4.0",
        "stm32-bluepill", "arduino-nano-esp32", "pololu-d24v5f5", "rc522-rfid-module",
    ])
    func headerPitch(id: String) throws {
        guard let part = library.part(id: id) else {
            Issue.record("missing \(id)")
            return
        }
        let pins = part.footprint.pads.filter { !$0.number.isEmpty }
        #expect(pins.count >= 4)
        for pin in pins {
            let nearest = pins.filter { $0.number != pin.number }.map { $0.position.distance(to: pin.position).millimeters }.min() ?? 0
            #expect(abs(nearest - 2.54) < 0.01, "\(id): pad \(pin.number) nearest neighbor \(nearest) mm")
        }
    }

    // MARK: - Search

    @Test func searchingAChipFindsItsModules() throws {
        let results = library.search("tp4056", limit: 20)
        let modules = results.filter { $0.category == .modules }
        #expect(modules.count >= 2, "TP4056 modules: \(modules.map(\.id))")
        #expect(results.contains { $0.category != .modules && $0.name.uppercased().contains("TP4056") }, "the bare chip too")
        // Curated modules lead.
        let firstChip = try #require(results.firstIndex { $0.category != .modules })
        let lastModule = try #require(results.lastIndex { $0.category == .modules })
        #expect(lastModule < firstChip)

        let moduleResults = library.search("tp4056 module", limit: 20)
        #expect(moduleResults.filter { $0.category == .modules }.count >= 2)
        #expect(moduleResults.first?.category == .modules)
    }

    @Test(arguments: [
        ("tp4056 module", "tp4056"), ("hc-05", "hc-05"), ("hc05", "hc-05"),
        ("mt3608 module", "mt3608"), ("lm2596 module", "lm2596"), ("nrf24l01", "nrf24l01"), ("esp32 devkit", "esp32"),
        ("wemos d1 mini", "d1"), ("ssd1306 oled", "ssd1306"), ("oled i2c", "oled"), ("mpu6050 breakout", "mpu6050"),
        ("feather", "feather"), ("blue pill", "pill"), ("lora module", "lora"), ("teensy", "teensy"),
        ("level shifter module", "level"), ("pololu regulator", "pololu"), ("rfid", "rfid"), ("ultrasonic", "ultrasonic"),
    ])
    func searchFindsModule(query: String, expected: String) throws {
        let first = try #require(library.search(query, limit: 5).first, "nothing for \(query)")
        #expect(first.category == .modules, "\(query) → \(first.id)")
        let text = (first.id + " " + first.name + " " + first.keywords.joined(separator: " ")).lowercased()
        #expect(text.contains(expected), "\(query) → \(first.id)")
    }
}
