import Foundation
import PCBAI
import PCBCore

extension EditorModel {
    /// Runs the double-check (`DoubleCheck.run`) on `design`, showing its
    /// progress in the activity line. With `reviewIf`, the engineering
    /// review runs only when it says so of the checked board.
    func doubleCheck(
        _ design: Design,
        designer: CircuitDesigner,
        request: String?,
        reviewIf: (@Sendable (Design) -> Bool)? = nil,
        onEvent: @escaping @Sendable (ClaudeStreamEvent) -> Void,
        routingProgress: @escaping @Sendable (String) -> Void
    ) async throws -> (design: Design, check: DoubleCheck) {
        try await DoubleCheck.run(design, revise: Self.revise(with: designer, onEvent: onEvent), review: Self.review(with: designer, request: request, onEvent: onEvent), reviewIf: reviewIf, status: pipelineStatus, routingProgress: routingProgress)
    }

    /// `design` without the loose track ends a job left since `original`:
    /// rerouting around a short or a part moved by a fix can leave pieces
    /// that lead nowhere, which the checks don't count.
    nonisolated static func withoutLooseEnds(_ design: Design, since original: Design) async -> Design {
        await Task.detached {
            var tidy = design
            tidy.removeDeadCopper(leftSince: original)
            return tidy
        }.value
    }

    /// The engineering review after the checks: the datasheets of chips the
    /// library doesn't know yet are read first, once each.
    nonisolated static func review(with designer: CircuitDesigner, request: String?, onEvent: @escaping @Sendable (ClaudeStreamEvent) -> Void) -> DoubleCheck.Review {
        { design, checks, status in
            let reader = DatasheetReader(client: designer.client, model: designer.model, library: designer.library)
            let read = try await reader.read(design) { status(PipelineStatus($0)) }
            if !read.read.isEmpty || !read.problems.isEmpty {
                status(PipelineStatus("Engineering review…", detail: "Checking the board against the datasheets"))
            }
            let reviewer = EngineeringReview(client: designer.client, model: designer.model, library: designer.library)
            let (result, usage) = try await reviewer.review(design, request: request, checks: checks, onEvent: onEvent)
            return DoubleCheck.ReviewPass(result: result, usage: read.usage + usage, datasheetsRead: read.read, datasheetProblems: read.problems)
        }
    }

    /// How the pipelines ask `designer` for a change.
    nonisolated static func revise(with designer: CircuitDesigner, onEvent: @escaping @Sendable (ClaudeStreamEvent) -> Void) -> DoubleCheck.Revise {
        { design, request in
            let (result, usage) = try await designer.revise(design, request: request, onEvent: onEvent)
            return (result.design, usage)
        }
    }

    /// Shows a pipeline's steps in the activity line, while there is one: a
    /// step that arrives after the work ended is dropped.
    var pipelineStatus: @Sendable (PipelineStatus) -> Void {
        { [weak self] status in
            Task { @MainActor in
                guard let self, self.aiActivity != nil else { return }
                if self.aiActivity?.title != status.title { self.aiActivity = AIActivity(title: status.title) }
                if let detail = status.detail { self.aiActivity?.detail = detail }
            }
        }
    }
}
