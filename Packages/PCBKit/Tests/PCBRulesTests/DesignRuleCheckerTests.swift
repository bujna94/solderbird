import Foundation
import PCBCore
import Testing
@testable import PCBRules

struct DesignRuleCheckerTests {
    let checker = DesignRuleChecker()

    // MARK: Copper to copper

    @Test func differentNetPadsTooClose() throws {
        var test = TestDesign()
        let a = test.place(at: .mm(10, 10))
        let b = test.place(at: .mm(11.1, 10))
        test.net("A", a)
        test.net("B", b)

        let report = checker.check(test.design)
        let violation = try #require(report.violations.only)
        #expect(violation.kind == .clearance)
        #expect(violation.measured == .mm(0.1))
        #expect(violation.required == .mm(0.15))
        #expect(violation.layer == .top)
        #expect(violation.location.x == .mm(10.55))
        #expect(Set(violation.parts) == [a, b])
        #expect(violation.nets.count == 2)
        #expect(violation.message == "P1 pad 1 (A) is 0.1 mm from P2 pad 1 (B) on the top layer; they need 0.15 mm.")
    }

    @Test func sameNetPadsTouching() {
        var test = TestDesign()
        let a = test.place(at: .mm(10, 10))
        let b = test.place(at: .mm(11, 10))
        test.net("A", a, b)
        #expect(checker.check(test.design).isClean)
    }

    @Test func unconnectedPadsDoNotConflict() {
        var test = TestDesign()
        test.place(at: .mm(10, 10))
        test.place(at: .mm(11.05, 10))
        #expect(checker.check(test.design).isClean)
    }

    @Test func unconnectedPadNearANetIsAClearanceProblem() {
        var test = TestDesign()
        let a = test.place(at: .mm(10, 10))
        let b = test.place(at: .mm(20, 10))
        test.place(at: .mm(11.05, 10))
        test.net("A", a, b)
        #expect(checker.check(test.design).violations(of: .clearance).count == 1)
    }

    @Test func trackAcrossAPadOfAnotherNetIsAShort() throws {
        var test = TestDesign()
        let part = test.place(at: .mm(10, 10))
        test.net("A", part)
        let other = test.net("B")
        let track = test.track(other, from: .mm(8, 10), to: .mm(12, 10))

        let report = checker.check(test.design)
        let short = try #require(report.violations.only)
        #expect(short.kind == .short)
        #expect(short.measured == .zero)
        #expect(short.tracks == [track])
        #expect(short.parts == [part])
        #expect(report.counts == [.short: 1])
    }

    @Test func trackWithoutANetTouchingAPadIsAShort() {
        var test = TestDesign()
        let part = test.place(at: .mm(10, 10))
        test.net("A", part)
        test.track(nil, from: .mm(10, 10), to: .mm(15, 10))
        #expect(checker.check(test.design).violations.map(\.kind) == [.short])
    }

    @Test func clearanceBetweenTracksAndVias() {
        var test = TestDesign()
        let a = test.net("A")
        let b = test.net("B")
        // Track edges 0.1 mm apart.
        test.track(a, from: .mm(5, 5), to: .mm(15, 5))
        test.track(b, from: .mm(5, 5.3), to: .mm(15, 5.3))
        // Via edge 0.1 mm from the second track's edge.
        test.via(a, at: .mm(10, 5.3 + 0.1 + 0.1 + 0.3))
        let clearances = checker.check(test.design).violations(of: .clearance)
        #expect(clearances.count == 2)
        #expect(clearances.allSatisfy { $0.measured == .mm(0.1) })
    }

    @Test func throughHolePadClashesWithAnInnerTrack() throws {
        var test = TestDesign(board: Board(outline: .rectangle(width: .mm(50), height: .mm(30), cornerRadius: .zero), stackup: .fourLayer))
        let pin = test.place(TestDesign.throughHole, at: .mm(10, 10))
        test.net("A", pin)
        let smd = test.place(at: .mm(20, 11))
        test.net("C", smd)
        let b = test.net("B")
        // 1 mm from the pad center: 0.1 mm from the 0.8 mm pad radius.
        let inner = test.track(b, from: .mm(5, 11), to: .mm(15, 11), layer: CopperLayer(index: 1))
        // Passes under the top-side SMD pad on an inner layer: no clash.
        test.track(b, from: .mm(18, 11), to: .mm(22, 11), layer: CopperLayer(index: 2))

        let violation = try #require(checker.check(test.design).violations.only)
        #expect(violation.kind == .clearance)
        #expect(violation.layer == CopperLayer(index: 1))
        #expect(violation.tracks == [inner])
        #expect(violation.measured == .mm(0.1))
        #expect(violation.message.contains("inner layer 1"))
    }

    @Test func bottomSidePadsAreOnlyOnTheBottomLayer() {
        var test = TestDesign()
        let flipped = test.place(at: .mm(10, 10), side: .bottom)
        // A pad drawn on the bottom of its footprint ends up on top when flipped.
        var bottomPad = TestDesign.squarePad
        bottomPad.id = "Test:BottomPad"
        bottomPad.pads[0].side = .bottom
        let doubleFlipped = test.place(bottomPad, at: .mm(30, 10), side: .bottom)
        test.net("A", flipped, doubleFlipped)
        let b = test.net("B")
        test.track(b, from: .mm(8, 10), to: .mm(12, 10), layer: .top)
        test.track(b, from: .mm(10, 8), to: .mm(10, 12), layer: .bottom(of: .twoLayer))
        test.track(b, from: .mm(28, 10), to: .mm(32, 10), layer: .top)
        test.track(b, from: .mm(30, 8), to: .mm(30, 12), layer: .bottom(of: .twoLayer))

        let shorts = checker.check(test.design).violations(of: .short)
        #expect(shorts.map(\.layer) == [.bottom(of: .twoLayer), .top])
        #expect(shorts.map { $0.parts } == [[flipped], [doubleFlipped]])
    }

    // MARK: Sizes

    @Test func trackTooThin() throws {
        var test = TestDesign()
        let track = test.track(nil, from: .mm(10, 10), to: .mm(20, 10), width: .mm(0.1))
        let violation = try #require(checker.check(test.design).violations.only)
        #expect(violation.kind == .trackWidth)
        #expect(violation.tracks == [track])
        #expect(violation.measured == .mm(0.1))
        #expect(violation.required == .mm(0.15))
        #expect(violation.location == .mm(15, 10))
    }

    @Test func viaAnnularRingTooSmall() throws {
        var test = TestDesign()
        test.via(nil, at: .mm(10, 10), drill: .mm(0.3), diameter: .mm(0.5))
        let report = checker.check(test.design)
        #expect(report.violations.map(\.kind) == [.viaDiameter, .annularRing])
        let ring = try #require(report.violations(of: .annularRing).only)
        #expect(ring.measured == .mm(0.1))
        #expect(ring.required == .mm(0.15))
    }

    @Test func viaDrillTooSmall() {
        var test = TestDesign()
        test.via(nil, at: .mm(10, 10), drill: .mm(0.2), diameter: .mm(0.6))
        #expect(checker.check(test.design).violations.map(\.kind) == [.viaDrill])
    }

    @Test func holeSizesAgainstTheFab() {
        var test = TestDesign()
        var tiny = TestDesign.throughHole
        tiny.id = "Test:Tiny"
        tiny.pads[0].drill = .round(.mm(0.1))
        test.place(tiny, at: .mm(10, 10))
        test.design.board.holes = [MountingHole(position: .mm(30, 15), diameter: .mm(8), keepoutDiameter: .mm(8))]
        let report = DesignRuleChecker(profile: .jlcpcb2Layer).check(test.design)
        #expect(report.violations.map(\.kind) == [.holeTooSmall, .holeTooLarge])
        #expect(report.violations.map(\.measured) == [.mm(0.1), .mm(8)])
    }

    // MARK: Board edge and holes

    @Test func copperNearTheOutlineAndACutout() {
        var test = TestDesign()
        test.design.board.cutouts = [.rectangle(Rect(origin: .mm(20, 10), width: .mm(10), height: .mm(10)))]
        test.track(nil, from: .mm(10, 0.3), to: .mm(18, 0.3))
        test.track(nil, from: .mm(22, 9.6), to: .mm(28, 9.6))
        // Running off the board altogether.
        test.track(nil, from: .mm(45, 25), to: .mm(55, 25))

        let edges = checker.check(test.design).violations(of: .copperToEdge)
        #expect(edges.map(\.measured) == [.mm(0.2), .mm(0.3), .zero])
        #expect(edges.allSatisfy { $0.required == .mm(0.5) })
        #expect(edges[0].location.y == .mm(0.1))
        #expect(edges[2].message.contains("past the board edge"))
    }

    @Test func holeTooCloseToTheEdge() throws {
        var test = TestDesign()
        let hole = MountingHole(position: .mm(2, 15), diameter: .mm(3.2))
        test.design.board.holes = [hole]
        let violation = try #require(checker.check(test.design).violations.only)
        #expect(violation.kind == .holeToEdge)
        #expect(violation.measured == .mm(0.4))
        #expect(violation.holes == [hole.id])
    }

    @Test func padHoleNearTheEdgeIsReportedOnceWithItsCopper() {
        var test = TestDesign()
        test.place(TestDesign.throughHole, at: .mm(0.7, 15))
        #expect(checker.check(test.design).violations.map(\.kind) == [.copperToEdge])
    }

    @Test func holeToHole() throws {
        var test = TestDesign()
        test.design.board.holes = [
            MountingHole(position: .mm(10, 10), diameter: .mm(3), keepoutDiameter: .mm(3)),
            MountingHole(position: .mm(13.1, 10), diameter: .mm(3), keepoutDiameter: .mm(3)),
        ]
        let violation = try #require(checker.check(test.design).violations.only)
        #expect(violation.kind == .holeToHole)
        #expect(violation.measured == .mm(0.1))
        #expect(violation.location == .mm(11.55, 10))
    }

    @Test func viaHolesUseTheViaSpacing() throws {
        let profile = FabProfile.jlcpcb2Layer
        var test = TestDesign()
        test.design.board.rules = profile.designRules()
        let gnd = test.net("GND")
        test.via(gnd, at: .mm(10, 20), drill: .mm(0.2), diameter: .mm(0.4))
        test.via(gnd, at: .mm(10.38, 20), drill: .mm(0.2), diameter: .mm(0.4))
        let violation = try #require(DesignRuleChecker(profile: profile).check(test.design).violations.only)
        #expect(violation.kind == .holeToHole)
        #expect(violation.measured == .mm(0.18))
        #expect(violation.required == .mm(0.2))
    }

    @Test func copperInsideAMountingHoleKeepout() throws {
        var test = TestDesign()
        let hole = MountingHole(position: .mm(10, 10), diameter: .mm(3.2))
        test.design.board.holes = [hole]
        let track = test.track(nil, from: .mm(5, 12), to: .mm(15, 12))

        let violation = try #require(checker.check(test.design).violations.only)
        #expect(violation.kind == .keepout)
        #expect(violation.tracks == [track])
        #expect(violation.holes == [hole.id])
        #expect(violation.measured == .mm(0.3))
        #expect(violation.required == .mm(1.6))
    }

    // MARK: Connectivity

    @Test func anExposedPadDrawnInPiecesIsOnePad() throws {
        // Unnumbered copper squares on a numbered pad are that pad's copper.
        var test = TestDesign()
        let footprint = Footprint(id: "Test:Exposed", pads: [
            Pad(number: "1", kind: .smd, shape: .rectangle, position: .zero, size: .mm(3, 3)),
            Pad(number: "", kind: .smd, shape: .rectangle, position: .mm(-0.7, 0), size: .mm(1, 1)),
            Pad(number: "", kind: .smd, shape: .rectangle, position: .mm(0.7, 0), size: .mm(1, 1)),
        ])
        let part = Part(reference: "U1", library: LibraryReference(footprint: footprint.id), placement: Placement(position: .mm(20, 15)))
        test.design.footprints[footprint.id] = footprint
        test.design.parts.append(part)
        test.design.nets.append(Net(name: "GND", netClass: .ground, pins: [PinReference(part: part.id, pad: "1")]))
        #expect(checker.check(test.design).violations.isEmpty)
    }

    @Test func copperOnALayerTheBoardDoesNotHave() throws {
        // A file from a four-layer board opened as two: the copper is in no
        // Gerber, so it must be reported rather than passed as clean.
        var test = TestDesign()
        let track = test.track(nil, from: .mm(10, 10), to: .mm(20, 10))
        test.design.tracks[0].layer = CopperLayer(index: 2)
        test.design.zones = [Zone(net: nil, layer: CopperLayer(index: 3), outline: .rectangle(Rect(.mm(2, 2), .mm(8, 8))))]
        let found = checker.check(test.design).violations.filter { $0.kind == .stackup }
        #expect(found.count == 2)
        #expect(found.first?.tracks == [track])
    }

    @Test func copperNearAHoleWithNoKeepout() throws {
        // A keepout no wider than the hole still leaves an edge clearance:
        // the hole is a board edge.
        var test = TestDesign()
        test.design.board.holes = [MountingHole(position: .mm(20, 15), diameter: .mm(3), keepoutDiameter: .mm(3))]
        let track = test.track(nil, from: .mm(10, 13.1), to: .mm(30, 13.1))
        let violation = try #require(checker.check(test.design).violations.only)
        #expect(violation.kind == .keepout)
        #expect(violation.tracks == [track])
        #expect(violation.measured == .mm(0.3))
        #expect(violation.required == .mm(0.5))
    }

    @Test func copperNearAPlatedHolesRing() throws {
        // The 0.5 mm copper ring of a plated hole, plus a clearance.
        var test = TestDesign()
        test.design.board.holes = [MountingHole(position: .mm(20, 15), diameter: .mm(3), plated: true, keepoutDiameter: .mm(3))]
        test.track(nil, from: .mm(10, 12.8), to: .mm(30, 12.8))
        let violation = try #require(checker.check(test.design).violations.only)
        #expect(violation.kind == .keepout)
        #expect(violation.measured == .mm(0.6))
        #expect(violation.required == .mm(0.65))
        #expect(violation.message.contains("ring"))
        test.design.tracks[0].start = .mm(10, 12.7)
        test.design.tracks[0].end = .mm(30, 12.7)
        #expect(checker.check(test.design).isClean)
    }

    @Test func copperNearAPartsUnplatedHole() throws {
        // A connector with a locating peg beside its pad: the pad is where
        // its maker put it, another net's track isn't.
        let connector = Footprint(id: "Test:Peg", pads: [
            Pad(number: "1", kind: .smd, shape: .rectangle, position: .zero, size: .mm(1, 1)),
            Pad(number: "", kind: .mechanical, shape: .circle, position: .mm(1.2, 0), size: .mm(1, 1), drill: .round(.mm(1))),
        ])
        var test = TestDesign()
        test.place(connector, at: .mm(20, 15), reference: "J1")
        #expect(checker.check(test.design).isClean)
        let track = test.track(nil, from: .mm(21.2, 10), to: .mm(21.2, 14.2))
        let violation = try #require(checker.check(test.design).violations.only)
        #expect(violation.kind == .keepout)
        #expect(violation.tracks == [track])
        #expect(violation.measured == .mm(0.2))
        #expect(violation.message.contains("J1"))
    }

    // MARK: Voltage

    @Test func voltageBetweenNets() {
        func between(_ a: String, _ b: String, set: Double? = nil) -> Double {
            Net.voltageBetween(Net(name: a, voltage: set), Net(name: b, voltage: set))
        }
        // Rails named for their voltage are apart by the difference.
        #expect(between("+24V", "+12V") == 12)
        #expect(between("+24V", "GND") == 24)
        // One below ground: the sum.
        #expect(between("+24V", "-24V") == 48)
        #expect(between("-12V", "-5V") == 7)
        // A dash inside a name isn't a minus sign.
        #expect(between("USB-5V", "+5V") == 0)
        // Nets given a highest voltage don't reach it together.
        #expect(between("PHASE_U", "PHASE_V", set: 48) == 48)
        #expect(between("L", "N", set: 230) == 230)
        // Mains is named by its RMS; the peak counts.
        #expect(abs(between("L_230VAC", "N") - 325.27) < 0.01)
        #expect(Net.voltage(inName: "12VDC") == 12)
        #expect(Net.voltage(inName: "230VAC") == 230)
        #expect(Net.voltage(inName: "VREF") == nil)
        #expect(Net.voltageBetween(Net(name: "+48V"), nil) == 48)
    }

    @Test func oppositeRailsNeedTheSpaceForTheirSum() throws {
        var test = TestDesign()
        let positive = test.net("+24V"), negative = test.net("-24V")
        test.track(positive, from: .mm(10, 10), to: .mm(30, 10))
        test.track(negative, from: .mm(10, 10.6), to: .mm(30, 10.6))
        // 48 V apart: 0.6 mm (IPC-2221), and the tracks are 0.4 mm apart.
        let violation = try #require(checker.check(test.design).violations(of: .clearance).only)
        #expect(violation.required == .mm(0.6))
        #expect(violation.message.contains("48 V"))
    }

    @Test func ratsnestForAPartlyRoutedNet() throws {
        var test = TestDesign()
        let p1 = test.place(at: .mm(10, 10))
        let p2 = test.place(at: .mm(20, 10))
        let p3 = test.place(at: .mm(22, 20))
        let net = test.net("A", p1, p2, p3)
        test.track(net, from: .mm(10, 10), to: .mm(20, 10))

        let lines = checker.ratsnest(for: test.design)
        #expect(lines == [RatsnestLine(
            net: net,
            from: PinReference(part: p2, pad: "1"),
            to: PinReference(part: p3, pad: "1"),
            start: .mm(20, 10),
            end: .mm(22, 20)
        )])

        let unrouted = try #require(checker.check(test.design).violations.only)
        #expect(unrouted.kind == .unrouted)
        #expect(unrouted.missingConnections == 1)
        #expect(unrouted.nets == [net])
        #expect(unrouted.message == "A has 1 unrouted connection.")
    }

    @Test func ratsnestIsAMinimumSpanningTree() {
        var test = TestDesign()
        let parts = [0.0, 3, 10, 30].map { test.place(at: .mm(5 + $0, 10)) }
        let net = Net(name: "A", pins: parts.map { PinReference(part: $0, pad: "1") })
        test.design.nets = [net]
        let lines = checker.ratsnest(for: test.design)
        #expect(lines.count == 3)
        #expect(lines.map(\.length) == [.mm(3), .mm(7), .mm(20)])
    }

    @Test func viaJoinsTopAndBottomTracks() {
        var test = TestDesign()
        let top = test.place(at: .mm(10, 10))
        let bottom = test.place(at: .mm(30, 10), side: .bottom)
        let net = test.net("A", top, bottom)
        test.track(net, from: .mm(10, 10), to: .mm(20, 10), layer: .top)
        test.track(net, from: .mm(20, 10), to: .mm(30, 10), layer: .bottom(of: .twoLayer))

        let unrouted = checker.check(test.design)
        #expect(unrouted.violations.map(\.kind) == [.unrouted])
        #expect(checker.ratsnest(for: test.design).count == 1)

        test.via(net, at: .mm(20, 10))
        #expect(checker.check(test.design).isClean)
        #expect(checker.ratsnest(for: test.design).isEmpty)
    }

    // MARK: Fab profiles and stackup

    @Test func stackupTheFabDoesntOffer() {
        var test = TestDesign(board: Board(outline: .rectangle(width: .mm(50), height: .mm(30), cornerRadius: .zero), stackup: Stackup(copperLayerCount: 4, thickness: .mm(1.5))))
        test.design.board.rules = FabProfile.oshPark2Layer.designRules()
        let report = DesignRuleChecker(profile: .oshPark2Layer).check(test.design)
        #expect(report.violations.map(\.kind) == [.stackup, .stackup])
    }

    @Test func profileLimitsAreTheStricterOfBoardAndFab() {
        var test = TestDesign()
        test.track(nil, from: .mm(10, 10), to: .mm(20, 10), width: .mm(0.12))
        // The board's own 0.15 mm rule applies even though JLCPCB builds 0.1 mm.
        #expect(DesignRuleChecker(profile: .jlcpcb2Layer).check(test.design).violations.map(\.kind) == [.trackWidth])
        test.design.board.rules = FabProfile.jlcpcb2Layer.designRules()
        #expect(DesignRuleChecker(profile: .jlcpcb2Layer).check(test.design).isClean)
        #expect(DesignRuleChecker(profile: .oshPark2Layer).check(test.design).violations.map(\.kind) == [.trackWidth])
    }

    @Test func fabProfilesAreSane() {
        let presets = FabProfile.presets
        #expect(Set(presets.map(\.id)).count == presets.count)
        for profile in presets {
            #expect(profile.minTrackWidth > .zero && profile.minTrackWidth <= .mm(0.2), "\(profile.name)")
            #expect(profile.minClearance > .zero && profile.minClearance <= .mm(0.2), "\(profile.name)")
            #expect(profile.minViaDiameter >= profile.minViaDrill + profile.minAnnularRing * 2, "\(profile.name)")
            #expect(profile.minHoleSize <= profile.minViaDrill, "\(profile.name)")
            #expect(profile.minHoleSize < profile.maxHoleSize, "\(profile.name)")
            #expect(profile.edgeClearance >= .mm(0.2), "\(profile.name)")
            #expect(!profile.supportedLayerCounts.isEmpty, "\(profile.name)")
            #expect(profile.boardThicknesses.contains(.mm(1.6)), "\(profile.name)")
            #expect(profile.source.hasPrefix("https://"), "\(profile.name)")
            let rules = profile.designRules()
            #expect(rules.minTrackWidth == profile.minTrackWidth)
            #expect(rules.minClearance == profile.minClearance)
            #expect(rules.minViaDrill == profile.minViaDrill)
            #expect(rules.minViaDiameter == profile.minViaDiameter)
            #expect(rules.edgeClearance == profile.edgeClearance)
        }
        #expect(FabProfile.jlcpcb2Layer.minTrackWidth == .mm(0.1))
        #expect(FabProfile.oshPark2Layer.minTrackWidth == .mil(6))
        #expect(FabProfile.oshPark4Layer.minAnnularRing == .mil(4))
        #expect(FabProfile.jlcpcb4Layer.supportedLayerCounts == [4])
    }

    @Test func resultsAreDeterministic() {
        var test = TestDesign()
        for index in 0..<10 {
            test.place(at: .mm(5 + Double(index) * 1.05, 10))
            test.track(nil, from: .mm(5 + Double(index) * 2, 20), to: .mm(5 + Double(index) * 2, 25), width: .mm(0.1))
        }
        let first = checker.check(test.design)
        // Pad clearance problems between pads without nets aren't reported;
        // the thin tracks are.
        #expect(first.violations.count == 10)
        #expect(checker.check(test.design) == first)
        #expect(first.violations.map(\.kind) == first.violations.map(\.kind).sorted())
    }
}

extension Array {
    /// The single element, or nil when there are none or several.
    var only: Element? { count == 1 ? first : nil }
}

struct NoNetCopperTests {
    @Test func stackedPadsWithoutNetsAreNotShorts() throws {
        var design = Design(board: .rectangular(width: .mm(30), height: .mm(20)))
        let footprint = Footprint(
            id: "Test:Stacked",
            pads: [
                Pad(number: "A1", kind: .smd, shape: .rectangle, position: .zero, size: .mm(0.6, 1)),
                Pad(number: "B12", kind: .smd, shape: .rectangle, position: .zero, size: .mm(0.6, 1)),
            ],
            courtyard: .rectangle(Rect(.mm(-1, -1), .mm(1, 1)))
        )
        let part = LibraryPart(id: "s", name: "Stacked", summary: "", category: .connectors, referencePrefix: "J", footprint: footprint)
        let id = ID<Part>()
        try DesignEdit.place(part, at: Placement(position: .mm(15, 10)), id: id).apply(to: &design)
        #expect(DesignRuleChecker().check(design).violations(of: .short).isEmpty)

        // Once one pad is on a net, the other (no net) touching it is a short.
        design.nets = [Net(name: "GND", pins: [PinReference(part: id, pad: "A1")])]
        #expect(DesignRuleChecker().check(design).violations(of: .short).count == 1)
    }
}
