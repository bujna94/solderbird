import PCBCore

/// Draws a schematic from the design: parts grouped into functional blocks,
/// support parts beside the pins they serve, power and ground as power
/// symbols, and labels where a wire would have to cross the sheet.
///
/// The output depends only on the design (and `previous`), so regenerating an
/// unchanged design gives the same schematic.
public enum SchematicGenerator {
    /// Lays out the whole design. Symbols marked `userPlaced` in `previous`
    /// keep their place, turn and sheet; they're connected with labels and
    /// everything else is laid out around them.
    public static func generate(for design: Design, previous: Schematic? = nil) -> Schematic {
        var repairs = 0
        if previous == nil, !design.schematicLayout.placements.isEmpty {
            return generate(for: design, previous: applying(design.schematicLayout, to: generate(for: design, previous: nil, repairs: &repairs), design: design), repairs: &repairs)
        }
        return generate(for: design, previous: previous, repairs: &repairs)
    }

    /// The free layout with the user's hand placements applied through the
    /// editing operations, which keep text and connections consistent. Used
    /// as `previous`, so everything else is laid out around those symbols.
    static func applying(_ layout: SchematicLayout, to schematic: Schematic, design: Design) -> Schematic {
        var result = schematic
        for placement in layout.placements {
            guard let location = result.location(of: placement.part, unit: placement.unit) else { continue }
            let current = result.sheets[location.sheet].symbols[location.symbol].rotation.quarterTurns
            let turns = ((placement.quarterTurns - current) % 4 + 4) % 4
            for _ in 0..<turns {
                try? result.rotateSymbol(placement.part, unit: placement.unit, in: design)
            }
            try? result.moveSymbol(placement.part, unit: placement.unit, to: Schematic.snap(placement.position), in: design)
        }
        return result
    }

    /// `repairs` counts pins the layout left unconnected and a final pass had
    /// to label; a good layout needs none.
    static func generate(for design: Design, previous: Schematic?, repairs: inout Int) -> Schematic {
        let context = SchematicContext(design: design)

        // Symbols the user moved by hand stay where they are.
        var fixed: [(sheet: Int, symbol: PlacedSymbol)] = []
        var fixedUnits = Set<UnitKey>()
        for (sheetIndex, sheet) in (previous?.sheets ?? []).enumerated() {
            for symbol in sheet.symbols where symbol.userPlaced {
                let key = UnitKey(part: symbol.part, unit: symbol.unit)
                guard context.units[symbol.part]?.contains(symbol.unit) == true, fixedUnits.insert(key).inserted else { continue }
                fixed.append((sheetIndex, symbol))
            }
        }
        let fullyFixed = Set(context.parts.map(\.id).filter { part in
            let units = context.units[part] ?? []
            return !units.isEmpty && units.allSatisfy { fixedUnits.contains(UnitKey(part: part, unit: $0)) }
        })
        // Hand-placed mains still own a block, holding their support parts.
        let plans = Grouping.plan(context)

        // A net drawn in more than one block (or on a hand-placed symbol) gets
        // global labels.
        var netBlocks: [ID<Net>: Set<Int>] = [:]
        for (index, plan) in plans.enumerated() {
            for part in plan.parts {
                for unit in context.units[part] ?? [] where !fixedUnits.contains(UnitKey(part: part, unit: unit)) {
                    for terminal in context.terminals[UnitKey(part: part, unit: unit)] ?? [] {
                        if let net = terminal.net { netBlocks[net, default: []].insert(index) }
                    }
                }
            }
        }
        for (index, entry) in fixed.enumerated() {
            for terminal in context.terminals[UnitKey(part: entry.symbol.part, unit: entry.symbol.unit)] ?? [] {
                if let net = terminal.net { netBlocks[net, default: []].insert(plans.count + index) }
            }
        }
        let layouter = Layouter(
            context: context,
            signalLabelKind: { (netBlocks[$0]?.count ?? 0) > 1 ? .global : .local },
            fixedUnits: fixedUnits
        )

        var blocks: [(plan: BlockPlan, fragment: Fragment, frame: Rect)] = []
        for plan in plans {
            let pieces = layouter.block(plan)
            for piece in pieces {
                var chunk = plan
                chunk.clusters = piece.clusters
                if pieces.count > 1 {
                    chunk.title = Grouping.title(plan.name, references: piece.clusters.map { context.part($0.main).reference })
                }
                blocks.append((chunk, piece.fragment, piece.frame))
            }
        }

        // Hand-placed symbols, each with labels on its connected pins.
        var fixedFragments: [Int: Fragment] = [:]
        for entry in fixed {
            let symbol = context.symbol(entry.symbol.part)
            var fragment = Fragment()
            fragment.symbols.append(entry.symbol)
            fragment.boxes.append(SymbolGeometry.outline(of: symbol, placed: entry.symbol))
            for terminal in context.terminals[UnitKey(part: entry.symbol.part, unit: entry.symbol.unit)] ?? [] {
                let end = entry.symbol.apply(to: terminal.local)
                let outward = entry.symbol.apply(to: Direction(terminal.orientation)).opposite
                layouter.attach(terminal, at: end, outward: outward, group: terminal.keys, into: &fragment)
            }
            fixedFragments[entry.sheet, default: Fragment()].merge(fragment)
        }

        let pages = paginate(
            frames: blocks.map(\.frame),
            fixed: fixedFragments,
            previousSizes: previous?.sheets.map(\.size) ?? []
        )

        var sheets: [Sheet] = pages.sizes.enumerated().map { index, size in
            Sheet(title: "", size: size)
        }
        for (index, block) in blocks.enumerated() {
            let (sheetIndex, offset) = pages.placements[index]
            let fragment = block.fragment.translated(by: offset)
            sheets[sheetIndex].blocks.append(Block(
                title: block.plan.title,
                category: block.plan.category,
                frame: block.frame.offset(by: offset),
                parts: block.plan.parts.filter { !fullyFixed.contains($0) }
            ))
            sheets[sheetIndex].add(fragment)
        }
        for (sheetIndex, fragment) in fixedFragments.sorted(by: { $0.key < $1.key }) {
            sheets[sheetIndex].add(fragment)
        }
        for index in sheets.indices {
            var names: [String] = []
            for block in sheets[index].blocks {
                // "Connectors (J1, J2)" and "Connector (J4)" are one kind of block.
                let name = block.title.components(separatedBy: " (").first ?? block.title
                if !names.contains(where: { Grouping.plural($0) == Grouping.plural(name) }) { names.append(name) }
            }
            sheets[index].title = switch names.count {
            case 0: "Sheet \(index + 1)"
            case 1...3: names.joined(separator: ", ")
            default: names.prefix(3).joined(separator: ", ") + " and \(names.count - 3) more"
            }
        }

        var schematic = Schematic(sheets: sheets)
        repairs = schematic.connectMissingPins(context: context)
        schematic.updateJunctions(design: design)
        return schematic
    }

    // MARK: - Pages

    struct Pages {
        var sizes: [Sheet.PaperSize]
        /// Sheet and offset for each block, in order.
        var placements: [(Int, Point)]
    }

    /// Spreads blocks over as few sheets as possible: one A4 page when they
    /// fit, otherwise A3 pages (a larger page for a block too big for A3),
    /// keeping the blocks' order (power first,
    /// interfaces last) left to right, top to bottom. A block too big for
    /// what's left of a page lets smaller later blocks use the space first.
    static func paginate(frames: [Rect], fixed: [Int: Fragment], previousSizes: [Sheet.PaperSize]) -> Pages {
        let fixedSheets = fixed.keys.max().map { $0 + 1 } ?? 0
        func obstacles(_ sheet: Int) -> [Rect] {
            fixed[sheet]?.boxes ?? []
        }
        func minimumSize(_ sheet: Int) -> Sheet.PaperSize {
            fixed[sheet] != nil && sheet < previousSizes.count ? previousSizes[sheet] : .a4
        }

        if fixedSheets <= 1, minimumSize(0) == .a4 {
            let placed = shelf(frames, on: .a4, avoiding: obstacles(0))
            if placed.count == frames.count {
                return Pages(sizes: [.a4], placements: frames.indices.map { (0, placed[$0]!) })
            }
        }
        var sizes: [Sheet.PaperSize] = []
        var placements: [Int: (Int, Point)] = [:]
        var remaining = Array(frames.indices)
        var sheet = 0
        let all = Sheet.PaperSize.allCases
        while !remaining.isEmpty || sheet < fixedSheets {
            // A3, or the size the sheet had when it holds parts fixed in place.
            let minimum = minimumSize(sheet)
            var size: Sheet.PaperSize = all.firstIndex(of: minimum)! > all.firstIndex(of: .a3)! ? minimum : .a3
            var placed = shelf(remaining.map { frames[$0] }, on: size, avoiding: obstacles(sheet))
            if placed.isEmpty, !remaining.isEmpty {
                // A block too big for the page: the smallest larger page it fits.
                for larger in all.drop(while: { $0 != size }).dropFirst() {
                    let attempt = shelf(remaining.map { frames[$0] }, on: larger, avoiding: obstacles(sheet))
                    if !attempt.isEmpty {
                        (size, placed) = (larger, attempt)
                        break
                    }
                }
            }
            if placed.isEmpty, let first = remaining.first, fixed[sheet] == nil {
                // Too big even for A0: draw it anyway, top left.
                let area = Sheet(title: "", size: size).drawingArea.inset(by: Layouter.gap)
                placed = [0: Point(x: (area.min.x - frames[first].min.x).snappedUp, y: (area.max.y - frames[first].max.y).snappedDown)]
            }
            sizes.append(size)
            for (local, offset) in placed {
                placements[remaining[local]] = (sheet, offset)
            }
            remaining = remaining.indices.filter { placed[$0] == nil }.map { remaining[$0] }
            sheet += 1
        }
        if sizes.isEmpty {
            sizes = [.a4]
        }
        return Pages(sizes: sizes, placements: frames.indices.map { placements[$0]! })
    }

    /// Offsets, by index, for the frames that fit on one sheet, in rows from
    /// the top left, skipping the title block and anything in `avoiding`. A
    /// frame that doesn't fit in the space left is skipped, and later ones
    /// may still fit.
    static func shelf(_ frames: [Rect], on size: Sheet.PaperSize, avoiding: [Rect]) -> [Int: Point] {
        let sheet = Sheet(title: "", size: size)
        let area = sheet.drawingArea.inset(by: Layouter.gap)
        let spacing = Length.mm(5.08)
        let blocked = avoiding.map { $0.inset(by: -spacing) } + [sheet.titleBlock.inset(by: -spacing)]
        var result: [Int: Point] = [:]
        var x = area.min.x.snappedUp
        var rowTop = area.max.y.snappedDown
        var rowBottom = rowTop
        frames: for (index, frame) in frames.enumerated() {
            // Where the cursor was, to go back to if this frame doesn't fit.
            let saved = (x, rowTop, rowBottom)
            func skip() {
                (x, rowTop, rowBottom) = saved
            }
            var placedAt: Point?
            var attempts = 0
            while placedAt == nil && attempts < 1000 {
                attempts += 1
                if x + frame.width > area.max.x {
                    guard rowBottom < rowTop else { skip(); continue frames }
                    x = area.min.x.snappedUp
                    rowTop = (rowBottom - spacing).snappedDown
                    rowBottom = rowTop
                }
                let candidate = Rect(Point(x: x, y: rowTop - frame.height), Point(x: x + frame.width, y: rowTop))
                if candidate.min.y < area.min.y {
                    skip()
                    continue frames
                }
                if let obstacle = blocked.first(where: { $0.overlaps(candidate) }) {
                    x = (obstacle.max.x + Length.mm(0.01)).snappedUp
                    if x + frame.width > area.max.x && rowBottom == rowTop {
                        // Nothing placed in this row yet: move below the obstacle.
                        rowBottom = min(rowBottom, obstacle.min.y)
                    }
                    continue
                }
                placedAt = candidate.min
            }
            guard let origin = placedAt else {
                skip()
                continue
            }
            result[index] = Point(x: origin.x - frame.min.x, y: origin.y - frame.min.y)
            x = (origin.x + frame.width + spacing).snappedUp
            rowBottom = min(rowBottom, origin.y)
        }
        return result
    }
}

extension Sheet {
    mutating func add(_ fragment: Fragment) {
        symbols += fragment.symbols
        wires += fragment.wires
        labels += fragment.labels
        noConnects += fragment.noConnects
    }
}
