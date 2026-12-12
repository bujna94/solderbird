import PCBCore
import Synchronization
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// The design package type. Its identifier comes from Info.plist so the
    /// product can be renamed in one place (project.yml).
    static let pcbDesign = UTType(
        exportedAs: Bundle.main.object(forInfoDictionaryKey: "PCBDesignTypeIdentifier") as? String ?? "org.simplepcb.design"
    )
}

/// An open design window's document.
///
/// Uses `ReferenceFileDocument` because its successor, `Document`, needs
/// macOS 27 and the app supports macOS 26.
///
/// SwiftUI creates documents and takes save snapshots on background threads
/// while the UI edits on the main thread, so the design lives behind a mutex.
/// Observation is written out by hand because `@Observable` can't wrap it.
final class PCBDocument: ReferenceFileDocument, Observable {
    static let readableContentTypes: [UTType] = [.pcbDesign]

    /// What a save writes: the design and the conversation beside it.
    struct Contents {
        var design: Design
        var conversation: [ConversationEntry]
    }

    private let storage: Mutex<(design: Design, revision: Int, conversation: [ConversationEntry])>
    private let observation = ObservationRegistrar()

    var design: Design {
        get {
            observation.access(self, keyPath: \.design)
            return storage.withLock { $0.design }
        }
        set {
            observation.withMutation(of: self, keyPath: \.design) {
                storage.withLock {
                    $0.design = newValue
                    $0.revision += 1
                }
            }
        }
    }

    /// The conversation with Claude, saved with the design but outside it,
    /// so undo leaves it alone.
    var conversation: [ConversationEntry] {
        get {
            observation.access(self, keyPath: \.conversation)
            return storage.withLock { $0.conversation }
        }
        set {
            observation.withMutation(of: self, keyPath: \.conversation) {
                storage.withLock { $0.conversation = newValue }
            }
        }
    }

    /// Increases with every change, so derived data (fills, checks) can be
    /// cached cheaply.
    var revision: Int {
        observation.access(self, keyPath: \.design)
        return storage.withLock { $0.revision }
    }

    /// A new document's board: 100 × 80 mm, black, with rounded corners
    /// and an M3 hole in each one, in line with the corner's curve (a tap
    /// on one takes it away).
    static func newDesign() -> Design {
        let (width, height) = (Length.mm(100), Length.mm(80))
        let corner = Board.suggestedCornerRadius(width: width, height: height)
        var board = Board.rectangular(width: width, height: height, cornerRadius: corner)
        board.holes = board.cornerHolePositions(inset: max(corner, .mm(4))).map {
            MountingHole(position: $0, diameter: .mm(3.2))
        }
        return Design(board: board)
    }

    /// A new document, shown in 3D from the side.
    static func blank() -> PCBDocument {
        PCBDocument(design: newDesign(), opensInThreeD: true)
    }

    /// Whether there's nothing on the board yet: no parts, copper or text.
    static func isBlank(_ design: Design) -> Bool {
        design.parts.isEmpty && design.tracks.isEmpty && design.vias.isEmpty && design.texts.isEmpty
    }

    /// The editor starts in 3D, from the side, rather than in 2D: for a
    /// board with nothing on it yet, where there's nothing to edit in 2D.
    let opensInThreeD: Bool

    init(design: Design = Design(), opensInThreeD: Bool = false) {
        storage = Mutex((design, 0, []))
        self.opensInThreeD = opensInThreeD
    }

    init(configuration: ReadConfiguration) throws {
        let contents = try DesignArchive.contents(of: configuration.file)
        storage = Mutex((contents.design, 0, contents.conversation))
        opensInThreeD = Self.isBlank(contents.design)
        reopened()
    }

    /// A request the AI hadn't answered when the app closed, or iOS shut
    /// it down: it goes back in the bar to send again.
    private(set) var unansweredRequest: String?

    /// Opened from a file: a conversation that ends with the user's request
    /// was cut off before the AI answered.
    func reopened() {
        guard let last = conversation.last, last.role == .user else { return }
        unansweredRequest = last.text
        conversation.append(ConversationEntry(role: .problem, text: "Solderbird closed before this was answered. Your request is back in the bar: send it again."))
    }

    func snapshot(contentType: UTType) throws -> Contents {
        storage.withLock { Contents(design: $0.design, conversation: $0.conversation) }
    }

    func fileWrapper(snapshot: Contents, configuration: WriteConfiguration) throws -> FileWrapper {
        try DesignArchive.fileWrapper(for: snapshot.design, conversation: snapshot.conversation, generator: Self.generator)
    }

    static var generator: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let name = info["CFBundleName"] as? String ?? "Solderbird"
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return "\(name) \(version) (\(build))"
    }
}

// Declared in an extension so the protocol's main-actor isolation doesn't
// spread to the whole class.
extension PCBDocument: DesignContainer {}
