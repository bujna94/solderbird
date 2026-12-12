import Foundation

/// Who serves a model, and how the app names them in the interface.
public enum AIProvider: String, Hashable, Sendable, Codable, CaseIterable, Identifiable {
    case anthropic
    case openAI = "openai"

    public var id: String { rawValue }

    /// The company, as in "billed to your Anthropic account".
    public var company: String {
        switch self {
        case .anthropic: "Anthropic"
        case .openAI: "OpenAI"
        }
    }

    /// What the conversation calls the assistant.
    public var assistant: String {
        switch self {
        case .anthropic: "Claude"
        case .openAI: "GPT"
        }
    }
}

/// A model the app can design with, from Anthropic or OpenAI, with what's
/// needed to call it well.
public struct AIModel: Hashable, Sendable, Identifiable, Codable {
    /// Dollars per million tokens.
    public struct Price: Hashable, Sendable, Codable {
        public let input: Double
        public let output: Double
        public let cacheRead: Double

        public init(input: Double, output: Double, cacheRead: Double) {
            self.input = input
            self.output = output
            self.cacheRead = cacheRead
        }
    }

    public let id: String
    public let displayName: String
    public let provider: AIProvider
    /// Nil for a model the provider lists but the app has no prices for.
    public let price: Price?
    /// Whether the server can re-run a declined request on another model
    /// (`fallbacks: "default"`).
    public let supportsServerFallback: Bool

    public init(id: String, displayName: String, provider: AIProvider, price: Price?, supportsServerFallback: Bool = false) {
        self.id = id
        self.displayName = displayName
        self.provider = provider
        self.price = price
        self.supportsServerFallback = supportsServerFallback
    }

    public static let fable52 = AIModel(id: "claude-fable-5-2", displayName: "Claude Fable 5.2", provider: .anthropic, price: Price(input: 8, output: 40, cacheRead: 0.20), supportsServerFallback: true)
    public static let fable51 = AIModel(id: "claude-fable-5-1", displayName: "Claude Fable 5.1", provider: .anthropic, price: Price(input: 10, output: 50, cacheRead: 0.25), supportsServerFallback: true)
    public static let opus55 = AIModel(id: "claude-opus-5-5", displayName: "Claude Opus 5.5", provider: .anthropic, price: Price(input: 4, output: 20, cacheRead: 0.20), supportsServerFallback: true)
    public static let sonnet55 = AIModel(id: "claude-sonnet-5-5", displayName: "Claude Sonnet 5.5", provider: .anthropic, price: Price(input: 2, output: 10, cacheRead: 0.10), supportsServerFallback: true)
    // Haiku 5.5 costs five times this on a prompt over 100,000 tokens, which
    // a design request stays well under. Prices checked against
    // platform.claude.com/docs/en/about-claude/pricing on 2026-11-11.
    public static let haiku55 = AIModel(id: "claude-haiku-5-5", displayName: "Claude Haiku 5.5", provider: .anthropic, price: Price(input: 0.10, output: 0.50, cacheRead: 0.01))

    /// OpenAI models whose prices are known; others it lists show tokens
    /// instead of cost.
    public static let gpt54 = AIModel(id: "gpt-5.4", displayName: "GPT-5.4", provider: .openAI, price: Price(input: 2.50, output: 15, cacheRead: 0.25))
    public static let gpt5 = AIModel(id: "gpt-5", displayName: "GPT-5", provider: .openAI, price: Price(input: 1.25, output: 10, cacheRead: 0.125))
    public static let gpt5Mini = AIModel(id: "gpt-5-mini", displayName: "GPT-5 mini", provider: .openAI, price: Price(input: 0.25, output: 2, cacheRead: 0.025))
    // GPT-6 prices as published price lists gave them in November 2026;
    // openai.com/api/pricing has the final word. Astra costs more on prompts
    // over 272K tokens, which simplePCB's requests stay under.
    public static let gpt6Astra = AIModel(id: "gpt-6-astra", displayName: "GPT-6 Astra", provider: .openAI, price: Price(input: 10, output: 50, cacheRead: 1))
    public static let gpt61Sol = AIModel(id: "gpt-6.1-sol", displayName: "GPT-6.1 Sol", provider: .openAI, price: Price(input: 2, output: 10, cacheRead: 0.10))
    public static let gpt6Sol = AIModel(id: "gpt-6-sol", displayName: "GPT-6 Sol", provider: .openAI, price: Price(input: 2, output: 10, cacheRead: 0.10))
    public static let gpt6Luna = AIModel(id: "gpt-6-luna", displayName: "GPT-6 Luna", provider: .openAI, price: Price(input: 0.10, output: 0.50, cacheRead: 0.01))

    public static let all: [AIModel] = [.fable52, .fable51, .opus55, .sonnet55, .haiku55, .gpt6Astra, .gpt61Sol, .gpt6Sol, .gpt6Luna, .gpt54, .gpt5, .gpt5Mini]

    public static func named(_ id: String) -> AIModel? {
        all.first { $0.id == id }
    }

    /// A model a provider listed: the known one with that ID, or one named
    /// after it without prices.
    public static func listed(_ id: String, displayName: String?, provider: AIProvider) -> AIModel {
        if let known = named(id) { return known }
        return AIModel(id: id, displayName: displayName ?? Self.displayName(for: id), provider: provider, price: nil)
    }

    /// "gpt-5.6-sol" reads as "GPT-5.6 Sol".
    static func displayName(for id: String) -> String {
        var words = id.split(separator: "-").map(String.init)
        guard let first = words.first else { return id }
        if first == "gpt", words.count > 1 {
            words.removeFirst()
            let version = words.removeFirst()
            return (["GPT-\(version)"] + words.map { $0 == "mini" || $0 == "nano" ? $0 : $0.capitalized }).joined(separator: " ")
        }
        // The version's numbers join with dots: claude-fable-5-2 is
        // "Claude Fable 5.2" (a date stays apart).
        var named: [String] = []
        for word in words {
            if word.count <= 2, word.allSatisfy(\.isNumber), let last = named.last, last.allSatisfy({ $0.isNumber || $0 == "." }) {
                named[named.count - 1] = last + "." + word
            } else {
                named.append(word.capitalized)
            }
        }
        return named.joined(separator: " ")
    }
}

/// Token counts reported by the API, and what they cost.
public struct ClaudeUsage: Hashable, Sendable {
    public var inputTokens = 0
    public var outputTokens = 0
    public var cacheReadTokens = 0
    public var cacheWriteTokens = 0

    public init(inputTokens: Int = 0, outputTokens: Int = 0, cacheReadTokens: Int = 0, cacheWriteTokens: Int = 0) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheReadTokens = cacheReadTokens
        self.cacheWriteTokens = cacheWriteTokens
    }

    init(_ json: JSONValue?) {
        inputTokens = json?["input_tokens"]?.intValue ?? 0
        outputTokens = json?["output_tokens"]?.intValue ?? 0
        cacheReadTokens = json?["cache_read_input_tokens"]?.intValue ?? 0
        cacheWriteTokens = json?["cache_creation_input_tokens"]?.intValue ?? 0
    }

    public static func + (lhs: ClaudeUsage, rhs: ClaudeUsage) -> ClaudeUsage {
        ClaudeUsage(
            inputTokens: lhs.inputTokens + rhs.inputTokens,
            outputTokens: lhs.outputTokens + rhs.outputTokens,
            cacheReadTokens: lhs.cacheReadTokens + rhs.cacheReadTokens,
            cacheWriteTokens: lhs.cacheWriteTokens + rhs.cacheWriteTokens
        )
    }

    /// Estimated cost in US dollars, or nil when the model's prices aren't
    /// known. Cache writes cost 1.25× input.
    public func cost(for model: AIModel) -> Double? {
        guard let price = model.price else { return nil }
        return (Double(inputTokens) * price.input
            + Double(cacheWriteTokens) * price.input * 1.25
            + Double(cacheReadTokens) * price.cacheRead
            + Double(outputTokens) * price.output) / 1_000_000
    }

    public var totalTokens: Int { inputTokens + outputTokens + cacheReadTokens + cacheWriteTokens }

    /// "41k in (38k cached, 2k cache write) / 17k out tokens", for a reply's log.
    public var tokensForLog: String {
        func k(_ n: Int) -> String { n < 1_000 ? "\(n)" : "\(Int((Double(n) / 1_000).rounded()))k" }
        var cached: [String] = []
        if cacheReadTokens > 0 { cached.append("\(k(cacheReadTokens)) cached") }
        if cacheWriteTokens > 0 { cached.append("\(k(cacheWriteTokens)) cache write") }
        return "\(k(inputTokens + cacheReadTokens + cacheWriteTokens)) in\(cached.isEmpty ? "" : " (" + cached.joined(separator: ", ") + ")") / \(k(outputTokens)) out tokens"
    }
}

/// One block of a response, kept exactly as received so it can be sent back
/// in the next request.
public struct ContentBlock: Hashable, Sendable {
    public let raw: JSONValue

    public init(raw: JSONValue) {
        self.raw = raw
    }

    public var type: String { raw["type"]?.stringValue ?? "" }
    public var text: String? { type == "text" ? raw["text"]?.stringValue : nil }
    public var toolUseID: String? { type == "tool_use" ? raw["id"]?.stringValue : nil }
    public var toolName: String? { type == "tool_use" ? raw["name"]?.stringValue : nil }
    public var toolInput: JSONValue? { type == "tool_use" ? raw["input"] : nil }
}

/// A complete assistant message.
public struct ClaudeMessage: Hashable, Sendable {
    public var id: String
    public var model: String
    public var content: [ContentBlock]
    public var stopReason: String?
    public var usage: ClaudeUsage

    public init(id: String, model: String, content: [ContentBlock], stopReason: String?, usage: ClaudeUsage) {
        self.id = id
        self.model = model
        self.content = content
        self.stopReason = stopReason
        self.usage = usage
    }

    public var text: String {
        content.compactMap(\.text).joined()
    }

    public var toolUses: [ContentBlock] {
        content.filter { $0.type == "tool_use" }
    }

    /// The message as it goes back into the next request's history.
    public var asHistory: JSONValue {
        ["role": "assistant", "content": .array(content.map(\.raw))]
    }
}

public enum ClaudeError: Error, Hashable, Sendable {
    case missingAPIKey
    case invalidAPIKey
    case permissionDenied(String)
    case rateLimited
    case overloaded
    case requestTooLarge
    case badRequest(String)
    case server(status: Int, message: String)
    case network(String)
    /// The model declined the request, and no fallback model completed it.
    case refused(category: String?)
    case truncated
    case malformedResponse(String)
}

extension ClaudeError: LocalizedError {
    public var errorDescription: String? { description(for: .anthropic) }

    /// The error in words, naming the provider that returned it.
    public func description(for provider: AIProvider) -> String {
        let company = provider.company, assistant = provider.assistant
        return switch self {
        case .missingAPIKey: "Add your \(company) API key in Settings to use AI features."
        case .invalidAPIKey: "The \(company) API key was rejected. Check it in Settings."
        case .permissionDenied(let message): "Your API key can't use this model: \(message)"
        case .rateLimited: "\(company)'s rate limit was reached. Wait a moment and try again."
        case .overloaded: "\(assistant) is overloaded right now. Try again in a minute."
        case .requestTooLarge: "The design is too large to send in one request."
        case .badRequest(let message): "The request was rejected: \(message)"
        case .server(let status, let message): "\(company)'s API returned an error (\(status)): \(message)"
        case .network(let message): "Couldn't reach \(company)'s API: \(message)"
        case .refused(let category): "\(assistant) declined this request\(category.map { " (\($0))" } ?? "")."
        case .truncated: "\(assistant)'s answer was cut off before it finished."
        case .malformedResponse(let message): "\(assistant)'s answer couldn't be read: \(message)"
        }
    }
}
