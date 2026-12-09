import PCBCore

/// Where a part's reference designator is printed and how it's turned.
struct LabelPlacement: Hashable {
    var center: Point
    /// Reads bottom to top instead of left to right.
    var vertical: Bool
    /// Bottom-side text is mirrored so it reads correctly when the board is
    /// turned over.
    var mirrored: Bool
}

/// Lays out reference designators on the silkscreen.
enum ReferenceLabel {
    /// Where to print `text` for a part, or nil when there's no good spot.
    ///
    /// Tries the courtyard center first, running along the longer side, as
    /// long as the text fits inside the courtyard without touching a pad
    /// (fabs clip silkscreen off exposed copper, which would cut the text).
    /// Otherwise the label goes just above the courtyard, if that's still on
    /// the board. This is the single place to improve label placement, e.g.
    /// by also avoiding neighboring parts.
    ///
    /// - Parameters:
    ///   - courtyard: The part's courtyard bounds in board coordinates.
    ///   - pads: Bounds of the part's pads exposed on the label's side.
    ///   - board: The board's bounds; labels never leave the board.
    static func placement(
        text: String,
        courtyard: Rect,
        pads: [Rect],
        board: Rect,
        side: BoardSide,
        style: ExportOptions.ReferenceText
    ) -> LabelPlacement? {
        let ink = inkWidth(of: text, height: style.height)
        guard ink > .zero else { return nil }
        let mirrored = side == .bottom

        let vertical = courtyard.height > courtyard.width
        let centered = LabelPlacement(center: courtyard.center, vertical: vertical, mirrored: mirrored)
        let centeredBox = bounds(of: centered, inkWidth: ink, style: style)
        if courtyard.contains(centeredBox.min), courtyard.contains(centeredBox.max),
           !pads.contains(where: { overlaps($0, centeredBox) }) {
            return centered
        }

        let lift = style.strokeWidth + (style.height + style.strokeWidth) / 2
        let above = LabelPlacement(
            center: Point(x: courtyard.center.x, y: courtyard.max.y + lift),
            vertical: false,
            mirrored: mirrored
        )
        let aboveBox = bounds(of: above, inkWidth: ink, style: style)
        return board.contains(aboveBox.min) && board.contains(aboveBox.max) ? above : nil
    }

    /// The text's strokes in board coordinates.
    static func strokes(text: String, at placement: LabelPlacement, style: ExportOptions.ReferenceText) -> [[Point]] {
        let lines = StrokeFont.polylines(text)
        guard let (minX, maxX) = horizontalExtent(of: lines) else { return [] }
        let scale = Double(style.height.nanometers) / Double(StrokeFont.capHeight)
        // Center the inked part horizontally and the capital height
        // vertically, so descenders don't push the label off center.
        let centerX = Double(minX + maxX) / 2
        let centerY = Double(StrokeFont.capHeight) / 2
        return lines.map { line in
            line.map { vertex in
                var x = Length.nm(Int64(((Double(vertex.x) - centerX) * scale).rounded()))
                let y = Length.nm(Int64(((Double(vertex.y) - centerY) * scale).rounded()))
                if placement.mirrored { x = -x }
                let local = placement.vertical ? Point(x: -y, y: x) : Point(x: x, y: y)
                return placement.center + local
            }
        }
    }

    static func inkWidth(of text: String, height: Length) -> Length {
        guard let (minX, maxX) = horizontalExtent(of: StrokeFont.polylines(text)) else { return .zero }
        return height * (Double(maxX - minX) / Double(StrokeFont.capHeight))
    }

    /// The area the label's capitals cover, including the pen width.
    private static func bounds(of placement: LabelPlacement, inkWidth: Length, style: ExportOptions.ReferenceText) -> Rect {
        let along = (inkWidth + style.strokeWidth) / 2
        let across = (style.height + style.strokeWidth) / 2
        let half = placement.vertical ? Point(x: across, y: along) : Point(x: along, y: across)
        return Rect(placement.center - half, placement.center + half)
    }

    private static func overlaps(_ a: Rect, _ b: Rect) -> Bool {
        a.min.x < b.max.x && b.min.x < a.max.x && a.min.y < b.max.y && b.min.y < a.max.y
    }

    private static func horizontalExtent(of lines: [[(x: Int, y: Int)]]) -> (Int, Int)? {
        let xs = lines.flatMap { $0.map(\.x) }
        guard let low = xs.min(), let high = xs.max() else { return nil }
        return (low, high)
    }
}
