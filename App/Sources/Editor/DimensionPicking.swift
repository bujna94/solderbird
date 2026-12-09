import Foundation
import PCBCore

/// Where a dimension is drawn, in board coordinates.
struct DimensionGeometry {
    var start: Point
    var end: Point
    /// Lines from the measured features to the dimension line.
    var extensions: [(Point, Point)]
    var labelAnchor: Point
}

/// The Dimension tool's picking and layout, shared by the 2D and 3D views.
enum DimensionPicking {
    /// The feature nearest `point`, within `reach` millimeters.
    static func feature(near point: Point, reach: Double, in design: Design) -> DimensionFeature? {
        var candidates: [DimensionFeature] = []
        func addBox(_ rect: Rect, owner: DimensionFeature.Owner) {
            let (l, r, b, t) = (rect.min.x, rect.max.x, rect.min.y, rect.max.y)
            candidates += [
                DimensionFeature(owner: owner, x: .min, y: nil, from: Point(x: l, y: b), to: Point(x: l, y: t)),
                DimensionFeature(owner: owner, x: .max, y: nil, from: Point(x: r, y: b), to: Point(x: r, y: t)),
                DimensionFeature(owner: owner, x: nil, y: .min, from: Point(x: l, y: b), to: Point(x: r, y: b)),
                DimensionFeature(owner: owner, x: nil, y: .max, from: Point(x: l, y: t), to: Point(x: r, y: t)),
                DimensionFeature(owner: owner, x: .center, y: .center, from: rect.center, to: rect.center),
            ]
        }
        for part in design.parts {
            if let bounds = design.dimensionBounds(of: part.id) { addBox(bounds, owner: .part(part.id)) }
        }
        addBox(design.board.bounds, owner: .board)
        for hole in design.board.holes {
            candidates.append(DimensionFeature(owner: .hole(hole.id), x: .center, y: .center, from: hole.position, to: hole.position))
        }
        let scored = candidates.map { ($0, distance(point, toSegment: $0.from, $0.to)) }.filter { $0.1 <= reach }
        // Centers win ties with the edges around them, being harder to hit.
        return scored.min { a, b in
            let (da, db) = (a.1 - (a.0.from == a.0.to ? reach / 2 : 0), b.1 - (b.0.from == b.0.to ? reach / 2 : 0))
            return da < db
        }?.0
    }

    private static func distance(_ p: Point, toSegment a: Point, _ b: Point) -> Double {
        let (px, py) = (p.x.millimeters, p.y.millimeters)
        let (ax, ay, bx, by) = (a.x.millimeters, a.y.millimeters, b.x.millimeters, b.y.millimeters)
        let (dx, dy) = (bx - ax, by - ay)
        let lengthSquared = dx * dx + dy * dy
        let t = lengthSquared == 0 ? 0 : max(0, min(1, ((px - ax) * dx + (py - ay) * dy) / lengthSquared))
        return hypot(px - (ax + t * dx), py - (ay + t * dy))
    }

    /// The dimension two picks make: along the axis both have a meaning on
    /// (the longer separation when both do), positioning the first part picked.
    static func dimension(from a: DimensionFeature, to b: DimensionFeature, in design: Design) -> PlacementDimension? {
        var axes: [PlacementDimension.Axis] = []
        if a.x != nil, b.x != nil { axes.append(.x) }
        if a.y != nil, b.y != nil { axes.append(.y) }
        guard let firstAxis = axes.first else { return nil }
        let separation = (b.midpoint - a.midpoint)
        let axis = axes.count == 1 ? firstAxis : (abs(separation.x.nanometers) >= abs(separation.y.nanometers) ? .x : .y)

        let (driven, reference): (DimensionFeature, DimensionFeature)
        if case .part = a.owner { (driven, reference) = (a, b) } else if case .part = b.owner { (driven, reference) = (b, a) } else { return nil }
        guard case .part(let part) = driven.owner, driven.owner != reference.owner,
              let anchor = axis == .x ? driven.x : driven.y,
              let referenceAnchor = axis == .x ? reference.x : reference.y
        else { return nil }
        let target: PlacementDimension.Reference = switch reference.owner {
        case .board: .board(referenceAnchor)
        case .hole(let id): .hole(id)
        case .part(let id): .part(id, referenceAnchor)
        }
        var dimension = PlacementDimension(axis: axis, part: part, anchor: anchor, reference: target)
        dimension.offset = design.measure(dimension) ?? .zero
        return dimension
    }

    /// Two opposite edges of the board measure its width (x) or height (y).
    static func boardSizeAxis(_ a: DimensionFeature, _ b: DimensionFeature) -> PlacementDimension.Axis? {
        guard a.owner == .board, b.owner == .board else { return nil }
        let ends: Set<PlacementDimension.Anchor?> = [.min, .max]
        if a.x != b.x, ends.contains(a.x), ends.contains(b.x) { return .x }
        if a.y != b.y, ends.contains(a.y), ends.contains(b.y) { return .y }
        return nil
    }

    /// Where a dimension is drawn: a line along its axis through the middle
    /// of its part, from the part's feature to the reference. Parts in
    /// `moving` are shown moved by `offset`.
    static func geometry(of dimension: PlacementDimension, in design: Design, moving: Set<ID<Part>> = [], by offset: Point = .zero) -> DimensionGeometry? {
        guard var bounds = design.dimensionBounds(of: dimension.part),
              let reference = design.coordinate(of: dimension.reference, along: dimension.axis)
        else { return nil }
        if moving.contains(dimension.part) { bounds = Rect(bounds.min + offset, bounds.max + offset) }
        let feature = Design.coordinate(dimension.anchor, of: bounds, along: dimension.axis)
        let across = Design.coordinate(.center, of: bounds, along: dimension.axis == .x ? .y : .x)
        func point(along: Length, across: Length) -> Point {
            dimension.axis == .x ? Point(x: along, y: across) : Point(x: across, y: along)
        }
        let start = point(along: feature, across: across)
        let end = point(along: reference, across: across)
        var extensions: [(Point, Point)] = []
        switch dimension.reference {
        case .hole(let id):
            if let hole = design.board.holes.first(where: { $0.id == id }) { extensions.append((hole.position, end)) }
        case .part(let other, _):
            if let box = design.dimensionBounds(of: other) {
                let (low, high) = dimension.axis == .x ? (box.min.y, box.max.y) : (box.min.x, box.max.x)
                if across < low { extensions.append((point(along: reference, across: low), end)) }
                if across > high { extensions.append((point(along: reference, across: high), end)) }
            }
        case .board:
            break
        }
        let middle = Length.nm((feature.nanometers + reference.nanometers) / 2)
        return DimensionGeometry(start: start, end: end, extensions: extensions, labelAnchor: point(along: middle, across: across))
    }

    /// The board's width below it, or its height to its left, `gap` away.
    static func boardSizeGeometry(_ axis: PlacementDimension.Axis, of board: Board, gap: Length) -> DimensionGeometry {
        let box = board.bounds
        if axis == .x {
            let y = box.min.y - gap
            let (start, end) = (Point(x: box.min.x, y: y), Point(x: box.max.x, y: y))
            return DimensionGeometry(start: start, end: end, extensions: [(box.min, start), (Point(x: box.max.x, y: box.min.y), end)], labelAnchor: Point(x: box.center.x, y: y))
        }
        let x = box.min.x - gap
        let (start, end) = (Point(x: x, y: box.min.y), Point(x: x, y: box.max.y))
        return DimensionGeometry(start: start, end: end, extensions: [(box.min, start), (Point(x: box.min.x, y: box.max.y), end)], labelAnchor: Point(x: x, y: box.center.y))
    }

    /// A typed distance in millimeters: "12.5", "12,5" or "12.5 mm".
    static func millimeters(from text: String) -> Double? {
        Double(text.lowercased()
            .replacingOccurrences(of: "mm", with: "")
            .replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: .whitespaces))
    }

    /// The edit a typed value makes: a part's dimension (new, or `editing`
    /// an existing one) or the board's size. Nil, with why, when the value
    /// isn't usable.
    static func edit(for target: DimensionTarget, text: String, in design: Design) -> Result<DesignEdit, DimensionInputError> {
        switch target {
        case .board(let axis):
            guard let value = millimeters(from: text), value >= 1, value <= Board.largestSide.millimeters else {
                return .failure(DimensionInputError(message: "Type the board's \(axis == .x ? "width" : "height") in millimeters, like 60."))
            }
            let size = Length.mm(value)
            guard let outline = design.board.resizedRectangle(width: axis == .x ? size : nil, height: axis == .y ? size : nil) else {
                return .failure(DimensionInputError(message: "An imported outline keeps its shape. Choose Rectangle in the inspector to size the board here."))
            }
            return .success(.setOutline(outline))
        case .part(let dimension, let editing):
            guard let value = millimeters(from: text), abs(value) < 10_000 else {
                return .failure(DimensionInputError(message: "Type a distance in millimeters, like 12.5."))
            }
            // A plain number is a distance on the side the part is on now; a
            // minus sign puts it on the other side.
            let offset = Length.mm(side(of: dimension, in: design) * value)
            return .success(editing.map { .setDimension($0, offset: offset) } ?? .addDimension(dimension, offset: offset))
        }
    }

    /// The edit Return makes on the value as shown. It's rounded for show,
    /// so nothing may move: an existing dimension and the board's size stay
    /// as they are (nil), and a new dimension is added at the distance
    /// measured, not dropped.
    static func editKeepingValue(for target: DimensionTarget) -> DesignEdit? {
        guard case .part(let dimension, editing: nil) = target else { return nil }
        return .addDimension(dimension, offset: dimension.offset)
    }

    /// Which way a typed distance goes: the side the part is on now, or for a
    /// part flush with its reference, into the board.
    static func side(of dimension: PlacementDimension, in design: Design) -> Double {
        let current = design.measure(dimension) ?? dimension.offset
        if abs(current.nanometers) > 1_000 { return current.nanometers < 0 ? -1 : 1 }
        if case .board(.max) = dimension.reference { return -1 }
        return 1
    }

    static func format(_ millimeters: Double) -> String {
        let text = String(format: "%.2f", millimeters)
        return text.hasSuffix("00") ? String(text.dropLast(3)) : text.hasSuffix("0") ? String(text.dropLast()) : text
    }
}

/// What a typed dimension value sets.
enum DimensionTarget: Equatable {
    /// A part's distance: a new dimension, or the existing one `editing`.
    case part(PlacementDimension, editing: ID<PlacementDimension>?)
    /// The board's width (x) or height (y).
    case board(PlacementDimension.Axis)
}

struct DimensionInputError: Error {
    let message: String
}
