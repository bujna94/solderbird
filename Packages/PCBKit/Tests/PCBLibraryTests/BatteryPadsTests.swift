import PCBLibrary
import Testing

/// A LiPo's wires soldered to the board: a real part with + and − pins,
/// which the planner and Claude find by the words people use.
struct BatteryPadsTests {
    @Test func batteryPadsAreFoundAndWireable() throws {
        for query in ["battery solder pads", "battery pads", "lipo pads", "BAT+ BAT- pads"] {
            #expect(PartLibrary.builtIn.search(query, limit: 5).first?.id == "battery-pads", "\(query)")
        }
        let part = try #require(PartLibrary.builtIn.part(id: "battery-pads"))
        let pins = try #require(part.symbol?.units.first?.pins)
        #expect(Set(pins.map(\.name)) == ["+", "-"])
        #expect(part.footprint.pads.count == 2)
    }
}
