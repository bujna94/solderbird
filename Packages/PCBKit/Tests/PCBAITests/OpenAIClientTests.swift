import Foundation
import Synchronization
import Testing
@testable import PCBAI

func mockOpenAIClient(maxAttempts: Int = 4) -> OpenAIClient {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [MockURLProtocol.self]
    return OpenAIClient(apiKey: "test-key", maxAttempts: maxAttempts, session: URLSession(configuration: configuration))
}

/// A Responses API event stream ending with a response holding `output`.
func responseStream(output: [JSONValue], events: [JSONValue] = [], status: String = "completed", incomplete: String? = nil) -> String {
    var response: [String: JSONValue] = [
        "id": "resp_1", "object": "response", "model": "gpt-5.4", "status": .string(status), "output": .array(output),
        "usage": ["input_tokens": 200, "input_tokens_details": ["cached_tokens": 80, "cache_write_tokens": 0], "output_tokens": 42, "output_tokens_details": ["reasoning_tokens": 30]],
    ]
    if let incomplete { response["incomplete_details"] = ["reason": .string(incomplete)] }
    let all = events + [["type": .string(status == "completed" ? "response.completed" : "response.incomplete"), "response": .object(response)]]
    return all.map { event in
        "event: \(event["type"]?.stringValue ?? "")\ndata: \(String(decoding: try! event.encoded(), as: UTF8.self))\n\n"
    }.joined()
}

extension MockNetworkTests {
    struct OpenAIClientTests {
        static let reasoning: JSONValue = ["type": "reasoning", "id": "rs_1", "summary": [], "encrypted_content": "opaque"]
        static let call: JSONValue = ["type": "function_call", "id": "fc_1", "call_id": "call_1", "name": "add_part", "arguments": "{\"part\": \"c-0402\", \"count\": 2}", "status": "completed"]

        @Test func streamsReasoningTextAndToolCalls() async throws {
            MockURLProtocol.reset([.init(status: 200, body: responseStream(
                output: [Self.reasoning, ["type": "message", "id": "msg_1", "role": "assistant", "content": [["type": "output_text", "text": "Adding a capacitor.", "annotations": []]]], Self.call],
                events: [
                    ["type": "response.reasoning_summary_text.delta", "delta": "Need decoupling."],
                    ["type": "response.output_text.delta", "delta": "Adding "],
                    ["type": "response.output_item.added", "item": ["type": "function_call", "name": "add_part"]],
                ]
            ))])

            let events = Mutex<[String]>([])
            let message = try await mockOpenAIClient().send(ClaudeRequest(model: .gpt54, messages: [["role": "user", "content": "Hi"]])) { event in
                events.withLock {
                    switch event {
                    case .thinking(let text): $0.append("thinking:\(text)")
                    case .text(let text): $0.append("text:\(text)")
                    case .toolCall(let name): $0.append("tool:\(name)")
                    case .usage: break
                    }
                }
            }

            #expect(message.text == "Adding a capacitor.")
            #expect(message.stopReason == "tool_use")
            #expect(message.toolUses.first?.toolUseID == "call_1")
            #expect(message.toolUses.first?.toolName == "add_part")
            #expect(message.toolUses.first?.toolInput == ["part": "c-0402", "count": 2])
            // Cached tokens count apart from the rest of the input, as Anthropic reports them.
            #expect(message.usage == ClaudeUsage(inputTokens: 120, outputTokens: 42, cacheReadTokens: 80))
            #expect(events.withLock { $0 } == ["thinking:Need decoupling.", "text:Adding ", "tool:add_part"])
        }

        @Test func sendsAResponsesRequest() async throws {
            MockURLProtocol.reset([.init(status: 200, body: responseStream(output: []))])
            _ = try await mockOpenAIClient().send(ClaudeRequest(
                model: .gpt54,
                system: ["Instructions.", "Catalog."],
                messages: [["role": "user", "content": "Plan it"]],
                tools: DesignPlanner.tools,
                maxTokens: 1_000,
                effort: "high",
                outputSchema: ["type": "object"]
            ))

            let request = try #require(MockURLProtocol.requests.first)
            #expect(request.url?.absoluteString == "https://api.openai.com/v1/responses")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
            let body = try JSONValue.decode(try #require(request.httpBody))
            #expect(body["model"] == "gpt-5.4")
            #expect(body["instructions"] == "Instructions.\n\nCatalog.")
            #expect(body["input"] == [["type": "message", "role": "user", "content": "Plan it"]])
            #expect(body["max_output_tokens"] == 1_000)
            #expect(body["store"] == false)
            #expect(body["include"] == ["reasoning.encrypted_content"])
            #expect(body["reasoning"]?["effort"] == "high")
            #expect(body["text"]?["format"]?["type"] == "json_schema")
            #expect(body["text"]?["format"]?["schema"] == ["type": "object"])
            // Tools are flat functions with the Messages API schema as parameters.
            let tool = try #require(body["tools"]?.arrayValue?.first)
            #expect(tool["type"] == "function")
            #expect(tool["name"] == "search_library")
            #expect(tool["parameters"] == DesignPlanner.tools[0]["input_schema"])
        }

        @Test func aToolLoopSendsOpenAIsOwnItemsBack() throws {
            let message = try OpenAIClient.message(from: [
                "id": "resp_1", "model": "gpt-5.4", "output": [Self.reasoning, Self.call],
            ])
            let history: [JSONValue] = [
                ["role": "user", "content": "Plan it"],
                message.asHistory,
                ["role": "user", "content": [
                    ["type": "tool_result", "tool_use_id": "call_1", "content": "Added C1."],
                    ["type": "text", "text": "That was the last search."],
                ]],
            ]
            let input = OpenAIClient.body(for: ClaudeRequest(model: .gpt54, messages: history))["input"]
            #expect(input == [
                ["type": "message", "role": "user", "content": "Plan it"],
                Self.reasoning,
                Self.call,
                ["type": "function_call_output", "call_id": "call_1", "output": "Added C1."],
                ["type": "message", "role": "user", "content": "That was the last search."],
            ])
        }

        @Test func aCutOffAnswerStopsAtMaxTokens() async throws {
            MockURLProtocol.reset([.init(status: 200, body: responseStream(
                output: [["type": "message", "id": "msg_1", "role": "assistant", "content": [["type": "output_text", "text": "{\"parts\": ["]]]],
                status: "incomplete", incomplete: "max_output_tokens"
            ))])
            let message = try await mockOpenAIClient().send(ClaudeRequest(model: .gpt54, messages: [["role": "user", "content": "Hi"]]))
            #expect(message.stopReason == "max_tokens")
        }

        @Test func errorsNameOpenAI() async throws {
            MockURLProtocol.reset([.init(status: 401, body: #"{"error": {"message": "Incorrect API key", "code": "invalid_api_key"}}"#)])
            await #expect(throws: ProviderError(.invalidAPIKey, from: .openAI)) {
                try await mockOpenAIClient().send(ClaudeRequest(model: .gpt54, messages: []))
            }
            #expect(ProviderError(.invalidAPIKey, from: .openAI).localizedDescription == "The OpenAI API key was rejected. Check it in Settings.")

            // Out of credit isn't worth retrying.
            MockURLProtocol.reset([.init(status: 429, body: #"{"error": {"message": "You exceeded your current quota", "code": "insufficient_quota"}}"#)])
            await #expect(throws: ProviderError(.permissionDenied("You exceeded your current quota"), from: .openAI)) {
                try await mockOpenAIClient().send(ClaudeRequest(model: .gpt54, messages: []))
            }
            #expect(MockURLProtocol.requests.count == 1)
        }

        @Test func retriesWithoutSummariesWhenTheyreRefused() async throws {
            OpenAIClient.summariesRefused.store(false, ordering: .relaxed)
            defer { OpenAIClient.summariesRefused.store(false, ordering: .relaxed) }
            MockURLProtocol.reset([
                .init(status: 400, body: #"{"error": {"message": "Your organization must be verified to generate reasoning summaries."}}"#),
                .init(status: 200, body: responseStream(output: [])),
            ])
            _ = try await mockOpenAIClient().send(ClaudeRequest(model: .gpt54, messages: [["role": "user", "content": "Hi"]]))
            let bodies = try MockURLProtocol.requests.map { try JSONValue.decode(try #require($0.httpBody)) }
            #expect(bodies.count == 2)
            #expect(bodies[0]["reasoning"]?["summary"] == "auto")
            #expect(bodies[1]["reasoning"]?["summary"] == nil)
        }

        @Test func offersReasoningModelsNewestFirst() {
            let models = OpenAIClient.designModels(from: [
                ("gpt-5", 100), ("gpt-5.4", 300), ("gpt-5.4-mini", 290), ("gpt-5-2025-08-07", 99),
                ("gpt-4o", 50), ("gpt-realtime", 310), ("gpt-5-chat-latest", 120), ("gpt-5.4-pro", 305),
                ("gpt-image-1", 200), ("text-embedding-3-large", 10), ("o3", 90), ("whisper-1", 5),
            ])
            #expect(models.map(\.id) == ["gpt-5.4", "gpt-5.4-mini", "gpt-5", "o3"])
            #expect(models[0].price != nil)
            #expect(models[1].displayName == "GPT-5.4 mini")
            #expect(models[1].price == nil)
        }

        @Test func offersNewerClaudeModelsAfterTheKnownOnes() {
            let models = ClaudeClient.designModels(from: [
                ("claude-sonnet-5-5", "Claude Sonnet 5.5"), ("claude-opus-6", "Claude Opus 6"),
                ("claude-opus-5-5", "Claude Opus 5.5"), ("claude-opus-4-1", "Claude Opus 4.1"),
                ("claude-haiku-5-5", "Claude Haiku 5.5"),
            ])
            #expect(models.map(\.id) == ["claude-opus-5-5", "claude-sonnet-5-5", "claude-opus-6"])
            #expect(models[2].displayName == "Claude Opus 6")
            #expect(models[2].provider == .anthropic)
        }
    }
}
