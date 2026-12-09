import PCBCore

/// A functional block before layout: one or more main parts (ICs, modules,
/// connectors) and the support parts that serve them.
struct BlockPlan {
    struct Cluster {
        var main: ID<Part>
        var supports: [ID<Part>]
    }

    /// The kind of block, e.g. "MCU".
    var name: String
    var title: String
    var category: Block.Category
    var clusters: [Cluster]

    var parts: [ID<Part>] {
        clusters.flatMap { [$0.main] + $0.supports }
    }
}

/// Splits a design into functional blocks, the way an engineer would draw it:
/// each IC with its decoupling capacitors, pull-ups and other helpers.
enum Grouping {
    /// Reference prefixes of parts that usually support an IC rather than
    /// being the point of a block.
    static let supportPrefixes: Set<String> = ["R", "C", "L", "D", "FB", "SW", "Y", "Q", "F", "TP", "JP", "LED", "RV", "BZ"]
    static let mainPrefixes: Set<String> = ["U", "J", "P", "CN", "BT", "K", "M", "A", "IC", "MOD", "X"]

    static func prefix(of part: Part) -> String {
        String(part.reference.prefix { $0.isLetter }).uppercased()
    }

    static func isSupport(_ part: Part, context: SchematicContext) -> Bool {
        let prefix = prefix(of: part)
        let pins = context.pinCount(part.id)
        if mainPrefixes.contains(prefix) { return false }
        if supportPrefixes.contains(prefix) { return pins <= 3 }
        return pins <= 2
    }

    /// Blocks in drawing order. Parts in `excluded` (symbols the user placed by
    /// hand) are left out entirely.
    static func plan(_ context: SchematicContext, excluding excluded: Set<ID<Part>> = []) -> [BlockPlan] {
        let parts = context.parts.filter { !excluded.contains($0.id) }
        guard !parts.isEmpty else { return [] }
        let mains = parts.filter { !isSupport($0, context: context) }
        let supports = parts.filter { isSupport($0, context: context) }
        guard !mains.isEmpty else {
            return [BlockPlan(name: "Circuit", title: "Circuit", category: .function, clusters: supports.map { BlockPlan.Cluster(main: $0.id, supports: []) })]
        }

        var clusterSupports: [ID<Part>: [ID<Part>]] = [:]
        for support in supports {
            let owner = owner(of: support, mains: mains, supports: Set(supports.map(\.id)), context: context)
            clusterSupports[owner, default: []].append(support.id)
        }

        // Mains drawn with the same symbol (four motor drivers, a chain of
        // LEDs) share a block.
        var groups: [[Part]] = []
        for main in mains {
            if let index = groups.firstIndex(where: { context.symbol($0[0].id).id == context.symbol(main.id).id }) {
                groups[index].append(main)
            } else {
                groups.append([main])
            }
        }

        var plans = groups.map { group -> BlockPlan in
            let (name, category) = describe(group[0], context: context)
            return BlockPlan(
                name: name,
                title: title(name, references: group.map(\.reference)),
                category: category,
                clusters: group.map { BlockPlan.Cluster(main: $0.id, supports: clusterSupports[$0.id] ?? []) }
            )
        }
        let rank: [Block.Category: Int] = [.power: 0, .controller: 1, .function: 2, .interface: 3]
        plans = plans.enumerated().sorted { a, b in
            let (ra, rb) = (rank[a.element.category]!, rank[b.element.category]!)
            return ra != rb ? ra < rb : a.offset < b.offset
        }.map(\.element)
        return plans
    }

    /// The main part a support part belongs with.
    static func owner(of support: Part, mains: [Part], supports: Set<ID<Part>>, context: SchematicContext) -> ID<Part> {
        let mainIDs = Set(mains.map(\.id))
        func mentions(_ main: Part) -> Bool {
            guard let reason = support.reason else { return false }
            return reason.split { !$0.isLetter && !$0.isNumber }.contains { $0 == main.reference }
        }
        func distance(_ main: Part) -> Length {
            support.placement.position.distance(to: main.placement.position)
        }

        // Follow signal nets outward through other support parts (an LED's
        // resistor reaches the MCU through the LED) to the nearest mains.
        var visited: Set<ID<Part>> = [support.id]
        var frontier = [support.id]
        var reached: [ID<Part>] = []
        while !frontier.isEmpty && reached.isEmpty {
            var next: [ID<Part>] = []
            for part in frontier {
                for net in context.nets(of: part) where context.kind(net) == .signal {
                    for other in context.parts(on: net) where visited.insert(other).inserted {
                        if mainIDs.contains(other) {
                            reached.append(other)
                        } else if supports.contains(other) {
                            next.append(other)
                        }
                    }
                }
            }
            frontier = next
        }
        if !reached.isEmpty {
            let supportNets = Set(context.nets(of: support.id).filter { context.kind($0) == .signal })
            func direct(_ main: ID<Part>) -> Int {
                context.nets(of: main).filter(supportNets.contains).count
            }
            let candidates = mains.filter { reached.contains($0.id) }
            return candidates.min { a, b in
                if mentions(a) != mentions(b) { return mentions(a) }
                if direct(a.id) != direct(b.id) { return direct(a.id) > direct(b.id) }
                let (pa, pb) = (context.pinCount(a.id), context.pinCount(b.id))
                if pa != pb { return pa > pb }
                if distance(a) != distance(b) { return distance(a) < distance(b) }
                return naturalOrder(a.reference, b.reference)
            }!.id
        }

        // Only power nets: a decoupling or bulk capacitor goes with the
        // nearest part it powers.
        let supplyNets = Set(context.nets(of: support.id).filter { context.kind($0) == .supply })
        let anyNets = Set(context.nets(of: support.id))
        var candidates = mains.filter { !Set(context.nets(of: $0.id)).isDisjoint(with: supplyNets) }
        if candidates.isEmpty { candidates = mains.filter { !Set(context.nets(of: $0.id)).isDisjoint(with: anyNets) } }
        if candidates.isEmpty { candidates = mains }
        func consumes(_ main: Part) -> Bool {
            guard let units = context.units[main.id] else { return false }
            return units.contains { unit in
                context.terminals[UnitKey(part: main.id, unit: unit)]?.contains { terminal in
                    terminal.net.map(supplyNets.contains) == true && terminal.pins.contains { $0.electricalType == .powerIn }
                } == true
            }
        }
        return candidates.min { a, b in
            if mentions(a) != mentions(b) { return mentions(a) }
            if distance(a) != distance(b) { return distance(a) < distance(b) }
            if consumes(a) != consumes(b) { return consumes(a) }
            let (pa, pb) = (context.pinCount(a.id), context.pinCount(b.id))
            if pa != pb { return pa > pb }
            return naturalOrder(a.reference, b.reference)
        }!.id
    }

    /// A short block name and its place on the sheet, from the main part's
    /// symbol description and keywords.
    static func describe(_ part: Part, context: SchematicContext) -> (String, Block.Category) {
        let symbol = context.symbol(part.id)
        let text = ([symbol.name, symbol.summary] + symbol.keywords).joined(separator: " ").lowercased()
        let tokens = text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        // Short words must match whole words ("led" isn't in "controlled");
        // longer ones may carry a suffix ("connectors"); phrases match anywhere.
        func has(_ words: String...) -> Bool {
            words.contains { word in
                if word.contains(where: { !$0.isLetter && !$0.isNumber }) { return text.contains(word) }
                return word.count >= 5 ? tokens.contains { $0.hasPrefix(word) } : tokens.contains(word)
            }
        }

        // Chargers and USB PD controllers before regulators: a charger's
        // description often says "buck-boost".
        if has("charger") { return ("Charger", .power) }
        if has("power delivery", "pd2", "pd3", "sink controller") { return ("USB-C PD", .power) }
        if has("regulator", "ldo", "buck", "boost", "dc-dc", "dcdc") {
            if let voltage = outputVoltage(of: part, context: context) {
                return ("\(voltage) regulator", .power)
            }
            return ("Regulator", .power)
        }
        if has("usb") && has("connector", "receptacle", "plug") {
            return (has("usb-c", "type-c", "usb_c", "usb c") ? "USB-C" : "USB", .interface)
        }
        if has("battery") && has("protection", "protector") { return ("Battery protection", .power) }
        if has("battery") { return ("Battery", .power) }
        if has("dc jack", "barrel", "power jack", "power input") { return ("Power input", .power) }
        if has("mcu", "microcontroller", "wifi", "wi-fi", "bluetooth", "esp32", "rp2040", "stm32", "atmega", "cortex", "processor", "compute module") {
            return ("MCU", .controller)
        }
        if has("motor", "stepper") { return ("Motor driver", .function) }
        if has("esd", "tvs", "transient") { return ("ESD protection", .interface) }
        if has("usb") { return ("USB interface", .interface) }
        if has("sensor", "temperature", "humidity", "pressure", "accelerometer", "gyro") { return ("Sensor", .function) }
        if has("led") { return ("LED", .function) }
        if has("opamp", "op-amp", "operational amplifier") { return ("Amplifier", .function) }
        // A Darlington array (ULN2003A) is described as transistors too, and
        // a bipolar transistor isn't a MOSFET.
        if has("darlington", "transistor array", "uln200", "uln280") { return ("Driver", .function) }
        if has("mosfet", "n-channel", "p-channel", "nmos", "pmos") { return ("MOSFET", .function) }
        if has("transistor", "bjt") { return ("Transistor", .function) }
        if has("connector", "header", "conn", "terminal block", "jack", "socket") { return ("Connector", .interface) }
        if has("crystal", "oscillator", "resonator") { return ("Crystal", .function) }
        if has("relay") { return ("Relay", .function) }
        if has("flash", "eeprom", "memory") { return ("Memory", .function) }
        if has("transceiver") { return ("Transceiver", .interface) }
        // Otherwise the part's own name: a placeholder symbol's ("Box_U3") or
        // a raw library name ("Crystal_GND24") reads badly as a title.
        if let mpn = part.mpn, !mpn.isEmpty { return (mpn, .function) }
        if symbol.name.hasPrefix("Box_") { return (part.value.flatMap { $0.isEmpty ? nil : $0 } ?? "Part", .function) }
        return (symbol.name.replacingOccurrences(of: "_", with: " "), .function)
    }

    /// "MCU (U2)", or "Motor drivers (U3–U6)" for several mains.
    static func title(_ name: String, references: [String]) -> String {
        if references.count == 1 { return "\(name) (\(references[0]))" }
        let list = references.count <= 3 ? references.joined(separator: ", ") : "\(references.first!)–\(references.last!)"
        return "\(plural(name)) (\(list))"
    }

    static func plural(_ name: String) -> String {
        if name.hasSuffix("s") || name.hasSuffix("-C") || name == "USB" || name == "MCU" { return name }
        return name + "s"
    }

    /// "3.3 V" for a regulator whose output pin is on a net named "+3V3".
    static func outputVoltage(of part: Part, context: SchematicContext) -> String? {
        for unit in context.units[part.id] ?? [] {
            for terminal in context.terminals[UnitKey(part: part.id, unit: unit)] ?? [] where terminal.pins.contains(where: { $0.electricalType == .powerOut }) {
                if let net = terminal.net, let name = context.nets[net]?.name, let voltage = voltage(in: name) {
                    return voltage
                }
            }
        }
        return nil
    }

    /// Reads "+3V3", "3.3V", "5V" or "+12V" as a voltage.
    static func voltage(in name: String) -> String? {
        let text = name.uppercased().trimmingCharacters(in: CharacterSet(charactersIn: "+"))
        guard let v = text.firstIndex(of: "V") else { return nil }
        let whole = text[..<v]
        let fraction = text[text.index(after: v)...]
        guard !whole.isEmpty, whole.allSatisfy({ $0.isNumber || $0 == "." }), fraction.allSatisfy(\.isNumber) else { return nil }
        return fraction.isEmpty ? "\(whole) V" : "\(whole).\(fraction) V"
    }
}
