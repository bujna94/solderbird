import PCBCore

/// Where a schematic draws: the PDF and the Mac app's canvas (Core Graphics,
/// `SchematicPDF`), and the web app (a display list). Coordinates are sheet
/// millimeters with Y up; line widths are millimeters too.
public protocol SchematicCanvas {
    func polyline(_ points: [Point], width: Double, closed: Bool, fill: SchematicFill, dashed: Bool)
    func circle(center: Point, radius: Double, width: Double, fill: SchematicFill)
    /// One line of text. `size` is the cap height in millimeters, as KiCad
    /// sizes text; `vertical90` turns it to read bottom to top.
    func drawText(_ string: String, at anchor: Point, size: Double, alignment: FieldText.Alignment, vertical: SchematicTextVertical, vertical90: Bool, bold: Bool)
}

/// How a shape is filled: not at all, with the paper (so lines behind it are
/// hidden), or with ink.
public enum SchematicFill: String, Sendable {
    case none, paper, ink
}

/// Which part of the text sits on the anchor.
public enum SchematicTextVertical: String, Sendable {
    case baseline, bottom, center, top
}

/// Draws schematic sheets: black on white, KiCad-like line weights.
public enum SchematicDrawing {
    /// Line widths in millimeters, after KiCad's defaults.
    public enum Stroke {
        public static let wire = 0.1524
        public static let pin = 0.1524
        public static let body = 0.254
        public static let frame = 0.3
        public static let block = 0.18
    }

    /// Draws one sheet, its paper included.
    public static func draw(_ sheet: Sheet, index: Int, count: Int, title: String, date: String, design: Design, on canvas: some SchematicCanvas) {
        let parts = Dictionary(design.parts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        draw(sheet, index: index, count: count, title: title, date: date, design: design, parts: parts, on: canvas)
    }

    static func draw(_ sheet: Sheet, index: Int, count: Int, title: String, date: String, design: Design, parts: [ID<Part>: Part], on canvas: some SchematicCanvas) {
        canvas.rectangle(Rect(origin: .zero, width: sheet.size.width, height: sheet.size.height), width: 0, fill: .paper)
        drawFrame(sheet, index: index, count: count, title: title, date: date, on: canvas)
        for block in sheet.blocks {
            canvas.rectangle(block.frame, width: Stroke.block, dashed: true)
            canvas.text(block.title, at: Point(x: block.frame.min.x + .mm(1.27), y: block.frame.max.y - .mm(2)), size: 1.8, bold: true)
        }
        for wire in sheet.wires {
            canvas.polyline(wire.points, width: Stroke.wire)
        }
        for junction in sheet.junctions {
            canvas.circle(center: junction, radius: 0.4572, width: 0, fill: .ink)
        }
        for point in sheet.noConnects {
            let h = Length.mm(0.635)
            canvas.polyline([Point(x: point.x - h, y: point.y - h), Point(x: point.x + h, y: point.y + h)], width: Stroke.wire)
            canvas.polyline([Point(x: point.x - h, y: point.y + h), Point(x: point.x + h, y: point.y - h)], width: Stroke.wire)
        }
        for label in sheet.labels {
            drawLabel(label, on: canvas)
        }
        for placed in sheet.symbols {
            guard let part = parts[placed.part] else { continue }
            drawSymbol(placed, part: part, symbol: SchematicSymbols.symbol(for: part, in: design), on: canvas)
        }
        for note in sheet.notes {
            canvas.text(note.text, at: note.position, size: note.size.millimeters, vertical: .baseline)
        }
    }

    // MARK: - Frame

    static func drawFrame(_ sheet: Sheet, index: Int, count: Int, title: String, date: String, on canvas: some SchematicCanvas) {
        canvas.rectangle(sheet.drawingArea, width: Stroke.frame)
        let block = sheet.titleBlock
        canvas.rectangle(block, width: Stroke.frame, fill: .paper)
        let (x, y, width) = (block.min.x.millimeters, block.min.y.millimeters, block.width.millimeters)
        let row = block.height.millimeters / 3, third = width / 3
        canvas.line(.mm(x, y + row), .mm(x + width, y + row), width: Stroke.block)
        canvas.line(.mm(x, y + row * 2), .mm(x + width, y + row * 2), width: Stroke.block)
        canvas.line(.mm(x + third, y), .mm(x + third, y + row), width: Stroke.block)
        canvas.line(.mm(x + third * 2, y), .mm(x + third * 2, y + row), width: Stroke.block)
        let inset = 2.0
        canvas.text(title, at: .mm(x + inset, y + row * 2.5), size: 3, bold: true)
        canvas.text(sheet.title, at: .mm(x + inset, y + row * 1.5), size: 2)
        canvas.text("Sheet \(index + 1)/\(count)", at: .mm(x + inset, y + row / 2), size: 1.8)
        canvas.text(date, at: .mm(x + third + inset, y + row / 2), size: 1.8)
        canvas.text("Solderbird", at: .mm(x + third * 2 + inset, y + row / 2), size: 1.8, bold: true)
    }

    // MARK: - Symbols

    static func drawSymbol(_ placed: PlacedSymbol, part: Part, symbol: Symbol, on canvas: some SchematicCanvas) {
        guard let unit = SymbolGeometry.unit(symbol, placed.unit) else { return }
        // Filled backgrounds first, so outlines and pins draw over them.
        for graphic in unit.graphics where graphic.fill == .background {
            draw(graphic.shape, placed: placed, width: 0, fill: .paper, on: canvas)
        }
        for graphic in unit.graphics {
            let width = graphic.strokeWidth == .zero ? Stroke.pin : max(graphic.strokeWidth.millimeters, Stroke.pin)
            if graphic.fill == .outline {
                draw(graphic.shape, placed: placed, width: 0, fill: .ink, on: canvas)
            }
            draw(graphic.shape, placed: placed, width: width, fill: .none, on: canvas)
        }
        for pin in unit.pins where !pin.hidden {
            drawPinLine(pin, placed: placed, on: canvas)
        }

        // Text stays upright whatever the symbol's turn.
        for graphic in unit.graphics {
            guard case .text(let text, let position, let rotation, let size) = graphic.shape else { continue }
            let quarter = (Int((rotation.normalized.degrees / 90).rounded()) + placed.rotation.quarterTurns) % 2
            canvas.text(TextMetrics.displayText(text), at: placed.apply(to: position), size: size.millimeters, alignment: .center, vertical: .center, vertical90: quarter == 1)
        }
        for pin in unit.pins where !pin.hidden {
            drawPinText(pin, symbol: symbol, placed: placed, on: canvas)
        }
        let reference = Layouter.reference(of: part, symbol: symbol, unit: placed.unit)
        canvas.text(reference, at: placed.referenceText.position, size: TextMetrics.size.millimeters, alignment: placed.referenceText.alignment, vertical: .center)
        if let valueText = placed.valueText, let value = Layouter.value(of: part, symbol: symbol) {
            canvas.text(value, at: valueText.position, size: TextMetrics.size.millimeters, alignment: valueText.alignment, vertical: .center)
        }
    }

    /// A symbol graphic, placed on the sheet.
    static func draw(_ shape: SymbolGraphic.Shape, placed: PlacedSymbol, width: Double, fill: SchematicFill, on canvas: some SchematicCanvas) {
        switch shape {
        case .rectangle(let rect):
            let corners = [rect.min, Point(x: rect.max.x, y: rect.min.y), rect.max, Point(x: rect.min.x, y: rect.max.y)]
            canvas.polyline(corners.map(placed.apply(to:)), width: width, closed: true, fill: fill, dashed: false)
        case .polyline(let points):
            guard points.count >= 2 else { return }
            canvas.polyline(points.map(placed.apply(to:)), width: width, closed: points.first == points.last, fill: fill, dashed: false)
        case .circle(let center, let radius):
            canvas.circle(center: placed.apply(to: center), radius: radius.millimeters, width: width, fill: fill)
        case .arc(let center, let from, let to, let clockwise):
            let points = SymbolGeometry.arcPoints(center: center, from: from, to: to, clockwise: clockwise, steps: 32)
            canvas.polyline(points.map(placed.apply(to:)), width: width, closed: false, fill: fill, dashed: false)
        case .text:
            return
        }
    }

    /// The pin's line, with its inversion bubble or clock wedge.
    static func drawPinLine(_ pin: SymbolPin, placed: PlacedSymbol, on canvas: some SchematicCanvas) {
        let (sx, sy) = (pin.position.x.millimeters, pin.position.y.millimeters)
        let (ex, ey) = (pin.bodyEnd.x.millimeters, pin.bodyEnd.y.millimeters)
        let length = ((ex - sx) * (ex - sx) + (ey - sy) * (ey - sy)).squareRoot()
        guard length > 0 else { return }
        let ux = (ex - sx) / length, uy = (ey - sy) / length
        let place = { (x: Double, y: Double) in placed.apply(to: .mm(x, y)) }
        let bubble = 0.635
        let inverted = pin.shape == .inverted || pin.shape == .invertedClock
        let lineEnd = inverted ? place(ex - ux * bubble * 2, ey - uy * bubble * 2) : place(ex, ey)
        canvas.polyline([place(sx, sy), lineEnd], width: Stroke.pin)
        if inverted {
            canvas.circle(center: place(ex - ux * bubble, ey - uy * bubble), radius: bubble, width: Stroke.pin, fill: .none)
        }
        if pin.shape == .clock || pin.shape == .invertedClock || pin.shape == .clockLow || pin.shape == .fallingEdgeClock {
            let w = 0.635
            canvas.polyline([place(ex - uy * w, ey + ux * w), place(ex + ux * w, ey + uy * w), place(ex + uy * w, ey - ux * w)], width: Stroke.pin)
        }
    }

    static func drawPinText(_ pin: SymbolPin, symbol: Symbol, placed: PlacedSymbol, on canvas: some SchematicCanvas) {
        let start = placed.apply(to: pin.position)
        let end = placed.apply(to: pin.bodyEnd)
        let inward = placed.apply(to: Direction(pin.orientation))
        let mid = (x: (start.x.millimeters + end.x.millimeters) / 2, y: (start.y.millimeters + end.y.millimeters) / 2)
        let vertical = !inward.isHorizontal
        let numberSize = 1.0
        let nameSize = TextMetrics.size.millimeters
        let name = TextMetrics.displayText(pin.name)
        let showName = symbol.showPinNames && !name.isEmpty && name != "~"
        let outsideNames = symbol.pinNamesOffset == .zero

        if symbol.showPinNumbers {
            // Above the pin line (left of it when vertical), or below when
            // the name takes that place.
            let offset = 0.25
            let below = showName && outsideNames
            let anchor: Point = vertical ? .mm(mid.x + (below ? offset : -offset), mid.y) : .mm(mid.x, mid.y + (below ? -offset : offset))
            canvas.text(pin.number, at: anchor, size: numberSize, alignment: .center, vertical: below ? .top : .bottom, vertical90: vertical)
        }
        guard showName else { return }
        if outsideNames {
            let offset = 0.25
            let anchor: Point = vertical ? .mm(mid.x - offset, mid.y) : .mm(mid.x, mid.y + offset)
            canvas.text(name, at: anchor, size: nameSize, alignment: .center, vertical: .bottom, vertical90: vertical)
            return
        }
        // Inside the body, starting just past the pin's inner end.
        let gap = symbol.pinNamesOffset.millimeters
        let (ix, iy) = (end.x.millimeters, end.y.millimeters)
        switch inward {
        case .right:
            canvas.text(name, at: .mm(ix + gap, iy), size: nameSize, alignment: .left, vertical: .center)
        case .left:
            canvas.text(name, at: .mm(ix - gap, iy), size: nameSize, alignment: .right, vertical: .center)
        case .up:
            canvas.text(name, at: .mm(ix, iy + gap), size: nameSize, alignment: .left, vertical: .center, vertical90: true)
        case .down:
            canvas.text(name, at: .mm(ix, iy - gap), size: nameSize, alignment: .right, vertical: .center, vertical90: true)
        }
    }

    // MARK: - Labels

    static func drawLabel(_ label: NetLabel, on canvas: some SchematicCanvas) {
        let (ax, ay) = (label.position.x.millimeters, label.position.y.millimeters)
        let d = label.direction
        let u = (x: d == .right ? 1.0 : d == .left ? -1.0 : 0, y: d == .up ? 1.0 : d == .down ? -1.0 : 0)
        // Perpendicular, a quarter turn counter-clockwise from `u`.
        let v = (x: -u.y, y: u.x)
        func at(_ a: Double, _ b: Double) -> Point {
            .mm(ax + u.x * a + v.x * b, ay + u.y * a + v.y * b)
        }
        let size = TextMetrics.size.millimeters
        let gap = LabelGeometry.gap.millimeters
        // Text reads left to right or bottom to top; it starts at the anchor
        // end when the label points right or up.
        let forward = d == .right || d == .up
        let alignment: FieldText.Alignment = forward ? .left : .right

        switch label.kind {
        case .local:
            let anchor: Point = d.isHorizontal ? .mm(at(gap, 0).x.millimeters, ay + 0.25) : .mm(ax - 0.25, at(gap, 0).y.millimeters)
            canvas.text(label.name, at: anchor, size: size, alignment: alignment, vertical: .bottom, vertical90: !d.isHorizontal)
        case .global:
            let h = LabelGeometry.globalHeight.millimeters / 2
            let length = LabelGeometry.along(of: .global, name: label.name).millimeters
            canvas.polyline([at(0, 0), at(h, h), at(length, h), at(length, -h), at(h, -h), at(0, 0)], width: Stroke.wire)
            canvas.text(label.name, at: at(h + gap, 0), size: size, alignment: alignment, vertical: .center, vertical90: !d.isHorizontal)
        case .power(let style):
            let half = 1.27
            switch style {
            case .supply:
                canvas.line(at(0, 0), at(1.905, 0), width: Stroke.wire)
                canvas.line(at(1.905, -half), at(1.905, half), width: Stroke.body)
            case .ground:
                canvas.line(at(0, 0), at(1.27, 0), width: Stroke.wire)
                canvas.polyline([at(1.27, -half), at(1.27, half), at(2.54, 0), at(1.27, -half)], width: Stroke.wire)
            }
            let textStart = 2.54 + gap
            switch d {
            case .up:
                canvas.text(label.name, at: .mm(ax, ay + textStart), size: size, alignment: .center, vertical: .bottom)
            case .down:
                canvas.text(label.name, at: .mm(ax, ay - textStart), size: size, alignment: .center, vertical: .top)
            case .right:
                canvas.text(label.name, at: .mm(ax + textStart, ay), size: size, alignment: .left, vertical: .center)
            case .left:
                canvas.text(label.name, at: .mm(ax - textStart, ay), size: size, alignment: .right, vertical: .center)
            }
        }
    }
}

extension SchematicCanvas {
    func line(_ a: Point, _ b: Point, width: Double) {
        polyline([a, b], width: width, closed: false, fill: .none, dashed: false)
    }

    func polyline(_ points: [Point], width: Double) {
        guard points.count >= 2 else { return }
        polyline(points, width: width, closed: false, fill: .none, dashed: false)
    }

    func rectangle(_ rect: Rect, width: Double, fill: SchematicFill = .none, dashed: Bool = false) {
        let corners = [rect.min, Point(x: rect.max.x, y: rect.min.y), rect.max, Point(x: rect.min.x, y: rect.max.y)]
        if fill != .none { polyline(corners, width: 0, closed: true, fill: fill, dashed: false) }
        if width > 0 { polyline(corners, width: width, closed: true, fill: .none, dashed: dashed) }
    }

    func text(_ string: String, at anchor: Point, size: Double, alignment: FieldText.Alignment = .left, vertical: SchematicTextVertical = .center, vertical90: Bool = false, bold: Bool = false) {
        guard !string.isEmpty else { return }
        drawText(string, at: anchor, size: size, alignment: alignment, vertical: vertical, vertical90: vertical90, bold: bold)
    }
}
