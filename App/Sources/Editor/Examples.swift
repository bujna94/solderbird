import PCBAI
import PCBCore
import PCBLibrary

/// Ready-made boards for File › New from Example, laid out the same way a
/// Describe run would, so the app can be explored without an API key.
enum Examples {
    struct Example: Identifiable {
        let id: String
        let title: String
        let description: String
        let plan: DesignPlan
    }

    static let all: [Example] = [cm5, esp32]

    static let cm5 = Example(
        id: "cm5-motor",
        title: "CM5 Motor Controller",
        description: "Board 200×100 mm, 4 mounting holes 3 mm, 10 mm from the edges in the corners. In the middle a Raspberry Pi CM5. 2× TMC2208 modules connected to GPIO, connectors for 2 NEMA 17 motors, battery management for 4S 18650, RGB LED, USB-C charging port.",
        plan: DesignPlan(
            summary: "A 200 × 100 mm carrier for a Raspberry Pi CM5 driving two stepper motors.",
            board: .init(width: .mm(200), height: .mm(100), cornerRadius: .mm(1), copperLayers: 4, holeCount: 4, holeDiameter: .mm(3.2), holeInset: .mm(10)),
            parts: [
                .init(libraryID: "rpi-cm5", label: "Raspberry Pi CM5", placement: .center),
                .init(libraryID: "stepstick", quantity: 2, label: "TMC2208 driver", placement: .left),
                .init(libraryID: "jst-xh-4", quantity: 2, label: "NEMA 17 connector", placement: .left, atEdge: true),
                .init(libraryID: "usb-c-16p", label: "USB-C charging", placement: .bottom, atEdge: true),
                .init(libraryID: "xt30", label: "4S battery", placement: .right, atEdge: true),
                .init(libraryID: "led-ws2812b", label: "RGB LED", placement: .topRight),
            ],
            missingParts: [
                .init(name: "4S BMS", purpose: "Cell protection and balancing", size: .mm(25, 20), height: .mm(3), placement: .right),
            ],
            decisions: [
                Decision(id: "layers", question: "How many copper layers?", options: [
                    .init(id: "4", title: "4 layers", detail: "Dense CM5 connectors, solid ground and power planes."),
                    .init(id: "2", title: "2 layers", detail: "Cheaper, but CM5 fan-out gets much harder."),
                ], recommended: "4"),
                Decision(id: "battery", question: "Where should the 4S battery go?", options: [
                    .init(id: "external", title: "External pack via XT30", detail: "Keeps the board compact."),
                    .init(id: "onboard", title: "4× 18650 holders on the board", detail: "Uses about 85 × 80 mm of the board."),
                ], recommended: "external"),
            ]
        )
    )

    static let esp32 = Example(
        id: "esp32-sensor",
        title: "ESP32 Sensor Node",
        description: "A small board, about 60 × 40 mm, with an ESP32-C3 module, USB-C for power and programming, a 3.3 V regulator, a BME280 temperature and humidity sensor, a status LED, BOOT and RESET buttons, and a 4-pin header for I²C.",
        plan: DesignPlan(
            summary: "A 60 × 40 mm Wi-Fi sensor node.",
            board: .init(width: .mm(60), height: .mm(40), cornerRadius: .mm(2), copperLayers: 2, holeCount: 4, holeDiameter: .mm(2.7), holeInset: .mm(3)),
            parts: [
                .init(libraryID: "esp32-c3-wroom-02", label: "ESP32-C3", placement: .top, atEdge: true),
                .init(libraryID: "usb-c-16p", label: "USB-C", placement: .bottom, atEdge: true),
                .init(libraryID: "ap2112k-3.3", label: "3.3 V regulator", placement: .bottomLeft),
                .init(libraryID: "bme280", label: "BME280", placement: .topRight),
                .init(libraryID: "header-1x04", label: "I²C header", placement: .right, atEdge: true),
                .init(libraryID: "sw-tl3342", quantity: 2, label: "BOOT and RESET", placement: .left),
                .init(libraryID: "led-0603", label: "Status LED", placement: .topLeft),
            ]
        )
    )

    /// A new document with the example's board and parts.
    static func document(_ example: Example, library: PartLibrary = .builtIn) -> PCBDocument {
        var design = Design()
        try? example.plan.edit(library: library, description: example.description).apply(to: &design)
        return PCBDocument(design: design)
    }
}
