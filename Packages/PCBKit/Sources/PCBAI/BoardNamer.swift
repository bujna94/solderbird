import Foundation
import PCBCore

/// A short name for a board planned before plans carried one, from its
/// description: a small model, a few tokens.
public enum BoardNamer {
    /// The small model of `provider`, which names well enough.
    public static func model(for provider: AIProvider) -> AIModel {
        provider == .openAI ? .gpt5Mini : .haiku55
    }

    public static func name(description: String, client: any AIClient, model: AIModel) async throws -> String {
        let message = try await client.send(ClaudeRequest(
            model: model,
            system: ["You name circuit boards for their files. Reply with the name only: two to four words, title case, no quotes and no full stop, e.g. ESP32-S3 LED Ring, Stepper Driver, LiPo USB Charger."],
            messages: [["role": "user", "content": .string(description)]],
            maxTokens: 40
        ), onEvent: nil)
        return DesignPlan.fileTitle(message.text.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”. \n")))
    }
}
