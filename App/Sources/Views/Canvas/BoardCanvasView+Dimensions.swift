import SwiftUI
import PCBCore

/// Something a dimension can measure from or to: an edge or the center of a
/// part or the board, or a mounting hole.
struct DimensionFeature: Equatable {
    enum Owner: Equatable {
        case part(ID<Part>)
        case board
        case hole(ID<MountingHole>)
    }

    var owner: Owner
    /// Its meaning along each axis; nil when it has none (a top edge says
    /// nothing about x).
    var x: PlacementDimension.Anchor?
    var y: PlacementDimension.Anchor?
    /// An edge's ends, or a center twice.
    var from: Point
    var to: Point

    var midpoint: Point { .mm((from.x.millimeters + to.x.millimeters) / 2, (from.y.millimeters + to.y.millimeters) / 2) }
}

/// The Dimension tool's picks and the value being typed.
struct DimensionToolState {
    var hovered: DimensionFeature?
    var first: DimensionFeature?
    /// A new dimension waiting for its value, or an existing one being edited.
    var pending: PlacementDimension?
    var editing: ID<PlacementDimension>?
    /// The board's width (x) or height (y) being typed.
    var boardAxis: PlacementDimension.Axis?
}

extension BoardCanvasView {
    // MARK: Features

    /// The feature nearest `location`, within a few points.
    func dimensionFeature(near location: CGPoint) -> DimensionFeature? {
        DimensionPicking.feature(near: boardPoint(location), reach: 8 / scale, in: design)
    }

    func dimension(from a: DimensionFeature, to b: DimensionFeature) -> PlacementDimension? {
        DimensionPicking.dimension(from: a, to: b, in: design)
    }

    private static func boardSizeAxis(_ a: DimensionFeature, _ b: DimensionFeature) -> PlacementDimension.Axis? {
        DimensionPicking.boardSizeAxis(a, b)
    }

    // MARK: Mouse

    func dimensionMouseDown(at location: CGPoint, clickCount: Int) {
        // Clicking anywhere else ends a value being typed.
        if dimensionField != nil { cancelDimension() }
        if let id = dimensionLabel(at: location) {
            selectedDimension = id
            beginEditingDimension(id)
            return
        }
        if let axis = boardSizeLabel(at: location) {
            dimensionTool.first = nil
            beginEditingBoardSize(axis)
            return
        }
        guard let feature = dimensionFeature(near: location) else {
            dimensionTool.first = nil
            needsDisplay = true
            return
        }
        guard let first = dimensionTool.first else {
            dimensionTool.first = feature
            needsDisplay = true
            return
        }
        // Two opposite edges of the board: its width or height.
        if first.owner == .board, feature.owner == .board, let axis = Self.boardSizeAxis(first, feature) {
            dimensionTool.first = nil
            beginEditingBoardSize(axis)
            return
        }
        guard let dimension = dimension(from: first, to: feature) else {
            editor?.show("Pick an edge or the center of a part, then the edge, center or hole to measure it from, along the same direction.")
            dimensionTool.first = nil
            needsDisplay = true
            return
        }
        dimensionTool.first = nil
        dimensionTool.pending = dimension
        showDimensionField(for: dimension)
    }

    func dimensionMouseMoved(to location: CGPoint) {
        let feature = dimensionFeature(near: location)
        if feature != dimensionTool.hovered {
            dimensionTool.hovered = feature
            needsDisplay = true
        }
        CursorShape.crosshair.set()
    }

    /// The board width or height label under `location`, where one is shown.
    func boardSizeLabel(at location: CGPoint) -> PlacementDimension.Axis? {
        boardSizeLabels.first { $0.value.insetBy(dx: -3, dy: -3).contains(location) }?.key
    }

    /// The board's width and height show with the Dimension tool, while one
    /// is being typed, and for a moment after a corner drag.
    var showsBoardSize: Bool {
        tool == .dimension || boardSizeLinger != nil || dimensionTool.boardAxis != nil
    }

    /// Keeps the board's size up for a few seconds, long enough to reach it
    /// and click.
    func lingerBoardSize(for seconds: TimeInterval = 4) {
        boardSizeLinger?.invalidate()
        boardSizeLinger = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.boardSizeLinger = nil
                self?.needsDisplay = true
            }
        }
        needsDisplay = true
    }

    func endBoardSizeLinger() {
        guard boardSizeLinger != nil else { return }
        boardSizeLinger?.invalidate()
        boardSizeLinger = nil
        needsDisplay = true
    }

    /// The dimension whose value label is under `location`.
    func dimensionLabel(at location: CGPoint) -> ID<PlacementDimension>? {
        dimensionLabels.first { $0.value.insetBy(dx: -3, dy: -3).contains(location) }?.key
    }

    func beginEditingDimension(_ id: ID<PlacementDimension>) {
        guard let dimension = design.dimensions.first(where: { $0.id == id }) else { return }
        if design.part(dimension.part)?.locked == true {
            editor?.show("The part is locked. Unlock it to change its dimension.")
            return
        }
        dimensionTool.editing = id
        dimensionTool.pending = dimension
        showDimensionField(for: dimension)
    }

    func beginEditingBoardSize(_ axis: PlacementDimension.Axis) {
        guard case .rectangle(let width, let height, _) = design.board.outline else {
            editor?.show("An imported outline keeps its shape. Choose Rectangle in the inspector to size the board here.")
            return
        }
        dimensionTool.boardAxis = axis
        showDimensionField(text: Self.format((axis == .x ? width : height).millimeters), at: boardSizeGeometry(axis).labelAnchor)
    }

    func cancelDimension() {
        dimensionTool = DimensionToolState()
        dimensionField?.removeFromSuperview()
        dimensionField = nil
        needsDisplay = true
    }

    // MARK: Typing the value

    private func showDimensionField(for dimension: PlacementDimension) {
        let anchor = dimensionGeometry(dimension, dragOffset: .zero)?.labelAnchor
        showDimensionField(text: Self.format(abs(dimension.offset.millimeters)), at: anchor)
    }

    private func showDimensionField(text: String, at anchor: Point?) {
        dimensionField?.removeFromSuperview()
        dimensionFieldInitialText = text
        let field = CanvasTextField.make(text: text, placeholder: nil, size: 12, monospacedDigits: true, accessibilityLabel: "Distance in millimeters", delegate: self)
        let size = CGSize(width: 86, height: 22)
        let center = anchor.map(renderPoint) ?? CGPoint(x: bounds.midX, y: bounds.midY)
        place(field, CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height))
        addSubview(field)
        dimensionField = field
        focus(field, selectingAll: true)
        needsDisplay = true
    }

    func commitDimensionField() {
        guard let field = dimensionField else { return }
        let target: DimensionTarget
        if let axis = dimensionTool.boardAxis {
            target = .board(axis)
        } else if let dimension = dimensionTool.pending {
            target = .part(dimension, editing: dimensionTool.editing)
        } else {
            return
        }
        // Return on the value as shown moves nothing (it's rounded for
        // show); a new dimension is still added.
        if field.textValue == dimensionFieldInitialText {
            cancelDimension()
            takeFocus()
            if let edit = DimensionPicking.editKeepingValue(for: target) { editor?.perform(edit) }
            return
        }
        switch DimensionPicking.edit(for: target, text: field.textValue, in: design) {
        case .failure(let error):
            PlatformSound.beep()
            editor?.show(error.message)
        case .success(let edit):
            cancelDimension()
            takeFocus()
            editor?.perform(edit)
            // Typed after a corner drag: the new size shows a moment longer.
            if case .board = target, tool == .select { lingerBoardSize() }
        }
    }

    static func side(of dimension: PlacementDimension, in design: Design) -> Double {
        DimensionPicking.side(of: dimension, in: design)
    }

    static func format(_ millimeters: Double) -> String {
        DimensionPicking.format(millimeters)
    }

    // MARK: Drawing

    /// Where a dimension is drawn, with the selection moved by `dragOffset`.
    func dimensionGeometry(_ dimension: PlacementDimension, dragOffset: Point) -> DimensionGeometry? {
        DimensionPicking.geometry(of: dimension, in: design, moving: dragOffset == .zero ? [] : selection, by: dragOffset)
    }

    /// The board's width below it, or its height to its left.
    func boardSizeGeometry(_ axis: PlacementDimension.Axis) -> DimensionGeometry {
        DimensionPicking.boardSizeGeometry(axis, of: design.board, gap: .mm(16 / scale))
    }

    func renderPoint(_ point: Point) -> CGPoint {
        viewPoint(point)
    }

    func drawDimensions(dragOffset: Point) {
        dimensionLabels = [:]
        boardSizeLabels = [:]
        if showsBoardSize, case .rectangle(let width, let height, _) = design.board.outline {
            // Just dragged to size, they stay the colour they were drawn in.
            let color = tool == .dimension ? Theme.Canvas.dimension : Theme.Canvas.selection
            for (axis, size) in [(PlacementDimension.Axis.x, width), (.y, height)] where axis != dimensionTool.boardAxis {
                boardSizeLabels[axis] = drawMeasure(boardSizeGeometry(axis), value: size, color: color)
            }
        }
        let pendingAnchor = dimensionTool.boardAxis.map { boardSizeGeometry($0).labelAnchor }
            ?? dimensionTool.pending.flatMap { dimensionGeometry($0, dragOffset: .zero)?.labelAnchor }
        if let field = textField, let position = textFieldPosition {
            let center = viewPoint(position)
            place(field, CGRect(x: center.x - field.frame.width / 2, y: center.y - field.frame.height / 2, width: field.frame.width, height: field.frame.height))
        }
        if let field = dimensionField, let anchor = pendingAnchor {
            let center = viewPoint(anchor)
            place(field, CGRect(x: center.x - field.frame.width / 2, y: center.y - field.frame.height / 2, width: field.frame.width, height: field.frame.height))
        }
        for dimension in design.dimensions where dimension.id != dimensionTool.editing {
            let satisfied = design.isSatisfied(dimension)
            let color: PlatformColor = !satisfied ? Theme.Canvas.problem : dimension.id == selectedDimension ? Theme.Canvas.selection : Theme.Canvas.dimension
            let value = dragOffset != .zero && selection.contains(dimension.part)
                ? (design.measure(dimension) ?? dimension.offset) + (dimension.axis == .x ? dragOffset.x : dragOffset.y)
                : dimension.offset
            if let rect = drawDimension(dimension, value: value, color: color, dragOffset: dragOffset) {
                dimensionLabels[dimension.id] = rect
            }
        }
        if let pending = dimensionTool.pending {
            _ = drawDimension(pending, value: nil, color: Theme.Canvas.selection, dragOffset: .zero)
        }
        for feature in [dimensionTool.first, dimensionTool.hovered].compactMap({ $0 }) where tool == .dimension {
            drawFeature(feature, picked: feature == dimensionTool.first)
        }
    }

    /// The width and height of `board`, as a corner is dragged.
    func drawBoardSize(of board: Board) {
        for axis in [PlacementDimension.Axis.x, .y] {
            let size = axis == .x ? board.bounds.width : board.bounds.height
            _ = drawMeasure(DimensionPicking.boardSizeGeometry(axis, of: board, gap: .mm(16 / scale)), value: size, color: Theme.Canvas.selection)
        }
    }

    /// Draws one dimension; returns its label's rectangle.
    @discardableResult
    private func drawDimension(_ dimension: PlacementDimension, value: Length?, color: PlatformColor, dragOffset: Point) -> CGRect? {
        guard let geometry = dimensionGeometry(dimension, dragOffset: dragOffset) else { return nil }
        return drawMeasure(geometry, value: value, color: color)
    }

    /// Draws a dimension line with its value; returns the label's rectangle.
    private func drawMeasure(_ geometry: DimensionGeometry, value: Length?, color: PlatformColor) -> CGRect? {
        guard let context = drawingContext else { return nil }
        let start = viewPoint(geometry.start), end = viewPoint(geometry.end)
        context.saveGState()
        defer { context.restoreGState() }
        context.setStrokeColor(color.cgColor)
        context.setFillColor(color.cgColor)
        for (from, to) in geometry.extensions {
            context.saveGState()
            context.move(to: viewPoint(from))
            context.addLine(to: viewPoint(to))
            context.setLineWidth(0.75)
            context.setLineDash(phase: 0, lengths: [3, 2])
            context.strokePath()
            context.restoreGState()
        }
        context.move(to: start)
        context.addLine(to: end)
        context.setLineWidth(1)
        context.strokePath()
        // Arrowheads at both ends, pointing at what's measured.
        let length = hypot(end.x - start.x, end.y - start.y)
        if length > 12 {
            let (ux, uy) = ((end.x - start.x) / length, (end.y - start.y) / length)
            for (tip, direction) in [(start, CGFloat(-1)), (end, CGFloat(1))] {
                let back = CGPoint(x: tip.x - direction * ux * 7, y: tip.y - direction * uy * 7)
                context.move(to: tip)
                context.addLine(to: CGPoint(x: back.x - uy * 3, y: back.y + ux * 3))
                context.addLine(to: CGPoint(x: back.x + uy * 3, y: back.y - ux * 3))
                context.closePath()
                context.fillPath()
            }
        }
        // Ticks across the ends.
        for tip in [start, end] {
            let (nx, ny) = length > 0 ? (-(end.y - start.y) / length, (end.x - start.x) / length) : (0, 1)
            context.move(to: CGPoint(x: tip.x - nx * 5, y: tip.y - ny * 5))
            context.addLine(to: CGPoint(x: tip.x + nx * 5, y: tip.y + ny * 5))
            context.setLineWidth(1)
            context.strokePath()
        }
        guard let value else { return nil }
        let style = CanvasText.Style(size: 11, weight: .semibold, monospacedDigits: true, color: Theme.Canvas.dimensionText.cgColor)
        let label = Self.format(abs(value.millimeters)) + " mm"
        let size = CanvasText.size(label, style)
        let anchor = viewPoint(geometry.labelAnchor)
        let rect = CGRect(x: anchor.x - size.width / 2 - 5, y: anchor.y - size.height / 2 - 1, width: size.width + 10, height: size.height + 2)
        context.addPath(CGPath(roundedRect: rect, cornerWidth: rect.height / 2, cornerHeight: rect.height / 2, transform: nil))
        context.fillPath()
        CanvasText.draw(label, style, centeredAt: CGPoint(x: rect.midX, y: rect.midY), in: context)
        return rect
    }

    private func drawFeature(_ feature: DimensionFeature, picked: Bool) {
        guard let context = drawingContext else { return }
        let color = picked ? Theme.Canvas.selection : Theme.Canvas.selection.withAlphaComponent(0.7)
        context.saveGState()
        defer { context.restoreGState() }
        if feature.from == feature.to {
            let center = viewPoint(feature.from)
            context.setFillColor(color.cgColor)
            context.fillEllipse(in: CGRect(x: center.x - 4, y: center.y - 4, width: 8, height: 8))
        } else {
            context.move(to: viewPoint(feature.from))
            context.addLine(to: viewPoint(feature.to))
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(picked ? 3 : 2)
            context.setLineCap(.round)
            context.strokePath()
        }
    }
}

