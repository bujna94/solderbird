import CoreGraphics
import Foundation
import PCBCore
import Testing
@testable import PCBSchematic

/// The drawn body of a placed symbol (graphics only), computed here from the
/// symbol's graphics rather than with the generator's helpers.
func bodyBounds(_ placed: PlacedSymbol, design: Design) -> Rect? {
    guard let part = design.part(placed.part), let symbol = design.symbol(of: part),
          let unit = symbol.units.first(where: { $0.number == placed.unit }) else { return nil }
    var points: [Point] = []
    for graphic in unit.graphics {
        switch graphic.shape {
        case .rectangle(let rect): points += [rect.min, rect.max]
        case .polyline(let list): points += list
        case .circle(let center, let radius): points += [center - Point(x: radius, y: radius), center + Point(x: radius, y: radius)]
        case .arc(_, let from, let to, _): points += [from, to]
        case .text: break
        }
    }
    // A unit drawn only with pins, like an op-amp's supply unit.
    if points.isEmpty {
        points = unit.pins.map(\.bodyEnd)
    }
    return Rect.bounding(points.map { ConnectivityVerifier.transform($0, placed) })
}

private func interiorsOverlap(_ a: Rect, _ b: Rect) -> Bool {
    let slack = Length.mm(0.01)
    return a.min.x + slack < b.max.x && b.min.x + slack < a.max.x && a.min.y + slack < b.max.y && b.min.y + slack < a.max.y
}

private func generate(_ design: Design, previous: Schematic? = nil) -> (Schematic, repairs: Int) {
    var repairs = 0
    let schematic = SchematicGenerator.generate(for: design, previous: previous, repairs: &repairs)
    return (schematic, repairs)
}

private func reference(_ design: Design, _ id: ID<Part>) -> String {
    design.part(id)?.reference ?? "?"
}

struct SchematicGeneratorTests {
    static let designs: [(String, @Sendable () throws -> Design)] = [
        ("regulator", TestDesigns.regulator),
        ("usb-c", TestDesigns.usbC),
        ("esp32", TestDesigns.esp32),
        ("op-amp", TestDesigns.opAmp),
        ("large", TestDesigns.large),
    ]

    // MARK: Connectivity

    @Test(arguments: designs.map(\.0))
    func everyNetIsConnectedExactly(_ name: String) throws {
        let design = try Self.designs.first { $0.0 == name }!.1()
        let (schematic, repairs) = generate(design)
        #expect(ConnectivityVerifier.problems(schematic, design) == [])
        // The layout itself connects everything; the safety net that labels
        // stray pins has nothing to do.
        #expect(repairs == 0)
    }

    @Test func verifierCatchesMissingAndShortedConnections() throws {
        let design = try TestDesigns.regulator()
        let (schematic, _) = generate(design)
        var missing = schematic
        missing.sheets[0].labels.removeAll { $0.name == "GND" }
        #expect(!ConnectivityVerifier.problems(missing, design).isEmpty)

        var shorted = schematic
        let ground = try #require(shorted.sheets[0].labels.first { $0.name == "GND" })
        let supply = try #require(shorted.sheets[0].labels.first { $0.name == "+5V" })
        shorted.sheets[0].wires.append(Wire(points: [ground.position, Point(x: ground.position.x, y: supply.position.y), supply.position], net: ground.net))
        #expect(!ConnectivityVerifier.problems(shorted, design).isEmpty)
    }

    // MARK: Readability

    @Test(arguments: designs.map(\.0))
    func symbolBodiesDontOverlap(_ name: String) throws {
        let design = try Self.designs.first { $0.0 == name }!.1()
        let (schematic, _) = generate(design)
        for sheet in schematic.sheets {
            let bodies = sheet.symbols.compactMap { placed in bodyBounds(placed, design: design).map { (placed, $0) } }
            for (i, a) in bodies.enumerated() {
                for b in bodies[(i + 1)...] where interiorsOverlap(a.1, b.1) {
                    Issue.record("\(reference(design, a.0.part)) overlaps \(reference(design, b.0.part))")
                }
            }
            for (i, a) in sheet.blocks.enumerated() {
                for b in sheet.blocks[(i + 1)...] where interiorsOverlap(a.frame, b.frame) {
                    Issue.record("block \(a.title) overlaps \(b.title)")
                }
            }
        }
    }

    @Test(arguments: designs.map(\.0))
    func labelsAndWiresKeepClearOfSymbols(_ name: String) throws {
        let design = try Self.designs.first { $0.0 == name }!.1()
        let (schematic, _) = generate(design)
        for sheet in schematic.sheets {
            let bodies = sheet.symbols.compactMap { placed in bodyBounds(placed, design: design).map { (reference(design, placed.part), $0) } }
            let appearances = ConnectivityVerifier.pinAppearances(schematic, design)
            var pinsByReference: [String: Set<Point>] = [:]
            for (pin, list) in appearances {
                pinsByReference[reference(design, pin.part), default: []].formUnion(list.map(\.point))
            }
            func ownPins(_ ref: String) -> Set<Point> {
                pinsByReference[ref] ?? []
            }
            for label in sheet.labels {
                let bounds = LabelGeometry.bounds(of: label)
                for (ref, body) in bodies where interiorsOverlap(bounds, body) {
                    Issue.record("label \(label.name) at \(label.position) overlaps \(ref)")
                }
            }
            for wire in sheet.wires {
                for (a, b) in wire.segments {
                    let segment = Rect(a, b)
                    for (ref, body) in bodies {
                        // A stub leaving the part's own pin may pass parts of
                        // its body that stick out past the pin end, like an
                        // LED's light arrows.
                        let own = ownPins(ref)
                        if own.contains(a) || own.contains(b) { continue }
                        // A wire may touch a body's edge but not cut through it.
                        let inner = body.inset(by: .mm(0.05))
                        if inner.width > .zero, inner.height > .zero, segmentCrosses(segment, inner) {
                            Issue.record("wire \(a)–\(b) crosses \(ref)")
                        }
                    }
                }
            }
            // Labels don't sit on top of each other.
            let boxes = sheet.labels.map { ($0, LabelGeometry.bounds(of: $0)) }
            for (i, a) in boxes.enumerated() {
                for b in boxes[(i + 1)...] where interiorsOverlap(a.1, b.1) {
                    Issue.record("label \(a.0.name) at \(a.0.position) overlaps \(b.0.name) at \(b.0.position)")
                }
            }
        }
    }

    private func segmentCrosses(_ segment: Rect, _ rect: Rect) -> Bool {
        if segment.width == .zero {
            return segment.min.x > rect.min.x && segment.min.x < rect.max.x && segment.max.y > rect.min.y && segment.min.y < rect.max.y
        }
        return segment.min.y > rect.min.y && segment.min.y < rect.max.y && segment.max.x > rect.min.x && segment.min.x < rect.max.x
    }

    @Test(arguments: designs.map(\.0))
    func everythingIsOnTheGridAndOnTheSheet(_ name: String) throws {
        let design = try Self.designs.first { $0.0 == name }!.1()
        let (schematic, _) = generate(design)
        let appearances = ConnectivityVerifier.pinAppearances(schematic, design)
        for (pin, list) in appearances {
            for appearance in list {
                #expect(Schematic.isOnGrid(appearance.point), "pin \(reference(design, pin.part)).\(pin.pad) at \(appearance.point)")
            }
        }
        for sheet in schematic.sheets {
            let area = sheet.drawingArea
            for wire in sheet.wires {
                for point in wire.points {
                    #expect(Schematic.isOnGrid(point), "wire vertex \(point)")
                    #expect(area.contains(point))
                }
                // Wires run straight across or up and down.
                for (a, b) in wire.segments {
                    #expect(a.x == b.x || a.y == b.y)
                }
            }
            for label in sheet.labels {
                #expect(Schematic.isOnGrid(label.position), "label \(label.name) at \(label.position)")
                let bounds = LabelGeometry.bounds(of: label)
                #expect(area.contains(bounds.min) && area.contains(bounds.max), "label \(label.name) off the sheet")
            }
            for point in sheet.junctions + sheet.noConnects {
                #expect(Schematic.isOnGrid(point))
            }
            for placed in sheet.symbols {
                let body = try #require(bodyBounds(placed, design: design))
                #expect(area.contains(body.min) && area.contains(body.max), "\(reference(design, placed.part)) off the sheet")
                #expect(!interiorsOverlap(body, sheet.titleBlock), "\(reference(design, placed.part)) on the title block")
            }
            for block in sheet.blocks {
                #expect(area.contains(block.frame.min) && area.contains(block.frame.max), "block \(block.title) off the sheet")
                #expect(!interiorsOverlap(block.frame, sheet.titleBlock))
            }
        }
    }

    @Test func layoutIsDeterministic() throws {
        let design = try TestDesigns.esp32()
        let (first, _) = generate(design)
        let (second, _) = generate(design)
        #expect(first == second)
        // The order parts were added in doesn't matter.
        var shuffled = design
        shuffled.parts.reverse()
        #expect(generate(shuffled).0 == first)
        // It survives a round trip through JSON.
        let data = try JSONEncoder().encode(first)
        #expect(try JSONDecoder().decode(Schematic.self, from: data) == first)
    }

    // MARK: Blocks

    /// A Darlington array's description says "transistor", but its block is
    /// a driver, not a MOSFET (a ULN2003A was drawn as "MOSFET (U1)").
    @Test func aDarlingtonArrayIsADriver() throws {
        var b = DesignBuilder()
        let u1 = b.add("U1", try Fixtures.symbol("Transistor_Array:ULN2003A"), at: .mm(20, 20))
        let j1 = b.add("J1", try Fixtures.symbol("Connector_Generic:Conn_01x04"), at: .mm(0, 20))
        b.connect("IN1", .signal, [(j1, "1"), (u1, "1")])
        b.connect("OUT1", .signal, [(j1, "2"), (u1, "16")])
        b.connect("GND", .ground, [(j1, "4"), (u1, "8")])
        let (schematic, _) = generate(b.design)
        let titles = schematic.sheets.flatMap(\.blocks).map(\.title)
        #expect(titles.contains("Driver (U1)"), "\(titles)")
    }

    @Test func supportPartsJoinTheBlockOfTheICTheyServe() throws {
        let design = try TestDesigns.esp32()
        let (schematic, _) = generate(design)
        let blocks = schematic.sheets.flatMap(\.blocks)
        func block(of reference: String) -> String? {
            let id = design.parts.first { $0.reference == reference }!.id
            return blocks.first { $0.parts.contains(id) }?.title
        }
        #expect(blocks.map(\.title).sorted() == ["3.3 V regulator (U1)", "Connector (J2)", "MCU (U2)", "USB-C (J1)"])
        // Regulator capacitors with the regulator.
        #expect(block(of: "C1") == "3.3 V regulator (U1)")
        #expect(block(of: "C2") == "3.3 V regulator (U1)")
        // Decoupling, EN RC, BOOT button, LED and I²C pull-ups with the MCU.
        for reference in ["C3", "C4", "R1", "C5", "SW1", "R6", "D1", "R2", "R3"] {
            #expect(block(of: reference) == "MCU (U2)", "\(reference)")
        }
        // CC resistors with the USB connector.
        #expect(block(of: "R4") == "USB-C (J1)")
        #expect(block(of: "R5") == "USB-C (J1)")
        // Every part is in exactly one block.
        let all = blocks.flatMap(\.parts)
        #expect(all.count == design.parts.count)
        #expect(Set(all).count == design.parts.count)

        // Power on the left, the controller in the middle, interfaces right.
        let sheet = schematic.sheets[0]
        let x = Dictionary(sheet.blocks.map { ($0.category, $0.frame.min.x) }, uniquingKeysWith: min)
        if let power = x[.power], let controller = x[.controller] {
            #expect(power < controller)
        }
    }

    @Test func groundAndSuppliesUsePowerSymbols() throws {
        let design = try TestDesigns.esp32()
        let (schematic, _) = generate(design)
        let labels = schematic.sheets.flatMap(\.labels)
        let wires = schematic.sheets.flatMap(\.wires)
        let ground = labels.filter { $0.name == "GND" }
        #expect(!ground.isEmpty)
        #expect(ground.allSatisfy { $0.kind == .power(.ground) })
        #expect(labels.filter { $0.name == "+3V3" }.allSatisfy { $0.kind == .power(.supply) })
        #expect(labels.filter { $0.name == "VBUS" }.allSatisfy { $0.kind == .power(.supply) })
        // Ground is never wired across the sheet; at most a short stub moves
        // a symbol clear of a part.
        let groundNet = try #require(design.nets.first { $0.name == "GND" }).id
        for wire in wires where wire.net == groundNet {
            #expect(wire.points.count == 2 && wire.points[0].distance(to: wire.points[1]) <= .mm(5.08))
        }
        // A ground symbol on a bottom pin points down.
        let u2 = try #require(design.parts.first { $0.reference == "U2" })
        let placed = try #require(schematic.sheets[0].symbols.first { $0.part == u2.id })
        let groundPin = ConnectivityVerifier.transform(.mm(0, -27.94), placed)
        #expect(ground.contains { $0.position == groundPin && $0.direction == .down })
    }

    @Test func netsCrossingBlocksUseGlobalLabels() throws {
        let design = try TestDesigns.esp32()
        let (schematic, _) = generate(design)
        let labels = schematic.sheets.flatMap(\.labels)
        // SDA runs from the MCU block to the header block.
        let sda = labels.filter { $0.name == "I2C_SDA" }
        #expect(sda.count >= 2)
        #expect(sda.allSatisfy { $0.kind == .global })
        // The EN network stays inside the MCU block, wired, without labels.
        #expect(!labels.contains { $0.name == "EN" })
        #expect(!labels.contains { $0.name == "LED_STATUS_A" })
    }

    @Test func passivesSitBesideTheirPinAndDecouplingCapsStandUpright() throws {
        let design = try TestDesigns.esp32()
        let (schematic, _) = generate(design)
        let sheet = schematic.sheets[0]
        func placed(_ reference: String) throws -> PlacedSymbol {
            let id = try #require(design.parts.first { $0.reference == reference }).id
            return try #require(sheet.symbols.first { $0.part == id })
        }
        let esp = try placed("U2")
        let espBody = try #require(bodyBounds(esp, design: design))
        // Capacitors between a supply and ground are vertical (pins one above
        // the other).
        for reference in ["C1", "C2", "C3", "C4", "C5"] {
            let cap = try placed(reference)
            let top = ConnectivityVerifier.transform(.mm(0, 3.81), cap)
            let bottom = ConnectivityVerifier.transform(.mm(0, -3.81), cap)
            #expect(top.x == bottom.x, "\(reference) isn't vertical")
        }
        // The EN pull-up is left of the module, near the EN pin.
        let pullUp = try #require(bodyBounds(try placed("R1"), design: design))
        #expect(pullUp.max.x < espBody.min.x)
        #expect((pullUp.center.y - ConnectivityVerifier.transform(.mm(-15.24, 22.86), esp).y).magnitude < .mm(20))
    }

    @Test func multiUnitSymbolsPlaceEachUsedUnit() throws {
        let design = try TestDesigns.opAmp()
        let (schematic, _) = generate(design)
        let u1 = try #require(design.parts.first { $0.reference == "U1" }).id
        let units = schematic.sheets.flatMap(\.symbols).filter { $0.part == u1 }.map(\.unit).sorted()
        // Amplifiers A and B and the power unit; C and D are unused.
        #expect(units == [1, 2, 5])
    }

    @Test func noConnectPinsGetAFlagAndUnusedPinsStayBare() throws {
        let symbol = Symbol(
            id: "Test:Chip",
            summary: "Test chip",
            referencePrefix: "U",
            units: [SymbolUnit(number: 1, graphics: [SymbolGraphic(shape: .rectangle(Rect(.mm(-5.08, -5.08), .mm(5.08, 5.08))), fill: .background)], pins: [
                SymbolPin(number: "1", name: "A", electricalType: .input, position: .mm(-7.62, 2.54), orientation: .right, length: .mm(2.54)),
                SymbolPin(number: "2", name: "NC", electricalType: .noConnect, position: .mm(-7.62, 0), orientation: .right, length: .mm(2.54)),
                SymbolPin(number: "3", name: "B", electricalType: .output, position: .mm(-7.62, -2.54), orientation: .right, length: .mm(2.54)),
                SymbolPin(number: "4", name: "GND", electricalType: .powerIn, position: .mm(0, -7.62), orientation: .up, length: .mm(2.54)),
            ])]
        )
        var b = DesignBuilder()
        let u1 = b.add("U1", symbol)
        b.connect("GND", .ground, [(u1, "4")])
        b.connect("SIG", .signal, [(u1, "1"), (u1, "3")])
        let (schematic, _) = generate(b.design)
        let placed = try #require(schematic.sheets[0].symbols.first)
        #expect(schematic.sheets[0].noConnects == [ConnectivityVerifier.transform(.mm(-7.62, 0), placed)])
        #expect(ConnectivityVerifier.problems(schematic, b.design) == [])
    }

    @Test func bigDesignsSpreadOverSeveralSheets() throws {
        let design = try TestDesigns.large()
        let (schematic, _) = generate(design)
        #expect(schematic.sheets.count > 1)
        #expect(schematic.sheets.allSatisfy { $0.size == .a3 })
        // SYNC links blocks on different sheets with global labels.
        let sync = schematic.sheets.flatMap(\.labels).filter { $0.name == "SYNC" }
        #expect(sync.allSatisfy { $0.kind == .global })
        #expect(Set(schematic.sheets.indices.filter { schematic.sheets[$0].labels.contains { $0.name == "SYNC" } }).count > 1)
    }

    @Test func aBlockSplitOverSheetsStaysJoined() throws {
        // One kind of part, too many for a page: the block is cut in pieces,
        // and a net inside it then has to cross sheets.
        let symbol = Symbol(
            id: "Test:Buffer", summary: "Test buffer", referencePrefix: "U",
            units: [SymbolUnit(number: 1, graphics: [SymbolGraphic(shape: .rectangle(Rect(.mm(-5.08, -5.08), .mm(5.08, 5.08))), fill: .background)], pins: [
                SymbolPin(number: "1", name: "A", electricalType: .input, position: .mm(-7.62, 2.54), orientation: .right, length: .mm(2.54)),
                SymbolPin(number: "2", name: "B", electricalType: .output, position: .mm(7.62, 2.54), orientation: .left, length: .mm(2.54)),
                SymbolPin(number: "3", name: "EN", electricalType: .input, position: .mm(-7.62, -2.54), orientation: .right, length: .mm(2.54)),
                SymbolPin(number: "4", name: "GND", electricalType: .powerIn, position: .mm(0, -7.62), orientation: .up, length: .mm(2.54)),
            ])]
        )
        var b = DesignBuilder()
        let parts = (1...160).map { b.add("U\($0)", symbol) }
        b.connect("GND", .ground, parts.map { ($0, "4") })
        b.connect("EN", .signal, parts.map { ($0, "3") })
        for (index, part) in parts.enumerated().dropLast() {
            b.connect("LINK\(index + 1)", .signal, [(part, "2"), (parts[index + 1], "1")])
        }
        let (schematic, _) = generate(b.design)
        #expect(schematic.sheets.count > 1)
        #expect(ConnectivityVerifier.problems(schematic, b.design) == [])
        // Not by labelling every pin twice.
        for sheet in schematic.sheets {
            let enable = sheet.labels.filter { $0.name == "EN" }
            #expect(Set(enable.map(\.position)).count == enable.count)
            #expect(enable.allSatisfy { $0.kind == .global })
        }
    }

    @Test func netsWithTheSameNameAreToldApart() throws {
        var b = DesignBuilder()
        let r1 = b.add("R1", try Fixtures.symbol("Device:R"))
        let r2 = b.add("R2", try Fixtures.symbol("Device:R"))
        let r3 = b.add("R3", try Fixtures.symbol("Device:R"))
        b.connect("A_3", .signal, [(r1, "1"), (r2, "1")])
        b.connect("A", .signal, [(r1, "2"), (r3, "1")])
        b.connect("A", .signal, [(r2, "2"), (r3, "2")])
        b.connect("", .signal, [])
        b.connect("N4", .signal, [])
        let context = SchematicContext(design: b.design)
        let names = b.design.nets.compactMap { context.nets[$0.id]?.name }
        #expect(names.count == 5)
        #expect(Set(names).count == 5)
        #expect(names[0] == "A_3" && names[1] == "A" && names[4] == "N4")
    }

    @Test func smallDesignsFitOnA4() throws {
        let (schematic, _) = generate(try TestDesigns.esp32())
        #expect(schematic.sheets.count == 1)
        #expect(schematic.sheets[0].size == .a4)
    }

    // MARK: Regeneration

    @Test func symbolsMovedByHandKeepTheirPlace() throws {
        var design = try TestDesigns.esp32()
        var (schematic, _) = generate(design)
        let u2 = try #require(design.parts.first { $0.reference == "U2" }).id
        let r2 = try #require(design.parts.first { $0.reference == "R2" }).id
        // A spot clear of everything the generator drew: the first on a
        // coarse grid where the module lands on nothing and stays connected.
        let area = schematic.sheets[0].drawingArea
        var spot: Point?
        search: for y in stride(from: area.max.y.millimeters - 40, to: area.min.y.millimeters + 40, by: -10.16) {
            for x in stride(from: area.min.x.millimeters + 30, to: area.max.x.millimeters - 30, by: 10.16) {
                var trial = schematic
                let point = Point.mm(x, y)
                guard (try? trial.moveSymbol(u2, to: point, in: design)) != nil,
                      ConnectivityVerifier.problems(trial, design) == [],
                      let placed = trial.sheets[0].symbols.first(where: { $0.part == u2 }),
                      let body = bodyBounds(placed, design: design),
                      !trial.sheets[0].symbols.contains(where: { $0.part != u2 && (bodyBounds($0, design: design).map { interiorsOverlap($0, body.inset(by: .mm(-5))) } ?? false) })
                else { continue }
                spot = point
                break search
            }
        }
        let clear = try #require(spot)
        try schematic.moveSymbol(u2, to: clear, in: design)
        try schematic.rotateSymbol(r2, in: design)
        let moved = try #require(schematic.sheets[0].symbols.first { $0.part == u2 })
        let turned = try #require(schematic.sheets[0].symbols.first { $0.part == r2 })
        #expect(moved.userPlaced && turned.userPlaced)
        #expect(ConnectivityVerifier.problems(schematic, design) == [])

        // Add a part, then regenerate: hand-placed symbols stay put.
        var b = DesignBuilder(design: design)
        let c9 = b.add("C9", try Fixtures.symbol("Device:C"), value: "100nF", at: .mm(48, 48))
        design = b.design
        design.nets[design.nets.firstIndex { $0.name == "+3V3" }!].pins.append(PinReference(part: c9, pad: "1"))
        design.nets[design.nets.firstIndex { $0.name == "GND" }!].pins.append(PinReference(part: c9, pad: "2"))
        let (regenerated, repairs) = generate(design, previous: schematic)
        let symbols = regenerated.sheets.flatMap(\.symbols)
        #expect(symbols.first { $0.part == u2 } == moved)
        #expect(symbols.first { $0.part == r2 } == turned)
        #expect(symbols.contains { $0.part == c9 })
        #expect(ConnectivityVerifier.problems(regenerated, design) == [])
        #expect(repairs == 0)
        // Nothing the generator places lands on the hand-placed module (R2,
        // turned by hand where it was, may: both are the person's choice).
        let body = try #require(bodyBounds(moved, design: design))
        for other in regenerated.sheets[0].symbols where other.part != u2 && !other.userPlaced {
            #expect(!interiorsOverlap(try #require(bodyBounds(other, design: design)), body), "\(design.parts.first { $0.id == other.part }?.reference ?? "?") at \(other.position) over U2 \(body)")
        }
        // Regenerating again changes nothing.
        #expect(generate(design, previous: regenerated).0 == regenerated)
    }

    // MARK: Editing

    @Test(arguments: ["C3", "R1", "U1", "J1", "D1", "SW1"])
    func movingOrTurningASymbolKeepsItConnected(_ reference: String) throws {
        let design = try TestDesigns.esp32()
        let part = try #require(design.parts.first { $0.reference == reference }).id
        var (schematic, _) = generate(design)
        let before = try #require(schematic.sheets[0].symbols.first { $0.part == part })
        try schematic.moveSymbol(part, to: try freeSpot(in: schematic, design: design) + .mm(0.3, -0.1), in: design)
        let after = try #require(schematic.sheets[0].symbols.first { $0.part == part })
        #expect(after.userPlaced)
        #expect(Schematic.isOnGrid(after.position))
        #expect(ConnectivityVerifier.problems(schematic, design) == [])
        try schematic.rotateSymbol(part, in: design)
        #expect(schematic.sheets[0].symbols.first { $0.part == part }?.rotation == before.rotation.adding(.r90))
        #expect(ConnectivityVerifier.problems(schematic, design) == [])
    }

    /// A spot well clear of everything on the first sheet, where a moved symbol
    /// can't land on other wires or pins.
    private func freeSpot(in schematic: Schematic, design: Design) throws -> Point {
        let sheet = schematic.sheets[0]
        var taken = sheet.blocks.map(\.frame) + [sheet.titleBlock]
        taken += sheet.symbols.compactMap { bodyBounds($0, design: design) }
        let area = sheet.drawingArea
        let clearance = Length.mm(35)
        var y = area.max.y - clearance
        while y > area.min.y + clearance {
            var x = area.min.x + clearance
            while x < area.max.x - clearance {
                let zone = Rect(Point(x: x - clearance, y: y - clearance), Point(x: x + clearance, y: y + clearance))
                if !taken.contains(where: { interiorsOverlap($0, zone) }) {
                    return Schematic.snap(Point(x: x, y: y))
                }
                x = x + .mm(5)
            }
            y = y - .mm(5)
        }
        Issue.record("no free spot")
        return .zero
    }

    @Test func editingAMissingSymbolThrows() throws {
        let design = try TestDesigns.regulator()
        var (schematic, _) = generate(design)
        #expect(throws: Schematic.EditError.symbolNotFound) {
            try schematic.moveSymbol(ID<Part>(), to: .zero, in: design)
        }
    }

    // MARK: PDF

    @Test func pdfHasOnePagePerSheet() throws {
        for design in [try TestDesigns.esp32(), try TestDesigns.large()] {
            let (schematic, _) = generate(design)
            let data = SchematicPDF.render(schematic, design: design, title: "Test")
            #expect(data.starts(with: Array("%PDF".utf8)))
            let document = try #require(CGDataProvider(data: data as CFData).flatMap(CGPDFDocument.init))
            #expect(document.numberOfPages == schematic.sheets.count)
            let page = try #require(document.page(at: 1))
            let box = page.getBoxRect(.mediaBox)
            let size = schematic.sheets[0].size
            #expect(abs(box.width - size.width.millimeters * 72 / 25.4) < 0.5)
            #expect(abs(box.height - size.height.millimeters * 72 / 25.4) < 0.5)
        }
    }

    @Test func rendersTheESP32ExampleForReview() throws {
        let design = try TestDesigns.esp32()
        let (schematic, _) = generate(design)
        let data = SchematicPDF.render(schematic, design: design, title: "ESP32-S3 sensor board")
        let url = FileManager.default.temporaryDirectory.appending(path: "simplePCB-esp32-schematic.pdf")
        try data.write(to: url)
        print("Rendered ESP32 schematic: \(url.path)")
        #expect(FileManager.default.fileExists(atPath: url.path))
    }
}
