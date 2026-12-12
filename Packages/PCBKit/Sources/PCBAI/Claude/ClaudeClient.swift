import Foundation

/// One request to the Messages API.
public struct ClaudeRequest: Sendable {
    public var model: AIModel
    /// System prompt blocks. Keep them byte-stable between calls so the
    /// prompt cache hits.
    public var system: [String]
    /// Conversation so far: `{"role": ..., "content": ...}` objects.
    public var messages: [JSONValue]
    public var tools: [JSONValue]
    public var maxTokens: Int
    /// "low", "medium", "high", "xhigh" or "max"; nil uses the model default.
    public var effort: String?
    /// When set, the final text answer must be JSON matching this schema.
    public var outputSchema: JSONValue?
    /// The tools stay defined (the history may call them) but this turn may
    /// not use them, so the answer is text.
    public var toolsOff = false

    public init(
        model: AIModel,
        system: [String] = [],
        messages: [JSONValue],
        tools: [JSONValue] = [],
        maxTokens: Int = 64_000,
        effort: String? = nil,
        outputSchema: JSONValue? = nil
    ) {
        self.model = model
        self.system = system
        self.messages = messages
        self.tools = tools
        self.maxTokens = maxTokens
        self.effort = effort
        self.outputSchema = outputSchema
    }

    var betas: [String] {
        model.supportsServerFallback ? ["server-side-fallback-2026-07-01"] : []
    }

    func body() -> JSONValue {
        var body: [String: JSONValue] = [
            "model": .string(model.id),
            "max_tokens": .number(Double(maxTokens)),
            "messages": .array(messages),
            "stream": true,
            // Summaries of the model's reasoning double as progress messages.
            "thinking": ["type": "adaptive", "display": "summarized"],
            // Cache everything up to the last block, so tool loops and
            // follow-ups only pay for what's new.
            "cache_control": ["type": "ephemeral"],
        ]
        if !system.isEmpty {
            body["system"] = .array(system.map { ["type": "text", "text": .string($0)] })
        }
        if !tools.isEmpty {
            body["tools"] = .array(tools)
            if toolsOff { body["tool_choice"] = ["type": "none"] }
        }
        var outputConfig: [String: JSONValue] = [:]
        if let effort { outputConfig["effort"] = .string(effort) }
        if let outputSchema { outputConfig["format"] = ["type": "json_schema", "schema": outputSchema] }
        if !outputConfig.isEmpty { body["output_config"] = .object(outputConfig) }
        if model.supportsServerFallback {
            // On a safety decline, the API re-runs the request on Anthropic's
            // recommended fallback model instead of failing.
            body["fallbacks"] = "default"
        }
        return .object(body)
    }
}

/// Progress while a response streams in.
public enum ClaudeStreamEvent: Sendable {
    /// A piece of the model's reasoning summary.
    case thinking(String)
    case text(String)
    case toolCall(name: String)
    /// What the reply has used so far: when it starts (what was sent, with
    /// `isNew`), as it streams (its output estimated from its length) and
    /// when it ends (the real count). Each replaces the one before for the
    /// same reply, so a job that's stopped midway still knows its cost.
    case usage(ClaudeUsage, isNew: Bool)
}

/// A minimal Messages API client over HTTPS. Swift has no official Anthropic
/// SDK, so this speaks the REST API directly: streaming responses, retries
/// for transient failures, and typed errors.
public struct ClaudeClient: Sendable {
    public var apiKey: String
    public var baseURL: URL
    public var maxAttempts: Int
    let session: URLSession

    public static let apiVersion = "2026-10-21"

    public init(apiKey: String, baseURL: URL = URL(string: "https://api.anthropic.com")!, maxAttempts: Int = 4, session: URLSession? = nil) {
        self.apiKey = apiKey
        self.baseURL = baseURL
        self.maxAttempts = maxAttempts
        // One session for the life of the process: on Linux, tearing one down
        // can abort the process (see Networking.swift).
        self.session = session ?? URLSession.shared
    }

    /// Sends a request and returns the complete message, reporting progress
    /// as it streams.
    public func send(_ request: ClaudeRequest, onEvent: (@Sendable (ClaudeStreamEvent) -> Void)? = nil) async throws -> ClaudeMessage {
        let first = try await sendRetrying(request, onEvent: onEvent)
        // A reply that ran out of room, nearly always from thinking at
        // length, is asked for once more with one step less effort, so it
        // leaves room for the answer. What both cost is counted.
        guard first.stopReason == "max_tokens" else { return first }
        var again = request
        again.effort = Self.lessEffort(than: request.effort)
        var second = try await sendRetrying(again, onEvent: onEvent)
        second.usage = second.usage + first.usage
        return second
    }

    /// One step down the effort levels; the lowest stays as it is. No level
    /// set is the model's default, high.
    static func lessEffort(than effort: String?) -> String {
        switch effort {
        case "max": "xhigh"
        case "xhigh": "high"
        case "medium", "low": "low"
        default: "medium"
        }
    }

    private func sendRetrying(_ request: ClaudeRequest, onEvent: (@Sendable (ClaudeStreamEvent) -> Void)?) async throws -> ClaudeMessage {
        guard !apiKey.trimmingCharacters(in: .whitespaces).isEmpty else { throw ClaudeError.missingAPIKey }
        var attempt = 0
        while true {
            attempt += 1
            do {
                return try await sendOnce(request, onEvent: onEvent)
            } catch let failure as RetryableFailure {
                if await ConnectionGate.waitUntilUsable() {
                    attempt -= 1
                    continue
                }
                guard attempt < maxAttempts else { throw failure.error }
                try await Task.sleep(for: .seconds(Self.backoff(attempt: attempt, retryAfter: failure.retryAfter)))
            }
        }
    }

    private struct RetryableFailure: Error {
        let error: ClaudeError
        let retryAfter: Double?
    }

    /// Seconds to wait before trying again: what the server asked for, kept
    /// to a minute at most (and to a real number), else a doubling wait.
    static func backoff(attempt: Int, retryAfter: Double?) -> Double {
        if let retryAfter, retryAfter.isFinite { return min(max(retryAfter, 0), 60) }
        return min(pow(2, Double(max(attempt, 1) - 1)), 20)
    }

    private func sendOnce(_ request: ClaudeRequest, onEvent: (@Sendable (ClaudeStreamEvent) -> Void)?) async throws -> ClaudeMessage {
        var urlRequest = URLRequest(url: baseURL.appending(path: "v1/messages"))
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = 900
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        urlRequest.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        if !request.betas.isEmpty {
            urlRequest.setValue(request.betas.joined(separator: ","), forHTTPHeaderField: "anthropic-beta")
        }
        urlRequest.httpBody = try request.body().encoded()

        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: urlRequest)
        } catch let error as URLError {
            throw RetryableFailure(error: .network(error.localizedDescription), retryAfter: nil)
        }
        guard let http = response as? HTTPURLResponse else {
            throw ClaudeError.malformedResponse("Not an HTTP response.")
        }

        guard http.statusCode == 200 else {
            var data = Data()
            for try await byte in bytes { data.append(byte) }
            throw Self.failure(status: http.statusCode, body: data, retryAfter: http.value(forHTTPHeaderField: "retry-after").flatMap(Double.init))
        }

        var accumulator = MessageAccumulator()
        var event = ""
        do {
            for try await line in bytes.lines {
                if line.hasPrefix("event:") {
                    event = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                } else if line.hasPrefix("data:") {
                    // A line that isn't JSON (a proxy's keep-alive, an end
                    // marker) carries nothing for the message.
                    guard let json = try? JSONValue.decode(Data(line.dropFirst(5).utf8)) else { continue }
                    if event == "error" || json["type"]?.stringValue == "error" {
                        throw Self.streamFailure(json)
                    }
                    try accumulator.apply(json, onEvent: onEvent)
                }
            }
        } catch let error as URLError {
            throw RetryableFailure(error: .network(error.localizedDescription), retryAfter: nil)
        }

        // A stream that stops before the message's end was cut off on the
        // way: worth another try, not half a reply taken as whole.
        guard accumulator.isComplete else {
            throw RetryableFailure(error: .network("The reply was cut off before it finished."), retryAfter: nil)
        }
        let message = try accumulator.message()
        if message.stopReason == "refusal" {
            throw ClaudeError.refused(category: accumulator.refusalCategory)
        }
        return message
    }

    private static func streamFailure(_ json: JSONValue) -> Error {
        let type = json["error"]?["type"]?.stringValue ?? ""
        let message = json["error"]?["message"]?.stringValue ?? "Unknown error"
        switch type {
        case "overloaded_error": return RetryableFailure(error: .overloaded, retryAfter: nil)
        case "rate_limit_error": return RetryableFailure(error: .rateLimited, retryAfter: nil)
        case "api_error": return RetryableFailure(error: .server(status: 500, message: message), retryAfter: nil)
        default: return ClaudeError.badRequest(message)
        }
    }

    private static func failure(status: Int, body: Data, retryAfter: Double?) -> Error {
        let json = try? JSONValue.decode(body)
        let message = json?["error"]?["message"]?.stringValue ?? String(decoding: body.prefix(300), as: UTF8.self)
        switch status {
        case 400: return ClaudeError.badRequest(message)
        case 401: return ClaudeError.invalidAPIKey
        case 403: return ClaudeError.permissionDenied(message)
        case 413: return ClaudeError.requestTooLarge
        case 429: return RetryableFailure(error: .rateLimited, retryAfter: retryAfter)
        case 529: return RetryableFailure(error: .overloaded, retryAfter: retryAfter)
        case 500...599: return RetryableFailure(error: .server(status: status, message: message), retryAfter: retryAfter)
        default: return ClaudeError.server(status: status, message: message)
        }
    }
}

/// Builds a message from server-sent events.
struct MessageAccumulator {
    private var id = ""
    private var model = ""
    private var blocks: [Int: [String: JSONValue]] = [:]
    private var partialInputs: [Int: String] = [:]
    private var stopReason: String?
    private var usage = ClaudeUsage()
    private(set) var refusalCategory: String?
    /// Tool calls whose arguments didn't arrive whole.
    private var brokenTools: Set<Int> = []
    private var ended = false
    /// Characters of output streamed so far, and how many of them the last
    /// estimate counted.
    private var streamed = 0
    private var estimatedAt = 0

    /// Output arrives as text; its tokens are only counted at the end. Until
    /// then, about three characters a token (on the safe side for JSON).
    private mutating func grew(by characters: Int, onEvent: (@Sendable (ClaudeStreamEvent) -> Void)?) {
        streamed += characters
        guard let onEvent, streamed - estimatedAt >= 1_500 else { return }
        estimatedAt = streamed
        var estimate = usage
        estimate.outputTokens = max(usage.outputTokens, streamed / 3)
        onEvent(.usage(estimate, isNew: false))
    }

    /// Whether the message reached its end (or never started, which
    /// `message()` reports).
    var isComplete: Bool { ended || stopReason != nil || id.isEmpty }

    mutating func apply(_ event: JSONValue, onEvent: (@Sendable (ClaudeStreamEvent) -> Void)?) throws {
        switch event["type"]?.stringValue {
        case "message_start":
            id = event["message"]?["id"]?.stringValue ?? ""
            model = event["message"]?["model"]?.stringValue ?? ""
            usage = ClaudeUsage(event["message"]?["usage"])
            onEvent?(.usage(usage, isNew: true))
        case "content_block_start":
            guard let index = event["index"]?.intValue, let block = event["content_block"]?.objectValue else { return }
            blocks[index] = block
            if block["type"]?.stringValue == "tool_use", let name = block["name"]?.stringValue {
                onEvent?(.toolCall(name: name))
            }
        case "content_block_delta":
            guard let index = event["index"]?.intValue, let delta = event["delta"] else { return }
            switch delta["type"]?.stringValue {
            case "text_delta":
                let text = delta["text"]?.stringValue ?? ""
                blocks[index, default: [:]]["text"] = .string((blocks[index]?["text"]?.stringValue ?? "") + text)
                onEvent?(.text(text))
                grew(by: text.count, onEvent: onEvent)
            case "thinking_delta":
                let thinking = delta["thinking"]?.stringValue ?? ""
                blocks[index, default: [:]]["thinking"] = .string((blocks[index]?["thinking"]?.stringValue ?? "") + thinking)
                onEvent?(.thinking(thinking))
                grew(by: thinking.count, onEvent: onEvent)
            case "signature_delta":
                blocks[index, default: [:]]["signature"] = delta["signature"]
            case "input_json_delta":
                let json = delta["partial_json"]?.stringValue ?? ""
                partialInputs[index, default: ""] += json
                grew(by: json.count, onEvent: onEvent)
            default:
                break
            }
        case "content_block_stop":
            guard let index = event["index"]?.intValue, blocks[index]?["type"]?.stringValue == "tool_use" else { return }
            let json = partialInputs[index] ?? ""
            if json.isEmpty {
                blocks[index]?["input"] = [:]
            } else {
                // Whether broken arguments are an error is known at the
                // end: a reply that ran out of room stops mid-call.
                if let input = try? JSONValue.decode(Data(json.utf8)) {
                    blocks[index]?["input"] = input
                } else {
                    brokenTools.insert(index)
                }
            }
        case "message_stop":
            ended = true
        case "message_delta":
            if let reason = event["delta"]?["stop_reason"]?.stringValue {
                stopReason = reason
            }
            refusalCategory = event["delta"]?["stop_details"]?["category"]?.stringValue ?? refusalCategory
            if let output = event["usage"]?["output_tokens"]?.intValue {
                usage.outputTokens = output
            }
            for (key, field) in [("input_tokens", \ClaudeUsage.inputTokens), ("cache_read_input_tokens", \.cacheReadTokens), ("cache_creation_input_tokens", \.cacheWriteTokens)] {
                if let value = event["usage"]?[key]?.intValue, value > 0 { usage[keyPath: field] = value }
            }
            if event["usage"] != nil { onEvent?(.usage(usage, isNew: false)) }
        default:
            break
        }
    }

    func message() throws -> ClaudeMessage {
        guard !id.isEmpty else { throw ClaudeError.malformedResponse("The response ended before it started.") }
        // A reply cut at its length limit leaves its last tool call half
        // written: that call is dropped and the reply says it ran out of
        // room. Broken arguments in a whole reply are the server's fault.
        guard brokenTools.isEmpty || stopReason == "max_tokens" else {
            throw ClaudeError.malformedResponse("A tool call's arguments weren't valid JSON.")
        }
        let content = blocks.keys.sorted().filter { !brokenTools.contains($0) }.compactMap { blocks[$0] }.map { ContentBlock(raw: .object($0)) }
        return ClaudeMessage(id: id, model: model, content: content, stopReason: stopReason, usage: usage)
    }
}
