import PCBCore

/// A point in nanometers as floating point, so distances between rotated
/// shapes aren't rounded at every step.
struct Vector: Hashable, Sendable {
    var x: Double
    var y: Double

    init(_ x: Double, _ y: Double) {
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

    static func + (lhs: Vector, rhs: Vector) -> Vector { Vector(lhs.x + rhs.x, lhs.y + rhs.y) }
    static func - (lhs: Vector, rhs: Vector) -> Vector { Vector(lhs.x - rhs.x, lhs.y - rhs.y) }
    static func * (lhs: Vector, rhs: Double) -> Vector { Vector(lhs.x * rhs, lhs.y * rhs) }

    @inline(__always) func dot(_ other: Vector) -> Double { x * other.x + y * other.y }
    @inline(__always) func cross(_ other: Vector) -> Double { x * other.y - y * other.x }
    var length: Double { (x * x + y * y).squareRoot() }
}

/// An axis-aligned box in nanometers.
struct Box: Sendable {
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

    init(_ points: [Vector]) {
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
}

/// A core grown by a radius, the same model the design rule checker uses: one
/// point is a circle, two a capsule (a track, an oval pad), three or more a
/// convex polygon with optionally rounded corners. Distances between blobs are
/// exact, so what the router accepts is what the checker measures.
struct Blob: Sendable {
    var core: [Vector]
    var radius: Double
    /// Bounds including the radius.
    let bounds: Box

    init(core: [Vector], radius: Double) {
        precondition(!core.isEmpty, "A blob needs at least one point")
        self.core = core
        self.radius = max(0, radius)
        bounds = Box(core).expanded(by: self.radius)
    }

    static func circle(_ center: Vector, radius: Double) -> Blob {
        Blob(core: [center], radius: radius)
    }

    static func capsule(_ a: Vector, _ b: Vector, radius: Double) -> Blob {
        Blob(core: a == b ? [a] : [a, b], radius: radius)
    }

    /// Points the shape surely covers, used to test whether a pour holds it:
    /// a pour that holds any of them has the shape's copper merged into it.
    /// Both ends of a track count, as the design checks have it, so a track
    /// that only ends in a pour is joined to it.
    var probes: [Vector] {
        guard core.count >= 3 else { return core }
        var sum = Vector(0, 0)
        for point in core { sum = sum + point }
        let average = sum * (1 / Double(core.count))
        if polygonContains(core, average) { return [average] }
        // A concave outline (a custom pad) can have its average outside:
        // take the middle of the first span inside it along a horizontal
        // line clear of every corner.
        let above = core.map(\.y).filter { $0 > average.y }.min() ?? average.y
        let below = core.map(\.y).filter { $0 <= average.y }.max() ?? average.y
        let y = (above + below) / 2
        var crossings: [Double] = []
        var previous = core[core.count - 1]
        for current in core {
            if (current.y > y) != (previous.y > y) {
                crossings.append(previous.x + (y - previous.y) * (current.x - previous.x) / (current.y - previous.y))
            }
            previous = current
        }
        crossings.sort()
        guard crossings.count >= 2 else { return [core[0]] }
        return [Vector((crossings[0] + crossings[1]) / 2, y)]
    }
}

/// The convex hull of `points`, counter-clockwise.
func convexHull(_ points: [Vector]) -> [Vector] {
    let sorted = points.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
    guard sorted.count > 2 else { return sorted }
    func cross(_ o: Vector, _ a: Vector, _ b: Vector) -> Double { (a - o).cross(b - o) }
    var lower: [Vector] = []
    for point in sorted {
        while lower.count >= 2, cross(lower[lower.count - 2], lower[lower.count - 1], point) <= 0 { lower.removeLast() }
        lower.append(point)
    }
    var upper: [Vector] = []
    for point in sorted.reversed() {
        while upper.count >= 2, cross(upper[upper.count - 2], upper[upper.count - 1], point) <= 0 { upper.removeLast() }
        upper.append(point)
    }
    return Array(lower.dropLast() + upper.dropLast())
}

@inline(__always)
func pointSegmentDistanceSquared(_ p: Vector, _ a: Vector, _ b: Vector) -> Double {
    let abx = b.x - a.x, aby = b.y - a.y
    let apx = p.x - a.x, apy = p.y - a.y
    let lengthSquared = abx * abx + aby * aby
    var t = 0.0
    if lengthSquared > 0 {
        t = (apx * abx + apy * aby) / lengthSquared
        t = t < 0 ? 0 : (t > 1 ? 1 : t)
    }
    let dx = apx - abx * t, dy = apy - aby * t
    return dx * dx + dy * dy
}

/// Exact distance between two segments: zero where they cross or touch.
func segmentDistance(_ p1: Vector, _ p2: Vector, _ q1: Vector, _ q2: Vector) -> Double {
    let r = p2 - p1
    let s = q2 - q1
    let denominator = r.cross(s)
    if denominator != 0 {
        let t = (q1 - p1).cross(s) / denominator
        let u = (q1 - p1).cross(r) / denominator
        if t >= 0, t <= 1, u >= 0, u <= 1 { return 0 }
    }
    let best = min(
        min(pointSegmentDistanceSquared(p1, q1, q2), pointSegmentDistanceSquared(p2, q1, q2)),
        min(pointSegmentDistanceSquared(q1, p1, p2), pointSegmentDistanceSquared(q2, p1, p2))
    )
    return best.squareRoot()
}

/// Even-odd point-in-polygon test.
func polygonContains(_ polygon: [Vector], _ point: Vector) -> Bool {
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

/// Distance from a point to a core (zero inside a polygon core).
func distance(from point: Vector, to core: [Vector]) -> Double {
    switch core.count {
    case 1:
        return (point - core[0]).length
    case 2:
        return pointSegmentDistanceSquared(point, core[0], core[1]).squareRoot()
    default:
        if polygonContains(core, point) { return 0 }
        var best = Double.infinity
        var previous = core[core.count - 1]
        for current in core {
            best = min(best, pointSegmentDistanceSquared(point, previous, current))
            previous = current
        }
        return best.squareRoot()
    }
}

/// Distance from a segment to a core (zero where they overlap).
func distance(from a: Vector, _ b: Vector, to core: [Vector]) -> Double {
    switch core.count {
    case 1:
        return pointSegmentDistanceSquared(core[0], a, b).squareRoot()
    case 2:
        return segmentDistance(a, b, core[0], core[1])
    default:
        if polygonContains(core, a) { return 0 }
        var best = Double.infinity
        var previous = core[core.count - 1]
        for current in core {
            best = min(best, segmentDistance(a, b, previous, current))
            if best == 0 { return 0 }
            previous = current
        }
        return best
    }
}

/// Distance between two cores (zero where they overlap).
func distance(between a: [Vector], and b: [Vector]) -> Double {
    if a.count < 3 {
        return a.count == 1 ? distance(from: a[0], to: b) : distance(from: a[0], a[1], to: b)
    }
    if b.count < 3 {
        return b.count == 1 ? distance(from: b[0], to: a) : distance(from: b[0], b[1], to: a)
    }
    if polygonContains(a, b[0]) || polygonContains(b, a[0]) { return 0 }
    var best = Double.infinity
    var previous = b[b.count - 1]
    for current in b {
        best = min(best, distance(from: previous, current, to: a))
        if best == 0 { return 0 }
        previous = current
    }
    return best
}

/// Gap between two blobs' surfaces; zero or less where they touch.
func gap(_ a: Blob, _ b: Blob) -> Double {
    distance(between: a.core, and: b.core) - a.radius - b.radius
}

/// FNV-1a, for identifiers that are the same on every run (Swift's `Hasher`
/// is seeded per process).
struct StableHash {
    private(set) var value: UInt64 = 0xcbf2_9ce4_8422_2325

    mutating func combine(_ word: UInt64) {
        var word = word
        for _ in 0..<8 {
            value ^= word & 0xff
            value &*= 0x100_0000_01b3
            word >>= 8
        }
    }

    mutating func combine(_ uuid: UUID) {
        let bytes = uuid.uuid
        withUnsafeBytes(of: bytes) { buffer in
            for byte in buffer {
                value ^= UInt64(byte)
                value &*= 0x100_0000_01b3
            }
        }
    }
}
