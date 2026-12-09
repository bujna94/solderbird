import Foundation
import Observation
import PCBCore
import PCBLibrary
import PCBRules

/// The bring-up check's state for one board: the steps worked out from the
/// design (nothing here is AI), where the user is, and how each step was
/// answered. Answers are remembered for a saved board, on this Mac, as the
/// web keeps them in the browser.
@MainActor
@Observable
final class BringUpCheck {
    /// A page of the check: a step, or the summary. The summary sits before
    /// the first power-up (it says whether the board is ready for it), or
    /// at the end when there's no power section.
    enum Page: Equatable {
        case step(Int)
        case summary
    }

    struct Answer: Codable, Equatable {
        enum Result: String, Codable {
            case yes, no, other
        }

        var result: Result
        var note: String?
        var at: Date
        /// What the step asked when it was answered: the answer holds only
        /// while the step still asks that.
        var step: String?
    }

    /// A question put to the AI from a step: where in the conversation it
    /// went and the words it was shown with, so its answer is found again
    /// after moving between steps or closing the check.
    struct Question: Equatable {
        let from: Int
        let shown: String
    }

    private struct Stored: Codable {
        var answers: [String: Answer] = [:]
        /// The step the user was on, by id ("summary" for the summary).
        var at: String?
    }

    private unowned let editor: EditorModel
    private(set) var plan: BringUpPlan?
    private(set) var failure: String?
    private var stored = Stored()
    private(set) var questions: [String: Question] = [:]
    @ObservationIgnored private var plannedRevision: Int?
    @ObservationIgnored private var planning: Task<Void, Never>?
    /// The file the answers were last read for.
    @ObservationIgnored private var loadedFor: URL?

    init(editor: EditorModel) {
        self.editor = editor
        load()
    }

    // MARK: The plan

    /// Works the steps out again when the board has changed (the AI can
    /// change it while the check is open), so they always match it.
    func refresh() {
        if loadedFor != editor.fileURL { load() }
        let revision = editor.document.revision
        guard plannedRevision != revision else { return }
        plannedRevision = revision
        let design = editor.design
        let latest = editor.latestAnalysis
        planning?.cancel()
        planning = Task { [weak self] in
            let plan = await Task.detached(priority: .userInitiated) {
                let analysis = if let latest, latest.revision == revision {
                    latest
                } else {
                    DesignAnalysis(design: design, revision: revision, knowledge: PartLibrary.builtIn.knowledge)
                }
                return BringUpPlan.make(for: design, blocked: Self.blocked(design: design, analysis: analysis))
            }.value
            guard let self, !Task.isCancelled, self.editor.document.revision == revision else { return }
            self.plan = plan
            self.failure = nil
            self.keepPlace()
        }
    }

    /// Why the board can't be checked yet: it isn't finished.
    nonisolated static func blocked(design: Design, analysis: DesignAnalysis) -> String? {
        let errors = analysis.problems.filter { $0.severity == .error }.count
        let unrouted = analysis.unroutedCount
        if design.parts.isEmpty { return "Add parts first: the bring-up check is for a finished board." }
        if errors > 0 { return "Fix the board’s \(errors == 1 ? "error" : "\(errors) errors") first: the bring-up check is for a finished board." }
        if unrouted > 0 { return "Route the last \(unrouted == 1 ? "connection" : "\(unrouted) connections") first: the bring-up check is for a finished board." }
        return nil
    }

    var steps: [BringUpPlan.Step] { plan?.steps ?? [] }

    var pages: [Page] {
        guard let plan else { return [] }
        let steps = plan.steps.indices.map(Page.step)
        guard let power = plan.steps.firstIndex(where: { $0.section == "power" }) else { return steps + [.summary] }
        return Array(steps[..<power]) + [.summary] + Array(steps[power...])
    }

    func section(of step: BringUpPlan.Step) -> BringUpPlan.Section? {
        plan?.sections.first { $0.id == step.section }
    }

    // MARK: Where the user is

    /// The page the user was on; the first unanswered step otherwise.
    var position: Int {
        let pages = pages
        guard !pages.isEmpty else { return 0 }
        if let at = pages.firstIndex(where: { id(of: $0) == stored.at }) { return at }
        let answers = answers
        return pages.firstIndex { page in
            if case .step(let index) = page { return answers[steps[index].id] == nil }
            return false
        } ?? 0
    }

    var page: Page? {
        let pages = pages
        return pages.indices.contains(position) ? pages[position] : nil
    }

    var currentStep: BringUpPlan.Step? {
        if case .step(let index)? = page { return steps[index] }
        return nil
    }

    func go(to index: Int) {
        let pages = pages
        guard !pages.isEmpty else { return }
        stored.at = id(of: pages[max(0, min(index, pages.count - 1))])
        save()
    }

    func go(toStep id: String) {
        if let index = pages.firstIndex(where: { self.id(of: $0) == id }) { go(to: index) }
    }

    /// Where the check opened is kept, so answering a step doesn't move it.
    private func keepPlace() {
        let pages = pages
        if !pages.isEmpty, !pages.contains(where: { id(of: $0) == stored.at }) { go(to: position) }
    }

    private func id(of page: Page) -> String {
        switch page {
        case .step(let index): steps.indices.contains(index) ? steps[index].id : ""
        case .summary: "summary"
        }
    }

    // MARK: Answers

    /// The answers to what the steps ask now.
    var answers: [String: Answer] {
        var current: [String: Answer] = [:]
        for step in steps {
            if let given = stored.answers[step.id], given.step == Self.signature(of: step) { current[step.id] = given }
        }
        return current
    }

    func answer(_ id: String, _ value: Answer?) {
        if var value, let step = steps.first(where: { $0.id == id }) {
            value.step = Self.signature(of: step)
            stored.answers[id] = value
        } else {
            stored.answers[id] = nil
        }
        save()
    }

    func startOver() {
        stored = Stored()
        save()
    }

    /// Whether everything before the first power-up read as expected, with
    /// nothing required left out.
    var readyToPower: Bool {
        let answers = answers
        return steps.filter { $0.section != "power" }.allSatisfy { step in
            answers[step.id].map { $0.result == .yes } ?? (step.optional == true)
        }
    }

    /// What a step asks (not where its pads sit on the board). Once the
    /// design changes what the step measures (a different value, another
    /// pad, a new part on the rail), an old answer no longer counts.
    static func signature(of step: BringUpPlan.Step) -> String {
        func probe(_ spot: BringUpPlan.Probe?) -> String { spot.map { "\($0.part)/\($0.pad)/\($0.net)" } ?? "-" }
        return [
            step.mode, probe(step.red), probe(step.black), step.expect.display, step.expect.unit ?? "-",
            step.expect.beep.map(String.init) ?? "-", step.highlight.joined(separator: ","),
        ].joined(separator: "|")
    }

    // MARK: Questions for the AI

    func question(for id: String) -> Question? { questions[id] }

    func asked(_ id: String, _ question: Question) {
        questions[id] = question
    }

    // MARK: Remembering

    private var storageKey: String? {
        editor.fileURL.map { "BringUpCheck.v1:\($0.standardizedFileURL.path)" }
    }

    /// The answers kept for this board's file. A board not saved yet keeps
    /// them while its window is open.
    private func load() {
        let wasUnsaved = loadedFor == nil
        loadedFor = editor.fileURL
        guard let key = storageKey else { return }
        if let data = UserDefaults.standard.data(forKey: key), let saved = try? JSONDecoder().decode(Stored.self, from: data) {
            stored = saved
        } else if wasUnsaved {
            // Saved for the first time: what was answered goes with it.
            save()
        } else {
            stored = Stored()
        }
    }

    private func save() {
        guard let key = storageKey, let data = try? JSONEncoder().encode(stored) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}

extension EditorModel {
    /// Why the bring-up check can't open yet, for the button's tooltip; nil
    /// when the board is finished: no errors, nothing left to route.
    var bringUpBlocked: String? {
        if design.parts.isEmpty { return "Make a board first" }
        let analysis = analysis
        if analysis.revision != document.revision { return "Checking the board…" }
        let errors = analysis.problems.filter { $0.severity == .error }.count
        if errors > 0 { return "Fix the \(errors == 1 ? "error" : "\(errors) errors") first: the check is for a finished board" }
        let unrouted = analysis.unroutedCount
        if unrouted > 0 { return "Route the \(unrouted == 1 ? "last connection" : "\(unrouted) unrouted connections") first: the check is for a finished board" }
        return nil
    }
}
