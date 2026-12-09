import PCBCore

/// The symbols the schematic draws for parts.
public enum SchematicSymbols {
    /// The part's symbol, or a plain box with one pin per pad when the design
    /// has no symbol for it, so every part can be drawn and connected.
    public static func symbol(for part: Part, in design: Design) -> Symbol {
        if let symbol = design.symbol(of: part), !symbol.units.isEmpty {
            return symbol
        }
        var numbers = Set(design.footprint(of: part)?.pads.map(\.number).filter { !$0.isEmpty } ?? [])
        for net in design.nets {
            for pin in net.pins where pin.part == part.id {
                numbers.insert(pin.pad)
            }
        }
        return box(named: part.reference, pins: numbers.sorted(by: naturalOrder))
    }

    /// A rectangle with pins down both sides: the first half on the left,
    /// top to bottom, the rest on the right, bottom to top, like a DIP package.
    static func box(named name: String, pins numbers: [String]) -> Symbol {
        let pitch = Length.mm(2.54)
        let leftCount = (numbers.count + 1) / 2
        let rows = max(leftCount, 1)
        let halfWidth = Length.mm(5.08)
        let top = pitch * (rows - 1) / 2
        let snappedTop = Schematic.snap(top)
        var pins: [SymbolPin] = []
        for (index, number) in numbers.enumerated() {
            let onLeft = index < leftCount
            let row = onLeft ? index : numbers.count - 1 - index
            let y = snappedTop - pitch * row
            pins.append(SymbolPin(
                number: number,
                name: number,
                electricalType: .passive,
                position: Point(x: onLeft ? -halfWidth - pitch : halfWidth + pitch, y: y),
                orientation: onLeft ? .right : .left,
                length: pitch
            ))
        }
        let bottom = snappedTop - pitch * (rows - 1)
        let body = Rect(Point(x: -halfWidth, y: snappedTop + pitch), Point(x: halfWidth, y: bottom - pitch))
        return Symbol(
            id: "simplePCB:Box_\(name)",
            summary: "Generic part",
            referencePrefix: String(name.prefix { $0.isLetter }),
            units: [SymbolUnit(number: 1, graphics: [SymbolGraphic(shape: .rectangle(body), strokeWidth: .mm(0.254), fill: .background)], pins: pins)],
            showPinNames: false
        )
    }
}

/// A symbol pin as drawn on the sheet.
struct PlacedPin {
    var pin: SymbolPin
    /// Where wires connect.
    var end: Point
    /// The direction pointing away from the body, where wires leave.
    var outward: Direction
}

/// Geometry of symbols placed on a sheet.
enum SymbolGeometry {
    static func unit(_ symbol: Symbol, _ number: Int) -> SymbolUnit? {
        symbol.units.first { $0.number == number } ?? (number == 1 ? symbol.units.first : nil)
    }

    /// Every pin of a placed unit, including hidden ones.
    static func pins(of symbol: Symbol, placed: PlacedSymbol) -> [PlacedPin] {
        guard let unit = unit(symbol, placed.unit) else { return [] }
        return unit.pins.map { pin in
            PlacedPin(pin: pin, end: placed.apply(to: pin.position), outward: placed.apply(to: Direction(pin.orientation)).opposite)
        }
    }

    /// The bounds of a unit's drawn body (graphics only) in symbol coordinates.
    static func localBody(_ symbol: Symbol, unit number: Int) -> Rect {
        guard let unit = unit(symbol, number) else { return Rect(.zero, .zero) }
        var points: [Point] = []
        for graphic in unit.graphics {
            points += outlinePoints(graphic.shape)
        }
        if let rect = Rect.bounding(points) {
            return rect
        }
        return Rect.bounding(unit.pins.map(\.bodyEnd)) ?? Rect(.zero, .zero)
    }

    /// The bounds of a unit's body and visible pin lines, in symbol coordinates.
    static func localOutline(_ symbol: Symbol, unit number: Int) -> Rect {
        var rect = localBody(symbol, unit: number)
        guard let unit = unit(symbol, number) else { return rect }
        for pin in unit.pins where !pin.hidden {
            rect = rect.union(Rect(pin.position, pin.bodyEnd))
        }
        return rect
    }

    static func body(of symbol: Symbol, placed: PlacedSymbol) -> Rect {
        transform(localBody(symbol, unit: placed.unit), by: placed)
    }

    static func outline(of symbol: Symbol, placed: PlacedSymbol) -> Rect {
        transform(localOutline(symbol, unit: placed.unit), by: placed)
    }

    static func transform(_ rect: Rect, by placed: PlacedSymbol) -> Rect {
        Rect(placed.apply(to: rect.min), placed.apply(to: rect.max))
    }

    /// Points that bound a graphic: corners, vertices, and arcs sampled finely
    /// enough to follow their bulge.
    static func outlinePoints(_ shape: SymbolGraphic.Shape) -> [Point] {
        switch shape {
        case .rectangle(let rect):
            return [rect.min, rect.max]
        case .polyline(let points):
            return points
        case .circle(let center, let radius):
            return [center - Point(x: radius, y: radius), center + Point(x: radius, y: radius)]
        case .arc(let center, let from, let to, let clockwise):
            return arcPoints(center: center, from: from, to: to, clockwise: clockwise)
        case .text(let text, let position, let rotation, let size):
            let half = TextMetrics.width(text, size: size) / 2
            let vertical = rotation.normalized.millidegrees == 90_000 || rotation.normalized.millidegrees == 270_000
            let extent = vertical ? Point(x: size / 2, y: half) : Point(x: half, y: size / 2)
            return [position - extent, position + extent]
        }
    }

    /// An arc as a polyline, from `from` to `to`.
    static func arcPoints(center: Point, from: Point, to: Point, clockwise: Bool, steps: Int = 24) -> [Point] {
        let radius = center.distance(to: from).millimeters
        let start = atan2((from.y - center.y).millimeters, (from.x - center.x).millimeters)
        let end = atan2((to.y - center.y).millimeters, (to.x - center.x).millimeters)
        var sweep = end - start
        if clockwise {
            while sweep > 0 { sweep -= 2 * .pi }
        } else {
            while sweep < 0 { sweep += 2 * .pi }
        }
        var points = [from]
        for step in 1..<steps {
            let angle = start + sweep * Double(step) / Double(steps)
            points.append(Point(x: center.x + .mm(radius * cos(angle)), y: center.y + .mm(radius * sin(angle))))
        }
        points.append(to)
        return points
    }
}

/// Estimated text extents. Layout uses estimates rather than font metrics so
/// it gives the same result everywhere; they're slightly generous, so the
/// rendered text fits.
enum TextMetrics {
    /// KiCad's default text height.
    static let size = Length.mm(1.27)
    /// Height of one line of field text, including leading.
    static let lineHeight = Length.mm(1.8)

    /// Helvetica-like advance widths, in ems, rounded up a little.
    static func width(_ text: String, size: Length = size) -> Length {
        var ems = 0.0
        for character in displayText(text) {
            if character == "M" || character == "W" || character == "m" || character == "w" {
                ems += 0.9
            } else if character.isUppercase {
                ems += 0.7
            } else if character.isNumber || character == "_" || character == "+" {
                ems += 0.58
            } else if character.isLowercase {
                ems += 0.54
            } else {
                ems += 0.34
            }
        }
        // KiCad sizes text by cap height; Helvetica's is 0.717 em.
        return size * (ems / 0.717)
    }

    /// Text with KiCad's markup rendered: `~{RESET}` with a bar over it,
    /// `IO_{1}` without braces.
    static func displayText(_ text: String) -> String {
        DisplayText.pinName(text)
    }
}

/// The space a label or power symbol takes, matching how `SchematicPDF` draws it.
enum LabelGeometry {
    static let stem = Length.mm(1.27)
    static let globalHeight = Length.mm(2.0)
    static let gap = Length.mm(0.4)

    /// The label's bounds on the sheet.
    static func bounds(of label: NetLabel) -> Rect {
        let width = TextMetrics.width(label.name)
        let anchor = label.position
        if case .power = label.kind {
            // Power symbol text stays horizontal: centered above or below a
            // vertical symbol, beside a horizontal one.
            let symbolLength = stem + Length.mm(1.27)
            let half = Length.mm(1.27)
            switch label.direction {
            case .up:
                let textHalf = max(half, width / 2)
                return Rect(Point(x: anchor.x - textHalf, y: anchor.y), Point(x: anchor.x + textHalf, y: anchor.y + symbolLength + gap + TextMetrics.lineHeight))
            case .down:
                let textHalf = max(half, width / 2)
                return Rect(Point(x: anchor.x - textHalf, y: anchor.y), Point(x: anchor.x + textHalf, y: anchor.y - symbolLength - gap - TextMetrics.lineHeight))
            case .right:
                return Rect(Point(x: anchor.x, y: anchor.y - half), Point(x: anchor.x + symbolLength + gap + width, y: anchor.y + half))
            case .left:
                return Rect(Point(x: anchor.x, y: anchor.y - half), Point(x: anchor.x - symbolLength - gap - width, y: anchor.y + half))
            }
        }
        let reach = along(of: label.kind, name: label.name)
        // Local label text sits beside the wire (above it when horizontal);
        // global labels are centered on it.
        let (low, high): (Length, Length) = label.kind == .local ? (Length.mm(0.3), TextMetrics.lineHeight) : (globalHeight / 2, globalHeight / 2)
        switch label.direction {
        case .right:
            return Rect(Point(x: anchor.x, y: anchor.y - low), Point(x: anchor.x + reach, y: anchor.y + high))
        case .left:
            return Rect(Point(x: anchor.x - reach, y: anchor.y - low), Point(x: anchor.x, y: anchor.y + high))
        case .up:
            return Rect(Point(x: anchor.x - high, y: anchor.y), Point(x: anchor.x + low, y: anchor.y + reach))
        case .down:
            return Rect(Point(x: anchor.x - high, y: anchor.y - reach), Point(x: anchor.x + low, y: anchor.y))
        }
    }

    /// How far a label reaches from its anchor in its direction.
    static func along(of kind: NetLabel.Kind, name: String) -> Length {
        let width = TextMetrics.width(name)
        switch kind {
        case .local: return width + gap * 2
        case .global: return width + globalHeight + gap * 2
        case .power: return stem + Length.mm(1.27) + gap + max(width, TextMetrics.lineHeight)
        }
    }
}

/// Bounds of a symbol's reference or value text.
enum FieldGeometry {
    static func bounds(of field: FieldText, text: String) -> Rect {
        let width = TextMetrics.width(text)
        let half = TextMetrics.lineHeight / 2
        let minX: Length
        switch field.alignment {
        case .left: minX = field.position.x
        case .center: minX = field.position.x - width / 2
        case .right: minX = field.position.x - width
        }
        return Rect(Point(x: minX, y: field.position.y - half), Point(x: minX + width, y: field.position.y + half))
    }
}

extension Rect {
    /// True when the two rectangles' interiors overlap by more than `margin`.
    func overlaps(_ other: Rect, margin: Length = .zero) -> Bool {
        min.x + margin < other.max.x && other.min.x + margin < max.x && min.y + margin < other.max.y && other.min.y + margin < max.y
    }

    func inset(by amount: Length) -> Rect {
        Rect(Point(x: min.x + amount, y: min.y + amount), Point(x: max.x - amount, y: max.y - amount))
    }

    func offset(by delta: Point) -> Rect {
        Rect(min + delta, max + delta)
    }
}

extension Sheet {
    /// The symbol whose body contains `point`, topmost first.
    public func symbol(at point: Point, design: Design) -> PlacedSymbol? {
        let parts = Dictionary(design.parts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return symbols.last { placed in
            guard let part = parts[placed.part] else { return false }
            return SymbolGeometry.body(of: SchematicSymbols.symbol(for: part, in: design), placed: placed).contains(point)
        }
    }

    /// The pin whose wire end is within `reach` of `point`, nearest first,
    /// and where that end is.
    public func pin(at point: Point, reach: Length, design: Design) -> (pin: PinReference, end: Point)? {
        var best: (pin: PinReference, end: Point, distance: Length)?
        for placed in symbols {
            guard let part = design.part(placed.part) else { continue }
            let symbol = SchematicSymbols.symbol(for: part, in: design)
            for pin in symbol.pins where !pin.hidden && (pin.unit == 0 || pin.unit == placed.unit) {
                let end = placed.apply(to: pin.position)
                let distance = end.distance(to: point)
                if distance <= reach, distance < best?.distance ?? .mm(1_000_000) {
                    best = (PinReference(part: part.id, pad: pin.number), end, distance)
                }
            }
        }
        return best.map { ($0.pin, $0.end) }
    }

    /// The outline of a placed symbol's body, for highlighting.
    public func bodyBounds(of placed: PlacedSymbol, design: Design) -> Rect? {
        guard let part = design.part(placed.part) else { return nil }
        return SymbolGeometry.body(of: SchematicSymbols.symbol(for: part, in: design), placed: placed)
    }
}
