import Foundation
import PCBCore
import PCBLibrary
import PCBRules
import Testing
@testable import PCBRoute

/// A 100 × 80 mm board in the shape of a typical hobby design: eight ICs (a
/// 0.5 mm pitch QFN, SOICs, a TSSOP, SOT-23s), three headers and 48 passives.
/// Each passive sits between an IC pin and a supply, each header pin goes to
/// the nearest free IC pin, and leftover IC pins are paired up. `copies`
/// places the layout side by side on a wider board, sharing the supplies.
enum PerformanceBoard {
    static func make(layers: Int = 2, copies: Int = 1) -> Design {
        var board = TestBoard(width: 100 * Double(copies), height: 80, layers: layers)
        var ground: [(ID<Part>, String)] = []
        var supply: [(ID<Part>, String)] = []
        var signals = 0
        for copy in 0..<copies {
            let dx = 100 * Double(copy)
            let mcu = board.place("qfn-32", at: dx + 50, 38)
            let u2 = board.place("soic-8", at: dx + 27, 62)
            let u3 = board.place("soic-8", at: dx + 73, 62)
            let u4 = board.place("tssop-20", at: dx + 50, 14)
            let u5 = board.place("sot-23", at: dx + 16, 26)
            let u6 = board.place("sot-23", at: dx + 84, 26)
            let u7 = board.place("soic-14", at: dx + 27, 38)
            let u8 = board.place("soic-14", at: dx + 73, 38)
            let j1 = board.place("header-1x08", at: dx + 3.5, 52)
            let j2 = board.place("header-1x08", at: dx + 96.5, 52)
            let j3 = board.place("header-2x05", at: dx + 40, 74, rotation: 90)
            let chips = [mcu, u2, u3, u4, u5, u6, u7, u8]

            let copyGround: [(ID<Part>, String)] = [
                (mcu, "4"), (mcu, "13"), (mcu, "28"), (u2, "4"), (u3, "4"), (u4, "10"), (u5, "2"), (u6, "2"),
                (u7, "7"), (u8, "7"), (j1, "8"), (j2, "8"), (j3, "2"),
            ]
            let copySupply: [(ID<Part>, String)] = [
                (mcu, "5"), (mcu, "21"), (mcu, "29"), (u2, "8"), (u3, "8"), (u4, "20"), (u7, "14"), (u8, "14"),
                (j1, "1"), (j2, "1"), (j3, "1"),
            ]
            ground += copyGround
            supply += copySupply
            let used = Set((copyGround + copySupply).map { "\($0.0)/\($0.1)" })

            var free: [(part: ID<Part>, pin: String, at: Point)] = []
            for pad in board.design.padInstances() where chips.contains(pad.part) {
                let number = pad.pad.number
                guard !number.isEmpty, number != "33", !used.contains("\(pad.part)/\(number)") else { continue }
                free.append((pad.part, number, pad.center))
            }
            func takeNearest(to point: Point, notOn part: ID<Part>? = nil) -> (ID<Part>, String)? {
                var best: Int?
                for (index, candidate) in free.enumerated() where candidate.part != part {
                    if best == nil || candidate.at.distance(to: point) < free[best!].at.distance(to: point) { best = index }
                }
                guard let best else { return nil }
                let taken = free.remove(at: best)
                return (taken.part, taken.pin)
            }
            func center(_ part: ID<Part>, _ pin: String) -> Point {
                board.design.padInstances().first { $0.part == part && $0.pad.number == pin }!.center
            }

            let kinds = ["r-0603", "c-0402", "led-0603"]
            for index in 0..<48 {
                let column = index % 8
                let row = index / 8
                let part = board.place(kinds[index % 3], at: dx + 10 + Double(column) * 11.4, 8 + Double(row) * 12, rotation: index % 2 == 0 ? 0 : 90)
                signals += 1
                if let pin = takeNearest(to: center(part, "1")) {
                    board.net("P\(signals)", .signal, [(part, "1"), pin])
                }
                if index % 2 == 0 { ground.append((part, "2")) } else { supply.append((part, "2")) }
            }
            for header in [j1, j2, j3] {
                for pin in header == j3 ? Array(3...10) : Array(2...7) {
                    signals += 1
                    if let chipPin = takeNearest(to: center(header, "\(pin)")) {
                        board.net("H\(signals)", .signal, [(header, "\(pin)"), chipPin])
                    }
                }
            }
            while let first = free.first {
                free.removeFirst()
                guard let second = takeNearest(to: first.at, notOn: first.part) else { break }
                signals += 1
                board.net("B\(signals)", .signal, [(first.part, first.pin), second])
            }
        }
        board.net("GND", .ground, ground)
        board.net("VCC", .power, supply)
        return board.design
    }
}

extension TestBoard {
    @discardableResult
    mutating func net(_ name: String, _ netClass: NetClass, _ pins: [(ID<Part>, String)]) -> ID<Net> {
        for pair in zip(pins, pins.dropFirst()) {
            try? DesignEdit.connect(PinReference(part: pair.0.0, pad: pair.0.1), PinReference(part: pair.1.0, pad: pair.1.1)).apply(to: &design)
        }
        let id = design.netsByPin[PinReference(part: pins[0].0, pad: pins[0].1)]!
        try? DesignEdit.renameNet(id, to: name).apply(to: &design)
        try? DesignEdit.setNetClass(id, netClass).apply(to: &design)
        return id
    }
}

struct RoutePerformanceTests {
    private func run(layers: Int, copies: Int = 1) async throws {
        let design = PerformanceBoard.make(layers: layers, copies: copies)
        let baseline = DesignRuleChecker().check(design)
        #expect(baseline.violations.allSatisfy { $0.kind == .unrouted }, "\(describe(baseline.violations.filter { $0.kind != .unrouted }))")
        let lines = DesignRuleChecker().ratsnest(for: design)
        #expect(design.parts.count >= 50 * copies)
        #expect(lines.count >= 140 * copies)

        let routed = try await route(design)
        let stats = routed.result.statistics
        print("\(100 * copies) × 80 mm \(layers)-layer board: \(design.parts.count) parts, \(lines.count) connections; routed \(stats.routedConnections)/\(stats.connections) in \(stats.duration), \(stats.iterations) iterations, \(routed.result.tracks.count) tracks, \(stats.viaCount) vias, \(stats.trackLength) of track, grid \(stats.gridPitch)")
        let octilinear = routed.result.tracks.filter { track in
            let dx = abs(track.end.x.nanometers - track.start.x.nanometers)
            let dy = abs(track.end.y.nanometers - track.start.y.nanometers)
            return dx == 0 || dy == 0 || dx == dy
        }.count
        print("  \(octilinear * 100 / max(1, routed.result.tracks.count))% of segments at multiples of 45°")
        #expect(routed.copperViolations.isEmpty, "\(describe(routed.copperViolations))")
        #expect(routed.unroutedInReport == routed.result.unrouted.count)
        #expect(routed.result.unrouted.isEmpty, "\(routed.result.unrouted.map { design.net($0.net)!.name })")
        // Generous: debug builds are many times slower than release. Not on
        // CI, whose shared machines run this anywhere from two to over three
        // minutes, push to push.
        if ProcessInfo.processInfo.environment["CI"] == nil {
            #expect(stats.duration < .seconds(120))
        }
    }

    @Test func routesTwoLayerBoard() async throws {
        try await run(layers: 2)
    }

    @Test func routesFourLayerBoard() async throws {
        try await run(layers: 4)
    }

    /// About 120 parts and 290 connections on 200 × 80 mm.
    @Test func routesLargeBoard() async throws {
        try await run(layers: 2, copies: 2)
    }
}
