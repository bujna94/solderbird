import Foundation
import PCBCore
import PCBLibrary

/// Estimates a package's body, for footprints whose STEP model isn't
/// converted: the size comes from the footprint's fabrication outline (the
/// body as KiCad draws it), the height from the package family or from
/// dimensions in the footprint's name, the color from what kind of part it is.
enum PackageShape {
    static func body(for footprint: Footprint) -> GeneratedBody {
        let parts = footprint.id.split(separator: ":", maxSplits: 1).map(String.init)
        let library = parts.first ?? "", name = parts.last ?? ""
        let rect = bodyRect(footprint)
        let width = max(0.3, rect.width.millimeters), depth = max(0.3, rect.height.millimeters)
        let height = min(40, max(0.2, estimatedHeight(library: library, name: name, width: width, depth: depth)))
        return GeneratedBody(
            style: style(library: library, name: name),
            size: SIMD3(round(width * 100) / 100, round(depth * 100) / 100, round(height * 100) / 100),
            center: SIMD2(round(rect.center.x.millimeters * 100) / 100, round(rect.center.y.millimeters * 100) / 100)
        )
    }

    /// The fabrication outline's bounds on the top side; failing that, the
    /// courtyard pulled in a little; failing that, the pads.
    static func bodyRect(_ footprint: Footprint) -> Rect {
        var points: [Point] = []
        for graphic in footprint.graphics where graphic.layer == .fabrication && graphic.side == .top {
            switch graphic.shape {
            case .line(let from, let to):
                points += [from, to]
            case .arc(let center, let from, let to, _):
                let radius = from.distance(to: center)
                points += [from, to, center + Point(x: radius, y: radius), center - Point(x: radius, y: radius)]
            case .circle(let center, let radius):
                points += [center + Point(x: radius, y: radius), center - Point(x: radius, y: radius)]
            case .polygon(let corners):
                points += corners
            }
        }
        if let bounds = Rect.bounding(points), bounds.width > .zero, bounds.height > .zero {
            return bounds
        }
        if let courtyard = footprint.courtyard?.bounds, courtyard.width > .mm(1), courtyard.height > .mm(1) {
            let inset = Point(x: .mm(0.25), y: .mm(0.25))
            return Rect(courtyard.min + inset, courtyard.max - inset)
        }
        return footprint.outline.bounds
    }

    static func style(library: String, name: String) -> GeneratedBody.Style {
        func lib(_ prefixes: String...) -> Bool { prefixes.contains { library.hasPrefix($0) } }
        func named(_ prefixes: String...) -> Bool { prefixes.contains { name.hasPrefix($0) } }
        if lib("Capacitor_SMD") { return named("CP_Elec") ? .electrolytic : .ceramic }
        if lib("Capacitor_THT") { return named("CP_") ? .electrolytic : named("C_Rect") ? .blue : .ceramic }
        if lib("Capacitor_Tantalum") { return .ceramic }
        if lib("Resistor_THT") { return .ceramic }
        if lib("Inductor") { return .inductor }
        if lib("LED") { return .white }
        if lib("Crystal", "Oscillator") { return .metal }
        if lib("Connector_JST", "Connector_Molex", "Connector_Stocko", "Connector_Wago") { return .natural }
        if lib("TerminalBlock", "Connector_Phoenix") { return .green }
        if lib("Connector_USB", "Connector_Card", "Connector_Coaxial", "Connector_Dsub", "Connector_RJ", "Connector_Video", "Connector_SATA") { return .metal }
        if lib("Relay", "Potentiometer") { return .blue }
        if lib("RF_Module", "Module", "Converter_DCDC") { return .module }
        if GeneratedBody.Style.isPushButton(footprintID: "\(library):\(name)") { return .button }
        if lib("Connector", "Button_Switch") { return .black }
        return .ic
    }

    /// Height in millimeters above the board.
    static func estimatedHeight(library: String, name: String, width: Double, depth: Double) -> Double {
        func number(_ pattern: String) -> Double? {
            guard let range = name.range(of: pattern, options: .regularExpression) else { return nil }
            let match = String(name[range])
            guard let inner = match.range(of: #"\d+(\.\d+)?"#, options: .regularExpression) else { return nil }
            return Double(match[inner])
        }
        func lib(_ prefixes: String...) -> Bool { prefixes.contains { library.hasPrefix($0) } }
        func named(_ prefixes: String...) -> Bool { prefixes.contains { name.hasPrefix($0) } }
        func has(_ fragments: String...) -> Bool { fragments.contains { name.contains($0) } }

        // Dimensions written in the name win.
        if let height = number(#"(^|_)H\d+(\.\d+)?mm"#) { return height }
        if named("CP_Elec_"), let height = number(#"x\d+(\.\d+)?"#) { return height }
        if named("CP_Radial_", "C_Radial_"), let diameter = number(#"_D\d+(\.\d+)?mm"#) { return diameter * 1.6 }
        if named("C_Disc_"), let diameter = number(#"_D\d+(\.\d+)?mm"#) { return diameter + 1 }
        if lib("Resistor_THT", "Diode_THT", "Inductor_THT"), let diameter = number(#"_D\d+(\.\d+)?mm"#) {
            if has("Vertical"), let length = number(#"_L\d+(\.\d+)?mm"#) { return length + 1 }
            return diameter
        }

        // Chip parts by their imperial size code.
        if let code = number(#"_(0201|0402|0603|0805|1206|1210|1812|2010|2512)_"#) {
            switch Int(code) {
            case 201: return 0.3
            case 402: return 0.5
            case 603: return 0.8
            case 805: return 1.0
            case 1206: return 1.1
            default: return 1.6
            }
        }

        switch true {
        case lib("Package_DFN_QFN", "Package_SON"): return 0.9
        case lib("Package_CSP"): return 0.6
        case lib("Package_BGA"): return 1.4
        case lib("Package_LGA"): return 1.0
        case lib("Package_LCC"): return 4.0
        case lib("Package_QFP"): return named("LQFP") ? 1.6 : named("TQFP", "VQFP") ? 1.2 : 3.0
        case lib("Package_DIP"): return 5.0
        case lib("Package_SIP"): return 10
        case lib("Package_SO"):
            return named("SOIC", "SO-", "SOP-", "SOJ", "Diodes_SO", "HSOP", "PowerPAD_SO", "Texas_HSOP") ? 1.75 : 1.2
        case lib("Package_TO_SOT_SMD"):
            if named("SOT-89") { return 1.6 }
            if named("SOT-223") { return 1.8 }
            if named("TO-252", "DPAK") { return 2.4 }
            if named("TO-263", "D2PAK", "TO-268", "D3PAK") { return 4.6 }
            if named("SOT-", "SC-", "TSOT") { return 1.1 }
            return 1.2
        case lib("Package_TO_SOT_THT"):
            let horizontal = has("Horizontal")
            if named("TO-92") { return 5.2 }
            if named("TO-220", "TO-262", "TO-251", "TO-126", "TO-202") { return horizontal ? 4.6 : 16 }
            if named("TO-247", "TO-264", "TO-3P", "TO-218") { return horizontal ? 5.3 : 21 }
            if named("TO-3") { return 9 }
            return horizontal ? 5 : 8
        case lib("Diode_SMD"):
            if has("SOD-923") { return 0.4 }
            if has("SOD-523", "SOD-882") { return 0.7 }
            if has("SOD-323", "SOD-123F") { return 1.0 }
            if has("SOD-123") { return 1.2 }
            if has("SMA", "SMB", "SMC") { return 2.3 }
            if has("MELF") { return named("D_MiniMELF", "D_MicroMELF") ? 1.6 : 2.5 }
            return 1.2
        case lib("Diode_THT"): return 3
        case lib("LED_THT"):
            if let diameter = number(#"_D\d+(\.\d+)?mm"#) { return diameter * 1.7 }
            return 6
        case lib("LED_SMD"): return has("PLCC", "WS2812", "SK6812", "5050") ? 1.6 : 1.0
        case lib("Crystal"): return has("HC49", "HC-49") ? (has("4H", "SMD") ? 4 : 13.5) : named("Crystal_SMD") ? 0.9 : 4
        case lib("Oscillator"): return 1.5
        case lib("Connector_PinHeader", "Connector_PinSocket"):
            let pitch = number(#"_P\d+(\.\d+)?mm"#) ?? 2.54
            if has("Horizontal") { return pitch + 0.5 }
            return lib("Connector_PinSocket") ? pitch * 3.4 : pitch * 3.4
        case lib("Connector_JST"):
            if has("_SH_", "_GH_") { return has("Horizontal") ? 2.9 : 4.25 }
            if has("_ZH_") { return 4.5 }
            if has("_PH_") { return has("Horizontal") ? 4.8 : 6.0 }
            if has("_XH_") { return has("Horizontal") ? 5.8 : 7.0 }
            if has("_VH_") { return 13 }
            return 6
        case lib("Connector_Molex"):
            if has("PicoBlade") { return 3.5 }
            if has("Micro-Fit") { return 9.5 }
            if has("Mini-Fit") { return 10 }
            return 6
        case lib("Connector_IDC"): return 9
        case lib("Connector_FFC-FPC"): return 2
        case lib("Connector_Hirose_DF40", "Connector_Samtec_LTMM"): return 1.5
        case lib("Connector_USB"): return has("USB_C") ? 3.3 : has("Micro") ? 3 : has("USB_A") ? 7 : 4
        case lib("Connector_Card"): return 2
        case lib("TerminalBlock", "Connector_Phoenix"): return 10
        case lib("Connector"): return 6
        case lib("Button_Switch_SMD"): return 2.5
        case lib("Button_Switch_THT"): return 5
        case lib("Relay"): return 15
        case lib("Transformer"): return 15
        case lib("Converter_DCDC"): return 10
        case lib("Converter_ACDC"): return 18
        case lib("Buzzer_Beeper"): return 9
        case lib("Battery"): return 6
        case lib("Potentiometer_THT"): return 10
        case lib("Potentiometer_SMD"): return 3
        case lib("Varistor"): return 10
        case lib("Fuse"): return has("Holder", "Fuseholder") ? 10 : 1.5
        case lib("Inductor_SMD"): return min(width, depth) < 4 ? 2 : 4
        case lib("Inductor_THT"): return 10
        case lib("RF_Module"): return 3
        case lib("Module"): return 4
        case lib("Display"): return 8
        case lib("OptoDevice"): return 4
        case lib("Sensor"): return 2
        default: return 2
        }
    }
}
