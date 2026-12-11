import SwiftUI
import PCBCore
import PCBSchematic

/// Draws a schematic sheet and lets the user move and rotate symbols, and
/// connect pins by dragging from one to another. Moves are saved as hand
/// placements in the design; the rest of the drawing is regenerated around
/// them.
@MainActor
final class SchematicCanvasView: PlatformView {
    weak var editor: EditorModel?
    var schematic = Schematic() { didSet { clampSheet(); needsDisplay = true } }
    var design = Design() { didSet { needsDisplay = true } }
    var sheetIndex = 0 { didSet { if sheetIndex != oldValue { zoomToFit() } } }
    var title = ""

    private var scale: CGFloat = 2
    private var origin = CGPoint.zero
    private var followsFit = true {
        didSet {
            guard followsFit != oldValue else { return }
            let fitted = followsFit
            DispatchQueue.main.async { [weak editor] in editor?.showsWholeBoard = fitted }
        }
    }
    private var fittedSize = CGSize.zero
    /// Where floating panels cover the view; fitting keeps the sheet clear
    /// of them.
    var fitInsets = PlatformEdgeInsets() {
        didSet {
            guard !fitInsets.isSame(as: oldValue) else { return }
            if followsFit { zoomToFit() }
        }
    }
    private var selected: (part: ID<Part>, unit: Int)?
    private var drag: (start: Point, original: Point, offset: Point)?
    /// A wire being drawn from a pin.
    private var wire: (from: PinReference, start: Point, current: Point)?
    /// The pin under the pointer, highlighted as a place to start or end a wire.
    private var hoveredPin: (pin: PinReference, end: Point)?

    /// How close to a pin's end a click or drop counts as on it.
    private var pinReach: Length { .mm(max(1.2, 7 / scale)) }

    private static let dateText: String = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        setUpPlatform()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var sheet: Sheet? {
        schematic.sheets.indices.contains(sheetIndex) ? schematic.sheets[sheetIndex] : nil
    }

    private func clampSheet() {
        if sheetIndex >= schematic.sheets.count { sheetIndex = max(0, schematic.sheets.count - 1) }
    }

    // MARK: Viewport

    /// The view was laid out: a fitted sheet stays fitted.
    func layoutChanged() {
        if followsFit, bounds.size != fittedSize { zoomToFit() }
    }

    func zoomToFit() {
        guard let sheet else { return }
        let width = sheet.size.width.millimeters, height = sheet.size.height.millimeters
        let margin: CGFloat = 32
        var clear = CGRect(
            x: bounds.minX + fitInsets.left,
            y: bounds.minY + fitInsets.bottom,
            width: bounds.width - fitInsets.left - fitInsets.right,
            height: bounds.height - fitInsets.top - fitInsets.bottom
        )
        if clear.width < 200 || clear.height < 160 { clear = bounds }
        scale = max(0.2, min((clear.width - 2 * margin) / width, (clear.height - 2 * margin) / height))
        origin = CGPoint(x: clear.midX - width * scale / 2, y: clear.midY - height * scale / 2)
        followsFit = true
        fittedSize = bounds.size
        needsDisplay = true
    }

    private func sheetPoint(_ point: CGPoint) -> Point {
        .mm((point.x - origin.x) / scale, (point.y - origin.y) / scale)
    }

    /// Scrolls the view by `delta` points (Y up).
    func pan(by delta: CGSize) {
        followsFit = false
        origin.x += delta.width
        origin.y += delta.height
        needsDisplay = true
    }

    /// Zooms around the middle of the part of the view the panels leave clear.
    func zoom(by factor: CGFloat) {
        let clear = CGRect(
            x: bounds.minX + fitInsets.left,
            y: bounds.minY + fitInsets.bottom,
            width: bounds.width - fitInsets.left - fitInsets.right,
            height: bounds.height - fitInsets.top - fitInsets.bottom
        )
        let area = clear.width >= 200 && clear.height >= 160 ? clear : bounds
        zoom(by: factor, around: CGPoint(x: area.midX, y: area.midY))
    }

    func zoom(by factor: CGFloat, around point: CGPoint) {
        followsFit = false
        let anchor = sheetPoint(point)
        scale = min(max(scale * factor, 0.2), 60)
        origin = CGPoint(x: point.x - anchor.x.millimeters * scale, y: point.y - anchor.y.millimeters * scale)
        needsDisplay = true
    }

    // MARK: Editing

    func pointerMoved(to location: CGPoint) {
        let point = sheetPoint(location)
        let pin = sheet?.pin(at: point, reach: pinReach, design: design)
        if pin?.pin != hoveredPin?.pin {
            hoveredPin = pin
            needsDisplay = true
        }
        (pin != nil ? CursorShape.crosshair : CursorShape.arrow).set()
    }

    func pointerExited() {
        hoveredPin = nil
        needsDisplay = true
    }

    /// Whether a press at `location` lands on a pin or a symbol; a finger
    /// elsewhere pans the view.
    func pressHitsSomething(at location: CGPoint) -> Bool {
        let point = sheetPoint(location)
        guard let sheet else { return false }
        return sheet.pin(at: point, reach: pinReach, design: design) != nil || sheet.symbol(at: point, design: design) != nil
    }

    /// Whether a finger here takes hold of something to drag: a pin's end
    /// (to draw a wire), or a symbol that's already selected. A finger on
    /// another symbol moves the sheet, and a tap selects it, as on the board.
    func touchGrabs(at location: CGPoint) -> Bool {
        let point = sheetPoint(location)
        guard let sheet else { return false }
        if sheet.pin(at: point, reach: pinReach, design: design) != nil { return true }
        guard let symbol = sheet.symbol(at: point, design: design) else { return false }
        return selected.map { $0.0 == symbol.part && $0.1 == symbol.unit } ?? false
    }

    func pointerDown(at location: CGPoint) {
        takeFocus()
        let point = sheetPoint(location)
        // A pin's end starts a wire; the body moves the symbol.
        if let pin = sheet?.pin(at: point, reach: pinReach, design: design) {
            wire = (pin.pin, pin.end, point)
            needsDisplay = true
            return
        }
        guard let sheet, let symbol = sheet.symbol(at: point, design: design) else {
            selected = nil
            needsDisplay = true
            return
        }
        selected = (symbol.part, symbol.unit)
        editor?.selection = [symbol.part]
        drag = (point, symbol.position, .zero)
        needsDisplay = true
    }

    func pointerDragged(to location: CGPoint) {
        let point = sheetPoint(location)
        if var wire {
            wire.current = point
            self.wire = wire
            let target = sheet?.pin(at: point, reach: pinReach, design: design)
            hoveredPin = target?.pin == wire.from ? nil : target
            needsDisplay = true
            return
        }
        guard var drag else { return }
        let target = Schematic.snap(drag.original + (point - drag.start))
        drag.offset = target - drag.original
        self.drag = drag
        CursorShape.closedHand.set()
        needsDisplay = true
    }

    func pointerUp() {
        if let wire {
            self.wire = nil
            needsDisplay = true
            if let target = hoveredPin, target.pin != wire.from {
                editor?.perform(.connect(wire.from, target.pin))
            }
            return
        }
        defer {
            drag = nil
            CursorShape.arrow.set()
        }
        guard let drag, drag.offset != .zero, let selected, let placed = placedSymbol(selected) else { return }
        editor?.perform(.placeSchematicSymbol(SchematicLayout.Placement(
            part: selected.part, unit: selected.unit,
            position: drag.original + drag.offset,
            quarterTurns: placed.rotation.quarterTurns
        )))
    }

    /// A press taken over by a second finger or the menu.
    func pointerCancelled() {
        wire = nil
        drag = nil
        needsDisplay = true
    }

    /// A key pressed while the sheet has focus; false to pass it on.
    func keyPressed(_ event: KeyInput) -> Bool {
        // ⌘-keys belong to the menus.
        if event.modifiers.contains(.command) { return false }
        switch event.characters.lowercased() {
        case "0": zoomToFit()
        case "+", "=": zoom(by: 1.5)
        case "-": zoom(by: 1 / 1.5)
        case "r": rotateSelection()
        case "\u{1b}":
            selected = nil
            wire = nil
            needsDisplay = true
        default: return false
        }
        return true
    }

    func rotateSelection() {
        guard let selected, let placed = placedSymbol(selected) else { return }
        editor?.perform(.placeSchematicSymbol(SchematicLayout.Placement(
            part: selected.part, unit: selected.unit, position: placed.position, quarterTurns: placed.rotation.quarterTurns + 1
        )))
    }

    /// Right-clicking (or long-pressing) a connected pin offers to
    /// disconnect it: the menu's title and what it does.
    func pinMenu(at location: CGPoint) -> (title: String, action: () -> Void)? {
        let point = sheetPoint(location)
        guard let editor, let pin = sheet?.pin(at: point, reach: pinReach, design: design),
              let netID = design.netsByPin[pin.pin], let net = design.net(netID)
        else { return nil }
        let reference = design.part(pin.pin.part)?.reference ?? "?"
        return ("Disconnect \(reference) pin \(pin.pin.pad) from \(net.name)", { editor.perform(.disconnect(pin.pin)) })
    }

    private func placedSymbol(_ key: (part: ID<Part>, unit: Int)) -> PlacedSymbol? {
        sheet?.symbols.first { $0.part == key.part && $0.unit == key.unit }
    }

    // MARK: Drawing

    /// Draws the sheet into `context`, in view coordinates (Y up).
    func drawContents(in context: CGContext, dirtyRect: CGRect) {
        context.setFillColor(Theme.Canvas.background.cgColor)
        context.fill(dirtyRect)
        guard let sheet else { return }

        context.saveGState()
        context.translateBy(x: origin.x, y: origin.y)
        context.scaleBy(x: scale, y: scale)
        context.setShadow(offset: CGSize(width: 0, height: -1), blur: 6, color: PlatformColor.black.withAlphaComponent(0.3).cgColor)
        context.setFillColor(PlatformColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: sheet.size.width.millimeters, height: sheet.size.height.millimeters))
        context.setShadow(offset: .zero, blur: 0, color: nil)

        // While dragging, draw the sheet with the symbol at its new spot.
        var shown = sheet
        if let drag, let selected, let index = shown.symbols.firstIndex(where: { $0.part == selected.part && $0.unit == selected.unit }) {
            shown.symbols[index].position = drag.original + drag.offset
            shown.symbols[index].referenceText.position = shown.symbols[index].referenceText.position + drag.offset
            if shown.symbols[index].valueText != nil {
                shown.symbols[index].valueText!.position = shown.symbols[index].valueText!.position + drag.offset
            }
        }
        SchematicPDF.draw(shown, index: sheetIndex, count: schematic.sheets.count, title: title, date: Self.dateText, design: design, in: context)

        if let selected, let placed = shown.symbols.first(where: { $0.part == selected.part && $0.unit == selected.unit }),
           let body = shown.bodyBounds(of: placed, design: design) {
            let rect = CGRect(x: body.min.x.millimeters, y: body.min.y.millimeters, width: body.width.millimeters, height: body.height.millimeters).insetBy(dx: -1, dy: -1)
            context.setStrokeColor(Theme.Canvas.selection.cgColor)
            context.setFillColor(Theme.Canvas.selection.withAlphaComponent(0.08).cgColor)
            context.setLineWidth(1.5 / scale)
            context.addPath(CGPath(roundedRect: rect, cornerWidth: 1, cornerHeight: 1, transform: nil))
            context.drawPath(using: .fillStroke)
        }

        // The wire being drawn, and the pin it would start or end on.
        let accent = Theme.Canvas.selection.cgColor
        if let wire {
            context.setStrokeColor(accent)
            context.setLineWidth(2 / scale)
            context.setLineDash(phase: 0, lengths: [4 / scale, 3 / scale])
            context.move(to: CGPoint(x: wire.start.x.millimeters, y: wire.start.y.millimeters))
            let end = hoveredPin?.end ?? wire.current
            context.addLine(to: CGPoint(x: end.x.millimeters, y: end.y.millimeters))
            context.strokePath()
            context.setLineDash(phase: 0, lengths: [])
        }
        for end in [wire?.start, hoveredPin?.end].compactMap({ $0 }) {
            let radius = 4 / scale
            context.setFillColor(Theme.Canvas.selection.withAlphaComponent(0.25).cgColor)
            context.setStrokeColor(accent)
            context.setLineWidth(1.5 / scale)
            context.addEllipse(in: CGRect(x: end.x.millimeters - radius, y: end.y.millimeters - radius, width: radius * 2, height: radius * 2))
            context.drawPath(using: .fillStroke)
        }
        context.restoreGState()
    }
}
