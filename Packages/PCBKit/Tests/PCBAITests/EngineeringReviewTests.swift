import CoreGraphics
import CoreText
import Foundation
import PCBCore
import PCBLibrary
import Synchronization
import Testing
@testable import PCBAI

/// The engineering review after the checks, and the datasheets read for it.
struct EngineeringReviewTests {
    let wired = try! BoardTextToolTests().wiredBoard()

    func finding(_ problem: String, _ severity: EngineeringReview.Finding.Severity = .fix) -> EngineeringReview.Finding {
        EngineeringReview.Finding(severity: severity, parts: ["U1"], problem: problem, fix: "Change it.", basis: "datasheet p. 1")
    }

    /// Passes handed out in turn, and the checks each was given.
    final class Reviews: Sendable {
        let passes: Mutex<[EngineeringReview.Result]>
        let seen = Mutex<[[String]]>([])
        init(_ passes: [EngineeringReview.Result]) { self.passes = Mutex(passes) }
        var review: DoubleCheck.Review {
            { _, checks, _ in
                self.seen.withLock { $0.append(checks) }
                return DoubleCheck.ReviewPass(result: self.passes.withLock { $0.isEmpty ? EngineeringReview.Result() : $0.removeFirst() })
            }
        }
    }

    /// What the review finds goes to the AI; a second look finds it fixed.
    @Test func whatTheReviewFindsIsFixedAndLookedAtAgain() async throws {
        let reviews = Reviews([
            EngineeringReview.Result(findings: [finding("EN2 is tied low, so the charger ignores ILIM."), finding("Which battery?", .decide)]),
            EngineeringReview.Result(findings: [finding("Which battery?", .decide)]),
        ])
        let asked = Mutex<[String]>([])
        let (design, check) = try await DoubleCheck.run(
            wired,
            revise: { design, request in
                asked.withLock { $0.append(request) }
                var moved = design
                moved.parts[0].placement.position = .mm(31, 15)
                return (moved, ClaudeUsage())
            },
            review: reviews.review,
            status: { _ in },
            routingProgress: { _ in }
        )
        let fromReview = asked.withLock { $0 }.filter { $0.hasPrefix("An engineering review") }
        #expect(fromReview.count == 1)
        #expect(fromReview.first?.contains("EN2 is tied low") == true)
        #expect(fromReview.first?.contains("Which battery") == false, "a choice isn't the AI's to fix")
        #expect(design.parts[0].placement.position == .mm(31, 15))
        #expect(check.reviewFound.count == 1 && check.reviewLeft.isEmpty)
        #expect(check.summary.contains("Engineering review: found and fixed 1 problem."), "\(check.summary)")
        #expect(check.reviewMessages == ["Your call: U1: Which battery? Change it. (datasheet p. 1)"])
        #expect(check.log.contains("Second look"))
    }

    /// What a second look finds goes back to be fixed too, and a third look
    /// says the board is clean.
    @Test func theReviewRepeatsUntilALookFindsNothing() async throws {
        let reviews = Reviews([
            EngineeringReview.Result(findings: [finding("C10 is 16 mm from the 3V3 pin.")]),
            EngineeringReview.Result(findings: [finding("C1 is now further than C10.")]),
            EngineeringReview.Result(),
        ])
        let asked = Mutex<[String]>([])
        let (_, check) = try await DoubleCheck.run(
            wired,
            revise: { design, request in
                asked.withLock { $0.append(request) }
                return (design, ClaudeUsage())
            },
            review: reviews.review,
            status: { _ in },
            routingProgress: { _ in }
        )
        let fromReview = asked.withLock { $0 }.filter { $0.hasPrefix("An engineering review") }
        #expect(fromReview.count == 2)
        #expect(fromReview.last?.contains("C1 is now further") == true)
        #expect(check.reviewFound.count == 2 && check.reviewFixed == 2 && check.reviewLeft.isEmpty)
        #expect(check.summary.contains("Engineering review: found and fixed 2 problems."), "\(check.summary)")
        #expect(check.log.contains("Look 3"), "\(check.log)")
    }

    /// A datasheet is wanted for chips and four-pin diodes (an addressable
    /// LED), not for a plain two-pin one.
    @Test func fourPinDiodesNeedADatasheet() throws {
        let design = wired
        #expect(DatasheetReader.needsDatasheet(design.parts[0], in: design) == (design.parts[0].reference.hasPrefix("U")))
        var plain = design.parts[1]
        plain.reference = "D9"
        #expect(!DatasheetReader.needsDatasheet(plain, in: design), "a two-pin part")
    }

    /// A fix that makes the checks find more is undone, and what the
    /// review found is listed for the user.
    @Test func aFixThatMakesProblemsIsUndone() async throws {
        let reviews = Reviews([EngineeringReview.Result(findings: [finding("Wrong value.")])])
        let (design, check) = try await DoubleCheck.run(
            wired,
            revise: { design, _ in
                var broken = design
                broken.parts[0].placement.position = .mm(500, 500)
                return (broken, ClaudeUsage())
            },
            review: reviews.review,
            status: { _ in },
            routingProgress: { _ in }
        )
        #expect(design.parts[0].placement.position == wired.parts[0].placement.position)
        #expect(check.reviewFixUndone && check.reviewLeft.count == 1)
        #expect(check.summary.contains("so that was undone"), "\(check.summary)")
        #expect(reviews.seen.withLock { $0.count } == 1, "no second look at a fix that wasn't kept")
    }

    /// A review fix that leaves problems gets a tidy-up before it's judged:
    /// kept when that clears them, the review's fix with it.
    @Test func aReviewFixThatLeavesProblemsIsTidiedUp() async throws {
        let reviews = Reviews([EngineeringReview.Result(findings: [finding("Move the LED.")])])
        let asked = Mutex<[String]>([])
        let (design, check) = try await DoubleCheck.run(
            wired,
            revise: { design, request in
                asked.withLock { $0.append(request) }
                var changed = design
                if request.hasPrefix("An engineering review") {
                    changed.parts[0].placement.position = .mm(500, 500)
                    changed.parts[1].placement.rotation = .degrees(90)
                } else if request.contains("keep those fixes") {
                    changed.parts[0].placement.position = .mm(31, 15)
                }
                return (changed, ClaudeUsage())
            },
            review: reviews.review,
            status: { _ in },
            routingProgress: { _ in }
        )
        #expect(asked.withLock { $0 }.contains { $0.contains("keep those fixes") })
        #expect(design.parts[0].placement.position == .mm(31, 15))
        #expect(design.parts[1].placement.rotation == .degrees(90), "the review's fix stays")
        #expect(!check.reviewFixUndone && check.reviewLeft.isEmpty)
        #expect(check.log.contains("Tidy-up") && check.log.contains("Review fix 1 kept"), "\(check.log)")
    }

    /// A track shorting a pad is lifted and routed again before the AI is
    /// asked about it: seconds, not minutes.
    @Test func shortsAreReroutedBeforeAskingTheAI() async throws {
        var design = wired
        let gnd = try #require(design.nets.first { $0.name == "GND" })
        let pad = try #require(design.footprint(of: design.parts[0])?.pads.first { $0.number == "1" })
        let at = design.parts[0].placement.apply(to: pad.position)
        design.tracks.append(Track(net: gnd.id, layer: .top, start: at - Point(x: .mm(3), y: .zero), end: at + Point(x: .mm(3), y: .zero), width: .mm(0.25), origin: .ai))
        #expect(!design.shorts.isEmpty)
        let asked = Mutex<[String]>([])
        let (fixed, check) = try await DoubleCheck.run(
            design,
            revise: { design, request in
                asked.withLock { $0.append(request) }
                return (design, ClaudeUsage())
            },
            status: { _ in },
            routingProgress: { _ in }
        )
        #expect(fixed.shorts.isEmpty)
        #expect(!asked.withLock { $0 }.contains { $0.contains("shorting") }, "\(asked.withLock { $0 })")
        #expect(check.log.contains("Copper too close rerouted first"))
    }

    /// A track that passes too close to another net's pad (a part moved
    /// next to it) is rerouted by the router, not left to the AI, which
    /// can't see the copper.
    @Test func copperTooCloseIsReroutedBeforeAskingTheAI() async throws {
        var design = wired
        let gnd = try #require(design.nets.first { $0.name == "GND" })
        // A top pad on another net, with nothing else of the board just above it.
        let pads = design.padInstances()
        let pad = try #require(pads.first { pad in
            guard let net = pad.net, net != gnd.id, pad.layers.contains(.top) else { return false }
            let top = pad.contour.bounds.max.y
            return !pads.contains { other in other != pad && other.layers.contains(.top) && other.contour.bounds.min.y < top + .mm(1.5) && other.contour.bounds.max.y > top && abs((other.center.x - pad.center.x).millimeters) < 4 }
        })
        // 0.08 mm of copper clear of the pad's edge: closer than the 0.15 mm wanted.
        let y = pad.contour.bounds.max.y + .mm(0.125 + 0.08)
        design.tracks.append(Track(net: gnd.id, layer: .top, start: Point(x: pad.center.x - .mm(1.5), y: y), end: Point(x: pad.center.x + .mm(1.5), y: y), width: .mm(0.25), origin: .ai))
        #expect(design.shorts.isEmpty)
        #expect(!design.copperConflicts.isEmpty)
        let asked = Mutex<[String]>([])
        let (fixed, check) = try await DoubleCheck.run(
            design,
            revise: { design, request in
                asked.withLock { $0.append(request) }
                return (design, ClaudeUsage())
            },
            status: { _ in },
            routingProgress: { _ in }
        )
        #expect(fixed.copperConflicts.isEmpty)
        #expect(!asked.withLock { $0 }.contains { $0.contains("they need") }, "\(asked.withLock { $0 })")
        #expect(check.log.contains("Copper too close rerouted first"))
    }

    /// Copper the router laid earlier boxing in a connector: routing those
    /// nets alone can't get out, so the whole board is routed again.
    @Test func boxedInConnectionsGetTheWholeBoardRoutedAgain() async throws {
        var design = wired
        let bottom = CopperLayer.bottom(of: design.board.stackup)
        let box = Rect.bounding([.mm(4, 7), .mm(16, 23)])!
        let corners = [box.min, Point(x: box.max.x, y: box.min.y), box.max, Point(x: box.min.x, y: box.max.y)]
        for layer in [CopperLayer.top, bottom] {
            for index in corners.indices {
                design.tracks.append(Track(net: nil, layer: layer, start: corners[index], end: corners[(index + 1) % 4], width: .mm(0.25), origin: .ai))
            }
        }
        #expect(design.shorts.isEmpty)
        let (fixed, check) = try await DoubleCheck.run(
            design,
            revise: { design, _ in (design, ClaudeUsage()) },
            status: { _ in },
            routingProgress: { _ in }
        )
        #expect(check.routedAgain, "\(check.log)")
        #expect(Routing.unroutedNets(fixed).isEmpty, "\(check.log)")
        #expect(check.log.contains("the whole board"), "\(check.log)")
    }

    /// Tracks too narrow for their net's current are routed again, not
    /// handed to the AI, which can't set a width and spent rounds trying.
    @Test func narrowTracksAreRoutedAgainNotAskedOfTheAI() async throws {
        var design = await Routing.route(wired).design
        let poured = Set(design.zones.compactMap(\.net))
        let index = try #require(design.nets.firstIndex { net in
            !poured.contains(net.id) && design.tracks.contains { $0.net == net.id && $0.start.distance(to: $0.end) > .mm(3) }
        })
        design.nets[index].current = 2
        let net = design.nets[index].id
        for track in design.tracks.indices where design.tracks[track].net == net {
            design.tracks[track].width = .mm(0.25)
        }
        #expect(DesignReview.findings(in: design).contains(where: DoubleCheck.isTrackWidth))
        let asked = Mutex<[String]>([])
        let (fixed, check) = try await DoubleCheck.run(
            design,
            revise: { design, request in
                asked.withLock { $0.append(request) }
                return (design, ClaudeUsage())
            },
            status: { _ in },
            routingProgress: { _ in }
        )
        #expect(check.log.contains("Routed again for track widths"), "\(check.log)")
        #expect(!DesignReview.findings(in: fixed).contains(where: DoubleCheck.isTrackWidth), "\(check.log)")
        #expect(asked.withLock { $0 }.allSatisfy { !$0.contains("tracks need to be at least") })
    }

    /// Route and Re-route try harder the same way when connections are
    /// left: the whole board is routed again.
    @Test func finishingRoutesTheWholeBoardAgain() async throws {
        var design = wired
        let bottom = CopperLayer.bottom(of: design.board.stackup)
        let box = Rect.bounding([.mm(4, 7), .mm(16, 23)])!
        let corners = [box.min, Point(x: box.max.x, y: box.min.y), box.max, Point(x: box.min.x, y: box.max.y)]
        for layer in [CopperLayer.top, bottom] {
            for index in corners.indices {
                design.tracks.append(Track(net: nil, layer: layer, start: corners[index], end: corners[(index + 1) % 4], width: .mm(0.25), origin: .ai))
            }
        }
        let first = await Routing.route(design)
        #expect(first.unrouted > 0)
        // What's left is named, part and pin, for the message.
        let named = Routing.unroutedConnections(first.design)
        #expect(named.contains(" pin ") && named.contains(" to "), "\(named)")
        #expect(Routing.unroutedConnections(first.design, limit: 0).hasSuffix("more"), "\(named)")
        let finished = await Routing.finish(first.design, unrouted: first.unrouted)
        #expect(finished.unrouted == 0 && finished.wholeBoard)
        #expect(finished.design.shorts.isEmpty)
    }

    /// Connections two layers can't make, walled in on top and bottom, four
    /// make through the inner layers: that board is offered, with a ground
    /// plane inside, and nothing is offered for a board already on four.
    @Test func fourLayersAreTriedWhenTwoLeaveConnections() async throws {
        var design = wired
        let bottom = CopperLayer.bottom(of: design.board.stackup)
        let box = Rect.bounding([.mm(4, 7), .mm(16, 23)])!
        let corners = [box.min, Point(x: box.max.x, y: box.min.y), box.max, Point(x: box.min.x, y: box.max.y)]
        // Drawn by the user: routing again keeps them.
        for layer in [CopperLayer.top, bottom] {
            for index in corners.indices {
                design.tracks.append(Track(net: nil, layer: layer, start: corners[index], end: corners[(index + 1) % 4], width: .mm(0.25), origin: .user))
            }
        }
        let ground = try #require(design.nets.first { $0.netClass == .ground })
        design.zones.append(Zone(net: ground.id, layer: bottom, outline: design.board.outline.contour, origin: .ai))
        let two = await Routing.routeAgain(design)
        #expect(two.unrouted > 0)

        let four = try #require(await Routing.onFourLayers(two.design).design)
        #expect(four.board.stackup.copperLayerCount == 4)
        #expect(Routing.unroutedNets(four).isEmpty)
        #expect(four.zones.contains { $0.layer == CopperLayer(index: 1) && $0.net == ground.id })
        #expect(four.tracks.filter { $0.origin == .user }.count == 8)
        #expect(await Routing.onFourLayers(four).design == nil)
    }

    /// A part with pins left out of a wired circuit is a finding; a board
    /// not wired at all (before Start) isn't nagged about.
    @Test func aForgottenPartIsFound() throws {
        var design = wired
        #expect(!DesignReview.findings(in: design).contains { $0.contains("isn't connected to anything") })
        let lonely = design.parts[1].id
        for index in design.nets.indices { design.nets[index].pins.removeAll { $0.part == lonely } }
        let reference = design.parts[1].reference
        #expect(DesignReview.findings(in: design).contains("\(reference) isn't connected to anything. Wire it into the circuit, or remove it if it isn't needed."))
        design.nets = []
        #expect(!DesignReview.findings(in: design).contains { $0.contains("isn't connected to anything") })
    }

    /// A check's finding the review says is wrong for the board isn't left
    /// in red, and the user hears why.
    @Test func aFalseAlarmLeavesTheProblems() async throws {
        var design = wired
        design.parts[0].placement.position = .mm(500, 500)
        let alarm = DesignReview.findings(in: design).first { $0.contains("board edge") }
        let quoted = try #require(alarm)
        let reviews = Reviews([EngineeringReview.Result(falseAlarms: [EngineeringReview.FalseAlarm(check: quoted, why: "It's meant to hang over.")])])
        let (_, check) = try await DoubleCheck.run(
            design,
            revise: { design, _ in (design, ClaudeUsage()) },
            review: reviews.review,
            status: { _ in },
            routingProgress: { _ in }
        )
        #expect(!check.remaining.contains(quoted))
        #expect(check.dismissed >= 1)
        #expect(check.reviewMessages.contains { $0.hasPrefix("Not a problem: \(quoted)") })
    }

    /// The review couldn't be reached: the board stands, and the footnote
    /// says the review didn't run.
    @Test func aReviewThatFailsLeavesTheBoard() async throws {
        let (design, check) = try await DoubleCheck.run(
            wired,
            revise: { design, _ in (design, ClaudeUsage()) },
            review: { _, _, _ in throw ClaudeError.overloaded },
            status: { _ in },
            routingProgress: { _ in }
        )
        #expect(design.parts == wired.parts)
        #expect(check.summary.contains("The engineering review couldn't run"), "\(check.summary)")
    }

    // MARK: Datasheets

    /// A client that answers every request with `text`, and keeps what it
    /// was sent.
    final class Answering: AIClient {
        let text: String
        let sent = Mutex<[ClaudeRequest]>([])
        init(_ text: String) { self.text = text }
        func send(_ request: ClaudeRequest, onEvent: (@Sendable (ClaudeStreamEvent) -> Void)?) async throws -> ClaudeMessage {
            sent.withLock { $0.append(request) }
            return ClaudeMessage(id: "m", model: request.model.id, content: [ContentBlock(raw: ["type": "text", "text": .string(text)])], stopReason: "end_turn", usage: ClaudeUsage(inputTokens: 1_000, outputTokens: 100))
        }
    }

    /// A PDF whose one page says `text`, many times over.
    static func pdf(_ text: String) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let consumer = CGDataConsumer(data: data)!
        let context = CGContext(consumer: consumer, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        let font = CTFontCreateWithName("Helvetica" as CFString, 9, nil)
        let line = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        for row in 0..<60 {
            context.textPosition = CGPoint(x: 20, y: 20 + Double(row) * 12)
            CTLineDraw(CTLineCreateWithAttributedString(line), context)
        }
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    /// A chip the library knows nothing about has its datasheet read once:
    /// the library learns it, a pin it says may be left open isn't called
    /// floating, and it's kept for the next run.
    @Test func readsAnUnknownChipsDatasheetOnce() async throws {
        let library = PartLibrary(parts: MockNetworkTests.CircuitDesignerTests.library.parts)
        var design = wired
        let symbol = try #require(design.parts[0].library.symbol)
        design.symbols[symbol]?.datasheet = "http://example.com/mcu.pdf"
        #expect(DatasheetReader.unread(in: design, library: library).map(\.reference) == ["U1"])

        let answer = """
        {"part":"MCU","sources":[{"title":"MCU datasheet","url":"https://example.com/mcu.pdf","revision":"A"}],
         "summary":"Decouple VDD.","supportParts":[],"layout":[],
         "pinNotes":[{"pin":"IO0","note":"May be left open.","cite":"p. 1","mayLeaveOpen":true}],"mistakes":[]}
        """
        let client = Answering(answer)
        let fetched = Mutex<[URL]>([])
        let folder = FileManager.default.temporaryDirectory.appending(path: "datasheets-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        var reader = DatasheetReader(client: client, model: .sonnet55, library: library, directory: folder)
        reader.download = { url in
            fetched.withLock { $0.append(url) }
            return Self.pdf("VDD supply 3.3 V. IO0 may be left unconnected. ")
        }
        let outcome = try await reader.read(design)
        #expect(outcome.read == ["U1 (\(design.parts[0].mpn ?? design.parts[0].value ?? "mcu"))"] || outcome.read.count == 1, "\(outcome.read) \(outcome.problems)")
        #expect(fetched.withLock { $0 } == [URL(string: "https://example.com/mcu.pdf")!], "plain http goes as https")
        let prompt = client.sent.withLock { $0.first?.messages.first?["content"]?.stringValue } ?? ""
        #expect(prompt.contains("--- page 1 ---") && prompt.contains("IO0 may be left"))
        #expect(library.knowledge(forSymbol: symbol)?.openPins == ["IO0"])
        #expect(DatasheetReader.unread(in: design, library: library).isEmpty, "read once")

        let later = PartLibrary(parts: MockNetworkTests.CircuitDesignerTests.library.parts)
        DatasheetReader.loadSaved(into: later, from: folder)
        #expect(later.knowledge(forSymbol: symbol)?.summary == "Decouple VDD.")
    }

    /// A link that isn't a PDF is a problem listed, not a failure.
    @Test func aDatasheetThatIsntAPDFIsListed() async throws {
        let library = PartLibrary(parts: MockNetworkTests.CircuitDesignerTests.library.parts)
        var design = wired
        // Its own symbol: the failed list is shared with tests running alongside.
        let original = try #require(design.parts[0].library.symbol)
        let symbol = "Test:Unreadable-\(UUID().uuidString)"
        design.symbols[symbol] = design.symbols[original]
        design.symbols[symbol]?.id = symbol
        design.parts[0].library.symbol = symbol
        design.symbols[symbol]?.datasheet = "https://example.com/page-\(UUID().uuidString)"
        var reader = DatasheetReader(client: Answering("{}"), model: .sonnet55, library: library, directory: nil)
        reader.download = { _ in Data("<html>".utf8) }
        let outcome = try await reader.read(design)
        #expect(outcome.read.isEmpty && outcome.problems.count == 1)
        #expect(outcome.problems.first?.contains("doesn't lead to a PDF") == true)
        DatasheetReader.failed.withLock { _ = $0.remove(symbol) }
    }

    /// The review's brief: the board, what was asked, what the checks find.
    @Test func theReviewSeesTheRequestAndTheChecks() async throws {
        let client = Answering(#"{"findings":[],"falseAlarms":[]}"#)
        let reviewer = EngineeringReview(client: client, model: .sonnet55, library: MockNetworkTests.CircuitDesignerTests.library)
        let (result, _) = try await reviewer.review(wired, request: "Add a buzzer", checks: ["U1 is too far from C1."])
        #expect(result.findings.isEmpty)
        let request = try #require(client.sent.withLock { $0.first })
        let brief = request.messages.first?["content"]?.stringValue ?? ""
        #expect(brief.contains("Parts on the board") && brief.contains("Add a buzzer") && brief.contains("U1 is too far from C1."))
        #expect(brief.contains("No datasheet notes for: U1"))
        #expect(request.outputSchema == EngineeringReview.schema)
    }

    /// A choice the review leaves becomes a question with answers to pick
    /// from, the recommended one marked; an answered one isn't asked again.
    @Test func choicesBecomeQuestionsWithARecommendedAnswer() throws {
        let decide = EngineeringReview.Finding(
            severity: .decide, parts: ["R4", "U2"], problem: "R4 sets the charge current to 300 mA.", fix: "The cell's capacity decides R4.", basis: "BQ24074 Table 7-1",
            id: "battery-capacity", question: "What capacity is the LiPo cell you'll fit?",
            options: [
                .init(title: "Under 300 mAh", detail: "R4 becomes 5.9 kΩ: 150 mA", change: "Set R4 to 5.9 kΩ."),
                .init(title: "300 mAh or more", detail: "R4 stays 3 kΩ"),
            ],
            recommended: 1
        )
        var check = DoubleCheck()
        check.decisions = [decide, finding("Pick a colour.", .decide)]
        let question = try #require(check.questions.first)
        #expect(check.questions.count == 1)
        #expect(question.id == "review-battery-capacity" && question.stage == .review)
        #expect(question.question == "R4, U2: R4 sets the charge current to 300 mA. What capacity is the LiPo cell you'll fit?")
        #expect(question.options.map(\.title) == ["Under 300 mAh", "300 mAh or more"])
        #expect(question.options[0].change == "Set R4 to 5.9 kΩ." && question.options[1].change == nil)
        #expect(question.recommended == question.options[1].id)
        // Nothing shows picked until the user picks: the board doesn't follow it.
        #expect(question.shownChoice == nil)
        // The one without options is still said in the conversation.
        #expect(check.reviewMessages == ["Your call: U1: Pick a colour. Change it. (datasheet p. 1)"])

        var intent = Intent()
        intent.ask([question])
        intent.decisions[0].chosen = question.options[0].id
        var again = question
        again.question = "Asked again"
        intent.ask([again])
        #expect(intent.decisions.count == 1 && intent.decisions[0].chosen == question.options[0].id && intent.decisions[0].question != "Asked again")

        // A review answer without the new fields (as tests and older replies
        // give) still reads.
        let old = #"{"severity":"fix","parts":["U1"],"problem":"p","fix":"f","basis":"b"}"#
        let decoded = try JSONDecoder().decode(EngineeringReview.Finding.self, from: Data(old.utf8))
        #expect(decoded.options.isEmpty && decoded.asQuestion == nil)
    }

    /// A via left where a moved part's pad lands is cleared with the part's
    /// own nets, so routing the change leaves nothing too close.
    @Test func copperInAMovedPartsWayIsCleared() async throws {
        let original = wired
        var moved = original
        // Another net's via right beside a pad, as if the part had just landed on it.
        let gnd = try #require(moved.nets.first { $0.name == "GND" })
        let pad = try #require(moved.padInstances().first { $0.net != nil && $0.net != gnd.id && $0.layers.contains(.top) })
        // 0.05 mm of copper clear of the pad: the via is 0.6 mm across.
        moved.vias.append(Via(net: gnd.id, position: Point(x: pad.contour.bounds.max.x + .mm(0.35), y: pad.center.y), drill: .mm(0.3), diameter: .mm(0.6), span: .top ... CopperLayer(index: 1), origin: .ai))
        #expect(!moved.copperConflicts.isEmpty)
        let needsRouting = moved.clearCopper(changedSince: original)
        #expect(needsRouting)
        #expect(moved.copperConflicts.isEmpty)
    }

    /// What the user asked to change since the plan goes with the board and
    /// into every brief, over the decisions; "fix it" is told what the
    /// checks list.
    @Test func laterRequestsAndListedProblemsReachTheDesigner() throws {
        var design = wired
        design.intent.remember("The LED has to be on the other side")
        design.intent.remember("The LED has to be on the other side")
        #expect(design.intent.requests == ["The LED has to be on the other side"])
        let session = CircuitSession(design: design, library: .builtIn, revising: true)
        let brief = session.brief(request: "Fix it", checks: ["D1 pad 2 (GND) is 0.1 mm from Track (VBUS) on the top layer; they need 0.15 mm."])
        #expect(brief.contains("Changes the user asked for since") && brief.contains("- The LED has to be on the other side"))
        #expect(brief.contains("- D1 pad 2 (GND) is 0.1 mm from Track (VBUS)"))
        #expect(session.brief(request: "Fix it", checks: []).contains("checks find nothing wrong"))

        // Saved with the board; a board with none reads and writes as before.
        let saved = try JSONDecoder().decode(Intent.self, from: JSONEncoder().encode(design.intent))
        #expect(saved.requests == design.intent.requests)
        #expect(!String(decoding: try JSONEncoder().encode(Intent()), as: UTF8.self).contains("requests"))
        for index in 0..<30 { design.intent.remember("Request \(index)") }
        #expect(design.intent.requests.count == 20 && design.intent.requests.last == "Request 29")
    }

    // MARK: Limits

    /// A budgeted client counts each reply's cost and sends nothing once
    /// the job's limit is reached; the reply that passed it still arrives.
    @Test func aSpentBudgetSendsNothingMore() async throws {
        let model = AIModel.fable52
        let reply = ClaudeUsage(inputTokens: 1_000, outputTokens: 100)
        let each = try #require(reply.cost(for: model))
        let base = Answering("ok")
        let budget = JobBudget(limit: each * 1.5)
        let client = BudgetedClient(base, budget: budget)
        let request = ClaudeRequest(model: model, system: [], messages: [], tools: [])
        _ = try await client.send(request, onEvent: nil)
        #expect(!budget.isSpent)
        _ = try await client.send(request, onEvent: nil)
        #expect(budget.isSpent && abs(budget.spent - each * 2) < 1e-9)
        await #expect(throws: SpendingLimitReached.self) { _ = try await client.send(request, onEvent: nil) }
        #expect(base.sent.withLock { $0.count } == 2)
        #expect(SpendingLimitReached(limit: 5).errorDescription == "The job reached its $5 spending limit.")
        #expect(SpendingLimitReached.format(2.5) == "$2.50")
    }

    /// The limit reached while the checks' problems are being fixed: the
    /// board stands as it was, and the footnote says what stopped it and
    /// that the review waits.
    @Test func theSpendingLimitStopsTheFixingAndSaysSo() async throws {
        var design = wired
        design.parts[0].placement.position = .mm(500, 500)
        #expect(!DesignReview.findings(in: design).isEmpty)
        let (after, check) = try await DoubleCheck.run(
            design,
            revise: { _, _ in throw SpendingLimitReached(limit: 5) },
            review: { _, _, _ in throw SpendingLimitReached(limit: 5) },
            status: { _ in },
            routingProgress: { _ in }
        )
        #expect(after.parts == design.parts)
        #expect(check.limitReached == 5)
        #expect(check.summary.contains("then stopped at your $5 spending limit. Raise the limit in Settings, or ask again to carry on."), "\(check.summary)")
        #expect(check.summary.contains("Engineering review: not run, as the job had reached your $5 spending limit. It runs before you export or order."), "\(check.summary)")
        #expect(check.summary.components(separatedBy: "Raise the limit").count == 2, "said once: \(check.summary)")
        #expect(!check.reviewPassed)
        #expect(!check.remaining.isEmpty)
    }

    /// The limit reached while the review's fix is made: the fix isn't
    /// kept, and what the review found and asked is still told.
    @Test func theSpendingLimitDuringAReviewFixKeepsWhatWasFound() async throws {
        let reviews = Reviews([EngineeringReview.Result(findings: [finding("EN2 is tied low."), finding("Which battery?", .decide)])])
        let (design, check) = try await DoubleCheck.run(
            wired,
            revise: { _, _ in throw SpendingLimitReached(limit: 2) },
            review: reviews.review,
            status: { _ in },
            routingProgress: { _ in }
        )
        #expect(design.parts == wired.parts)
        #expect(check.reviewLeft.count == 1 && check.decisions.count == 1)
        #expect(check.summary.contains("It stopped at your $2 spending limit before finishing."), "\(check.summary)")
        #expect(!check.reviewPassed)
    }

    // MARK: The safety review's points

    func answer(_ id: String, _ verdict: EngineeringReview.PointAnswer.Verdict, _ note: String = "Checked on the board.") -> EngineeringReview.PointAnswer {
        EngineeringReview.PointAnswer(id: id, verdict: verdict, note: note)
    }

    /// The review is given the points the user would confirm, and answers
    /// them by id.
    @Test func theReviewIsAskedThePointsTheUserConfirms() async throws {
        var board = wired
        board.intent.description = "Runs from a 1S LiPo"
        let client = Answering(#"{"findings":[],"falseAlarms":[],"points":[{"id":"lithium-2","verdict":"verified","note":"F1, 2 A, is 3 mm from BT1."}]}"#)
        let reviewer = EngineeringReview(client: client, model: .sonnet55, library: MockNetworkTests.CircuitDesignerTests.library)
        let (result, _) = try await reviewer.review(board, request: nil, checks: [])
        #expect(result.points == [answer("lithium-2", .verified, "F1, 2 A, is 3 mm from BT1.")])
        let brief = client.sent.withLock { $0.first }?.messages.first?["content"]?.stringValue ?? ""
        #expect(brief.contains("- lithium-2 (Lithium battery): A fuse sized for the pack sits close to the battery connector."), "\(brief.suffix(1500))")
        #expect(brief.contains("- lithium-4 (Lithium battery): The battery connector's polarity matches your pack. Ready-made leads are often wired the other way. [only the user can confirm this"))
        #expect(brief.contains("- general-1 (Every AI design)"))
        #expect(brief.hasSuffix("Review the board."))
    }

    /// An answer is kept under its point's key. One only a person can
    /// confirm stays theirs, and so does a "verified" that doesn't say what
    /// was checked; an answer to a point the board doesn't have is dropped.
    @Test func answersAreKeptByPointAndNeverVerifyWhatOnlyAPersonCan() {
        var board = wired
        board.intent.description = "Runs from a 1S LiPo"
        let kept = EngineeringReview.pointChecks([
            answer("lithium-2", .verified, " F1, 2 A, is 3 mm from BT1. "),
            answer("lithium-4", .verified, "BT1's + pad is on the left."),
            answer("general-1", .verified, "  "),
            answer("general-2", .problem, "C3 is rated 6.3 V on a 12 V rail."),
            answer("general-3", .user, "J2 is pin 1 = GND."),
            answer("mains-1", .verified),
            answer("lithium-2", .problem, "a second answer to the same point"),
        ], on: board)
        #expect(kept == [
            PointCheck(point: "lithium:A fuse sized for the pack sits close to the battery connector.", verdict: .verified, note: "F1, 2 A, is 3 mm from BT1."),
            PointCheck(point: "lithium:The battery connector's polarity matches your pack. Ready-made leads are often wired the other way.", verdict: .yours, note: "BT1's + pad is on the left."),
            PointCheck(point: "general:Each chip's power, ground and the pins the AI chose match its datasheet.", verdict: .yours, note: ""),
            PointCheck(point: "general:Part values (resistors, capacitors, inductors) and ratings (voltage, current, power) suit where they're used.", verdict: .problem, note: "C3 is rated 6.3 V on a 12 V rail."),
            PointCheck(point: "general:Connectors' pin order matches what plugs into them.", verdict: .yours, note: "J2 is pin 1 = GND."),
        ])
    }

    /// The answers the double-check hands on are for the board it leaves:
    /// the look after a fix replaces the first look's.
    @Test func thePointsAnsweredAreThoseOfTheLastLook() async throws {
        let reviews = Reviews([
            EngineeringReview.Result(findings: [finding("EN2 is tied low.")], points: [answer("general-1", .problem, "EN2 is tied low.")]),
            EngineeringReview.Result(points: [answer("general-1", .verified, "Every pin of U1 matches its notes.")]),
        ])
        let (_, check) = try await DoubleCheck.run(
            wired,
            revise: { design, _ in
                var moved = design
                moved.parts[0].placement.position = .mm(31, 15)
                return (moved, ClaudeUsage())
            },
            review: reviews.review,
            status: { _ in },
            routingProgress: { _ in }
        )
        #expect(check.points.map(\.verdict) == [.verified] && check.points.first?.note == "Every pin of U1 matches its notes.")
        #expect(check.log.contains("[point general-1: verified] Every pin of U1 matches its notes."))
        var board = wired
        try #require(check.record).apply(to: &board)
        #expect(board.intent.engineeringReviewed && board.intent.pointChecks == check.points)
    }

    /// A fix was kept, then the look at the fixed board failed: the first
    /// look's answers were for another board, so none are handed on.
    @Test func answersForTheBoardBeforeAFixAreNotKept() async throws {
        let looks = Mutex(0)
        let first = EngineeringReview.Result(findings: [finding("EN2 is tied low.")], points: [answer("general-2", .verified)])
        let (design, check) = try await DoubleCheck.run(
            wired,
            revise: { design, _ in
                var moved = design
                moved.parts[0].placement.position = .mm(31, 15)
                return (moved, ClaudeUsage())
            },
            review: { _, _, _ in
                let look = looks.withLock { $0 += 1; return $0 }
                if look > 1 { throw ClaudeError.overloaded }
                return DoubleCheck.ReviewPass(result: first)
            },
            status: { _ in },
            routingProgress: { _ in }
        )
        #expect(design.parts[0].placement.position == .mm(31, 15))
        #expect(check.points.isEmpty && !check.reviewPassed)
        var board = wired
        board.intent.pointChecks = [PointCheck(point: "general:old", verdict: .verified, note: "from before")]
        try #require(check.record).apply(to: &board)
        #expect(!board.intent.engineeringReviewed && board.intent.pointChecks.isEmpty)
    }

    /// A fix that was undone leaves the board the first look answered for.
    @Test func answersStandWhenTheFixStops() async throws {
        let reviews = Reviews([EngineeringReview.Result(findings: [finding("EN2 is tied low.")], points: [answer("general-2", .verified)])])
        let (_, check) = try await DoubleCheck.run(
            wired,
            revise: { _, _ in throw SpendingLimitReached(limit: 2) },
            review: reviews.review,
            status: { _ in },
            routingProgress: { _ in }
        )
        #expect(check.points.count == 1 && !check.reviewPassed)
    }

    /// A review that didn't run leaves the board's record alone.
    @Test func noReviewNoRecord() async throws {
        let (_, check) = try await DoubleCheck.run(wired, revise: { design, _ in (design, ClaudeUsage()) }, status: { _ in }, routingProgress: { _ in })
        #expect(check.record == nil)
    }

    /// A change that left the circuit as it was isn't reviewed again: the
    /// review comes before export or order. One that changed it is.
    @Test func theReviewWaitsWhenTheCircuitIsAsItWas() async throws {
        let original = wired
        var moved = original
        moved.parts[0].placement.position = moved.parts[0].placement.position + Point(x: .mm(0.2), y: .zero)
        #expect(!moved.circuitDiffers(from: original))
        let reviews = Reviews([])
        let (_, check) = try await DoubleCheck.run(
            moved,
            revise: { design, _ in (design, ClaudeUsage()) },
            review: reviews.review,
            reviewIf: { $0.circuitDiffers(from: original) },
            status: { _ in },
            routingProgress: { _ in }
        )
        #expect(reviews.seen.withLock { $0.isEmpty })
        #expect(check.reviewDeferred && !check.reviewed && !check.reviewPassed)
        #expect(check.summary.contains("Engineering review: not run, as the circuit is as it was. It runs before you export or order."), "\(check.summary)")

        var changed = original
        changed.parts[0].value = "something else"
        #expect(changed.circuitDiffers(from: original))
        var rewired = original
        let net = try #require(rewired.nets.firstIndex { $0.pins.count > 1 })
        rewired.nets[net].pins.removeLast()
        #expect(rewired.circuitDiffers(from: original))
        var reordered = original
        reordered.nets[net].pins.reverse()
        reordered.tracks.removeAll()
        #expect(!reordered.circuitDiffers(from: original), "the copper and the order of a net's pins aren't the circuit")
        let (_, reviewed) = try await DoubleCheck.run(
            changed,
            revise: { design, _ in (design, ClaudeUsage()) },
            review: reviews.review,
            reviewIf: { $0.circuitDiffers(from: original) },
            status: { _ in },
            routingProgress: { _ in }
        )
        #expect(reviews.seen.withLock { $0.count } == 1)
        #expect(reviewed.reviewed && !reviewed.reviewDeferred)
    }
}
