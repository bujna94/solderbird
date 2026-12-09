/// A rotation, stored as whole millidegrees. Positive is counter-clockwise as
/// seen from the top of the board. Written to files as degrees.
public struct Angle: Hashable, Comparable, Sendable {
    public var millidegrees: Int64

    public init(millidegrees: Int64) {
        self.millidegrees = millidegrees
    }

    public static let zero = Angle(millidegrees: 0)

    /// Values beyond a million degrees are reduced by whole turns (a
    /// mistyped "1e20" can't crash); not a number counts as zero.
    public static func degrees(_ value: Double) -> Angle {
        guard !value.isNaN else { return .zero }
        let value = abs(value) > 1_000_000 && value.isFinite ? value.truncatingRemainder(dividingBy: 360) : min(max(value, -1_000_000), 1_000_000)
        return Angle(millidegrees: Int64((value * 1000).rounded()))
    }

    public var degrees: Double {
        Double(millidegrees) / 1000
    }

    public var radians: Double {
        degrees * .pi / 180
    }

    /// The same rotation expressed in [0°, 360°).
    public var normalized: Angle {
        let fullTurn: Int64 = 360_000
        let remainder = millidegrees % fullTurn
        return Angle(millidegrees: remainder < 0 ? remainder + fullTurn : remainder)
    }

    public static func < (lhs: Angle, rhs: Angle) -> Bool {
        lhs.millidegrees < rhs.millidegrees
    }

    public static func + (lhs: Angle, rhs: Angle) -> Angle {
        Angle(millidegrees: lhs.millidegrees + rhs.millidegrees)
    }

    public static func - (lhs: Angle, rhs: Angle) -> Angle {
        Angle(millidegrees: lhs.millidegrees - rhs.millidegrees)
    }
}

extension Angle: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let degrees = try container.decode(Double.self)
        guard degrees.isFinite, abs(degrees) <= 1_000_000 else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Angle must be a finite number of degrees")
        }
        self = .degrees(degrees)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(degrees)
    }
}

extension Angle: CustomStringConvertible {
    public var description: String {
        millidegrees % 1000 == 0 ? "\(millidegrees / 1000)°" : "\(degrees)°"
    }
}
