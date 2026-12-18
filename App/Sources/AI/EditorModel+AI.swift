import Foundation
import PCBAI
import PCBCore

/// Progress of a running AI step, shown in the UI.
struct AIActivity: Equatable {
    var title: String
    /// The latest sentence of Claude's reasoning summary.
    var detail = ""
    private var buffer = ""

    // Written out: with a private property, older compilers make the
    // memberwise initializer private too.
    init(title: String, detail: String = "") {
        self.title = title
        self.detail = detail
    }

    mutating func absorb(_ event: ClaudeStreamEvent) {
        switch event {
        case .thinking(let text):
            buffer += text
            // Show the last complete sentence, so the line doesn't flicker word by word.
            let sentences = buffer.split(whereSeparator: { ".!?\n".contains($0) })
            if sentences.count > 1, let last = sentences.dropLast().last {
                detail = last.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        case .toolCall(let name):
            detail = name.replacingOccurrences(of: "_", with: " ").capitalized
        case .text:
            if detail.isEmpty { detail = "Writing the plan…" }
        case .usage:
            break
        }
    }
}

extension Intent {
    /// Answers the user picked other than the recommended ones, by decision
    /// ID: an option ID, or their own answer in words.
    var answers: [String: String] {
        // Answers before wiring don't change the plan: wiring again uses
        // them. The review's are carried out as they're picked.
        Dictionary(decisions.filter { $0.stage == nil }.compactMap { decision in
            decision.chosen.flatMap { $0 == decision.recommended ? nil : $0 }.map { chosen in
                (decision.id, chosen == Decision.ownAnswer ? "none of the options; the user's own answer: \"\(decision.ownAnswer ?? "")\"" : chosen)
            }
        // Decisions come from the model; two with one ID mustn't crash.
        }, uniquingKeysWith: { first, _ in first })
    }
}

extension EditorModel {
    /// Plans the board from `description` with Claude and lays it out.
    func planBoard(from description: String, shown: String? = nil) {
        let text = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, aiActivity == nil, let client = aiClient() else { return }
        // The same description again: an update with the answers given.
        // Those asked before wiring are for wiring, and the review's for
        // the board as it is, not for the plan.
        let decisions = design.intent.description == text ? design.intent.decisions.filter { $0.stage == nil } : []
        let answers = design.intent.description == text ? design.intent.answers : [:]
        let boardSize = boardIsRectangle ? design.intent.boardSize : nil
        let model = AISettings.shared.designModel
        let planner = DesignPlanner(client: client, model: model, library: library)
        say(.user, decisions.isEmpty ? shown ?? text : "Update the board with these answers.")
        aiActivity = AIActivity(title: decisions.isEmpty ? "Planning your board…" : "Updating the plan…")
        let progress: @Sendable (ClaudeStreamEvent) -> Void = { [weak self] event in
            Task { @MainActor in self?.aiActivity?.absorb(event) }
        }

        let job = beginJob()
        startTask = Task { [weak self] in
            do {
                let (plan, usage) = try await planner.plan(description: text, decisions: decisions, boardSize: boardSize, onEvent: progress)
                guard let self, isCurrent(job) else { return }
                aiActivity = nil
                guard perform(plan.edit(library: library, description: text).byAI) else { return }
                plannedAnswers = answers
                showsDescribePanel = false
                clearSelection()
                zoomToFit()
                var message = usage.cost(for: model) == nil
                    ? "Planned with \(model.displayName) using \(Self.formatCost(usage, model))."
                    : "Planned with \(model.displayName) for about \(Self.formatCost(usage, model))."
                let planned = design.board.bounds
                if let boardSize, planned.width != boardSize.width || planned.height != boardSize.height {
                    message += " The parts don't fit on \(DimensionPicking.format(boardSize.width.millimeters)) × \(DimensionPicking.format(boardSize.height.millimeters)) mm, so the board is \(DimensionPicking.format(planned.width.millimeters)) × \(DimensionPicking.format(planned.height.millimeters)) mm" + (design.intent.decisions.contains { $0.id == "board-size" } ? "; see Questions." : ".")
                } else if boardSize != nil {
                    let size = "\(DimensionPicking.format(planned.width.millimeters)) × \(DimensionPicking.format(planned.height.millimeters)) mm"
                    let waiting = partsOffBoard.count
                    message += waiting == 0
                        ? " Kept your \(size) board."
                        : " Kept your \(size) board; \(waiting == 1 ? "1 part doesn't" : "\(waiting) parts don't") fit on it yet and \(waiting == 1 ? "waits" : "wait") beside it."
                }
                if !plan.missingParts.isEmpty {
                    message += " \(plan.missingParts.count) part\(plan.missingParts.count == 1 ? " isn't" : "s aren't") in the library yet and \(plan.missingParts.count == 1 ? "is" : "are") shown as a placeholder."
                }
                reply(.claude, plan.summary.isEmpty ? message : plan.summary, footnote: plan.summary.isEmpty ? nil : message, notice: message)
                if !design.intent.decisions.isEmpty {
                    say(.questions, "Questions")
                }
            } catch {
                self?.finish(job, failedWith: error)
            }
        }
    }

    /// Whether the user changed an answer since the board was planned.
    var answersChanged: Bool {
        design.intent.answers != plannedAnswers
    }

    /// What a run cost, or the tokens it used for a model whose prices
    /// aren't known.
    nonisolated static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    static func formatCost(_ usage: ClaudeUsage, _ model: AIModel) -> String {
        guard let dollars = usage.cost(for: model) else {
            let tokens = usage.totalTokens
            return tokens < 1_000 ? "\(tokens) tokens" : "\(Int((Double(tokens) / 1_000).rounded()))k tokens"
        }
        return dollars < 0.01 ? "less than 1¢" : String(format: "$%.2f", dollars)
    }
}

extension EditorModel {
    /// Changes the board as the user asks ("add a buzzer on GPIO 4", "move
    /// the buttons to the left edge"). Claude edits a copy; copper the change
    /// invalidates is rerouted, and everything lands as one undoable step.
    /// False when the request wasn't sent (busy, or no API key), so the
    /// field it was typed in keeps it. `shown` is how the request reads in
    /// the conversation, when that's shorter than what Claude is sent (a
    /// question from the bring-up check, say).
    @discardableResult
    /// More said while a request from the bar is being worked on ("make
    /// it 50 mm wide", "not USB-C, micro USB"): the job starts over with
    /// both, as one request. False when there's no such job.
    func amendRequest(_ addition: String) -> Bool {
        let addition = addition.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !addition.isEmpty, aiActivity != nil, let original = lastRequest else { return false }
        let plans = lastRequestPlans
        startTask?.cancel()
        startTask = nil
        jobCount += 1
        aiActivity = nil
        let combined = original + "\n\n" + addition
        if plans {
            planBoard(from: combined, shown: addition)
        } else {
            _ = askClaude(combined, shown: addition)
        }
        guard aiActivity != nil else { return false }
        aiActivity?.title = plans ? "Planning again, with what you added…" : "Starting again, with what you added…"
        lastRequest = combined
        lastRequestPlans = plans
        return true
    }

    /// Whether the user asked for the board to be checked ("check it",
    /// "anything wrong?", "ready to order?"), which runs the checks and the
    /// engineering review even when nothing needs changing.
    nonisolated static func asksForReview(_ request: String) -> Bool {
        let text = request.lowercased()
        let phrases = ["check", "review", "verify", "inspect", "audit", "look over", "go over", "mistake", "anything wrong",
                       "something wrong", "is it ok", "is it okay", "is it right", "is it correct", "will it work", "ready to order",
                       "ok to order", "okay to order", "safe to order", "problems", "issues", "errors", "datasheet"]
        return phrases.contains { text.contains($0) }
    }

    /// Hands a problem the checks found to the assistant to put right,
    /// shown in the conversation as the user's request.
    /// Answers one of the engineering review's questions, and has the
    /// assistant change the board to suit the answer when it doesn't yet.
    func answerReviewQuestion(_ id: Decision.ID, choosing option: Decision.Option.ID? = nil, ownAnswer: String? = nil) {
        guard aiActivity == nil, let decision = design.intent.decisions.first(where: { $0.id == id }) else { return }
        let request: String
        let shown: String
        if let ownAnswer {
            guard perform(.answer(ownAnswer, for: id)), !ownAnswer.isEmpty else { return }
            request = "The engineering review asked: \(decision.question)\nThe user's answer: \(ownAnswer)\nChange the board to suit that answer; if it suits it already, change nothing and say so."
            shown = "Your call: \(ownAnswer)"
        } else if let option, let picked = decision.options.first(where: { $0.id == option }) {
            guard perform(.choose(option, for: id)) else { return }
            guard let change = picked.change, !change.isEmpty else {
                say(.user, "Your call: \(picked.title)")
                say(.claude, "The board suits that as it is, so nothing changed.")
                return
            }
            request = "The engineering review asked: \(decision.question)\nThe user's answer: \(picked.title)\(picked.detail.isEmpty ? "" : " (\(picked.detail))")\n\(change)"
            shown = "Your call: \(picked.title)"
        } else {
            return
        }
        askClaude(request, shown: shown, remember: false)
    }

    @discardableResult
    func fixWithAssistant(_ problem: String) -> Bool {
        askClaude(
            "Fix this problem the board's checks found: \(problem)\nChange only what that takes and keep the rest of the board as it is; route again whatever the change disconnects.",
            shown: "Fix: \(problem)",
            remember: false
        )
    }

    /// `remember` keeps the request with the board, for later requests and
    /// reviews to respect; not for the app's own (a listed problem's Fix).
    func askClaude(_ request: String, shown: String? = nil, remember: Bool = true) -> Bool {
        let text = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, aiActivity == nil, let client = aiClient() else { return false }
        let model = AISettings.shared.designModel
        let designer = CircuitDesigner(client: client, model: model, library: library)
        // What follows the change itself stops at the spending limit.
        let followUps = AISettings.shared.limited(designer)
        // "Check it", in the user's own words; not the app's wording of a
        // listed problem's Fix or a bring-up question, which says "checks".
        let wantsCheck = remember && Self.asksForReview(text)
        let original = design
        // The engineering review reads the circuit: it follows a change to
        // it, or a request for a check. A part moved leaves it for the
        // review before export or order.
        var reviewIf: (@Sendable (Design) -> Bool)?
        if !wantsCheck {
            reviewIf = { checked in checked.circuitDiffers(from: original) }
        }
        tool = .select
        clearSelection()
        say(.user, shown ?? text)
        aiActivity = AIActivity(title: "Changing the board…")
        aiActivity?.detail = shown ?? text
        let progress: @Sendable (ClaudeStreamEvent) -> Void = { [weak self] event in
            Task { @MainActor in self?.aiActivity?.absorb(event) }
        }
        let routingProgress: @Sendable (String) -> Void = { [weak self] text in
            Task { @MainActor in self?.aiActivity?.detail = text }
        }

        let job = beginJob()
        let backgroundBefore = secondsInBackground
        let reviewOnly = reviewIf
        startTask = Task { [weak self] in
            do {
                let clock = ContinuousClock()
                let started = clock.now
                var log: [String] = []
                // What the checks list, so "fix it" says what.
                let listed = await Task.detached { DesignReview.findings(in: original) }.value
                let (result, usage) = try await designer.revise(original, request: text, checks: listed, onEvent: progress)
                guard let self, isCurrent(job) else { return }
                log.append("AI: \(DoubleCheck.duration(Self.seconds(clock.now - started))), \(result.turns) steps\(result.finished ? "" : " (ran out before finishing)"), \(usage.tokensForLog), \(Self.formatCost(usage, model))")
                // Copper in a moved part's way goes with its own nets' copper.
                let revised = result.design
                var (changed, rerouted) = await Task.detached { () -> (Design, Bool) in
                    // Left as it was, the board's crowded tracks are seen to below.
                    guard revised != original else { return (original, false) }
                    var cleared = revised
                    let rerouted = cleared.clearCopper(changedSince: original)
                    return (cleared, rerouted)
                }.value
                guard isCurrent(job) else { return }
                if rerouted && !changed.nets.isEmpty {
                    aiActivity = AIActivity(title: "Routing the changes…")
                    let routed = clock.now
                    let routing = await Routing.route(changed, progress: routingProgress)
                    guard isCurrent(job) else { return }
                    guard !routing.cancelled else { aiActivity = nil; return }
                    changed = routing.design
                    log.append("Routing the changes: \(DoubleCheck.duration(Self.seconds(clock.now - routed)))")
                }
                // Nothing changed, yet tracks crowd another net (the user
                // asked to fix that, say): the router's to fix, in seconds,
                // with nothing else to check again.
                var reroutedOnly = false
                if changed == original, await Task.detached(operation: { !original.copperConflicts.isEmpty }).value {
                    aiActivity = AIActivity(title: RepairPill.busyTitle)
                    let routed = clock.now
                    let crowded = await Routing.rerouteCrowded(original, progress: routingProgress)
                    guard isCurrent(job) else { return }
                    guard !crowded.cancelled else { aiActivity = nil; return }
                    if let design = crowded.design {
                        changed = design
                        reroutedOnly = true
                        log.append("Crowded tracks rerouted: \(DoubleCheck.duration(Self.seconds(clock.now - routed))), \(crowded.left) left")
                    }
                }
                // A change gets checked, and so does the board when the user
                // asks for a check; a question answered leaves it as it was.
                var check = DoubleCheck()
                let checking = (changed != original && !reroutedOnly) || wantsCheck
                if checking {
                    let checked = clock.now
                    (changed, check) = try await doubleCheck(changed, designer: followUps, request: text, reviewIf: reviewOnly, onEvent: progress, routingProgress: routingProgress)
                    log.append("Double-check: \(DoubleCheck.duration(Self.seconds(clock.now - checked))), \(Self.formatCost(check.usage, model))")
                    log.append(check.log)
                }
                log.insert("\(model.displayName): \(DoubleCheck.duration(Self.seconds(clock.now - started))) in all, \(DoubleCheck.duration(secondsInBackground - backgroundBefore)) of it in the background", at: 0)
                guard isCurrent(job) else { return }
                var final = await Self.withoutLooseEnds(changed, since: original)
                guard isCurrent(job) else { return }
                let boardChanged = final != original
                // In the user's words, as shown, without what the app wrapped around them.
                if boardChanged && remember && !reroutedOnly { final.intent.remember(shown ?? text) }
                final.intent.ask(check.questions)
                aiActivity = nil
                if final != original {
                    guard design == original else {
                        reply(.problem, Self.boardChangedMessage(model.provider.assistant))
                        return
                    }
                    guard perform(DesignEdit(name: "Change from \(model.provider.assistant)") { [final] in $0 = final }.byAI) else { return }
                }
                if check.reviewPassed { perform(.markEngineeringReviewed) }
                var message = result.summary.isEmpty ? (boardChanged ? "Done." : "Nothing changed.") : result.summary
                let cost = Self.formatCost(usage + check.usage, model)
                let text = ([message] + result.notes).joined(separator: "\n\n")
                // The notice keeps only the first note.
                if let note = result.notes.first { message += " " + note }
                let checked = checking ? "\(check.summary)\n" : ""
                reply(.claude, text, footnote: "\(checked)\(model.displayName) · \(cost)", notice: message + " (\(cost))", log: log.joined(separator: "\n"))
                if let shorts = check.shortsMessage { say(.problem, shorts) }
                for problem in check.remaining.prefix(6) {
                    say(.problem, problem)
                }
                for message in check.reviewMessages.prefix(8) {
                    say(.problem, message)
                }
            } catch {
                self?.finish(job, failedWith: error)
            }
        }
        return true
    }
}
