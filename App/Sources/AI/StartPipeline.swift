import Foundation
import PCBAI
import PCBCore
import PCBRules
import PCBRoute
#if os(iOS)
import UIKit
#endif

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
        // Wiring the circuit always finishes; the checking and fixing after
        // it stop at the spending limit.
        let followUps = AISettings.shared.limited(designer)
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
        wiredCheckpoint = nil
        let wired: @Sendable (Design, CircuitResult) -> Void = { [weak self] design, result in
            Task { @MainActor in
                guard let self, self.isCurrent(job) else { return }
                self.wiredCheckpoint = (original, design, result.summary)
            }
        }
        startTask = Task { [weak self] in
            do {
                let outcome = try await StartPipeline.run(
                    original,
                    complete: { design in try await designer.complete(design, onEvent: progress) },
                    revise: Self.revise(with: followUps, onEvent: progress),
                    review: Self.review(with: followUps, request: nil, onEvent: progress),
                    status: status,
                    routingProgress: routingProgress,
                    wired: wired
                )
                guard let self, isCurrent(job) else { return }
                wiredCheckpoint = nil
                aiActivity = nil
                guard let outcome else { return }
                let result = outcome.circuit, check = outcome.check
                var final = await Self.withoutLooseEnds(outcome.design, since: original)
                final.intent.ask(check.questions)
                guard isCurrent(job) else { return }
                guard design == original else {
                    reply(.problem, Self.boardChangedMessage(model.provider.assistant))
                    return
                }
                guard perform(DesignEdit(name: "Start (AI)") { [final] in $0 = final }.byAI) else { return }
                if check.reviewPassed { perform(.markEngineeringReviewed) }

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
                let log = "\(model.displayName): Start, circuit in \(result.turns) steps\(result.finished ? "" : " (ran out before finishing)"), \(Self.formatCost(outcome.usage, model)) in all\n" + check.log
                reply(.claude, ([result.summary.isEmpty ? "The circuit is wired." : result.summary] + notes).joined(separator: "\n\n"), footnote: "\(counts)\n\(check.summary)\n\(model.displayName) · \(cost) · undo with ⌘Z", notice: result.summary, log: log)
                if let shorts = check.shortsMessage { say(.problem, shorts) }
                for problem in check.remaining.prefix(6) {
                    say(.problem, problem)
                }
                for message in check.reviewMessages.prefix(8) {
                    say(.problem, message)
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
        // The phone doesn't lock while waiting: locked, the app is in the
        // background, where iOS can end the job.
        UIApplication.shared.isIdleTimerDisabled = aiActivity != nil
        switch (old, aiActivity) {
        case (nil, let now?):
            conversationAtJobStart = conversation.count
            noticeAtJobStart = notice?.id
            keepRunningInBackground(now.title)
        case (_?, let now?):
            // The step it's on ("Step 2 of 3 · Adding ground pours…"), not
            // the model's running thoughts, which change every moment.
            if now.title != old?.title { AIBackgroundRun.shared.progressed(now.title) }
        case (let was?, nil):
            // What the job says comes just after it clears the activity: a
            // reply it added, else the banner it showed (Route's result).
            // Never an older reply, which would tell of something else.
            let run = AIBackgroundRun.shared.current
            let routing = [Self.autorouteTitle, "Re-routing…", Self.wholeBoardTitle, Self.fourLayersTitle].contains(was.title)
            Task { @MainActor [weak self] in
                guard let self else { return }
                let said = conversation.count > conversationAtJobStart ? conversation.last : nil
                let shown = notice.flatMap { $0.id == noticeAtJobStart ? nil : $0.message }
                AIBackgroundRun.shared.ended(said, notice: shown, routing: routing, run: run)
            }
        case (nil, nil):
            break
        }
        #endif
    }

    #if os(iOS)
    /// iOS lets an app in the background use about half a processor at
    /// most, and ends its work when routing takes more. Away from the app,
    /// routing goes gently, under that; if iOS ends it anyway, the wiring
    /// is kept and routing carries on when the app is back on screen.
    func appIsActive(_ active: Bool) {
        isInBackground = !active
        RoutingPace.setGentle(!active)
        // Back on screen with the job paused: it carries on, and has time
        // in the background again if the user leaves once more.
        if active, let activity = aiActivity, AIBackgroundRun.shared.current == nil {
            keepRunningInBackground(activity.title)
        }
        guard active, routesWhenBack else { return }
        routesWhenBack = false
        if aiActivity == nil, !design.nets.isEmpty { autoroute() }
    }

    private func keepRunningInBackground(_ title: String) {
        AIBackgroundRun.shared.begin(title: title) { [weak self] in self?.stoppedInBackground() ?? .paused }
    }

    /// iOS ended a job's time in the background before it finished. While
    /// the AI is answering, nothing is lost: the app is frozen with the job
    /// as it is, and carries on when it's back on screen, a reply cut off
    /// on the way asked for again. Routing, which iOS won't let run on in
    /// the background, stops and starts again on return.
    private func stoppedInBackground() -> AIBackgroundRun.Expiry {
        guard let activity = aiActivity else { return .paused }
        guard activity.title == Self.autorouteTitle || wiredCheckpoint != nil else { return .paused }
        startTask?.cancel()
        startTask = nil
        jobCount += 1
        aiActivity = nil
        if activity.title == Self.autorouteTitle {
            say(.problem, "iOS stopped routing while Solderbird was in the background. It carries on when you open Solderbird.")
            routesWhenBack = true
            return .routesWhenBack
        }
        if keepWiring(because: "iOS stopped routing while Solderbird was in the background", next: "routing carries on when you open Solderbird") {
            routesWhenBack = true
            return .routesWhenBack
        }
        say(.problem, "iOS stopped \(AISettings.shared.assistantName) while Solderbird was in the background. Your request is back in the bar: send it again.")
        restoreRequest()
        return .lost
    }
    #endif

    /// Start was cut off after the AI wired the board: the wiring is kept,
    /// as its own undoable step, and only routing is left (Route). False if
    /// it hadn't got that far, or the board changed since.
    func keepWiring(because reason: String, next: String = "tap Route to finish the board") -> Bool {
        guard let checkpoint = wiredCheckpoint else { return false }
        wiredCheckpoint = nil
        guard design == checkpoint.from, perform(DesignEdit(name: "Wire (AI)") { $0 = checkpoint.wired }.byAI) else { return false }
        lastRequest = nil
        if !checkpoint.summary.isEmpty { say(.claude, checkpoint.summary) }
        reply(.problem, "\(reason). The circuit is wired and kept: \(next).")
        return true
    }

    /// A request that didn't go through goes back where it was typed.
    func restoreRequest() {
        if requestDraft.isEmpty, let lastRequest { requestDraft = lastRequest }
        lastRequest = nil
    }

    func cancelStart() {
        wiredCheckpoint = nil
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
            if keepWiring(because: error.localizedDescription) { return }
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
