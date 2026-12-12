import Foundation
import Synchronization
import Testing
@testable import PCBAI

/// Serves canned HTTP responses in order and records the requests made.
/// Tests that share `MockURLProtocol`'s reply queue, run one at a time.
@Suite(.serialized)
enum MockNetworkTests {}

final class MockURLProtocol: URLProtocol {
    struct Reply {
        var status: Int
        var body: String
        var headers: [String: String] = [:]
    }

    static let state = Mutex<(replies: [Reply], requests: [URLRequest])>(([], []))

    static func reset(_ replies: [Reply]) {
        state.withLock { $0 = (replies, []) }
    }

    static var requests: [URLRequest] { state.withLock { $0.requests } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var recorded = request
        if recorded.httpBody == nil, let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(buffer, count: count)
            }
            stream.close()
            recorded.httpBody = data
        }
        let reply = Self.state.withLock { state -> Reply? in
            state.requests.append(recorded)
            return state.replies.isEmpty ? nil : state.replies.removeFirst()
        } ?? Reply(status: 500, body: "{}")
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

func mockClient(maxAttempts: Int = 4) -> ClaudeClient {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [MockURLProtocol.self]
    return ClaudeClient(apiKey: "test-key", maxAttempts: maxAttempts, session: URLSession(configuration: configuration))
}

/// A server-sent event stream for a message with the given events.
func sse(_ events: [JSONValue]) -> String {
    events.map { event in
        "event: \(event["type"]?.stringValue ?? "")\ndata: \(String(decoding: try! event.encoded(), as: UTF8.self))\n\n"
    }.joined()
}

func messageStream(blocks: [JSONValue], deltas: [JSONValue] = [], stopReason: String = "end_turn", stopDetails: JSONValue? = nil) -> String {
    var events: [JSONValue] = [
        ["type": "message_start", "message": ["id": "msg_1", "type": "message", "role": "assistant", "model": "claude-opus-5-5", "content": [], "usage": ["input_tokens": 120, "output_tokens": 1, "cache_read_input_tokens": 80]]],
    ]
    for (index, block) in blocks.enumerated() {
        events.append(["type": "content_block_start", "index": .number(Double(index)), "content_block": block])
        for delta in deltas where delta["index"]?.intValue == index {
            events.append(["type": "content_block_delta", "index": .number(Double(index)), "delta": delta["delta"]!])
        }
        events.append(["type": "content_block_stop", "index": .number(Double(index))])
    }
    var delta: [String: JSONValue] = ["stop_reason": .string(stopReason)]
    if let stopDetails { delta["stop_details"] = stopDetails }
    events.append(["type": "message_delta", "delta": .object(delta), "usage": ["output_tokens": 42]])
    events.append(["type": "message_stop"])
    return sse(events)
}

extension MockNetworkTests {
    struct ClaudeClientTests {
        @Test func streamsTextThinkingAndToolCalls() async throws {
            MockURLProtocol.reset([.init(status: 200, body: messageStream(
                blocks: [
                    ["type": "thinking", "thinking": ""],
                    ["type": "text", "text": ""],
                    ["type": "tool_use", "id": "toolu_1", "name": "add_part", "input": [:]],
                ],
                deltas: [
                    ["index": 0, "delta": ["type": "thinking_delta", "thinking": "Need decoupling."]],
                    ["index": 0, "delta": ["type": "signature_delta", "signature": "sig123"]],
                    ["index": 1, "delta": ["type": "text_delta", "text": "Adding "]],
                    ["index": 1, "delta": ["type": "text_delta", "text": "a capacitor."]],
                    ["index": 2, "delta": ["type": "input_json_delta", "partial_json": "{\"part\": \"c-0402\","]],
                    ["index": 2, "delta": ["type": "input_json_delta", "partial_json": " \"count\": 2}"]],
                ],
                stopReason: "tool_use"
            ))])

            let events = Mutex<[String]>([])
            let message = try await mockClient().send(ClaudeRequest(model: .opus55, messages: [["role": "user", "content": "Hi"]])) { event in
                events.withLock {
                    switch event {
                    case .thinking(let text): $0.append("thinking:\(text)")
                    case .text(let text): $0.append("text:\(text)")
                    case .toolCall(let name): $0.append("tool:\(name)")
                    case .usage(let usage, let isNew): $0.append("usage:\(usage.inputTokens)+\(usage.outputTokens)\(isNew ? " new" : "")")
                    }
                }
            }

            // What it used is known from the start, and for real at the end.
            #expect(events.withLock { $0 }.first == "usage:120+1 new")
            #expect(events.withLock { $0 }.last == "usage:120+42")
            #expect(message.text == "Adding a capacitor.")
            #expect(message.stopReason == "tool_use")
            #expect(message.toolUses.first?.toolName == "add_part")
            #expect(message.toolUses.first?.toolInput == ["part": "c-0402", "count": 2])
            // Thinking blocks keep their signature so they can be sent back unchanged.
            #expect(message.content[0].raw == ["type": "thinking", "thinking": "Need decoupling.", "signature": "sig123"])
            #expect(message.usage == ClaudeUsage(inputTokens: 120, outputTokens: 42, cacheReadTokens: 80))
            #expect(events.withLock { $0 }.contains("tool:add_part"))
            #expect(events.withLock { $0 }.contains("thinking:Need decoupling."))
        }

        /// A long reply's cost grows while it streams, so a job stopped in
        /// the middle isn't free.
        @Test func estimatesUsageWhileStreaming() async throws {
            let chunk = String(repeating: "word ", count: 400)
            MockURLProtocol.reset([.init(status: 200, body: messageStream(
                blocks: [["type": "text", "text": ""]],
                deltas: (0..<3).map { _ in ["index": 0, "delta": ["type": "text_delta", "text": .string(chunk)]] }
            ))])
            let outputs = Mutex<[Int]>([])
            _ = try await mockClient().send(ClaudeRequest(model: .opus55, messages: [["role": "user", "content": "Hi"]])) { event in
                if case .usage(let usage, _) = event { outputs.withLock { $0.append(usage.outputTokens) } }
            }
            // The start, an estimate after each chunk, then the real count.
            #expect(outputs.withLock { $0 } == [1, 666, 1333, 2000, 42])
        }

        @Test func sendsTheRightHeadersAndBody() async throws {
            MockURLProtocol.reset([.init(status: 200, body: messageStream(blocks: [["type": "text", "text": "ok"]]))])
            _ = try await mockClient().send(ClaudeRequest(
                model: .opus55, system: ["You design PCBs."], messages: [["role": "user", "content": "Hi"]],
                effort: "high", outputSchema: ["type": "object"]
            ))
            let request = try #require(MockURLProtocol.requests.first)
            #expect(request.url?.path == "/v1/messages")
            #expect(request.value(forHTTPHeaderField: "x-api-key") == "test-key")
            #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
            #expect(request.value(forHTTPHeaderField: "anthropic-beta") == "server-side-fallback-2026-07-01")
            let body = try JSONValue.decode(try #require(request.httpBody))
            #expect(body["model"] == "claude-opus-5-5")
            #expect(body["stream"] == true)
            #expect(body["fallbacks"] == "default")
            #expect(body["output_config"]?["effort"] == "high")
            #expect(body["output_config"]?["format"]?["type"] == "json_schema")
            #expect(body["system"]?.arrayValue?.first?["text"] == "You design PCBs.")
            #expect(body["temperature"] == nil)
        }

        @Test func haikuHasNoServerFallback() async throws {
            MockURLProtocol.reset([.init(status: 200, body: messageStream(blocks: [["type": "text", "text": "ok"]]))])
            _ = try await mockClient().send(ClaudeRequest(model: .haiku55, messages: [["role": "user", "content": "Hi"]]))
            let request = try #require(MockURLProtocol.requests.first)
            #expect(request.value(forHTTPHeaderField: "anthropic-beta") == nil)
            #expect(try JSONValue.decode(try #require(request.httpBody))["fallbacks"] == nil)
        }

        @Test func retriesOverloadedThenSucceeds() async throws {
            MockURLProtocol.reset([
                .init(status: 529, body: #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#, headers: ["retry-after": "0"]),
                .init(status: 200, body: messageStream(blocks: [["type": "text", "text": "done"]])),
            ])
            let message = try await mockClient().send(ClaudeRequest(model: .opus55, messages: [["role": "user", "content": "Hi"]]))
            #expect(message.text == "done")
            #expect(MockURLProtocol.requests.count == 2)
        }

        /// A reply that ran out of room stops in the middle of a tool call:
        /// that call is dropped and the reply says it was cut, so the caller
        /// can say so. The same in a whole reply is an error.
        @Test func aReplyCutAtItsLimitDropsTheHalfWrittenCall() async throws {
            let blocks: [JSONValue] = [["type": "text", "text": ""], ["type": "tool_use", "id": "toolu_1", "name": "connect", "input": [:]]]
            let deltas: [JSONValue] = [
                ["index": 0, "delta": ["type": "text_delta", "text": "Connecting."]],
                ["index": 1, "delta": ["type": "input_json_delta", "partial_json": #"{"net": "GN"#]],
            ]
            // Cut twice: the second try (with less effort) is cut too.
            let cut = messageStream(blocks: blocks, deltas: deltas, stopReason: "max_tokens")
            MockURLProtocol.reset([.init(status: 200, body: cut), .init(status: 200, body: cut)])
            let message = try await mockClient().send(ClaudeRequest(model: .opus55, messages: [["role": "user", "content": "Hi"]]))
            #expect(message.stopReason == "max_tokens")
            #expect(message.text == "Connecting.")
            #expect(!message.content.contains { $0.type == "tool_use" })

            MockURLProtocol.reset([.init(status: 200, body: messageStream(blocks: blocks, deltas: deltas, stopReason: "tool_use"))])
            await #expect(throws: ClaudeError.self) {
                try await mockClient().send(ClaudeRequest(model: .opus55, messages: [["role": "user", "content": "Hi"]]))
            }
        }

        /// A reply that ran out of room is asked for once more, one step
        /// down in effort, and both replies' usage is counted.
        @Test func aReplyOutOfRoomIsAskedAgainWithLessEffort() async throws {
            MockURLProtocol.reset([
                .init(status: 200, body: messageStream(blocks: [["type": "text", "text": "Thinking a"]], stopReason: "max_tokens")),
                .init(status: 200, body: messageStream(blocks: [["type": "text", "text": "done"]])),
            ])
            let message = try await mockClient().send(ClaudeRequest(model: .opus55, messages: [["role": "user", "content": "Hi"]], effort: "high"))
            #expect(message.text == "done")
            #expect(message.stopReason == "end_turn")
            #expect(message.usage.outputTokens == 84)
            let efforts = try MockURLProtocol.requests.map { try JSONValue.decode($0.httpBody!)["output_config"]?["effort"]?.stringValue }
            #expect(efforts == ["high", "medium"])
        }

        @Test func effortStepsDownOneLevel() {
            #expect(ClaudeClient.lessEffort(than: "max") == "xhigh")
            #expect(ClaudeClient.lessEffort(than: "xhigh") == "high")
            #expect(ClaudeClient.lessEffort(than: "high") == "medium")
            #expect(ClaudeClient.lessEffort(than: nil) == "medium")
            #expect(ClaudeClient.lessEffort(than: "low") == "low")
        }

        /// A stream that stops before the message ends was cut off on the
        /// way: it's asked for again, not taken as the whole reply.
        @Test func aStreamCutOffIsTriedAgain() async throws {
            let whole = messageStream(blocks: [["type": "text", "text": "done"]])
            let cut = String(whole[..<whole.range(of: "event: message_delta")!.lowerBound])
            MockURLProtocol.reset([.init(status: 200, body: cut), .init(status: 200, body: whole)])
            let message = try await mockClient().send(ClaudeRequest(model: .opus55, messages: [["role": "user", "content": "Hi"]]))
            #expect(message.text == "done")
            #expect(MockURLProtocol.requests.count == 2)
        }

        /// A reply cut off while the app was frozen in the background is
        /// asked for again once it's back, however many tries were left.
        @Test func aReplyCutOffWhileAwayIsAskedAgainOnReturn() async throws {
            let whole = messageStream(blocks: [["type": "text", "text": "done"]])
            let cut = String(whole[..<whole.range(of: "event: message_delta")!.lowerBound])
            MockURLProtocol.reset([.init(status: 200, body: cut), .init(status: 200, body: whole)])
            let away = Atomic<Bool>(true)
            ConnectionGate.set { away.exchange(false, ordering: .relaxed) }
            defer { ConnectionGate.set(nil) }
            let message = try await mockClient(maxAttempts: 1).send(ClaudeRequest(model: .opus55, messages: [["role": "user", "content": "Hi"]]))
            #expect(message.text == "done")
            #expect(MockURLProtocol.requests.count == 2)
        }

        /// Lines that aren't JSON (a proxy's keep-alive, an end marker) are
        /// passed over.
        @Test func linesThatAreNotJSONAreSkipped() async throws {
            let body = "data: ping\n\n" + messageStream(blocks: [["type": "text", "text": "done"]]) + "data: [DONE]\n\n"
            MockURLProtocol.reset([.init(status: 200, body: body)])
            let message = try await mockClient().send(ClaudeRequest(model: .opus55, messages: [["role": "user", "content": "Hi"]]))
            #expect(message.text == "done")
        }

        /// The wait before another try is what the server asked for, within
        /// a minute, whatever it sent.
        @Test func theWaitBeforeAnotherTryIsBounded() {
            #expect(ClaudeClient.backoff(attempt: 1, retryAfter: 86_400) == 60)
            #expect(ClaudeClient.backoff(attempt: 1, retryAfter: -5) == 0)
            #expect(ClaudeClient.backoff(attempt: 3, retryAfter: .nan) == 4)
            #expect(ClaudeClient.backoff(attempt: 3, retryAfter: nil) == 4)
            #expect(ClaudeClient.backoff(attempt: 40, retryAfter: nil) == 20)
        }

        @Test func invalidKeyIsNotRetried() async throws {
            MockURLProtocol.reset([.init(status: 401, body: #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#)])
            await #expect(throws: ClaudeError.invalidAPIKey) {
                try await mockClient().send(ClaudeRequest(model: .opus55, messages: [["role": "user", "content": "Hi"]]))
            }
            #expect(MockURLProtocol.requests.count == 1)
        }

        @Test func refusalIsAnError() async throws {
            MockURLProtocol.reset([.init(status: 200, body: messageStream(blocks: [], stopReason: "refusal", stopDetails: ["type": "refusal", "category": "cyber"]))])
            await #expect(throws: ClaudeError.refused(category: "cyber")) {
                try await mockClient().send(ClaudeRequest(model: .opus55, messages: [["role": "user", "content": "Hi"]]))
            }
        }

        @Test func missingKey() async {
            await #expect(throws: ClaudeError.missingAPIKey) {
                try await ClaudeClient(apiKey: " ").send(ClaudeRequest(model: .opus55, messages: []))
            }
        }

        @Test func usageCost() throws {
            let usage = ClaudeUsage(inputTokens: 1_000_000, outputTokens: 100_000, cacheReadTokens: 1_000_000)
            let cost = try #require(usage.cost(for: .opus55))
            #expect(abs(cost - (4 + 2 + 0.2)) < 0.0001)
            // A model without known prices has no cost, only tokens.
            #expect(usage.cost(for: .listed("gpt-9", displayName: nil, provider: .openAI)) == nil)
        }

        @Test func namesNewModelsWithTheirVersion() {
            #expect(AIModel.listed("claude-fable-5-2", displayName: nil, provider: .anthropic).displayName == "Claude Fable 5.2")
            #expect(AIModel.listed("claude-opus-6", displayName: nil, provider: .anthropic).displayName == "Claude Opus 6")
            #expect(AIModel.listed("claude-sonnet-4-5-20250929", displayName: nil, provider: .anthropic).displayName == "Claude Sonnet 4.5 20250929")
        }

        @Test func jsonValueEncodesIntegersAndSortsKeys() throws {
            let value: JSONValue = ["b": 2, "a": 1.5, "c": [true, nil, "x"]]
            #expect(String(decoding: try value.encoded(), as: UTF8.self) == #"{"a":1.5,"b":2,"c":[true,null,"x"]}"#)
        }
    }
}
