import Foundation
import PCBCore
@testable import PCBRules
import Testing

/// The board check gives exactly what it gave before it was made faster: on
/// every example board, as is and after edits (parts moved, rotated and
/// flipped, copper taken away, pours changed), every problem, airwire, fill,
/// piece of dead copper and placement issue matches what was recorded in
/// `Tests/AnalysisGolden` with the original check.
///
/// To record again after a change that's meant to change results, run with
/// `RECORD_ANALYSIS_GOLDEN=1`.
struct AnalysisEqualityTests {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let golden = root.appendingPathComponent("Tests/AnalysisGolden")
    static let examples = root.appendingPathComponent("Tests/Examples")

    static let exampleNames = [
        "can-sensor-node", "lipo-charger", "printer-mainboard", "robot-controller",
        "rs485-relay-board", "usb-hub", "weather-sensor",
    ]

    static func example(_ name: String) throws -> Design {
        try JSONDecoder().decode(Design.self, from: Data(contentsOf: examples.appendingPathComponent("\(name).design.json")))
    }

    /// The edits each example is also checked after. Deterministic, so the
    /// recorded results stay valid.
    static let variants: [(name: String, edit: @Sendable (inout Design) -> Void)] = [
        ("as-is", { _ in }),
        ("moved", { design in
            // A few parts nudged: broken connections, dead copper, maybe
            // clearance problems and shorts.
            for (step, index) in stride(from: 3, to: design.parts.count, by: max(1, design.parts.count / 5)).enumerated() {
                design.parts[index].placement.position = design.parts[index].placement.position
                    + .mm(step.isMultiple(of: 2) ? 1.37 : -2.11, step.isMultiple(of: 3) ? -0.83 : 0.59)
            }
        }),
        ("rotated-flipped", { design in
            for index in stride(from: 1, to: design.parts.count, by: 7) {
                design.parts[index].placement.rotation = design.parts[index].placement.rotation + .degrees(90)
            }
            for index in stride(from: 5, to: design.parts.count, by: 11) {
                design.parts[index].placement.side = design.parts[index].placement.side == .top ? .bottom : .top
            }
        }),
        ("piled", { design in
            // Parts dropped on top of each other: shorts everywhere.
            guard design.parts.count > 4 else { return }
            for index in 1..<4 {
                design.parts[index].placement.position = design.parts[0].placement.position + .mm(Double(index) * 0.4, 0)
            }
        }),
        ("copper-removed", { design in
            design.tracks = design.tracks.enumerated().filter { !$0.offset.isMultiple(of: 9) }.map(\.element)
            design.vias = design.vias.enumerated().filter { !$0.offset.isMultiple(of: 4) }.map(\.element)
        }),
        ("pours-solid", { design in
            for index in design.zones.indices {
                design.zones[index].padConnection = .solid
                design.zones[index].minWidth = .mm(0.5)
            }
        }),
        ("pours-other-net", { design in
            for index in design.zones.indices {
                design.zones[index].padConnection = index.isMultiple(of: 2) ? .none : .thermalRelief
                design.zones[index].removeIslands = !design.zones[index].removeIslands
                if design.nets.count > 2 { design.zones[index].net = design.nets[(index + 1) % design.nets.count].id }
            }
        }),
        ("voltages", { design in
            // Higher voltages need wider gaps (IPC-2221).
            for index in stride(from: 0, to: design.nets.count, by: 3) {
                design.nets[index].voltage = Double(index % 5) * 12
            }
        }),
    ]

    /// Designs built in code, beside the examples.
    static func builtDesigns() -> [(name: String, design: Design)] {
        var withPour = PerformanceTests.largeDesign()
        withPour.zones.append(Zone(
            net: withPour.nets[3].id,
            layer: .bottom(of: withPour.board.stackup),
            outline: withPour.board.outline.contour
        ))
        var test = TestDesign()
        let a = test.place(at: .mm(10, 10))
        let b = test.place(TestDesign.throughHole, at: .mm(20, 10))
        let c = test.place(at: .mm(10.9, 10.2))
        let gnd = test.net("GND", a, b)
        _ = test.net("SIG", c)
        test.track(gnd, from: .mm(10, 10), to: .mm(15, 12))
        test.via(gnd, at: .mm(15, 12))
        test.track(gnd, from: .mm(15, 12), to: .mm(20, 10), layer: .bottom(of: test.design.board.stackup))
        test.track(nil, from: .mm(2, 2), to: .mm(48, 2), width: .mm(0.1))
        test.design.board.holes.append(MountingHole(position: .mm(25, 20), diameter: .mm(3.2), plated: true))
        test.design.zones.append(Zone(net: gnd, layer: .top, outline: test.design.board.outline.contour))
        return [("large", PerformanceTests.largeDesign()), ("large-with-pour", withPour), ("small", test.design)]
    }

    static func cases() throws -> [(name: String, design: Design)] {
        var result: [(String, Design)] = []
        for name in exampleNames {
            let design = try example(name)
            for variant in variants {
                var edited = design
                variant.edit(&edited)
                result.append(("\(name).\(variant.name)", edited))
            }
        }
        return result + builtDesigns()
    }

    @Test func checkMatchesTheRecordedOne() throws {
        let record = ProcessInfo.processInfo.environment["RECORD_ANALYSIS_GOLDEN"] != nil
        try FileManager.default.createDirectory(at: Self.golden, withIntermediateDirectories: true)
        var mismatches: [String] = []
        for (name, design) in try Self.cases() {
            let text = Self.describe(DesignAnalysis(design: design, revision: 0, knowledge: [:]), of: design)
            let file = Self.golden.appendingPathComponent("\(name).txt")
            if record {
                try text.write(to: file, atomically: true, encoding: .utf8)
                continue
            }
            let expected = try String(contentsOf: file, encoding: .utf8)
            if text != expected {
                let actual = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).actual.txt")
                try? text.write(to: actual, atomically: true, encoding: .utf8)
                mismatches.append("\(name) (got \(actual.path))")
            }
        }
        #expect(mismatches.isEmpty, "Differs from the recorded check: \(mismatches.joined(separator: ", "))")
    }

    /// The quick check the editor shows first after an edit finds what the
    /// whole check finds, and the whole check given it finds the same as
    /// without.
    @Test func quickCheckMatchesTheWholeOne() throws {
        var previous: DesignAnalysis.Connections?
        for (name, design) in try Self.cases() {
            let quick = DesignAnalysis.Connections(design: design)
            let whole = DesignAnalysis(design: design, revision: 0, knowledge: [:])
            // Filled again from the check of the case before (the same board
            // before an edit, or another board): the same as afresh.
            let again = DesignAnalysis.Connections(design: design, previous: previous)
            #expect(again.fills == quick.fills, "\(name)")
            #expect(again.ratsnest == quick.ratsnest, "\(name)")
            // And from itself, with nothing changed.
            #expect(DesignAnalysis.Connections(design: design, previous: quick).fills == quick.fills, "\(name)")
            previous = quick
            #expect(quick.ratsnest == whole.ratsnest, "\(name)")
            #expect(quick.deadCopper == whole.deadCopper, "\(name)")
            #expect(quick.fills == whole.fills, "\(name)")
            let moved = Set(design.parts.prefix(6).map(\.id))
            #expect(quick.brokenConnections(in: design, moved: moved) == whole.brokenConnections(in: design, moved: moved), "\(name)")
            let given = DesignAnalysis(design: design, revision: 0, knowledge: [:], connections: quick)
            #expect(Self.describe(given, of: design) == Self.describe(whole, of: design), "\(name)")
        }
    }

    // MARK: Describing

    /// Everything the analysis found, as text that only depends on the
    /// design: IDs as indices and references, sets in order, fills as a
    /// digest of every coordinate.
    static func describe(_ analysis: DesignAnalysis, of design: Design) -> String {
        let partIndex = Dictionary(design.parts.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        let netIndex = Dictionary(design.nets.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        let trackIndex = Dictionary(design.tracks.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        let viaIndex = Dictionary(design.vias.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        let holeIndex = Dictionary(design.board.holes.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        func part(_ id: ID<Part>) -> String { partIndex[id].map { "\(design.parts[$0].reference)#\($0)" } ?? "?" }
        func net(_ id: ID<Net>) -> String { netIndex[id].map { "\(design.nets[$0].name)#\($0)" } ?? "?" }
        func pin(_ pin: PinReference) -> String { "\(part(pin.part)).\(pin.pad)" }
        func point(_ point: Point) -> String { "(\(point.x.nanometers),\(point.y.nanometers))" }
        func list<T>(_ items: [T], _ name: (T) -> String) -> String { "[" + items.map(name).joined(separator: " ") + "]" }

        var lines: [String] = []
        lines.append("revision \(analysis.revision) unrouted \(analysis.unroutedCount)")
        lines.append("problems \(analysis.problems.count)")
        for problem in analysis.problems {
            lines.append("  \(problem.id) \(problem.severity) \(problem.message) parts \(list(problem.parts.map(part).sorted(), { $0 })) at \(problem.location.map(point) ?? "-")")
        }
        lines.append("problemParts \(list(analysis.problemParts.map(part).sorted(), { $0 }))")
        lines.append("drc \(analysis.drc.violations.count)")
        for v in analysis.drc.violations {
            var line = "  \(v.kind) \(v.message) at \(point(v.location))"
            line += " parts \(list(v.parts, part)) pins \(list(v.pins, pin))"
            line += " tracks \(list(v.tracks.map { trackIndex[$0] ?? -1 }, String.init)) vias \(list(v.vias.map { viaIndex[$0] ?? -1 }, String.init))"
            line += " holes \(list(v.holes.map { holeIndex[$0] ?? -1 }, String.init)) nets \(list(v.nets, net))"
            line += " layer \(v.layer.map { String($0.index) } ?? "-") measured \(v.measured.map { String($0.nanometers) } ?? "-")"
            line += " required \(v.required.map { String($0.nanometers) } ?? "-") missing \(v.missingConnections.map(String.init) ?? "-")"
            lines.append(line)
        }
        lines.append("ratsnest \(analysis.ratsnest.count)")
        for r in analysis.ratsnest {
            lines.append("  \(net(r.net)) \(pin(r.from)) \(pin(r.to)) \(point(r.start)) \(point(r.end))")
        }
        lines.append("deadCopper tracks \(list(analysis.deadCopper.tracks.map { trackIndex[$0] ?? -1 }.sorted(), String.init))")
        lines.append("deadCopper vias \(list(analysis.deadCopper.vias.map { viaIndex[$0] ?? -1 }.sorted(), String.init))")
        lines.append("deadCopper nets \(list(analysis.deadCopper.nets.map(net).sorted(), { $0 }))")
        lines.append("placement \(analysis.placementIssues.count)")
        for issue in analysis.placementIssues {
            lines.append("  \(issue.message(in: design)) \(list(issue.parts, part))")
        }
        let moved = Set(design.parts.prefix(6).map(\.id))
        let broken = analysis.brokenConnections(in: design, moved: moved)
        lines.append("broken nets \(list(broken.nets.map(net).sorted(), { $0 })) connections \(broken.connections) parts \(list(broken.parts.map(part).sorted(), { $0 }))")
        lines.append("fills \(analysis.fills.count)")
        for (index, zone) in design.zones.enumerated() {
            guard let fill = analysis.fills[zone.id] else {
                lines.append("  zone \(index) none")
                continue
            }
            var digest = Digest()
            var points = 0
            for polygon in fill.polygons {
                digest.add(Int64(polygon.holes.count))
                for ring in [polygon.outer] + polygon.holes {
                    digest.add(Int64(ring.count))
                    points += ring.count
                    for p in ring {
                        digest.add(p.x.nanometers)
                        digest.add(p.y.nanometers)
                    }
                }
            }
            lines.append("  zone \(index) polygons \(fill.polygons.count) points \(points) digest \(String(digest.value, radix: 16))")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// FNV-1a, 64 bits: the same on every run, unlike `Hasher`.
    struct Digest {
        var value: UInt64 = 0xcbf2_9ce4_8422_2325

        mutating func add(_ number: Int64) {
            var bits = UInt64(bitPattern: number)
            for _ in 0..<8 {
                value = (value ^ (bits & 0xff)) &* 0x100_0000_01b3
                bits >>= 8
            }
        }
    }
}
