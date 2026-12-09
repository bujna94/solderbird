import PCBCore
import PCBLibrary
import Testing
@testable import PCBRoute

/// A net carrying current reaches pins too fine-pitched for its width.
struct FinePitchCurrentTests {
    /// A USB-C receptacle's ground pins are 0.6 mm wide at 0.8 mm pitch. A
    /// ground carrying 1.5 A or more needs tracks at least that wide, which
    /// can't leave the pin beside its neighbor: the track narrows to the pin
    /// there (the AI's PD trigger and LiPo charger boards were left with
    /// their USB-C grounds unjoined).
    @Test(arguments: [1.0, 1.5, 2.0, 3.0]) func groundReachesUSBCPins(amps: Double) async throws {
        var board = TestBoard(width: 34, height: 22)
        let receptacle = try #require(PartLibrary.builtIn.parts.first { $0.footprint.id == "Connector_USB:USB_C_Receptacle_GCT_USB4105-xx-A_16P_TopMnt_Horizontal" })
        let usb = board.place(receptacle.id, at: 4.23, 11, rotation: 270)
        let cap = board.place("c-0603", at: 15, 11)
        let ground = board.net("GND", .ground, (usb, "A1"), (usb, "B12"), (usb, "A12"), (usb, "B1"), (usb, "SH"), (cap, "2"))
        let vbus = board.net("VBUS", .power, (usb, "A4"), (usb, "A9"), (usb, "B4"), (usb, "B9"), (cap, "1"))
        for net in [ground, vbus] {
            let index = try #require(board.design.nets.firstIndex { $0.id == net })
            board.design.nets[index].current = amps
        }
        board.design.zones.append(Zone(net: ground, layer: CopperLayer(index: 1), outline: .rectangle(Rect(.zero, .mm(34, 22)))))

        let routed = try await route(board.design)
        #expect(routed.result.unrouted.isEmpty, "unrouted: \(routed.result.unrouted)")
        #expect(routed.copperViolations.isEmpty, "\(describe(routed.copperViolations))")
    }
}
