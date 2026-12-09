import PCBCore
import SwiftUI

/// The Dimension tool's picks in the 3D view.
struct DimensionPick3D {
    var hovered: DimensionFeature?
    var first: DimensionFeature?
}

/// A dimension value being typed in the 3D view.
struct DimensionInput3D {
    let id = UUID()
    var target: DimensionTarget
    var text: String
    /// As first shown; Return on it unchanged changes nothing.
    var initial: String
    var anchor: Point
}

/// The Dimension tool in 3D: the same dimensions as in 2D, drawn on the face
/// of the board the camera sees. Click two features to add one, or click a
/// value to type a new one; the board's width and height work the same way.
extension Board3DView {
    /// One dimension as shown: where, its value, and what typing sets.
    struct ShownDimension {
        var geometry: DimensionGeometry
        var value: Length
        var target: DimensionTarget
        var color: Color
    }

    /// Board millimeters per screen point around the target, for hit reach
    /// and label spacing.
    func millimetersPerPoint(in size: CGSize) -> Double {
        guard let camera else { return 0.1 }
        return Double(2 * camera.distance * tan(camera.fieldOfView * .pi / 360)) * 1000 / Double(max(size.height, 1))
    }

    /// Where a board point appears, on the face of the board the camera sees.
    func screenPoint(_ point: Point, in size: CGSize) -> CGPoint? {
        let height = camera?.isUnderneath == true ? 0 : editor.design.board.stackup.thickness.millimeters
        return camera?.project(OrbitCamera.world(point, height: height), in: size)
    }

    func shownDimensions(in size: CGSize) -> [ShownDimension] {
        let design = editor.design
        var shown: [ShownDimension] = design.dimensions.compactMap { dimension in
            if case .part(_, let editing)? = dimensionInput?.target, editing == dimension.id { return nil }
            guard let geometry = DimensionPicking.geometry(of: dimension, in: design) else { return nil }
            let color = design.isSatisfied(dimension) ? Color(platform: Theme.Canvas.dimension) : Color(platform: Theme.Canvas.problem)
            return ShownDimension(geometry: geometry, value: dimension.offset, target: .part(dimension, editing: dimension.id), color: color)
        }
        if case .rectangle(let width, let height, _) = design.board.outline {
            let gap = Length.mm(18 * millimetersPerPoint(in: size))
            for (axis, value) in [(PlacementDimension.Axis.x, width), (.y, height)] where dimensionInput?.target != .board(axis) {
                shown.append(ShownDimension(
                    geometry: DimensionPicking.boardSizeGeometry(axis, of: design.board, gap: gap),
                    value: value,
                    target: .board(axis),
                    color: Color(platform: Theme.Canvas.dimension)
                ))
            }
        }
        return shown
    }

    private static func labelText(_ value: Length) -> String {
        DimensionPicking.format(abs(value.millimeters)) + " mm"
    }

    private static func labelRect(_ text: String, at center: CGPoint) -> CGRect {
        let width = CGFloat(text.count) * 6.6 + 12
        return CGRect(x: center.x - width / 2, y: center.y - 9, width: width, height: 18)
    }

    /// The dimension whose value label is under `location`.
    func dimensionLabel(at location: CGPoint, in size: CGSize) -> DimensionTarget? {
        shownDimensions(in: size).last { shown in
            guard let center = screenPoint(shown.geometry.labelAnchor, in: size) else { return false }
            return Self.labelRect(Self.labelText(shown.value), at: center).insetBy(dx: -3, dy: -3).contains(location)
        }?.target
    }

    func dimensionFeature(at location: CGPoint, in size: CGSize) -> DimensionFeature? {
        guard let point = boardPoint(at: location, in: size) else { return nil }
        return DimensionPicking.feature(near: point, reach: 10 * millimetersPerPoint(in: size), in: editor.design)
    }

    func pickDimensionFeature(at location: CGPoint, in size: CGSize) {
        guard let feature = dimensionFeature(at: location, in: size) else {
            dimensionPick.first = nil
            return
        }
        guard let first = dimensionPick.first else {
            dimensionPick.first = feature
            return
        }
        dimensionPick.first = nil
        if let axis = DimensionPicking.boardSizeAxis(first, feature) {
            beginDimensionInput(.board(axis), in: size)
        } else if let dimension = DimensionPicking.dimension(from: first, to: feature, in: editor.design) {
            beginDimensionInput(.part(dimension, editing: nil), in: size)
        } else {
            editor.show("Pick an edge or the center of a part, then the edge, center or hole to measure it from, along the same direction.")
        }
    }

    func beginDimensionInput(_ target: DimensionTarget, in size: CGSize) {
        let design = editor.design
        switch target {
        case .board(let axis):
            guard case .rectangle(let width, let height, _) = design.board.outline else {
                editor.show("An imported outline keeps its shape. Choose Rectangle in the inspector to size the board here.")
                return
            }
            let text = DimensionPicking.format((axis == .x ? width : height).millimeters)
            let gap = Length.mm(18 * millimetersPerPoint(in: size))
            let anchor = DimensionPicking.boardSizeGeometry(axis, of: design.board, gap: gap).labelAnchor
            dimensionInput = DimensionInput3D(target: target, text: text, initial: text, anchor: anchor)
        case .part(let dimension, _):
            if design.part(dimension.part)?.locked == true {
                editor.show("The part is locked. Unlock it to change its dimension.")
                return
            }
            guard let anchor = DimensionPicking.geometry(of: dimension, in: design)?.labelAnchor else { return }
            let text = DimensionPicking.format(abs(dimension.offset.millimeters))
            dimensionInput = DimensionInput3D(target: target, text: text, initial: text, anchor: anchor)
        }
    }

    func commitDimensionInput() {
        guard let input = dimensionInput else { return }
        // Return on the value as shown moves nothing (it's rounded for
        // show); a new dimension is still added.
        guard input.text != input.initial else {
            dimensionInput = nil
            if let edit = DimensionPicking.editKeepingValue(for: input.target) { editor.perform(edit) }
            return
        }
        switch DimensionPicking.edit(for: input.target, text: input.text, in: editor.design) {
        case .failure(let error):
            PlatformSound.beep()
            editor.show(error.message)
        case .success(let edit):
            dimensionInput = nil
            editor.perform(edit)
        }
    }

    // MARK: Drawing

    @ViewBuilder
    func dimensionLayer(in size: CGSize) -> some View {
        ZStack {
            Canvas { context, _ in
                drawDimensions(in: &context, size: size)
            }
            .allowsHitTesting(false)
            if let input = dimensionInput, let center = screenPoint(input.anchor, in: size) {
                TextField("mm", text: Binding(
                    get: { dimensionInput?.text ?? "" },
                    set: { dimensionInput?.text = $0 }
                ))
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.center)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .frame(width: 86)
                .focused($dimensionInputFocused)
                .onSubmit(commitDimensionInput)
                .onEscape { dimensionInput = nil }
                .position(center)
                .accessibilityLabel("Distance in millimeters")
                .id(input.id)
                .onAppear { dimensionInputFocused = true }
                .onChange(of: dimensionInputFocused) { _, focused in
                    // Clicking elsewhere drops the value, unless the click
                    // opened another one.
                    if !focused, dimensionInput?.id == input.id { dimensionInput = nil }
                }
            }
        }
    }

    /// One dimension line on the board's face, with its value unless it's
    /// being typed.
    func drawMeasure(_ item: ShownDimension, labelled: Bool, in context: inout GraphicsContext, size: CGSize) {
        guard let start = screenPoint(item.geometry.start, in: size), let end = screenPoint(item.geometry.end, in: size) else { return }
        for (from, to) in item.geometry.extensions {
            guard let a = screenPoint(from, in: size), let b = screenPoint(to, in: size) else { continue }
            context.stroke(Path { $0.move(to: a); $0.addLine(to: b) }, with: .color(item.color), style: StrokeStyle(lineWidth: 0.75, dash: [3, 2]))
        }
        context.stroke(Path { $0.move(to: start); $0.addLine(to: end) }, with: .color(item.color), lineWidth: 1.2)
        let length = hypot(end.x - start.x, end.y - start.y)
        if length > 0 {
            let (nx, ny) = (-(end.y - start.y) / length, (end.x - start.x) / length)
            for tip in [start, end] {
                context.stroke(Path {
                    $0.move(to: CGPoint(x: tip.x - nx * 5, y: tip.y - ny * 5))
                    $0.addLine(to: CGPoint(x: tip.x + nx * 5, y: tip.y + ny * 5))
                }, with: .color(item.color), lineWidth: 1.2)
            }
        }
        guard labelled, let center = screenPoint(item.geometry.labelAnchor, in: size) else { return }
        let text = Self.labelText(item.value)
        let rect = Self.labelRect(text, at: center)
        context.fill(Path(roundedRect: rect, cornerRadius: rect.height / 2), with: .color(item.color))
        context.draw(
            Text(text).font(.system(size: 11, weight: .semibold).monospacedDigit()).foregroundStyle(Color(platform: Theme.Canvas.dimensionText)),
            at: center
        )
    }

    private func drawDimensions(in context: inout GraphicsContext, size: CGSize) {
        var items = shownDimensions(in: size)
        // A new dimension waiting for its value.
        if let input = dimensionInput {
            let geometry: DimensionGeometry? = switch input.target {
            case .part(let dimension, _): DimensionPicking.geometry(of: dimension, in: editor.design)
            case .board(let axis): DimensionPicking.boardSizeGeometry(axis, of: editor.design.board, gap: .mm(18 * millimetersPerPoint(in: size)))
            }
            if let geometry {
                items.append(ShownDimension(geometry: geometry, value: .zero, target: input.target, color: Color(platform: Theme.Canvas.selection)))
            }
        }
        for item in items {
            drawMeasure(item, labelled: item.target != dimensionInput?.target, in: &context, size: size)
        }
        for (feature, picked) in [(dimensionPick.first, true), (dimensionPick.hovered, false)] {
            guard let feature, let from = screenPoint(feature.from, in: size), let to = screenPoint(feature.to, in: size) else { continue }
            let color = Color(platform: Theme.Canvas.selection).opacity(picked ? 1 : 0.7)
            if feature.from == feature.to {
                context.fill(Path(ellipseIn: CGRect(x: from.x - 4, y: from.y - 4, width: 8, height: 8)), with: .color(color))
            } else {
                context.stroke(Path { $0.move(to: from); $0.addLine(to: to) }, with: .color(color), style: StrokeStyle(lineWidth: picked ? 3 : 2, lineCap: .round))
            }
        }
    }
}
