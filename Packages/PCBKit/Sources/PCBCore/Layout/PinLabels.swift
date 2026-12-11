// Connector pin labels: the net each pin of a connector carries, printed
// beside the pin ("GND", "+5V", "SDA"), and "+" and "−" at a two-pin power or
// battery input, whose plugs don't all share one polarity.

extension Design {
    /// Connectors with more pads than this aren't labelled: there's rarely
    /// room, and a USB socket or a ribbon header has its pinout printed on
    /// what plugs into it.
    public static let pinLabelPadLimit = 8

    /// Space between a label and the courtyard it stands beside.
    static let pinLabelGap = Length.mm(0.2)

    /// Whether `part` is a connector to the labeller: its reference starts
    /// with J, or its footprint comes from KiCad's connector or terminal
    /// block libraries.
    public static func looksLikeConnector(_ part: Part) -> Bool {
        if part.reference.prefix(while: \.isLetter).uppercased() == "J" { return true }
        let library = part.library.footprint.split(separator: ":").first.map(String.init) ?? ""
        return library.hasPrefix("Connector") || library.hasPrefix("TerminalBlock")
    }

    /// Labels the pins of connectors with the nets they carry, replacing the
    /// labels made before (those the user changed or locked stay, and their
    /// pins aren't labelled again). Labels go just outside the courtyard
    /// beside their pins, on the part's side, clear of pads, other parts,
    /// mounting holes and other text, and on the board; a pin with no room
    /// is left out. The same board always gets the same labels.
    ///
    /// - Parameters:
    ///   - parts: The parts to label; nil for every connector on the board.
    ///   - isConnector: Counts more parts as connectors, e.g. by their
    ///     library category.
    /// - Returns: How many labels there are now on those parts' pins.
    @discardableResult
    public mutating func labelConnectorPins(parts ids: Set<ID<Part>>? = nil, isConnector: ((Part) -> Bool)? = nil) -> Int {
        let connectors = parts.filter { part in
            (ids?.contains(part.id) ?? true) && (Self.looksLikeConnector(part) || isConnector?(part) == true)
        }
        guard !connectors.isEmpty else { return 0 }
        let chosen = Set(connectors.map(\.id))
        texts.removeAll { text in
            text.origin == .ai && !text.locked && text.pin.map { chosen.contains($0.part) } == true
        }
        var obstacles = LabelObstacles(design: self)
        var count = 0
        for part in connectors {
            let kept = Set(texts.compactMap { $0.pin?.part == part.id ? $0.pin : nil })
            for label in pinLabels(for: part, skipping: kept, obstacles: obstacles) {
                texts.append(label)
                obstacles.texts.append((label.bounds, label.side))
                count += 1
            }
            count += kept.count
        }
        return count
    }

    /// The label for a pin on `net`, or nil when its name says nothing: one
    /// the editor made up ("N7") or KiCad did ("Net-(J1-Pad1)"). Ground is
    /// "GND"; prefixes such as "NET_" and a sheet path ("/power/") go.
    public static func pinLabel(for net: Net) -> String? {
        if isGround(net) { return "GND" }
        var name = net.name.trimmingCharacters(in: .whitespaces)
        if name.hasPrefix("/"), let last = name.split(separator: "/").last { name = String(last) }
        if name.hasPrefix("Net-(") { return nil }
        let upper = name.uppercased()
        if upper.hasPrefix("NET_") || upper.hasPrefix("NET-") { name = String(name.dropFirst(4)) }
        if name.first == "N", name.count > 1, name.dropFirst().allSatisfy(\.isNumber) { return nil }
        return name.isEmpty ? nil : name
    }

    static func isGround(_ net: Net) -> Bool {
        if net.netClass == .ground { return true }
        let upper = net.name.uppercased()
        return upper.contains("GND") || upper.hasPrefix("VSS") || upper == "0V"
    }

    /// The return of a power input: ground, or a battery's negative side
    /// ("BAT-") where a protection circuit keeps it apart from ground.
    static func isNegativeSide(_ net: Net) -> Bool {
        let upper = net.name.uppercased()
        return isGround(net) || upper.hasSuffix("-") || upper.hasSuffix("−") || upper.contains("NEG")
    }

    /// A supply above ground: a power rail or a battery's positive side.
    static func isPositiveSupply(_ net: Net) -> Bool {
        guard !isGround(net) else { return false }
        let upper = net.name.uppercased()
        if upper.hasPrefix("-") || upper.hasPrefix("−") || upper.hasPrefix("V-") || upper.hasSuffix("-") { return false }
        if net.netClass == .power || net.netClass == .highCurrent || upper.hasPrefix("+") || upper.hasSuffix("+") { return true }
        if (net.knownVoltage ?? 0) > 0 { return true }
        return ["BAT", "VIN", "VBUS", "VCC", "VDD", "VSYS", "PWR", "VMOT", "LIPO"].contains { upper.contains($0) }
    }

    /// The pads to label on `part` and what each says: one pad per pin
    /// number, on a net with a telling name. Empty when the part has too
    /// many pins to label.
    public func pinLabelTexts(for part: Part) -> [(pad: Pad, text: String)] {
        guard let footprint = footprint(of: part) else { return [] }
        var seen = Set<String>()
        let pads = footprint.pads.filter { $0.kind.hasCopper && !$0.number.isEmpty && seen.insert($0.number).inserted }
        guard pads.count <= Self.pinLabelPadLimit else { return [] }
        let netsByPin = netsByPin
        let nets = Dictionary(nets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let onNets = pads.compactMap { pad -> (Pad, Net)? in
            netsByPin[PinReference(part: part.id, pad: pad.number)].flatMap { nets[$0] }.map { (pad, $0) }
        }
        // A two-pin power input: plugs (LiPo packs above all) don't agree on
        // which pin is which, so the board says it plainly.
        if pads.count == 2, onNets.count == 2 {
            let (a, b) = (onNets[0], onNets[1])
            if Self.isNegativeSide(a.1), Self.isPositiveSupply(b.1) { return [(a.0, "−"), (b.0, "+")] }
            if Self.isNegativeSide(b.1), Self.isPositiveSupply(a.1) { return [(a.0, "+"), (b.0, "−")] }
        }
        let labels = onNets.compactMap { pad, net in Self.pinLabel(for: net).map { (pad, $0) } }
        return Self.droppingSharedPrefix(labels)
    }

    /// A connector whose every label starts the same way ("RELAY_COM",
    /// "RELAY_NO", "RELAY_NC") prints just what tells them apart ("COM",
    /// "NO", "NC"): shorter labels fit beside close pins.
    static func droppingSharedPrefix(_ labels: [(pad: Pad, text: String)]) -> [(pad: Pad, text: String)] {
        guard labels.count >= 2, let first = labels.first?.text else { return labels }
        var prefix = Substring(first)
        for label in labels.dropFirst() {
            prefix = prefix.prefix(zip(prefix, label.text).prefix(while: { $0 == $1 }).count)
        }
        // Up to the last separator, so a word isn't cut in half.
        guard let separator = prefix.lastIndex(where: { $0 == "_" || $0 == "-" || $0 == "." }) else { return labels }
        let cut = first.distance(from: first.startIndex, to: separator) + 1
        guard labels.allSatisfy({ $0.text.count > cut }) else { return labels }
        return labels.map { ($0.pad, String($0.text.dropFirst(cut))) }
    }

    /// Where each of `part`'s labels goes, given what's on the board.
    func pinLabels(for part: Part, skipping kept: Set<PinReference>, obstacles: LabelObstacles) -> [BoardText] {
        guard let courtyard = courtyard(of: part)?.bounds else { return [] }
        let side = part.placement.side
        let wanted = pinLabelTexts(for: part).filter { !kept.contains(PinReference(part: part.id, pad: $0.pad.number)) }
        guard !wanted.isEmpty else { return [] }
        let boardCenter = board.bounds.center

        // Each pin's sides of the courtyard, nearest first; on a tie, the
        // one facing into the board.
        var pins = wanted.map { pad, text in
            let center = part.placement.apply(to: pad.position)
            let distances: [(LabelSide, Length)] = [
                (.left, center.x - courtyard.min.x), (.right, courtyard.max.x - center.x),
                (.bottom, center.y - courtyard.min.y), (.top, courtyard.max.y - center.y),
            ]
            let nearest = distances.map(\.1).min() ?? .zero
            let sides = distances
                .filter { $0.1 <= nearest + .mm(1) }
                .sorted { first, second in
                    if (first.1 - second.1).magnitude > .mm(0.05) { return first.1 < second.1 }
                    return first.0.outward(from: courtyard, at: center).distance(to: boardCenter) < second.0.outward(from: courtyard, at: center).distance(to: boardCenter)
                }
                .map(\.0)
            return (pin: PinReference(part: part.id, pad: pad.number), center: center, text: text, sides: sides)
        }
        // The labels keep to one side where their pins allow: the end pins
        // of a header are as near its ends as its sides.
        let order: [LabelSide] = [.left, .right, .bottom, .top]
        let firstChoices = Dictionary(grouping: pins.compactMap(\.sides.first), by: { $0 }).mapValues(\.count)
        if let common = order.max(by: { firstChoices[$0, default: 0] < firstChoices[$1, default: 0] }) {
            for index in pins.indices where pins[index].sides.contains(common) {
                pins[index].sides = [common] + pins[index].sides.filter { $0 != common }
            }
        }

        // Labels above and below a row of pins stand upright when they'd
        // run into each other lying down.
        var upright: [LabelSide: Bool] = [:]
        for labelSide in [LabelSide.top, .bottom] {
            let row = pins.filter { $0.sides.first == labelSide }.sorted { $0.center.x < $1.center.x }
            let widest = row.map { BoardText(text: $0.text, position: .zero, side: side).bounds.width }.max() ?? .zero
            let closest = zip(row, row.dropFirst()).map { $1.center.x - $0.center.x }.min()
            upright[labelSide] = closest.map { widest + .mm(0.2) > $0 } ?? false
        }

        var obstacles = obstacles
        var labels: [BoardText] = []
        let padCenters = self.padCenters(of: part)
        for pin in pins {
            // The nearest sides first, as chosen; then, when they're full,
            // the others, lying down and standing up. Each is level with
            // its pin, so it still reads as that pin's; never past another
            // pin of the row, where it would read as that one's.
            var tries = pin.sides.map { side in (side, (side == .top || side == .bottom) && upright[side] == true) }
            for labelSide in order.sorted(by: { pin.sides.contains($0) && !pin.sides.contains($1) }) {
                for standing in [false, true] where !tries.contains(where: { $0 == (labelSide, standing) }) {
                    if standing && (labelSide == .left || labelSide == .right) { continue }
                    tries.append((labelSide, standing))
                }
            }
            // Last, standing up beside an end pin, where lying down it would
            // run off the board or into a part.
            for labelSide in [LabelSide.left, .right] { tries.append((labelSide, true)) }
            tries.removeAll { !Self.isOutermost(pin.center, toward: $0.0, among: padCenters) }
            // The net's whole name; where that doesn't fit, its last word
            // ("RELAY_IN" → "IN") when no other pin here says the same.
            placing: for text in [pin.text] + Self.shortened(pin.text, among: pins.map(\.text)) {
                for (labelSide, standing) in tries {
                    let label = Self.pinLabel(text, for: pin.pin, at: pin.center, on: labelSide, standing: standing, outside: courtyard, side: side)
                    guard !Self.spansAnotherPin(label.bounds, of: pin.center, among: padCenters),
                          obstacles.isClear(label.bounds, side: side, besides: part.id) else { continue }
                    labels.append(label)
                    obstacles.texts.append((label.bounds, side))
                    break placing
                }
            }
        }
        return labels
    }

    /// A shorter label for a pin whose whole net name has no room: the part
    /// after the last separator, when it's a word of two or more letters
    /// that no other label in `labels` ends with or is.
    static func shortened(_ text: String, among labels: [String]) -> [String] {
        guard let separator = text.lastIndex(where: { $0 == "_" || $0 == "-" || $0 == "." }) else { return [] }
        let tail = String(text[text.index(after: separator)...])
        guard tail.count >= 2, tail.contains(where: \.isLetter) else { return [] }
        let others = labels.filter { $0 != text }
        guard !others.contains(where: { $0 == tail || $0.hasSuffix(tail) }) else { return [] }
        return [tail]
    }

    /// A pin's label on `labelSide` of the part's courtyard, just outside
    /// it and level with the pin.
    static func pinLabel(_ text: String, for pin: PinReference, at center: Point, on labelSide: LabelSide, standing: Bool, outside courtyard: Rect, side: BoardSide) -> BoardText {
        var label = BoardText(text: text, position: center, rotation: standing ? .degrees(90) : .zero, side: side, origin: .ai, pin: pin)
        let box = label.bounds
        let gap = pinLabelGap
        let shift: Point = switch labelSide {
        case .left: Point(x: courtyard.min.x - gap - box.max.x, y: .zero)
        case .right: Point(x: courtyard.max.x + gap - box.min.x, y: .zero)
        case .bottom: Point(x: .zero, y: courtyard.min.y - gap - box.max.y)
        case .top: Point(x: .zero, y: courtyard.max.y + gap - box.min.y)
        }
        label.position = label.position + shift
        return label
    }

    /// Where the part's copper pads are on the board.
    func padCenters(of part: Part) -> [Point] {
        (footprint(of: part)?.pads ?? []).filter(\.kind.hasCopper).map { part.placement.apply(to: $0.position) }
    }

    /// Whether no other pad of the part lies past the pin at `center`
    /// toward `side`, in line with it: a label there is beside this pin
    /// alone.
    static func isOutermost(_ center: Point, toward side: LabelSide, among pads: [Point]) -> Bool {
        let along = Length.mm(0.5), across = Length.mm(1.2)
        return !pads.contains { other in
            let d = other - center
            return switch side {
            case .left: d.x < -along && d.y.magnitude < across
            case .right: d.x > along && d.y.magnitude < across
            case .bottom: d.y < -along && d.x.magnitude < across
            case .top: d.y > along && d.x.magnitude < across
            }
        }
    }

    /// Whether a label beside the pin at `center` reaches level with
    /// another pin in line with it (standing beside a row that runs the
    /// same way, it would read as that pin's too).
    static func spansAnotherPin(_ box: Rect, of center: Point, among pads: [Point]) -> Bool {
        let inLine = Length.mm(1.2)
        return pads.contains { other in
            guard other.distance(to: center) > .mm(0.1) else { return false }
            let d = other - center
            if d.x.magnitude < inLine { return other.y > box.min.y && other.y < box.max.y }
            if d.y.magnitude < inLine { return other.x > box.min.x && other.x < box.max.x }
            return false
        }
    }

    /// Before routing: where a connector's pin labels won't fit beside
    /// their pins because the AI's small parts sit there, those parts move
    /// to the nearest free spot (within 8 mm), keeping clear of the labels'
    /// places, when the placement is no worse for it. Returns the parts
    /// that moved.
    @discardableResult
    public mutating func makeRoomForPinLabels() -> [String] {
        var moved: [String] = []
        for connector in parts where Self.looksLikeConnector(connector) && connector.origin == .ai {
            let wanted = pinLabelTexts(for: connector)
            guard !wanted.isEmpty, let courtyard = courtyard(of: connector)?.bounds else { continue }
            func placedCount(_ design: Design) -> Int {
                var bare = design
                bare.texts.removeAll { $0.pin?.part == connector.id && $0.origin == .ai && !$0.locked }
                return bare.pinLabels(for: connector, skipping: [], obstacles: LabelObstacles(design: bare)).count
            }
            let before = placedCount(self)
            guard before < wanted.count else { continue }
            var bare = self
            bare.texts.removeAll { $0.pin?.part == connector.id && $0.origin == .ai && !$0.locked }
            let obstacles = LabelObstacles(design: bare)
            let placed = bare.pinLabels(for: connector, skipping: [], obstacles: obstacles)
            let padCenters = self.padCenters(of: connector)
            // The board without the parts that could move aside: their
            // courtyards and pads don't count against a label's place.
            let canMove = { (part: Part) in part.id != connector.id && part.origin == .ai && !part.locked && !Self.looksLikeConnector(part) }
            var stripped = bare
            stripped.parts.removeAll(where: canMove)
            let movableGone = LabelObstacles(design: stripped)
            // For each label that found no room: its place beside its pin,
            // on the board and clear of pads, holes and text, with only parts
            // in the way. The nearest side first.
            var boxes: [Rect] = placed.map(\.bounds)
            for (pad, text) in wanted where !placed.contains(where: { $0.pin?.pad == pad.number }) {
                let center = connector.placement.apply(to: pad.position)
                let sides: [LabelSide] = [.left, .right, .bottom, .top]
                    .filter { Self.isOutermost(center, toward: $0, among: padCenters) }
                    .sorted { first, second in
                        func reach(_ s: LabelSide) -> Length {
                            switch s {
                            case .left: center.x - courtyard.min.x
                            case .right: courtyard.max.x - center.x
                            case .bottom: center.y - courtyard.min.y
                            case .top: courtyard.max.y - center.y
                            }
                        }
                        return reach(first) < reach(second)
                    }
                let pin = PinReference(part: connector.id, pad: pad.number)
                var withoutParts = movableGone
                withoutParts.texts.append(contentsOf: boxes.map { ($0, connector.placement.side) })
                // Lying down first, then standing up.
                let tries = [false, true].flatMap { standing in sides.map { ($0, standing) } }
                for (labelSide, standing) in tries {
                    let label = Self.pinLabel(text, for: pin, at: center, on: labelSide, standing: standing, outside: courtyard, side: connector.placement.side)
                    if !Self.spansAnotherPin(label.bounds, of: center, among: padCenters), withoutParts.isClear(label.bounds, side: connector.placement.side, besides: connector.id) {
                        boxes.append(label.bounds)
                        break
                    }
                }
            }
            let inTheWay = Set(boxes.flatMap { obstacles.parts(under: $0, side: connector.placement.side) }).subtracting([connector.id])
            let movable = parts.indices.filter { inTheWay.contains(parts[$0].id) }
            guard !movable.isEmpty, movable.count <= 3,
                  movable.allSatisfy({ parts[$0].origin == .ai && !parts[$0].locked && !Self.looksLikeConnector(parts[$0]) }) else { continue }
            var trial = self
            let margin = Length.mm(0.3)
            let keepClear = boxes.map { Rect($0.min - Point(x: margin, y: margin), $0.max + Point(x: margin, y: margin)) }
            var fitted = true
            for index in movable {
                guard let footprint = trial.footprint(of: trial.parts[index]) else { fitted = false; break }
                let rest = trial.parts.indices.filter { $0 != index }.map { trial.parts[$0] }
                let occupied = Arranger.obstacles(of: rest, in: trial)
                let avoid = (connector.placement.side == .top ? occupied.top : occupied.back) + keepClear
                let item = Arranger.Item(footprint: footprint, anchor: .point(trial.parts[index].placement.position), rotation: trial.parts[index].placement.rotation, side: trial.parts[index].placement.side)
                guard let spot = Arranger.fit(item, on: trial.board, avoiding: avoid), spot.side == trial.parts[index].placement.side,
                      spot.position.distance(to: parts[index].placement.position) <= .mm(8) else { fitted = false; break }
                trial.parts[index].placement = spot
            }
            guard fitted, trial.placementIssues().count <= placementIssues().count, placedCount(trial) > before else { continue }
            parts = trial.parts
            moved += movable.map { parts[$0].reference }
        }
        return moved
    }

    /// Where to put `text` beside a part, clear of everything else: below
    /// it, above, right or left. Nil when there's no room on any side.
    public func freeTextPosition(for text: BoardText, beside partID: ID<Part>) -> Point? {
        guard let part = part(partID), let courtyard = courtyard(of: part)?.bounds else { return nil }
        let obstacles = LabelObstacles(design: self)
        var candidate = text
        candidate.position = courtyard.center
        let box = candidate.bounds
        let gap = Self.pinLabelGap
        let shifts = [
            Point(x: .zero, y: courtyard.min.y - gap - box.max.y),
            Point(x: .zero, y: courtyard.max.y + gap - box.min.y),
            Point(x: courtyard.max.x + gap - box.min.x, y: .zero),
            Point(x: courtyard.min.x - gap - box.max.x, y: .zero),
        ]
        for shift in shifts {
            candidate.position = courtyard.center + shift
            if obstacles.isClear(candidate.bounds, side: text.side, besides: partID) { return candidate.position }
        }
        return nil
    }

    /// The parts on `text`'s side whose courtyards it runs into: printed
    /// there, it would be hidden under the part once the board is built.
    public func partsUnder(_ text: BoardText) -> [ID<Part>] {
        LabelObstacles(design: self).parts(under: text.bounds, side: text.side)
    }

    /// Moves a text that's past the edge, over pads, under a part or over
    /// other text to the nearest clear spot: beside its pin's part for a pin
    /// label (nowhere else), else beside the nearest part with room. False
    /// if there's none.
    @discardableResult
    public mutating func moveTextClear(_ id: ID<BoardText>) -> Bool {
        guard let index = texts.firstIndex(where: { $0.id == id }) else { return false }
        let text = texts[index]
        var others = self
        others.texts.remove(at: index)
        let distance = { (part: Part) -> Double in
            let offset = part.placement.position - text.position
            return offset.x.millimeters * offset.x.millimeters + offset.y.millimeters * offset.y.millimeters
        }
        var candidates = parts.filter { $0.placement.side == text.side }.sorted { distance($0) < distance($1) } + parts.filter { $0.placement.side != text.side }
        // A pin's label means nothing away from its pin.
        if let owner = text.pin?.part { candidates = candidates.filter { $0.id == owner } }
        for part in candidates {
            if let position = others.freeTextPosition(for: text, beside: part.id) {
                texts[index].position = position
                return true
            }
        }
        return false
    }

    /// Moves the AI's notes that layout left past the board edge, over pads,
    /// under a part or over other text (the AI prints them before the parts settle and
    /// the pin labels go in) beside the nearest
    /// part with room for them. A note with nowhere better to go stays, and
    /// the text check reports it. Returns how many moved.
    @discardableResult
    public mutating func moveAINotesClear() -> Int {
        var moved = 0
        for index in texts.indices where texts[index].origin == .ai && texts[index].pin == nil && !texts[index].locked {
            let note = texts[index]
            var others = self
            others.texts.remove(at: index)
            let obstacles = LabelObstacles(design: others)
            guard obstacles.spoils(note.bounds, side: note.side) || !obstacles.parts(under: note.bounds, side: note.side).isEmpty else { continue }
            let distance = { (part: Part) -> Double in
                let offset = part.placement.position - note.position
                return offset.x.millimeters * offset.x.millimeters + offset.y.millimeters * offset.y.millimeters
            }
            for part in parts.sorted(by: { distance($0) < distance($1) }) {
                if let position = others.freeTextPosition(for: note, beside: part.id) {
                    texts[index].position = position
                    moved += 1
                    break
                }
            }
        }
        return moved
    }

    /// After parts move or the board changes, the AI's notes that ended up
    /// under a part, over pads or past the edge move beside the nearest part
    /// with room, as after Wire & Route. The user's text, and a note the user
    /// moved themselves, stay where they are.
    mutating func keepAINotesClear(previous: Design) {
        guard texts.contains(where: { $0.origin == .ai && !$0.locked && $0.pin == nil }) else { return }
        guard parts.map(\.placement) != previous.parts.map(\.placement) || board != previous.board else { return }
        moveAINotesClear()
    }

    /// Keeps connector labels with their pins after an edit: a labelled
    /// part that moved, whose pins' nets changed, or whose labels another
    /// part now covers, is labelled again, and a deleted part's labels go.
    mutating func maintainPinLabels(previous: Design) {
        guard texts.contains(where: { $0.pin != nil }) else { return }
        let partIDs = Set(parts.map(\.id))
        texts.removeAll { text in text.pin.map { !partIDs.contains($0.part) } ?? false }

        let labelled = Set(texts.compactMap { $0.origin == .ai && !$0.locked ? $0.pin?.part : nil })
        guard !labelled.isEmpty else { return }
        let before = Dictionary(previous.parts.map { ($0.id, $0.placement) }, uniquingKeysWith: { first, _ in first })
        var stale = Set(parts.filter { labelled.contains($0.id) && before[$0.id] != $0.placement }.map(\.id))
        if previous.nets != nets {
            let labels = { (design: Design) in
                Dictionary(design.parts.filter { labelled.contains($0.id) }.map { ($0.id, design.pinLabelTexts(for: $0).map { "\($0.pad.number)=\($0.text)" }) }, uniquingKeysWith: { first, _ in first })
            }
            let (old, new) = (labels(previous), labels(self))
            stale.formUnion(labelled.filter { old[$0] != new[$0] })
        }
        if !stale.isEmpty { labelConnectorPins(parts: stale, isConnector: { _ in true }) }

        // A part put down over a label would hide it once built: the
        // connector is labelled again, but only when every label finds a
        // clear spot. Otherwise the label stays, and the text check says
        // it's covered until something moves, rather than it quietly going.
        var covered: Set<ID<Part>> = []
        for text in texts where text.origin == .ai && !text.locked {
            guard let part = text.pin?.part, labelled.contains(part), !stale.contains(part) else { continue }
            if partsUnder(text).contains(where: { $0 != part }) { covered.insert(part) }
        }
        for part in covered.sorted(by: { $0.rawValue.uuidString < $1.rawValue.uuidString }) {
            let count = { (design: Design) in design.texts.filter { $0.pin?.part == part }.count }
            var trial = self
            trial.labelConnectorPins(parts: [part], isConnector: { _ in true })
            if count(trial) >= count(self) { texts = trial.texts }
        }
    }
}

/// A side of a part's courtyard a label can stand beside.
enum LabelSide: Hashable {
    case left, right, bottom, top

    /// The point on this side of `courtyard` level with `center`.
    func outward(from courtyard: Rect, at center: Point) -> Point {
        switch self {
        case .left: Point(x: courtyard.min.x, y: center.y)
        case .right: Point(x: courtyard.max.x, y: center.y)
        case .bottom: Point(x: center.x, y: courtyard.min.y)
        case .top: Point(x: center.x, y: courtyard.max.y)
        }
    }
}

/// What board text keeps clear of.
struct LabelObstacles {
    /// Exposed copper, a little enlarged: fabs clip silkscreen off it.
    var pads: [(bounds: Rect, top: Bool, bottom: Bool)]
    var courtyards: [(part: ID<Part>, side: BoardSide, contour: Contour, bounds: Rect)]
    var holes: [(center: Point, radius: Length)]
    var texts: [(bounds: Rect, side: BoardSide)]
    let outline: Contour
    let cutouts: [Contour]

    /// Silkscreen keeps this far from copper and the board edge.
    static let margin = Length.mm(0.1)

    init(design: Design) {
        let bottom = CopperLayer.bottom(of: design.board.stackup)
        let margin = Self.margin
        pads = design.padInstances().map { pad in
            let box = pad.contour.bounds
            return (Rect(Point(x: box.min.x - margin, y: box.min.y - margin), Point(x: box.max.x + margin, y: box.max.y + margin)), pad.layers.contains(.top), pad.layers.contains(bottom))
        }
        // A part that's only copper (wire pads, a test point) hides
        // nothing; its pads are kept clear above.
        courtyards = design.parts.compactMap { part in
            guard design.footprint(of: part)?.isBareCopper != true else { return nil }
            return design.courtyard(of: part).map { (part.id, part.placement.side, $0, $0.bounds) }
        }
        holes = design.board.holes.map { ($0.position, $0.keepoutDiameter / 2) }
        texts = design.texts.map { ($0.bounds, $0.side) }
        outline = design.board.outline.contour
        cutouts = design.board.cutouts
    }

    /// Whether text covering `box` on `side` would be printed cut short or
    /// unreadable: past the board edge, over a cutout, over exposed pads or
    /// over other text.
    func spoils(_ box: Rect, side: BoardSide) -> Bool {
        let shape = Contour.rectangle(box)
        if !outline.encloses(shape) || cutouts.contains(where: { $0.intersects(shape) }) { return true }
        if texts.contains(where: { $0.side == side && rectanglesOverlap($0.bounds, box) }) { return true }
        return pads.contains { ($0.top && side == .top || $0.bottom && side == .bottom) && rectanglesOverlap($0.bounds, box) }
    }

    /// The parts on `side` whose courtyards `box` runs into.
    func parts(under box: Rect, side: BoardSide) -> [ID<Part>] {
        courtyards.filter { $0.side == side && rectanglesOverlap($0.bounds, box) && $0.contour.intersects(.rectangle(box)) }.map(\.part)
    }

    /// Whether text covering `box` on `side` is clear of everything, the
    /// part it belongs beside apart.
    func isClear(_ box: Rect, side: BoardSide, besides part: ID<Part>?) -> Bool {
        let margin = Self.margin
        let grown = Rect(Point(x: box.min.x - margin, y: box.min.y - margin), Point(x: box.max.x + margin, y: box.max.y + margin))
        let shape = Contour.rectangle(grown)
        guard outline.encloses(shape), !cutouts.contains(where: { $0.intersects(shape) }) else { return false }
        if pads.contains(where: { ($0.top && side == .top || $0.bottom && side == .bottom) && rectanglesOverlap($0.bounds, box) }) { return false }
        if texts.contains(where: { $0.side == side && rectanglesOverlap($0.bounds, grown) }) { return false }
        for hole in holes where rectanglesOverlap(Rect(hole.center - Point(x: hole.radius, y: hole.radius), hole.center + Point(x: hole.radius, y: hole.radius)), box) {
            if Contour.circle(center: hole.center, radius: hole.radius).intersects(.rectangle(box)) { return false }
        }
        for courtyard in courtyards where courtyard.part != part && courtyard.side == side && rectanglesOverlap(courtyard.bounds, box) {
            if courtyard.contour.intersects(.rectangle(box)) { return false }
        }
        return true
    }
}

/// Whether two rectangles share area (touching doesn't count).
private func rectanglesOverlap(_ a: Rect, _ b: Rect) -> Bool {
    a.min.x < b.max.x && b.min.x < a.max.x && a.min.y < b.max.y && b.min.y < a.max.y
}
