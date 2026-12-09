/// How wide copper must be for a current, and how far apart for a voltage,
/// from the IPC-2221 design standard.
public enum ConductorRules {
    /// The temperature rise tracks are sized for, in °C.
    public static let temperatureRise = 10.0

    /// Copper thickness on outer layers (1 oz/ft²) and inner layers
    /// (½ oz/ft²), as the common fabs build them unless asked otherwise.
    public static let outerCopper = Length.mm(0.035)
    public static let innerCopper = Length.mm(0.0175)

    /// Pins narrower than this are too small for a full-width track: a track
    /// may narrow near one (the branch to a pin carries only what the pin
    /// does). The autorouter narrows only there, and the guidelines allow it
    /// only there.
    public static let smallPinWidth = Length.mm(1)

    /// The narrowest track that carries `amps` continuously with a 10 °C
    /// rise, from IPC-2221's I = k · ΔT^0.44 · A^0.725 (A in mil²) with the
    /// external-layer k = 0.048. IPC-2152 found inner tracks run no hotter
    /// than outer ones on boards with planes, so the same k serves both; the
    /// inner layers' thinner copper still makes them wider.
    public static func trackWidth(forCurrent amps: Double, copper: Length) -> Length {
        guard amps > 0 else { return .zero }
        let area = pow(amps / (0.048 * pow(temperatureRise, 0.44)), 1 / 0.725)
        let thicknessMils = copper.millimeters / 0.0254
        return .mm(area / thicknessMils * 0.0254)
    }

    /// The width for `amps` on every layer of `stackup`: inner layers need
    /// more when the board has them.
    public static func trackWidth(forCurrent amps: Double, stackup: Stackup) -> Length {
        trackWidth(forCurrent: amps, copper: stackup.copperLayerCount > 2 ? innerCopper : outerCopper)
    }

    /// The least spacing between conductors `volts` apart (DC or AC peak),
    /// from IPC-2221 table 6-1, column B2: outer layers, uncoated, up to
    /// 3,050 m. Above 500 V it grows by 0.005 mm per volt.
    public static func spacing(forVoltage volts: Double) -> Length {
        if let row = spacingTable.first(where: { volts <= $0.upTo }) { return .mm(row.mm) }
        return .mm(2.5 + (volts - 500) * 0.005)
    }

    private static let spacingTable: [(upTo: Double, mm: Double)] = [
        (15, 0.1), (30, 0.1), (50, 0.6), (100, 0.6), (150, 0.6),
        (170, 1.25), (250, 1.25), (300, 1.25), (500, 2.5),
    ]
}
