import PCBCore

/// Edits made by hand in the schematic editor. Each one marks the symbol
/// `userPlaced`, so regenerating the schematic keeps it, and keeps every pin
/// connected: wires that no longer reach a moved pin are replaced by labels.
extension Schematic {
    public enum EditError: Error, Equatable {
        case symbolNotFound
    }

    /// Moves a unit's symbol so its anchor lands on `position`, snapped to the grid.
    public mutating func moveSymbol(_ part: ID<Part>, unit: Int = 1, to position: Point, in design: Design) throws {
        try edit(part, unit: unit, in: design) { symbol in
            let target = Schematic.snap(position)
            symbol.translate(by: target - symbol.position)
        }
    }

    /// Turns a unit's symbol a quarter turn counter-clockwise about its anchor.
    public mutating func rotateSymbol(_ part: ID<Part>, unit: Int = 1, in design: Design) throws {
        try edit(part, unit: unit, in: design) { symbol in
            symbol.rotation = symbol.rotation.adding(.r90)
            // Turn the text positions with the symbol; the text itself stays
            // horizontal.
            let anchor = symbol.position
            func turned(_ field: FieldText) -> FieldText {
                FieldText(position: anchor + PlacedSymbol.turn(field.position - anchor, by: 1), alignment: field.alignment)
            }
            symbol.referenceText = turned(symbol.referenceText)
            if let value = symbol.valueText {
                symbol.valueText = turned(value)
            }
        }
    }

    private mutating func edit(_ part: ID<Part>, unit: Int, in design: Design, change: (inout PlacedSymbol) -> Void) throws {
        guard let (sheetIndex, symbolIndex) = location(of: part, unit: unit) else {
            throw EditError.symbolNotFound
        }
        let context = SchematicContext(design: design)
        let terminals = context.terminals[UnitKey(part: part, unit: unit)] ?? []
        let before = sheets[sheetIndex].symbols[symbolIndex]
        var after = before
        change(&after)
        after.userPlaced = true
        sheets[sheetIndex].symbols[symbolIndex] = after

        // Look things up in the sheet as it was, so a label moved for one pin
        // isn't picked up again by another pin that lands on its old spot.
        let original = sheets[sheetIndex]
        var sheet = original
        var removedWires = Set<Int>()
        let otherPins = Set(pinEnds(context: context).filter { $0.sheet == sheetIndex && $0.symbol != symbolIndex }.map(\.end))
        for terminal in terminals {
            let old = before.apply(to: terminal.local)
            let new = after.apply(to: terminal.local)
            let outward = after.apply(to: Direction(terminal.orientation)).opposite
            let wiresHere = original.wires.indices.filter { original.wires[$0].points.first == old || original.wires[$0].points.last == old }
            let labelsHere = original.labels.indices.filter { original.labels[$0].position == old && original.labels[$0].net == terminal.net }

            if old == new {
                // Only the direction may have changed; turn labels to match.
                for index in labelsHere where wiresHere.isEmpty {
                    sheet.labels[index].direction = outward
                }
                continue
            }
            if original.noConnects.contains(old) {
                sheet.noConnects.removeAll { $0 == old }
                sheet.noConnects.append(new)
            }
            guard let net = terminal.net, let info = context.nets[net] else { continue }

            if wiresHere.isEmpty && !otherPins.contains(old) {
                // A label or power symbol sitting on the pin moves with it.
                for index in labelsHere {
                    sheet.labels[index].position = new
                    sheet.labels[index].direction = outward
                }
                if labelsHere.isEmpty && info.pins.count > 1 {
                    sheet.labels.append(label(for: info, net: net, at: new, direction: outward, on: sheet))
                }
                continue
            }

            // The pin leaves wires behind. A wire that only ran to another pin
            // goes, with a label on that pin; otherwise the wires stay joined
            // at the old spot and get a label there.
            if wiresHere.count == 1, labelsHere.isEmpty {
                let wireIndex = wiresHere[0]
                let wire = original.wires[wireIndex]
                let far = wire.points.first == old ? wire.points.last! : wire.points.first!
                let farIsLonePin = otherPins.contains(far)
                    && !original.wires.indices.contains { $0 != wireIndex && (original.wires[$0].points.first == far || original.wires[$0].points.last == far || ConnectivityGraph.lies(far, on: original.wires[$0])) }
                    && !original.labels.contains { $0.position == far }
                if farIsLonePin {
                    let beforeFar = wire.points.first == old ? wire.points[wire.points.count - 2] : wire.points[1]
                    removedWires.insert(wireIndex)
                    sheet.labels.append(label(for: info, net: net, at: far, direction: direction(from: beforeFar, to: far), on: sheet))
                    sheet.labels.append(label(for: info, net: net, at: new, direction: outward, on: sheet))
                    continue
                }
            }
            if labelsHere.isEmpty {
                sheet.labels.append(label(for: info, net: net, at: old, direction: freeDirection(at: old, on: original), on: sheet))
            }
            sheet.labels.append(label(for: info, net: net, at: new, direction: outward, on: sheet))
        }
        for index in removedWires.sorted(by: >) {
            sheet.wires.remove(at: index)
        }
        sheets[sheetIndex] = sheet
        updateJunctions(context: context)
    }

    private func label(for info: SchematicContext.NetInfo, net: ID<Net>, at point: Point, direction: Direction, on sheet: Sheet) -> NetLabel {
        let kind: NetLabel.Kind
        if let style = info.kind.powerStyle {
            kind = .power(style)
        } else {
            // Match the labels already used for the net; a net that only now
            // needs a label stays local to its sheet.
            let existing = sheets.flatMap(\.labels).first { $0.net == net && $0.name == info.name }
            kind = existing?.kind ?? .local
        }
        return NetLabel(kind: kind, name: info.name, net: net, position: point, direction: direction)
    }

    private func direction(from a: Point, to b: Point) -> Direction {
        if a.x == b.x { return b.y > a.y ? .up : .down }
        return b.x > a.x ? .right : .left
    }

    /// A direction no wire leaves `point` in.
    private func freeDirection(at point: Point, on sheet: Sheet) -> Direction {
        var used = Set<Direction>()
        for wire in sheet.wires {
            for (a, b) in wire.segments {
                if a == point { used.insert(direction(from: a, to: b)) }
                if b == point { used.insert(direction(from: b, to: a)) }
            }
        }
        return [Direction.up, .right, .left, .down].first { !used.contains($0) } ?? .up
    }
}
