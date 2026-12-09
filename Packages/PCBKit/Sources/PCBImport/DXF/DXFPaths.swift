import PCBCore

// Geometry between reading and building contours. It's kept in `Double`
// millimeters rather than `Length` because endpoints are compared with a
// tolerance and splines are evaluated in floating point; rounding to whole
// nanometers happens once, when the final contours are built.

struct Vec: Hashable {
    var x: Double
    var y: Double

    static func + (a: Vec, b: Vec) -> Vec { Vec(x: a.x + b.x, y: a.y + b.y) }
    static func - (a: Vec, b: Vec) -> Vec { Vec(x: a.x - b.x, y: a.y - b.y) }
    static func * (a: Vec, s: Double) -> Vec { Vec(x: a.x * s, y: a.y * s) }

    var length: Double { (x * x + y * y).squareRoot() }
    var angle: Double { atan2(y, x) }

    func distance(to other: Vec) -> Double { (other - self).length }

    static func polar(_ radius: Double, _ angle: Double) -> Vec {
        Vec(x: radius * cos(angle), y: radius * sin(angle))
    }
}

/// A straight line or circular arc with explicit ends.
enum Primitive {
    case line(from: Vec, to: Vec)
    /// `sweep` is signed: positive counter-clockwise. ±2π is a full circle,
    /// with `from == to`.
    case arc(center: Vec, from: Vec, to: Vec, sweep: Double)

    var from: Vec {
        switch self {
        case .line(let from, _), .arc(_, let from, _, _): from
        }
    }

    var to: Vec {
        switch self {
        case .line(_, let to), .arc(_, _, let to, _): to
        }
    }

    var reversed: Primitive {
        switch self {
        case .line(let from, let to): .line(from: to, to: from)
        case .arc(let center, let from, let to, let sweep): .arc(center: center, from: to, to: from, sweep: -sweep)
        }
    }

    var midpoint: Vec {
        switch self {
        case .line(let from, let to):
            return (from + to) * 0.5
        case .arc(let center, let from, _, let sweep):
            let offset = from - center
            return center + .polar(offset.length, offset.angle + sweep / 2)
        }
    }

    var isFullCircle: Bool {
        if case .arc(_, _, _, let sweep) = self { abs(sweep) > 2 * .pi - 1e-9 } else { false }
    }

    /// Twice the signed area this primitive adds to a closed loop: the
    /// shoelace term of its chord, plus the circular segment between an arc
    /// and its chord.
    var twiceSignedArea: Double {
        var area = from.x * to.y - to.x * from.y
        if case .arc(let center, let from, _, let sweep) = self {
            let radius = from.distance(to: center)
            area += radius * radius * (sweep - sin(sweep))
        }
        return area
    }

    func mapped(_ transform: (Vec) -> Vec, mirrors: Bool) -> Primitive {
        switch self {
        case .line(let from, let to):
            .line(from: transform(from), to: transform(to))
        case .arc(let center, let from, let to, let sweep):
            .arc(center: transform(center), from: transform(from), to: transform(to), sweep: mirrors ? -sweep : sweep)
        }
    }
}

/// Primitives joined end to end, from one DXF entity or chained from several.
struct Path {
    var primitives: [Primitive]
    /// True for entities that are closed by definition (circles, closed
    /// polylines), which skip endpoint chaining.
    var isClosed: Bool

    var start: Vec { primitives[0].from }
    var end: Vec { primitives[primitives.count - 1].to }

    var reversed: Path {
        Path(primitives: primitives.reversed().map(\.reversed), isClosed: isClosed)
    }

    /// A point halfway along the path's primitives, used to tell apart two
    /// paths that share both ends.
    var midpoint: Vec {
        if primitives.count % 2 == 1 {
            return primitives[primitives.count / 2].midpoint
        }
        return primitives[primitives.count / 2].from
    }

    /// The lower-left corner of the path's exact bounding box, counting the
    /// points where arcs cross an axis direction.
    var lowerLeft: Vec {
        var low = start
        for primitive in primitives {
            var points = [primitive.to]
            if case .arc(let center, let from, _, let sweep) = primitive {
                let radius = from.distance(to: center)
                let startAngle = (from - center).angle
                for quarter in [Double.pi, 1.5 * .pi] {
                    // How far the arc has to turn, in its own direction, to
                    // reach this angle.
                    var turn = (sweep >= 0 ? quarter - startAngle : startAngle - quarter)
                        .truncatingRemainder(dividingBy: 2 * .pi)
                    if turn < 0 { turn += 2 * .pi }
                    if turn <= abs(sweep) { points.append(center + .polar(radius, quarter)) }
                }
            }
            for point in points {
                low = Vec(x: min(low.x, point.x), y: min(low.y, point.y))
            }
        }
        return low
    }

    /// Positive when the closed path runs counter-clockwise.
    var signedArea: Double {
        primitives.reduce(0) { $0 + $1.twiceSignedArea } / 2
    }
}

/// Turns entities into paths in millimeters.
struct PathBuilder {
    var scale: Double
    /// Largest distance between a curve and the straight pieces that replace
    /// it, in millimeters.
    var curveTolerance: Double
    private(set) var tiltedEntityCount = 0
    private(set) var invalidSplineCount = 0

    init(scale: Double, curveTolerance: Double) {
        self.scale = scale
        self.curveTolerance = curveTolerance
    }

    mutating func paths(for kind: DXFEntity.Kind) -> [Path] {
        switch kind {
        case .line(let start, let end):
            let from = point(start), to = point(end)
            return [Path(primitives: [.line(from: from, to: to)], isClosed: false)]

        case .arc(let center, let radius, let startAngle, let endAngle, let extrusion):
            guard let mirrored = isMirrored(extrusion), radius > 0 else { return [] }
            // DXF arcs always run counter-clockwise from start to end angle.
            // Equal angles mean a full turn.
            var sweepDegrees = (endAngle - startAngle).truncatingRemainder(dividingBy: 360)
            if sweepDegrees <= 0 { sweepDegrees += 360 }
            let start = startAngle * .pi / 180
            let sweep = sweepDegrees * .pi / 180
            let c = Vec(x: center.x, y: center.y)
            let from = c + .polar(radius, start)
            let to = sweepDegrees == 360 ? from : c + .polar(radius, start + sweep)
            let arc = Primitive.arc(center: c, from: from, to: to, sweep: sweep)
            return [Path(primitives: [objectToWorld(arc, mirrored: mirrored)], isClosed: sweepDegrees == 360)]

        case .circle(let center, let radius, let extrusion):
            guard let mirrored = isMirrored(extrusion), radius > 0 else { return [] }
            let c = Vec(x: center.x, y: center.y)
            let from = c + Vec(x: radius, y: 0)
            let circle = Primitive.arc(center: c, from: from, to: from, sweep: 2 * .pi)
            return [Path(primitives: [objectToWorld(circle, mirrored: mirrored)], isClosed: true)]

        case .polyline(let polyline):
            guard let mirrored = isMirrored(polyline.extrusion) else { return [] }
            return self.polyline(polyline).map { path in
                Path(primitives: path.primitives.map { objectToWorld($0, mirrored: mirrored) }, isClosed: path.isClosed)
            }

        case .spline(let spline):
            let points = splinePoints(spline)
            guard points.count >= 2 else { return [] }
            return [polygonPath(points.map(point), closeIfNeeded: spline.isClosed)]

        case .ellipse(let ellipse):
            guard isMirrored(ellipse.extrusion) != nil else { return [] }
            return ellipsePath(ellipse).map { [$0] } ?? []

        case .insert:
            return []
        }
    }

    // MARK: - Coordinate systems

    private func point(_ vector: DXFVector) -> Vec {
        Vec(x: vector.x * scale, y: vector.y * scale)
    }

    /// Whether an entity with this extrusion direction is mirrored when seen
    /// from above, or nil when it isn't flat in the XY plane at all.
    ///
    /// Arcs, circles and 2D polylines are stored in an object coordinate
    /// system derived from the extrusion. For a direction of (0, 0, -1),
    /// which some tools write for shapes drawn "from below", DXF's arbitrary
    /// axis algorithm gives an X axis of (-1, 0, 0) and Y of (0, 1, 0): X is
    /// mirrored, and counter-clockwise turns into clockwise.
    private mutating func isMirrored(_ extrusion: DXFVector) -> Bool? {
        let length = (extrusion.x * extrusion.x + extrusion.y * extrusion.y + extrusion.z * extrusion.z).squareRoot()
        guard length > 0 else { return false }
        let z = extrusion.z / length
        if z > 1 - 1e-9 { return false }
        if z < -1 + 1e-9 { return true }
        tiltedEntityCount += 1
        return nil
    }

    private func objectToWorld(_ primitive: Primitive, mirrored: Bool) -> Primitive {
        primitive.mapped({ Vec(x: (mirrored ? -$0.x : $0.x) * scale, y: $0.y * scale) }, mirrors: mirrored)
    }

    // MARK: - Polylines

    /// The polyline in object coordinates, unscaled.
    private func polyline(_ polyline: DXFPolyline) -> [Path] {
        var vertices = polyline.vertices
        // Some tools close a polyline by repeating the first vertex and also
        // setting the closed flag; the repeat would add a zero-length segment.
        if polyline.isClosed, vertices.count > 1,
           let first = vertices.first?.point, let last = vertices.last?.point,
           first.x == last.x, first.y == last.y {
            vertices.removeLast()
        }
        guard vertices.count >= 2 else { return [] }

        let segmentCount = polyline.isClosed ? vertices.count : vertices.count - 1
        var primitives: [Primitive] = []
        for index in 0..<segmentCount {
            let vertex = vertices[index]
            let next = vertices[(index + 1) % vertices.count]
            let from = Vec(x: vertex.point.x, y: vertex.point.y)
            let to = Vec(x: next.point.x, y: next.point.y)
            guard from != to else { continue }
            primitives.append(bulgeSegment(from: from, to: to, bulge: vertex.bulge))
        }
        guard !primitives.isEmpty else { return [] }
        return [Path(primitives: primitives, isClosed: polyline.isClosed)]
    }

    /// A polyline segment: straight, or an arc whose included angle is four
    /// times the arctangent of the bulge.
    private func bulgeSegment(from: Vec, to: Vec, bulge: Double) -> Primitive {
        guard abs(bulge) > 1e-12 else { return .line(from: from, to: to) }
        let chord = to - from
        // The center sits on the chord's perpendicular bisector, to the left
        // of the chord for counter-clockwise (positive) bulges below a half
        // circle.
        let offset = (1 - bulge * bulge) / (4 * bulge)
        let center = (from + to) * 0.5 + Vec(x: -chord.y, y: chord.x) * offset
        return .arc(center: center, from: from, to: to, sweep: 4 * atan(bulge))
    }

    // MARK: - Curves approximated by lines

    /// A path of straight lines through `points`. A curve flagged closed
    /// whose ends don't quite meet is closed with one more line.
    private func polygonPath(_ points: [Vec], closeIfNeeded: Bool) -> Path {
        var points = points
        if closeIfNeeded, let first = points.first, points.last != first {
            points.append(first)
        }
        var primitives: [Primitive] = []
        for (from, to) in zip(points, points.dropFirst()) where from != to {
            primitives.append(.line(from: from, to: to))
        }
        return Path(primitives: primitives, isClosed: false)
    }

    private func ellipsePath(_ ellipse: DXFEllipse) -> Path? {
        let center = point(ellipse.center)
        let major = point(ellipse.majorAxis)
        let a = major.length
        guard a > 0, ellipse.ratio > 0 else { return nil }
        // The minor axis is the major axis turned a quarter counter-clockwise
        // around the extrusion direction, which is clockwise seen from above
        // when the extrusion points down.
        let turn = ellipse.extrusion.z < 0 ? -1.0 : 1.0
        let minor = Vec(x: -major.y * turn, y: major.x * turn) * ellipse.ratio

        var sweep = (ellipse.endParameter - ellipse.startParameter).truncatingRemainder(dividingBy: 2 * .pi)
        if sweep <= 1e-12 { sweep += 2 * .pi }
        let isFull = abs(sweep - 2 * .pi) < 1e-9

        // A circle drawn as an ellipse stays an exact arc.
        if abs(ellipse.ratio - 1) < 1e-9 {
            let from = center + major * cos(ellipse.startParameter) + minor * sin(ellipse.startParameter)
            let end = ellipse.startParameter + sweep
            let to = isFull ? from : center + major * cos(end) + minor * sin(end)
            return Path(primitives: [.arc(center: center, from: from, to: to, sweep: sweep * turn)], isClosed: isFull)
        }

        // Enough steps that the chord error on the flattest part, where the
        // curvature radius is a²/b at most, stays within tolerance.
        let maxRadius = a / ellipse.ratio
        let step = 2 * acos(max(-1, 1 - min(curveTolerance, maxRadius) / maxRadius))
        // A multiple of four puts a vertex on each axis end of a full ellipse.
        // A very flat ellipse needs no more than a hundred thousand.
        let steps = sweep / step
        let count = steps.isFinite ? max(8, (Int(min(steps, 100_000).rounded(.up)) + 3) / 4 * 4) : 100_000
        var points = (0...count).map { index -> Vec in
            let t = ellipse.startParameter + sweep * Double(index) / Double(count)
            return center + major * cos(t) + minor * sin(t)
        }
        if isFull { points[count] = points[0] }
        var path = polygonPath(points, closeIfNeeded: false)
        path.isClosed = isFull
        return path
    }

    /// Points along a spline in drawing units.
    private mutating func splinePoints(_ spline: DXFSpline) -> [DXFVector] {
        let tolerance = curveTolerance / scale
        let controls = spline.controlPoints.map { Vec(x: $0.x, y: $0.y) }
        if controls.count >= 2 {
            var degree = max(1, spline.degree)
            degree = min(degree, controls.count - 1)
            var knots = spline.knots
            if knots.count != controls.count + degree + 1 || zip(knots, knots.dropFirst()).contains(where: { $0 > $1 }) {
                // The curve can still be drawn with a clamped uniform knot
                // vector, which keeps its ends at the first and last control
                // points.
                invalidSplineCount += 1
                knots = Array(repeating: 0, count: degree) + (0...(controls.count - degree)).map(Double.init)
                    + Array(repeating: Double(controls.count - degree), count: degree)
            }
            var weights = spline.weights
            if weights.count != controls.count || weights.contains(where: { $0 <= 0 }) {
                weights = Array(repeating: 1, count: controls.count)
            }
            let curve = NURBSCurve(degree: degree, knots: knots, controlPoints: controls, weights: weights)
            return curve.sample(tolerance: tolerance).map { DXFVector($0.x, $0.y) }
        }
        let fits = spline.fitPoints.map { Vec(x: $0.x, y: $0.y) }
        guard fits.count >= 2 else { return [] }
        return CatmullRomCurve(points: fits, isClosed: spline.isClosed).sample(tolerance: tolerance).map { DXFVector($0.x, $0.y) }
    }
}

// MARK: - Curve evaluation

protocol SampledCurve {
    /// Parameter values that split the curve into pieces smooth enough for
    /// midpoint subdivision, e.g. knots.
    var breakpoints: [Double] { get }
    func point(at t: Double) -> Vec
}

extension SampledCurve {
    /// Points along the curve whose connecting lines stay within `tolerance`
    /// of it. Each piece between breakpoints is split a few times up front so
    /// an S-bend whose midpoint lands on its chord isn't mistaken for a line,
    /// then halved until the midpoint is close enough to the chord.
    func sample(tolerance: Double) -> [Vec] {
        let breaks = breakpoints
        guard let first = breaks.first else { return [] }
        var points = [point(at: first)]
        for (a, b) in zip(breaks, breaks.dropFirst()) where b > a {
            let initial = 4
            for index in 0..<initial {
                let t0 = a + (b - a) * Double(index) / Double(initial)
                let t1 = a + (b - a) * Double(index + 1) / Double(initial)
                subdivide(t0, t1, from: point(at: t0), to: point(at: t1), tolerance: tolerance, depth: 0, into: &points)
            }
        }
        return points
    }

    private func subdivide(_ t0: Double, _ t1: Double, from: Vec, to: Vec, tolerance: Double, depth: Int, into points: inout [Vec]) {
        let tm = (t0 + t1) / 2
        let mid = point(at: tm)
        if depth < 16, distance(mid, toSegment: from, to) > tolerance {
            subdivide(t0, tm, from: from, to: mid, tolerance: tolerance, depth: depth + 1, into: &points)
            subdivide(tm, t1, from: mid, to: to, tolerance: tolerance, depth: depth + 1, into: &points)
        } else {
            points.append(to)
        }
    }
}

private func distance(_ point: Vec, toSegment a: Vec, _ b: Vec) -> Double {
    let d = b - a
    let lengthSquared = d.x * d.x + d.y * d.y
    let t = lengthSquared == 0 ? 0 : max(0, min(1, ((point.x - a.x) * d.x + (point.y - a.y) * d.y) / lengthSquared))
    return point.distance(to: a + d * t)
}

/// A rational B-spline, evaluated with de Boor's algorithm in homogeneous
/// coordinates so weights are handled exactly.
struct NURBSCurve: SampledCurve {
    var degree: Int
    var knots: [Double]
    var controlPoints: [Vec]
    var weights: [Double]

    var breakpoints: [Double] {
        Array(knots[degree...controlPoints.count])
    }

    func point(at t: Double) -> Vec {
        let p = degree
        let n = controlPoints.count
        // The knot span holding t, using the last non-empty span at the end of
        // the domain.
        var k = p
        while k < n - 1, t >= knots[k + 1] { k += 1 }
        while k > p, knots[k] == knots[k + 1] { k -= 1 }

        var x = [Double](), y = [Double](), w = [Double]()
        for j in 0...p {
            let index = j + k - p
            x.append(controlPoints[index].x * weights[index])
            y.append(controlPoints[index].y * weights[index])
            w.append(weights[index])
        }
        if p > 0 {
            for r in 1...p {
                for j in stride(from: p, through: r, by: -1) {
                    let low = knots[j + k - p]
                    let high = knots[j + 1 + k - r]
                    let alpha = high == low ? 0 : (t - low) / (high - low)
                    x[j] = (1 - alpha) * x[j - 1] + alpha * x[j]
                    y[j] = (1 - alpha) * y[j - 1] + alpha * y[j]
                    w[j] = (1 - alpha) * w[j - 1] + alpha * w[j]
                }
            }
        }
        return Vec(x: x[p] / w[p], y: y[p] / w[p])
    }
}

/// A smooth curve through fit points, for splines written without control
/// points. CAD tools fit these with their own end conditions, so the result
/// can differ slightly between the points, but it passes through every one.
struct CatmullRomCurve: SampledCurve {
    var points: [Vec]
    var isClosed: Bool

    var breakpoints: [Double] {
        let segments = isClosed ? points.count : points.count - 1
        return (0...segments).map(Double.init)
    }

    func point(at t: Double) -> Vec {
        let segments = isClosed ? points.count : points.count - 1
        let index = min(Int(t), segments - 1)
        let u = t - Double(index)
        let p0 = self[index - 1], p1 = self[index], p2 = self[index + 1], p3 = self[index + 2]
        let u2 = u * u, u3 = u2 * u
        func blend(_ a: Double, _ b: Double, _ c: Double, _ d: Double) -> Double {
            0.5 * (2 * b + (c - a) * u + (2 * a - 5 * b + 4 * c - d) * u2 + (3 * b - a - 3 * c + d) * u3)
        }
        return Vec(x: blend(p0.x, p1.x, p2.x, p3.x), y: blend(p0.y, p1.y, p2.y, p3.y))
    }

    /// Wraps around for closed curves and repeats the end points otherwise.
    private subscript(index: Int) -> Vec {
        if isClosed {
            return points[((index % points.count) + points.count) % points.count]
        }
        return points[max(0, min(points.count - 1, index))]
    }
}
