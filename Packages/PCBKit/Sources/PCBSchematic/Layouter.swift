import PCBCore

/// Lays out blocks: each main part in the middle, its helpers beside the pins
/// they serve.
///
/// The main symbol stays in its library orientation, which already puts
/// inputs left, outputs right, supplies on top and ground below. Every pin
/// then gets one of:
/// - a *cell*: the support parts on that pin's net, hanging off a short bus
///   wire that leaves the pin (pull-ups above the bus with a supply symbol,
///   capacitors and buttons below it with a ground symbol, a series part
///   inline with the bus and whatever follows it on the next net);
/// - a power symbol, when the pin is on a supply or ground net;
/// - a net label, when the net continues elsewhere;
/// - a no-connect flag, or nothing.
///
/// Cells on the left and right are stacked so they never overlap; one that
/// can't sit level with its pin is reached by a Z-shaped wire, with the
/// vertical runs nested so wires never cross. Cells on the top and bottom
/// edges sit above or below everything else, reached by a straight riser.
final class Layouter {
    static let gap = Length.mm(2.54)
    /// How far a column of support cells may run below the chip it serves
    /// before the rest wrap into another column (or half the chip's height,
    /// if that's more).
    static let overhang = Length.mm(15.24)
    static let pitch = Length.mm(2.54)

    let context: SchematicContext
    /// The label kind for a signal net: global when it crosses blocks.
    let signalLabelKind: (ID<Net>) -> NetLabel.Kind
    /// Units the user placed by hand; laid out separately.
    let fixedUnits: Set<UnitKey>
    /// Parts already drawn.
    var placed: Set<ID<Part>> = []
    /// Support parts of the cluster being laid out.
    var available: Set<ID<Part>> = []
    /// Capacitors assigned to a supply pin, keyed by the pin's unit and position.
    var powerAssignments: [TerminalKey: [ID<Part>]] = [:]

    struct TerminalKey: Hashable {
        var unit: UnitKey
        var local: Point
    }

    init(context: SchematicContext, signalLabelKind: @escaping (ID<Net>) -> NetLabel.Kind, fixedUnits: Set<UnitKey>) {
        self.context = context
        self.signalLabelKind = signalLabelKind
        self.fixedUnits = fixedUnits
    }

    // MARK: - Blocks

    /// The tallest block content that still fits an A3 page.
    static let maxBlockHeight = Length.mm(230)
    static let maxRowWidth = Length.mm(360)

    /// A block's content and frame, in block coordinates. A block of many
    /// identical mains too big for one page is split into several, each with
    /// the clusters it holds.
    func block(_ plan: BlockPlan) -> [(fragment: Fragment, frame: Rect, clusters: [BlockPlan.Cluster])] {
        var result: [(fragment: Fragment, frame: Rect, clusters: [BlockPlan.Cluster])] = []
        var fragment = Fragment()
        var members: [BlockPlan.Cluster] = []
        var x = Length.zero
        var rowTop = Length.zero
        var rowBottom = Length.zero
        func finish() {
            if let frame = Self.frame(around: fragment) {
                result.append((fragment, frame, members))
            }
            fragment = Fragment()
            members = []
            (x, rowTop, rowBottom) = (.zero, .zero, .zero)
        }
        for cluster in plan.clusters {
            var piece = self.cluster(cluster)
            guard let bounds = piece.bounds else { continue }
            if x > .zero && x + bounds.width > Self.maxRowWidth {
                x = .zero
                rowTop = (rowBottom - Self.gap * 2).snappedDown
                if -rowTop + bounds.height > Self.maxBlockHeight {
                    finish()
                }
            }
            piece.translate(by: Point(x: (x - bounds.min.x).snappedUp, y: (rowTop - bounds.max.y).snappedDown))
            let moved = piece.bounds!
            x = (moved.max.x + Self.gap * 3).snappedUp
            rowBottom = min(rowBottom, moved.min.y)
            fragment.merge(piece)
            members.append(cluster)
        }
        finish()
        return result
    }

    /// The block's frame: its content with a margin, and room for the title.
    static func frame(around fragment: Fragment) -> Rect? {
        guard let bounds = fragment.bounds else { return nil }
        let padding = gap
        let titleSpace = TextMetrics.lineHeight * 2
        return Rect(
            Point(x: (bounds.min.x - padding).snappedDown, y: (bounds.min.y - padding).snappedDown),
            Point(x: (bounds.max.x + padding).snappedUp, y: (bounds.max.y + padding + titleSpace).snappedUp)
        )
    }

    /// A main part with its support parts.
    func cluster(_ cluster: BlockPlan.Cluster) -> Fragment {
        available = Set(cluster.supports.filter { !isFullyFixed($0) })
        let units = (context.units[cluster.main] ?? []).filter { !fixedUnits.contains(UnitKey(part: cluster.main, unit: $0)) }
        assignDecoupling(main: cluster.main, units: units, supports: cluster.supports)

        var fragment = Fragment()
        for unit in units {
            var piece = unitLayout(part: cluster.main, unit: unit)
            guard let bounds = piece.bounds else { continue }
            if let current = fragment.bounds {
                piece.translate(by: Point(x: (current.max.x + Self.gap * 2 - bounds.min.x).snappedUp, y: .zero))
            }
            fragment.merge(piece)
        }
        placed.insert(cluster.main)

        let loose = cluster.supports.filter { available.contains($0) && !placed.contains($0) }
        if !loose.isEmpty {
            var piece = looseLayout(loose)
            if let bounds = piece.bounds {
                if let current = fragment.bounds {
                    piece.translate(by: Point(
                        x: (current.min.x - bounds.min.x).snappedUp,
                        y: (current.min.y - Self.gap * 2 - bounds.max.y).snappedDown
                    ))
                }
                fragment.merge(piece)
            }
        }
        available = []
        return fragment
    }

    func isFullyFixed(_ part: ID<Part>) -> Bool {
        let units = context.units[part] ?? []
        return !units.isEmpty && units.allSatisfy { fixedUnits.contains(UnitKey(part: part, unit: $0)) }
    }

    /// Hands each decoupling capacitor to a supply pin on its net, spreading
    /// them over the pins when the IC has several.
    func assignDecoupling(main: ID<Part>, units: [Int], supports: [ID<Part>]) {
        powerAssignments = [:]
        var pinsByNet: [ID<Net>: [TerminalKey]] = [:]
        for unit in units {
            let key = UnitKey(part: main, unit: unit)
            for terminal in orderedTerminals(key) {
                guard let net = terminal.net, context.kind(net) == .supply else { continue }
                pinsByNet[net, default: []].append(TerminalKey(unit: key, local: terminal.local))
            }
        }
        var counters: [ID<Net>: Int] = [:]
        for support in supports where available.contains(support) {
            guard let terminals = context.twoTerminals(support) else { continue }
            let nets = terminals.compactMap(\.net)
            guard nets.count == 2, nets.allSatisfy({ context.kind($0).isPower }) else { continue }
            guard let net = nets.first(where: { context.kind($0) == .supply && pinsByNet[$0] != nil }), let pins = pinsByNet[net] else { continue }
            let index = counters[net, default: 0]
            counters[net] = index + 1
            powerAssignments[pins[index % pins.count], default: []].append(support)
        }
    }

    // MARK: - Units

    /// A unit's terminals: left side top to bottom, right side, bottom edge
    /// left to right, then top edge.
    func orderedTerminals(_ key: UnitKey) -> [Terminal] {
        let terminals = context.terminals[key] ?? []
        let sideRank: [Direction: Int] = [.left: 0, .right: 1, .down: 2, .up: 3]
        return terminals.enumerated().sorted { a, b in
            let (oa, ob) = (Direction(a.element.orientation).opposite, Direction(b.element.orientation).opposite)
            if oa != ob { return sideRank[oa]! < sideRank[ob]! }
            if oa.isHorizontal {
                if a.element.local.y != b.element.local.y { return a.element.local.y > b.element.local.y }
            } else if a.element.local.x != b.element.local.x {
                return a.element.local.x < b.element.local.x
            }
            return a.offset < b.offset
        }.map(\.element)
    }

    func unitLayout(part: ID<Part>, unit: Int) -> Fragment {
        let symbol = context.symbol(part)
        let key = UnitKey(part: part, unit: unit)
        var main = PlacedSymbol(part: part, unit: unit, position: .zero, referenceText: FieldText(position: .zero))
        var fragment = Fragment()
        let outline = SymbolGeometry.outline(of: symbol, placed: main)
        fragment.boxes.append(outline)

        struct SideCell {
            var end: Point
            var net: ID<Net>
            var cell: Fragment
        }
        let body = SymbolGeometry.body(of: symbol, placed: main)
        var sideCells: [Direction: [SideCell]] = [:]
        for terminal in orderedTerminals(key) {
            let end = main.apply(to: terminal.local)
            let outward = main.apply(to: Direction(terminal.orientation)).opposite
            if let net = terminal.net {
                var candidates: [ID<Part>] = []
                switch context.kind(net) {
                case .signal:
                    candidates = context.parts(on: net).filter { available.contains($0) && !placed.contains($0) }
                case .supply:
                    candidates = powerAssignments[TerminalKey(unit: key, local: terminal.local)] ?? []
                case .ground:
                    break
                }
                let forward: Direction = outward.isHorizontal ? outward : .right
                if !candidates.isEmpty, let cell = cell(net: net, entryKeys: terminal.keys, candidates: candidates, forward: forward, startCursor: .zero, depth: 0) {
                    sideCells[outward, default: []].append(SideCell(end: end, net: net, cell: cell))
                    continue
                }
            }
            attach(terminal, at: end, outward: outward, group: terminal.keys, into: &fragment)
        }

        // Left and right: stack the cells top to bottom beyond the labels.
        // Cells that would run on far below the chip (a microcontroller with
        // a pull-up on every other pin) wrap into further columns beside it,
        // joined to their pins by labels, so the block stays about as tall as
        // the chip instead of growing a long tail.
        let lowest = (body.min.y - max(Self.overhang, body.height * 0.5)).snappedDown
        for side in [Direction.left, .right] {
            var cells = (sideCells[side] ?? []).sorted { $0.end.y > $1.end.y }
            guard !cells.isEmpty, let bounds = fragment.bounds else { continue }
            var entries: [Length] = []
            var previousBottom: Length?
            var overflow: [SideCell] = []
            for (index, cell) in cells.enumerated() {
                let cellBounds = cell.cell.bounds!
                var y = cell.end.y
                if let previousBottom {
                    y = min(y, (previousBottom - Self.gap - cellBounds.max.y).snappedDown)
                }
                if index > 0 && y + cellBounds.min.y < lowest {
                    overflow = Array(cells[index...])
                    cells = Array(cells[..<index])
                    break
                }
                entries.append(y)
                previousBottom = y + cellBounds.min.y
            }
            let shifted = cells.indices.filter { entries[$0] != cells[$0].end.y }
            let sign = side == .left ? -1 : 1
            let jogBase = side == .left ? (bounds.min.x - Self.gap).snappedDown : (bounds.max.x + Self.gap).snappedUp
            let entryX = jogBase + Self.pitch * (sign * shifted.count)
            // The topmost shifted cell gets the outermost jog, so the vertical
            // runs nest instead of crossing.
            var jogs: [Int: Length] = [:]
            for (order, index) in shifted.enumerated() {
                jogs[index] = jogBase + Self.pitch * (sign * (shifted.count - 1 - order))
            }
            for (index, cell) in cells.enumerated() {
                let entry = Point(x: entryX, y: entries[index])
                fragment.merge(cell.cell.translated(by: entry))
                if let jog = jogs[index] {
                    fragment.addWire([cell.end, Point(x: jog, y: cell.end.y), Point(x: jog, y: entry.y), entry], net: cell.net)
                } else {
                    fragment.addWire([cell.end, entry], net: cell.net)
                }
            }
            if !overflow.isEmpty {
                wrap(overflow.map { ($0.end, $0.net, $0.cell) }, side: side, top: body.max.y.snappedDown, lowest: lowest, into: &fragment)
            }
        }

        // Top and bottom: cells above or below everything else, reached by a
        // vertical riser. The rightmost pin's cell is nearest, so each riser
        // passes left of the cells it climbs past.
        for side in [Direction.up, .down] {
            let cells = (sideCells[side] ?? []).sorted { $0.end.x > $1.end.x }
            guard !cells.isEmpty, let bounds = fragment.bounds else { continue }
            var level = side == .up ? bounds.max.y : bounds.min.y
            for cell in cells {
                let cellBounds = cell.cell.bounds!
                let y = side == .up
                    ? (level + Self.gap - cellBounds.min.y).snappedUp
                    : (level - Self.gap - cellBounds.max.y).snappedDown
                let entry = Point(x: cell.end.x, y: y)
                fragment.merge(cell.cell.translated(by: entry))
                fragment.addWire([cell.end, entry], net: cell.net)
                level = side == .up ? y + cellBounds.max.y : y + cellBounds.min.y
            }
        }

        // Reference and value go where they don't collide with anything.
        var obstacles = Array(fragment.boxes.dropFirst())
        obstacles.append(SymbolGeometry.body(of: symbol, placed: main))
        if let unitData = SymbolGeometry.unit(symbol, unit) {
            for pin in unitData.pins where !pin.hidden {
                // Wide enough to cover the pin number beside the line.
                obstacles.append(Rect(main.apply(to: pin.position), main.apply(to: pin.bodyEnd)).inset(by: -Length.mm(1.3)))
            }
        }
        let boxes = placeFieldsAvoiding(&main, symbol: symbol, obstacles: obstacles, fallbackAbove: fragment.bounds ?? outline)
        fragment.symbols.insert(main, at: 0)
        fragment.boxes += boxes
        return fragment
    }

    /// Support cells that didn't fit the column beside the chip's pins, in
    /// further columns beyond it, each from the chip's top down. Each pin and
    /// its cell get the net's label instead of a wire.
    func wrap(_ cells: [(end: Point, net: ID<Net>, cell: Fragment)], side: Direction, top: Length, lowest: Length, into fragment: inout Fragment) {
        let sign = side == .left ? -1 : 1
        guard var bounds = fragment.bounds else { return }
        // Label text isn't in the fragment's bounds; it counts here.
        for label in fragment.labels {
            let box = LabelGeometry.bounds(of: label)
            bounds = Rect(Point(x: min(bounds.min.x, box.min.x), y: min(bounds.min.y, box.min.y)), Point(x: max(bounds.max.x, box.max.x), y: max(bounds.max.y, box.max.y)))
        }
        // The first column starts beyond everything drawn on this side.
        var column = side == .left ? (bounds.min.x - Self.gap * 4).snappedDown : (bounds.max.x + Self.gap * 4).snappedUp
        var far = column
        var cursor = top
        var filled = false
        for (end, net, cell) in cells {
            let info = context.nets[net]
            let name = info?.name ?? ""
            // A net that also leaves the block keeps the label kind it has
            // everywhere else.
            let kind: NetLabel.Kind = info?.kind.powerStyle.map { .power($0) } ?? signalLabelKind(net)
            let cellBounds = cell.bounds!
            // The pin's end: a label pointing away from the chip.
            fragment.add(NetLabel(kind: kind, name: name, net: net, position: end, direction: side))
            // The cell: a stub as long as the label, the label on it.
            let probe = LabelGeometry.bounds(of: NetLabel(kind: kind, name: name, net: net, position: .zero, direction: side.opposite))
            let stub = (probe.width + Self.gap).snappedUp
            var y = (cursor - cellBounds.max.y).snappedDown
            if filled && y + cellBounds.min.y < lowest {
                column = side == .left ? (far - Self.gap * 4).snappedDown : (far + Self.gap * 4).snappedUp
                cursor = top
                y = (cursor - cellBounds.max.y).snappedDown
            }
            // Plain text sits on a wire as long as itself; a flag points back
            // toward the chip, its tip at a short wire into the cell.
            let local = kindIsLocal(kind)
            let tip = Point(x: local ? column : column + stub * sign, y: y)
            let entry = Point(x: column + stub * sign + (local ? .zero : Self.gap * (sign * 2)), y: y)
            fragment.addWire([tip, entry], net: net)
            fragment.add(NetLabel(kind: kind, name: name, net: net, position: tip, direction: local ? side : side.opposite))
            let placed = cell.translated(by: entry)
            fragment.merge(placed)
            let placedBounds = placed.bounds!
            far = side == .left ? min(far, placedBounds.min.x) : max(far, placedBounds.max.x)
            cursor = y + cellBounds.min.y - Self.gap
            filled = true
        }
    }

    private func kindIsLocal(_ kind: NetLabel.Kind) -> Bool {
        if case .local = kind { true } else { false }
    }

    // MARK: - Cells

    /// Support parts on `net`, hung off a bus that starts at the origin and
    /// runs `forward` (left or right). Returns nil when none of the candidates
    /// fits a cell (they're drawn with the loose parts instead).
    func cell(net: ID<Net>, entryKeys: Set<PinKey>, candidates: [ID<Part>], forward: Direction, startCursor: Length, depth: Int) -> Fragment? {
        typealias Member = (part: ID<Part>, near: Terminal, far: Terminal)
        var up: [Member] = []
        var down: [Member] = []
        var others: [Member] = []
        for part in candidates where !placed.contains(part) {
            guard let terminals = context.twoTerminals(part) else { continue }
            let onNet = terminals.filter { $0.net == net }
            guard onNet.count == 1 else { continue }
            let near = onNet[0]
            let far = terminals.first { $0.net != net }!
            switch far.net.map(context.kind) {
            case nil, .ground?: down.append((part, near, far))
            case .supply?: up.append((part, near, far))
            case .signal?: others.append((part, near, far))
            }
        }
        // The part that leads on to more support parts continues the bus;
        // any others hang below with a label.
        func continues(_ member: Member) -> Bool {
            guard let next = member.far.net else { return false }
            return context.parts(on: next).contains { $0 != member.part && available.contains($0) && !placed.contains($0) }
        }
        let ordered = others.filter(continues) + others.filter { !continues($0) }
        let series = ordered.first
        down += ordered.dropFirst()
        guard !up.isEmpty || !down.isEmpty || series != nil else { return nil }
        for member in up + down + (series.map { [$0] } ?? []) {
            placed.insert(member.part)
        }

        var group = entryKeys
        for member in up + down + (series.map { [$0] } ?? []) {
            group.formUnion(member.near.keys)
        }
        let kind = context.kind(net)
        let along = { (distance: Length) -> Length in forward == .right ? distance : -distance }
        func extents(_ bounds: Rect) -> (near: Length, far: Length) {
            forward == .right ? (-bounds.min.x, bounds.max.x) : (bounds.max.x, -bounds.min.x)
        }

        var fragment = Fragment()
        var cursor = startCursor
        var stops: [Length] = [.zero]
        for slot in 0..<max(up.count, down.count) {
            var piece = Fragment()
            if slot < up.count {
                piece.merge(hanging(up[slot], heading: .up, textSide: forward))
            }
            if slot < down.count {
                piece.merge(hanging(down[slot], heading: .down, textSide: forward))
            }
            let (near, far) = extents(piece.bounds!)
            let x = (cursor + Self.gap / 2 + max(near, Self.gap / 2)).snappedUp
            piece.translate(by: Point(x: along(x), y: .zero))
            fragment.merge(piece)
            stops.append(x)
            cursor = x + far
        }

        let info = context.nets[net]!
        if let style = kind.powerStyle {
            let label = NetLabel(kind: .power(style), name: info.name, net: net, position: .zero, direction: style == .supply ? .up : .down)
            let half = LabelGeometry.bounds(of: label).width / 2
            let x = (cursor + Self.gap / 2 + half).snappedUp
            fragment.add(NetLabel(kind: .power(style), name: info.name, net: net, position: Point(x: along(x), y: .zero), direction: label.direction))
            stops.append(x)
            cursor = x + half
        } else if !info.pins.isSubset(of: group) {
            if series == nil {
                let x = (cursor + Self.gap).snappedUp
                fragment.add(NetLabel(kind: signalLabelKind(net), name: info.name, net: net, position: Point(x: along(x), y: .zero), direction: forward))
                stops.append(x)
            } else {
                // The bus continues through the series part, so the label
                // hangs from a short tap.
                let x = (cursor + Self.gap / 2 + TextMetrics.lineHeight).snappedUp
                let foot = Point(x: along(x), y: -Self.pitch * 2)
                fragment.addWire([Point(x: along(x), y: .zero), foot], net: net)
                fragment.add(NetLabel(kind: signalLabelKind(net), name: info.name, net: net, position: foot, direction: .down))
                stops.append(x)
                cursor = x + Length.mm(0.5)
            }
        }

        if let series {
            var piece = Fragment()
            let symbol = context.symbol(series.part)
            var placedSymbol = place(series.part, from: series.near, to: series.far, heading: forward, at: .zero)
            setFields(&placedSymbol, symbol: symbol, side: .up)
            piece.addSymbol(placedSymbol, symbol: symbol, part: context.part(series.part))
            let (near, _) = extents(piece.bounds!)
            let x = (cursor + Self.gap + max(near, .zero)).snappedUp
            piece.translate(by: Point(x: along(x), y: .zero))
            stops.append(x)
            let end = piece.symbols[0].apply(to: series.far.local)
            let outward = piece.symbols[0].apply(to: Direction(series.far.orientation)).opposite
            // Text wider than the part pushes the next cell along.
            let (_, far) = extents(piece.bounds!)
            let overhang = max(.zero, far - (forward == .right ? end.x : -end.x))
            fragment.merge(piece)

            let next = series.far.net
            let chain = next.map { next in context.parts(on: next).filter { available.contains($0) && !placed.contains($0) } } ?? []
            if let next, depth < 4, !chain.isEmpty,
               let sub = cell(net: next, entryKeys: series.far.keys, candidates: chain, forward: forward, startCursor: overhang, depth: depth + 1) {
                fragment.merge(sub.translated(by: end))
            } else {
                attach(series.far, at: end, outward: outward, group: series.far.keys, into: &fragment)
            }
        }

        let sortedStops = Array(Set(stops)).sorted()
        for (a, b) in zip(sortedStops, sortedStops.dropFirst()) {
            fragment.addWire([Point(x: along(a), y: .zero), Point(x: along(b), y: .zero)], net: net)
        }
        return fragment
    }

    /// A two-pin part standing on the bus at the origin, pointing up or down,
    /// with a power symbol or label on its far pin.
    func hanging(_ member: (part: ID<Part>, near: Terminal, far: Terminal), heading: Direction, textSide: Direction) -> Fragment {
        var fragment = Fragment()
        let symbol = context.symbol(member.part)
        var placedSymbol = place(member.part, from: member.near, to: member.far, heading: heading, at: .zero)
        setFields(&placedSymbol, symbol: symbol, side: textSide)
        fragment.addSymbol(placedSymbol, symbol: symbol, part: context.part(member.part))
        let end = placedSymbol.apply(to: member.far.local)
        let outward = placedSymbol.apply(to: Direction(member.far.orientation)).opposite
        attach(member.far, at: end, outward: outward, group: member.far.keys, into: &fragment, clearOf: SymbolGeometry.body(of: symbol, placed: placedSymbol))
        return fragment
    }

    // MARK: - Loose parts

    /// Support parts not tied to a single pin: chains of two-pin parts drawn
    /// as vertical columns from a supply symbol down (a power LED and its
    /// resistor, a decoupling capacitor), other parts with labels on every pin.
    func looseLayout(_ parts: [ID<Part>]) -> Fragment {
        var columns: [Fragment] = []
        let twoPin = parts.filter { context.twoTerminals($0) != nil }
        let allowed = Set(parts)
        // A link is a net joining exactly two of these parts and nothing else;
        // chains are drawn from an outer end: supply first, then a signal,
        // with ground at the bottom.
        func isLink(_ terminal: Terminal) -> Bool {
            guard let net = terminal.net, context.kind(net) == .signal, let pins = context.nets[net]?.pins, pins.count == 2 else { return false }
            return pins.allSatisfy { allowed.contains($0.part) && context.twoTerminals($0.part) != nil }
        }
        func rank(_ terminal: Terminal) -> Int {
            switch terminal.net.map(context.kind) {
            case .supply?: 0
            case .signal?: 1
            case nil: 2
            case .ground?: 3
            }
        }
        var starts: [(part: ID<Part>, top: Int, rank: Int)] = []
        for part in twoPin {
            let terminals = context.twoTerminals(part)!
            let outer = terminals.indices.filter { !isLink(terminals[$0]) }
            guard let top = outer.min(by: { rank(terminals[$0]) < rank(terminals[$1]) }) else { continue }
            // A part whose only outer end is ground ends a chain rather than
            // starting one, unless nothing leads to it.
            let groundOnly = rank(terminals[top]) == 3 && outer.count == 1
            starts.append((part, top, groundOnly ? 4 : rank(terminals[top])))
        }
        starts = starts.enumerated().sorted { a, b in
            a.element.rank != b.element.rank ? a.element.rank < b.element.rank : a.offset < b.offset
        }.map(\.element)
        for start in starts where !placed.contains(start.part) {
            // A ground-ended part with its chain still unplaced is drawn from
            // the other end, so ground stays at the bottom.
            let top = start.rank == 4 ? 1 - start.top : start.top
            columns.append(column(from: start.part, top: top, allowed: allowed))
        }
        for part in twoPin where !placed.contains(part) {
            columns.append(column(from: part, top: 0, allowed: allowed))
        }
        for part in parts where !placed.contains(part) {
            placed.insert(part)
            let symbol = context.symbol(part)
            for unit in (context.units[part] ?? []) where !fixedUnits.contains(UnitKey(part: part, unit: unit)) {
                var fragment = Fragment()
                var placedSymbol = PlacedSymbol(part: part, unit: unit, position: .zero, referenceText: FieldText(position: .zero))
                fragment.boxes.append(SymbolGeometry.outline(of: symbol, placed: placedSymbol))
                for terminal in orderedTerminals(UnitKey(part: part, unit: unit)) {
                    let end = placedSymbol.apply(to: terminal.local)
                    let outward = placedSymbol.apply(to: Direction(terminal.orientation)).opposite
                    attach(terminal, at: end, outward: outward, group: terminal.keys, into: &fragment)
                }
                var obstacles = Array(fragment.boxes.dropFirst())
                obstacles.append(SymbolGeometry.body(of: symbol, placed: placedSymbol))
                let boxes = placeFieldsAvoiding(&placedSymbol, symbol: symbol, obstacles: obstacles, fallbackAbove: fragment.bounds!)
                fragment.symbols.append(placedSymbol)
                fragment.boxes += boxes
                columns.append(fragment)
            }
        }

        var row = Fragment()
        var x = Length.zero
        for var column in columns {
            guard let bounds = column.bounds else { continue }
            column.translate(by: Point(x: (x - bounds.min.x).snappedUp, y: (-bounds.max.y).snappedDown))
            x = column.bounds!.max.x + Self.gap * 2
            row.merge(column)
        }
        return row
    }

    /// A vertical chain of two-pin parts joined by nets that have no other
    /// pins, starting at its supply end.
    func column(from start: ID<Part>, top: Int, allowed: Set<ID<Part>>) -> Fragment {
        var fragment = Fragment()
        var part = start
        var topIndex = top
        var attachPoint = Point.zero
        var previousBottom: (end: Point, net: ID<Net>)?
        for step in 0..<6 {
            placed.insert(part)
            let terminals = context.twoTerminals(part)!
            let (top, bottom) = (terminals[topIndex], terminals[1 - topIndex])
            let symbol = context.symbol(part)
            var placedSymbol = place(part, from: top, to: bottom, heading: .down, at: attachPoint)
            setFields(&placedSymbol, symbol: symbol, side: .right)
            fragment.addSymbol(placedSymbol, symbol: symbol, part: context.part(part))
            if let previousBottom {
                fragment.addWire([previousBottom.end, attachPoint], net: previousBottom.net)
            } else {
                attach(top, at: attachPoint, outward: placedSymbol.apply(to: Direction(top.orientation)).opposite, group: top.keys, into: &fragment, clearOf: SymbolGeometry.body(of: symbol, placed: placedSymbol))
            }
            let end = placedSymbol.apply(to: bottom.local)
            let outward = placedSymbol.apply(to: Direction(bottom.orientation)).opposite

            // Continue when the bottom net joins exactly one more loose part.
            if step < 5, let net = bottom.net, context.kind(net) == .signal, let pins = context.nets[net]?.pins, pins.count == 2,
               let otherKey = pins.subtracting(bottom.keys).first, pins.subtracting(bottom.keys).count == 1,
               allowed.contains(otherKey.part), !placed.contains(otherKey.part),
               let next = context.twoTerminals(otherKey.part),
               let nextTop = next.firstIndex(where: { $0.keys.contains(otherKey) }) {
                previousBottom = (end, net)
                attachPoint = end - Point(x: .zero, y: Self.pitch)
                part = otherKey.part
                topIndex = nextTop
                continue
            }
            attach(bottom, at: end, outward: outward, group: bottom.keys, into: &fragment, clearOf: SymbolGeometry.body(of: symbol, placed: placedSymbol))
            break
        }
        return fragment
    }

    // MARK: - Pieces

    /// Puts a power symbol, label or no-connect flag on a pin that isn't wired.
    /// `group` is every pin already joined to it by wires.
    /// When the label would touch `clearOf` (the part's own body, such as an
    /// LED's light arrows), it moves out on a short wire.
    func attach(_ terminal: Terminal, at end: Point, outward: Direction, group: Set<PinKey>, into fragment: inout Fragment, clearOf body: Rect? = nil) {
        guard let net = terminal.net, let info = context.nets[net] else {
            if terminal.noConnect {
                fragment.addNoConnect(end)
            }
            return
        }
        let kind: NetLabel.Kind
        if let style = info.kind.powerStyle {
            kind = .power(style)
        } else if !info.pins.isSubset(of: group) {
            kind = signalLabelKind(net)
        } else {
            return
        }
        var position = end
        if let body {
            for stub in 0...4 {
                position = end + outward.offset(Schematic.grid * stub)
                if !LabelGeometry.bounds(of: NetLabel(kind: kind, name: info.name, net: net, position: position, direction: outward)).overlaps(body) {
                    break
                }
            }
            fragment.addWire([end, position], net: net)
        }
        fragment.add(NetLabel(kind: kind, name: info.name, net: net, position: position, direction: outward))
    }

    /// Places a part so that `from`'s connection point lands on `point` and
    /// `to` lies in `heading` from it.
    func place(_ part: ID<Part>, from: Terminal, to: Terminal, heading: Direction, at point: Point) -> PlacedSymbol {
        let vector = to.local - from.local
        let target = heading.offset(.mm(1))
        let rotation = PlacedSymbol.Rotation.allCases.max { a, b in
            dot(PlacedSymbol.turn(vector, by: a.quarterTurns), target) < dot(PlacedSymbol.turn(vector, by: b.quarterTurns), target)
        }!
        let unit = context.units[part]?.first ?? 1
        let position = point - PlacedSymbol.turn(from.local, by: rotation.quarterTurns)
        return PlacedSymbol(part: part, unit: unit, position: position, rotation: rotation, referenceText: FieldText(position: position))
    }

    private func dot(_ a: Point, _ b: Point) -> Double {
        a.x.millimeters * b.x.millimeters + a.y.millimeters * b.y.millimeters
    }

    /// Reference and value beside the body on `side`.
    func setFields(_ placed: inout PlacedSymbol, symbol: Symbol, side: Direction) {
        let part = context.part(placed.part)
        let body = SymbolGeometry.body(of: symbol, placed: placed)
        let value = Self.value(of: part, symbol: symbol)
        let line = TextMetrics.lineHeight
        let margin = Length.mm(0.5)
        switch side {
        case .right, .left:
            let x = side == .right ? body.max.x + margin : body.min.x - margin
            let alignment: FieldText.Alignment = side == .right ? .left : .right
            let center = body.center.y
            placed.referenceText = FieldText(position: Point(x: x, y: value == nil ? center : center + line / 2), alignment: alignment)
            placed.valueText = value.map { _ in FieldText(position: Point(x: x, y: center - line / 2), alignment: alignment) }
        case .up:
            let base = body.max.y + margin + line / 2
            placed.valueText = value.map { _ in FieldText(position: Point(x: body.center.x, y: base), alignment: .center) }
            placed.referenceText = FieldText(position: Point(x: body.center.x, y: value == nil ? base : base + line), alignment: .center)
        case .down:
            let base = body.min.y - margin - line / 2
            placed.referenceText = FieldText(position: Point(x: body.center.x, y: base), alignment: .center)
            placed.valueText = value.map { _ in FieldText(position: Point(x: body.center.x, y: base - line), alignment: .center) }
        }
    }

    /// Puts reference and value as a two-line block just above or below the
    /// body, sliding sideways until it's clear of `obstacles`. Returns the
    /// space the text takes.
    func placeFieldsAvoiding(_ placed: inout PlacedSymbol, symbol: Symbol, obstacles: [Rect], fallbackAbove: Rect) -> [Rect] {
        let part = context.part(placed.part)
        let body = SymbolGeometry.body(of: symbol, placed: placed)
        let value = Self.value(of: part, symbol: symbol)
        let reference = Self.reference(of: part, symbol: symbol, unit: placed.unit)
        let width = max(TextMetrics.width(reference), value.map { TextMetrics.width($0) } ?? .zero)
        let height = TextMetrics.lineHeight * (value == nil ? 1 : 2)
        let margin = Length.mm(0.5)
        let step = Schematic.grid
        let steps = Int((body.width + width) / step) + 1

        func block(x: Length, bottom: Length) -> Rect {
            Rect(Point(x: x, y: bottom), Point(x: x + width, y: bottom + height))
        }
        var chosen: Rect?
        search: for bottom in [body.max.y + margin, body.min.y - margin - height] {
            for index in 0...(2 * steps) {
                let offset = step * ((index + 1) / 2) * (index % 2 == 0 ? 1 : -1)
                let candidate = block(x: body.min.x + offset, bottom: bottom)
                if !obstacles.contains(where: { $0.overlaps(candidate) }) {
                    chosen = candidate
                    break search
                }
            }
        }
        let rect = chosen ?? block(x: body.min.x, bottom: fallbackAbove.max.y + margin)
        let line = TextMetrics.lineHeight
        placed.referenceText = FieldText(position: Point(x: rect.min.x, y: rect.max.y - line / 2), alignment: .left)
        placed.valueText = value.map { _ in FieldText(position: Point(x: rect.min.x, y: rect.max.y - line * 1.5), alignment: .left) }
        return [rect]
    }

    /// The value shown under the reference: the part's value, its MPN, or
    /// the symbol's name for ICs.
    static func value(of part: Part, symbol: Symbol) -> String? {
        if let value = part.value, !value.isEmpty { return value }
        if let mpn = part.mpn, !mpn.isEmpty { return mpn }
        return symbol.id.hasPrefix("simplePCB:") ? nil : symbol.name
    }

    /// "U3" for single-unit parts, "U3A" for unit 1 of a multi-unit part.
    static func reference(of part: Part, symbol: Symbol, unit: Int) -> String {
        guard symbol.units.count > 1 else { return part.reference }
        let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        return part.reference + (unit >= 1 && unit <= letters.count ? String(letters[unit - 1]) : "\(unit)")
    }
}

extension Fragment {
    /// Adds a placed symbol with its outline and field text as occupied space.
    mutating func addSymbol(_ placed: PlacedSymbol, symbol: Symbol, part: Part) {
        symbols.append(placed)
        boxes.append(SymbolGeometry.outline(of: symbol, placed: placed))
        boxes.append(FieldGeometry.bounds(of: placed.referenceText, text: Layouter.reference(of: part, symbol: symbol, unit: placed.unit)))
        if let valueText = placed.valueText, let value = Layouter.value(of: part, symbol: symbol) {
            boxes.append(FieldGeometry.bounds(of: valueText, text: value))
        }
    }
}
