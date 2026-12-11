import Foundation
import Testing
@testable import PCBCore

struct BoardTextTests {
    // MARK: Model and files

    @Test func olderDesignsWithoutTextStillLoad() throws {
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Design())) as! [String: Any]
        #expect(json["texts"] == nil) // Not written while there's none.
        json.removeValue(forKey: "texts")
        let decoded = try JSONDecoder().decode(Design.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.texts.isEmpty)
    }

    @Test func textRoundTripsAndFillsInDefaults() throws {
        var design = Design()
        let pin = PinReference(part: ID(), pad: "2")
        design.texts = [BoardText(text: "LOW VOLTAGE ONLY", position: .mm(20, 10), rotation: .degrees(90), side: .bottom, height: .mm(1.5), strokeWidth: .mm(0.2), locked: true, origin: .ai, pin: pin)]
        let decoded = try JSONDecoder().decode(Design.self, from: JSONEncoder().encode(design))
        #expect(decoded == design)

        // A text written with only what it must have.
        let minimal = #"{"id":"6F2B3C1E-1D2A-4E5B-9C8D-7A6B5C4D3E2F","text":"GND","position":{"x":5,"y":6}}"#
        let text = try JSONDecoder().decode(BoardText.self, from: Data(minimal.utf8))
        #expect(text.height == BoardText.defaultHeight)
        #expect(text.strokeWidth == BoardText.defaultStrokeWidth)
        #expect(text.side == .top && text.rotation == .zero && !text.locked && text.origin == .user && text.pin == nil)
    }

    // MARK: Font

    @Test func strokesAreCenteredAndMirroredOnTheBottom() {
        let top = BoardText(text: "1", position: .mm(30, 30))
        var bottom = top
        bottom.side = .bottom
        // The capitals' middle sits on the position, and the ink is
        // centered left to right.
        let box = top.localBounds!
        #expect((box.min.x + box.max.x).magnitude <= .nm(2))
        #expect(top.bounds.height > .mm(1) && top.bounds.height < .mm(1.2))
        // Mirrored left to right about the position, the same up and down.
        let mirrored = top.strokes.map { $0.map { Point(x: .mm(60) - $0.x, y: $0.y) } }
        #expect(bottom.strokes == mirrored)
        #expect(bottom.strokes != top.strokes)

        // Turned a quarter, the narrow "1" lies on its side.
        var turned = top
        turned.rotation = .degrees(90)
        #expect(top.bounds.width < top.bounds.height)
        #expect(turned.bounds.width > turned.bounds.height)
    }

    @Test func typographicMinusPrintsAsAHyphen() {
        #expect(StrokeFont.polylines("−").map { $0.map(\.x) } == StrokeFont.polylines("-").map { $0.map(\.x) })
        #expect(StrokeFont.polylines("é").count == StrokeFont.polylines("?").count)
    }

    // MARK: Edits

    @Test func addMoveTurnFlipChangeAndDelete() throws {
        var design = Design()
        let text = BoardText(text: "  IN  ", position: .mm(10, 10), origin: .ai)
        try DesignEdit.addText(text).apply(to: &design)
        #expect(design.texts.map(\.text) == ["IN"])

        try DesignEdit.moveTexts([text.id], by: .mm(1, 2)).apply(to: &design)
        #expect(design.texts[0].position == .mm(11, 12))
        // Changed by hand, it's the user's from then on.
        #expect(design.texts[0].origin == .user)
        try DesignEdit.rotateTexts([text.id], by: .degrees(-90)).apply(to: &design)
        #expect(design.texts[0].rotation == .degrees(270))
        try DesignEdit.flipTexts([text.id]).apply(to: &design)
        #expect(design.texts[0].side == .bottom && design.texts[0].rotation == .degrees(90))
        try DesignEdit.setTextSide([text.id], .top).apply(to: &design)
        #expect(design.texts[0].side == .top)
        try DesignEdit.editText(text.id, to: "PWM").apply(to: &design)
        try DesignEdit.setTextHeight([text.id], .mm(2)).apply(to: &design)
        #expect(design.texts[0].text == "PWM" && design.texts[0].height == .mm(2) && design.texts[0].strokeWidth == .mm(0.3))

        let before = design
        #expect(throws: DesignEditError.self) { try DesignEdit.editText(text.id, to: "   ").apply(to: &design) }
        #expect(throws: DesignEditError.self) { try DesignEdit.setTextHeight([text.id], .mm(50)).apply(to: &design) }
        #expect(design == before)

        try DesignEdit.setTextsLocked([text.id], true).apply(to: &design)
        #expect(throws: DesignEditError.self) { try DesignEdit.moveTexts([text.id], by: .mm(1, 0)).apply(to: &design) }
        #expect(throws: DesignEditError.self) { try DesignEdit.removeTexts([text.id]).apply(to: &design) }
        try DesignEdit.setTextsLocked([text.id], false).apply(to: &design)
        try DesignEdit.removeTexts([text.id]).apply(to: &design)
        #expect(design.texts.isEmpty)
    }

    @Test func resizingTheBoardFromItsLowerLeftMovesText() throws {
        var design = Design(board: .rectangular(width: .mm(40), height: .mm(30)))
        try DesignEdit.addText(BoardText(text: "A", position: .mm(10, 10))).apply(to: &design)
        try DesignEdit.resizeBoard(to: Rect(.mm(-5, -5), .mm(40, 30))).apply(to: &design)
        #expect(design.texts[0].position == .mm(15, 15))
    }
}

/// The connector labeller.
struct PinLabelTests {
    /// A 1 × N pin header along Y at 2.54 mm, its courtyard 1 mm around the pads.
    static func header(_ pins: Int) -> Footprint {
        let pads = (0..<pins).map { index in
            Pad(number: "\(index + 1)", kind: .throughHole, shape: .circle, position: .mm(0, -2.54 * Double(index)), size: .mm(1.7, 1.7), drill: .round(.mm(1)))
        }
        let low = -2.54 * Double(pins - 1)
        return Footprint(id: "Connector_PinHeader_2.54mm:PinHeader_1x\(pins)", pads: pads, courtyard: .rectangle(Rect(.mm(-1.5, low - 1.5), .mm(1.5, 1.5))))
    }

    /// A board with a two-pin battery input (J1), a four-pin header (J2)
    /// and a resistor (R1), wired.
    static func board() -> Design {
        var design = Design(board: .rectangular(width: .mm(60), height: .mm(40)))
        let two = header(2), four = header(4)
        let resistor = Footprint(id: "Resistor_SMD:R_0603", pads: [
            Pad(number: "1", kind: .smd, shape: .rectangle, position: .mm(-0.8, 0), size: .mm(0.9, 0.95)),
            Pad(number: "2", kind: .smd, shape: .rectangle, position: .mm(0.8, 0), size: .mm(0.9, 0.95)),
        ], courtyard: .rectangle(Rect(.mm(-1.5, -0.8), .mm(1.5, 0.8))))
        design.footprints = [two.id: two, four.id: four, resistor.id: resistor]
        let j1 = Part(reference: "J1", library: LibraryReference(footprint: two.id), placement: Placement(position: .mm(10, 20)))
        let j2 = Part(reference: "J2", library: LibraryReference(footprint: four.id), placement: Placement(position: .mm(40, 30)))
        let r1 = Part(reference: "R1", library: LibraryReference(footprint: resistor.id), placement: Placement(position: .mm(25, 20)))
        design.parts = [j1, j2, r1]
        design.nets = [
            Net(name: "VBAT", netClass: .power, pins: [PinReference(part: j1.id, pad: "1"), PinReference(part: r1.id, pad: "1")]),
            Net(name: "GND", netClass: .ground, pins: [PinReference(part: j1.id, pad: "2"), PinReference(part: j2.id, pad: "2")]),
            Net(name: "+5V", netClass: .power, pins: [PinReference(part: j2.id, pad: "1"), PinReference(part: r1.id, pad: "2")]),
            Net(name: "NET_SDA", pins: [PinReference(part: j2.id, pad: "3")]),
            // A name the editor made up says nothing: no label.
            Net(name: "N4", pins: [PinReference(part: j2.id, pad: "4")]),
        ]
        return design
    }

    func labels(of reference: String, in design: Design) -> [String] {
        let part = design.parts.first { $0.reference == reference }!
        return design.texts.filter { $0.pin?.part == part.id }.sorted { $0.pin!.pad < $1.pin!.pad }.map(\.text)
    }

    @Test func labelsConnectorPinsWithTheirNets() throws {
        var design = Self.board()
        try DesignEdit.labelConnectorPins().apply(to: &design)
        #expect(labels(of: "J1", in: design) == ["+", "−"])
        #expect(labels(of: "J2", in: design) == ["+5V", "GND", "SDA"])
        #expect(labels(of: "R1", in: design).isEmpty)
        #expect(design.texts.allSatisfy { $0.origin == .ai && $0.side == .top })

        // Each label is just outside its part's courtyard, level with its
        // pin, on the board and clear of every pad.
        let pads = design.padInstances()
        for text in design.texts {
            let part = design.part(text.pin!.part)!
            let courtyard = design.courtyard(of: part)!.bounds
            let pin = pads.first { $0.pin == text.pin }!
            #expect(!courtyard.contains(text.position))
            #expect((text.position.y - pin.center.y).magnitude < .mm(0.01))
            #expect(design.board.outline.contour.encloses(text.outline))
            #expect(!pads.contains { $0.contour.intersects(text.outline) })
        }
    }

    @Test func runningAgainReplacesTheLabels() throws {
        var design = Self.board()
        try DesignEdit.labelConnectorPins().apply(to: &design)
        let first = design.texts.map { [$0.text, "\($0.position)", "\($0.rotation)"] }
        try DesignEdit.labelConnectorPins().apply(to: &design)
        #expect(design.texts.count == 5)
        #expect(design.texts.map { [$0.text, "\($0.position)", "\($0.rotation)"] } == first)
    }

    @Test func userLabelsAndNotesStay() throws {
        var design = Self.board()
        let note = BoardText(text: "LOW VOLTAGE ONLY", position: .mm(30, 5), origin: .ai)
        design.texts = [note]
        try DesignEdit.labelConnectorPins().apply(to: &design)
        let sda = design.texts.first { $0.text == "SDA" }!
        try DesignEdit.editText(sda.id, to: "DATA").apply(to: &design)
        try DesignEdit.labelConnectorPins().apply(to: &design)
        #expect(design.texts.contains(note))
        #expect(design.texts.filter { $0.pin == sda.pin }.map(\.text) == ["DATA"])
        #expect(design.texts.count == 6)
    }

    @Test func labelsFollowTheirPartAndGoWithIt() throws {
        var design = Self.board()
        try DesignEdit.labelConnectorPins().apply(to: &design)
        let j2 = design.parts.first { $0.reference == "J2" }!
        try DesignEdit.moveParts([j2.id], by: .mm(-5, -3)).apply(to: &design)
        let pads = design.padInstances()
        for text in design.texts where text.pin?.part == j2.id {
            let pin = pads.first { $0.pin == text.pin }!
            #expect((text.position.y - pin.center.y).magnitude < .mm(0.01))
        }
        #expect(labels(of: "J2", in: design) == ["+5V", "GND", "SDA"])

        // A renamed net renames its label.
        let index = design.nets.firstIndex { $0.name == "NET_SDA" }!
        try DesignEdit.renameNet(design.nets[index].id, to: "SCL").apply(to: &design)
        #expect(labels(of: "J2", in: design) == ["+5V", "GND", "SCL"])

        try DesignEdit.removeParts([j2.id]).apply(to: &design)
        #expect(labels(of: "J1", in: design) == ["+", "−"])
        #expect(design.texts.count == 2)
    }

    /// Reel board 3: the AI added a diode over the terminal's "+" label.
    /// The label moves out from under it, still beside its pin.
    @Test func aPartPutOverALabelMovesIt() throws {
        var design = Self.board()
        try DesignEdit.labelConnectorPins().apply(to: &design)
        let plus = try #require(design.texts.first { $0.text == "+" })
        let r1 = try #require(design.parts.first { $0.reference == "R1" })
        try DesignEdit.moveParts([r1.id], by: plus.position - r1.placement.position).apply(to: &design)

        let moved = try #require(design.texts.first { $0.pin == plus.pin })
        #expect(moved.text == "+")
        #expect(moved.position != plus.position)
        #expect(design.partsUnder(moved).isEmpty)
        #expect(labels(of: "J1", in: design) == ["+", "−"])
    }

    /// With no clear spot for it, a covered label stays rather than going:
    /// the text check keeps saying so until something moves.
    @Test func aCoveredLabelWithNowhereToGoStays() throws {
        var design = Self.board()
        try DesignEdit.labelConnectorPins().apply(to: &design)
        let plus = try #require(design.texts.first { $0.text == "+" })
        // A part as big as the board around J1, but clear of its pads.
        let slab = Footprint(id: "Module:Slab", pads: [
            Pad(number: "1", kind: .smd, shape: .rectangle, position: .mm(20, 0), size: .mm(1, 1)),
        ], courtyard: .rectangle(Rect(.mm(-9.5, -19.5), .mm(49.5, 19.5))))
        design.footprints[slab.id] = slab
        try DesignEdit.place(LibraryPart(id: "slab", name: "Slab", summary: "", category: .modules, referencePrefix: "M", footprint: slab), at: Placement(position: .mm(10, 20))).apply(to: &design)

        #expect(labels(of: "J1", in: design) == ["+", "−"])
        #expect(design.texts.first { $0.pin == plus.pin }?.position == plus.position)
    }

    /// J2 with parts hard against both sides of its second pin.
    static func boxedInMiddlePin(origin: Origin) -> Design {
        var design = board()
        let resistor = design.footprints["Resistor_SMD:R_0603"]!
        design.parts.append(Part(reference: "R2", library: LibraryReference(footprint: resistor.id), placement: Placement(position: .mm(36.5, 27.46)), origin: origin))
        design.parts.append(Part(reference: "R3", library: LibraryReference(footprint: resistor.id), placement: Placement(position: .mm(43.5, 27.46)), origin: origin))
        return design
    }

    /// A pin in the middle of a row whose sides are full gets no label:
    /// one past the end of the row would read as the end pin's.
    @Test func aMiddlePinsLabelNeverGoesPastAnotherPin() throws {
        var design = Self.boxedInMiddlePin(origin: .user)
        design.labelConnectorPins()
        #expect(labels(of: "J2", in: design) == ["+5V", "SDA"])
        let j2 = design.parts.first { $0.reference == "J2" }!
        for text in design.texts where text.pin?.part == j2.id {
            let pin = j2.placement.position + Point(x: .zero, y: .mm(-2.54 * (Double(text.pin!.pad)! - 1)))
            // Level with its own pin, or beyond it at the end of the row.
            #expect(abs((text.position.y - pin.y).millimeters) < 0.01 || text.pin!.pad == "1" || text.pin!.pad == "4")
        }
    }

    /// Before routing, the AI's small parts beside a pin move aside so its
    /// label fits; the user's stay.
    @Test func partsInTheWayOfALabelMoveAside() throws {
        var design = Self.boxedInMiddlePin(origin: .ai)
        if let index = design.parts.firstIndex(where: { $0.reference == "J2" }) { design.parts[index].origin = .ai }
        let moved = design.makeRoomForPinLabels()
        #expect(moved.count == 1 && ["R2", "R3"].contains(moved.first!))
        #expect(design.placementIssues().isEmpty)
        design.labelConnectorPins()
        #expect(labels(of: "J2", in: design) == ["+5V", "GND", "SDA"])
        let gnd = try #require(design.texts.first { $0.text == "GND" })
        #expect(abs(gnd.position.y.millimeters - 27.46) < 0.01)

        var mine = Self.boxedInMiddlePin(origin: .user)
        if let index = mine.parts.firstIndex(where: { $0.reference == "J2" }) { mine.parts[index].origin = .ai }
        #expect(mine.makeRoomForPinLabels().isEmpty)
    }

    /// A net's whole name that has no room beside its pin gives way to its
    /// last word, when that still tells the pins apart.
    @Test func aLongLabelWithoutRoomShortensToItsLastWord() throws {
        var design = Self.board()
        if let index = design.nets.firstIndex(where: { $0.name == "NET_SDA" }) { design.nets[index].name = "SENSOR_DATA" }
        // J2's pad 3 is at (40, 24.92): the whole name runs into a note on
        // either side, the last word fits.
        design.texts = [
            BoardText(text: "X", position: .mm(33, 24.92)),
            BoardText(text: "X", position: .mm(46.5, 24.92)),
        ]
        design.labelConnectorPins()
        #expect(labels(of: "J2", in: design) == ["+5V", "GND", "DATA"])

        #expect(Design.shortened("RELAY_IN", among: ["+5V", "RELAY_IN", "GND"]) == ["IN"])
        // Not when another pin says the same, nor down to a number.
        #expect(Design.shortened("MOTOR_A_IN", among: ["MOTOR_A_IN", "MOTOR_B_IN"]).isEmpty)
        #expect(Design.shortened("OUT_1", among: ["OUT_1", "GND"]).isEmpty)
        #expect(Design.shortened("GND", among: ["GND"]).isEmpty)
    }

    @Test func largeConnectorsAndNamelessNetsAreLeftAlone() throws {
        var design = Self.board()
        let big = Self.header(10)
        design.footprints[big.id] = big
        let j3 = Part(reference: "J3", library: LibraryReference(footprint: big.id), placement: Placement(position: .mm(52, 35)))
        design.parts.append(j3)
        design.nets.append(Net(name: "GND2", netClass: .ground, pins: (1...10).map { PinReference(part: j3.id, pad: "\($0)") }))
        design.labelConnectorPins()
        #expect(labels(of: "J3", in: design).isEmpty)
        // Asked by hand for a part with nothing to label, the edit says so.
        let r1 = design.parts.first { $0.reference == "R1" }!
        #expect(throws: DesignEditError.self) { try DesignEdit.labelConnectorPins([r1.id]).apply(to: &design) }
    }

    /// A LiPo connector behind a protection circuit: its nets are the
    /// battery's sides, not ground.
    @Test func batterySidesArePlusAndMinus() throws {
        var design = Self.board()
        let j1 = design.parts.first { $0.reference == "J1" }!
        design.nets[0].name = "BAT+"
        design.nets[0].netClass = .signal
        design.nets[1].pins.removeAll { $0.part == j1.id }
        design.nets.append(Net(name: "BAT-", pins: [PinReference(part: j1.id, pad: "2")]))
        design.labelConnectorPins()
        #expect(labels(of: "J1", in: design) == ["+", "−"])
    }

    @Test func netNamesAreShortened() {
        #expect(Design.pinLabel(for: Net(name: "AGND")) == "GND")
        #expect(Design.pinLabel(for: Net(name: "NET_PWM")) == "PWM")
        #expect(Design.pinLabel(for: Net(name: "/relay/COM")) == "COM")
        #expect(Design.pinLabel(for: Net(name: "Net-(J1-Pad1)")) == nil)
        #expect(Design.pinLabel(for: Net(name: "N12")) == nil)
        #expect(Design.pinLabel(for: Net(name: "NO")) == "NO")
    }

    /// A connector whose labels all start the same way prints only what
    /// tells its pins apart; a word is never cut in half.
    @Test func sharedPrefixesAreDropped() throws {
        var design = Self.board()
        design.nets = [
            Net(name: "RELAY_COM", pins: [PinReference(part: design.parts[1].id, pad: "1")]),
            Net(name: "RELAY_NO", pins: [PinReference(part: design.parts[1].id, pad: "2")]),
            Net(name: "RELAY_NC", pins: [PinReference(part: design.parts[1].id, pad: "3")]),
        ]
        design.labelConnectorPins()
        #expect(labels(of: "J2", in: design) == ["COM", "NO", "NC"])

        let pad = Pad(number: "1", kind: .smd, shape: .circle, position: .zero, size: .mm(1, 1))
        let kept = Design.droppingSharedPrefix([(pad, "LED_STRIP+"), (pad, "LED_STRIP-")]).map(\.text)
        #expect(kept == ["STRIP+", "STRIP-"])
        #expect(Design.droppingSharedPrefix([(pad, "SDA1"), (pad, "SDA2")]).map(\.text) == ["SDA1", "SDA2"])
        #expect(Design.droppingSharedPrefix([(pad, "OUT_"), (pad, "OUT_B")]).map(\.text) == ["OUT_", "OUT_B"])
        #expect(Design.droppingSharedPrefix([(pad, "+5V"), (pad, "GND")]).map(\.text) == ["+5V", "GND"])
    }

    /// An end pin whose nearest sides are full is labelled past the end of
    /// the row, in line with it.
    @Test func aFullSideFallsBackToAnother() throws {
        var design = Self.board()
        // J2's pins run down from (40, 30): pad 1 is the top one.
        design.texts = [
            BoardText(text: "USER NOTE", position: .mm(34, 30)),
            BoardText(text: "USER NOTE", position: .mm(46, 30)),
        ]
        design.labelConnectorPins()
        let j2 = design.parts.first { $0.reference == "J2" }!
        let plus = try #require(design.texts.first { $0.pin == PinReference(part: j2.id, pad: "1") })
        #expect(plus.text == "+5V")
        #expect((plus.position.x - .mm(40)).magnitude < .mm(0.01) && plus.position.y > .mm(30))
        #expect(!design.texts.filter { $0.pin == nil }.contains { $0.outline.intersects(plus.outline) })
    }

    @Test func noRoomNoLabel() throws {
        // A board just big enough for the header: the labels would fall off it.
        var design = Self.board()
        design.board = .rectangular(width: .mm(13), height: .mm(25))
        design.parts.removeAll { $0.reference != "J1" }
        design.labelConnectorPins()
        #expect(design.texts.allSatisfy { design.board.outline.contour.encloses($0.outline) })
    }

    @Test func freeTextPositionIsBesideThePart() throws {
        let design = Self.board()
        let r1 = design.parts.first { $0.reference == "R1" }!
        let note = BoardText(text: "LOW VOLTAGE ONLY", position: .zero)
        let position = try #require(design.freeTextPosition(for: note, beside: r1.id))
        // Below it first.
        #expect(position.y < r1.placement.position.y)
    }

    /// Fix on a text problem: the user's note goes beside the nearest part
    /// with room; a pin label only beside its own part.
    @Test func aTextUnderAPartMovesClear() throws {
        var design = Self.board()
        let r1 = design.parts.first { $0.reference == "R1" }!
        let note = BoardText(text: "MINE", position: r1.placement.position)
        var label = BoardText(text: "+", position: r1.placement.position)
        label.pin = PinReference(part: r1.id, pad: "1")
        design.texts = [note, label]
        let noteMoved = design.moveTextClear(note.id)
        let labelMoved = design.moveTextClear(label.id)
        #expect(noteMoved && labelMoved)
        for text in design.texts {
            var others = LabelObstacles(design: design)
            others.texts.removeAll { $0.bounds == text.bounds }
            #expect(!others.spoils(text.bounds, side: text.side), "\(text.text)")
        }
        let moved = try #require(design.texts.first { $0.id == label.id })
        let courtyard = try #require(design.courtyard(of: r1)?.bounds)
        #expect(moved.position.distance(to: courtyard.center) < .mm(6), "beside R1")
    }

    /// An AI note the parts moved onto (or one past the edge) is moved
    /// beside the nearest part with room; the user's notes and notes that
    /// are fine stay where they are.
    @Test func aiNotesLeftOverPadsMoveClear() throws {
        var design = Self.board()
        let r1 = design.parts.first { $0.reference == "R1" }!
        let overR1 = BoardText(text: "30V DC MAX", position: r1.placement.position, origin: .ai)
        let pastEdge = BoardText(text: "LOW VOLTAGE ONLY", position: .mm(59, 5), origin: .ai)
        let fine = BoardText(text: "OK", position: .mm(50, 5), origin: .ai)
        let users = BoardText(text: "MINE", position: .mm(40, 15))
        // Printed over the user's note: the AI's note moves, the user's stays.
        let overMine = BoardText(text: "4A MAX", position: .mm(40, 15.3), origin: .ai)
        design.texts = [overR1, pastEdge, fine, users, overMine]

        #expect(design.moveAINotesClear() == 3)
        let after = Dictionary(uniqueKeysWithValues: design.texts.map { ($0.text, $0) })
        let obstacles = LabelObstacles(design: design)
        for name in ["30V DC MAX", "LOW VOLTAGE ONLY", "4A MAX"] {
            let note = try #require(after[name])
            var others = obstacles
            others.texts.removeAll { $0.bounds == note.bounds }
            #expect(!others.spoils(note.bounds, side: note.side))
        }
        #expect(after["OK"]?.position == fine.position)
        #expect(after["MINE"]?.position == users.position)
    }
}
