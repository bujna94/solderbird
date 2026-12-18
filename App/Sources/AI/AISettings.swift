import Foundation
import Observation
import PCBAI
import Security

/// The user's API keys, one per provider, kept in the login keychain.
enum APIKeyStore {
    private static func service(_ provider: AIProvider) -> String {
        let suffix = provider == .anthropic ? "anthropic" : "openai"
        return Bundle.main.bundleIdentifier.map { "\($0).\(suffix)" } ?? "simplePCB.\(suffix)"
    }
    private static let account = "api-key"

    /// The newest saved key. Builds signed differently can leave older
    /// copies behind that this one can't read; only the newest is tried, so
    /// those never bring up a password prompt.
    static func load(_ provider: AIProvider) -> String? {
        #if os(iOS)
        // iOS has no item references for passwords (the Mac way below finds
        // nothing there), and only this app's own copy to read.
        var data: AnyObject?
        let lookup: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service(provider),
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        guard SecItemCopyMatching(lookup as CFDictionary, &data) == errSecSuccess,
              let data = data as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty
        else { return nil }
        return key
        #else
        var result: AnyObject?
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service(provider),
            kSecAttrAccount as String: account,
            kSecReturnAttributes as String: true,
            kSecReturnRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let items = result as? [[String: Any]] else { return nil }
        func modified(_ item: [String: Any]) -> Date { item[kSecAttrModificationDate as String] as? Date ?? .distantPast }
        if let item = items.max(by: { modified($0) < modified($1) }), let reference = item[kSecValueRef as String] {
            var data: AnyObject?
            let fetch: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecValueRef as String: reference,
                kSecReturnData as String: true,
            ]
            if SecItemCopyMatching(fetch as CFDictionary, &data) == errSecSuccess,
               let data = data as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty {
                return key
            }
        }
        return nil
        #endif
    }

    @discardableResult
    static func save(_ key: String?, for provider: AIProvider) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service(provider),
            kSecAttrAccount as String: account,
        ]
        // Every old copy this build may remove; one at a time on some keychains.
        var removed = 0
        while removed < 8, SecItemDelete(query as CFDictionary) == errSecSuccess { removed += 1 }
        guard let key, !key.isEmpty else { return true }
        var item = query
        item[kSecValueData as String] = Data(key.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}

/// AI preferences shared by all windows.
@MainActor
@Observable
final class AISettings {
    static let shared = AISettings()

    /// Claude models offered before Anthropic's list has been fetched, most
    /// capable first. Fable 5.2 is the default, as on the web: it designs
    /// the better board, and Opus 5.5 is there for a faster, cheaper one.
    static let claudeModels: [AIModel] = [.fable52, .opus55, .sonnet55]
    /// OpenAI models offered before OpenAI's list has been fetched.
    static let openAIModels: [AIModel] = [.gpt54, .gpt5, .gpt5Mini]

    /// Providers with a key saved.
    private(set) var providersWithKeys: Set<AIProvider> = []
    /// Keys as entered or last read, so a keychain that later refuses this
    /// build doesn't take one away mid-session.
    private var keys: [AIProvider: String] = [:]
    /// Keys removed this session, so an old copy the keychain kept isn't
    /// picked up again.
    private var removed: Set<AIProvider> = []
    /// The keychain refused the key just saved: it works until the app quits.
    private(set) var saveFailed: Set<AIProvider> = []
    /// Models each provider listed for its key, saved between launches.
    private(set) var listedModels: [AIProvider: [AIModel]] = [:]
    /// Providers whose model list is being fetched.
    private(set) var refreshing: Set<AIProvider> = []
    private(set) var refreshErrors: [AIProvider: String] = [:]
    var designModelID: String {
        didSet { UserDefaults.standard.set(designModelID, forKey: "designModel") }
    }

    /// The most a job spends, in dollars, on the checking and fixing it does
    /// on its own after a change; 0 for no limit.
    var jobSpendingLimit: Double {
        didSet { UserDefaults.standard.set(jobSpendingLimit, forKey: "jobSpendingLimit") }
    }

    /// The limits offered, in dollars; 0 is none.
    static let spendingLimits: [Double] = [2, 5, 10, 20, 0]
    static let defaultSpendingLimit: Double = 5

    private static var isSnapshot: Bool { ProcessInfo.processInfo.arguments.contains("--snapshot") }

    private init() {
        designModelID = UserDefaults.standard.string(forKey: "designModel") ?? AIModel.fable52.id
        jobSpendingLimit = UserDefaults.standard.object(forKey: "jobSpendingLimit") as? Double ?? Self.defaultSpendingLimit
        // Snapshot runs never touch the keychain: an item saved by another
        // build would bring up a password prompt.
        for provider in AIProvider.allCases {
            if !Self.isSnapshot, let key = APIKeyStore.load(provider), !key.isEmpty {
                keys[provider] = key
                providersWithKeys.insert(provider)
            }
            if let data = UserDefaults.standard.data(forKey: "models.\(provider.rawValue)"),
               let models = try? JSONDecoder().decode([AIModel].self, from: data), !models.isEmpty {
                listedModels[provider] = models
            }
        }
    }

    var hasAPIKey: Bool { !providersWithKeys.isEmpty }

    /// Whether the AI can run now: it needs a key of the user's own.
    var canUseAI: Bool { hasAPIKey }

    func hasKey(_ provider: AIProvider) -> Bool { providersWithKeys.contains(provider) }

    /// The models a provider offers for designing: its list when fetched,
    /// otherwise the ones the app knows.
    func models(for provider: AIProvider) -> [AIModel] {
        listedModels[provider] ?? (provider == .anthropic ? Self.claudeModels : Self.openAIModels)
    }

    /// Models to choose from: those of the providers with keys, or Claude's
    /// before any key is saved.
    var choosableModels: [AIModel] {
        let providers = AIProvider.allCases.filter(hasKey)
        return (providers.isEmpty ? [.anthropic] : providers).flatMap(models)
    }

    /// The chosen model, or the first one with a key when the choice can't
    /// be used anymore (its key removed, or no longer listed).
    var designModel: AIModel {
        let choosable = choosableModels
        if let chosen = choosable.first(where: { $0.id == designModelID }) { return chosen }
        // A provider's own default: the newest full-size model it lists.
        return choosable.first { !$0.id.contains("mini") && !$0.id.contains("nano") } ?? choosable.first ?? .fable52
    }

    /// What the conversation calls the assistant: Claude, or GPT.
    var assistantName: String { designModel.provider.assistant }

    /// Why AI features can't run yet.
    var missingKeyMessage: String { "Add an Anthropic or OpenAI API key in Settings to use AI features." }

    func setAPIKey(_ key: String?, for provider: AIProvider) {
        let trimmed = key?.trimmingCharacters(in: .whitespacesAndNewlines)
        if !APIKeyStore.save(trimmed, for: provider), trimmed?.isEmpty == false {
            saveFailed.insert(provider)
        } else {
            saveFailed.remove(provider)
        }
        keys[provider] = trimmed?.isEmpty == false ? trimmed : nil
        if keys[provider] == nil {
            removed.insert(provider)
            providersWithKeys.remove(provider)
            refreshErrors[provider] = nil
        } else {
            removed.remove(provider)
            providersWithKeys.insert(provider)
            // A new key may reach other models: list them, and design with
            // that provider's default unless the choice is still there.
            Task { await refreshModels(for: provider) }
        }
    }

    private func key(for provider: AIProvider) -> String? {
        if keys[provider] == nil, !removed.contains(provider), !Self.isSnapshot { keys[provider] = APIKeyStore.load(provider) }
        return keys[provider].flatMap { $0.isEmpty ? nil : $0 }
    }

    /// A client for the chosen model's provider, or nil without its key.
    func client() -> (any AIClient)? {
        client(for: designModel.provider)
    }

    private func client(for provider: AIProvider) -> (any AIClient)? {
        guard let key = key(for: provider) else { return nil }
        return switch provider {
        case .anthropic: ClaudeClient(apiKey: key)
        case .openAI: OpenAIClient(apiKey: key)
        }
    }

    /// `designer` for the work a job does on its own after the change the
    /// user asked for (the checks' fix rounds, the engineering review and
    /// its fixes): the same, but it stops asking the AI at the spending
    /// limit. Each job gets its own.
    func limited(_ designer: CircuitDesigner) -> CircuitDesigner {
        guard jobSpendingLimit > 0 else { return designer }
        var limited = designer
        limited.client = BudgetedClient(designer.client, budget: JobBudget(limit: jobSpendingLimit))
        return limited
    }

    /// Fetches the models each key can use.
    func refreshModels() async {
        await withTaskGroup(of: Void.self) { group in
            for provider in providersWithKeys {
                group.addTask { await self.refreshModels(for: provider) }
            }
        }
    }

    func refreshModels(for provider: AIProvider) async {
        guard let key = key(for: provider), !refreshing.contains(provider) else { return }
        refreshing.insert(provider)
        defer { refreshing.remove(provider) }
        do {
            let models = switch provider {
            case .anthropic: try await ClaudeClient(apiKey: key).designModels()
            case .openAI: try await OpenAIClient(apiKey: key).designModels()
            }
            refreshErrors[provider] = nil
            guard !models.isEmpty else { return }
            listedModels[provider] = models
            if let data = try? JSONEncoder().encode(models) {
                UserDefaults.standard.set(data, forKey: "models.\(provider.rawValue)")
            }
        } catch {
            refreshErrors[provider] = error.localizedDescription
        }
    }
}
