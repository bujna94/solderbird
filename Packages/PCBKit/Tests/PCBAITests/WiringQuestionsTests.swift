import Foundation
import PCBCore
import PCBLibrary
import Testing
@testable import PCBAI

/// Before wiring, Claude may stop and ask what it can't tell from the board.
struct WiringQuestionsTests {
    let question: JSONValue = [
        "id": "led-data-pin", "question": "Which GPIO drives the LED ring?", "recommended": "io38",
        "options": [
            ["id": "io38", "title": "GPIO 38", "detail": "Next to the ring."],
            ["id": "io48", "title": "GPIO 48", "detail": "The dev-kit's LED pin."],
        ],
    ]

    func board() throws -> Design {
        var design = Design(board: .rectangular(width: .mm(60), height: .mm(40)))
        try DesignEdit.place(PartLibrary.builtIn.part(id: "ap2112k-3.3")!, at: Placement(position: .mm(15, 20))).apply(to: &design)
        return design
    }

    @Test func questionsComeBeforeAnyChange() throws {
        let session = CircuitSession(design: try board(), library: .builtIn)
        let outcome = session.handle(name: "ask_questions", input: ["why": "The LED pin isn't given.", "questions": [question]])
        #expect(!outcome.isError)
        let asked = try #require(session.asked)
        #expect(asked.questions.map(\.id) == ["led-data-pin"])
        #expect(asked.questions[0].stage == .wiring && asked.questions[0].recommended == "io38")

        // Once the board has changed, it's too late to ask.
        let late = CircuitSession(design: try board(), library: .builtIn)
        _ = late.handle(name: "add_part", input: ["library_id": "c-0603", "value": "1uF", "near": "U1", "reason": "Output capacitor"])
        #expect(late.handle(name: "ask_questions", input: ["why": "", "questions": [question]]).isError)
        #expect(late.asked == nil)
    }

    @Test func whatsAnsweredIsNotAskedAgain() throws {
        var design = try board()
        design.intent.decisions = [Decision(id: "led-data-pin", question: "Which GPIO?", options: [.init(id: "io38", title: "GPIO 38"), .init(id: "io48", title: "GPIO 48")], recommended: "io38", chosen: "io48", stage: .wiring)]
        let session = CircuitSession(design: design, library: .builtIn)
        #expect(session.handle(name: "ask_questions", input: ["why": "", "questions": [question]]).isError)
        #expect(session.asked == nil)
        #expect(session.brief().contains("Which GPIO? → GPIO 48"))
    }

    /// A change asked for in words is answered in words: no stopping.
    @Test func aRevisionCantAsk() throws {
        let session = CircuitSession(design: try board(), library: .builtIn, revising: true)
        #expect(session.handle(name: "ask_questions", input: ["why": "", "questions": [question]]).isError)
    }

    /// Old boards, saved before questions had a stage, still open.
    @Test func decisionsWithoutAStageStillDecode() throws {
        let json = #"{"id":"a","question":"Q?","options":[{"id":"x","title":"X","detail":""},{"id":"y","title":"Y","detail":""}],"recommended":"x"}"#
        let decision = try JSONDecoder().decode(Decision.self, from: Data(json.utf8))
        #expect(decision.stage == nil)
    }
}
