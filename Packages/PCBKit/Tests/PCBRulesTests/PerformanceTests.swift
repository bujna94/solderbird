import Foundation
import PCBCore
import Testing
@testable import PCBRules

struct PerformanceTests {
    /// 1,000 two-pad chips (2,000 pads) in rows, each chip joined to the next
    /// by a track of 5 segments, plus loose tracks: just over 5,000 segments.
    static func largeDesign() -> Design {
        let footprint = Footprint(
            id: "Test:Chip",
            pads: [
                Pad(number: "1", kind: .smd, shape: .rectangle, position: .mm(-0.75, 0), size: .mm(0.5, 1)),
                Pad(number: "2", kind: .smd, shape: .roundedRectangle(ratio: 0.25), position: .mm(0.75, 0), size: .mm(0.5, 1)),
            ]
        )
        var design = Design(board: .rectangular(width: .mm(210), height: .mm(140)), footprints: [footprint.id: footprint])
        let columns = 40
        let rows = 25
        for row in 0..<rows {
            var previous: Part?
            for column in 0..<columns {
                let position = Point.mm(5 + Double(column) * 5, 5 + Double(row) * 5)
                let part = Part(
                    reference: "R\(design.parts.count + 1)",
                    library: LibraryReference(footprint: footprint.id),
                    placement: Placement(position: position)
                )
                design.parts.append(part)
                if let previous {
                    let net = Net(name: "N\(design.nets.count)", pins: [
                        PinReference(part: previous.id, pad: "2"),
                        PinReference(part: part.id, pad: "1"),
                    ])
                    design.nets.append(net)
                    let start = previous.placement.position + .mm(0.75, 0)
                    for segment in 0..<5 {
                        let from = start + .mm(0.7 * Double(segment), 0)
                        design.tracks.append(Track(net: net.id, layer: .top, start: from, end: from + .mm(0.7, 0), width: .mm(0.25)))
                    }
                }
                previous = part
            }
        }
        for index in 0..<125 {
            let start = Point.mm(5 + Double(index % 25) * 8, 130 + Double(index / 25) * 1.5)
            design.tracks.append(Track(net: nil, layer: .bottom(of: .twoLayer), start: start, end: start + .mm(6, 0), width: .mm(0.2)))
        }
        return design
    }

    @Test func largeBoardChecksQuickly() {
        let design = Self.largeDesign()
        #expect(design.parts.count * 2 == 2_000)
        #expect(design.tracks.count >= 5_000)

        let clock = ContinuousClock()
        var report = DRCReport(violations: [])
        let elapsed = clock.measure {
            report = DesignRuleChecker(profile: .jlcpcb2Layer).check(design)
        }
        #expect(report.isClean, "\(report.counts)")
        // Well under a second in release; debug builds and loaded CI machines
        // are several times slower, so the bound here is generous.
        #expect(elapsed < .seconds(10), "DRC took \(elapsed)")
        print("DRC of \(design.parts.count * 2) pads and \(design.tracks.count) tracks took \(elapsed)")
    }

    @Test func breakingOneTrackShowsInTheRatsnest() {
        var design = Self.largeDesign()
        let removed = design.tracks.remove(at: 2)
        let lines = DesignRuleChecker().ratsnest(for: design)
        #expect(lines.count == 1)
        #expect(lines.first?.net == removed.net)
    }
}
