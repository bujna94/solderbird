import CClipper2

/// A filled region bounded by straight edges: an outer ring with any number of
/// holes. Rings are closed implicitly; the first point isn't repeated.
public struct Polygon: Hashable, Sendable {
    /// The outer boundary, counter-clockwise.
    public private(set) var outer: [Point]
    /// Holes, each clockwise.
    public private(set) var holes: [[Point]]

    /// Orients `outer` counter-clockwise and `holes` clockwise. The holes are
    /// expected to lie inside `outer` and not overlap each other; use
    /// `PolygonSet(rings:)` when that isn't known.
    public init(outer: [Point], holes: [[Point]] = []) {
        self.outer = oriented(outer, counterClockwise: true)
        self.holes = holes.map { oriented($0, counterClockwise: false) }
    }

    /// Enclosed area in mm², excluding holes.
    public var area: Double {
        let twice = holes.reduce(abs(twiceSignedArea(outer))) { $0 - abs(twiceSignedArea($1)) }
        return Double(twice) / 2 / 1e12
    }

    /// The area inside the outer ring in mm², holes included.
    public var outerArea: Double {
        Double(abs(twiceSignedArea(outer))) / 2 / 1e12
    }

    public var bounds: Rect {
        Rect.bounding(outer) ?? Rect(.zero, .zero)
    }

    /// Whether `point` is inside the polygon or on its boundary (including the
    /// boundary of a hole).
    public func contains(_ point: Point) -> Bool {
        switch locate(point, in: outer) {
        case .outside: false
        case .boundary: true
        case .inside: !holes.contains { locate(point, in: $0) == .inside }
        }
    }

    /// All rings: the outer one first, then the holes.
    var rings: [[Point]] { [outer] + holes }
}

/// A polygon ready to be asked about many points: its edges sorted into
/// horizontal bands, so each question looks only at the edges level with
/// the point instead of all of them. Answers exactly as `Polygon.contains`.
public struct IndexedPolygon: Sendable {
    public let polygon: Polygon
    private let outer: BandedRing
    private let holes: [BandedRing]

    public init(_ polygon: Polygon) {
        self.polygon = polygon
        outer = BandedRing(polygon.outer)
        holes = polygon.holes.map(BandedRing.init)
    }

    /// Whether `point` is inside the polygon or on its boundary (including
    /// the boundary of a hole), as `Polygon.contains`.
    public func contains(_ point: Point) -> Bool {
        switch outer.locate(point) {
        case .outside: false
        case .boundary: true
        case .inside: !holes.contains { $0.locate(point) == .inside }
        }
    }
}

/// A ring with each edge listed in the bands of height it spans.
private struct BandedRing: Sendable {
    let ring: [Point]
    let minY: Int64
    let maxY: Int64
    let bandHeight: Int64
    /// The edges (index `i` runs from point `i - 1` to point `i`) that reach
    /// into each band, in ring order.
    let bands: [[Int32]]

    init(_ ring: [Point]) {
        self.ring = ring
        guard ring.count >= 3 else {
            (minY, maxY, bandHeight, bands) = (0, -1, 1, [])
            return
        }
        var low = Int64.max, high = Int64.min
        for point in ring {
            low = min(low, point.y.nanometers)
            high = max(high, point.y.nanometers)
        }
        let count = Int64(max(1, min(4096, ring.count / 4)))
        let height = max(1, (high - low) / count + 1)
        var bands = Array(repeating: [Int32](), count: Int((high - low) / height) + 1)
        var a = ring[ring.count - 1]
        for (index, b) in ring.enumerated() {
            let first = Int((min(a.y.nanometers, b.y.nanometers) - low) / height)
            let last = Int((max(a.y.nanometers, b.y.nanometers) - low) / height)
            for band in first...last { bands[band].append(Int32(index)) }
            a = b
        }
        (minY, maxY, bandHeight, self.bands) = (low, high, height, bands)
    }

    /// As `locate(_:in:)`: an edge can only toggle the crossing count, or
    /// hold the point on it, when the point is level with it.
    func locate(_ point: Point) -> RingLocation {
        let y = point.y.nanometers
        guard ring.count >= 3, y >= minY, y <= maxY else { return .outside }
        var inside = false
        for index in bands[Int((y - minY) / bandHeight)] {
            let index = Int(index)
            let a = ring[index == 0 ? ring.count - 1 : index - 1]
            let b = ring[index]
            let side = orientation(a, b, point)
            if side == 0, isWithinBox(point, a, b) {
                return .boundary
            }
            if (a.y > point.y) != (b.y > point.y), (side > 0) == (b.y > a.y) {
                inside.toggle()
            }
        }
        return inside ? .inside : .outside
    }
}

/// A region of the plane made of non-overlapping polygons, possibly with holes,
/// in nanometer coordinates. Used for copper shapes, pours and clearances.
///
/// Boolean operations and offsets run on Clipper2. Results are always
/// normalized: polygons don't overlap, outer rings run counter-clockwise and
/// holes clockwise, and an island inside a hole is its own polygon.
/// Equality compares the stored rings exactly, so the same region listed from
/// a different starting point is not equal.
public struct PolygonSet: Hashable, Sendable {
    public private(set) var polygons: [Polygon]

    /// How overlapping or nested rings are filled when building a set from
    /// loose rings.
    public enum FillRule: Sendable {
        /// A point is inside when it is enclosed by an odd number of rings, so
        /// a ring inside another is a hole whatever its direction.
        case evenOdd
        /// Inside when the rings' winding numbers around the point don't sum to
        /// zero, so overlapping rings in the same direction merge.
        case nonZero
        /// Inside when the winding number is positive (counter-clockwise rings
        /// fill, clockwise rings cut).
        case positive
    }

    /// How corners are drawn when a shape is grown or shrunk.
    public enum Join: Sendable {
        case round
        /// Sharp corners, cut off where they would stick out further than
        /// `miterLimit` times the offset distance.
        case miter
        case square
    }

    /// The ends of a stroked path.
    public enum Cap: Sendable {
        case round
        /// Extends past each end by half the width.
        case square
        /// Stops flat at each end point.
        case butt
    }

    /// The empty set.
    public init() {
        polygons = []
    }

    /// The area enclosed by `contour`, with arcs split into straight pieces that
    /// stray from the true arc by at most `tolerance` (inward, so the set is
    /// slightly smaller than the contour).
    public init(_ contour: Contour, tolerance: Length = .mm(0.005)) {
        self.init(rings: [contour.flattened(tolerance: tolerance)])
    }

    /// The area enclosed by `rings`, combined under `fillRule`. Rings may run
    /// in either direction and may cross themselves or each other.
    public init(rings: [[Point]], fillRule: FillRule = .evenOdd) {
        self = Self.boolean(.union, subject: rings, clip: [], fillRule: fillRule.clipper)
    }

    /// The union of `polygons`, which may overlap.
    public init(polygons: [Polygon]) {
        self.init(rings: polygons.flatMap(\.rings), fillRule: .nonZero)
    }

    /// Wraps polygons that are already normalized.
    private init(normalized polygons: [Polygon]) {
        self.polygons = polygons
    }

    public static func rectangle(_ rect: Rect) -> PolygonSet {
        guard rect.width > .zero, rect.height > .zero else { return PolygonSet() }
        return PolygonSet(normalized: [Polygon(outer: [
            rect.min,
            Point(x: rect.max.x, y: rect.min.y),
            rect.max,
            Point(x: rect.min.x, y: rect.max.y),
        ])])
    }

    public static func circle(center: Point, radius: Length, tolerance: Length = .mm(0.005)) -> PolygonSet {
        guard radius > .zero else { return PolygonSet() }
        return PolygonSet(Contour.circle(center: center, radius: radius), tolerance: tolerance)
    }

    public var isEmpty: Bool {
        polygons.isEmpty
    }

    /// Total enclosed area in mm², excluding holes.
    public var area: Double {
        polygons.reduce(0) { $0 + $1.area }
    }

    /// The smallest rectangle containing the set, or nil when it is empty.
    public var bounds: Rect? {
        Rect.bounding(polygons.lazy.flatMap(\.outer))
    }

    /// Every ring of every polygon: outer rings counter-clockwise, holes clockwise.
    public var rings: [[Point]] {
        polygons.flatMap(\.rings)
    }

    // MARK: Boolean operations

    public func union(_ other: PolygonSet) -> PolygonSet {
        if other.isEmpty { return self }
        if isEmpty { return other }
        return Self.boolean(.union, subject: rings, clip: other.rings)
    }

    public func intersection(_ other: PolygonSet) -> PolygonSet {
        if isEmpty || other.isEmpty { return PolygonSet() }
        return Self.boolean(.intersection, subject: rings, clip: other.rings)
    }

    public func subtracting(_ other: PolygonSet) -> PolygonSet {
        if isEmpty || other.isEmpty { return self }
        return Self.boolean(.difference, subject: rings, clip: other.rings)
    }

    public func symmetricDifference(_ other: PolygonSet) -> PolygonSet {
        if other.isEmpty { return self }
        if isEmpty { return other }
        return Self.boolean(.xor, subject: rings, clip: other.rings)
    }

    /// The union of all `sets`, in one pass (much faster than folding `union`).
    public static func union(_ sets: some Sequence<PolygonSet>) -> PolygonSet {
        boolean(.union, subject: sets.flatMap(\.rings), clip: [])
    }

    // MARK: Offsetting

    /// The set grown outward by `distance`, or shrunk when it is negative.
    /// Shrinking can split a polygon or remove it entirely. `tolerance` is the
    /// largest deviation of round corners from a true arc.
    public func offset(
        by distance: Length,
        join: Join = .round,
        miterLimit: Double = 2,
        tolerance: Length = .mm(0.005)
    ) -> PolygonSet {
        if distance == .zero || isEmpty { return self }
        return Self.offset(
            rings, delta: Double(distance.nanometers), join: join.clipper, end: .polygon,
            miterLimit: miterLimit, tolerance: tolerance
        )
    }

    /// The copper shape of a track: `path` widened to `width`, with round
    /// joins at the bends and `cap` at both ends. A single point with a round
    /// or square cap gives a circle or square.
    public static func stroke(
        path: [Point],
        width: Length,
        cap: Cap = .round,
        tolerance: Length = .mm(0.005)
    ) -> PolygonSet {
        stroke(paths: [path], width: width, cap: cap, tolerance: tolerance)
    }

    /// The union of several stroked paths of the same width.
    public static func stroke(
        paths: [[Point]],
        width: Length,
        cap: Cap = .round,
        tolerance: Length = .mm(0.005)
    ) -> PolygonSet {
        let paths = paths.filter { !$0.isEmpty }
        guard width > .zero, !paths.isEmpty else { return PolygonSet() }
        return offset(
            paths, delta: Double(width.nanometers) / 2, join: .round,
            end: cap.clipper, miterLimit: 2, tolerance: tolerance
        )
    }

    // MARK: Queries

    /// Whether `point` is inside the set or on its boundary.
    public func contains(_ point: Point) -> Bool {
        polygons.contains { polygon in
            polygon.bounds.contains(point) && polygon.contains(point)
        }
    }

    /// Whether the two sets share any point, including touching boundaries.
    public func intersects(_ other: PolygonSet) -> Bool {
        guard let bounds, let otherBounds = other.bounds, bounds.gap(to: otherBounds) == 0 else { return false }
        if containsAnyPolygon(of: other) || other.containsAnyPolygon(of: self) {
            return true
        }
        return Self.boundaryDistance(between: Rings(rings), and: Rings(other.rings), stopAtContact: true) == 0
    }

    /// The polygons of this set that share a point with `other`, each
    /// judged on its own. (Each is already a normalized set of one, so it
    /// isn't normalized again.)
    public func polygons(touching other: PolygonSet) -> [Polygon] {
        polygons.filter { PolygonSet(normalized: [$0]).intersects(other) }
    }

    /// The shortest distance between the two sets: zero when they overlap or
    /// touch, otherwise the gap between their nearest boundaries. Returns
    /// `Int64.max` nanometers when either set is empty.
    ///
    /// Ring pairs are visited nearest bounding box first and skipped once their
    /// boxes are further apart than the best distance found, and edge pairs are
    /// pruned the same way. The worst case is still every edge against every
    /// edge, O(n·m), but board shapes rarely come close to it.
    public func distance(to other: PolygonSet) -> Length {
        guard !isEmpty, !other.isEmpty else { return Length(nanometers: .max) }
        if containsAnyPolygon(of: other) || other.containsAnyPolygon(of: self) {
            return .zero
        }
        let distance = Self.boundaryDistance(between: Rings(rings), and: Rings(other.rings), stopAtContact: false)
        return Length(nanometers: Int64(distance.rounded()))
    }

    /// Whether any polygon of `other` lies at least partly inside this set,
    /// judged by its first vertex. When boundaries don't cross, that vertex
    /// decides for the whole polygon.
    private func containsAnyPolygon(of other: PolygonSet) -> Bool {
        let boxes = polygons.map(\.bounds)
        return other.polygons.contains { polygon in
            guard let vertex = polygon.outer.first else { return false }
            return zip(polygons, boxes).contains { $1.contains(vertex) && $0.contains(vertex) }
        }
    }
}

// MARK: - Clipper2 bridge

extension PolygonSet {
    private static func boolean(
        _ clipType: CClipperClipType,
        subject: [[Point]],
        clip: [[Point]],
        fillRule: CClipperFillRule = .nonZero
    ) -> PolygonSet {
        let subject = FlatPaths(subject)
        let clip = FlatPaths(clip)
        let result = subject.withPointers { subjectXY, subjectCounts, subjectCount in
            clip.withPointers { clipXY, clipCounts, clipCount in
                cclipper_boolean(
                    clipType, fillRule,
                    subjectXY, subjectCounts, subjectCount,
                    clipXY, clipCounts, clipCount,
                    true
                )
            }
        }
        return PolygonSet(consuming: result)
    }

    private static func offset(
        _ paths: [[Point]],
        delta: Double,
        join: CClipperJoinType,
        end: CClipperEndType,
        miterLimit: Double,
        tolerance: Length
    ) -> PolygonSet {
        let flat = FlatPaths(paths)
        let result = flat.withPointers { xy, counts, count in
            cclipper_offset(
                xy, counts, count,
                delta, join, end,
                miterLimit, Double(max(tolerance.nanometers, 1)),
                true
            )
        }
        return PolygonSet(consuming: result)
    }

    /// Copies a Clipper2 tree result out and frees it.
    private init(consuming result: OpaquePointer?) {
        // Clipper2 only fails on allocation failure or coordinates near the
        // Int64 limit, neither of which a board can produce.
        guard let result else { fatalError("Clipper2 operation failed") }
        defer { cclipper_result_free(result) }

        let pathCount = cclipper_result_path_count(result)
        let pointCount = cclipper_result_point_count(result)
        guard pathCount > 0, let xy = cclipper_result_xy(result), let counts = cclipper_result_counts(result) else {
            self.init()
            return
        }
        let coordinates = UnsafeBufferPointer(start: xy, count: 2 * pointCount)

        var outers: [[Point]] = []
        var holes: [[[Point]]] = []
        // The polygon each outer path became, by path index.
        var polygonIndex = [Int](repeating: -1, count: pathCount)
        var offset = 0
        for path in 0..<pathCount {
            let count = counts[path]
            var ring: [Point] = []
            ring.reserveCapacity(count)
            for index in offset..<(offset + count) {
                ring.append(Point(x: .nm(coordinates[2 * index]), y: .nm(coordinates[2 * index + 1])))
            }
            offset += count
            guard ring.count >= 3 else { continue }

            if cclipper_result_is_hole(result, path) {
                let parent = cclipper_result_parent(result, path)
                if parent >= 0, polygonIndex[parent] >= 0 {
                    holes[polygonIndex[parent]].append(ring)
                }
            } else {
                polygonIndex[path] = outers.count
                outers.append(ring)
                holes.append([])
            }
        }
        self.init(normalized: zip(outers, holes).map { Polygon(outer: $0, holes: $1) })
    }
}

/// Paths packed the way the C API takes them.
private struct FlatPaths {
    var xy: [Int64] = []
    var counts: [Int] = []

    init(_ paths: [[Point]]) {
        xy.reserveCapacity(2 * paths.reduce(0) { $0 + $1.count })
        counts.reserveCapacity(paths.count)
        for path in paths {
            for point in path {
                xy.append(point.x.nanometers)
                xy.append(point.y.nanometers)
            }
            counts.append(path.count)
        }
    }

    func withPointers<R>(_ body: (UnsafePointer<Int64>?, UnsafePointer<Int>?, Int) -> R) -> R {
        xy.withUnsafeBufferPointer { xy in
            counts.withUnsafeBufferPointer { counts in
                body(xy.baseAddress, counts.baseAddress, counts.count)
            }
        }
    }
}

extension PolygonSet.FillRule {
    fileprivate var clipper: CClipperFillRule {
        switch self {
        case .evenOdd: .evenOdd
        case .nonZero: .nonZero
        case .positive: .positive
        }
    }
}

extension PolygonSet.Join {
    fileprivate var clipper: CClipperJoinType {
        switch self {
        case .round: .round
        case .miter: .miter
        case .square: .square
        }
    }
}

extension PolygonSet.Cap {
    fileprivate var clipper: CClipperEndType {
        switch self {
        case .round: .round
        case .square: .square
        case .butt: .butt
        }
    }
}

// MARK: - Exact ring geometry

/// Twice the signed area in nm², positive when counter-clockwise. Exact.
private func twiceSignedArea(_ ring: [Point]) -> Int128 {
    guard ring.count >= 3 else { return 0 }
    var sum: Int128 = 0
    var previous = ring[ring.count - 1]
    for point in ring {
        sum += Int128(previous.x.nanometers) * Int128(point.y.nanometers)
            - Int128(point.x.nanometers) * Int128(previous.y.nanometers)
        previous = point
    }
    return sum
}

private func oriented(_ ring: [Point], counterClockwise: Bool) -> [Point] {
    (twiceSignedArea(ring) < 0) == counterClockwise ? Array(ring.reversed()) : ring
}

/// The sign of the cross product (b − a) × (c − a): positive when `c` is left
/// of the line from `a` to `b`.
private func orientation(_ a: Point, _ b: Point, _ c: Point) -> Int {
    let cross = Int128(b.x.nanometers - a.x.nanometers) * Int128(c.y.nanometers - a.y.nanometers)
        - Int128(b.y.nanometers - a.y.nanometers) * Int128(c.x.nanometers - a.x.nanometers)
    return Int(cross.signum())
}

private enum RingLocation {
    case inside, outside, boundary
}

/// Crossing-number test, exact in integer arithmetic.
private func locate(_ point: Point, in ring: [Point]) -> RingLocation {
    guard ring.count >= 3 else { return .outside }
    var inside = false
    var a = ring[ring.count - 1]
    for b in ring {
        let side = orientation(a, b, point)
        if side == 0, isWithinBox(point, a, b) {
            return .boundary
        }
        if (a.y > point.y) != (b.y > point.y), (side > 0) == (b.y > a.y) {
            inside.toggle()
        }
        a = b
    }
    return inside ? .inside : .outside
}

private func isWithinBox(_ p: Point, _ a: Point, _ b: Point) -> Bool {
    min(a.x, b.x) <= p.x && p.x <= max(a.x, b.x) && min(a.y, b.y) <= p.y && p.y <= max(a.y, b.y)
}

/// Whether two closed segments share a point.
private func segmentsTouch(_ a1: Point, _ a2: Point, _ b1: Point, _ b2: Point) -> Bool {
    let d1 = orientation(b1, b2, a1)
    let d2 = orientation(b1, b2, a2)
    let d3 = orientation(a1, a2, b1)
    let d4 = orientation(a1, a2, b2)
    if d1 * d2 < 0, d3 * d4 < 0 { return true }
    return (d1 == 0 && isWithinBox(a1, b1, b2))
        || (d2 == 0 && isWithinBox(a2, b1, b2))
        || (d3 == 0 && isWithinBox(b1, a1, a2))
        || (d4 == 0 && isWithinBox(b2, a1, a2))
}

private func pointSegmentDistance(_ p: Point, _ a: Point, _ b: Point) -> Double {
    let (px, py) = (Double(p.x.nanometers), Double(p.y.nanometers))
    let (ax, ay) = (Double(a.x.nanometers), Double(a.y.nanometers))
    let (dx, dy) = (Double(b.x.nanometers) - ax, Double(b.y.nanometers) - ay)
    let lengthSquared = dx * dx + dy * dy
    let t = lengthSquared == 0 ? 0 : max(0, min(1, ((px - ax) * dx + (py - ay) * dy) / lengthSquared))
    let (cx, cy) = (ax + t * dx - px, ay + t * dy - py)
    return (cx * cx + cy * cy).squareRoot()
}

private func segmentDistance(_ a1: Point, _ a2: Point, _ b1: Point, _ b2: Point) -> Double {
    if segmentsTouch(a1, a2, b1, b2) { return 0 }
    return min(
        pointSegmentDistance(a1, b1, b2), pointSegmentDistance(a2, b1, b2),
        pointSegmentDistance(b1, a1, a2), pointSegmentDistance(b2, a1, a2)
    )
}

/// An axis-aligned box in nanometers as Doubles, for pruning.
private struct Box {
    var minX, minY, maxX, maxY: Double

    init(_ a: Point, _ b: Point) {
        minX = Double(min(a.x, b.x).nanometers)
        maxX = Double(max(a.x, b.x).nanometers)
        minY = Double(min(a.y, b.y).nanometers)
        maxY = Double(max(a.y, b.y).nanometers)
    }

    init(_ rect: Rect) {
        self.init(rect.min, rect.max)
    }

    /// Distance between the boxes; zero when they overlap or touch.
    func gap(to other: Box) -> Double {
        let dx = max(0, max(other.minX - maxX, minX - other.maxX))
        let dy = max(0, max(other.minY - maxY, minY - other.maxY))
        return (dx * dx + dy * dy).squareRoot()
    }
}

extension Rect {
    fileprivate func gap(to other: Rect) -> Double {
        Box(self).gap(to: Box(other))
    }
}

/// Rings with their bounding boxes.
private struct Rings {
    var rings: [[Point]]
    var boxes: [Box]

    init(_ rings: [[Point]]) {
        self.rings = rings.filter { $0.count >= 2 }
        boxes = self.rings.map { Box(Rect.bounding($0)!) }
    }
}

extension PolygonSet {
    /// The shortest distance between any edge of `a` and any edge of `b`, in
    /// nanometers. With `stopAtContact`, only touching edges are looked for
    /// and the result is 0 or infinity.
    private static func boundaryDistance(between a: Rings, and b: Rings, stopAtContact: Bool) -> Double {
        var pairs: [(gap: Double, i: Int, j: Int)] = []
        for i in a.rings.indices {
            for j in b.rings.indices {
                let gap = a.boxes[i].gap(to: b.boxes[j])
                if !stopAtContact || gap == 0 {
                    pairs.append((gap, i, j))
                }
            }
        }
        pairs.sort { $0.gap < $1.gap }

        var best = stopAtContact ? 0 : Double.infinity
        for pair in pairs {
            if stopAtContact ? pair.gap > 0 : pair.gap >= best { break }
            let ringA = a.rings[pair.i]
            let ringB = b.rings[pair.j]
            var a1 = ringA[ringA.count - 1]
            for a2 in ringA {
                let boxA = Box(a1, a2)
                if stopAtContact ? boxA.gap(to: b.boxes[pair.j]) > 0 : boxA.gap(to: b.boxes[pair.j]) >= best {
                    a1 = a2
                    continue
                }
                var b1 = ringB[ringB.count - 1]
                for b2 in ringB {
                    let gap = boxA.gap(to: Box(b1, b2))
                    if stopAtContact {
                        if gap == 0, segmentsTouch(a1, a2, b1, b2) { return 0 }
                    } else if gap < best {
                        best = min(best, segmentDistance(a1, a2, b1, b2))
                        if best == 0 { return 0 }
                    }
                    b1 = b2
                }
                a1 = a2
            }
        }
        return stopAtContact ? .infinity : best
    }
}
