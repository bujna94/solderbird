import Testing
@testable import PCBCore
@testable import PCBRules

struct SafetyReviewTests {
    private func design(_ description: String = "", parts: [(String, String)] = [], nets: [String] = []) -> Design {
        Design(
            parts: parts.map { Part(reference: $0.0, library: LibraryReference(footprint: $0.1)) },
            nets: nets.map { Net(name: $0) },
            intent: Intent(description: description)
        )
    }

    /// Each point has a key and a short reference of its own, and the ones
    /// only a person can confirm say so.
    @Test func pointsAreKeyedAndTheUsersOwnAreMarked() throws {
        let board = design("Smart plug switching 230V with a relay, runs from a 1S LiPo when unplugged", parts: [("PS1", "hlk-pm01")], nets: ["+80V"])
        let points = SafetyReview.points(in: board)
        #expect(points.count == SafetyReview.hazards(in: board).map(\.checks.count).reduce(0, +))
        #expect(Set(points.map(\.key)).count == points.count && Set(points.map(\.ref)).count == points.count)
        #expect(points.first?.ref == "mains-1" && points.first?.check.personal == true)
        let polarity = try #require(points.first { $0.check.text.contains("polarity") })
        #expect(polarity.check.personal && polarity.ref == "lithium-4" && polarity.key == "lithium:" + polarity.check.text)
        let fuse = try #require(points.first { $0.check.text.hasPrefix("A fuse sized") })
        #expect(!fuse.check.personal && fuse.hazard == "Lithium battery")
        // What a person has looked at or will do is theirs to confirm.
        #expect(points.filter(\.check.personal).count == 5, "\(points.filter(\.check.personal).map(\.ref))")
    }

    @Test func aPlainBoardGetsOnlyTheGeneralPoints() {
        let hazards = SafetyReview.hazards(in: design("ESP32 reads a BME280", nets: ["+3V3", "GND", "SDA"]))
        #expect(hazards.map(\.kind) == [.general])
    }

    @Test func aLithiumBoardWithoutProtectionSaysWhatsMissing() throws {
        let hazards = SafetyReview.hazards(in: design("Runs from a 1S LiPo", parts: [("U2", "mcp73831")], nets: ["VBAT", "GND"]))
        let lithium = try #require(hazards.first { $0.kind == .lithium })
        #expect(lithium.found == "Found in your description, U2, net VBAT")
        #expect(lithium.missing.count == 2)

        let protected = SafetyReview.hazards(in: design("Runs from a 1S LiPo", parts: [("U2", "mcp73831"), ("U3", "dw01a"), ("F1", "Fuse:Fuse_1206_3216Metric")]))
        #expect(protected.first { $0.kind == .lithium }?.missing == [])
    }

    /// A charger for packs that protect themselves isn't missing protection:
    /// the description or an answer to the AI's question says so.
    @Test func thePacksOwnProtectionCounts() throws {
        let charger = [("U1", "mcp73831"), ("F1", "Fuse:Fuse_1206_3216Metric")]
        let described = SafetyReview.hazards(in: design("USB-C LiPo charger for packs with their own protection, charge only", parts: charger))
        #expect(try #require(described.first { $0.kind == .lithium }).missing == [])

        var answered = design("USB-C LiPo charger", parts: charger)
        answered.intent.decisions = [Decision(id: "protection", question: "Protect the cell on the board?", options: [
            .init(id: "board", title: "Protection on the board", detail: ""),
            .init(id: "pack", title: "Rely on the pack's own protection board", detail: ""),
        ], recommended: "board", chosen: "pack")]
        #expect(try #require(SafetyReview.hazards(in: answered).first { $0.kind == .lithium }).missing == [])

        // The recommended answer counts while none is chosen.
        answered.intent.decisions[0].chosen = nil
        #expect(try #require(SafetyReview.hazards(in: answered).first { $0.kind == .lithium }).missing.count == 1)
    }

    @Test func aCoinCellIsntABatteryPack() {
        let hazards = SafetyReview.hazards(in: design(parts: [("BT1", "Battery:BatteryHolder_Keystone_3034_1x20mm (CR2032 coin)")]))
        #expect(!hazards.contains { $0.kind == .lithium })
    }

    @Test func voltagesComeFromNetNames() {
        #expect(Net.voltage(inName: "+24V") == 24)
        #expect(Net.voltage(inName: "+3V3") == 3.3)
        #expect(Net.voltage(inName: "VBUS_20V") == 20)
        #expect(Net.voltage(inName: "12V0") == 12)
        #expect(Net.voltage(inName: "GND") == nil)
        #expect(Net.voltage(inName: "USB_D+") == nil)

        let hazards = SafetyReview.hazards(in: design(nets: ["+24V", "+5V", "GND"]))
        #expect(hazards.first { $0.kind == .highVoltage }?.found == "Nets at up to 24 V")
        #expect(SafetyReview.hazards(in: design(nets: ["+12V"])).allSatisfy { $0.kind != .highVoltage })
    }

    @Test func usbPDAndMotorsAndMains() {
        let stepper = SafetyReview.hazards(in: design("USB-PD-powered NEMA 17 controller", parts: [("U2", "tmc2209"), ("U4", "ch224k")]))
        #expect(stepper.map(\.kind) == [.highVoltage, .motor, .general])

        let mains = SafetyReview.hazards(in: design("Smart plug switching 230V with a relay", parts: [("PS1", "hlk-pm01")]))
        #expect(mains.first?.kind == .mains)
        #expect(mains.first?.missing.isEmpty == false)
    }

    @Test func wordsMatchWholeWordsOnly() {
        #expect(SafetyReview.contains("battery:batteryholder", word: "battery"))
        #expect(!SafetyReview.contains("combattery", word: "battery"))
        #expect(SafetyReview.contains("usb-pd-powered", word: "usb-pd"))
        #expect(!SafetyReview.contains("vbatt", word: "batt"))
    }

    @Test func reviewIsNeededAfterAIWork() {
        var design = design(parts: [("R1", "r-0603")])
        #expect(!design.needsReview)
        design.intent.aiChanged = true
        #expect(design.needsReview)
        design.intent.reviewed = true
        #expect(!design.needsReview)
    }
}
