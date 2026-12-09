import PCBCore

/// The aperture that flashes a pad of `shape` and `size`, turned by
/// `rotation` and grown by `expansion` on every side (for solder mask and
/// paste). Nil when the expansion shrinks the pad to nothing.
///
/// Standard apertures can't rotate, so they're used only when the pad sits at
/// a multiple of 90°; anything else, and every rounded rectangle, becomes a
/// macro instance with its geometry precomputed.
func padAperture(shape: Pad.Shape, size: Size, rotation: Angle, expansion: Length = .zero) -> ApertureShape? {
    let width = size.width + expansion * 2
    let height = size.height + expansion * 2
    guard width > .zero, height > .zero else { return nil }

    let angle = rotation.normalized.millidegrees
    let axisAligned = angle % 90_000 == 0
    // A quarter turn swaps which side runs along X.
    let swapsAxes = angle == 90_000 || angle == 270_000
    let turn = Placement(rotation: rotation)

    func rectangle() -> ApertureShape {
        if axisAligned {
            return swapsAxes ? .rectangle(width: height, height: width) : .rectangle(width: width, height: height)
        }
        let half = Point(x: width / 2, y: height / 2)
        let corners = [
            Point(x: -half.x, y: -half.y), Point(x: half.x, y: -half.y),
            Point(x: half.x, y: half.y), Point(x: -half.x, y: half.y),
        ]
        return .macro(.rotatedRect, corners.map(turn.apply).flatMap { [$0.x, $0.y] })
    }

    func oval() -> ApertureShape {
        if width == height { return .circle(diameter: width) }
        if axisAligned {
            return swapsAxes ? .obround(width: height, height: width) : .obround(width: width, height: height)
        }
        let diameter = min(width, height)
        let reach = (max(width, height) - diameter) / 2
        let end = width > height ? Point(x: reach, y: .zero) : Point(x: .zero, y: reach)
        let ends = [Point.zero - end, end].map(turn.apply)
        return .macro(.oval, [diameter] + ends.flatMap { [$0.x, $0.y] })
    }

    switch shape {
    case .circle:
        return .circle(diameter: min(width, height))
    case .rectangle, .polygon:
        // Polygon pads are flashed by `padAperture(_:expansion:)` with their
        // outline; their bounding box is only a stand-in here.
        return rectangle()
    case .oval:
        return oval()
    case .roundedRectangle(let ratio):
        // The radius follows the copper pad and grows with the expansion, so
        // the opening keeps an even margin around the curved corners.
        let radius = min(size.width, size.height) * min(max(ratio, 0), 0.5) + expansion
        if radius <= .zero { return rectangle() }
        if radius * 2 >= min(width, height) { return oval() }
        let inner = Point(x: width / 2 - radius, y: height / 2 - radius)
        let centers = [
            Point(x: -inner.x, y: -inner.y), Point(x: inner.x, y: -inner.y),
            Point(x: inner.x, y: inner.y), Point(x: -inner.x, y: inner.y),
        ]
        return .macro(.roundRect, [radius] + centers.map(turn.apply).flatMap { [$0.x, $0.y] })
    }
}

/// The aperture that flashes `placed` at its center, grown by `expansion`.
/// Polygon pads become an outline macro of their exact shape as it lies on
/// the board (bottom-side parts mirrored), grown or shrunk with round
/// corners; every other shape is a standard aperture or a fixed macro.
func padAperture(_ placed: PlacedPad, expansion: Length = .zero) -> ApertureShape? {
    guard case .polygon = placed.pad.shape else {
        return padAperture(shape: placed.pad.shape, size: placed.pad.size, rotation: placed.rotation, expansion: expansion)
    }
    let center = placed.center
    let ring = placed.pad.contour.transformed(by: placed.part.placement).flattened().map { $0 - center }
    guard ring.count >= 3 else { return nil }
    var region = PolygonSet(rings: [ring], fillRule: .nonZero)
    if expansion != .zero {
        region = region.offset(by: expansion)
    }
    guard !region.isEmpty else { return nil }
    return .outline(region.polygons)
}
