import PCBCore
import PCBLibrary
import Testing
@testable import PCBAI

struct PlanApplicationTests {
    /// Mounting holes listed as parts become the board's holes instead of a
    /// second set placed wherever there's room (seen in an evaluation).
    @Test func listedMountingHolesBecomeBoardHoles() throws {
        let board = DesignPlan.Board(width: .mm(100), height: .mm(60), cornerRadius: .mm(1), copperLayers: 2, holeCount: 4, holeDiameter: .mm(3.2), holeInset: .mm(5))
        let plan = DesignPlan(summary: "", board: board, parts: [
            .init(libraryID: "mh-m3", quantity: 4, label: "Mounting hole"),
            .init(libraryID: "led-0603", label: "LED"),
        ])
        var design = Design()
        try plan.edit(library: .builtIn, description: "").apply(to: &design)
        #expect(design.board.holes.count == 4)
        #expect(design.parts.map(\.reference) == ["D1"])

        // Without board holes in the plan, the listed ones still become corner holes.
        var noBoardHoles = plan
        noBoardHoles.board.holeCount = 0
        var other = Design()
        try noBoardHoles.edit(library: .builtIn, description: "").apply(to: &other)
        #expect(other.board.holes.count == 4)
        #expect(other.parts.count == 1)
    }

    /// Whatever sizes a plan carries, a board comes of it: a corner too
    /// round or holes that can't be drilled are kept to what the board can
    /// have, not turned into an error that loses the whole plan.
    @Test func aPlanWithImpossibleSizesStillMakesABoard() throws {
        let board = DesignPlan.Board(width: .mm(30), height: .mm(20), cornerRadius: .mm(50), copperLayers: 2, holeCount: 4, holeDiameter: .zero, holeInset: .mm(-3))
        let plan = DesignPlan(summary: "", board: board, parts: [.init(libraryID: "led-0603", label: "LED")])
        var design = Design()
        try plan.edit(library: .builtIn, description: "").apply(to: &design)
        guard case .rectangle(let width, let height, let radius) = design.board.outline else { Issue.record("Not a rectangle"); return }
        #expect(radius * 2 <= min(width, height))
        #expect(design.board.holes.count == 4)
        #expect(design.board.holes.allSatisfy { $0.diameter >= .mm(1) && $0.position.x > .zero && $0.position.y > .zero && $0.position.x < width && $0.position.y < height })

        // A board too small for four holes has none.
        var tiny = plan
        tiny.board.width = .mm(8)
        tiny.board.height = .mm(4)
        tiny.board.holeDiameter = .mm(3.2)
        var small = Design()
        small.intent.boardSize = Size(width: .mm(8), height: .mm(4))
        try tiny.edit(library: .builtIn, description: "").apply(to: &small)
        #expect(small.board.holes.isEmpty)
    }

    /// Planning again (after the answers change) replaces the AI's parts:
    /// the copper and nets that joined them go too, rather than staying on
    /// the new board as loose tracks (seen on a LiPo charger whose cell
    /// protection was answered away).
    @Test func planningAgainTakesTheOldPartsCopperAway() throws {
        let board = DesignPlan.Board(width: .mm(30), height: .mm(20), cornerRadius: .mm(1), copperLayers: 2, holeCount: 0, holeDiameter: .mm(3), holeInset: .mm(3))
        let plan = DesignPlan(summary: "", board: board, parts: [.init(libraryID: "led-0603", quantity: 2, label: "LED")])
        var design = Design()
        try plan.edit(library: .builtIn, description: "").apply(to: &design)
        let leds = design.parts.map(\.id)
        try DesignEdit.connect(PinReference(part: leds[0], pad: "1"), PinReference(part: leds[1], pad: "1")).apply(to: &design)
        let net = try #require(design.nets.first?.id)
        design.tracks.append(Track(net: net, layer: .top, start: .mm(5, 5), end: .mm(15, 5), width: .mm(0.25), origin: .ai))
        design.vias.append(Via(net: net, position: .mm(15, 5), drill: .mm(0.3), diameter: .mm(0.6), span: .top ... CopperLayer(index: 1), origin: .ai))

        var smaller = plan
        smaller.parts = [.init(libraryID: "led-0603", label: "LED")]
        try smaller.edit(library: .builtIn, description: "").apply(to: &design)
        #expect(design.parts.count == 1)
        #expect(design.tracks.isEmpty)
        #expect(design.vias.isEmpty)
        #expect(design.nets.isEmpty)
    }

    /// The board is finished when the double-check starts. If the AI can't
    /// be asked for a fix, the board stands as it is with its problems
    /// listed, rather than being lost with the failure.
    @Test func aFailedFixKeepsTheBoard() async throws {
        var design = Design(board: .rectangular(width: .mm(40), height: .mm(30)))
        let led = try #require(PartLibrary.builtIn.part(id: "led-0603"))
        try DesignEdit.place(led, at: Placement(position: .mm(10, 10))).apply(to: &design)
        try DesignEdit.place(led, at: Placement(position: .mm(10.3, 10))).apply(to: &design)
        let (kept, check) = try await DoubleCheck.run(design, revise: { _, _ in throw ClaudeError.overloaded }, status: { _ in }, routingProgress: { _ in })
        #expect(kept == design)
        #expect(!check.found.isEmpty)
        #expect(check.remaining == check.found)
        #expect(check.stoppedEarly != nil)
        #expect(check.summary.contains("couldn't be reached"))
    }

    /// Numbers a model wrote are read without stopping the app, whatever
    /// they are.
    @Test func readsAnyNumberAModelWrites() throws {
        #expect(JSONValue.number(1e300).intValue == 1_000_000_000)
        #expect(JSONValue.number(-1e300).intValue == -1_000_000_000)
        #expect(JSONValue.number(.nan).intValue == nil)
        #expect(JSONValue.number(.infinity).intValue == nil)
        #expect(JSONValue.number(3.9).intValue == 3)
        let json: JSONValue = ["board": ["width_mm": -4, "height_mm": 1e9, "corner_radius_mm": 400, "copper_layers": 1e40, "mounting_holes": ["count": 1e40, "diameter_mm": 0, "inset_mm": -2]], "parts": []]
        let plan = try DesignPlanner(client: mockClient(), model: .opus55, library: .builtIn).parse(json)
        #expect(plan.board.width == .mm(5))
        #expect(plan.board.height == Board.largestSide)
        #expect(plan.board.cornerRadius == .mm(2.5))
        #expect(plan.board.copperLayers == 2)
        #expect(plan.board.holeDiameter == .mm(1))
        #expect(plan.board.holeInset == .mm(1))
    }

    /// Updating with answers never asks an answered question again: it
    /// keeps its wording and answer even when the new plan rewords it or
    /// leaves it out (seen with "How should the ESP32 measure battery…").
    @Test func answeredQuestionsAreNeverAskedAgain() throws {
        func decision(_ id: String, _ question: String, chosen: String? = nil) -> Decision {
            Decision(id: id, question: question, options: [.init(id: "a", title: "A"), .init(id: "b", title: "B")], recommended: "a", chosen: chosen)
        }
        let earlier = [decision("module", "Which module?", chosen: "a"), decision("battery", "How to measure the battery?", chosen: "b"), decision("holes", "Mounting holes?")]
        let new = [decision("battery", "How should the ESP32 measure battery voltage and charge %?"), decision("led", "Where does the LED go?")]
        let merged = DesignPlan.merge(new, into: earlier)
        #expect(merged.map(\.id) == ["module", "battery", "led"])
        #expect(merged[1].question == "How to measure the battery?" && merged[1].chosen == "b")
    }

    /// A size the user gave the board is theirs: setting it records it, and
    /// a plan that needs a bigger board doesn't take it away.
    @Test func theUsersBoardSizeIsRemembered() throws {
        var design = Design()
        try DesignEdit.setOutline(.rectangle(width: .mm(16), height: .mm(12), cornerRadius: .zero)).apply(to: &design)
        #expect(design.intent.boardSize == Size(width: .mm(16), height: .mm(12)))
        let board = DesignPlan.Board(width: .mm(30), height: .mm(25), cornerRadius: .mm(1), copperLayers: 2, holeCount: 0, holeDiameter: .mm(3.2), holeInset: .mm(3))
        let parts: [DesignPlan.PlannedPart] = [
            .init(libraryID: "usb-c-16p", label: "USB-C", placement: .bottom, atEdge: true),
            .init(libraryID: "mcp73831", label: "Charger"),
            .init(libraryID: "jst-ph-2", label: "Battery", placement: .top, atEdge: true),
        ]
        try DesignPlan(summary: "", board: board, parts: parts).edit(library: .builtIn, description: "x").apply(to: &design)
        // It grows only as far as the parts need, and says so.
        let bounds = design.board.bounds
        #expect(bounds.width > .mm(16) && bounds.width < .mm(30))
        #expect(design.placementIssues().isEmpty)
        #expect(design.intent.boardSize == Size(width: .mm(16), height: .mm(12)))
        let question = design.intent.decisions.first { $0.id == "board-size" }
        #expect(question?.options.first?.title == String(format: "%g × %g mm", bounds.width.millimeters, bounds.height.millimeters))

        // Updating with the answer keeps it.
        design.intent.decisions = design.intent.decisions.map { var d = $0; d.chosen = d.recommended; return d }
        try DesignPlan(summary: "", board: board, parts: parts).edit(library: .builtIn, description: "x").apply(to: &design)
        #expect(design.intent.decisions.first { $0.id == "board-size" }?.chosen == "grow")
    }

    /// A plan that gives up on the user's size too soon (a 30 × 30 mm
    /// ESP32-S3 board came back 50 × 45 mm) keeps it when its parts fit, and
    /// its question about the size goes.
    @Test func theUsersBoardSizeStaysWhenThePartsFit() throws {
        var design = Design()
        try DesignEdit.setOutline(.rectangle(width: .mm(30), height: .mm(30), cornerRadius: .zero)).apply(to: &design)
        let board = DesignPlan.Board(width: .mm(50), height: .mm(45), cornerRadius: .mm(1), copperLayers: 2, holeCount: 0, holeDiameter: .mm(3.2), holeInset: .mm(3))
        let sizeQuestion = Decision(id: "board-size", question: "The parts don't fit on 30 × 30 mm.", options: [.init(id: "grow", title: "50 × 45 mm"), .init(id: "keep", title: "Keep 30 × 30 mm")], recommended: "grow")
        let plan = DesignPlan(summary: "", board: board, parts: [
            .init(libraryID: "mcp73831", label: "Charger"),
            .init(libraryID: "jst-ph-2", label: "Battery", placement: .top, atEdge: true),
        ], decisions: [sizeQuestion])
        try plan.edit(library: .builtIn, description: "x").apply(to: &design)
        #expect(design.board.bounds.width == .mm(30) && design.board.bounds.height == .mm(30))
        #expect(design.parts.count == 2)
        #expect(!design.intent.decisions.contains { $0.id == "board-size" })
    }

    /// A module asked for the middle of a small board moves aside for a
    /// connector at the edge, rather than leave it beside the board (a USB-C
    /// on a 30 × 30 mm ESP32-S3 board did).
    @Test func aCenteredModuleMakesRoomForAnEdgeConnector() throws {
        var design = Design()
        try DesignEdit.setOutline(.rectangle(width: .mm(30), height: .mm(30), cornerRadius: .mm(1.5))).apply(to: &design)
        let board = DesignPlan.Board(width: .mm(30), height: .mm(30), cornerRadius: .mm(1.5), copperLayers: 2, holeCount: 0, holeDiameter: .mm(3.2), holeInset: .mm(3))
        let plan = DesignPlan(summary: "", board: board, parts: [
            .init(libraryID: "RF_Module:ESP32-S3-MINI-1U", label: "MCU", placement: .center),
            .init(libraryID: "usb-c-16p", label: "USB-C", placement: .bottom, atEdge: true),
            .init(libraryID: "jst-ph-2", label: "Battery", placement: .left, atEdge: true),
            .init(libraryID: "sw-tl3342", quantity: 3, label: "Buttons", placement: .right, atEdge: true),
            .init(libraryID: "mcp73831", label: "Charger"),
        ])
        try plan.edit(library: .builtIn, description: "").apply(to: &design)
        #expect(design.parts.count == 7)
        #expect(design.placementIssues().isEmpty, "\(design.placementIssues().map { $0.message(in: design) })")
    }

    /// A board the plan sized grows until its parts fit (a 25 × 20 mm
    /// charger once left its USB-C beside the board); one the user sized
    /// keeps its size.
    @Test func aPlannedBoardGrowsUntilEverythingFits() throws {
        let board = DesignPlan.Board(width: .mm(16), height: .mm(12), cornerRadius: .zero, copperLayers: 2, holeCount: 0, holeDiameter: .mm(3.2), holeInset: .mm(3))
        let plan = DesignPlan(summary: "", board: board, parts: [
            .init(libraryID: "usb-c-16p", label: "USB-C", placement: .bottom, atEdge: true),
            .init(libraryID: "mcp73831", label: "Charger"),
            .init(libraryID: "jst-ph-2", label: "Battery", placement: .top, atEdge: true),
        ])
        var planned = Design()
        try plan.edit(library: .builtIn, description: "").apply(to: &planned)
        let bounds = planned.board.bounds
        #expect(bounds.width > .mm(16))
        #expect(planned.parts.allSatisfy { bounds.contains($0.placement.position) })

        var fixed = Design()
        try DesignEdit.setOutline(.rectangle(width: .mm(16), height: .mm(12), cornerRadius: .zero)).apply(to: &fixed)
        try plan.edit(library: .builtIn, description: "").apply(to: &fixed)
        #expect(fixed.board.bounds.width == .mm(16) && fixed.board.bounds.height == .mm(12))
    }
}

struct SupportPartTidyingTests {
    /// A capacitor added before its pin was known moves next to that pin once
    /// it's wired.
    @Test func supportPartsMoveNextToTheirPins() throws {
        let library = PartLibrary.builtIn
        var design = Design(board: .rectangular(width: .mm(60), height: .mm(40)))
        try DesignEdit.place(library.part(id: "ap2112k-3.3")!, at: Placement(position: .mm(15, 20))).apply(to: &design)
        let session = CircuitSession(design: design, library: library)
        // Added "near" a far corner, as if Claude hadn't decided where it goes.
        _ = session.handle(name: "add_part", input: ["library_id": "c-0603", "value": "1uF", "near": nil, "reason": "Output capacitor"])
        let cap = try #require(session.design.parts.first { $0.reference == "C1" })
        try #require(cap.placement.position.distance(to: .mm(15, 20)).millimeters > 5)
        _ = session.handle(name: "connect", input: ["net": "+3V3", "pins": ["U1.5", "C1.1"]])
        _ = session.handle(name: "connect", input: ["net": "GND", "pins": ["U1.2", "C1.2"]])

        session.tidySupportParts()
        let pin = try #require(session.design.padInstances().first { $0.pin == PinReference(part: session.design.parts[0].id, pad: "5") })
        let capPad = try #require(session.design.padInstances().first { $0.part == cap.id && $0.pad.number == "1" })
        #expect(capPad.center.distance(to: pin.center).millimeters < 3)
        #expect(session.design.placementIssues().isEmpty)
    }

    /// A turned part keeps its turn when it moves next to its pin.
    @Test func tidyingKeepsRotation() throws {
        let library = PartLibrary.builtIn
        var design = Design(board: .rectangular(width: .mm(60), height: .mm(40)))
        try DesignEdit.place(library.part(id: "ap2112k-3.3")!, at: Placement(position: .mm(15, 20))).apply(to: &design)
        try DesignEdit.place(library.part(id: "c-0603")!, at: Placement(position: .mm(50, 30), rotation: .degrees(90))).apply(to: &design)
        let cap = try #require(design.parts.first { $0.reference == "C1" })
        let session = CircuitSession(design: design, library: library)
        _ = session.handle(name: "connect", input: ["net": "+3V3", "pins": ["U1.5", "C1.1"]])
        _ = session.handle(name: "connect", input: ["net": "GND", "pins": ["U1.2", "C1.2"]])

        session.tidySupportParts(references: ["C1"])
        let moved = try #require(session.design.part(cap.id))
        #expect(moved.placement.position.distance(to: .mm(15, 20)).millimeters < 5)
        #expect(moved.placement.rotation == .degrees(90))
    }

    /// Parts placed by each other's chip trade places: each inductor and
    /// capacitor ends next to the pin it serves.
    @Test func supportPartsTradePlaces() throws {
        let library = PartLibrary.builtIn
        var design = Design(board: .rectangular(width: .mm(40), height: .mm(20)))
        try DesignEdit.place(library.part(id: "ap63203")!, at: Placement(position: .mm(8, 10))).apply(to: &design)
        try DesignEdit.place(library.part(id: "ap63203")!, at: Placement(position: .mm(32, 10))).apply(to: &design)
        try DesignEdit.place(library.part(id: "l-xal4040")!, at: Placement(position: .mm(25, 10))).apply(to: &design)
        try DesignEdit.place(library.part(id: "c-0603")!, at: Placement(position: .mm(13, 10))).apply(to: &design)
        let session = CircuitSession(design: design, library: library)
        // L1 is U1's inductor (SW is pin 5); C1 is U2's input capacitor (VIN is pin 3).
        _ = session.handle(name: "connect", input: ["net": "SW1", "pins": ["U1.5", "L1.1"]])
        _ = session.handle(name: "connect", input: ["net": "+5V", "pins": ["L1.2", "U1.1"]])
        _ = session.handle(name: "connect", input: ["net": "VIN2", "pins": ["U2.3", "C1.1"]])
        _ = session.handle(name: "connect", input: ["net": "GND", "pins": ["U1.4", "U2.4", "C1.2"]])

        session.tidySupportParts(references: ["L1", "C1"])
        let pads = session.design.padInstances()
        func pad(_ reference: String, _ number: String) throws -> Point {
            let part = try #require(session.design.parts.first { $0.reference == reference })
            return try #require(pads.first { $0.part == part.id && $0.pad.number == number }).center
        }
        #expect(try pad("L1", "1").distance(to: pad("U1", "5")).millimeters < 5)
        #expect(try pad("C1", "1").distance(to: pad("U2", "3")).millimeters < 4)
        #expect(session.design.placementIssues().isEmpty)
    }

    @Test func onlyPassivesAreTidied() {
        #expect(CircuitSession.isPassive("C12"))
        #expect(CircuitSession.isPassive("FB1"))
        #expect(CircuitSession.isPassive("D3"))
        #expect(!CircuitSession.isPassive("J4"))
        #expect(!CircuitSession.isPassive("Q1"))
        #expect(!CircuitSession.isPassive("U2"))
    }
}

struct PlanSideTests {
    /// Parts the plan puts on the back go there.
    @Test func plannedBackPartsGoOnTheBack() throws {
        let board = DesignPlan.Board(width: .mm(40), height: .mm(30), cornerRadius: .mm(1), copperLayers: 2, holeCount: 0, holeDiameter: .mm(3.2), holeInset: .mm(4))
        let plan = DesignPlan(summary: "", board: board, parts: [
            .init(libraryID: "led-0603", label: "LED"),
            .init(libraryID: "led-0603", label: "LED", side: .bottom),
        ])
        var design = Design()
        try plan.edit(library: .builtIn, description: "").apply(to: &design)
        #expect(design.parts.map(\.placement.side) == [.top, .bottom])
        #expect(design.placementIssues().isEmpty)
    }
}

struct RevisionSessionTests {
    func design() throws -> Design {
        var design = Design(board: .rectangular(width: .mm(40), height: .mm(30)))
        try DesignEdit.place(PartLibrary.builtIn.part(id: "led-0603")!, at: Placement(position: .mm(10, 10))).apply(to: &design)
        return design
    }

    @Test func revisionsCanMoveResizeAndRemove() throws {
        let session = CircuitSession(design: try design(), library: .builtIn, revising: true)
        #expect(session.brief(request: "Move the LED to the right").hasSuffix("The user asks:\nMove the LED to the right"))
        #expect(!session.brief(request: "x").contains("Complete the circuit."))

        let moved = session.handle(name: "move_part", input: ["reference": "D1", "x": 30, "y": 15, "rotation": 90, "side": "bottom"])
        #expect(!moved.isError)
        #expect(session.design.parts[0].placement == Placement(position: .mm(30, 15), rotation: .degrees(90), side: .bottom))

        let resized = session.handle(name: "set_board_size", input: ["width_mm": 25, "height_mm": 20])
        #expect(resized.text.contains("Past the edge now: D1"))

        // Holes for M3 screws, in the corners; a part under one is named.
        let holes = session.handle(name: "set_mounting_holes", input: ["count": 4, "diameter_mm": 3.2, "inset_mm": 3.5])
        #expect(!holes.isError && session.design.board.holes.count == 4, "\(holes.text)")
        #expect(session.design.board.holes.allSatisfy { $0.diameter == .mm(3.2) })
        #expect(!session.handle(name: "set_mounting_holes", input: ["count": 0, "diameter_mm": 3.2, "inset_mm": 3.5]).isError)
        #expect(session.design.board.holes.isEmpty)

        #expect(!session.handle(name: "remove_part", input: ["reference": "D1"]).isError)
        #expect(session.design.parts.isEmpty)
        // An unwired board doesn't hold up finishing.
        #expect(session.handle(name: "finish", input: ["summary": "Removed the LED.", "notes": []]).finish != nil)
    }

    @Test func startCannotMoveOrRemoveTheUsersParts() throws {
        let session = CircuitSession(design: try design(), library: .builtIn)
        #expect(session.handle(name: "move_part", input: ["reference": "D1", "x": 30, "y": 15, "rotation": 0, "side": "top"]).isError)
        #expect(session.handle(name: "remove_part", input: ["reference": "D1"]).isError)
    }
}

struct PlanBoardSizeTests {
    /// A board planned exactly as big as its module (seen in an evaluation)
    /// grows so the module fits; a board with room stays as planned.
    @Test func aBoardGrowsToFitItsBiggestPart() throws {
        let library = PartLibrary.builtIn
        let module = try #require(library.part(id: "esp32-c3-wroom-02"))
        let body = module.footprint.outline.bounds
        let tight = DesignPlan.Board(width: body.width, height: body.height, cornerRadius: .mm(1.3), copperLayers: 2, holeCount: 0, holeDiameter: .mm(3.2), holeInset: .mm(4))
        let plan = DesignPlan(summary: "", board: tight, parts: [.init(libraryID: "esp32-c3-wroom-02", label: "Module", placement: .top, atEdge: true)])
        var design = Design()
        try plan.edit(library: library, description: "").apply(to: &design)
        #expect(design.board.bounds.width > body.width)
        #expect(design.placementIssues().isEmpty)

        var roomy = plan
        roomy.board.width = .mm(60)
        roomy.board.height = .mm(50)
        var other = Design()
        try roomy.edit(library: library, description: "").apply(to: &other)
        #expect(other.board.bounds.width == .mm(60))
    }
}

struct DesignReviewTests {
    /// A clean board has nothing to fix; parts on top of each other are
    /// named, and the request to Claude lists them.
    @Test func reviewNamesWhatTheChecksFind() throws {
        let library = PartLibrary.builtIn
        let resistor = try #require(library.part(id: "r-0805"))
        var design = Design(board: .rectangular(width: .mm(30), height: .mm(20)))
        try DesignEdit.place(resistor, at: Placement(position: .mm(10, 10))).apply(to: &design)
        #expect(DesignReview.findings(in: design).isEmpty)
        try DesignEdit.place(resistor, at: Placement(position: .mm(10.2, 10))).apply(to: &design)
        let findings = DesignReview.findings(in: design)
        #expect(findings == ["R1 and R2 overlap."])
        #expect(DesignReview.request(for: findings).contains("- R1 and R2 overlap."))
    }
}
