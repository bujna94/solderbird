/// What a value typed into a dimension sets: a part's distance (a new
/// dimension, or the existing one `editing`), or the board's width (x) or
/// height (y).
///
/// The Mac app's Dimension tool decides the same in `DimensionPicking`; the
/// web engine uses this one.
public enum DimensionValueTarget: Hashable, Sendable {
    case part(PlacementDimension, editing: ID<PlacementDimension>?)
    case board(PlacementDimension.Axis)
}

extension PlacementDimension {
    /// A typed distance in millimeters: "12.5", "12,5" or "12.5 mm".
    public static func millimeters(typed text: String) -> Double? {
        Double(text.lowercased()
            .replacingOccurrences(of: "mm", with: "")
            .replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: .whitespaces))
    }

    /// A distance as shown: up to two decimals, no trailing zeros.
    public static func format(_ millimeters: Double) -> String {
        let text = String(format: "%.2f", millimeters)
        return text.hasSuffix("00") ? String(text.dropLast(3)) : text.hasSuffix("0") ? String(text.dropLast()) : text
    }
}

extension Design {
    /// Which way a typed distance goes: the side the part is on now, or for a
    /// part flush with its reference, into the board.
    public func typedSide(of dimension: PlacementDimension) -> Double {
        let current = measure(dimension) ?? dimension.offset
        if abs(current.nanometers) > 1_000 { return current.nanometers < 0 ? -1 : 1 }
        if case .board(.max) = dimension.reference { return -1 }
        return 1
    }

    /// The edit a typed value makes. Throws, with why, when the value isn't
    /// usable.
    public func dimensionEdit(for target: DimensionValueTarget, typed text: String) throws -> DesignEdit {
        switch target {
        case .board(let axis):
            guard let value = PlacementDimension.millimeters(typed: text), value >= 1, value <= Board.largestSide.millimeters else {
                throw DesignEditError.invalidValue("Type the board's \(axis == .x ? "width" : "height") in millimeters, like 60.")
            }
            let size = Length.mm(value)
            guard let outline = board.resizedRectangle(width: axis == .x ? size : nil, height: axis == .y ? size : nil) else {
                throw DesignEditError.invalidValue("An imported outline keeps its shape. Choose Rectangle in the inspector to size the board here.")
            }
            return .setOutline(outline)
        case .part(let dimension, let editing):
            guard let value = PlacementDimension.millimeters(typed: text), abs(value) < 10_000 else {
                throw DesignEditError.invalidValue("Type a distance in millimeters, like 12.5.")
            }
            // A plain number is a distance on the side the part is on now; a
            // minus sign puts it on the other side.
            let offset = Length.mm(typedSide(of: dimension) * value)
            return editing.map { .setDimension($0, offset: offset) } ?? .addDimension(dimension, offset: offset)
        }
    }

    /// The edit Return makes on the value as shown. It's rounded for show,
    /// so nothing may move: an existing dimension and the board's size stay
    /// as they are (nil), and a new dimension is added at the distance
    /// measured, not dropped.
    public static func dimensionEditKeepingValue(for target: DimensionValueTarget) -> DesignEdit? {
        guard case .part(let dimension, editing: nil) = target else { return nil }
        return .addDimension(dimension, offset: dimension.offset)
    }
}
