import Foundation
import PCBCore
import PCBLibrary
import Testing
@testable import PCBAI

/// A plan from testing on iPhone: "30 × 30 mm, ESP32-S3, USB-C, BOOT and
/// RST on one side; a button in the centre with addressable LEDs in a circle
/// around it on the other", on a board already set to 93 × 69.5 mm.
struct PlanRingTests {
    /// The parts that plan used.
    static func found(_ query: String, footprint: String) -> String {
        PartLibrary.builtIn.search(query, limit: 20).first { $0.footprint.id.contains(footprint) }?.id ?? "missing \(query)"
    }
    static let led = found("WS2812B 2020", footprint: "WS2812B-2020")
    static let module = found("ESP32-S3-MINI-1U", footprint: "MINI-1U")

    let plan = DesignPlan(
        summary: "",
        board: .init(width: .mm(30), height: .mm(30), cornerRadius: .mm(2), copperLayers: 2, holeCount: 0, holeDiameter: .mm(3.2), holeInset: .mm(4)),
        parts: [
            .init(libraryID: Self.module, label: "ESP32-S3", side: .bottom),
            .init(libraryID: "usb-c-16p", label: "USB-C", placement: .bottom, atEdge: true, side: .bottom),
            .init(libraryID: "sw-tl3342", quantity: 2, label: "BOOT and RST", placement: .bottom, side: .bottom),
            .init(libraryID: "sw-6mm", label: "Centre button", placement: .center),
            .init(libraryID: Self.led, quantity: 16, label: "LED ring", placement: .center, ringAround: "Centre button"),
        ]
    )

    /// The size in the request wins over the one the board had.
    @Test func aSizeFromTheRequestReplacesTheBoardsSize() throws {
        var design = Design()
        try DesignEdit.setOutline(.rectangle(width: .mm(93), height: .mm(69.5), cornerRadius: .mm(2))).apply(to: &design)
        #expect(design.intent.boardSize != nil)
        try plan.edit(library: .builtIn, description: "30x30mm board").apply(to: &design)
        let bounds = design.board.bounds
        #expect(bounds.width < .mm(60) && bounds.width == bounds.height, "square, near 30 mm: \(bounds)")
        #expect(design.intent.boardSize == Size(width: bounds.width, height: bounds.height))
    }

    @Test func copiesGoRoundTheirCentrePartInACircle() throws {
        var design = Design()
        try plan.edit(library: .builtIn, description: "ring").apply(to: &design)
        let buttonFootprint = try #require(PartLibrary.builtIn.part(id: "sw-6mm")).footprint.id
        let ledFootprint = try #require(PartLibrary.builtIn.part(id: Self.led)).footprint.id
        let button = try #require(design.parts.first { $0.library.footprint == buttonFootprint })
        let leds = design.parts.filter { $0.library.footprint == ledFootprint }
        #expect(leds.count == 16)
        func middle(_ part: Part) -> Point { part.placement.apply(to: design.footprint(of: part)?.claimedBounds.center ?? .zero) }
        let distances = leds.map { hypot((middle($0).x - middle(button).x).millimeters, (middle($0).y - middle(button).y).millimeters) }
        let radius = try #require(distances.first)
        #expect(distances.allSatisfy { abs($0 - radius) < 0.01 }, "\(distances)")
        #expect(leds.allSatisfy { $0.placement.side == button.placement.side })
        // Far enough out to clear the button, and nothing overlaps.
        #expect(radius > 4)
        let names = Dictionary(uniqueKeysWithValues: design.parts.map { ($0.id, "\($0.reference) \($0.placement.position) \($0.placement.side)") })
        #expect(design.placementIssues().isEmpty, "\(design.placementIssues()) \(names) board \(design.board.bounds)")
    }
}

/// A plan's title names the board's file.
struct BoardTitleTests {
    @Test func titlesAreFitForFileNames() {
        #expect(DesignPlan.fileTitle("ESP32-S3 LED Ring") == "ESP32-S3 LED Ring")
        #expect(DesignPlan.fileTitle("Motor/Servo: Driver\nsecond line") == "Motor-Servo- Driver")
        #expect(DesignPlan.fileTitle(String(repeating: "a", count: 80)).count == 40)
    }

    @Test func aPlansTitleGoesWithTheBoard() throws {
        var plan = DesignPlan(summary: "", board: .init(width: .mm(30), height: .mm(20), cornerRadius: .zero, copperLayers: 2, holeCount: 0, holeDiameter: .mm(3.2), holeInset: .mm(3)), parts: [.init(libraryID: "led-0603", label: "LED")])
        plan.title = "Status Light"
        var design = Design()
        try plan.edit(library: .builtIn, description: "a light").apply(to: &design)
        #expect(design.intent.title == "Status Light")
        let decoded = try JSONDecoder().decode(Design.self, from: JSONEncoder().encode(design))
        #expect(decoded.intent.title == "Status Light")
    }
}
