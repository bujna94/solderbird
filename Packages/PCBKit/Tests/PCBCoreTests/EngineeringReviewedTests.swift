import Foundation
import Testing
@testable import PCBCore

/// The engineering review is of the board as it was: any change to the
/// board clears it, a change to only what's recorded about it doesn't.
struct EngineeringReviewedTests {
    let led = Part(reference: "D1", library: LibraryReference(footprint: "LED_SMD:LED_0603_1608Metric"))

    func reviewed() throws -> Design {
        var design = Design(parts: [led])
        try DesignEdit.markEngineeringReviewed.apply(to: &design)
        return design
    }

    @Test func movingAPartClearsIt() throws {
        var design = try reviewed()
        #expect(design.intent.engineeringReviewed)
        try DesignEdit.movePart(led.id, to: Placement(position: .mm(5, 5))).apply(to: &design)
        #expect(!design.intent.engineeringReviewed)
    }

    @Test func theUsersSafetyReviewKeepsIt() throws {
        var design = try reviewed()
        try DesignEdit.markReviewed.apply(to: &design)
        #expect(design.intent.engineeringReviewed && design.intent.reviewed)
    }

    @Test func anAIChangeClearsIt() throws {
        var design = try reviewed()
        try DesignEdit(name: "Rename") { $0.parts[0].reference = "D2" }.byAI.apply(to: &design)
        #expect(!design.intent.engineeringReviewed)
    }

    @Test func olderFilesDecodeUnreviewed() throws {
        let json = #"{"description":"","decisions":[]}"#.data(using: .utf8)!
        #expect(try !JSONDecoder().decode(Intent.self, from: json).engineeringReviewed)
    }
}
