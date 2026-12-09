import PCBCore
import Testing
@testable import PCBRules

struct TextCheckTests {
    /// A 50 × 30 mm board with a pad at (10, 10) on the top.
    func board() -> TestDesign {
        var board = TestDesign()
        board.place(at: .mm(10, 10), reference: "J1")
        return board
    }

    @Test func clearTextHasNoIssues() {
        var board = board()
        board.design.texts = [BoardText(text: "GND", position: .mm(25, 15))]
        #expect(board.design.textIssues().isEmpty)
    }

    @Test func textOverExposedPadsIsAWarning() throws {
        var board = board()
        board.design.texts = [BoardText(text: "GND", position: .mm(10, 10))]
        let issues = board.design.textIssues()
        #expect(issues.map(\.kind) == [.overPads])
        #expect(issues.first?.message.contains("J1's pads") == true)
        #expect(issues.first?.parts == board.design.parts.map(\.id))

        let analysis = DesignAnalysis(design: board.design, revision: 0, knowledge: [:])
        let problem = try #require(analysis.problems.first { $0.message.contains("GND") })
        #expect(problem.severity == .warning)
        #expect(problem.location == .mm(10, 10))

        // The pad is on the top; text on the bottom doesn't touch it.
        board.design.texts[0].side = .bottom
        #expect(board.design.textIssues().isEmpty)
    }

    /// Text where a part sits, clear of its pads: the part hides it once
    /// built. Over the part's pads, that's said instead, once.
    @Test func textUnderAPartIsAWarning() throws {
        var design = Design(board: .rectangular(width: .mm(50), height: .mm(30)))
        let diode = Footprint(id: "Diode_SMD:D_SMA", pads: [
            Pad(number: "1", kind: .smd, shape: .rectangle, position: .mm(-2, 0), size: .mm(1.5, 1.7)),
            Pad(number: "2", kind: .smd, shape: .rectangle, position: .mm(2, 0), size: .mm(1.5, 1.7)),
        ], courtyard: .rectangle(Rect(.mm(-3.5, -1.6), .mm(3.5, 1.6))))
        design.footprints = [diode.id: diode]
        design.parts = [Part(reference: "D2", library: LibraryReference(footprint: diode.id), placement: Placement(position: .mm(25, 15)))]
        design.texts = [BoardText(text: "+", position: .mm(25, 15))]
        let issues = design.textIssues()
        #expect(issues.map(\.kind) == [.underPart])
        #expect(issues.first?.message.contains("under D2") == true)

        design.texts[0].position = .mm(23, 15)
        #expect(design.textIssues().map(\.kind) == [.overPads])
        design.texts[0].position = .mm(25, 25)
        #expect(design.textIssues().isEmpty)
    }

    /// Two texts printed over each other on one side: neither reads. Said
    /// once, of the later one; on opposite sides they don't meet.
    @Test func textOverOtherTextIsAWarning() {
        var board = board()
        board.design.texts = [
            BoardText(text: "30V DC 4A MAX", position: .mm(30, 15)),
            BoardText(text: "LOW VOLTAGE ONLY", position: .mm(30, 15.3)),
            BoardText(text: "OK", position: .mm(30, 25)),
        ]
        let issues = board.design.textIssues()
        #expect(issues.map(\.kind) == [.overlapsText])
        #expect(issues.first?.text == board.design.texts[1].id)
        #expect(issues.first?.message.contains("\"30V DC 4A MAX\"") == true)

        board.design.texts[1].side = .bottom
        #expect(board.design.textIssues().isEmpty)
    }

    @Test func textOffTheBoardIsAWarning() throws {
        var board = board()
        board.design.texts = [BoardText(text: "LOW VOLTAGE ONLY", position: .mm(49, 15))]
        #expect(board.design.textIssues().map(\.kind) == [.offBoard])
        let analysis = DesignAnalysis(design: board.design, revision: 0, knowledge: [:])
        #expect(analysis.problems.first { $0.message.contains("board edge") }?.severity == .warning)
    }

    @Test func textTooSmallForTheFab() {
        var board = board()
        board.design.texts = [BoardText(text: "IN", position: .mm(25, 15), height: .mm(0.6), strokeWidth: .mm(0.1))]
        #expect(board.design.textIssues().isEmpty)
        let profile = FabProfile.presets[0]
        #expect(board.design.textIssues(profile: profile).map(\.kind) == [.tooSmall])
    }
}
