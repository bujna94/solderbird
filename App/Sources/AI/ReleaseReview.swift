import Foundation
import PCBAI
import PCBCore

/// One last engineering review before the board's files leave the app: a
/// board house makes exactly what it's sent, so what changed since the AI
/// last reviewed the board is reviewed now.
extension EditorModel {
    /// Offers the review when the board hasn't had one as it is. Returns
    /// true when the export or order waits (for the review, or because the
    /// user cancelled); false to go on without it.
    func engineeringReviewFirst(_ action: ReleaseAction) async -> Bool {
        if skipsEngineeringReviewOnce {
            skipsEngineeringReviewOnce = false
            return false
        }
        guard !design.parts.isEmpty, !design.nets.isEmpty, AISettings.shared.client() != nil else { return false }
        let verb = action == .order ? "ordered" : "exported"
        let answer = await Dialogs.ask(Dialog(
            title: "Review the board before it's \(verb)?",
            message: "The board has changed since \(AISettings.shared.assistantName) last reviewed it. The review checks every chip's pins against its datasheet, the support parts and their values, the power, and what you asked for, and fixes what it can. It takes a few minutes; the board house makes exactly what it's sent.",
            buttons: ["Review", "Skip Review"]
        ))
        switch answer?.button {
        case 0:
            reviewBeforeRelease(action)
            return true
        case 1:
            return false
        default:
            return true
        }
    }

    /// Runs the checks and the engineering review, applies what it fixes,
    /// says what it found in the conversation, then goes on with the export
    /// or order when nothing is left, or asks.
    func reviewBeforeRelease(_ action: ReleaseAction) {
        guard aiActivity == nil, let client = aiClient() else { return }
        let model = AISettings.shared.designModel
        let designer = CircuitDesigner(client: client, model: model, library: library)
        let original = design
        tool = .select
        clearSelection()
        aiActivity = AIActivity(title: "Reviewing before \(action == .order ? "ordering" : "exporting")…")
        let progress: @Sendable (ClaudeStreamEvent) -> Void = { [weak self] event in
            Task { @MainActor in self?.aiActivity?.absorb(event) }
        }
        let routingProgress: @Sendable (String) -> Void = { [weak self] text in
            Task { @MainActor in self?.aiActivity?.detail = text }
        }
        let job = beginJob()
        let backgroundBefore = secondsInBackground
        startTask = Task { [weak self] in
            do {
                let clock = ContinuousClock(), started = clock.now
                guard let self else { return }
                let (checked, check) = try await doubleCheck(
                    original, designer: designer,
                    request: nil,
                    onEvent: progress, routingProgress: routingProgress
                )
                var final = await Self.withoutLooseEnds(checked, since: original)
                final.intent.ask(check.questions)
                guard isCurrent(job) else { return }
                aiActivity = nil
                if final != original {
                    guard design == original else {
                        reply(.problem, Self.boardChangedMessage(model.provider.assistant))
                        return
                    }
                    guard perform(DesignEdit(name: "Review Before \(action == .order ? "Ordering" : "Export")") { [final] in $0 = final }.byAI) else { return }
                }
                if check.reviewPassed { perform(.markEngineeringReviewed) }
                let cost = Self.formatCost(check.usage, model)
                let log = "\(model.displayName): review before \(action == .order ? "ordering" : "export"), \(DoubleCheck.duration(Self.seconds(clock.now - started))) in all, \(DoubleCheck.duration(secondsInBackground - backgroundBefore)) of it in the background\n" + check.log
                let said = check.reviewPassed && check.remaining.isEmpty && check.shorts == 0
                    ? "Reviewed the board before \(action == .order ? "ordering" : "exporting") it."
                    : "Reviewed the board before \(action == .order ? "ordering" : "exporting") it. What's left is listed below."
                reply(.claude, said, footnote: "\(check.summary)\n\(model.displayName) · \(cost)", log: log)
                if let shorts = check.shortsMessage { say(.problem, shorts) }
                for problem in check.remaining.prefix(6) { say(.problem, problem) }
                for message in check.reviewMessages.prefix(8) { say(.problem, message) }
                await goOn(after: check, action)
            } catch {
                self?.finish(job, failedWith: error)
            }
        }
    }

    /// After the review: straight on when it left nothing, otherwise the
    /// user sees what's left and chooses.
    private func goOn(after check: DoubleCheck, _ action: ReleaseAction) async {
        let left = check.remaining + check.reviewLeft.map(\.text) + check.decisions.map { "Your call: \($0.asQuestion?.question ?? $0.text)" }
        if !left.isEmpty || check.shorts > 0 || check.reviewStoppedEarly != nil {
            var lines = left.prefix(5).map { "• \($0)" }
            if left.count > 5 { lines.append("• and \(left.count - 5) more") }
            if let stopped = check.reviewStoppedEarly { lines.append("• The review couldn't finish: \(stopped)") }
            let answer = await Dialogs.ask(Dialog(
                title: "The review left \(left.count == 1 ? "something" : "some things") to look at",
                message: lines.joined(separator: "\n") + "\n\nThey're in the conversation too.",
                buttons: ["Show Conversation", action == .order ? "Order Anyway" : "Export Anyway"],
                style: .warning
            ))
            switch answer?.button {
            case 0:
                opensConversation = true
                return
            case 1:
                break
            default:
                return
            }
        }
        // Past the review now, even when the user went on anyway.
        skipsEngineeringReviewOnce = true
        switch action {
        case .export: exportManufacturingFiles()
        case .order: orderFromPCBWay()
        }
    }
}
