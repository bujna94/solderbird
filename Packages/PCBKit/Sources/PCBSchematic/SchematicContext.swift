import PCBCore

/// A pad of a part, the unit nets are made of.
struct PinKey: Hashable, Comparable {
    var part: ID<Part>
    var pad: String

    static func < (lhs: PinKey, rhs: PinKey) -> Bool {
        if lhs.part != rhs.part { return lhs.part.rawValue.uuidString < rhs.part.rawValue.uuidString }
        return naturalOrder(lhs.pad, rhs.pad)
    }
}

/// Identifies one unit of a part.
struct UnitKey: Hashable {
    var part: ID<Part>
    var unit: Int
}

/// How a net is drawn: signals with wires and labels, supplies and grounds
/// with power symbols.
enum NetKind {
    case signal
    case supply
    case ground

    var isPower: Bool { self != .signal }

    var powerStyle: NetLabel.PowerStyle? {
        switch self {
        case .signal: nil
        case .supply: .supply
        case .ground: .ground
        }
    }

    init(_ net: Net) {
        let name = net.name.uppercased()
        if net.netClass == .ground || NetKind.isGroundName(name) {
            self = .ground
        } else if net.netClass == .power || NetKind.isSupplyName(name) {
            self = .supply
        } else {
            self = .signal
        }
    }

    static func isGroundName(_ name: String) -> Bool {
        name.contains("GND") || name == "VSS" || name == "0V" || name.hasPrefix("VSS")
    }

    /// Names such as +3V3, 5V, VBUS, VCC or VDD_IO.
    static func isSupplyName(_ name: String) -> Bool {
        if name.hasPrefix("+") || name.hasPrefix("-") && name.dropFirst().first?.isNumber == true { return true }
        for prefix in ["VBUS", "VCC", "VDD", "VIN", "VBAT", "VSYS", "VMOT", "VUSB", "VPP", "AVCC", "AVDD", "DVDD", "IOVDD", "PWR_IN", "V+"] where name.hasPrefix(prefix) {
            return true
        }
        // 3V3, 5V, 12V, 1V8 …
        let characters = Array(name)
        guard let first = characters.first, first.isNumber, characters.contains("V") else { return false }
        return characters.allSatisfy { $0.isNumber || $0 == "V" || $0 == "." }
    }
}

/// A connection point of a placed unit: one or more pins at the same spot
/// (stacked pins, such as a module's many GND pads, share one).
struct Terminal {
    var local: Point
    /// Points from the connection point toward the body.
    var orientation: SymbolPin.Orientation
    var pins: [SymbolPin]
    var net: ID<Net>?
    var keys: Set<PinKey>
    /// Every pin here must be left unconnected.
    var noConnect: Bool
}

/// Everything the generator looks up about the design.
struct SchematicContext {
    struct NetInfo {
        var net: Net
        /// The text labels show: the net's name, made unique.
        var name: String
        var kind: NetKind
        var pins: Set<PinKey>
    }

    let design: Design
    /// Drawable parts in reference order. Power-symbol "parts" aren't drawn.
    let parts: [Part]
    let symbols: [ID<Part>: Symbol]
    let netOfPin: [PinKey: ID<Net>]
    let nets: [ID<Net>: NetInfo]
    /// The units drawn for each part.
    let units: [ID<Part>: [Int]]
    let terminals: [UnitKey: [Terminal]]
    /// Every pad of each part that is on a net, mapped to the unit that draws it.
    let homeUnit: [PinKey: Int]

    init(design: Design) {
        self.design = design
        var symbols: [ID<Part>: Symbol] = [:]
        var parts: [Part] = []
        for part in design.parts {
            let symbol = SchematicSymbols.symbol(for: part, in: design)
            guard !symbol.isPower else { continue }
            symbols[part.id] = symbol
            parts.append(part)
        }
        parts.sort { a, b in
            if a.reference != b.reference { return naturalOrder(a.reference, b.reference) }
            return a.id.rawValue.uuidString < b.id.rawValue.uuidString
        }
        self.parts = parts
        self.symbols = symbols

        var netOfPin: [PinKey: ID<Net>] = [:]
        var nets: [ID<Net>: NetInfo] = [:]
        // Names the design gives are kept (the first net with each); a net
        // with no name, or a second one with the same, gets one nothing else
        // has: two nets under one name would read as joined.
        var givenNames = Set(design.nets.map { $0.name.trimmingCharacters(in: .whitespaces) })
        givenNames.remove("")
        var usedNames = Set<String>()
        for (index, net) in design.nets.enumerated() {
            var name = net.name.trimmingCharacters(in: .whitespaces)
            if name.isEmpty || usedNames.contains(name) {
                let base = name.isEmpty ? "N" : name + "_"
                var number = index + 1
                name = base + String(number)
                while usedNames.contains(name) || givenNames.contains(name) {
                    number += 1
                    name = base + String(number)
                }
            }
            usedNames.insert(name)
            var pins = Set<PinKey>()
            for pin in net.pins where symbols[pin.part] != nil {
                let key = PinKey(part: pin.part, pad: pin.pad)
                // A pad listed on two nets stays on the first.
                guard netOfPin[key] == nil else { continue }
                netOfPin[key] = net.id
                pins.insert(key)
            }
            nets[net.id] = NetInfo(net: net, name: name, kind: NetKind(net), pins: pins)
        }
        self.netOfPin = netOfPin
        self.nets = nets

        var units: [ID<Part>: [Int]] = [:]
        var terminals: [UnitKey: [Terminal]] = [:]
        var homeUnit: [PinKey: Int] = [:]
        for part in parts {
            guard let symbol = symbols[part.id], !symbol.units.isEmpty else { continue }
            let single = symbol.units.count == 1
            var used = symbol.units.filter { unit in
                single || unit.pins.contains { $0.unit == unit.number && netOfPin[PinKey(part: part.id, pad: $0.number)] != nil }
            }.map(\.number)
            if used.isEmpty { used = [symbol.units[0].number] }
            units[part.id] = used
            // Pins shared by every unit are connected on the first drawn one.
            let sharedHome = used[0]
            for number in used {
                guard let unit = SymbolGeometry.unit(symbol, number) else { continue }
                var list: [Terminal] = []
                var seenNumbers = Set<String>()
                for pin in unit.pins where single || pin.unit == number || (pin.unit == 0 && number == sharedHome) {
                    let key = PinKey(part: part.id, pad: pin.number)
                    // Stacked pins with the same number appear once.
                    guard seenNumbers.insert(pin.number).inserted, homeUnit[key] == nil else { continue }
                    homeUnit[key] = number
                    let net = netOfPin[key]
                    if let index = list.firstIndex(where: { $0.local == pin.position }) {
                        list[index].pins.append(pin)
                        list[index].keys.insert(key)
                        if list[index].net == nil { list[index].net = net }
                        list[index].noConnect = list[index].noConnect && pin.electricalType == .noConnect
                    } else {
                        list.append(Terminal(
                            local: pin.position,
                            orientation: pin.orientation,
                            pins: [pin],
                            net: net,
                            keys: [key],
                            noConnect: pin.electricalType == .noConnect
                        ))
                    }
                }
                terminals[UnitKey(part: part.id, unit: number)] = list
            }
        }
        self.units = units
        self.terminals = terminals
        self.homeUnit = homeUnit
    }

    func symbol(_ part: ID<Part>) -> Symbol {
        symbols[part]!
    }

    func part(_ id: ID<Part>) -> Part {
        design.part(id)!
    }

    func kind(_ net: ID<Net>) -> NetKind {
        nets[net]?.kind ?? .signal
    }

    /// Nets the part's pins are on, in the design's net order.
    func nets(of part: ID<Part>) -> [ID<Net>] {
        var seen = Set<ID<Net>>()
        var result: [ID<Net>] = []
        for terminalList in (units[part] ?? []).compactMap({ terminals[UnitKey(part: part, unit: $0)] }) {
            for terminal in terminalList {
                if let net = terminal.net, seen.insert(net).inserted {
                    result.append(net)
                }
            }
        }
        return result.sorted { netIndex($0) < netIndex($1) }
    }

    func netIndex(_ net: ID<Net>) -> Int {
        design.nets.firstIndex { $0.id == net } ?? Int.max
    }

    /// Parts with a pin on the net, in reference order.
    func parts(on net: ID<Net>) -> [ID<Part>] {
        let ids = Set(nets[net]?.pins.map(\.part) ?? [])
        return parts.map(\.id).filter(ids.contains)
    }

    /// The terminals of a single-unit part with exactly two connection points,
    /// such as a resistor, capacitor, LED or push button.
    func twoTerminals(_ part: ID<Part>) -> [Terminal]? {
        guard let units = units[part], units.count == 1, let list = terminals[UnitKey(part: part, unit: units[0])], list.count == 2 else {
            return nil
        }
        return list
    }

    func pinCount(_ part: ID<Part>) -> Int {
        Set(symbol(part).pins.map(\.number)).count
    }
}
