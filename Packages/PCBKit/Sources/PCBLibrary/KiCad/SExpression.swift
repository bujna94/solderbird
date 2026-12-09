import PCBCore

/// A parsed S-expression, the syntax of KiCad's file formats.
///
/// Numbers stay the atoms they were written as, so nothing is lost to an early
/// conversion and callers decide whether a token is a number, a keyword or a
/// name (KiCad pad numbers such as `1` are names, not numbers).
public enum SExpression: Hashable, Sendable {
    /// A bare token, such as `pad`, `smd` or `-0.825`.
    case atom(String)
    /// A double-quoted string, with its escapes resolved.
    case string(String)
    case list([SExpression])
}

extension SExpression {
    /// The text of an atom or string; nil for a list.
    public var text: String? {
        switch self {
        case .atom(let text), .string(let text): text
        case .list: nil
        }
    }

    /// The value of an atom that is written as a number.
    public var number: Double? {
        guard case .atom(let text) = self, let value = Double(text), value.isFinite else { return nil }
        return value
    }

    /// The elements of a list; empty for an atom or string.
    public var elements: [SExpression] {
        if case .list(let elements) = self { elements } else { [] }
    }

    /// The node name of a list that starts with an atom, e.g. "pad" for
    /// `(pad "1" smd rect …)`.
    public var head: String? {
        guard case .list(let elements) = self, case .atom(let name)? = elements.first else { return nil }
        return name
    }

    /// The elements after the head.
    public var arguments: ArraySlice<SExpression> {
        elements.dropFirst()
    }

    /// The child lists named `name`, in order.
    public func children(named name: String) -> [SExpression] {
        arguments.filter { $0.head == name }
    }

    /// The first child list named `name`.
    public func child(named name: String) -> SExpression? {
        arguments.first { $0.head == name }
    }

    /// Whether a bare atom equal to `flag` appears among the arguments, as in
    /// `(drill oval 0.6 1.7)`.
    public func hasFlag(_ flag: String) -> Bool {
        arguments.contains(.atom(flag))
    }
}

/// Why an S-expression couldn't be parsed, and where.
public struct SExpressionParseError: Error, Hashable, Sendable, CustomStringConvertible {
    public enum Reason: Hashable, Sendable {
        case emptyInput
        /// A list opened here is never closed.
        case unclosedList
        /// A string opened here has no closing quote.
        case unterminatedString
        case unexpectedClosingParenthesis
        /// Something follows the first complete expression.
        case trailingContent
    }

    public var reason: Reason
    /// 1-based line of the offending character.
    public var line: Int
    /// 1-based column of the offending character, counted in characters.
    public var column: Int

    public init(reason: Reason, line: Int, column: Int) {
        self.reason = reason
        self.line = line
        self.column = column
    }

    public var description: String {
        let message = switch reason {
        case .emptyInput: "no expression found"
        case .unclosedList: "list opened here is never closed"
        case .unterminatedString: "string opened here has no closing quote"
        case .unexpectedClosingParenthesis: "unexpected ')'"
        case .trailingContent: "unexpected content after the expression"
        }
        return "line \(line), column \(column): \(message)"
    }
}

extension SExpression {
    /// Parses exactly one expression, surrounded by optional whitespace.
    ///
    /// The parser works on UTF-8 bytes with an explicit stack rather than
    /// recursion, so large footprints parse quickly and pathological nesting
    /// can't overflow the call stack. Positions are only worked out when
    /// something goes wrong.
    public static func parse(_ text: String) throws(SExpressionParseError) -> SExpression {
        var text = text
        let result = text.withUTF8 { bytes in
            Result { () throws(SExpressionParseError) -> SExpression in
                try parse(bytes)
            }
        }
        return try result.get()
    }

    private static func parse(_ bytes: UnsafeBufferPointer<UInt8>) throws(SExpressionParseError) -> SExpression {
        var stack: [(elements: [SExpression], openedAt: Int)] = []
        var result: SExpression?
        var index = 0
        let count = bytes.count

        func fail(_ reason: SExpressionParseError.Reason, at offset: Int) -> SExpressionParseError {
            let (line, column) = position(of: offset, in: bytes)
            return SExpressionParseError(reason: reason, line: line, column: column)
        }

        while index < count {
            let byte = bytes[index]
            if isWhitespace(byte) {
                index += 1
                continue
            }
            if byte == .closeParenthesis {
                guard let finished = stack.popLast() else {
                    throw fail(.unexpectedClosingParenthesis, at: index)
                }
                index += 1
                let list = SExpression.list(finished.elements)
                if stack.isEmpty {
                    result = list
                } else {
                    stack[stack.count - 1].elements.append(list)
                }
                continue
            }
            if stack.isEmpty, result != nil {
                throw fail(.trailingContent, at: index)
            }

            let value: SExpression
            switch byte {
            case .openParenthesis:
                stack.append(([], index))
                index += 1
                continue
            case .quote:
                let start = index
                guard let (string, end) = readString(bytes, from: index) else {
                    throw fail(.unterminatedString, at: start)
                }
                value = .string(string)
                index = end
            default:
                let start = index
                while index < count, !isDelimiter(bytes[index]) {
                    index += 1
                }
                value = .atom(String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<index]), as: UTF8.self))
            }

            if stack.isEmpty {
                result = value
            } else {
                stack[stack.count - 1].elements.append(value)
            }
        }

        if let unclosed = stack.last {
            throw fail(.unclosedList, at: unclosed.openedAt)
        }
        guard let result else {
            throw fail(.emptyInput, at: count)
        }
        return result
    }

    /// Reads a quoted string starting at the opening quote. Returns the decoded
    /// text and the offset just past the closing quote, or nil when the string
    /// never ends.
    private static func readString(_ bytes: UnsafeBufferPointer<UInt8>, from start: Int) -> (String, Int)? {
        var index = start + 1
        var runStart = index
        // Most strings have no escapes; they're decoded straight from the input
        // and the buffer is only used once an escape shows up.
        var buffer: [UInt8] = []
        var hasEscapes = false
        while index < bytes.count {
            let byte = bytes[index]
            if byte == .quote {
                let run = UnsafeBufferPointer(rebasing: bytes[runStart..<index])
                guard hasEscapes else {
                    return (String(decoding: run, as: UTF8.self), index + 1)
                }
                buffer.append(contentsOf: run)
                return (String(decoding: buffer, as: UTF8.self), index + 1)
            }
            if byte == .backslash {
                guard index + 1 < bytes.count else { return nil }
                hasEscapes = true
                buffer.append(contentsOf: UnsafeBufferPointer(rebasing: bytes[runStart..<index]))
                let escaped = bytes[index + 1]
                switch escaped {
                case .quote, .backslash: buffer.append(escaped)
                case UInt8(ascii: "n"): buffer.append(UInt8(ascii: "\n"))
                case UInt8(ascii: "t"): buffer.append(UInt8(ascii: "\t"))
                case UInt8(ascii: "r"): buffer.append(UInt8(ascii: "\r"))
                default:
                    // Keep unknown escapes verbatim so text such as Windows
                    // paths survives unchanged.
                    buffer.append(.backslash)
                    buffer.append(escaped)
                }
                index += 2
                runStart = index
                continue
            }
            index += 1
        }
        return nil
    }

    /// 1-based line and character column of a byte offset.
    private static func position(of offset: Int, in bytes: UnsafeBufferPointer<UInt8>) -> (line: Int, column: Int) {
        var line = 1
        var lineStart = 0
        for index in 0..<min(offset, bytes.count) where bytes[index] == UInt8(ascii: "\n") {
            line += 1
            lineStart = index + 1
        }
        let prefix = UnsafeBufferPointer(rebasing: bytes[lineStart..<min(offset, bytes.count)])
        return (line, String(decoding: prefix, as: UTF8.self).count + 1)
    }

    private static func isWhitespace(_ byte: UInt8) -> Bool {
        byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\t") || byte == UInt8(ascii: "\r") || byte == 0x0C
    }

    private static func isDelimiter(_ byte: UInt8) -> Bool {
        isWhitespace(byte) || byte == .openParenthesis || byte == .closeParenthesis || byte == .quote
    }
}

private extension UInt8 {
    static let openParenthesis = UInt8(ascii: "(")
    static let closeParenthesis = UInt8(ascii: ")")
    static let quote = UInt8(ascii: "\"")
    static let backslash = UInt8(ascii: "\\")
}
