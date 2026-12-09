/// A typed identifier, so a part ID can't be passed where a net ID is expected.
public struct ID<Subject>: Hashable, Sendable {
    public let rawValue: UUID

    public init() {
        rawValue = UUID()
    }

    public init(_ rawValue: UUID) {
        self.rawValue = rawValue
    }
}

extension ID: Codable {
    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(UUID.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

extension ID: CustomStringConvertible {
    public var description: String { rawValue.uuidString }
}

/// Who created a design element. AI-created elements may be moved or replaced
/// when the design is regenerated; user-created and locked ones never are.
public enum Origin: String, Hashable, Sendable, Codable {
    case user
    case ai
}
