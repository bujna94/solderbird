import XCTest

/// Opens each of the phone's screens on a finished board and fails when
/// something on it lies off the sides of the screen. The sheets were laid
/// out on the Mac first, and two of them reached a phone 560 and 1100
/// points wide; nothing but a person looking would have said so.
///
/// Run with `make phonecheck`. Screenshots go to build/phonecheck.
@MainActor
final class ScreenFitTests: XCTestCase {
    /// A small finished board with a lithium cell: every sheet has
    /// something to show for it.
    private static let board = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Packages/PCBKit/Tests/Examples/lipo-charger.design.json").path

    /// The test board as the assistant's review leaves it: four of its
    /// seven points verified, one found wrong, two left to the user with
    /// what to look at. Written beside the simulator's other files, which
    /// the app can read.
    private static func checkedBoard() throws -> String {
        var design = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: URL(filePath: board))) as? [String: Any])
        var intent = try XCTUnwrap(design["intent"] as? [String: Any])
        func point(_ key: String, _ verdict: String, _ note: String) -> [String: String] {
            ["point": key, "verdict": verdict, "note": note]
        }
        intent["pointChecks"] = [
            point("lithium:The cells are protected against over-charge, over-discharge and short circuit, on the board or by the pack's own BMS.", "verified", "U2 (DW01A) with Q1 cuts the cell off at 4.3 V, at 2.4 V and on a short."),
            point("lithium:A fuse sized for the pack sits close to the battery connector.", "problem", "There is no fuse between J2 and the charger. Ask for a 1 A fuse beside J2."),
            point("lithium:The charge voltage and current suit your cells (check the charger's setting resistors).", "yours", "R1 (2 kΩ) sets 500 mA, to 4.2 V: right for a single LiPo cell of 500 mAh or more."),
            point("lithium:The battery connector's polarity matches your pack. Ready-made leads are often wired the other way.", "yours", "J2's pin 1, nearer the board edge, is +: your pack's red lead goes there."),
            point("general:Each chip's power, ground and the pins the AI chose match its datasheet.", "verified", "U1's five pins match the MCP73831 datasheet, section 3."),
            point("general:Part values (resistors, capacitors, inductors) and ratings (voltage, current, power) suit where they're used.", "verified", "C1 and C2 are 4.7 µF, 10 V, on rails of 5 V and 4.2 V; R2 gives the LED 2 mA."),
            point("general:Connectors' pin order matches what plugs into them.", "verified", "J1 is a USB-C receptacle wired to the standard: CC1 and CC2 each have 5.1 kΩ to ground."),
        ]
        design["intent"] = intent
        let url = FileManager.default.temporaryDirectory.appending(path: "checked-board.design.json")
        try JSONSerialization.data(withJSONObject: design).write(to: url)
        return url.path
    }

    /// The app on the test board, with `arguments` saying what to open.
    private func launch(_ arguments: [String] = [], board: String = ScreenFitTests.board) -> XCUIApplication {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-design", board] + arguments
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30), "the app didn't start")
        return app
    }

    /// Fails for each thing on screen that lies off its sides, and keeps a
    /// screenshot named `name`.
    private func check(_ app: XCUIApplication, _ name: String, file: StaticString = #filePath, line: UInt = #line) {
        keepScreenshot(name)
        guard let tree = try? app.snapshot() else {
            XCTFail("\(name): the screen couldn't be read", file: file, line: line)
            return
        }
        let screen = tree.frame
        var off: [String] = []
        func look(_ element: any XCUIElementSnapshot, scrolls: Bool) {
            let frame = element.frame
            // What scrolls sideways may run past the right edge; nothing
            // starts left of the screen, where content too wide for it
            // ends up centred.
            if Self.content.contains(element.elementType), frame.width > 0, frame.height > 0, frame.intersects(screen),
               frame.minX < screen.minX - 1 || (!scrolls && frame.maxX > screen.maxX + 1) {
                let label = element.label.isEmpty ? element.identifier : element.label
                off.append("\(element.elementType.name) “\(label.prefix(40))” x \(Int(frame.minX))…\(Int(frame.maxX)) of \(Int(screen.width))")
            }
            let scrolls = scrolls || element.elementType == .scrollView || element.elementType == .collectionView || element.elementType == .table
            for child in element.children { look(child, scrolls: scrolls) }
        }
        look(tree, scrolls: false)
        if !off.isEmpty {
            keepTree(app, name)
            XCTFail("\(name): \(off.count) off the sides of the screen:\n" + off.prefix(12).joined(separator: "\n"), file: file, line: line)
        }
    }

    /// What a person reads or touches, and the scroll views that hold it.
    /// The system's own layers (a sheet's dimming, a list's background)
    /// reach past the screen by design.
    private static let content: Set<XCUIElement.ElementType> = [
        .staticText, .button, .textField, .secureTextField, .textView, .switch, .toggle, .slider, .stepper,
        .segmentedControl, .picker, .link, .menuButton, .popUpButton, .scrollView,
    ]

    private func keepScreenshot(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        // The simulator shares the Mac's files: saved where they're easy to look at.
        guard let folder = ProcessInfo.processInfo.environment["SHOTS_DIR"], !folder.isEmpty else { return }
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : UIScreen.main.bounds.height < 700 ? "iphone-small" : "iphone"
        let url = URL(filePath: folder).appending(path: "\(device)-\(name).png")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: url)
    }

    /// What's on screen, as text beside the screenshots: for finding out
    /// why a check failed.
    private func keepTree(_ app: XCUIApplication, _ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["SHOTS_DIR"], !folder.isEmpty else { return }
        try? app.debugDescription.write(to: URL(filePath: folder).appending(path: "\(name).txt"), atomically: true, encoding: .utf8)
    }

    private var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    // MARK: The screens

    func testEditor() {
        let app = launch()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'problem'")).firstMatch.waitForExistence(timeout: 30), "the board didn't open")
        check(app, "editor")
    }

    func testProblemList() {
        let app = launch(["-problems", "YES"])
        sleep(4)
        check(app, "problems")
    }

    func testConversationAndInspector() throws {
        try XCTSkipUnless(isPhone, "the sheets are the phone's; an iPad shows these beside the board")
        var app = launch(["-sheet", "claude"])
        sleep(4)
        check(app, "conversation")
        app = launch(["-sheet", "settings"])
        sleep(4)
        check(app, "inspector")
    }

    func testSettings() {
        let app = launch(["-settings", "YES"])
        XCTAssertTrue(app.staticTexts["Spending"].waitForExistence(timeout: 20) || app.staticTexts["SPENDING"].exists, "Settings has no spending limit")
        check(app, "settings")
        app.swipeUp()
        check(app, "settings-lower")
    }

    /// The review before manufacturing: every point can be ticked, and
    /// only then can it be marked reviewed.
    func testReviewBeforeManufacturing() {
        let app = launch(["-sheet", "review"])
        XCTAssertTrue(app.staticTexts["Review Before Manufacturing"].waitForExistence(timeout: 30))
        check(app, "review")
        let finish = app.buttons["Mark as Reviewed"]
        XCTAssertTrue(finish.exists && !finish.isEnabled, "it can be marked reviewed with nothing ticked")
        XCTAssertTrue(app.buttons["Cancel"].isHittable)

        // Tick every point, scrolling to the ones below.
        let points = app.switches.matching(identifier: "review-point")
        let count = points.count
        XCTAssertGreaterThan(count, 3, "the points to confirm aren't there")
        for index in 0..<count {
            let point = points.element(boundBy: index)
            // Up from under the button across the bottom, where a tap
            // would land on the bar instead.
            for _ in 0..<6 where !point.isHittable || point.frame.midY > finish.frame.minY - 40 {
                app.scrollViews.firstMatch.swipeUp(velocity: .slow)
            }
            point.tap()
            XCTAssertEqual(point.value as? String, "1", "a tap didn't tick the point")
        }
        XCTAssertTrue(app.staticTexts["\(count) of \(count) confirmed"].waitForExistence(timeout: 5), "ticking the points didn't count them")
        XCTAssertTrue(finish.isEnabled && finish.isHittable)
        check(app, "review-ticked")

        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        check(app, "review-landscape")
        XCUIDevice.shared.orientation = .portrait
    }

    /// Once the assistant's review has answered the points: the ones it
    /// verified are folded away under one line, and only the rest are the
    /// user's to tick, each with what to look at.
    func testReviewAfterTheAssistantsCheck() throws {
        let app = launch(["-sheet", "review"], board: try Self.checkedBoard())
        XCTAssertTrue(app.staticTexts["Review Before Manufacturing"].waitForExistence(timeout: 30))
        check(app, "review-checked")
        let finish = app.buttons["Mark as Reviewed"]
        let points = app.switches.matching(identifier: "review-point")
        XCTAssertEqual(points.count, 3, "only the points the assistant left are the user's to tick")
        XCTAssertTrue(app.staticTexts["0 of 3 confirmed"].exists && !finish.isEnabled)
        XCTAssertFalse(app.buttons["review-with-assistant"].exists, "the check is offered though it was done")
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "No fuse found")).firstMatch.exists, "the guess from part names shows beside the assistant's own answer")

        // What it verified, and how, is one tap away.
        let verified = app.buttons["review-verified"]
        let evidence = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "MCP73831 datasheet")).firstMatch
        XCTAssertTrue(verified.exists && !evidence.exists)
        for _ in 0..<4 where !verified.isHittable || verified.frame.midY > finish.frame.minY - 40 {
            app.scrollViews.firstMatch.swipeUp(velocity: .slow)
        }
        verified.tap()
        XCTAssertTrue(evidence.waitForExistence(timeout: 5), "what the assistant checked isn't shown")
        check(app, "review-checked-open")
        verified.tap()
        app.scrollViews.firstMatch.swipeDown(velocity: .fast)

        for index in 0..<3 {
            let point = points.element(boundBy: index)
            for _ in 0..<6 where !point.isHittable || point.frame.midY > finish.frame.minY - 40 {
                app.scrollViews.firstMatch.swipeUp(velocity: .slow)
            }
            // On the circle: a long point's middle may lie under the bar.
            point.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.1)).withOffset(CGVector(dx: 6, dy: 6)).tap()
            XCTAssertEqual(point.value as? String, "1", "a tap didn't tick the point")
        }
        XCTAssertTrue(app.staticTexts["3 of 3 confirmed"].waitForExistence(timeout: 5))
        XCTAssertTrue(finish.isEnabled && finish.isHittable)
        check(app, "review-checked-ticked")

        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        check(app, "review-checked-landscape")
        XCUIDevice.shared.orientation = .portrait
    }

    /// With no answers from the assistant yet, the sheet offers its check
    /// above the points.
    func testReviewOffersTheAssistant() {
        let app = launch(["-sheet", "review", "-offer", "YES"])
        XCTAssertTrue(app.staticTexts["Review Before Manufacturing"].waitForExistence(timeout: 30))
        let offer = app.buttons["review-with-assistant"]
        XCTAssertTrue(offer.exists && offer.isHittable, "the assistant's check isn't offered")
        XCTAssertEqual(app.switches.matching(identifier: "review-point").count, 7)
        check(app, "review-offer")
    }

    /// The bring-up check: the step fits under the board, the list of
    /// steps opens, and a note can be typed with the keyboard up.
    func testBringUpCheck() {
        let app = launch(["-sheet", "bringup"])
        XCTAssertTrue(app.staticTexts["Bring-Up Check"].waitForExistence(timeout: 30))
        let yes = app.buttons["Yes"]
        XCTAssertTrue(yes.waitForExistence(timeout: 30), "the first step isn't shown")
        check(app, "bringup")
        XCTAssertTrue(app.buttons["Done"].isHittable, "Done is out of reach")

        // The list of steps, where it has no column of its own: choosing
        // one goes there and puts the list away.
        let steps = app.buttons["Steps"]
        if steps.exists {
            steps.tap()
            XCTAssertTrue(app.navigationBars["Steps"].waitForExistence(timeout: 10), "the list of steps didn't open")
            check(app, "bringup-steps")
            let second = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Every part the right way round'")).firstMatch
            XCTAssertTrue(second.exists, "the second step isn't in the list")
            second.tap()
            XCTAssertTrue(app.staticTexts["Every part the right way round"].waitForExistence(timeout: 10), "choosing in the list didn't go there")
            XCTAssertFalse(app.navigationBars["Steps"].exists, "the list stayed up")
            check(app, "bringup-second-step")
        }

        // "No" asks what it read: the note can be typed and is still in
        // view with the keyboard up.
        let no = app.buttons["No"]
        for _ in 0..<4 where !no.isHittable { app.swipeUp() }
        no.tap()
        let note = app.textFields.firstMatch.exists ? app.textFields.firstMatch : app.textViews.firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 10), "No didn't ask what it read")
        for _ in 0..<4 where !note.isHittable { app.swipeUp() }
        note.tap()
        note.typeText("0.3 ohm and a steady beep")
        XCTAssertTrue(note.isHittable, "the note is hidden while it's typed")
        check(app, "bringup-note")
    }

    /// A phone on its side: the board beside the step, and a note typed
    /// there stays in view over the keyboard.
    func testBringUpCheckOnItsSide() throws {
        try XCTSkipUnless(isPhone, "an iPad's sheet is the same either way up")
        let app = launch(["-sheet", "bringup"])
        XCTAssertTrue(app.buttons["Yes"].waitForExistence(timeout: 30), "the first step isn't shown")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        XCTAssertTrue(app.buttons["Done"].isHittable, "Done is out of reach")
        check(app, "bringup-landscape")
        let no = app.buttons["No"]
        for _ in 0..<6 where !no.isHittable { app.swipeUp() }
        no.tap()
        let note = app.textFields.firstMatch.exists ? app.textFields.firstMatch : app.textViews.firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 10), "No didn't ask what it read")
        for _ in 0..<6 where !note.isHittable { app.swipeUp() }
        note.tap()
        note.typeText("0.3 ohm")
        sleep(1)
        XCTAssertTrue(note.isHittable, "the note is hidden while it's typed")
        check(app, "bringup-landscape-note")
        XCUIDevice.shared.orientation = .portrait
    }
}

private extension XCUIElement.ElementType {
    var name: String {
        switch self {
        case .button: "Button"
        case .staticText: "Text"
        case .scrollView: "Scroll view"
        case .textField, .textView, .secureTextField: "Field"
        case .image: "Image"
        case .switch, .toggle: "Switch"
        case .navigationBar: "Navigation bar"
        case .toolbar: "Toolbar"
        default: "Element"
        }
    }
}
