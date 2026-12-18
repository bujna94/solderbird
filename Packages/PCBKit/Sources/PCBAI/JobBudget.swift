import Foundation

/// What a job may spend on the checking and fixing it does on its own after
/// the change the user asked for. One fix that went wrong ran for an hour
/// and a half and cost more than the board: with a budget, the job stops
/// asking the AI once it's spent, keeps what's done, and says so.
public final class JobBudget: @unchecked Sendable {
    /// In dollars.
    public let limit: Double
    private let lock = NSLock()
    private var total = 0.0

    public init(limit: Double) {
        self.limit = limit
    }

    /// What the job's follow-up work has cost so far, in dollars.
    public var spent: Double {
        lock.withLock { total }
    }

    public var isSpent: Bool { spent >= limit }

    /// Counts a reply's cost. A model whose prices aren't known costs
    /// nothing here: its jobs aren't limited.
    public func add(_ usage: ClaudeUsage, model: AIModel) {
        guard let cost = usage.cost(for: model) else { return }
        lock.withLock { total += cost }
    }
}

/// A job's budget ran out before this request was sent.
public struct SpendingLimitReached: LocalizedError, Hashable, Sendable {
    /// In dollars.
    public var limit: Double

    public init(limit: Double) {
        self.limit = limit
    }

    /// "$5", "$2.50".
    public static func format(_ dollars: Double) -> String {
        dollars.rounded() == dollars ? "$\(Int(dollars))" : String(format: "$%.2f", dollars)
    }

    public var errorDescription: String? {
        "The job reached its \(Self.format(limit)) spending limit."
    }
}

/// A client that counts what each reply costs against a job's budget, and
/// sends nothing more once the budget is spent. A reply under way is never
/// cut short, so a job can pass its limit by one reply.
public struct BudgetedClient: AIClient {
    public var base: any AIClient
    public var budget: JobBudget

    public init(_ base: any AIClient, budget: JobBudget) {
        self.base = base
        self.budget = budget
    }

    public func send(_ request: ClaudeRequest, onEvent: (@Sendable (ClaudeStreamEvent) -> Void)?) async throws -> ClaudeMessage {
        guard !budget.isSpent else { throw SpendingLimitReached(limit: budget.limit) }
        let message = try await base.send(request, onEvent: onEvent)
        budget.add(message.usage, model: request.model)
        return message
    }
}
