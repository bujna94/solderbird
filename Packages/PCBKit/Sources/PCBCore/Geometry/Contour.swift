/// A closed shape made of straight lines and circular arcs, such as a board
/// outline or a cutout.
public struct Contour: Hashable, Sendable, Codable {
    public enum Segment: Hashable, Sendable, Codable {
        case line(to: Point)
        /// An arc around `center` from the previous point to `to`. When the two
        /// end points coincide the arc is a full circle.
        case arc(center: Point, to: Point, clockwise: Bool)

        public var end: Point {
            switch self {
            case .line(let end), .arc(_, let end, _):
                end
            }
        }
    }

    public var start: Point
    /// Segments in drawing order. The last one must end back at `start`.
    public var segments: [Segment]

    public init(start: Point, segments: [Segment]) {
        self.start = start
        self.segments = segments
    }

    public var isClosed: Bool {
        segments.last?.end == start
    }

    /// A rectangle, optionally with rounded corners, drawn counter-clockwise.
    /// The radius is clamped to half the shorter side.
    public static func rectangle(_ rect: Rect, cornerRadius: Length = .zero) -> Contour {
        let radius = max(.zero, min(cornerRadius, min(rect.width, rect.height) / 2))
        let (x0, y0, x1, y1) = (rect.min.x, rect.min.y, rect.max.x, rect.max.y)
        guard radius > .zero else {
            return Contour(start: rect.min, segments: [
                .line(to: Point(x: x1, y: y0)),
                .line(to: Point(x: x1, y: y1)),
                .line(to: Point(x: x0, y: y1)),
                .line(to: Point(x: x0, y: y0)),
            ])
        }

        // Each side is a straight run followed by a quarter arc into the next side.
        let r = radius
        let corners: [(lineEnd: Point, center: Point, arcEnd: Point)] = [
            (Point(x: x1 - r, y: y0), Point(x: x1 - r, y: y0 + r), Point(x: x1, y: y0 + r)),
            (Point(x: x1, y: y1 - r), Point(x: x1 - r, y: y1 - r), Point(x: x1 - r, y: y1)),
            (Point(x: x0 + r, y: y1), Point(x: x0 + r, y: y1 - r), Point(x: x0, y: y1 - r)),
            (Point(x: x0, y: y0 + r), Point(x: x0 + r, y: y0 + r), Point(x: x0 + r, y: y0)),
        ]
        let start = Point(x: x0 + r, y: y0)
        var segments: [Segment] = []
        var current = start
        for corner in corners {
            if corner.lineEnd != current {
                segments.append(.line(to: corner.lineEnd))
            }
            segments.append(.arc(center: corner.center, to: corner.arcEnd, clockwise: false))
            current = corner.arcEnd
        }
        return Contour(start: start, segments: segments)
    }

    /// A closed polygon through `points`, in their order. Empty for no points.
    public static func polygon(_ points: [Point]) -> Contour {
        guard let first = points.first else { return Contour(start: .zero, segments: []) }
        var ring = points
        if ring.count > 1, ring.last == first { ring.removeLast() }
        return Contour(start: first, segments: ring.dropFirst().map { .line(to: $0) } + [.line(to: first)])
    }

    /// The smallest convex polygon around the contour (arcs flattened),
    /// counter-clockwise.
    public var convexHull: Contour {
        .polygon(Self.convexHull(of: flattened()))
    }

    /// Andrew's monotone chain: the convex hull of `points`, counter-clockwise,
    /// without collinear points.
    public static func convexHull(of points: [Point]) -> [Point] {
        let sorted = Array(Set(points)).sorted { ($0.x, $0.y) < ($1.x, $1.y) }
        guard sorted.count > 2 else { return sorted }
        func cross(_ o: Point, _ a: Point, _ b: Point) -> Double {
            Double((a.x - o.x).nanometers) * Double((b.y - o.y).nanometers)
                - Double((a.y - o.y).nanometers) * Double((b.x - o.x).nanometers)
        }
        var lower: [Point] = []
        for point in sorted {
            while lower.count >= 2, cross(lower[lower.count - 2], lower[lower.count - 1], point) <= 0 { lower.removeLast() }
            lower.append(point)
        }
        var upper: [Point] = []
        for point in sorted.reversed() {
            while upper.count >= 2, cross(upper[upper.count - 2], upper[upper.count - 1], point) <= 0 { upper.removeLast() }
            upper.append(point)
        }
        return Array(lower.dropLast() + upper.dropLast())
    }

    public static func circle(center: Point, radius: Length) -> Contour {
        let start = Point(x: center.x + radius, y: center.y)
        return Contour(start: start, segments: [.arc(center: center, to: start, clockwise: false)])
    }

    /// The contour as a polygon, with arcs split into straight pieces that stray
    /// from the true arc by at most `tolerance`. The start point isn't repeated
    /// at the end.
    public func flattened(tolerance: Length = .mm(0.005)) -> [Point] {
        var points = [start]
        var current = start
        for segment in segments {
            switch segment {
            case .line(let end):
                points.append(end)
            case .arc(let center, let end, let clockwise):
                points += arcPoints(from: current, to: end, center: center, clockwise: clockwise, tolerance: tolerance)
            }
            current = segment.end
        }
        if points.count > 1, points.last == start {
            points.removeLast()
        }
        return points
    }

    public var bounds: Rect {
        Rect.bounding(flattened()) ?? Rect(start, start)
    }

    /// Enclosed area in mm², exact for arcs.
    public var area: Double {
        // Shoelace formula over the chords, plus the circular segment between
        // each arc and its chord.
        var twiceArea = 0.0
        var current = start
        for segment in segments {
            let end = segment.end
            twiceArea += Double(current.x.nanometers) * Double(end.y.nanometers) - Double(end.x.nanometers) * Double(current.y.nanometers)
            if case .arc(let center, _, let clockwise) = segment {
                let arc = ArcGeometry(from: current, to: end, center: center, clockwise: clockwise)
                twiceArea += arc.radius * arc.radius * (arc.sweep - sin(arc.sweep))
            }
            current = end
        }
        return abs(twiceArea) / 2 / 1e12
    }

    /// Whether `point` lies inside the contour (even-odd rule).
    public func contains(_ point: Point) -> Bool {
        let px = Double(point.x.nanometers)
        let py = Double(point.y.nanometers)
        var inside = false
        for (a, b) in edges(of: flattened()) {
            let (ax, ay) = (Double(a.x.nanometers), Double(a.y.nanometers))
            let (bx, by) = (Double(b.x.nanometers), Double(b.y.nanometers))
            if (ay > py) != (by > py), px < (bx - ax) * (py - ay) / (by - ay) + ax {
                inside.toggle()
            }
        }
        return inside
    }

    /// Shortest distance from `point` to the contour's edge.
    public func distance(from point: Point) -> Length {
        let px = Double(point.x.nanometers)
        let py = Double(point.y.nanometers)
        var best = Double.infinity
        for (a, b) in edges(of: flattened()) {
            best = min(best, segmentDistance(px, py, a, b))
        }
        return best.isFinite ? .nm(Int64(best.rounded())) : point.distance(to: start)
    }
}

private func edges(of points: [Point]) -> Zip2Sequence<[Point], ArraySlice<Point>> {
    zip(points, points.dropFirst() + points.prefix(1))
}

private func segmentDistance(_ px: Double, _ py: Double, _ a: Point, _ b: Point) -> Double {
    let (ax, ay) = (Double(a.x.nanometers), Double(a.y.nanometers))
    let (dx, dy) = (Double(b.x.nanometers) - ax, Double(b.y.nanometers) - ay)
    let lengthSquared = dx * dx + dy * dy
    let t = lengthSquared == 0 ? 0 : max(0, min(1, ((px - ax) * dx + (py - ay) * dy) / lengthSquared))
    let (cx, cy) = (ax + t * dx - px, ay + t * dy - py)
    return (cx * cx + cy * cy).squareRoot()
}

/// Radius and angles of an arc, in nanometers and radians.
private struct ArcGeometry {
    var radius: Double
    var startAngle: Double
    /// Signed: positive counter-clockwise, negative clockwise. A full turn when
    /// the arc starts and ends at the same point.
    var sweep: Double

    init(from start: Point, to end: Point, center: Point, clockwise: Bool) {
        let (sx, sy) = (Double(start.x.nanometers - center.x.nanometers), Double(start.y.nanometers - center.y.nanometers))
        let (ex, ey) = (Double(end.x.nanometers - center.x.nanometers), Double(end.y.nanometers - center.y.nanometers))
        radius = (sx * sx + sy * sy).squareRoot()
        startAngle = atan2(sy, sx)
        sweep = atan2(ey, ex) - startAngle
        if clockwise {
            while sweep >= 0 { sweep -= 2 * .pi }
        } else {
            while sweep <= 0 { sweep += 2 * .pi }
        }
    }
}

/// Points along an arc after `start`, ending exactly at `end`.
private func arcPoints(from start: Point, to end: Point, center: Point, clockwise: Bool, tolerance: Length) -> [Point] {
    let arc = ArcGeometry(from: start, to: end, center: center, clockwise: clockwise)
    guard arc.radius > 0 else { return [end] }

    let deviation = min(max(Double(tolerance.nanometers), 1), arc.radius)
    let maxStep = 2 * acos(1 - deviation / arc.radius)
    let count = max(1, Int((abs(arc.sweep) / maxStep).rounded(.up)))
    var points: [Point] = []
    points.reserveCapacity(count)
    for index in 1..<count {
        let angle = arc.startAngle + arc.sweep * Double(index) / Double(count)
        points.append(Point(
            x: .nm(center.x.nanometers + Int64((arc.radius * cos(angle)).rounded())),
            y: .nm(center.y.nanometers + Int64((arc.radius * sin(angle)).rounded()))
        ))
    }
    points.append(end)
    return points
}
