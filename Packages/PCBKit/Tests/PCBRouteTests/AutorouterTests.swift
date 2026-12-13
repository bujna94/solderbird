import Foundation
import PCBCore
import PCBLibrary
import PCBRules
import Testing
@testable import PCBRoute

struct AutorouterTests {
    /// Asserts the routed board is complete and the new copper breaks no rule.
    private func expectClean(_ routed: Routed, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(routed.result.unrouted.isEmpty, "unrouted: \(routed.result.unrouted)", sourceLocation: sourceLocation)
        #expect(routed.unroutedInReport == 0, sourceLocation: sourceLocation)
        #expect(routed.copperViolations.isEmpty, "\(describe(routed.copperViolations))", sourceLocation: sourceLocation)
        #expect(!routed.result.isCancelled, sourceLocation: sourceLocation)
    }

    /// A board too large for the router's memory is refused, not attempted.
    @Test func refusesBoardsTooLargeForTheGrid() async throws {
        var board = TestBoard(width: 1500, height: 1500, layers: 4)
        let r1 = board.place("r-0603", at: 10, 10)
        let r2 = board.place("r-0603", at: 20, 14)
        board.net("N1", .signal, (r1, "2"), (r2, "1"))
        let result = await Autorouter().route(board.design)
        #expect(result.isBoardTooLarge)
        #expect(result.tracks.isEmpty)
        #expect(result.unrouted.count == 1)
    }

    @Test func routesTwoResistors() async throws {
        var board = TestBoard()
        let r1 = board.place("r-0603", at: 10, 10)
        let r2 = board.place("r-0603", at: 20, 14)
        let net = board.net("N1", .signal, (r1, "2"), (r2, "1"))

        let routed = try await route(board.design)
        expectClean(routed)
        let tracks = routed.tracks(of: net)
        #expect(!tracks.isEmpty)
        #expect(routed.result.vias.isEmpty)
        #expect(tracks.allSatisfy { $0.origin == .ai && $0.width == .mm(0.25) && $0.layer == .top })
        // Ends sit exactly on the pad centers.
        let ends = tracks.flatMap { [$0.start, $0.end] }
        #expect(ends.contains(.mm(10.825, 10)))
        #expect(ends.contains(.mm(19.175, 14)))
        // Grid steps are merged into a few clean segments at 45° multiples.
        #expect(tracks.count <= 3)
        for track in tracks {
            let dx = abs(track.end.x.nanometers - track.start.x.nanometers)
            let dy = abs(track.end.y.nanometers - track.start.y.nanometers)
            #expect(dx == 0 || dy == 0 || dx == dy, "\(track.start) → \(track.end) isn't at a multiple of 45°")
        }
        // The input design is untouched.
        #expect(board.design.tracks.isEmpty)
    }

    /// A net that carries current gets tracks as wide as IPC-2221 asks.
    @Test func sizesTracksForCurrent() async throws {
        var board = TestBoard()
        let left = board.place("xt30", at: 10, 15)
        let right = board.place("xt30", at: 40, 15)
        let net = board.net("+VM", .highCurrent, (left, "1"), (right, "1"))
        board.design.nets[0].current = 3

        let routed = try await route(board.design)
        expectClean(routed)
        let long = routed.tracks(of: net).filter { $0.start.distance(to: $0.end) > .mm(2) }
        #expect(!long.isEmpty)
        #expect(long.allSatisfy { $0.width == .mm(1.4) }, "\(long.map(\.width))")
    }

    /// A 4 A supply between output capacitors narrows only to the 1 mm an
    /// 0805 pad allows, never to the narrowest class, and the design checks
    /// accept the neck the router draws (they once called a 1 mm pad not
    /// small and flagged it, which nothing could fix).
    @Test func necksIntoAn0805PadAreAsWideAsThePad() async throws {
        var board = TestBoard()
        let jack = board.place("xt30", at: 10, 15)
        let first = board.place("c-0805", at: 30, 15, rotation: 90)
        let second = board.place("c-0805", at: 35, 15, rotation: 90)
        let net = board.net("+5V", .highCurrent, (jack, "1"), (first, "1"), (second, "1"))
        board.design.nets[0].current = 4

        let routed = try await route(board.design)
        expectClean(routed)
        let tracks = routed.tracks(of: net)
        #expect(!tracks.isEmpty)
        #expect(tracks.allSatisfy { $0.width >= .mm(1) }, "\(tracks.map(\.width))")
        var design = board.design
        design.tracks += routed.result.tracks
        design.vias += routed.result.vias
        let narrow = DesignGuidelines.check(design).filter { $0.rule == .trackWidthForCurrent }
        #expect(narrow.isEmpty, "\(narrow.map(\.message))")
    }

    /// Two nets that must cross on a board whose edges leave no way around:
    /// one has to drop to the bottom layer.
    @Test func crossingNetsUseVias() async throws {
        var board = TestBoard(width: 20, height: 20)
        let left = board.place("r-0603", at: 1.2, 10, rotation: 90)
        let right = board.place("r-0603", at: 18.8, 10, rotation: 90)
        let bottom = board.place("r-0603", at: 10, 1.2)
        let top = board.place("r-0603", at: 10, 18.8)
        board.net("ACROSS", .signal, (left, "1"), (right, "1"))
        board.net("UP", .signal, (bottom, "1"), (top, "1"))

        let routed = try await route(board.design)
        expectClean(routed)
        #expect(routed.result.vias.count >= 2)
        #expect(routed.result.tracks.contains { $0.layer == .bottom(of: .twoLayer) })
        for via in routed.result.vias {
            #expect(via.drill == .mm(0.3) && via.diameter == .mm(0.6) && via.origin == .ai)
            #expect(via.span == .top ... .bottom(of: .twoLayer))
        }
    }

    @Test func crossingNetsOnFourLayers() async throws {
        var board = TestBoard(width: 20, height: 20, layers: 4)
        let left = board.place("r-0603", at: 1.2, 10, rotation: 90)
        let right = board.place("r-0603", at: 18.8, 10, rotation: 90)
        let bottom = board.place("r-0603", at: 10, 1.2)
        let top = board.place("r-0603", at: 10, 18.8)
        board.net("ACROSS", .signal, (left, "1"), (right, "1"))
        board.net("UP", .signal, (bottom, "1"), (top, "1"))

        let routed = try await route(board.design)
        expectClean(routed)
        #expect(routed.result.vias.allSatisfy { $0.span == .top ... CopperLayer(index: 3) })
    }

    /// Every SOIC-8 pin to a pin of a 1×8 header beside it: the left row has
    /// to get round the package and the right row crosses itself.
    @Test func fansOutSOICToHeader() async throws {
        var board = TestBoard(width: 45, height: 40)
        let chip = board.place("soic-8", at: 15, 20)
        let header = board.place("header-1x08", at: 30, 28.89)
        for pin in 1...8 {
            board.net("S\(pin)", .signal, (chip, "\(pin)"), (header, "\(pin)"))
        }
        let routed = try await route(board.design)
        expectClean(routed)
        print("SOIC fan-out: \(routed.result.tracks.count) tracks, \(routed.result.vias.count) vias, \(routed.result.statistics.iterations) iterations, \(routed.result.statistics.duration)")
    }

    /// All 32 pins of a 0.5 mm pitch QFN out to headers on its four sides.
    @Test func escapesQFN() async throws {
        var board = TestBoard(width: 50, height: 40)
        let chip = board.place("qfn-32", at: 25, 20)
        let left = board.place("header-1x08", at: 12, 28.89)
        let bottom = board.place("header-1x08", at: 16.11, 7, rotation: 90)
        let right = board.place("header-1x08", at: 38, 11.11, rotation: 180)
        let top = board.place("header-1x08", at: 33.89, 33, rotation: 270)
        for i in 0..<8 {
            board.net("L\(i)", .signal, (chip, "\(1 + i)"), (left, "\(1 + i)"))
            board.net("B\(i)", .signal, (chip, "\(9 + i)"), (bottom, "\(1 + i)"))
            board.net("R\(i)", .signal, (chip, "\(17 + i)"), (right, "\(1 + i)"))
            board.net("T\(i)", .signal, (chip, "\(25 + i)"), (top, "\(1 + i)"))
        }
        let routed = try await route(board.design)
        expectClean(routed)
        // Tracks into the 0.25 mm wide pads are no wider than the pads.
        #expect(routed.result.tracks.allSatisfy { $0.width <= .mm(0.25) })
        print("QFN escape: \(routed.result.tracks.count) tracks, \(routed.result.vias.count) vias, \(routed.result.statistics.iterations) iterations, \(routed.result.statistics.duration)")
    }

    /// A 0.4 mm pitch QFN-56: a whole side of consecutive pins, and every
    /// other pin on the rest.
    @Test func escapesFinePitchQFN() async throws {
        var board = TestBoard(width: 60, height: 60)
        let chip = board.place("rp2040", at: 30, 30)
        let leftNear = board.place("header-1x08", at: 16, 40)
        let leftFar = board.place("header-1x08", at: 12, 40)
        let bottom = board.place("header-1x08", at: 21.11, 14, rotation: 90)
        let right = board.place("header-1x08", at: 46, 21.11, rotation: 180)
        let top = board.place("header-1x08", at: 38.89, 46, rotation: 270)
        for pin in 1...14 {
            board.net("L\(pin)", .signal, (chip, "\(pin)"), pin <= 8 ? (leftNear, "\(pin)") : (leftFar, "\(pin - 8)"))
        }
        for i in 0..<7 {
            board.net("B\(i)", .signal, (chip, "\(15 + 2 * i)"), (bottom, "\(1 + i)"))
            board.net("R\(i)", .signal, (chip, "\(29 + 2 * i)"), (right, "\(1 + i)"))
            board.net("T\(i)", .signal, (chip, "\(43 + 2 * i)"), (top, "\(1 + i)"))
        }
        let routed = try await route(board.design)
        expectClean(routed)
        // Into 0.2 mm pads the tracks narrow to 0.2 mm, and between the pins
        // to the rules' minimum.
        let padEnds = routed.result.tracks.filter { track in
            routed.design.padInstances().contains { $0.part == chip && ($0.center == track.start || $0.center == track.end) }
        }
        #expect(!padEnds.isEmpty && padEnds.allSatisfy { $0.width <= .mm(0.2) })
        print("0.4 mm QFN escape: \(routed.result.tracks.count) tracks, \(routed.result.vias.count) vias, \(routed.result.statistics.iterations) iterations, \(routed.result.statistics.duration)")
    }

    /// A mounting hole's keepout sits on the straight line between two pads.
    @Test func detoursAroundMountingHole() async throws {
        var board = TestBoard(width: 40, height: 30)
        try DesignEdit.addMountingHoles([MountingHole(position: .mm(20, 15), diameter: .mm(3.2))]).apply(to: &board.design)
        let r1 = board.place("r-0603", at: 10, 15)
        let r2 = board.place("r-0603", at: 30, 15)
        let net = board.net("N1", .signal, (r1, "2"), (r2, "1"))

        let routed = try await route(board.design)
        expectClean(routed)
        let length = routed.tracks(of: net).reduce(0.0) { $0 + $1.start.distance(to: $1.end).millimeters }
        #expect(length > 18.35 + 0.5, "the track should go around the hole, not through it")
    }

    /// A slot cut through the board between two parts, and parts close to
    /// the board edge.
    @Test func respectsCutoutsAndEdges() async throws {
        var board = TestBoard(width: 40, height: 30)
        board.design.board.cutouts = [.rectangle(Rect(.mm(19, 4), .mm(21, 26)))]
        let r1 = board.place("r-0603", at: 10, 15)
        let r2 = board.place("r-0603", at: 30, 15)
        // Pads 0.775 mm from the edge: too close for a track to pass outside them.
        let r3 = board.place("r-0603", at: 2.0, 1.25)
        let r4 = board.place("r-0603", at: 38.0, 28.75)
        board.net("N1", .signal, (r1, "2"), (r2, "1"))
        board.net("N2", .signal, (r3, "1"), (r4, "2"))

        let routed = try await route(board.design)
        expectClean(routed)
        #expect(routed.report.violations(of: .copperToEdge).isEmpty)
    }

    @Test func powerNetsGetWiderTracks() async throws {
        var board = TestBoard(width: 40, height: 30)
        let r1 = board.place("r-1206", at: 10, 10)
        let r2 = board.place("r-1206", at: 30, 20)
        let chip = board.place("qfn-32", at: 20, 10)
        let r3 = board.place("r-0603", at: 10, 20)
        let vcc = board.net("VCC", .power, (r1, "2"), (r2, "1"), (chip, "5"))
        let gnd = board.net("GND", .ground, (r1, "1"), (r3, "1"))
        let signal = board.net("SIG", .signal, (r2, "2"), (r3, "2"))

        let routed = try await route(board.design)
        expectClean(routed)
        // Power is 0.5 mm wide except the neck into the 0.25 mm QFN pad.
        let power = routed.tracks(of: vcc)
        #expect(power.contains { $0.width == .mm(0.5) })
        #expect(power.allSatisfy { $0.width == .mm(0.5) || $0.width == .mm(0.25) })
        #expect(routed.tracks(of: gnd).allSatisfy { $0.width == .mm(0.5) })
        #expect(routed.tracks(of: signal).allSatisfy { $0.width == .mm(0.25) })
    }

    /// A locked track of another net lies across the way, and an existing
    /// track of the net itself is used as a place to connect to.
    @Test func keepsExistingCopper() async throws {
        var board = TestBoard(width: 40, height: 30)
        let r1 = board.place("r-0603", at: 10, 15)
        let r2 = board.place("r-0603", at: 30, 15)
        let r3 = board.place("r-0603", at: 20, 5)
        let r4 = board.place("r-0603", at: 20, 25)
        let r5 = board.place("r-0603", at: 10, 25)
        let r6 = board.place("r-0603", at: 30, 25)
        let across = board.net("ACROSS", .signal, (r1, "2"), (r2, "1"))
        let wall = board.net("WALL", .signal, (r3, "1"), (r4, "1"))
        let partial = board.net("PARTIAL", .signal, (r5, "2"), (r6, "1"))
        // WALL is fully routed, locked, and splits the board's top layer.
        let lockedTrack = Track(net: wall, layer: .top, start: .mm(19.175, 5), end: .mm(19.175, 25), width: .mm(0.3), locked: true)
        // PARTIAL is half done: a user track from R5 heads toward R6.
        let userTrack = Track(net: partial, layer: .top, start: .mm(10.825, 25), end: .mm(16, 25), width: .mm(0.25))
        try DesignEdit.addCopper(tracks: [lockedTrack, userTrack]).apply(to: &board.design)

        let routed = try await route(board.design)
        expectClean(routed)
        #expect(routed.design.tracks.contains(lockedTrack))
        #expect(routed.design.tracks.contains(userTrack))
        #expect(routed.tracks(of: wall).isEmpty)
        // ACROSS can't cross the wall on top, so it dives under it.
        #expect(routed.result.vias.contains { $0.net == across })
        // PARTIAL starts where the user's track ends, not back at R5.
        let partialTracks = routed.tracks(of: partial)
        #expect(!partialTracks.isEmpty)
        #expect(!partialTracks.contains { $0.start == .mm(10.825, 25) || $0.end == .mm(10.825, 25) })
    }

    /// Ground pins on through-hole headers are already joined by a ground
    /// pour on the bottom layer; only the signal needs routing.
    @Test func skipsPadsJoinedByPour() async throws {
        var board = TestBoard(width: 40, height: 30)
        let j1 = board.place("header-1x04", at: 8, 20)
        let j2 = board.place("header-1x04", at: 32, 20)
        let gnd = board.net("GND", .ground, (j1, "1"), (j2, "1"))
        let signal = board.net("SIG", .signal, (j1, "3"), (j2, "3"))
        try DesignEdit.addZone(Zone(
            net: gnd,
            layer: .bottom(of: .twoLayer),
            outline: .rectangle(Rect(.mm(0, 0), .mm(40, 30)))
        )).apply(to: &board.design)

        let routed = try await route(board.design)
        expectClean(routed)
        #expect(routed.tracks(of: gnd).isEmpty)
        #expect(!routed.tracks(of: signal).isEmpty)
        // The signal stays off the pour's layer.
        #expect(routed.tracks(of: signal).allSatisfy { $0.layer == .top })
    }

    /// Pads an earlier attempt's tracks cut off from their pour are joined by
    /// a track of their own, which tracks can't cut, not left to the pour.
    @Test func detachedPadsAreJoinedByTracksNotThePour() async throws {
        var board = TestBoard(width: 40, height: 30)
        let j1 = board.place("header-1x04", at: 8, 20)
        let j2 = board.place("header-1x04", at: 32, 20)
        let gnd = board.net("GND", .ground, (j1, "1"), (j2, "1"))
        try DesignEdit.addZone(Zone(
            net: gnd,
            layer: .bottom(of: .twoLayer),
            outline: .rectangle(Rect(.mm(0, 0), .mm(40, 30)))
        )).apply(to: &board.design)

        // J2's ground pin is detached; J1's still has the pour, and J2's
        // doesn't simply drop into the pour beside it: the track runs to J1.
        var router = Autorouter()
        router.detached = [PinReference(part: j2, pad: "1")]
        let result = router.routeSynchronously(board.design, nets: nil, progress: nil)
        #expect(result.unrouted.isEmpty)
        let tracks = result.tracks.filter { $0.net == gnd }
        let pins = board.design.padInstances().filter { $0.net == gnd }.map(\.center)
        #expect(pins.count == 2)
        #expect(pins.allSatisfy { pin in tracks.contains { $0.start == pin || $0.end == pin } })
        var routed = board.design
        try result.edit.apply(to: &routed)
        #expect(DesignRuleChecker().check(routed).violations.filter { $0.kind != .unrouted }.isEmpty)
    }

    /// A track that only ends in a pour is joined to it, as the design
    /// checks have it: nothing more is routed beside it.
    @Test func aTrackEndingInAPourIsJoinedToIt() async throws {
        var board = TestBoard(width: 50, height: 40)
        let c1 = board.place("c-0603", at: 8, 20)
        let c2 = board.place("c-0603", at: 42, 20)
        let gnd = board.net("GND", .ground, (c1, "2"), (c2, "2"))
        try DesignEdit.addZone(Zone(net: gnd, layer: .top, outline: .rectangle(Rect(.mm(30, 0), .mm(50, 40))))).apply(to: &board.design)
        // From the pad outside the pour (the track's start) into the pour.
        board.design.tracks.append(Track(net: gnd, layer: .top, start: .mm(8.825, 20), end: .mm(35, 20), width: .mm(0.4)))

        let routed = try await route(board.design)
        expectClean(routed)
        #expect(routed.tracks(of: gnd).isEmpty)
        #expect(routed.result.vias.isEmpty)
    }

    /// A track across a pour cuts it: the pads the pour joined are joined
    /// again another way, and the result says so if they can't be.
    @Test func aPourCutByANewTrackIsJoinedAgain() async throws {
        var board = TestBoard(width: 50, height: 40)
        let c1 = board.place("c-0603", at: 8, 20)
        let c2 = board.place("c-0603", at: 42, 20)
        let gnd = board.net("GND", .ground, (c1, "2"), (c2, "2"))
        let r1 = board.place("r-0603", at: 25, 8)
        let r2 = board.place("r-0603", at: 25, 32)
        let signal = board.net("SIG", .signal, (r1, "1"), (r2, "1"))
        // A strip of ground across the whole board on both layers, between
        // the signal's two ends: the signal has to cross one of them.
        for layer in [CopperLayer.top, .bottom(of: .twoLayer)] {
            try DesignEdit.addZone(Zone(net: gnd, layer: layer, outline: .rectangle(Rect(.mm(0, 15), .mm(50, 25))))).apply(to: &board.design)
        }
        #expect(DesignRuleChecker().check(board.design).violations(of: .unrouted).reduce(0) { $0 + ($1.missingConnections ?? 0) } == 1)

        let routed = try await route(board.design)
        #expect(!routed.tracks(of: signal).isEmpty)
        // What the result says is left matches what the checks find.
        #expect(routed.result.unrouted.count == routed.unroutedInReport)
        expectClean(routed)
    }

    /// A board whose outline isn't a shape has nowhere to route: everything
    /// is left unrouted, and nothing crashes.
    @Test func aBoardWithNoOutlineIsLeftUnrouted() async throws {
        var board = TestBoard()
        let r1 = board.place("r-0603", at: 10, 10)
        let r2 = board.place("r-0603", at: 20, 14)
        board.net("N1", .signal, (r1, "2"), (r2, "1"))
        board.design.board.outline = .custom(Contour(start: .mm(0, 0), segments: []))
        let result = await Autorouter().route(board.design)
        #expect(result.tracks.isEmpty)
        #expect(result.unrouted.count == 1)
        #expect(!result.isBoardTooLarge)
    }

    /// A net given an absurd current doesn't ask for a track wider than the
    /// board (or stop the router working it out).
    @Test func anAbsurdCurrentDoesNotStopRouting() async throws {
        var board = TestBoard()
        let r1 = board.place("r-0603", at: 10, 10)
        let r2 = board.place("r-0603", at: 20, 14)
        let net = board.net("N1", .signal, (r1, "2"), (r2, "1"))
        let index = try #require(board.design.nets.firstIndex { $0.id == net })
        board.design.nets[index].current = 1e12
        let result = await Autorouter().route(board.design)
        #expect(!result.isCancelled)
        #expect(result.tracks.allSatisfy { $0.width <= .mm(40) })
    }

    /// Surface-mount ground pads on top drop straight through a via into a
    /// ground pour on the bottom instead of running tracks to each other.
    @Test func dropsViasIntoGroundPour() async throws {
        var board = TestBoard(width: 50, height: 40)
        let header = board.place("header-1x04", at: 5, 25)
        var pins: [(ID<Part>, String)] = [(header, "1")]
        for i in 0..<6 {
            let part = board.place("c-0603", at: 15 + Double(i % 3) * 10, 12 + Double(i / 3) * 16)
            pins.append((part, "2"))
        }
        let gnd = board.net("GND", .ground, pins)
        try DesignEdit.addZone(Zone(
            net: gnd,
            layer: .bottom(of: .twoLayer),
            outline: .rectangle(Rect(.mm(0, 0), .mm(50, 40)))
        )).apply(to: &board.design)

        let routed = try await route(board.design)
        expectClean(routed)
        // One via per capacitor, each next to its pad: no long ground tracks.
        #expect(routed.result.vias.count == 6)
        let longest = routed.tracks(of: gnd).map { $0.start.distance(to: $0.end) }.max() ?? .zero
        #expect(longest < .mm(2))
    }

    @Test func routesOnlyRequestedNets() async throws {
        var board = TestBoard()
        let r1 = board.place("r-0603", at: 10, 10)
        let r2 = board.place("r-0603", at: 20, 10)
        let a = board.net("A", .signal, (r1, "1"), (r2, "1"))
        let b = board.net("B", .signal, (r1, "2"), (r2, "2"))
        let result = await Autorouter().route(board.design, nets: [b])
        #expect(result.tracks.allSatisfy { $0.net == b })
        #expect(!result.tracks.isEmpty)
        #expect(!result.unrouted.contains { $0.net == a })
    }

    @Test func reportsWhatCantBeRouted() async throws {
        var board = TestBoard(width: 30, height: 20)
        // R2 sits in a ring of copper of another net on both layers: a via
        // can't get out either.
        let r1 = board.place("r-0603", at: 5, 10)
        let r2 = board.place("r-0603", at: 20, 10)
        let ring = board.place("r-0603", at: 25, 3)
        let walled = board.net("WALLED", .signal, (r1, "2"), (r2, "1"))
        let other = board.net("RING", .signal, (ring, "1"), (ring, "2"))
        let corners: [Point] = [.mm(17, 7), .mm(23, 7), .mm(23, 13), .mm(17, 13)]
        var tracks: [Track] = []
        for layer in [CopperLayer.top, .bottom(of: .twoLayer)] {
            for i in 0..<4 {
                tracks.append(Track(net: other, layer: layer, start: corners[i], end: corners[(i + 1) % 4], width: .mm(0.5), locked: true))
            }
        }
        try DesignEdit.addCopper(tracks: tracks).apply(to: &board.design)

        let routed = try await route(board.design, nets: [walled])
        #expect(routed.result.unrouted.count == 1)
        #expect(routed.result.unrouted.first?.net == walled)
        #expect(routed.copperViolations.isEmpty, "\(describe(routed.copperViolations))")
    }

    @Test func isDeterministic() async throws {
        var board = TestBoard(width: 45, height: 40)
        let chip = board.place("soic-8", at: 15, 20)
        let header = board.place("header-1x08", at: 30, 28.89)
        for pin in 1...8 {
            board.net("S\(pin)", .signal, (chip, "\(pin)"), (header, "\(pin)"))
        }
        let first = await Autorouter().route(board.design)
        let second = await Autorouter().route(board.design)
        #expect(first.tracks == second.tracks)
        #expect(first.vias == second.vias)
        #expect(first.unrouted == second.unrouted)
        #expect(Set(first.tracks.map(\.id)).count == first.tracks.count)
    }

    @Test func stopsWhenCancelled() async throws {
        let design = PerformanceBoard.make()
        let task = Task { await Autorouter().route(design) }
        task.cancel()
        let result = await task.value
        #expect(result.isCancelled)
        #expect(result.tracks.isEmpty && result.vias.isEmpty)
    }

    @Test func reportsProgress() async throws {
        var board = TestBoard()
        let r1 = board.place("r-0603", at: 10, 10)
        let r2 = board.place("r-0603", at: 20, 14)
        board.net("N1", .signal, (r1, "2"), (r2, "1"))
        let phases = Mutex<[Autorouter.Progress.Phase]>([])
        _ = await Autorouter().route(board.design) { progress in
            phases.withLock { $0.append(progress.phase) }
        }
        let seen = phases.withLock { $0 }
        #expect(seen.first == .preparing)
        #expect(seen.last == .finished)
        #expect(seen.contains(.routing))
    }
}

import Synchronization
