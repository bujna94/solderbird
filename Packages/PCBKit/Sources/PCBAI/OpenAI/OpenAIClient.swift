import Foundation
import Synchronization

/// Runs the app's Messages API requests on OpenAI's Responses API, so the
/// planner and circuit designer work unchanged with GPT models.
///
/// Requests are translated on the way out (system prompt, tool loop, JSON
/// schema answers) and responses on the way back into Messages API content
/// blocks. Each block keeps the OpenAI item it came from, so a tool loop
/// sends OpenAI's own items, encrypted reasoning included, back in the next
/// request. Nothing is stored on OpenAI's side (`store: false`).
public struct OpenAIClient: AIClient {
    public var apiKey: String
    public var baseURL: URL
    public var maxAttempts: Int
    let session: URLSession

    public init(apiKey: String, baseURL: URL = URL(string: "https://api.openai.com")!, maxAttempts: Int = 4, session: URLSession? = nil) {
        self.apiKey = apiKey
        self.baseURL = baseURL
        self.maxAttempts = maxAttempts
        // One session for the life of the process: on Linux, tearing one down
        // can abort the process (see Networking.swift).
        self.session = session ?? URLSession.shared
    }

    /// Organizations that haven't verified with OpenAI can't ask for
    /// reasoning summaries; once refused, requests go without them.
    static let summariesRefused = Atomic<Bool>(false)

    public func send(_ request: ClaudeRequest, onEvent: (@Sendable (ClaudeStreamEvent) -> Void)? = nil) async throws -> ClaudeMessage {
        guard !apiKey.trimmingCharacters(in: .whitespaces).isEmpty else { throw ProviderError(.missingAPIKey, from: .openAI) }
        var attempt = 0
        while true {
            attempt += 1
            do {
                return try await sendOnce(request, summaries: !Self.summariesRefused.load(ordering: .relaxed), onEvent: onEvent)
            } catch let failure as RetryableFailure {
                if await ConnectionGate.waitUntilUsable() {
                    attempt -= 1
                    continue
                }
                guard attempt < maxAttempts else { throw ProviderError(failure.error, from: .openAI) }
                try await Task.sleep(for: .seconds(ClaudeClient.backoff(attempt: attempt, retryAfter: failure.retryAfter)))
            } catch ClaudeError.badRequest(let message) where message.localizedCaseInsensitiveContains("summar") && !Self.summariesRefused.load(ordering: .relaxed) {
                Self.summariesRefused.store(true, ordering: .relaxed)
            } catch let error as ClaudeError {
                throw ProviderError(error, from: .openAI)
            }
        }
    }

    private struct RetryableFailure: Error {
        let error: ClaudeError
        let retryAfter: Double?
    }

    private func sendOnce(_ request: ClaudeRequest, summaries: Bool, onEvent: (@Sendable (ClaudeStreamEvent) -> Void)?) async throws -> ClaudeMessage {
        var urlRequest = URLRequest(url: baseURL.appending(path: "v1/responses"))
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = 900
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        urlRequest.httpBody = try Self.body(for: request, summaries: summaries, keepsToolsWhenOff: isOpenAI).encoded()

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

        var final: JSONValue?
        do {
            for try await line in bytes.lines where line.hasPrefix("data:") {
                let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                // The end marker, or a line that isn't JSON (a proxy's
                // keep-alive): nothing for the message.
                guard payload != "[DONE]", let event = try? JSONValue.decode(Data(payload.utf8)) else { continue }
                switch event["type"]?.stringValue {
                case "response.reasoning_summary_text.delta":
                    onEvent?(.thinking(event["delta"]?.stringValue ?? ""))
                case "response.reasoning_summary_part.done":
                    // Parts of a summary run together otherwise.
                    onEvent?(.thinking("\n"))
                case "response.output_text.delta":
                    onEvent?(.text(event["delta"]?.stringValue ?? ""))
                case "response.output_item.added":
                    if event["item"]?["type"]?.stringValue == "function_call", let name = event["item"]?["name"]?.stringValue {
                        onEvent?(.toolCall(name: name))
                    }
                case "response.completed", "response.incomplete":
                    final = event["response"]
                case "response.failed":
                    throw Self.streamFailure(event["response"]?["error"] ?? [:])
                case "error":
                    throw Self.streamFailure(event)
                default:
                    break
                }
            }
        } catch let error as URLError {
            throw RetryableFailure(error: .network(error.localizedDescription), retryAfter: nil)
        }
        // Cut off on the way: worth another try.
        guard let final else { throw RetryableFailure(error: .network("The reply was cut off before it finished."), retryAfter: nil) }
        return try Self.message(from: final)
    }

    // MARK: Requests

    /// The Responses API body for a Messages API request.
    /// OpenAI itself honors `tool_choice: none`; local servers (LM Studio)
    /// may not, so for them a turn with tools off leaves the tools out.
    var isOpenAI: Bool { baseURL.host() == "api.openai.com" }

    static func body(for request: ClaudeRequest, summaries: Bool = true, keepsToolsWhenOff: Bool = true) -> JSONValue {
        var reasoning: [String: JSONValue] = ["effort": .string(request.effort ?? "medium")]
        if summaries { reasoning["summary"] = "auto" }
        var body: [String: JSONValue] = [
            "model": .string(request.model.id),
            "input": .array(request.messages.flatMap(items)),
            "max_output_tokens": .number(Double(request.maxTokens)),
            "stream": true,
            "store": false,
            "include": ["reasoning.encrypted_content"],
            "reasoning": .object(reasoning),
        ]
        if !request.system.isEmpty {
            body["instructions"] = .string(request.system.joined(separator: "\n\n"))
        }
        if !request.tools.isEmpty && !(request.toolsOff && !keepsToolsWhenOff) {
            body["tools"] = .array(request.tools.map(tool))
            if request.toolsOff { body["tool_choice"] = "none" }
        }
        if let schema = request.outputSchema {
            // Not strict: the app's schemas use optional fields, which
            // OpenAI's strict mode doesn't allow.
            body["text"] = ["format": ["type": "json_schema", "name": "answer", "schema": schema, "strict": false]]
        }
        return .object(body)
    }

    /// A Messages API tool as a Responses API function.
    static func tool(_ tool: JSONValue) -> JSONValue {
        var function: [String: JSONValue] = [
            "type": "function",
            "name": tool["name"] ?? "",
            "parameters": tool["input_schema"] ?? ["type": "object"],
            "strict": false,
        ]
        if let description = tool["description"] { function["description"] = description }
        return .object(function)
    }

    /// The Responses API input items for one Messages API message.
    static func items(_ message: JSONValue) -> [JSONValue] {
        let role = message["role"]?.stringValue ?? "user"
        if let text = message["content"]?.stringValue {
            return [["type": "message", "role": .string(role), "content": .string(text)]]
        }
        var items: [JSONValue] = []
        var text: [String] = []
        func flushText() {
            guard !text.isEmpty else { return }
            items.append(["type": "message", "role": .string(role), "content": .string(text.joined(separator: "\n\n"))])
            text = []
        }
        for block in message["content"]?.arrayValue ?? [] {
            // A block that came from OpenAI goes back exactly as received.
            if let item = block["openai_item"] {
                flushText()
                items.append(item)
                continue
            }
            switch block["type"]?.stringValue {
            case "text":
                text.append(block["text"]?.stringValue ?? "")
            case "tool_use":
                flushText()
                let arguments = (try? (block["input"] ?? [:]).encoded()).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
                items.append(["type": "function_call", "call_id": block["id"] ?? "", "name": block["name"] ?? "", "arguments": .string(arguments)])
            case "tool_result":
                flushText()
                var output = block["content"]?.stringValue
                    ?? (block["content"]?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
                if block["is_error"]?.boolValue == true { output = "Error: " + output }
                items.append(["type": "function_call_output", "call_id": block["tool_use_id"] ?? "", "output": .string(output)])
            default:
                // Claude's thinking blocks mean nothing to OpenAI.
                break
            }
        }
        flushText()
        return items
    }

    // MARK: Responses

    /// A finished response as a Messages API message.
    static func message(from response: JSONValue) throws -> ClaudeMessage {
        var content: [ContentBlock] = []
        // A reply that ran out of room can stop in the middle of a call.
        let truncated = response["incomplete_details"]?["reason"]?.stringValue == "max_output_tokens"
        for item in response["output"]?.arrayValue ?? [] {
            switch item["type"]?.stringValue {
            case "message":
                let parts = item["content"]?.arrayValue ?? []
                if let refusal = parts.first(where: { $0["type"]?.stringValue == "refusal" }) {
                    throw ClaudeError.refused(category: refusal["refusal"]?.stringValue)
                }
                let text = parts.compactMap { $0["type"]?.stringValue == "output_text" ? $0["text"]?.stringValue : nil }.joined()
                content.append(ContentBlock(raw: ["type": "text", "text": .string(text), "openai_item": item]))
            case "function_call":
                let arguments = item["arguments"]?.stringValue ?? ""
                let input: JSONValue
                do {
                    input = arguments.isEmpty ? [:] : try JSONValue.decode(Data(arguments.utf8))
                } catch {
                    if truncated { continue }
                    throw ClaudeError.malformedResponse("A tool call's arguments weren't valid JSON.")
                }
                content.append(ContentBlock(raw: [
                    "type": "tool_use", "id": item["call_id"] ?? "", "name": item["name"] ?? "", "input": input, "openai_item": item,
                ]))
            case "reasoning":
                content.append(ContentBlock(raw: ["type": "openai_reasoning", "openai_item": item]))
            default:
                break
            }
        }

        let stopReason: String
        if truncated {
            stopReason = "max_tokens"
        } else if content.contains(where: { $0.type == "tool_use" }) {
            stopReason = "tool_use"
        } else {
            switch response["incomplete_details"]?["reason"]?.stringValue {
            case "max_output_tokens": stopReason = "max_tokens"
            case "content_filter": throw ClaudeError.refused(category: "content filter")
            default: stopReason = "end_turn"
            }
        }

        // OpenAI counts cached tokens inside the input; Anthropic apart.
        let usage = response["usage"]
        let cached = usage?["input_tokens_details"]?["cached_tokens"]?.intValue ?? 0
        return ClaudeMessage(
            id: response["id"]?.stringValue ?? "",
            model: response["model"]?.stringValue ?? "",
            content: content,
            stopReason: stopReason,
            usage: ClaudeUsage(
                inputTokens: max((usage?["input_tokens"]?.intValue ?? 0) - cached, 0),
                outputTokens: usage?["output_tokens"]?.intValue ?? 0,
                cacheReadTokens: cached
            )
        )
    }

    private static func streamFailure(_ json: JSONValue) -> Error {
        let code = json["code"]?.stringValue ?? json["error"]?["code"]?.stringValue ?? ""
        let message = json["message"]?.stringValue ?? json["error"]?["message"]?.stringValue ?? "Unknown error"
        switch code {
        case "rate_limit_exceeded": return RetryableFailure(error: .rateLimited, retryAfter: nil)
        case "server_error", "server_is_overloaded": return RetryableFailure(error: .server(status: 500, message: message), retryAfter: nil)
        default: return ClaudeError.badRequest(message)
        }
    }

    private static func failure(status: Int, body: Data, retryAfter: Double?) -> Error {
        let json = try? JSONValue.decode(body)
        let message = json?["error"]?["message"]?.stringValue ?? String(decoding: body.prefix(300), as: UTF8.self)
        let code = json?["error"]?["code"]?.stringValue
        switch status {
        case 400: return ClaudeError.badRequest(message)
        case 401: return ClaudeError.invalidAPIKey
        case 403, 404: return ClaudeError.permissionDenied(message)
        case 413: return ClaudeError.requestTooLarge
        // Out of credit is a 429 too, but waiting won't help.
        case 429 where code == "insufficient_quota": return ClaudeError.permissionDenied(message)
        case 429: return RetryableFailure(error: .rateLimited, retryAfter: retryAfter)
        case 500...599: return RetryableFailure(error: .server(status: status, message: message), retryAfter: retryAfter)
        default: return ClaudeError.server(status: status, message: message)
        }
    }

    // MARK: Models

    /// The models this key can use that suit designing, newest first: the
    /// GPT-5 generation and later reasoning models, without audio, image,
    /// realtime or dated snapshot variants.
    public func designModels() async throws -> [AIModel] {
        var request = URLRequest(url: baseURL.appending(path: "v1/models"))
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let json = try await ModelListing.fetch(request, session: session, provider: .openAI)
        let listed = (json["data"]?.arrayValue ?? []).compactMap { entry -> (id: String, created: Double)? in
            entry["id"]?.stringValue.map { ($0, entry["created"]?.doubleValue ?? 0) }
        }
        return Self.designModels(from: listed)
    }

    static func designModels(from listed: [(id: String, created: Double)]) -> [AIModel] {
        let excluded = ["audio", "realtime", "tts", "transcribe", "image", "search", "chat", "codex", "pro", "research", "computer", "embedding", "moderation", "oss"]
        return listed
            .filter { entry in
                entry.id.firstMatch(of: /^(gpt-([5-9]|\d{2,})|o[1-9])/) != nil
                    && entry.id.firstMatch(of: /-\d{4}-\d{2}-\d{2}$/) == nil
                    && !entry.id.split(separator: "-").contains { excluded.contains(String($0)) }
            }
            .sorted { $0.created != $1.created ? $0.created > $1.created : $0.id > $1.id }
            .map { AIModel.listed($0.id, displayName: nil, provider: .openAI) }
    }
}
