import SwiftUI

/// Ways the board's files leave the app for a board house.
enum ReleaseAction {
    case export, order
}

/// Before files leave the app for a board house.
extension EditorModel {
    /// Whether the board may leave the app now. Shorts and broken board
    /// rules stop it: a board house makes the board exactly as sent. A board
    /// the AI changed waits for the safety review, then goes on.
    func mayRelease(_ action: ReleaseAction) async -> Bool {
        if action == .order && design.parts.isEmpty {
            _ = await Dialogs.ask(Dialog(
                title: "There's nothing to order yet",
                message: "Add parts to the board, or describe it to the AI.",
                cancels: false
            ))
            return false
        }
        let errors = freshAnalysis.problems.filter { $0.severity == .error }
        if !errors.isEmpty {
            let verb = action == .order ? "ordered" : "exported"
            let shorts = freshAnalysis.drc.violations.count { $0.kind == .short }
            var lines = errors.prefix(4).map { "• \($0.message)" }
            if errors.count > 4 { lines.append("• and \(errors.count - 4) more") }
            let answer = await Dialogs.ask(Dialog(
                title: shorts > 0
                    ? "The board can't be \(verb) with \(shorts == 1 ? "a short" : "\(shorts) shorts")"
                    : "The board can't be \(verb) yet",
                message: "A board house makes the board exactly as it is, so these would be built in:\n\n\(lines.joined(separator: "\n"))\n\nMove the parts involved apart (they're outlined in red), or reroute the tracks.",
                buttons: ["Show Problems"],
                style: .critical
            ))
            if answer?.button == 0 { showsProblemList = true }
            return false
        }
        if !design.intent.engineeringReviewed, await engineeringReviewFirst(action) { return false }
        if design.needsReview {
            pendingRelease = action
            showsSafetyReview = true
            return false
        }
        return true
    }

    /// The user went through the safety review: record it, and go on with
    /// what was waiting for it.
    func finishSafetyReview() {
        perform(.markReviewed)
        showsSafetyReview = false
        guard let action = pendingRelease else { return }
        pendingRelease = nil
        // Once the sheet has gone, so the next panel or alert isn't stacked on it.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            switch action {
            case .export: exportManufacturingFiles()
            case .order: orderFromPCBWay()
            }
        }
    }

    func cancelSafetyReview() {
        showsSafetyReview = false
        pendingRelease = nil
    }

    /// What's still wrong with the board, as a few lines for an alert, or
    /// nil when nothing is.
    var releaseProblems: String? {
        let analysis = freshAnalysis
        let blocking = analysis.problems.filter { $0.severity != .todo }
        guard !blocking.isEmpty || analysis.unroutedCount > 0 else { return nil }
        var lines = blocking.prefix(4).map { "• \($0.message)" }
        if blocking.count > 4 { lines.append("• and \(blocking.count - 4) more") }
        if analysis.unroutedCount > 0 {
            lines.append("• \(analysis.unroutedCount) connection\(analysis.unroutedCount == 1 ? " isn't" : "s aren't") routed")
        }
        return lines.joined(separator: "\n")
    }

    /// Asks before going on with a board that still has problems. Returns
    /// the answer to go ahead (with the option picked, if `choice` is
    /// given), or nil; Show Problems opens the list instead. A clean board
    /// is asked about only when `askWhenClean` or there's a choice to make.
    func confirmRelease(title: String, goAhead: String, details: String, askWhenClean: Bool = true, choice: Dialog.Choice? = nil) async -> DialogAnswer? {
        guard let problems = releaseProblems else {
            guard askWhenClean || choice != nil else { return DialogAnswer(button: 0) }
            return await Dialogs.ask(Dialog(title: title, message: details, buttons: [goAhead], choice: choice))
        }
        let answer = await Dialogs.ask(Dialog(
            title: title,
            message: "The board still has problems, and the board house makes it exactly as it is:\n\n\(problems)\n\n\(details)",
            buttons: ["Show Problems", goAhead + " Anyway"],
            style: .warning,
            choice: choice
        ))
        switch answer?.button {
        case 0:
            showsProblemList = true
            return nil
        case 1:
            return DialogAnswer(button: 0, option: answer?.option)
        default:
            return nil
        }
    }
}
