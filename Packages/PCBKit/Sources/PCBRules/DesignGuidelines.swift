import PCBCore

/// Good practice that every board should follow, checked on the design: the
/// rules an experienced engineer applies beyond the fab's limits and the
/// electrical rule check. Each finding names where the rule comes from.
public enum DesignGuidelines {
    public struct Finding: Hashable, Sendable {
        public enum Rule: String, Hashable, Sendable, CaseIterable {
            case trackWidthForCurrent, currentNotSet, decoupling, usbCC, usbESD, usbPair, batteryProtection, batteryFuse, i2cPullUp, crystalLoad, datasheet, connectorAccess
        }

        public var rule: Rule
        public var message: String
        public var parts: [ID<Part>]
        public var nets: [ID<Net>]
        public var location: Point?
        /// Where the rule comes from, e.g. "IPC-2221".
        public var source: String

        /// The message with its source, as the AI and the problem list show it.
        public var text: String { "\(message) (\(source))" }
    }

    /// Everything on `design` that doesn't follow the guidelines, and,
    /// with `knowledge` (by KiCad symbol), the support parts its parts'
    /// datasheets require.
    public static func check(_ design: Design, knowledge: [String: ComponentKnowledge] = [:]) -> [Finding] {
        let board = Board(design)
        return board.trackWidths() + board.currentsNotSet() + board.decoupling() + board.usb()
            + board.battery() + board.i2cPullUps() + board.crystals() + board.datasheets(knowledge) + board.connectorAccess()
    }

    /// The design with what the rules need to know about it, worked out once.
    struct Board {
        let design: Design
        let netsByPin: [PinReference: ID<Net>]
        let nets: [ID<Net>: Net]
        let pads: [PinReference: PadInstance]

        init(_ design: Design) {
            self.design = design
            netsByPin = design.netsByPin
            nets = Dictionary(design.nets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var pads: [PinReference: PadInstance] = [:]
            for pad in design.padInstances() where pads[pad.pin] == nil { pads[pad.pin] = pad }
            self.pads = pads
        }

        func isGround(_ net: ID<Net>?) -> Bool {
            guard let net = net.flatMap({ nets[$0] }) else { return false }
            return net.netClass == .ground || net.name.uppercased().contains("GND") || net.name.uppercased() == "VSS"
        }

        func isSupply(_ net: ID<Net>?) -> Bool {
            guard let net = net.flatMap({ nets[$0] }), !isGround(net.id) else { return false }
            let name = net.name.uppercased()
            return net.netClass == .power || net.netClass == .highCurrent || (net.knownVoltage ?? 0) > 0
                || name.hasPrefix("+") || name.hasPrefix("VCC") || name.hasPrefix("VDD") || name.hasPrefix("3V3") || name.hasPrefix("5V")
        }

        func prefix(_ part: Part) -> String {
            String(part.reference.prefix { $0.isLetter }).uppercased()
        }

        /// The nets of a two-pad part's pads.
        func ends(_ part: Part) -> [ID<Net>?]? {
            guard let footprint = design.footprint(of: part) else { return nil }
            let numbers = Array(Set(footprint.pads.filter { $0.kind.hasCopper }.map(\.number)))
            guard numbers.count == 2 else { return nil }
            return numbers.map { netsByPin[PinReference(part: part.id, pad: $0)] }
        }

        /// Two-pad parts with `prefix` between `net` and a net matching
        /// `other`.
        func bridges(_ prefix: String, from net: ID<Net>, to other: (ID<Net>?) -> Bool) -> [Part] {
            design.parts.filter { part in
                guard self.prefix(part) == prefix, let ends = ends(part), ends.contains(net) else { return false }
                let far = ends.first { $0 != net } ?? nil
                return other(far)
            }
        }

        func pinName(_ pin: PinReference) -> String? {
            design.part(pin.part).flatMap { design.symbol(of: $0) }?.pinMap()[pin.pad]?.name
        }

        /// Lowercased part number, footprint and symbol, for recognizing kinds
        /// of part.
        func fingerprint(_ part: Part) -> String {
            [part.library.footprint, part.library.symbol, part.mpn, part.value].compactMap { $0 }.joined(separator: " ").lowercased()
        }

        func netName(_ id: ID<Net>) -> String { nets[id]?.name ?? "a net" }

        // MARK: Use

        /// Connectors a cable can't reach once the board is built.
        func connectorAccess() -> [Finding] {
            design.connectorAccessIssues().map { issue in
                Finding(
                    rule: .connectorAccess,
                    message: issue.message,
                    parts: [issue.part],
                    nets: [],
                    location: design.part(issue.part)?.placement.position,
                    source: "connector access"
                )
            }
        }

        // MARK: Current

        /// Tracks on nets with a known current that are narrower than
        /// IPC-2221 asks. Short pieces, tracks narrowing into a small pin,
        /// and nets with a pour are allowed.
        func trackWidths() -> [Finding] {
            var findings: [Finding] = []
            let bottom = CopperLayer.bottom(of: design.board.stackup)
            // A net with a pour carries its current in the pour; its tracks
            // only join pads to it.
            let poured = Set(design.zones.compactMap(\.net))
            for net in design.nets where !poured.contains(net.id) {
                guard let amps = net.current, amps > 0 else { continue }
                var narrow: [Track] = []
                var needed = Length.zero
                // Pins too small for the full width: the branch to one carries
                // what the pin does, so the track may narrow near it.
                // As the autorouter counts them: a pin just as wide is small too.
                let smallPins = net.pins.compactMap { pads[$0] }.filter { min($0.pad.size.width, $0.pad.size.height) <= ConductorRules.smallPinWidth + .mm(0.001) }
                for track in design.tracks where track.net == net.id && track.start.distance(to: track.end) > .mm(1.5) {
                    let outer = track.layer == .top || track.layer == bottom
                    let required = ConductorRules.trackWidth(forCurrent: amps, copper: outer ? ConductorRules.outerCopper : ConductorRules.innerCopper)
                    // A neck lies wholly near the pin, as the router draws
                    // one: a long narrow track that merely ends there isn't.
                    let nearSmallPin = smallPins.contains { pin in
                        [track.start, track.end].allSatisfy { $0.distance(to: pin.center) < .mm(3) }
                    }
                    if track.width < required * 0.98 && !nearSmallPin {
                        narrow.append(track)
                        needed = max(needed, required)
                    }
                }
                guard let first = narrow.first else { continue }
                let widths = Set(narrow.map { $0.width.description })
                findings.append(Finding(
                    rule: .trackWidthForCurrent,
                    message: "\(net.name) carries \(Self.format(amps)) A, so its tracks need to be at least \(String(format: "%.2f", needed.millimeters)) mm wide; \(narrow.count == 1 ? "1 track is" : "\(narrow.count) tracks are") \(widths.sorted().joined(separator: ", ")). Reroute it, or carry it on a copper pour.",
                    parts: [],
                    nets: [net.id],
                    location: Point(x: (first.start.x + first.end.x) / 2, y: (first.start.y + first.end.y) / 2),
                    source: "IPC-2221, 10 °C rise"
                ))
            }
            return findings
        }

        /// High-current nets need a current for their tracks to be sized.
        func currentsNotSet() -> [Finding] {
            design.nets.filter { $0.netClass == .highCurrent && $0.current == nil }.map { net in
                Finding(
                    rule: .currentNotSet,
                    message: "\(net.name) is a high-current net with no current set; connect it again with current_a so its tracks are sized for it.",
                    parts: [],
                    nets: [net.id],
                    source: "IPC-2221"
                )
            }
        }

        // MARK: Decoupling

        /// Every supply a chip takes in has a capacitor to ground close to
        /// one of the chip's pins on it: within 5 mm of a chip, 10 mm of a
        /// module.
        func decoupling() -> [Finding] {
            var findings: [Finding] = []
            for part in design.parts where prefix(part) == "U" {
                guard let symbol = design.symbol(of: part), symbol.pins.count > 4 else { continue }
                var bySupply: [ID<Net>: [PinReference]] = [:]
                // A chip's ground pins are where decoupling returns, whatever
                // their net is called (a protection IC's GND sits on BAT-).
                for pin in symbol.pins where pin.electricalType == .powerIn && !Self.isGroundPin(pin.name) {
                    let reference = PinReference(part: part.id, pad: pin.number)
                    guard let net = netsByPin[reference], !isGround(net) else { continue }
                    bySupply[net, default: []].append(reference)
                }
                let size = design.courtyard(of: part)?.bounds
                let isModule = size.map { max($0.width, $0.height) > .mm(12) } ?? false
                let reach = isModule ? Length.mm(10) : .mm(5)
                for (net, pins) in bySupply.sorted(by: { netName($0.key) < netName($1.key) }) {
                    let capacitors = bridges("C", from: net, to: isGround)
                    let pinLabel = pinName(pins[0]).map { "\(part.reference) \($0) (\(netName(net)))" } ?? "\(part.reference)'s \(netName(net))"
                    guard !capacitors.isEmpty else {
                        findings.append(Finding(
                            rule: .decoupling,
                            message: "\(pinLabel) has no decoupling capacitor to ground; add 100 nF next to the pin.",
                            parts: [part.id], nets: [net], location: pads[pins[0]]?.center,
                            source: "the chip's datasheet; common practice"
                        ))
                        continue
                    }
                    // How far the nearest capacitor's pad on the supply is from
                    // the nearest of the chip's pins on it.
                    var nearest: (part: Part, distance: Length)?
                    for capacitor in capacitors {
                        for (pin, pad) in pads where pin.part == capacitor.id && netsByPin[pin] == net {
                            for chipPin in pins {
                                guard let chipPad = pads[chipPin] else { continue }
                                let distance = pad.center.distance(to: chipPad.center)
                                if nearest == nil || distance < nearest!.distance { nearest = (capacitor, distance) }
                            }
                        }
                    }
                    if let nearest, nearest.distance > reach, design.board.outline.contour.contains(part.placement.position) {
                        findings.append(Finding(
                            rule: .decoupling,
                            message: "\(pinLabel)'s decoupling capacitor is too far away: the nearest, \(nearest.part.reference), is \(Self.format(nearest.distance.millimeters)) mm from the pin. Move it within \(Self.format(reach.millimeters)) mm.",
                            parts: [part.id, nearest.part.id], nets: [net], location: pads[pins[0]]?.center,
                            source: "the chip's datasheet; common practice"
                        ))
                    }
                }
            }
            return findings
        }

        static func isGroundPin(_ name: String) -> Bool {
            let upper = name.uppercased()
            return upper.contains("GND") || upper.hasPrefix("VSS") || upper == "VEE" || upper == "0V" || upper == "EP"
        }

        // MARK: USB

        static let esdWords = ["usblc", "tpd2e", "tpd4e", "esd", "pesd", "sp05", "rclamp", "srv05", "prtr5v", "tvs"]

        /// USB-C receptacles: CC pins with 5.1 kΩ to ground or a PD
        /// controller, ESD protection and differential-pair routing on the
        /// data lines.
        func usb() -> [Finding] {
            var findings: [Finding] = []
            for part in design.parts where fingerprint(part).contains("usb") {
                guard let symbol = design.symbol(of: part) else { continue }
                let isTypeC = fingerprint(part).contains("usb_c") || fingerprint(part).contains("usb-c") || fingerprint(part).contains("type-c")
                var dataNets: [ID<Net>] = []
                // In pin order, so the findings come out the same every time.
                for (number, pin) in symbol.pinMap().sorted(by: { ($0.key.count, $0.key) < ($1.key.count, $1.key) }) {
                    let reference = PinReference(part: part.id, pad: number)
                    let name = (pin.name ?? "").uppercased()
                    if isTypeC && (name == "CC1" || name == "CC2") {
                        guard let net = netsByPin[reference] else {
                            findings.append(Finding(
                                rule: .usbCC, message: "\(part.reference) \(name) isn't connected. A USB-C power sink needs 5.1 kΩ from CC1 and from CC2 to ground, or a USB PD controller on them; without it chargers give no power.",
                                parts: [part.id], nets: [], location: pads[reference]?.center, source: "USB Type-C specification"
                            ))
                            continue
                        }
                        let toController = nets[net]?.pins.contains { $0.part != part.id && design.part($0.part).map { prefix($0) == "U" } == true } ?? false
                        let pullDowns = bridges("R", from: net, to: isGround)
                        let pullUps = bridges("R", from: net, to: isSupply)
                        if !toController && pullDowns.isEmpty && pullUps.isEmpty {
                            findings.append(Finding(
                                rule: .usbCC, message: "\(part.reference) \(name) (\(netName(net))) needs 5.1 kΩ to ground for a USB-C power sink, or a USB PD controller.",
                                parts: [part.id], nets: [net], location: pads[reference]?.center, source: "USB Type-C specification"
                            ))
                        } else if let resistor = pullDowns.first, let ohms = resistor.value.flatMap(Self.ohms), abs(ohms - 5_100) > 300 {
                            findings.append(Finding(
                                rule: .usbCC, message: "\(resistor.reference) on \(part.reference) \(name) is \(resistor.value ?? ""); a USB-C sink's CC pull-down is 5.1 kΩ.",
                                parts: [part.id, resistor.id], nets: [net], location: pads[reference]?.center, source: "USB Type-C specification"
                            ))
                        }
                    }
                    if ["D+", "D-", "DP", "DN", "DM"].contains(name), let net = netsByPin[reference], !dataNets.contains(net) {
                        dataNets.append(net)
                    }
                }
                guard !dataNets.isEmpty, prefix(part) == "J" || prefix(part) == "P" else { continue }
                let protected = dataNets.allSatisfy { net in
                    nets[net]?.pins.contains { pin in
                        guard pin.part != part.id, let other = design.part(pin.part) else { return false }
                        let text = fingerprint(other)
                        return Self.esdWords.contains { text.contains($0) }
                    } ?? false
                }
                if !protected {
                    findings.append(Finding(
                        rule: .usbESD, message: "The USB data lines from \(part.reference) have no ESD protection; add a USB ESD diode array (e.g. USBLC6-2) close to the connector.",
                        parts: [part.id], nets: dataNets, location: part.placement.position, source: "IEC 61000-4-2; common practice"
                    ))
                }
                let unpaired = dataNets.filter { nets[$0]?.netClass != .differentialPair }
                if !unpaired.isEmpty {
                    findings.append(Finding(
                        rule: .usbPair, message: "\(unpaired.map(netName).joined(separator: " and ")) from \(part.reference) should be a differential pair (net_class differentialPair) so they're routed together.",
                        parts: [part.id], nets: unpaired, location: part.placement.position, source: "USB 2.0 specification, 90 Ω differential"
                    ))
                }
            }
            return findings
        }

        // MARK: Battery

        func battery() -> [Finding] {
            guard let lithium = SafetyReview.lithiumHazard(in: design) else { return [] }
            return lithium.missing.map { missing in
                Finding(
                    rule: missing.contains("fuse") ? .batteryFuse : .batteryProtection,
                    message: "Lithium battery: " + missing,
                    parts: [], nets: [],
                    source: "Li-ion cell makers' safety guidance"
                )
            }
        }

        // MARK: I²C

        /// SDA and SCL each have a pull-up to a supply.
        func i2cPullUps() -> [Finding] {
            var findings: [Finding] = []
            for net in design.nets where net.pins.count > 1 {
                let name = net.name.uppercased()
                let isI2C = ["SDA", "SCL"].contains { word in
                    name == word || name.hasSuffix("_" + word) || name.hasPrefix(word + "_") || name.hasSuffix(word)
                } || net.pins.contains { pin in ["SDA", "SCL"].contains((pinName(pin) ?? "").uppercased()) }
                guard isI2C, bridges("R", from: net.id, to: isSupply).isEmpty else { continue }
                findings.append(Finding(
                    rule: .i2cPullUp,
                    message: "\(net.name) has no pull-up resistor; I²C lines need one to the supply (4.7 kΩ is typical), unless a connected module already has it.",
                    parts: [], nets: [net.id],
                    source: "I²C specification, NXP UM10204"
                ))
            }
            return findings
        }

        // MARK: Crystals

        /// Both pins of a crystal have a load capacitor to ground.
        func crystals() -> [Finding] {
            var findings: [Finding] = []
            for part in design.parts where prefix(part) == "Y" {
                let text = fingerprint(part)
                guard !text.contains("oscillator"), let footprint = design.footprint(of: part) else { continue }
                for number in Set(footprint.pads.map(\.number)).sorted() {
                    let reference = PinReference(part: part.id, pad: number)
                    guard let net = netsByPin[reference], !isGround(net) else { continue }
                    if bridges("C", from: net, to: isGround).isEmpty {
                        findings.append(Finding(
                            rule: .crystalLoad,
                            message: "\(part.reference) pin \(number) (\(netName(net))) has no load capacitor to ground; size it from the crystal's load capacitance, unless the chip has them built in.",
                            parts: [part.id], nets: [net], location: pads[reference]?.center,
                            source: "the crystal's and chip's datasheets"
                        ))
                    }
                }
            }
            return findings
        }

        // MARK: Datasheets

        /// The reference prefixes a support part of `kind` goes by.
        static func prefixes(_ kind: ComponentKnowledge.SupportPart.Kind) -> Set<String>? {
            switch kind {
            case .capacitor: ["C"]
            case .resistor: ["R"]
            case .inductor: ["L"]
            case .diode: ["D"]
            case .ferriteBead: ["FB", "L", "E"]
            case .crystal, .other: nil
            }
        }

        /// The support parts each part's datasheet requires at a pin that's
        /// wired: as many parts of the kind as the datasheet lists between
        /// the same pins, and within the distance it gives.
        func datasheets(_ knowledge: [String: ComponentKnowledge]) -> [Finding] {
            guard !knowledge.isEmpty else { return [] }
            var findings: [Finding] = []
            for part in design.parts {
                guard let record = knowledge[part.library.symbol ?? ""], let symbol = design.symbol(of: part) else { continue }
                var padsByName: [String: [String]] = [:]
                for pin in symbol.pins { padsByName[pin.name, default: []].append(pin.number) }
                func nets(_ name: String) -> Set<ID<Net>> {
                    Set((padsByName[name] ?? []).compactMap { netsByPin[PinReference(part: part.id, pad: $0)] })
                }
                // Entries for the same pins, kind and far end share the parts there.
                let groups = Dictionary(grouping: record.supportParts.filter(\.required)) { support in
                    "\(support.pins.sorted())|\(support.kind.rawValue)|\(support.otherEnd ?? "")"
                }
                for (_, entries) in groups.sorted(by: { $0.key < $1.key }) {
                    let support = entries[0]
                    guard let prefixes = Self.prefixes(support.kind) else { continue }
                    let at = support.pins.reduce(into: Set<ID<Net>>()) { $0.formUnion(nets($1)) }
                    // Pins left unwired aren't in use; nothing to support.
                    guard !at.isEmpty else { continue }
                    let farEnd: (ID<Net>?) -> Bool
                    switch support.otherEnd?.uppercased() {
                    case nil, "": farEnd = { _ in true }
                    case "GND", "VSS", "GROUND": farEnd = isGround
                    case "SUPPLY": farEnd = isSupply
                    default:
                        let other = nets(support.otherEnd!)
                        // The other pin isn't wired: can't tell.
                        if other.isEmpty { continue }
                        farEnd = { $0.map(other.contains) ?? false }
                    }
                    let found = design.parts.filter { candidate in
                        guard candidate.id != part.id, prefixes.contains(prefix(candidate)), let ends = ends(candidate) else { return false }
                        return ends.enumerated().contains { index, net in
                            guard let net, at.contains(net) else { return false }
                            return support.otherEnd == nil || farEnd(ends[1 - index])
                        }
                    }
                    let label = "\(part.reference) (\(record.part)) \(support.pins.joined(separator: "/"))"
                    let firstPad = (padsByName[support.pins[0]] ?? []).first.flatMap { pads[PinReference(part: part.id, pad: $0)]?.center }
                    if found.count < entries.count {
                        let missing = entries.dropFirst(found.count)
                        findings.append(Finding(
                            rule: .datasheet,
                            message: "\(label) is missing \(missing.map { "its \($0.role) (\($0.kind.rawValue) \($0.value)\($0.otherEnd.map { " to " + $0 } ?? ""))" }.joined(separator: " and ")).",
                            parts: [part.id], nets: Array(at), location: firstPad,
                            source: missing.map(\.cite).joined(separator: "; ")
                        ))
                        continue
                    }
                    // A capacitor the datasheet puts "next to" or "close to" a pin,
                    // with no number, is held to the usual 5 mm, unless the
                    // pins are supply inputs, which the decoupling check covers.
                    let words = entries.compactMap(\.placement).joined(separator: " ").lowercased()
                    let near = ["next to", "close to", "as close as", "closest", "adjacent", "right at", "directly at"].contains { words.contains($0) }
                    let suppliesOnly = symbol.pins.filter { support.pins.contains($0.name) }.allSatisfy { $0.electricalType == .powerIn }
                    let implied: Double? = support.kind == .capacitor && near && !suppliesOnly ? 5 : nil
                    guard let limit = entries.compactMap(\.maxDistanceMM).min() ?? implied, let chipPad = firstPad else { continue }
                    let nearest = found.compactMap { candidate in
                        pads.filter { $0.key.part == candidate.id }.map { $0.value.center.distance(to: chipPad).millimeters }.min().map { (candidate, $0) }
                    }.min { $0.1 < $1.1 }
                    if let nearest, nearest.1 > limit {
                        findings.append(Finding(
                            rule: .datasheet,
                            message: entries.contains(where: { $0.maxDistanceMM != nil })
                                ? "\(label)'s \(support.role), \(nearest.0.reference), is \(Self.format(nearest.1)) mm from the pin; the datasheet wants it within \(Self.format(limit)) mm."
                                : "\(label)'s \(support.role), \(nearest.0.reference), is \(Self.format(nearest.1)) mm from the pin; the datasheet wants it next to the pin, so within \(Self.format(limit)) mm.",
                            parts: [part.id, nearest.0.id], nets: Array(at), location: chipPad,
                            source: support.cite
                        ))
                    }
                }
            }
            return findings
        }

        // MARK: Formatting

        static func format(_ value: Double) -> String {
            value.rounded() == value ? String(Int(value)) : String(format: "%.1f", value)
        }

        /// Ohms in a value like "5.1k", "5k1", "4.7 kΩ" or "100R".
        static func ohms(_ value: String) -> Double? {
            let text = value.replacingOccurrences(of: "Ω", with: "").lowercased().replacingOccurrences(of: "ohm", with: "").replacingOccurrences(of: " ", with: "")
            let multipliers: [Character: Double] = ["r": 1, "k": 1_000, "m": 1_000_000]
            if let index = text.firstIndex(where: { multipliers[$0] != nil }) {
                let multiplier = multipliers[text[index]]!
                let whole = text[..<index], fraction = text[text.index(after: index)...]
                guard let number = Double(whole.isEmpty ? "0" : String(whole)) else { return nil }
                let decimals = fraction.isEmpty ? 0 : (Double("0." + fraction) ?? 0)
                return (number + decimals) * multiplier
            }
            return Double(text)
        }
    }
}
