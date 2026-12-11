import Foundation
import PCBCore
import PCBLibrary
import Testing
@testable import PCBAI

extension MockNetworkTests {
    struct CircuitDesignerTests {
        static func part(_ id: String, prefix: String, pins: [(String, String, SymbolPin.ElectricalType)]) -> LibraryPart {
            let symbol = Symbol(id: "Test:\(id)", referencePrefix: prefix, units: [SymbolUnit(number: 1, pins: pins.map {
                SymbolPin(number: $0.0, name: $0.1, electricalType: $0.2, position: .zero, orientation: .right, length: .mm(2.54))
            })])
            let pads = pins.enumerated().map { index, pin in
                Pad(number: pin.0, kind: .smd, shape: .rectangle, position: .mm(Double(index) - Double(pins.count - 1) / 2, 0), size: .mm(0.5, 0.8))
            }
            let half = Double(pins.count) / 2 + 0.5
            let footprint = Footprint(id: "Test:\(id)", summary: id, pads: pads, courtyard: .rectangle(Rect(.mm(-half, -1), .mm(half, 1))))
            return LibraryPart(id: id, name: id, summary: id, category: .other, referencePrefix: prefix, footprint: footprint, symbol: symbol)
        }

        static let library = PartLibrary(parts: [
            part("mcu", prefix: "U", pins: [("1", "VDD", .powerIn), ("2", "GND", .powerIn), ("3", "IO0", .bidirectional)]),
            part("cap", prefix: "C", pins: [("1", "", .passive), ("2", "", .passive)]),
            part("conn", prefix: "J", pins: [("1", "Pin_1", .passive), ("2", "Pin_2", .passive)]),
        ])

        func toolTurn(_ calls: [(id: String, name: String, input: JSONValue)]) -> String {
            messageStream(
                blocks: calls.map { ["type": "tool_use", "id": .string($0.id), "name": .string($0.name), "input": [:]] },
                deltas: calls.enumerated().map { index, call in
                    ["index": .number(Double(index)), "delta": ["type": "input_json_delta", "partial_json": .string(String(decoding: try! call.input.encoded(), as: UTF8.self))]]
                },
                stopReason: "tool_use"
            )
        }

        @Test func completesACircuitThroughTools() async throws {
            var design = Design(board: .rectangular(width: .mm(50), height: .mm(30)))
            try DesignEdit.place(Self.library.part(id: "mcu")!, at: Placement(position: .mm(25, 15))).apply(to: &design)
            try DesignEdit.place(Self.library.part(id: "conn")!, at: Placement(position: .mm(8, 15))).apply(to: &design)

            MockURLProtocol.reset([
                .init(status: 200, body: toolTurn([
                    ("t1", "add_part", ["library_id": "cap", "value": "100nF", "near": "U1.1", "reason": "Decoupling for U1 VDD"]),
                    ("t2", "connect", ["net": "GND", "pins": ["U1.2", "J1.2"], "net_class": "ground"]),
                    ("t3", "connect", ["net": "+3V3", "pins": ["U1.1", "J1.1"], "net_class": nil]),
                ])),
                .init(status: 200, body: toolTurn([
                    ("t4", "connect", ["net": "+3V3", "pins": ["C1.1"], "net_class": nil]),
                    ("t5", "connect", ["net": "GND", "pins": ["C1.2", "X9.1"], "net_class": nil]),
                ])),
                .init(status: 200, body: toolTurn([
                    ("t6", "connect", ["net": "GND", "pins": ["C1.2"], "net_class": nil]),
                    ("t7", "finish", ["summary": "Added decoupling and power.", "notes": ["Check the supply voltage."]]),
                ])),
            ])

            let designer = CircuitDesigner(client: mockClient(), model: .opus55, library: Self.library)
            let (result, usage) = try await designer.complete(design)

            #expect(MockURLProtocol.requests.count == 3)
            #expect(result.addedParts == ["C1"])
            #expect(result.summary == "Added decoupling and power.")
            #expect(result.notes == ["Check the supply voltage."])
            #expect(result.remainingProblems.isEmpty)
            let nets = Dictionary(uniqueKeysWithValues: result.design.nets.map { ($0.name, $0) })
            #expect(nets["GND"]?.pins.count == 3)
            #expect(nets["GND"]?.netClass == .ground)
            #expect(nets["+3V3"]?.netClass == .power)
            let capacitor = try #require(result.design.parts.first { $0.reference == "C1" })
            #expect(capacitor.value == "100nF")
            #expect(capacitor.origin == .ai)
            #expect(capacitor.reason == "Decoupling for U1 VDD")
            #expect(capacitor.placement.position.distance(to: .mm(24, 15)) < .mm(6))
            #expect(usage.outputTokens == 126)

            // The bad pin in the second turn came back as an error result.
            let third = try JSONValue.decode(try #require(MockURLProtocol.requests[2].httpBody))
            let lastUser = try #require(third["messages"]?.arrayValue?.last)
            let results = try #require(lastUser["content"]?.arrayValue)
            #expect(results.count == 2)
            #expect(results[1]["is_error"] == true)
            #expect(results[1]["tool_use_id"] == "t5")
            // The brief told the model where the pins are.
            let first = try JSONValue.decode(try #require(MockURLProtocol.requests[0].httpBody))
            let brief = first["messages"]?.arrayValue?.first?["content"]?.stringValue ?? ""
            #expect(brief.contains("1 VDD power_in @("))
            // Its tools, and asking before wiring.
            #expect(first["tools"]?.arrayValue?.count == 12)
        }

        /// A net of no pins or one pin connects nothing: it's refused, not
        /// left on the board as an empty name. And a net that loses its
        /// last pin stays while copper is on it.
        @Test func aNetNeedsPinsAndKeepsItsCopper() async throws {
            var design = Design(board: .rectangular(width: .mm(50), height: .mm(30)))
            try DesignEdit.place(Self.library.part(id: "mcu")!, at: Placement(position: .mm(25, 15))).apply(to: &design)
            try DesignEdit.place(Self.library.part(id: "conn")!, at: Placement(position: .mm(8, 15))).apply(to: &design)
            let mcu = try #require(design.parts.first { $0.reference == "U1" }).id
            let ground = Net(name: "GND", netClass: .ground, pins: [PinReference(part: mcu, pad: "2")])
            design.nets.append(ground)
            design.zones.append(Zone(net: ground.id, layer: .top, outline: .rectangle(Rect(.mm(0, 0), .mm(50, 30)))))

            MockURLProtocol.reset([
                .init(status: 200, body: toolTurn([
                    ("t1", "connect", ["net": "EMPTY", "pins": []]),
                    ("t2", "connect", ["net": "LONELY", "pins": ["U1.3", "U1.3"]]),
                    ("t3", "disconnect", ["pin": "U1.2"]),
                    ("t4", "connect", ["net": "+3V3", "pins": ["U1.1", "J1.1"]]),
                ])),
                .init(status: 200, body: messageStream(blocks: [["type": "text", "text": ""]], deltas: [["index": 0, "delta": ["type": "text_delta", "text": "Stopping."]]])),
            ])
            let (result, _) = try await CircuitDesigner(client: mockClient(), model: .opus55, library: Self.library).complete(design)
            let second = try JSONValue.decode(try #require(MockURLProtocol.requests[1].httpBody))
            let results = try #require(second["messages"]?.arrayValue?.last?["content"]?.arrayValue)
            #expect(results.count == 4)
            #expect(results[0]["is_error"] == true)
            #expect(results[1]["is_error"] == true)
            #expect(results[2]["is_error"] != true)
            #expect(Set(result.design.nets.map(\.name)) == ["GND", "+3V3"])
            // The pour still has its net.
            #expect(result.design.zones.allSatisfy { zone in result.design.nets.contains { $0.id == zone.net } })
        }

        @Test func finishIsRefusedWhileErrorsRemain() async throws {
            var design = Design(board: .rectangular(width: .mm(50), height: .mm(30)))
            try DesignEdit.place(Self.library.part(id: "mcu")!, at: Placement(position: .mm(25, 15))).apply(to: &design)
            MockURLProtocol.reset([
                .init(status: 200, body: toolTurn([("t1", "finish", ["summary": "Done", "notes": []])])),
                .init(status: 200, body: messageStream(blocks: [["type": "text", "text": ""]], deltas: [["index": 0, "delta": ["type": "text_delta", "text": "Stopping."]]])),
            ])
            let (result, _) = try await CircuitDesigner(client: mockClient(), model: .opus55, library: Self.library).complete(design)
            // The first finish was rejected with the ERC errors, so Claude got another turn.
            let second = try JSONValue.decode(try #require(MockURLProtocol.requests[1].httpBody))
            let rejection = second["messages"]?.arrayValue?.last?["content"]?.arrayValue?.first
            #expect(rejection?["is_error"] == true)
            #expect(rejection?["content"]?.stringValue?.contains("power input") == true)
            #expect(result.remainingProblems.contains { $0.kind == .unconnectedPowerPin })
        }
    }
}
