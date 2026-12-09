import Foundation
import PCBCore
@testable import PCBRules
import Testing

@Suite struct BringUpPlanTests {
    @Test func readsComponentValues() {
        #expect(Values.ohms("4k7") == 4_700)
        #expect(Values.ohms("10k") == 10_000)
        #expect(Values.ohms("4.7 kΩ") == 4_700)
        #expect(Values.ohms("100R") == 100)
        #expect(Values.ohms("1M") == 1_000_000)
        #expect(Values.ohms("5.1k 1%") == 5_100)
        #expect(Values.ohms("DNP") == nil)
        #expect(abs((Values.farads("100nF") ?? 0) - 100e-9) < 1e-15)
        #expect(abs((Values.farads("4u7") ?? 0) - 4.7e-6) < 1e-12)
        #expect(abs((Values.farads("10µF 25V") ?? 0) - 10e-6) < 1e-12)
        #expect(abs((Values.farads("22pF") ?? 0) - 22e-12) < 1e-18)
        #expect(Values.farads("100") == nil)
    }

    @Test func showsValuesAsAMeterDoes() {
        #expect(Values.ohmsDisplay(4_700) == ("4.70", "kΩ"))
        #expect(Values.ohmsDisplay(100) == ("100", "Ω"))
        #expect(Values.ohmsDisplay(1_500_000) == ("1.50", "MΩ"))
        #expect(Values.faradsDisplay(23.5e-6) == ("23.5", "µF"))
        #expect(Values.faradsDisplay(200e-9) == ("200", "nF"))
        #expect(Values.code(4_700) == "472")
        #expect(Values.code(4.7) == "4R7")
    }

    @Test func readsAnInfraredLEDAsItsOwnKind() {
        let infrared = Values.diodeKind(reference: "D3", value: "Infrared LED 940nm", mpn: nil, footprint: "LED_0805")
        #expect(infrared.max < 1.6)
        let red = Values.diodeKind(reference: "D4", value: "Red LED", mpn: nil, footprint: "LED_0805")
        #expect(red.min >= 1.5)
    }

    @Test func refusesAnUnfinishedBoard() {
        let plan = BringUpPlan.make(for: Design(board: .rectangular(width: .mm(50), height: .mm(40))), blocked: "Route it first.")
        #expect(!plan.ready)
        #expect(plan.steps.isEmpty)
    }

    /// A real board: the USB hub example.
    @Test func plansARealBoard() throws {
        let url = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../Examples/usb-hub.design.json").standardized
        let design = try JSONDecoder().decode(Design.self, from: Data(contentsOf: url))
        let plan = BringUpPlan.make(for: design)
        #expect(plan.ready)
        let sections = Set(plan.steps.map(\.section))
        #expect(sections.isSuperset(of: ["look", "shorts", "connections", "parts"]))
        // Every short check is a supply against ground, not beeping.
        let shorts = plan.steps.filter { $0.id.hasPrefix("short:") }
        #expect(!shorts.isEmpty)
        for step in shorts {
            #expect(step.mode == "continuity" && step.expect.beep == false)
            #expect(step.red != nil && step.black != nil && step.red?.net != step.black?.net)
        }
        // Continuity across a net: both probes on that net, on different parts.
        for step in plan.steps where step.id.hasPrefix("connect:") {
            #expect(step.red?.net == step.black?.net && step.red?.part != step.black?.part)
        }
        // Probes go on parts that are easy to reach, not on chips.
        for step in plan.steps {
            for probe in [step.red, step.black].compactMap({ $0 }) {
                #expect(!probe.part.hasPrefix("U"), "\(step.id): \(probe.label)")
            }
        }
        if ProcessInfo.processInfo.environment["BRINGUP_PRINT"] != nil {
            for step in plan.steps {
                print("[\(step.section)] \(step.title) | \(step.mode) | red \(step.red?.label ?? "-") @\(step.red.map { "\($0.x),\($0.y) \($0.side)" } ?? "") | black \(step.black?.label ?? "-") | expect \(step.expect.display) \(step.expect.unit ?? "") beep \(step.expect.beep.map(String.init) ?? "-")")
            }
        }
        // Both probes from the same side of the board.
        for step in plan.steps where step.red != nil && step.black != nil {
            #expect(step.red?.side == step.black?.side, "\(step.id)")
        }
        // Step ids are unique (answers are kept by them).
        #expect(Set(plan.steps.map(\.id)).count == plan.steps.count)
    }
}
