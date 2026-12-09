import Foundation
import PCBCore
import Synchronization
import Testing
@testable import PCBLibrary

/// The part pack format, lazy parts and generated bodies, on small data.
@Suite struct PartPackTests {
    private func footprint(_ id: String, pads: [String]) -> Footprint {
        Footprint(id: id, summary: "test", pads: pads.enumerated().map { index, number in
            Pad(number: number, kind: .smd, shape: .rectangle, position: .mm(Double(index), 0), size: .mm(0.5, 0.5))
        })
    }

    private func symbol(_ id: String, pins: [String]) -> Symbol {
        Symbol(id: id, summary: "test symbol", referencePrefix: "U", units: [SymbolUnit(number: 1, pins: pins.map {
            SymbolPin(number: $0, name: "P\($0)", electricalType: .passive, position: .zero, orientation: .right, length: .mm(2.54))
        })])
    }

    @Test func roundTrip() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "partpack-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let footprints = [footprint("Lib:B", pads: ["1", "2"]), footprint("Lib:A", pads: ["1", "2", "3"])]
        // Two symbols with the same drawing share one units item.
        let symbols = [symbol("S:Two", pins: ["1", "2"]), symbol("S:Three", pins: ["1", "2", "3"]), symbol("S:Three2", pins: ["1", "2", "3"])]
        let entries = [
            PartPack.Entry(id: "S:Three", name: "Three", summary: "tab\there", category: .ics, referencePrefix: "U", keywords: ["a", "b"], footprint: 1, symbol: 1),
            PartPack.Entry(id: "S:Two", name: "Two", summary: "", category: .passives, referencePrefix: "R", keywords: [], value: "10k", footprint: 0, symbol: 0),
            PartPack.Entry(id: "plain", name: "Plain", summary: "no symbol", category: .other, referencePrefix: "J", keywords: [], footprint: 0, symbol: nil),
        ]
        try PartPack.write(entries: entries, footprints: footprints, symbols: symbols, to: directory)

        let pack = try PartPack(directory: directory)
        #expect(pack.entries.map(\.id) == ["S:Three", "S:Two", "plain"])
        #expect(pack.entries[0].summary == "tab here" && pack.entries[0].keywords == ["a", "b"] && pack.entries[0].category == .ics)
        #expect(pack.entries[1].value == "10k" && pack.entries[1].mpn == nil)
        let parts = pack.parts()
        #expect(parts[0].footprintID == "Lib:A" && parts[0].footprint == footprints[1])
        #expect(parts[0].symbol == symbols[1])
        #expect(parts[1].footprint == footprints[0] && parts[1].symbol == symbols[0])
        #expect(parts[2].symbol == nil)
        // Stored by id: S:Three, S:Three2, S:Two.
        #expect(pack.symbolCount == 3)
        #expect(try pack.symbol(at: 1) == symbols[2])
    }

    @Test func lazyPartLoadsOnceAndSharesCopies() {
        let loads = Mutex(0)
        let footprint = footprint("Lib:A", pads: ["1"])
        let lazy = LibraryPart(id: "x", name: "X", summary: "", category: .other, referencePrefix: "U", footprintID: "Lib:A") {
            loads.withLock { $0 += 1 }
            return (footprint, nil)
        }
        let copy = lazy
        #expect(loads.withLock { $0 } == 0)
        #expect(lazy.footprintID == "Lib:A")
        #expect(copy.footprint == footprint && lazy.footprint == footprint)
        #expect(loads.withLock { $0 } == 1)

        var edited = lazy
        edited.footprint.height = .mm(2)
        #expect(edited.footprint.height == .mm(2) && lazy.footprint.height == .zero)
        #expect(edited != lazy)
        let eager = LibraryPart(id: "x", name: "X", summary: "", category: .other, referencePrefix: "U", footprint: footprint)
        #expect(eager == lazy && eager.hashValue == lazy.hashValue)
    }

    @Test func lazyPartEncodesLikeAnEagerOne() throws {
        let footprint = footprint("Lib:A", pads: ["1", "2"])
        let symbol = symbol("S:A", pins: ["1", "2"])
        let lazy = LibraryPart(id: "a", name: "A", summary: "s", category: .ics, keywords: ["k"], referencePrefix: "U", footprintID: "Lib:A", mpn: "M") {
            (footprint, symbol)
        }
        let eager = LibraryPart(id: "a", name: "A", summary: "s", category: .ics, keywords: ["k"], referencePrefix: "U", footprint: footprint, mpn: "M", symbol: symbol)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        #expect(try encoder.encode(lazy) == encoder.encode(eager))
        #expect(try JSONDecoder().decode(LibraryPart.self, from: encoder.encode(lazy)) == eager)
    }

    @Test func generatedBody() throws {
        let body = GeneratedBody(style: .ic, size: SIMD3(4.9, 3.9, 1.75), center: SIMD2(0, -0.5))
        #expect(body.name == "simplePCB_Body:ic:4.9x3.9x1.75@0,-0.5")
        #expect(GeneratedBody(name: body.name) == body)
        #expect(GeneratedBody(name: "simplePCB_Body:ic:1x1@0,0") == nil)
        #expect(GeneratedBody(name: "SOT-23") == nil)
        let bounds = try #require(body.mesh().bounds)
        #expect(abs(bounds.min.z) < 1e-6 && abs(bounds.max.z - 1.75) < 1e-5)
        #expect(abs(bounds.min.y + 2.45) < 1e-5 && abs(bounds.max.x - 2.45) < 1e-5)

        // The library makes the mesh from the name alone.
        let library = PartLibrary(parts: [])
        #expect(library.mesh(named: body.name) == body.mesh())
    }

    /// Push buttons without a converted model look like buttons, not black
    /// boxes, including in packs built before the button style (seen in
    /// testing: every 12 x 12 mm switch was a black square).
    @Test func pushButtonsGetAPlunger() throws {
        let body = GeneratedBody(style: .button, size: SIMD3(12, 12, 4.3), center: SIMD2(0, 0))
        let mesh = body.mesh()
        #expect(mesh.submeshes.map(\.name) == ["body", "cover", "plunger"])
        let bounds = try #require(mesh.bounds)
        #expect(abs(bounds.max.z - 4.3) < 1e-4 && abs(bounds.max.x - 6) < 1e-4)
        for submesh in mesh.submeshes {
            #expect(submesh.indices.allSatisfy { Int($0) < submesh.positions.count })
        }

        var footprint = Footprint(id: "Button_Switch_SMD:SW_Push_1P1T_NO_CK_PTS125Sx43SMTR")
        footprint.model = ModelReference(name: GeneratedBody(style: .black, size: SIMD3(12, 12, 4.3), center: SIMD2(0, 0)).name, offset: [0, 0, 0], rotation: [0, 0, 0])
        GeneratedBody.upgrade(&footprint)
        #expect(footprint.model.flatMap { GeneratedBody(name: $0.name) }?.style == .button)

        // A slide switch or a header stays a box.
        for id in ["Button_Switch_SMD:SW_SPDT_PCM12", "Connector_PinHeader_2.54mm:PinHeader_1x04_P2.54mm_Vertical"] {
            var other = Footprint(id: id)
            other.model = footprint.model.map { ModelReference(name: GeneratedBody(style: .black, size: SIMD3(4, 2, 2), center: SIMD2(0, 0)).name, offset: $0.offset, rotation: $0.rotation) }
            GeneratedBody.upgrade(&other)
            #expect(other.model.flatMap { GeneratedBody(name: $0.name) }?.style == .black)
        }
    }

    @Test func searchRanksCuratedFirstAndBrowsesCurated() {
        let curated = LibraryPart(id: "c-0805", name: "Capacitor 0805", summary: "", category: .passives, keywords: ["capacitor"], referencePrefix: "C", footprint: footprint("Capacitor_SMD:C_0805_2012Metric", pads: ["1", "2"]))
        let extended = LibraryPart(id: "Device:C@Capacitor_SMD:C_0805_2012Metric_Pad1.18x1.45mm_HandSolder", name: "Capacitor 0805 2012Metric Pad1.18x1.45mm hand solder", summary: "", category: .passives, keywords: ["capacitor"], referencePrefix: "C", footprint: footprint("Capacitor_SMD:C_0805_2012Metric_Pad1.18x1.45mm_HandSolder", pads: ["1", "2"]))
        let other = LibraryPart(id: "Amplifier_Operational:LM358", name: "LM358", summary: "Dual op-amp", category: .ics, referencePrefix: "U", footprint: footprint("Package_DIP:DIP-8_W7.62mm", pads: ["1"]))
        let library = PartLibrary(curated: [curated], extended: [extended, other])
        #expect(library.search("capacitor 0805").map(\.id) == [curated.id, extended.id])
        #expect(library.search("lm358").map(\.id) == [other.id])
        #expect(library.search("dip8").map(\.id) == [other.id])
        #expect(library.search("").map(\.id) == [curated.id])
        #expect(library.search("", category: .passives).map(\.id) == [curated.id, extended.id])
        #expect(library.search("capacitor", limit: 1).map(\.id) == [curated.id])
        #expect(library.isCurated(curated.id) && !library.isCurated(other.id))
        #expect(library.part(id: other.id)?.name == "LM358")
        #expect(library.parts.map(\.id) == [curated.id] && library.allParts.count == 3)
    }
}
