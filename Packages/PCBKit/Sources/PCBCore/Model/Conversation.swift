/// One turn of the conversation with Claude about a design: what the user
/// asked, or what Claude did and said. Saved with the design, beside it
/// rather than in it, so undoing a change keeps the reply that explains it.
public struct ConversationEntry: Identifiable, Hashable, Sendable, Codable {
    public enum Role: String, Hashable, Sendable, Codable {
        case user
        case claude
        /// Something went wrong; said by the app.
        case problem
        /// Where Claude asked the design's questions: they show here, so
        /// whatever is said after them follows them.
        case questions
    }

    public var id: UUID
    public var role: Role
    public var text: String
    /// Small print under a reply, e.g. its cost.
    public var footnote: String?
    public var date: Date
    /// How the work behind a reply went (each step's time and cost, what
    /// the checks found), kept with the design to look into a slow or
    /// costly reply later. Not shown.
    public var log: String?

    public init(id: UUID = UUID(), role: Role, text: String, footnote: String? = nil, date: Date = Date(), log: String? = nil) {
        self.id = id
        self.role = role
        self.text = text
        self.footnote = footnote
        self.date = date
        self.log = log
    }
}
