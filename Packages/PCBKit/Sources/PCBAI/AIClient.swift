import Foundation

/// Something that answers Messages API requests: Claude directly, or an
/// OpenAI model through a client that translates. The planner and the
/// circuit designer speak only this, so either provider runs the same steps.
public protocol AIClient: Sendable {
    func send(_ request: ClaudeRequest, onEvent: (@Sendable (ClaudeStreamEvent) -> Void)?) async throws -> ClaudeMessage
}

/// A `ClaudeError` from a provider other than Anthropic, so its message
/// names the right company.
public struct ProviderError: Error, Hashable, LocalizedError {
    public let provider: AIProvider
    public let error: ClaudeError

    public init(_ error: ClaudeError, from provider: AIProvider) {
        self.provider = provider
        self.error = error
    }

    public var errorDescription: String? { error.description(for: provider) }
}

extension ClaudeClient: AIClient {
    /// The models this key can use that are good enough to design with,
    /// most capable first: the ones the app knows, then newer ones it
    /// doesn't know prices for yet.
    public func designModels() async throws -> [AIModel] {
        var request = URLRequest(url: baseURL.appending(path: "v1/models").appending(queryItems: [URLQueryItem(name: "limit", value: "100")]))
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        let json = try await ModelListing.fetch(request, session: session, provider: .anthropic)
        let listed = (json["data"]?.arrayValue ?? []).compactMap { entry -> (id: String, name: String?)? in
            entry["id"]?.stringValue.map { ($0, entry["display_name"]?.stringValue) }
        }
        return Self.designModels(from: listed)
    }

    static func designModels(from listed: [(id: String, name: String?)]) -> [AIModel] {
        let known: [AIModel] = [.fable52, .opus55, .fable51, .sonnet55].filter { model in listed.contains { $0.id == model.id } }
        let newer = listed.filter { entry in
            guard AIModel.named(entry.id) == nil, entry.id.wholeMatch(of: /claude-(opus|sonnet|fable)-(\d+)(-\d+)?/) != nil else { return false }
            // Major version 5 and up: older models don't take the same requests.
            return entry.id.split(separator: "-").dropFirst(2).first.flatMap { Int($0) }.map { $0 >= 5 } ?? false
        }
        return known + newer.map { AIModel.listed($0.id, displayName: $0.name, provider: .anthropic) }
    }
}

/// Fetching a provider's model list, with its errors in the app's terms.
enum ModelListing {
    static func fetch(_ request: URLRequest, session: URLSession, provider: AIProvider) async throws -> JSONValue {
        var request = request
        request.timeoutInterval = 30
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            throw ProviderError(.network(error.localizedDescription), from: provider)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let message = (try? JSONValue.decode(data))?["error"]?["message"]?.stringValue ?? String(decoding: data.prefix(300), as: UTF8.self)
            throw ProviderError(status == 401 ? .invalidAPIKey : .server(status: status, message: message), from: provider)
        }
        return try JSONValue.decode(data)
    }
}
