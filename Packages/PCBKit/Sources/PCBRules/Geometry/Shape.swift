import PCBCore

/// A point in nanometers as floating point, so distances between rotated
/// shapes aren't rounded at every step.
struct Vec: Hashable {
    var x: Double
    var y: Double

    init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    init(_ point: Point) {
        x = Double(point.x.nanometers)
        y = Double(point.y.nanometers)
    }

    var point: Point {
        Point(x: .nm(Int64(x.rounded())), y: .nm(Int64(y.rounded())))
    }

    static func + (lhs: Vec, rhs: Vec) -> Vec { Vec(x: lhs.x + rhs.x, y: lhs.y + rhs.y) }
    static func - (lhs: Vec, rhs: Vec) -> Vec { Vec(x: lhs.x - rhs.x, y: lhs.y - rhs.y) }
    static func * (lhs: Vec, rhs: Double) -> Vec { Vec(x: lhs.x * rhs, y: lhs.y * rhs) }

    func dot(_ other: Vec) -> Double { x * other.x + y * other.y }
    func cross(_ other: Vec) -> Double { x * other.y - y * other.x }
    var length: Double { (x * x + y * y).squareRoot() }

    func midpoint(_ other: Vec) -> Vec { Vec(x: (x + other.x) / 2, y: (y + other.y) / 2) }
}

/// An axis-aligned box in nanometers.
struct Box {
    var minX: Double
    var minY: Double
    var maxX: Double
    var maxY: Double

    init(minX: Double, minY: Double, maxX: Double, maxY: Double) {
        self.minX = minX
        self.minY = minY
        self.maxX = maxX
        self.maxY = maxY
    }

    init(points: [Vec]) {
        minX = .infinity; minY = .infinity; maxX = -.infinity; maxY = -.infinity
        for point in points {
            minX = min(minX, point.x); maxX = max(maxX, point.x)
            minY = min(minY, point.y); maxY = max(maxY, point.y)
        }
    }

    func expanded(by margin: Double) -> Box {
        Box(minX: minX - margin, minY: minY - margin, maxX: maxX + margin, maxY: maxY + margin)
    }

    func intersects(_ other: Box) -> Bool {
        minX <= other.maxX && other.minX <= maxX && minY <= other.maxY && other.minY <= maxY
    }

    func union(_ other: Box) -> Box {
        Box(minX: min(minX, other.minX), minY: min(minY, other.minY), maxX: max(maxX, other.maxX), maxY: max(maxY, other.maxY))
    }
}

/// A convex-or-not core grown by a radius: one point is a circle, two points a
/// capsule (a track, an oval pad, a slot), three or more a filled polygon,
/// optionally with rounded corners. Every pad, track, via and hole is exactly
/// one of these, so distances between them are exact without flattening arcs.
struct Shape {
    var core: [Vec]
    var radius: Double
    let bounds: Box

    init(core: [Vec], radius: Double) {
        precondition(!core.isEmpty, "A shape needs at least one point")
        self.core = core
        self.radius = max(0, radius)
        bounds = Box(points: core).expanded(by: self.radius)
    }

    static func circle(center: Vec, radius: Double) -> Shape {
        Shape(core: [center], radius: radius)
    }

    static func capsule(_ a: Vec, _ b: Vec, radius: Double) -> Shape {
        Shape(core: a == b ? [a] : [a, b], radius: radius)
    }

    static func segment(_ a: Vec, _ b: Vec) -> Shape {
        capsule(a, b, radius: 0)
    }

    var isPolygon: Bool { core.count >= 3 }

    /// A point inside the shape.
    var anchor: Vec { core[0] }

    /// A point well inside the shape, for asking whether a pour holds it:
    /// the core's middle, or for a polygon a point inside it even when the
    /// polygon is concave (an L or a custom pad's outline).
    var probes: [Vec] {
        core.count >= 3 ? [interiorPoint(of: core)] : core
    }
}

/// A point inside `polygon`: the average of its corners when that is inside
/// (always so for convex polygons), otherwise the middle of the first span
/// inside it along the horizontal line through that average.
func interiorPoint(of polygon: [Vec]) -> Vec {
    let average = Vec(x: polygon.map(\.x).reduce(0, +) / Double(polygon.count), y: polygon.map(\.y).reduce(0, +) / Double(polygon.count))
    if polygonContains(polygon, average) { return average }
    // Through a vertex-free height: halfway between the average's height and
    // the nearest corner height above it keeps the line off every corner.
    let above = polygon.map(\.y).filter { $0 > average.y }.min() ?? average.y
    let below = polygon.map(\.y).filter { $0 <= average.y }.max() ?? average.y
    let y = (above + below) / 2
    var crossings: [Double] = []
    var previous = polygon[polygon.count - 1]
    for current in polygon {
        if (current.y > y) != (previous.y > y) {
            crossings.append(previous.x + (y - previous.y) * (current.x - previous.x) / (current.y - previous.y))
        }
        previous = current
    }
    crossings.sort()
    guard crossings.count >= 2 else { return polygon[0] }
    return Vec(x: (crossings[0] + crossings[1]) / 2, y: y)
}

/// The convex hull of `points`, counter-clockwise.
func convexHull(_ points: [Vec]) -> [Vec] {
    let sorted = points.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
    guard sorted.count > 2 else { return sorted }
    func cross(_ o: Vec, _ a: Vec, _ b: Vec) -> Double { (a - o).cross(b - o) }
    var lower: [Vec] = []
    for point in sorted {
        while lower.count >= 2, cross(lower[lower.count - 2], lower[lower.count - 1], point) <= 0 { lower.removeLast() }
        lower.append(point)
    }
    var upper: [Vec] = []
    for point in sorted.reversed() {
        while upper.count >= 2, cross(upper[upper.count - 2], upper[upper.count - 1], point) <= 0 { upper.removeLast() }
        upper.append(point)
    }
    return Array(lower.dropLast() + upper.dropLast())
}

/// The gap between two shapes and the nearest points on their surfaces.
/// Overlapping shapes have a gap of zero; the points are then a point in the
/// overlap.
struct Separation {
    var distance: Double
    var pointA: Vec
    var pointB: Vec

    var midpoint: Vec { pointA.midpoint(pointB) }
}

func separation(_ a: Shape, _ b: Shape) -> Separation {
    let cores = coreSeparation(a.core, b.core)
    let gap = cores.distance - a.radius - b.radius
    guard gap > 0 else {
        // Report the overlap at the middle of the cores' nearest points.
        let middle = cores.pointA.midpoint(cores.pointB)
        return Separation(distance: 0, pointA: middle, pointB: middle)
    }
    let direction = (cores.pointB - cores.pointA) * (1 / cores.distance)
    return Separation(
        distance: gap,
        pointA: cores.pointA + direction * a.radius,
        pointB: cores.pointB - direction * b.radius
    )
}

/// Distance between two cores, treating three or more points as a filled
/// polygon.
private func coreSeparation(_ a: [Vec], _ b: [Vec]) -> Separation {
    if a.count >= 3, polygonContains(a, b[0]) {
        return Separation(distance: 0, pointA: b[0], pointB: b[0])
    }
    if b.count >= 3, polygonContains(b, a[0]) {
        return Separation(distance: 0, pointA: a[0], pointB: a[0])
    }
    var best = Separation(distance: .infinity, pointA: a[0], pointB: b[0])
    forEachEdge(of: a) { p1, p2 in
        forEachEdge(of: b) { q1, q2 in
            let candidate = segmentSeparation(p1, p2, q1, q2)
            if candidate.distance < best.distance {
                best = candidate
            }
        }
    }
    return best
}

/// Calls `body` with each edge; a single point is one degenerate edge and a
/// polygon is closed.
@inline(__always)
private func forEachEdge(of points: [Vec], _ body: (Vec, Vec) -> Void) {
    switch points.count {
    case 1:
        body(points[0], points[0])
    case 2:
        body(points[0], points[1])
    default:
        var previous = points[points.count - 1]
        for point in points {
            body(previous, point)
            previous = point
        }
    }
}

/// Even-odd point-in-polygon test.
func polygonContains(_ polygon: [Vec], _ point: Vec) -> Bool {
    var inside = false
    var previous = polygon[polygon.count - 1]
    for current in polygon {
        if (current.y > point.y) != (previous.y > point.y),
           point.x < (previous.x - current.x) * (point.y - current.y) / (previous.y - current.y) + current.x {
            inside.toggle()
        }
        previous = current
    }
    return inside
}

func pointSegmentClosest(_ point: Vec, _ a: Vec, _ b: Vec) -> Vec {
    let ab = b - a
    let lengthSquared = ab.dot(ab)
    guard lengthSquared > 0 else { return a }
    let t = max(0, min(1, (point - a).dot(ab) / lengthSquared))
    return a + ab * t
}

/// Exact distance between two segments: zero where they cross, otherwise the
/// nearest endpoint-to-segment distance.
func segmentSeparation(_ p1: Vec, _ p2: Vec, _ q1: Vec, _ q2: Vec) -> Separation {
    let r = p2 - p1
    let s = q2 - q1
    let denominator = r.cross(s)
    if denominator != 0 {
        let t = (q1 - p1).cross(s) / denominator
        let u = (q1 - p1).cross(r) / denominator
        if t > 0, t < 1, u > 0, u < 1 {
            let crossing = p1 + r * t
            return Separation(distance: 0, pointA: crossing, pointB: crossing)
        }
    }
    var best = Separation(distance: .infinity, pointA: p1, pointB: q1)
    func consider(_ from: Vec, onA: Bool, _ a: Vec, _ b: Vec) {
        let closest = pointSegmentClosest(from, a, b)
        let distance = (closest - from).length
        if distance < best.distance {
            best = onA
                ? Separation(distance: distance, pointA: from, pointB: closest)
                : Separation(distance: distance, pointA: closest, pointB: from)
        }
    }
    consider(p1, onA: true, q1, q2)
    consider(p2, onA: true, q1, q2)
    consider(q1, onA: false, p1, p2)
    consider(q2, onA: false, p1, p2)
    return best
}
