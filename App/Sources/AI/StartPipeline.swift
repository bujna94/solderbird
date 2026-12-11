import Foundation
import PCBAI
import PCBCore
import PCBRules

extension EditorModel {
    /// Whether Start can run: an API key and at least one wireable part.
    var canStart: Bool {
        aiActivity == nil && design.parts.contains { !(design.footprint(of: $0)?.pads.isEmpty ?? true) }
    }

    /// Completes the board: Claude finishes the circuit, then ground pours
    /// and routing follow. Everything lands as one undoable step.
    func start() {
        guard canStart, let client = aiClient() else { return }
        let model = AISettings.shared.designModel
        let designer = CircuitDesigner(client: client, model: model, library: library)
        let original = design
        tool = .select
        clearSelection()
        say(.user, "Start: complete the circuit and route the board.")
        aiActivity = AIActivity(title: "Step 1 of 3 · Completing the circuit…")
        aiActivity?.detail = "\(model.provider.assistant) is reading the board…"
        let progress: @Sendable (ClaudeStreamEvent) -> Void = { [weak self] event in
            Task { @MainActor in self?.aiActivity?.absorb(event) }
        }
        let routingProgress: @Sendable (String) -> Void = { [weak self] text in
            Task { @MainActor in self?.aiActivity?.detail = text }
        }

        let status = pipelineStatus
        let job = beginJob()
        startTask = Task { [weak self] in
            do {
                let outcome = try await StartPipeline.run(
                    original,
                    complete: { design in try await designer.complete(design, onEvent: progress) },
                    revise: Self.revise(with: designer, onEvent: progress),
                    status: status,
                    routingProgress: routingProgress
                )
                guard let self, isCurrent(job) else { return }
                aiActivity = nil
                guard let outcome else { return }
                let result = outcome.circuit, check = outcome.check
                let final = outcome.design
                guard design == original else {
                    reply(.problem, Self.boardChangedMessage(model.provider.assistant))
                    return
                }
                guard perform(DesignEdit(name: "Start (AI)") { $0 = final }.byAI) else { return }

                // What Start did, in the conversation: the summary and notes,
                // then the counts and cost underneath.
                let notes = result.notes + (outcome.tooLargeToRoute ? [Routing.tooLargeMessage] : [])
                let unrouted = freshAnalysis.unroutedCount
                let counts = [
                    "\(result.addedParts.count) part\(result.addedParts.count == 1 ? "" : "s") added",
                    "\(final.nets.count) nets",
                    unrouted == 0 ? "all routed" : "\(unrouted) to route",
                ].joined(separator: " · ")
                let cost = Self.formatCost(outcome.usage, model)
                reply(.claude, ([result.summary] + notes).joined(separator: "\n\n"), footnote: "\(counts)\n\(check.summary)\n\(model.displayName) · \(cost) · undo with ⌘Z", notice: result.summary)
                if let shorts = check.shortsMessage { say(.problem, shorts) }
                for problem in check.remaining.prefix(6) {
                    say(.problem, problem)
                }
            } catch let asked as CircuitQuestions {
                self?.ask(asked, job: job, from: original, model: model)
            } catch {
                self?.finish(job, failedWith: error)
            }
        }
    }

    /// Claude stopped before wiring with questions: they go with the board,
    /// in the conversation, and wiring again uses the answers.
    private func ask(_ asked: CircuitQuestions, job: Int, from original: Design, model: AIModel) {
        guard isCurrent(job) else { return }
        aiActivity = nil
        guard design == original else {
            reply(.problem, Self.boardChangedMessage(model.provider.assistant))
            return
        }
        let questions = asked.questions
        guard perform(DesignEdit(name: "Questions Before Wiring") { design in
            design.intent.decisions = design.intent.decisions.filter { earlier in !questions.contains { $0.id == earlier.id } } + questions
        }.byAI) else { return }
        let assistant = model.provider.assistant
        reply(
            .claude,
            asked.why.isEmpty ? "A few questions before I wire the board." : asked.why,
            footnote: "Answer below, then choose Wire & Route again. Nothing on the board changed.\n\(model.displayName) · \(Self.formatCost(asked.usage, model))",
            notice: "\(assistant) has \(questions.count == 1 ? "a question" : "questions") before wiring"
        )
        say(.questions, "Questions")
    }

    /// A job starting, moving on or ending. On iPhone and iPad it keeps
    /// running when the user leaves the app, and says when it's done.
    func aiActivityChanged(from old: AIActivity?) {
        // The bar says what it sent once the job is under way.
        if old == nil, aiActivity != nil { lastRequest = nil }
        #if os(iOS)
        switch (old, aiActivity) {
        case (nil, let now?):
            AIBackgroundRun.shared.begin(title: now.title) { [weak self] in self?.stoppedInBackground() }
        case (_?, let now?):
            // The step it's on ("Step 2 of 3 · Adding ground pours…"), not
            // the model's running thoughts, which change every moment.
            if now.title != old?.title { AIBackgroundRun.shared.progressed(now.title) }
        case (_?, nil):
            // What the job says comes just after it clears the activity.
            let run = AIBackgroundRun.shared.current
            Task { @MainActor [weak self] in AIBackgroundRun.shared.ended(self?.conversation.last, run: run) }
        case (nil, nil):
            break
        }
        #endif
    }

    /// iOS ended a job's time in the background before it finished.
    private func stoppedInBackground() {
        guard aiActivity != nil else { return }
        startTask?.cancel()
        startTask = nil
        jobCount += 1
        aiActivity = nil
        say(.problem, "iOS stopped \(AISettings.shared.assistantName) while Solderbird was in the background. Your request is back in the bar: send it again.")
        restoreRequest()
    }

    /// A request that didn't go through goes back where it was typed.
    func restoreRequest() {
        if requestDraft.isEmpty, let lastRequest { requestDraft = lastRequest }
        lastRequest = nil
    }

    func cancelStart() {
        if aiActivity != nil {
            say(.problem, "Stopped. The board is as it was.")
        }
        startTask?.cancel()
        startTask = nil
        jobCount += 1
        aiActivity = nil
    }

    /// Marks a new job as the running one. What it finds is applied, and the
    /// busy state cleared, only while `isCurrent` says it still is.
    func beginJob() -> Int {
        jobCount += 1
        return jobCount
    }

    /// Whether `job` is still the running one: not cancelled, and no newer
    /// job started since. A cancelled job can finish long after the next one
    /// began, and must leave that one's busy state alone.
    func isCurrent(_ job: Int) -> Bool {
        job == jobCount
    }

    /// Ends a job that threw: says why, unless it was cancelled.
    func finish(_ job: Int, failedWith error: any Error) {
        guard isCurrent(job) else { return }
        aiActivity = nil
        if !(error is CancellationError) {
            reply(.problem, error.localizedDescription)
            restoreRequest()
        }
    }

    /// Why a finished job's board wasn't applied: it was worked out from the
    /// board as it was, and would overwrite what the user did meanwhile.
    static func boardChangedMessage(_ assistant: String) -> String {
        "The board changed while \(assistant) was working, so what it did wasn't applied. Try again, from the board as it is now."
    }
}
