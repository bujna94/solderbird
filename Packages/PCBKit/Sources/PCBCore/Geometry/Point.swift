/// A position in board coordinates. The origin is the lower-left corner of the
/// board and Y grows upward, the same convention as Gerber and DXF.
public struct Point: Hashable, Sendable, Codable {
    public var x: Length
    public var y: Length

    public init(x: Length, y: Length) {
        self.x = x
        self.y = y
    }

    public static let zero = Point(x: .zero, y: .zero)

    public static func mm(_ x: Double, _ y: Double) -> Point {
        Point(x: .mm(x), y: .mm(y))
    }

    public static func + (lhs: Point, rhs: Point) -> Point {
        Point(x: lhs.x + rhs.x, y: lhs.y + rhs.y)
    }

    public static func - (lhs: Point, rhs: Point) -> Point {
        Point(x: lhs.x - rhs.x, y: lhs.y - rhs.y)
    }

    /// Straight-line distance, rounded to the nearest nanometer.
    public func distance(to other: Point) -> Length {
        let dx = Double(other.x.nanometers - x.nanometers)
        let dy = Double(other.y.nanometers - y.nanometers)
        return Length(nanometers: Int64((dx * dx + dy * dy).squareRoot().rounded()))
    }
}

extension Point: CustomStringConvertible {
    public var description: String { "(\(x), \(y))" }
}

/// An axis-aligned rectangle.
public struct Rect: Hashable, Sendable, Codable {
    public var min: Point
    public var max: Point

    /// Creates a rectangle spanning two opposite corners, in any order.
    public init(_ a: Point, _ b: Point) {
        min = Point(x: Swift.min(a.x, b.x), y: Swift.min(a.y, b.y))
        max = Point(x: Swift.max(a.x, b.x), y: Swift.max(a.y, b.y))
    }

    public init(origin: Point, width: Length, height: Length) {
        self.init(origin, Point(x: origin.x + width, y: origin.y + height))
    }

    /// The smallest rectangle containing all `points`, or nil when there are none.
    public static func bounding(_ points: some Sequence<Point>) -> Rect? {
        var iterator = points.makeIterator()
        guard let first = iterator.next() else { return nil }
        var rect = Rect(first, first)
        while let point = iterator.next() {
            rect = rect.union(Rect(point, point))
        }
        return rect
    }

    public var width: Length { max.x - min.x }
    public var height: Length { max.y - min.y }

    public var center: Point {
        Point(x: min.x + width / 2, y: min.y + height / 2)
    }

    public func contains(_ point: Point) -> Bool {
        (min.x...max.x).contains(point.x) && (min.y...max.y).contains(point.y)
    }

    public func union(_ other: Rect) -> Rect {
        Rect(
            Point(x: Swift.min(min.x, other.min.x), y: Swift.min(min.y, other.min.y)),
            Point(x: Swift.max(max.x, other.max.x), y: Swift.max(max.y, other.max.y))
        )
    }
}
