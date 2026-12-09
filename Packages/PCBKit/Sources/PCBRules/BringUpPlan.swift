import PCBCore

/// What to measure on a newly made board before it's powered for the first
/// time, step by step with a multimeter: look it over, make sure no supply is
/// shorted to ground or to another, that each rail and ground reach across
/// the board, that the parts measure what they should, then (with a
/// current-limited supply) that each rail comes up at its voltage.
///
/// Worked out from the design alone (nets, pads, part values, which diode
/// pin is the anode), so it's the same every time and costs nothing. The
/// probes go on the pads easiest to reach on each net: through-hole pins,
/// then the pads of passives and connectors, never fine-pitch chip pins.
public struct BringUpPlan: Encodable, Sendable {
    public struct Probe: Encodable, Sendable, Hashable {
        public var part: String
        public var pad: String
        public var net: String
        public var x: Double
        public var y: Double
        public var side: String
        public var label: String
    }

    public struct Expect: Encodable, Sendable {
        public var display: String
        public var unit: String?
        public var beep: Bool?
        public var text: String
        public var min: Double?
        public var max: Double?
    }

    public struct Step: Encodable, Sendable {
        public var id: String
        public var section: String
        public var title: String
        public var instruction: String
        public var mode: String
        public var red: Probe?
        public var black: Probe?
        public var expect: Expect
        public var why: String
        public var ifNot: [String]
        public var highlight: [String]
        public var optional: Bool?
    }

    public struct Section: Encodable, Sendable {
        public var id: String
        public var title: String
        public var intro: String
    }

    public var ready: Bool
    public var blocked: String?
    public var sections: [Section]
    public var steps: [Step]

    public static let sections: [Section] = [
        Section(id: "look", title: "Look it over", intro: "Before any probe touches it: a good light, and a magnifier if you have one."),
        Section(id: "shorts", title: "No shorts", intro: "Meter on continuity (the beep). No supply may be joined to ground or to another supply."),
        Section(id: "connections", title: "Everything connected", intro: "Still on continuity. Each supply and ground should reach from one end of the board to the other."),
        Section(id: "parts", title: "Parts", intro: "Resistors, diodes and capacitors, measured in place. Readings in a circuit can differ a little from the part alone."),
        Section(id: "power", title: "First power", intro: "Only once everything above is as expected. Use a bench supply with a current limit if you have one."),
    ]

    /// The plan for a board. `blocked` (from the checks) makes it not ready:
    /// a board with errors or unrouted connections isn't made yet.
    public static func make(for design: Design, blocked: String? = nil) -> BringUpPlan {
        if let blocked { return BringUpPlan(ready: false, blocked: blocked, sections: sections, steps: []) }
        return Planner(design).plan()
    }
}

private struct Planner {
    let design: Design
    let pads: [PadInstance]
    let partsByID: [ID<Part>: Part]
    let netsByID: [ID<Net>: Net]
    let padsByNet: [ID<Net>: [PadInstance]]
    let bottom: CopperLayer
    /// How many copper pads each part has.
    let padCount: [ID<Part>: Int]
    /// Parts whose through-hole pins can be touched on the part's own side:
    /// pin headers, test points, screw terminals, axial parts on their legs.
    /// Any other through-hole part (a radial capacitor, an LED, a JST or
    /// power connector) sits over its pins, which are reached underneath.
    let openPins: Set<ID<Part>>
    /// Each part's body outline (its fabrication drawing's extent), in the
    /// footprint's own coordinates: a surface-mount pad hidden under it
    /// can't be touched with a probe.
    let bodies: [ID<Part>: Rect]

    init(_ design: Design) {
        self.design = design
        pads = design.padInstances().filter { $0.pad.kind.hasCopper }
        partsByID = Dictionary(design.parts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        netsByID = Dictionary(design.nets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var byNet: [ID<Net>: [PadInstance]] = [:]
        for pad in pads { if let net = pad.net { byNet[net, default: []].append(pad) } }
        padsByNet = byNet
        bottom = CopperLayer.bottom(of: design.board.stackup)
        var count: [ID<Part>: Int] = [:]
        for pad in pads { count[pad.part, default: 0] += 1 }
        padCount = count
        var bodies: [ID<Part>: Rect] = [:]
        for part in design.parts {
            guard let footprint = design.footprint(of: part) else { continue }
            var points: [Point] = []
            for graphic in footprint.graphics where graphic.layer == .fabrication {
                switch graphic.shape {
                case .line(let from, let to): points += [from, to]
                case .arc(let center, let from, let to, _): points += [center, from, to]
                case .circle(let center, let radius): points += [Point(x: center.x - radius, y: center.y - radius), Point(x: center.x + radius, y: center.y + radius)]
                case .polygon(let corners): points += corners
                }
            }
            guard let first = points.first else { continue }
            var box = Rect(first, first)
            for point in points.dropFirst() {
                box = Rect(Point(x: min(box.min.x, point.x), y: min(box.min.y, point.y)), Point(x: max(box.max.x, point.x), y: max(box.max.y, point.y)))
            }
            bodies[part.id] = box
        }
        self.bodies = bodies
        openPins = Set(design.parts.filter { part in
            let footprint = design.footprint(of: part)?.id.lowercased() ?? ""
            return ["pinheader", "pinsocket", "testpoint", "terminal", "header", "axial"].contains(where: footprint.contains)
        }.map(\.id))
    }

    // MARK: The board's nets

    var grounds: [Net] {
        design.nets.filter { $0.netClass == .ground || Self.isGroundName($0.name) }
            .sorted { (padsByNet[$0.id]?.count ?? 0) > (padsByNet[$1.id]?.count ?? 0) }
    }

    /// Supplies: power nets, and nets whose name gives a voltage. The ones
    /// that come in through a connector first (the board's inputs), then the
    /// highest voltage first; internal ones without a voltage (a chip's
    /// filter pin) last.
    var supplies: [Net] {
        let groundIDs = Set(grounds.map(\.id))
        func rank(_ net: Net) -> (Int, Double) {
            (isInput(net) ? 2 : net.knownVoltage != nil ? 1 : 0, net.knownVoltage ?? 0)
        }
        return design.nets.filter { net in
            !groundIDs.contains(net.id) && (padsByNet[net.id]?.count ?? 0) >= 2
                && (net.netClass == .power || (net.netClass == .highCurrent && net.knownVoltage != nil) || (net.knownVoltage != nil && Self.looksLikeSupply(net.name)))
        }
        .sorted { a, b in rank(a) != rank(b) ? rank(a) > rank(b) : Self.natural(a.name, b.name) }
    }

    /// A supply that comes in from outside: on a connector, and not driven
    /// by anything on the board (a regulator's or power switch's output).
    /// The connector's own pin doesn't count as driving it: a USB socket's
    /// VBUS pin is a power output in the library, and is the input here.
    func isInput(_ net: Net) -> Bool {
        let onConnector = (padsByNet[net.id] ?? []).contains { Self.isConnector(reference($0)) }
        guard onConnector else { return false }
        let driven = net.pins.contains { pin in
            guard let part = partsByID[pin.part], !Self.isConnector(part.reference), let symbol = design.symbol(of: part) else { return false }
            return symbol.pinMap()[pin.pad]?.electricalType == .powerOut
        }
        return !driven
    }

    static func isConnector(_ reference: String) -> Bool {
        ["J", "P", "CN", "USB", "BT"].contains(prefix(reference))
    }

    static func isGroundName(_ name: String) -> Bool {
        name.uppercased().wholeMatch(of: /[ADP]?GND[A-Z0-9_]*|VSS[A-Z0-9_]*|0V/) != nil
    }

    static func looksLikeSupply(_ name: String) -> Bool {
        let upper = name.uppercased()
        return upper.hasPrefix("+") || upper.hasPrefix("V") || upper.contains("VCC") || upper.contains("VDD") || upper.contains("VBUS") || upper.contains("VIN") || upper.contains("VBAT")
    }

    // MARK: Pads to probe

    func reference(_ pad: PadInstance) -> String { partsByID[pad.part]?.reference ?? "?" }

    static func prefix(_ reference: String) -> String { String(reference.prefix { $0.isLetter }).uppercased() }

    /// How easy a pad is to touch with a probe: through-hole pins first,
    /// then passives' and connectors' pads, big before small; never a chip's
    /// fine-pitch pins or the pad underneath it.
    func reach(_ pad: PadInstance) -> Double {
        let size = min(pad.pad.size.width.millimeters, pad.pad.size.height.millimeters)
        let prefix = Self.prefix(reference(pad))
        var score = size * 10
        if pad.pad.kind == .throughHole { score += 100 }
        if ["C", "R", "L", "FB", "D", "F", "TP", "J", "P", "CN"].contains(prefix) { score += 40 }
        if ["U", "IC", "Q"].contains(prefix) {
            score -= 30
            // The pad under a chip (its exposed pad) can't be reached.
            if (padCount[pad.part] ?? 0) > 4, size > 1.5 { score -= 200 }
        }
        if size < 0.4 { score -= 60 }
        // A surface-mount pad all but hidden under its own part (a shielded
        // inductor, a crystal can, a button): only its edge shows, so a
        // passive's open end or a pin is a better place for the probe.
        if pad.pad.kind != .throughHole, hiddenUnderBody(pad) > 0.8 { score -= 90 }
        // A connector's shield or mounting pads: last resort.
        if Self.isShield(pad) { score -= 80 }
        return score
    }

    /// How much of a pad (0…1) lies under its part's body, by their extents
    /// in the footprint's own coordinates.
    func hiddenUnderBody(_ pad: PadInstance) -> Double {
        guard let body = bodies[pad.part] else { return 0 }
        let quarter = (pad.pad.rotation.millidegrees / 90_000) % 2 != 0
        let width = (quarter ? pad.pad.size.height : pad.pad.size.width).millimeters, height = (quarter ? pad.pad.size.width : pad.pad.size.height).millimeters
        let x0 = pad.pad.position.x.millimeters - width / 2, x1 = x0 + width
        let y0 = pad.pad.position.y.millimeters - height / 2, y1 = y0 + height
        let overlapX = max(0, min(x1, body.max.x.millimeters) - max(x0, body.min.x.millimeters))
        let overlapY = max(0, min(y1, body.max.y.millimeters) - max(y0, body.min.y.millimeters))
        return width * height > 0 ? overlapX * overlapY / (width * height) : 0
    }

    static func isShield(_ pad: PadInstance) -> Bool {
        let number = pad.pad.number.uppercased()
        return number.hasPrefix("S") || number.hasPrefix("MP") || number.isEmpty
    }

    /// The side a pad is reached from. A through-hole pin is reached where
    /// it comes out: under the part, unless the part leaves it open on its
    /// own side.
    func side(of pad: PadInstance) -> String {
        if pad.pad.kind == .throughHole, let part = partsByID[pad.part] {
            return openPins.contains(part.id) == (part.placement.side == .top) ? "top" : "bottom"
        }
        return pad.layers.contains(.top) || !pad.layers.contains(bottom) ? "top" : "bottom"
    }

    func probe(_ pad: PadInstance, label: String? = nil) -> BringUpPlan.Probe {
        let net = pad.net.flatMap { netsByID[$0]?.name } ?? ""
        let reference = reference(pad)
        let twoPads = padCount[pad.part] == 2
        return BringUpPlan.Probe(
            part: reference,
            pad: pad.pad.number,
            net: net,
            x: (pad.center.x.millimeters * 1000).rounded() / 1000,
            y: (pad.center.y.millimeters * 1000).rounded() / 1000,
            side: side(of: pad),
            label: label ?? (twoPads && !net.isEmpty ? "\(reference), the end on \(net)" : "\(reference) pin \(pad.pad.number)" + (net.isEmpty ? "" : " (\(net))"))
        )
    }

    /// The pad to probe on a net: the easiest to reach, near `other` and on
    /// its side when there is one (both probes from the same side).
    func best(_ net: Net, near other: PadInstance? = nil) -> PadInstance? {
        let side = other.map(side(of:))
        return (padsByNet[net.id] ?? []).filter { !Self.isShield($0) || (padsByNet[net.id] ?? []).allSatisfy(Self.isShield) }.max { a, b in
            score(a, near: other, side: side) < score(b, near: other, side: side)
        }
    }

    private func score(_ pad: PadInstance, near other: PadInstance?, side: String?) -> Double {
        var score = reach(pad)
        if let other { score -= pad.center.distance(to: other.center).millimeters * 4 }
        if let side, self.side(of: pad) != side { score -= 150 }
        return score
    }

    /// A two-pad part joining the two nets (a decoupling capacitor between a
    /// rail and ground): both probes on one part, the easiest to find.
    func bridge(_ a: Net, _ b: Net) -> (PadInstance, PadInstance)? {
        var best: (PadInstance, PadInstance, Double)?
        for part in design.parts {
            let own = pads.filter { $0.part == part.id }
            guard own.count == 2, let first = own.first(where: { $0.net == a.id }), let second = own.first(where: { $0.net == b.id }) else { continue }
            let score = reach(first) + reach(second)
            if best == nil || score > best!.2 { best = (first, second, score) }
        }
        return best.map { ($0.0, $0.1) }
    }

    func value(of reference: String) -> String? {
        design.parts.first { $0.reference == reference }?.value
    }

    // MARK: The plan

    func plan() -> BringUpPlan {
        var steps: [BringUpPlan.Step] = []
        steps += look()
        guard let ground = grounds.first else {
            steps.append(contentsOf: parts(ground: nil))
            return BringUpPlan(ready: true, sections: BringUpPlan.sections, steps: steps)
        }
        let supplies = supplies
        steps += shorts(supplies, ground: ground)
        steps += connections([ground] + supplies)
        steps += parts(ground: ground)
        steps += capacitance(supplies, ground: ground)
        steps += power(supplies, ground: ground)
        return BringUpPlan(ready: true, sections: BringUpPlan.sections, steps: steps)
    }

    func look() -> [BringUpPlan.Step] {
        var steps: [BringUpPlan.Step] = []
        let finePitch = design.parts.filter { part in
            let own = pads.filter { $0.part == part.id }
            return own.count > 6 && own.contains { min($0.pad.size.width.millimeters, $0.pad.size.height.millimeters) < 0.6 }
        }.map(\.reference).sorted(by: Self.natural)
        steps.append(BringUpPlan.Step(
            id: "look:bridges", section: "look", title: "No solder bridges",
            instruction: finePitch.isEmpty
                ? "Look along every row of pins for solder joining two of them, and for solder balls or splashes between pads."
                : "Look along every row of pins, most of all on \(Self.list(finePitch)), for solder joining two pins, and for solder balls between pads.",
            mode: "look", red: nil, black: nil,
            expect: .init(display: "", text: "Every pin is separate, with a clean gap to its neighbors."),
            why: "A bridge between two pins is the most common fault on a new board, and the most common cause of a short.",
            ifNot: ["Remove the bridge with solder wick and flux, or drag a clean, fluxed iron tip along the pins."],
            highlight: finePitch, optional: nil
        ))
        let polarized = design.parts.filter { part in
            let prefix = Self.prefix(part.reference)
            if ["D", "LED"].contains(prefix) { return true }
            if prefix == "C", let footprint = design.footprint(of: part)?.id.lowercased() {
                return footprint.contains("elec") || footprint.contains("cp_") || footprint.contains("tantal") || footprint.contains("polar")
            }
            if ["U", "IC"].contains(prefix) { return true }
            return false
        }.map(\.reference).sorted(by: Self.natural)
        if !polarized.isEmpty {
            steps.append(BringUpPlan.Step(
                id: "look:polarity", section: "look", title: "Every part the right way round",
                instruction: "Check the highlighted parts against the silkscreen: each chip's pin-1 dot by the board's pin-1 mark, each diode's and LED's stripe (cathode) on the marked side, each electrolytic or tantalum capacitor's + where the board shows +.",
                mode: "look", red: nil, black: nil,
                expect: .init(display: "", text: "Every highlighted part matches its marking on the board."),
                why: "A chip or capacitor the wrong way round can burn out the moment power goes on.",
                ifNot: ["Turn the part round before going on: desolder it with hot air, or with two irons for a small passive."],
                highlight: polarized, optional: nil
            ))
        }
        return steps
    }

    func shorts(_ supplies: [Net], ground: Net) -> [BringUpPlan.Step] {
        var steps: [BringUpPlan.Step] = []
        for supply in supplies.prefix(10) {
            let pair = bridge(supply, ground)
            guard let red = pair?.0 ?? best(supply), let black = pair?.1 ?? best(ground, near: red) else { continue }
            let near = Array(Set((padsByNet[supply.id] ?? []).map(reference))).sorted(by: Self.natural).prefix(6)
            steps.append(BringUpPlan.Step(
                id: "short:\(supply.name):\(ground.name)", section: "shorts", title: "\(supply.name) isn't shorted to \(ground.name)",
                instruction: "Red probe on \(probe(red).label), black probe on \(probe(black).label).",
                mode: "continuity", red: probe(red), black: probe(black),
                expect: .init(display: "OL", unit: nil, beep: false, text: "No steady beep. A short chirp at first is fine: that's the capacitors on \(supply.name) charging from the meter.", min: nil, max: nil),
                why: "A short between a supply and ground sends the power straight back to the supply: something gets hot, or the supply shuts down.",
                ifNot: [
                    "Switch to resistance: under about 5 Ω is a real short; a few hundred ohms and up is usually just the chips on the rail.",
                    "Look for a solder bridge on the parts on \(supply.name): \(Self.list(Array(near))).",
                    "Check that no polarized capacitor or diode on \(supply.name) is the wrong way round.",
                ],
                highlight: Array(near), optional: nil
            ))
        }
        // Supplies that meet at a chip (a regulator between its input and
        // output, a power switch) mustn't be joined directly. Not those joined
        // by a fuse, ferrite, small resistor or diode: those beep anyway.
        var pairs = 0
        let rails = supplies.filter { $0.knownVoltage != nil }
        for (index, a) in rails.enumerated() {
            for b in rails.dropFirst(index + 1) where pairs < 5 {
                let shared = design.parts.filter { part in
                    let nets = Set(pads.filter { $0.part == part.id }.compactMap(\.net))
                    return nets.contains(a.id) && nets.contains(b.id)
                }
                let conducting = shared.contains { part in
                    let prefix = Self.prefix(part.reference)
                    if ["F", "FB", "L", "D", "JP", "SJ", "NT"].contains(prefix) { return true }
                    if prefix == "R" { return (part.value.flatMap(Values.ohms) ?? 0) < 100 }
                    return false
                }
                guard !conducting, let part = shared.first(where: { ["U", "IC", "Q"].contains(Self.prefix($0.reference)) }), let red = best(a), let black = best(b, near: red) else { continue }
                pairs += 1
                steps.append(BringUpPlan.Step(
                    id: "short:\(a.name):\(b.name)", section: "shorts", title: "\(a.name) and \(b.name) are separate",
                    instruction: "Red probe on \(probe(red).label), black probe on \(probe(black).label).",
                    mode: "continuity", red: probe(red), black: probe(black),
                    expect: .init(display: "OL", unit: nil, beep: false, text: "No steady beep: the two supplies only meet through \(part.reference).", min: nil, max: nil),
                    why: "If \(a.name) reaches \(b.name) directly, everything on \(b.name) gets the wrong voltage.",
                    ifNot: ["Look for a bridge between \(part.reference)'s pins, and check \(part.reference) is the right way round."],
                    highlight: shared.map(\.reference), optional: nil
                ))
            }
        }
        return steps
    }

    func connections(_ nets: [Net]) -> [BringUpPlan.Step] {
        var steps: [BringUpPlan.Step] = []
        for net in nets.prefix(10) {
            let reachable = (padsByNet[net.id] ?? []).filter { reach($0) > 0 && !Self.isShield($0) }
            guard reachable.count >= 2 else { continue }
            // The two ends farthest apart: both reached from the same side
            // when such a pair is far enough apart to be worth checking,
            // otherwise the farthest pair whichever sides they're on.
            let sides = reachable.map(side(of:))
            var same: (PadInstance, PadInstance, Double)?
            var any: (PadInstance, PadInstance, Double)?
            for (index, a) in reachable.enumerated() {
                for (other, b) in reachable.enumerated().dropFirst(index + 1) where a.part != b.part {
                    let distance = a.center.distance(to: b.center).millimeters
                    if any == nil || distance > any!.2 { any = (a, b, distance) }
                    if sides[index] == sides[other], same == nil || distance > same!.2 { same = (a, b, distance) }
                }
            }
            let apart = 8.0
            guard let (a, b, distance) = (same.map { $0.2 >= apart } ?? false) ? same : any, distance >= apart else { continue }
            steps.append(BringUpPlan.Step(
                id: "connect:\(net.name)", section: "connections", title: "\(net.name) reaches across the board",
                instruction: "Red probe on \(probe(a).label), black probe on \(probe(b).label): the two ends of \(net.name), \(Int(distance.rounded())) mm apart.",
                mode: "continuity", red: probe(a), black: probe(b),
                expect: .init(display: "0.0", unit: "Ω", beep: true, text: "A steady beep, and close to 0 Ω.", min: 0, max: 2),
                why: "A pin that didn't solder, or a cracked track, leaves part of the board without \(net.name).",
                ifNot: [
                    "Reflow the solder on \(reference(a)) and \(reference(b)): a joint can look fine and not touch the pad.",
                    "Follow \(net.name) on the board between them and look for a scratch or a break in the track.",
                ],
                highlight: [reference(a), reference(b)], optional: nil
            ))
        }
        return steps
    }

    func parts(ground: Net?) -> [BringUpPlan.Step] {
        var steps: [BringUpPlan.Step] = []
        // Resistors: a few of each value, the ones that set something.
        var values = Set<Double>()
        for part in design.parts.sorted(by: { Self.natural($0.reference, $1.reference) }) where Self.prefix(part.reference) == "R" && steps.count < 8 {
            let own = pads.filter { $0.part == part.id }
            guard own.count == 2, let ohms = part.value.flatMap(Values.ohms), ohms > 0, !values.contains(ohms) else { continue }
            values.insert(ohms)
            let (display, unit) = Values.ohmsDisplay(ohms)
            steps.append(BringUpPlan.Step(
                id: "r:\(part.reference)", section: "parts", title: "\(part.reference) is \(part.value ?? "")",
                instruction: "Resistance mode. One probe on each end of \(part.reference); which way round doesn't matter.",
                mode: "resistance", red: probe(own[0]), black: probe(own[1]),
                expect: .init(display: display, unit: unit, beep: nil, text: "About \(display) \(unit). In the circuit it can read lower, if something else is connected across it, but never clearly higher.", min: nil, max: ohms * 1.05),
                why: "A wrong value (a 100 kΩ where 10 kΩ belongs) is easy to place and hard to spot by eye.",
                ifNot: ["Read the code printed on \(part.reference) (\(Values.code(ohms)) for \(part.value ?? "")).", "Reflow both ends of \(part.reference): a joint that doesn't touch reads open (OL)."],
                highlight: [part.reference], optional: nil
            ))
        }
        // Diodes and LEDs, with their anode and cathode from the symbol.
        var diodes = 0
        for part in design.parts.sorted(by: { Self.natural($0.reference, $1.reference) }) where ["D", "LED"].contains(Self.prefix(part.reference)) && diodes < 6 {
            let own = pads.filter { $0.part == part.id }
            guard own.count == 2, let symbol = design.symbol(of: part) else { continue }
            let pins = symbol.pinMap()
            func role(_ pad: PadInstance) -> String? {
                let name = (pins[pad.pad.number]?.name ?? "").uppercased()
                if name == "A" || name.hasPrefix("ANODE") || name == "+" { return "A" }
                if name == "K" || name == "C" || name.hasPrefix("CATHODE") || name == "-" { return "K" }
                return nil
            }
            guard let anode = own.first(where: { role($0) == "A" }), let cathode = own.first(where: { role($0) == "K" }) else { continue }
            diodes += 1
            let kind = Values.diodeKind(reference: part.reference, value: part.value, mpn: part.mpn, footprint: design.footprint(of: part)?.id)
            steps.append(BringUpPlan.Step(
                id: "d:\(part.reference)", section: "parts", title: "\(part.reference) conducts one way",
                instruction: "Diode mode. Red probe on the anode (\(probe(anode, label: "\(part.reference) anode").label)), black on the cathode, the end with the stripe. Then swap them.",
                mode: "diode", red: probe(anode, label: "\(part.reference) anode"), black: probe(cathode, label: "\(part.reference) cathode"),
                expect: .init(display: kind.display, unit: "V", beep: nil, text: kind.text, min: kind.min, max: kind.max),
                why: "A diode the wrong way round blocks the power it should pass, or passes what it should block.",
                ifNot: ["OL both ways: open or not soldered; reflow it.", "Near 0 both ways: shorted, or a bridge across it.", "The reading only appears with the probes swapped: \(part.reference) is the wrong way round."],
                highlight: [part.reference], optional: nil
            ))
        }
        return steps
    }

    func capacitance(_ supplies: [Net], ground: Net) -> [BringUpPlan.Step] {
        var steps: [BringUpPlan.Step] = []
        for supply in supplies.prefix(6) {
            var total = 0.0
            var count = 0
            var capacitors: [String] = []
            for part in design.parts where Self.prefix(part.reference) == "C" {
                let nets = Set(pads.filter { $0.part == part.id }.compactMap(\.net))
                guard nets == [supply.id, ground.id], let farads = part.value.flatMap(Values.farads) else { continue }
                total += farads
                count += 1
                capacitors.append(part.reference)
            }
            guard count >= 2, total > 0, let pair = bridge(supply, ground) else { continue }
            let (display, unit) = Values.faradsDisplay(total)
            steps.append(BringUpPlan.Step(
                id: "cap:\(supply.name)", section: "parts", title: "\(supply.name) has its \(count) capacitors",
                instruction: "Capacitance mode, if your meter has one. Red probe on \(probe(pair.0).label), black on \(probe(pair.1).label), and wait for the reading to settle.",
                mode: "capacitance", red: probe(pair.0), black: probe(pair.1),
                expect: .init(display: display, unit: unit, beep: nil, text: "About \(display) \(unit): the \(count) capacitors on \(supply.name) add up. Ceramic capacitors often read a little low; far less means one is missing or not soldered.", min: total * 0.6, max: total * 1.4),
                why: "A missing decoupling capacitor doesn't stop the board working on the bench, but makes it unreliable.",
                ifNot: ["Much lower: look for a capacitor on \(supply.name) that isn't soldered at one end.", "The meter can't settle: the chips on \(supply.name) can confuse it; skip this step."],
                highlight: capacitors, optional: true
            ))
        }
        return steps
    }

    func power(_ supplies: [Net], ground: Net) -> [BringUpPlan.Step] {
        guard !supplies.isEmpty else { return [] }
        let input = supplies.first(where: isInput) ?? supplies[0]
        var steps: [BringUpPlan.Step] = [BringUpPlan.Step(
            id: "power:limit", section: "power", title: "Power it with a current limit",
            instruction: "Set a bench supply to \(input.knownVoltage.map { Values.volts($0) + " V" } ?? "the board's input voltage") with the current limit at about 100 mA, then connect it to \(input.name). No bench supply: use the usual one, and keep a hand on the plug for the first few seconds.",
            mode: "look", red: nil, black: nil,
            expect: .init(display: "", text: "The current stays low (tens of mA for most boards) and steady, nothing gets warm, and nothing smells."),
            why: "A current limit turns a mistake into a reading instead of smoke.",
            ifNot: ["The supply hits its limit at once: disconnect, and look again for a short on \(input.name)."],
            highlight: Array(Set((padsByNet[input.id] ?? []).filter { ["J", "P", "CN", "USB", "BT"].contains(Self.prefix(reference($0))) }.map(reference))).sorted(by: Self.natural), optional: true
        )]
        for supply in supplies.prefix(8) {
            guard let volts = supply.knownVoltage, let red = best(supply), let black = best(ground, near: red) else { continue }
            let tolerance = supply.id == input.id ? 0.1 : 0.05
            steps.append(BringUpPlan.Step(
                id: "v:\(supply.name)", section: "power", title: "\(supply.name) is \(Values.volts(volts)) V",
                instruction: "DC volts. Black probe on \(probe(black).label), red on \(probe(red).label).",
                mode: "dcVoltage", red: probe(red), black: probe(black),
                expect: .init(display: Values.volts(volts), unit: "V", beep: nil, text: "\(Values.volts(volts * (1 - tolerance)))–\(Values.volts(volts * (1 + tolerance))) V.", min: volts * (1 - tolerance), max: volts * (1 + tolerance)),
                why: "Every chip on \(supply.name) expects \(Values.volts(volts)) V; more can damage it, less makes it misbehave.",
                ifNot: ["0 V: the regulator for \(supply.name) isn't running: check its enable pin and that its input has voltage.", "Too high: unplug at once, and check the regulator's part number and feedback resistors."],
                highlight: [reference(red), reference(black)], optional: true
            ))
        }
        return steps
    }

    // MARK: Wording

    /// References in reading order: R2 before R10.
    static func natural(_ a: String, _ b: String) -> Bool {
        func key(_ text: String) -> (String, Int, String) {
            let letters = String(text.prefix { !$0.isNumber })
            let rest = text.dropFirst(letters.count)
            let digits = rest.prefix { $0.isNumber }
            return (letters, Int(digits) ?? -1, String(rest.dropFirst(digits.count)))
        }
        return key(a) < key(b)
    }

    static func list(_ items: [String]) -> String {
        switch items.count {
        case 0: ""
        case 1: items[0]
        default: items.dropLast().joined(separator: ", ") + " and " + items.last!
        }
    }
}

/// Component values: reading them, and showing them as a meter does.
enum Values {
    /// Ohms in "4.7k", "4k7", "10 kΩ", "100R", "1M".
    static func ohms(_ value: String) -> Double? {
        // The value itself, without a tolerance or power after it: "12k 1%".
        var text = value.replacingOccurrences(of: "Ω", with: "").lowercased().replacingOccurrences(of: "ω", with: "").replacingOccurrences(of: "ohms", with: "").replacingOccurrences(of: "ohm", with: "")
        text = text.replacing(/^\s*([0-9.]+)\s+([rkm])\b/) { "\($0.output.1)\($0.output.2)" }
        text = String(text.split(whereSeparator: \.isWhitespace).first ?? "")
        guard let match = text.firstMatch(of: /^([0-9]*\.?[0-9]+)?([rkm])?([0-9]+)?/), match.output.0.count > 0 else { return nil }
        let whole = Double(match.output.1.map(String.init) ?? "0") ?? 0
        let multiplier: Double = switch match.output.2.map(String.init) { case "k": 1e3; case "m": 1e6; default: 1 }
        let decimals = match.output.3.flatMap { Double("0." + $0) } ?? 0
        let ohms = (whole + decimals) * multiplier
        return ohms > 0 ? ohms : nil
    }

    /// Farads in "100nF", "100n", "4.7µF", "4u7", "10uF 25V", "22pF".
    static func farads(_ value: String) -> Double? {
        let text = value.replacingOccurrences(of: "μ", with: "u").replacingOccurrences(of: "µ", with: "u").replacingOccurrences(of: " ", with: "")
        guard let match = text.firstMatch(of: /([0-9]*\.?[0-9]+)([pnumPNUM])([0-9]*)/) else { return nil }
        let whole = Double(match.output.1) ?? 0
        let decimals = match.output.3.isEmpty ? 0 : (Double("0." + match.output.3) ?? 0)
        let multiplier: Double = switch match.output.2.lowercased() { case "p": 1e-12; case "n": 1e-9; case "u": 1e-6; default: 1e-3 }
        let farads = (whole + decimals) * multiplier
        return farads > 0 ? farads : nil
    }

    static func ohmsDisplay(_ ohms: Double) -> (String, String) {
        if ohms < 1_000 { return (three(ohms), "Ω") }
        if ohms < 1_000_000 { return (three(ohms / 1_000), "kΩ") }
        return (three(ohms / 1_000_000), "MΩ")
    }

    static func faradsDisplay(_ farads: Double) -> (String, String) {
        if farads < 1e-6 { return (three(farads * 1e9), "nF") }
        return (three(farads * 1e6), "µF")
    }

    /// `value` with `digits` decimals (String(format:) isn't usable on
    /// every platform the engine runs on).
    static func fixed(_ value: Double, _ digits: Int) -> String {
        var scale = 1
        for _ in 0..<digits { scale *= 10 }
        let scaled = Int((abs(value) * Double(scale)).rounded())
        let sign = value < 0 && scaled > 0 ? "-" : ""
        guard digits > 0 else { return sign + String(scaled) }
        let fraction = String(scaled % scale)
        return sign + String(scaled / scale) + "." + String(repeating: "0", count: digits - fraction.count) + fraction
    }

    /// Three significant figures, as a meter shows them: 4.70, 47.0, 470.
    static func three(_ value: Double) -> String {
        if value >= 100 { return fixed(value, 0) }
        if value >= 10 { return fixed(value, 1) }
        return fixed(value, 2)
    }

    static func volts(_ value: Double) -> String {
        value >= 10 ? fixed(value, 1) : fixed(value, 2)
    }

    /// The SMD resistor code: 472 for 4.7 kΩ, 4R7 for 4.7 Ω.
    static func code(_ ohms: Double) -> String {
        if ohms < 10 { return fixed(ohms, 1).replacingOccurrences(of: ".", with: "R") }
        var exponent = 0
        var mantissa = ohms
        while mantissa >= 100 { mantissa /= 10; exponent += 1 }
        return "\(Int(mantissa.rounded()))\(exponent)"
    }

    struct DiodeReading {
        var display: String
        var text: String
        var min: Double
        var max: Double
    }

    static func diodeKind(reference: String, value: String?, mpn: String?, footprint: String?) -> DiodeReading {
        let text = [reference, value ?? "", mpn ?? "", footprint ?? ""].joined(separator: " ").uppercased()
        if reference.uppercased().hasPrefix("LED") || text.contains("LED") {
            let note = " The LED may glow faintly; some meters can't light a blue, white or bright green one and show OL. Swapped: OL."
            // Before red: "infrared" has "red" in it.
            if text.contains("INFRARED") || text.contains("IR LED") || text.contains("940NM") || text.contains("850NM") { return DiodeReading(display: "1.20", text: "About 1.0–1.4 V (infrared: it gives no light you can see). Swapped: OL.", min: 0.9, max: 1.5) }
            if text.contains("WHITE") || text.contains("BLU") { return DiodeReading(display: "2.80", text: "About 2.6–3.2 V (blue or white)." + note, min: 2.4, max: 3.4) }
            if text.contains("GREEN") || text.contains("GRN") { return DiodeReading(display: "2.60", text: "About 1.9–3.0 V (green: older ones about 2 V, bright ones near 3 V)." + note, min: 1.8, max: 3.2) }
            if text.contains("YELLOW") || text.contains("AMBER") || text.contains("ORANGE") { return DiodeReading(display: "1.95", text: "About 1.8–2.2 V (yellow or orange)." + note, min: 1.7, max: 2.3) }
            if text.contains("RED") { return DiodeReading(display: "1.80", text: "About 1.6–2.1 V (red)." + note, min: 1.5, max: 2.2) }
            return DiodeReading(display: "2.0", text: "Between about 1.6 V (red) and 3 V (blue or white)." + note, min: 1.5, max: 3.4)
        }
        if ["SS1", "SS2", "SS3", "SS5", "BAT", "SB1", "SK1", "SK3", "MBR", "PMEG", "SCHOTTKY", "B5819", "1N58"].contains(where: text.contains) {
            return DiodeReading(display: "0.30", text: "Between about 0.15 and 0.45 V (a Schottky diode). Swapped: OL.", min: 0.12, max: 0.5)
        }
        if ["SMAJ", "SMBJ", "SMCJ", "TVS", "ESD", "USBLC", "PESD", "ZENER", "BZX", "MMSZ"].contains(where: text.contains) {
            return DiodeReading(display: "0.65", text: "About 0.6–0.8 V. Swapped: OL (a protection or Zener diode only conducts backwards well above the meter's voltage).", min: 0.5, max: 0.9)
        }
        return DiodeReading(display: "0.60", text: "Between about 0.5 and 0.8 V. Swapped: OL.", min: 0.45, max: 0.85)
    }
}
