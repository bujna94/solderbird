public enum BoardSide: String, Hashable, Sendable, Codable {
    case top
    case bottom
}

/// Where a footprint sits on the board.
///
/// A footprint is defined in its own coordinates as seen from the top. To place
/// it, it is mirrored left-to-right if it's on the bottom side, rotated about its
/// origin, then moved to `position`.
public struct Placement: Hashable, Sendable, Codable {
    public var position: Point
    public var rotation: Angle
    public var side: BoardSide

    public init(position: Point = .zero, rotation: Angle = .zero, side: BoardSide = .top) {
        self.position = position
        self.rotation = rotation
        self.side = side
    }

    /// Maps a point from footprint coordinates to board coordinates.
    public func apply(to local: Point) -> Point {
        var point = local
        if side == .bottom {
            point.x = -point.x
        }
        return position + rotate(point, by: rotation)
    }
}

/// Rotates counter-clockwise about the origin. Quarter turns are exact; other
/// angles round to the nearest nanometer.
func rotate(_ point: Point, by angle: Angle) -> Point {
    switch angle.normalized.millidegrees {
    case 0:
        return point
    case 90_000:
        return Point(x: -point.y, y: point.x)
    case 180_000:
        return Point(x: -point.x, y: -point.y)
    case 270_000:
        return Point(x: point.y, y: -point.x)
    default:
        let cosine = cos(angle.radians)
        let sine = sin(angle.radians)
        let x = Double(point.x.nanometers)
        let y = Double(point.y.nanometers)
        return Point(
            x: .nm(Int64((x * cosine - y * sine).rounded())),
            y: .nm(Int64((x * sine + y * cosine).rounded()))
        )
    }
}
