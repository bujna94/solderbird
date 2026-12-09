#if os(WASI)
// The few Foundation string helpers the engine uses that FoundationEssentials
// leaves out, for the browser build. They behave like Foundation's for the
// engine's inputs.

public struct CharacterSet: Sendable {
    private let test: @Sendable (Unicode.Scalar) -> Bool

    private init(_ test: @escaping @Sendable (Unicode.Scalar) -> Bool) {
        self.test = test
    }

    public init(charactersIn string: String) {
        let scalars = Set(string.unicodeScalars)
        self.init { scalars.contains($0) }
    }

    /// Spaces and tab (Unicode Zs plus U+0009), as in Foundation.
    public static let whitespaces = CharacterSet { $0 == "\t" || $0.properties.generalCategory == .spaceSeparator }

    /// Whitespace plus U+000A–U+000D, U+0085, U+2028 and U+2029, as in Foundation.
    public static let whitespacesAndNewlines = CharacterSet { scalar in
        switch scalar.value {
        case 0x0A...0x0D, 0x85, 0x2028, 0x2029: true
        default: whitespaces.contains(scalar)
        }
    }

    public func contains(_ scalar: Unicode.Scalar) -> Bool {
        test(scalar)
    }
}

extension StringProtocol {
    public func trimmingCharacters(in set: CharacterSet) -> String {
        let scalars = unicodeScalars
        guard let first = scalars.firstIndex(where: { !set.contains($0) }),
              let last = scalars.lastIndex(where: { !set.contains($0) }) else { return "" }
        var trimmed = String.UnicodeScalarView()
        trimmed.append(contentsOf: scalars[first...last])
        return String(trimmed)
    }

    public func replacingOccurrences(of target: String, with replacement: String) -> String {
        String(self).replacing(target, with: replacement)
    }
}

extension String {
    /// printf-style formatting, through the C library.
    public init(format: String, _ arguments: CVarArg...) {
        var capacity = 64
        while true {
            var buffer = [CChar](repeating: 0, count: capacity)
            let length = withVaList(arguments) { vsnprintf(&buffer, capacity, format, $0) }
            if length < 0 {
                self = ""
                return
            }
            if Int(length) < capacity {
                self = String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
                return
            }
            capacity = Int(length) + 1
        }
    }
}
#endif
