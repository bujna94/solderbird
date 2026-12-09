/// A distance, stored as whole nanometers.
///
/// Integer storage keeps geometry exact: nudging a part by 0.1 mm a thousand
/// times lands exactly 100 mm away, which floating point can't promise.
/// Lengths are written to files as millimeters so saved designs stay readable
/// in diffs.
public struct Length: Hashable, Comparable, Sendable {
    public var nanometers: Int64

    public init(nanometers: Int64) {
        self.nanometers = nanometers
    }

    public static let zero = Length(nanometers: 0)

    public static func nm(_ value: Int64) -> Length {
        Length(nanometers: value)
    }

    public static func mm(_ value: Double) -> Length {
        rounded(value * nanometersPerMillimeter)
    }

    public static func mil(_ value: Double) -> Length {
        rounded(value * nanometersPerMil)
    }

    /// The longest length made from a fractional value: a kilometer, far
    /// beyond any board yet small enough that sums of lengths can't
    /// overflow. Longer values (a mistyped "1e20") stop here instead of
    /// crashing; not a number counts as zero.
    public static let largest = Length(nanometers: 1_000_000_000_000)

    static func rounded(_ nanometers: Double) -> Length {
        guard !nanometers.isNaN else { return .zero }
        let limit = Double(largest.nanometers)
        return Length(nanometers: Int64(min(max(nanometers, -limit), limit).rounded()))
    }

    public static func inch(_ value: Double) -> Length {
        .mil(value * 1000)
    }

    public var millimeters: Double {
        Double(nanometers) / Self.nanometersPerMillimeter
    }

    public var mils: Double {
        Double(nanometers) / Self.nanometersPerMil
    }

    public var magnitude: Length {
        Length(nanometers: abs(nanometers))
    }

    static let nanometersPerMillimeter = 1_000_000.0
    static let nanometersPerMil = 25_400.0

    public static func < (lhs: Length, rhs: Length) -> Bool {
        lhs.nanometers < rhs.nanometers
    }
}

extension Length: AdditiveArithmetic {
    public static func + (lhs: Length, rhs: Length) -> Length {
        Length(nanometers: lhs.nanometers + rhs.nanometers)
    }

    public static func - (lhs: Length, rhs: Length) -> Length {
        Length(nanometers: lhs.nanometers - rhs.nanometers)
    }
}

extension Length {
    public static prefix func - (value: Length) -> Length {
        Length(nanometers: -value.nanometers)
    }

    public static func * (lhs: Length, rhs: Int) -> Length {
        Length(nanometers: lhs.nanometers * Int64(rhs))
    }

    public static func * (lhs: Int, rhs: Length) -> Length {
        rhs * lhs
    }

    /// Scales by a fractional factor, rounding to the nearest nanometer.
    public static func * (lhs: Length, rhs: Double) -> Length {
        rounded(Double(lhs.nanometers) * rhs)
    }

    /// Divides by a whole number, rounding to the nearest nanometer.
    public static func / (lhs: Length, rhs: Int) -> Length {
        rounded(Double(lhs.nanometers) / Double(rhs))
    }

    /// The ratio between two lengths.
    public static func / (lhs: Length, rhs: Length) -> Double {
        Double(lhs.nanometers) / Double(rhs.nanometers)
    }
}

extension Length: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let millimeters = try container.decode(Double.self)
        guard millimeters.isFinite, abs(millimeters) <= Self.largest.millimeters else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Length must be a number of millimeters no longer than a kilometer")
        }
        self = .mm(millimeters)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(millimeters)
    }
}

extension Length: CustomStringConvertible {
    /// Millimeters with trailing zeros removed, e.g. "3.2 mm".
    public var description: String {
        var text = String(format: "%.6f", millimeters)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        if text == "-0" { text = "0" }
        return "\(text) mm"
    }
}
