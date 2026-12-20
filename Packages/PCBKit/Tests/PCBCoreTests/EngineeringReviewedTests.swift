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

    // What the review verified is of the board as it was, too.

    let fuse = PointCheck(point: "lithium:A fuse sized for the pack sits close to the battery connector.", verdict: .verified, note: "F1 is 3 mm from BT1.")

    func checked() throws -> Design {
        var design = Design(parts: [led])
        try DesignEdit.engineeringReview(passed: true, points: [fuse]).apply(to: &design)
        return design
    }

    @Test func movingAPartEmptiesWhatWasVerified() throws {
        var design = try checked()
        #expect(design.intent.pointChecks == [fuse] && design.intent.engineeringReviewed)
        try DesignEdit.movePart(led.id, to: Placement(position: .mm(5, 5))).apply(to: &design)
        #expect(design.intent.pointChecks.isEmpty && !design.intent.engineeringReviewed)
    }

    @Test func theUsersSafetyReviewKeepsWhatWasVerified() throws {
        var design = try checked()
        try DesignEdit.markReviewed.apply(to: &design)
        #expect(design.intent.pointChecks == [fuse])
    }

    /// The AI's change arrives as a whole new board made from the old one,
    /// answers and all: they go with the old board.
    @Test func anAIChangeEmptiesWhatWasVerified() throws {
        var design = try checked()
        var changed = design
        changed.parts[0].reference = "D2"
        try DesignEdit(name: "Change") { [changed] in $0 = changed }.byAI.apply(to: &design)
        #expect(design.intent.pointChecks.isEmpty)
    }

    /// A review that left problems still records the points it answered,
    /// without calling the board reviewed.
    @Test func aReviewThatLeftProblemsRecordsItsPoints() throws {
        var design = Design(parts: [led])
        try DesignEdit.engineeringReview(passed: false, points: [fuse]).apply(to: &design)
        #expect(design.intent.pointChecks == [fuse] && !design.intent.engineeringReviewed)
    }

    @Test func whatWasVerifiedIsSavedWithTheBoard() throws {
        let design = try checked()
        let saved = try JSONEncoder().encode(design.intent)
        #expect(try JSONDecoder().decode(Intent.self, from: saved).pointChecks == [fuse])
        // A board without any is written as it always was.
        let plain = try JSONEncoder().encode(Intent())
        #expect(!String(decoding: plain, as: UTF8.self).contains("pointChecks"))
        let older = #"{"description":"","decisions":[]}"#.data(using: .utf8)!
        #expect(try JSONDecoder().decode(Intent.self, from: older).pointChecks.isEmpty)
    }

    @Test func olderFilesDecodeUnreviewed() throws {
        let json = #"{"description":"","decisions":[]}"#.data(using: .utf8)!
        #expect(try !JSONDecoder().decode(Intent.self, from: json).engineeringReviewed)
    }
}
