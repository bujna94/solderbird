import PCBCore

/// A piece of schematic laid out in its own coordinates, later moved into
/// place as a whole. `boxes` records the space every item takes, so pieces
/// can be packed without overlapping.
struct Fragment {
    var symbols: [PlacedSymbol] = []
    var wires: [Wire] = []
    var labels: [NetLabel] = []
    var noConnects: [Point] = []
    var boxes: [Rect] = []

    var bounds: Rect? {
        guard var rect = boxes.first else { return nil }
        for box in boxes.dropFirst() {
            rect = rect.union(box)
        }
        return rect
    }

    var isEmpty: Bool {
        symbols.isEmpty && wires.isEmpty && labels.isEmpty && noConnects.isEmpty
    }

    mutating func translate(by delta: Point) {
        guard delta != .zero else { return }
        for index in symbols.indices {
            symbols[index].translate(by: delta)
        }
        for index in wires.indices {
            wires[index].points = wires[index].points.map { $0 + delta }
        }
        for index in labels.indices {
            labels[index].position = labels[index].position + delta
        }
        noConnects = noConnects.map { $0 + delta }
        boxes = boxes.map { $0.offset(by: delta) }
    }

    func translated(by delta: Point) -> Fragment {
        var copy = self
        copy.translate(by: delta)
        return copy
    }

    mutating func merge(_ other: Fragment) {
        symbols += other.symbols
        wires += other.wires
        labels += other.labels
        noConnects += other.noConnects
        boxes += other.boxes
    }

    mutating func add(_ label: NetLabel) {
        labels.append(label)
        boxes.append(LabelGeometry.bounds(of: label))
    }

    mutating func addNoConnect(_ point: Point) {
        noConnects.append(point)
        let half = Length.mm(0.8)
        boxes.append(Rect(point - Point(x: half, y: half), point + Point(x: half, y: half)))
    }

    /// Adds a wire through `points`, dropping repeated and collinear vertices.
    mutating func addWire(_ points: [Point], net: ID<Net>) {
        var cleaned: [Point] = []
        for point in points where cleaned.last != point {
            if cleaned.count >= 2 {
                let a = cleaned[cleaned.count - 2], b = cleaned[cleaned.count - 1]
                if (a.x == b.x && b.x == point.x) || (a.y == b.y && b.y == point.y) {
                    cleaned[cleaned.count - 1] = point
                    continue
                }
            }
            cleaned.append(point)
        }
        guard cleaned.count >= 2 else { return }
        wires.append(Wire(points: cleaned, net: net))
        let half = Length.mm(0.2)
        for (a, b) in zip(cleaned, cleaned.dropFirst()) {
            boxes.append(Rect(a, b).inset(by: -half))
        }
    }
}

extension PlacedSymbol {
    mutating func translate(by delta: Point) {
        position = position + delta
        referenceText.position = referenceText.position + delta
        if let valueText {
            self.valueText = FieldText(position: valueText.position + delta, alignment: valueText.alignment)
        }
    }
}

extension Length {
    /// Rounded up (toward +∞) to the grid.
    var snappedUp: Length {
        let step = Schematic.grid.nanometers
        let remainder = ((nanometers % step) + step) % step
        return remainder == 0 ? self : Length(nanometers: nanometers - remainder + step)
    }

    /// Rounded down (toward −∞) to the grid.
    var snappedDown: Length {
        let step = Schematic.grid.nanometers
        let remainder = ((nanometers % step) + step) % step
        return Length(nanometers: nanometers - remainder)
    }
}
