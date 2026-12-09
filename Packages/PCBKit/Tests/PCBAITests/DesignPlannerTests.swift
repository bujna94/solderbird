import Foundation
import PCBCore
import PCBLibrary
import Testing
@testable import PCBAI

extension MockNetworkTests {
    struct DesignPlannerTests {
        let planJSON: JSONValue = [
            "summary": "A 200 × 100 mm carrier with a USB-C port and status LED.",
            "board": [
                "width_mm": 200, "height_mm": 100, "corner_radius_mm": 1, "copper_layers": 4,
                "mounting_holes": ["count": 4, "diameter_mm": 3.2, "inset_mm": 10],
            ],
            "parts": [
                ["library_id": "usb-c-16p", "quantity": 1, "label": "USB-C port", "purpose": "Charging", "placement": "bottom", "at_edge": true],
                ["library_id": "led-ws2812b", "quantity": 1, "label": "RGB LED", "purpose": "Status", "placement": "topRight", "at_edge": false],
                ["library_id": "jst-xh-4", "quantity": 2, "label": "Motor connector", "purpose": "NEMA 17", "placement": "left", "at_edge": true],
                ["library_id": "made-up-part", "quantity": 1, "label": "Mystery chip", "purpose": "?", "placement": "center", "at_edge": false],
            ],
            "missing_parts": [
                ["name": "TMC2208 StepStick", "purpose": "Stepper driver", "width_mm": 15.24, "depth_mm": 20.32, "height_mm": 12, "placement": "left", "at_edge": false],
            ],
            "decisions": [
                [
                    "id": "battery-placement", "question": "Where should the 4S battery go?", "recommended": "external",
                    "options": [
                        ["id": "external", "title": "External pack via XT30", "detail": "Keeps the board small."],
                        ["id": "onboard", "title": "4× 18650 holders on the board", "detail": "Uses a lot of board area."],
                    ],
                ],
                ["id": "bad", "question": "Only one option", "recommended": "a", "options": [["id": "a", "title": "A", "detail": ""]]],
            ],
        ]

        func planner() -> DesignPlanner {
            DesignPlanner(client: mockClient(), model: .opus55, library: .builtIn)
        }

        @Test func parsesAPlan() async throws {
            let text = String(decoding: try planJSON.encoded(), as: UTF8.self)
            MockURLProtocol.reset([.init(status: 200, body: messageStream(blocks: [["type": "text", "text": ""]], deltas: [["index": 0, "delta": ["type": "text_delta", "text": .string(text)]]]))])
            let (plan, usage) = try await planner().plan(description: "CM5 carrier")

            #expect(plan.board.width == .mm(200))
            #expect(plan.board.copperLayers == 4)
            #expect(plan.board.holeDiameter == .mm(3.2))
            #expect(plan.parts.map(\.libraryID) == ["usb-c-16p", "led-ws2812b", "jst-xh-4"])
            #expect(plan.parts[2].quantity == 2)
            // An invented id becomes a missing part instead of failing.
            #expect(plan.missingParts.map(\.name) == ["Mystery chip", "TMC2208 StepStick"])
            #expect(plan.decisions.map(\.id) == ["battery-placement"])
            #expect(plan.decisions[0].recommended == "external")
            #expect(usage.outputTokens == 42)

            // The request carries the library catalog and asks for JSON.
            let body = try JSONValue.decode(try #require(MockURLProtocol.requests.first?.httpBody))
            #expect(body["output_config"]?["format"]?["type"] == "json_schema")
            #expect(body["system"]?.arrayValue?.last?["text"]?.stringValue?.contains("usb-c-16p") == true)
        }

        @Test func applyingAPlanBuildsTheBoard() async throws {
            let text = String(decoding: try planJSON.encoded(), as: UTF8.self)
            MockURLProtocol.reset([.init(status: 200, body: messageStream(blocks: [["type": "text", "text": ""]], deltas: [["index": 0, "delta": ["type": "text_delta", "text": .string(text)]]]))])
            let (plan, _) = try await planner().plan(description: "CM5 carrier")

            var design = Design()
            try plan.edit(library: .builtIn, description: "CM5 carrier").apply(to: &design)
            #expect(design.board.bounds == Rect(.zero, .mm(200, 100)))
            #expect(design.board.stackup.copperLayerCount == 4)
            #expect(design.board.holes.count == 4)
            #expect(design.parts.count == 6)
            #expect(design.intent.decisions.count == 1)
            #expect(design.parts.contains { $0.library.footprint.hasPrefix("Placeholder:") })
            #expect(design.placementIssues().isEmpty)
        }

        /// A part beyond the curated list ("a 12x12 button") is searched for
        /// and used, not left as a placeholder (seen in testing).
        @Test func searchesTheWholeLibraryBeforeAPlaceholder() async throws {
            let button = try #require(PartLibrary.builtIn.search("tactile switch 12x12", limit: 5).first { !PartLibrary.builtIn.isCurated($0.id) })
            guard case .object(var object) = planJSON else { return }
            object["parts"] = [["library_id": .string(button.id), "quantity": 1, "label": "Big button", "purpose": "Big button", "placement": "center", "at_edge": false]]
            object["missing_parts"] = []
            let plan = JSONValue.object(object)
            let search = messageStream(
                blocks: [["type": "tool_use", "id": "s1", "name": "search_library", "input": [:]]],
                deltas: [["index": 0, "delta": ["type": "input_json_delta", "partial_json": "{\"query\":\"tactile switch 12x12\"}"]]],
                stopReason: "tool_use"
            )
            let answer = messageStream(blocks: [["type": "text", "text": ""]], deltas: [["index": 0, "delta": ["type": "text_delta", "text": .string(String(decoding: try plan.encoded(), as: UTF8.self))]]])
            MockURLProtocol.reset([.init(status: 200, body: search), .init(status: 200, body: answer)])

            let (planned, usage) = try await planner().plan(description: "ESP32 board with a bigger 12x12 button in the center")
            #expect(planned.parts.map(\.libraryID) == [button.id])
            #expect(planned.missingParts.isEmpty)
            #expect(usage.outputTokens == 84)

            // The search results went back to Claude with the button in them.
            let second = try JSONValue.decode(try #require(MockURLProtocol.requests.last?.httpBody))
            let result = second["messages"]?.arrayValue?.last?["content"]?.arrayValue?.first
            #expect(result?["tool_use_id"] == "s1")
            #expect(result?["content"]?.stringValue?.contains(button.id) == true)
            #expect(second["tools"]?.arrayValue?.first?["name"] == "search_library")
        }

        /// The prompt lists the curated parts only; parts from the extended
        /// library come with the request when it names their part numbers.
        @Test func promptStaysSmallAndCarriesNamedParts() throws {
            let planner = planner()
            let catalog = planner.catalog()
            // A heading for the parts and one for the modules.
            #expect(catalog.split(separator: "\n").count == PartLibrary.builtIn.parts.count + 2)
            #expect(catalog.count < 40_000)
            // Modules get a short line: id, name and size.
            #expect(catalog.contains("- arduino-nano: Arduino Nano, "))
            #expect(!catalog.contains("ATmega328P board, 2× 15 pins"))

            let matches = planner.libraryMatches(for: "A 555 blinker with an NE555, an LM358 buffer and a BME680 at 3.3V, 100nF caps, 50x30 mm board")
            let names = matches.map(\.name)
            #expect(names.contains { $0.hasPrefix("NE555") })
            #expect(names.contains { $0.hasPrefix("LM358") })
            #expect(names.contains("BME680"))
            #expect(matches.count <= 12)
            #expect(matches.allSatisfy { !PartLibrary.builtIn.isCurated($0.id) })
            #expect(planner.libraryMatches(for: "3.3V, 100nF, 50x30 mm, 4S").isEmpty)

            let request = planner.request(description: "Blink an LED with an NE555")
            let prompt = request.messages.first?["content"]?.stringValue ?? ""
            #expect(prompt.contains("Timer:NE555"))
        }

        /// An update tells Claude every question it asked, in its words and
        /// with the answer, and the size the user gave the board.
        @Test func anUpdateCarriesTheQuestionsAndTheBoardSize() {
            var battery = Decision(id: "battery", question: "How should the ESP32 measure the battery?", options: [.init(id: "divider", title: "Voltage divider"), .init(id: "gauge", title: "Fuel-gauge IC")], recommended: "divider")
            battery.chosen = "divider"
            let module = Decision(id: "module", question: "Which ESP32 module?", options: [.init(id: "s3", title: "ESP32-S3-WROOM-1"), .init(id: "c3", title: "ESP32-C3")], recommended: "s3")
            let request = planner().request(description: "x", decisions: [battery, module], boardSize: Size(width: .mm(30), height: .mm(30)))
            let prompt = request.messages.first?["content"]?.stringValue ?? ""
            #expect(prompt.contains("How should the ESP32 measure the battery?"))
            #expect(prompt.contains("the user chose \"divider\" Voltage divider"))
            #expect(prompt.contains("not answered yet, so plan with the recommended option \"s3\""))
            #expect(prompt.contains("never ask any of them again"))
            #expect(prompt.contains("The user has set the board to 30 × 30 mm"))
        }

        @Test func malformedJSONIsReported() async throws {
            let notJSON = messageStream(blocks: [["type": "text", "text": ""]], deltas: [["index": 0, "delta": ["type": "text_delta", "text": "not json"]]])
            MockURLProtocol.reset([.init(status: 200, body: notJSON), .init(status: 200, body: notJSON)])
            await #expect(throws: ClaudeError.self) {
                try await planner().plan(description: "x")
            }
        }

        @Test func anAnswerWithoutAPlanIsAskedForItOnce() async throws {
            let text = String(decoding: try planJSON.encoded(), as: UTF8.self)
            MockURLProtocol.reset([
                .init(status: 200, body: messageStream(blocks: [["type": "text", "text": ""]], deltas: [["index": 0, "delta": ["type": "text_delta", "text": "\n\n"]]])),
                .init(status: 200, body: messageStream(blocks: [["type": "text", "text": ""]], deltas: [["index": 0, "delta": ["type": "text_delta", "text": .string(text)]]])),
            ])
            let (plan, _) = try await planner().plan(description: "CM5 carrier")
            #expect(plan.board.width == .mm(200))
            let second = try JSONValue.decode(try #require(MockURLProtocol.requests.last?.httpBody))
            #expect(second["messages"]?.arrayValue?.last?["content"]?.stringValue?.hasPrefix("Your reply had no plan") == true)
        }
    }
}

struct PlanJSONTests {
    @Test func readsAPlanWrappedInAFenceOrASentence() {
        #expect(DesignPlanner.jsonObject(in: #"{"summary": "x"}"#)?["summary"] == "x")
        #expect(DesignPlanner.jsonObject(in: "Here is the plan:\n```json\n{\"summary\": \"x\"}\n```")?["summary"] == "x")
        #expect(DesignPlanner.jsonObject(in: "No plan here.") == nil)
    }
}
