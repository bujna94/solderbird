import PCBCore

/// The drawing unit of a DXF file, as stored in the `$INSUNITS` header
/// variable. The raw value is the `$INSUNITS` code.
///
/// Codes for astronomical units (gigameters, light years, …) are left out:
/// nobody draws a circuit board in them, and a file that claims to is more
/// likely broken than right.
public enum DXFUnit: Int, Hashable, Sendable, CaseIterable {
    /// No unit given. Most tools that write unitless files mean millimeters.
    case unitless = 0
    case inches = 1
    case feet = 2
    case miles = 3
    case millimeters = 4
    case centimeters = 5
    case meters = 6
    case kilometers = 7
    case microinches = 8
    case mils = 9
    case yards = 10
    case angstroms = 11
    case nanometers = 12
    case micrometers = 13
    case decimeters = 14
    case decameters = 15
    case hectometers = 16
    case usSurveyFeet = 21
    case usSurveyInches = 22

    /// How many millimeters one drawing unit is, or nil for `.unitless`.
    public var millimetersPerUnit: Double? {
        switch self {
        case .unitless: nil
        case .inches: 25.4
        case .feet: 304.8
        case .miles: 1_609_344
        case .millimeters: 1
        case .centimeters: 10
        case .meters: 1_000
        case .kilometers: 1_000_000
        case .microinches: 25.4e-6
        case .mils: 0.0254
        case .yards: 914.4
        case .angstroms: 1e-7
        case .nanometers: 1e-6
        case .micrometers: 1e-3
        case .decimeters: 100
        case .decameters: 10_000
        case .hectometers: 100_000
        // The US survey foot is defined as 1200/3937 m.
        case .usSurveyFeet: 1_200_000.0 / 3937
        case .usSurveyInches: 100_000.0 / 3937
        }
    }

    /// A lowercase name for messages, e.g. "inches".
    public var name: String {
        switch self {
        case .unitless: "unitless"
        case .inches: "inches"
        case .feet: "feet"
        case .miles: "miles"
        case .millimeters: "millimeters"
        case .centimeters: "centimeters"
        case .meters: "meters"
        case .kilometers: "kilometers"
        case .microinches: "microinches"
        case .mils: "mils"
        case .yards: "yards"
        case .angstroms: "ångströms"
        case .nanometers: "nanometers"
        case .micrometers: "micrometers"
        case .decimeters: "decimeters"
        case .decameters: "decameters"
        case .hectometers: "hectometers"
        case .usSurveyFeet: "US survey feet"
        case .usSurveyInches: "US survey inches"
        }
    }
}
