import Foundation
import PCBAI
import PCBCore

extension EditorModel {
    /// Runs the double-check (`DoubleCheck.run`) on `design`, showing its
    /// progress in the activity line.
    func doubleCheck(
        _ design: Design,
        designer: CircuitDesigner,
        onEvent: @escaping @Sendable (ClaudeStreamEvent) -> Void,
        routingProgress: @escaping @Sendable (String) -> Void
    ) async throws -> (design: Design, check: DoubleCheck) {
        try await DoubleCheck.run(design, revise: Self.revise(with: designer, onEvent: onEvent), status: pipelineStatus, routingProgress: routingProgress)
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
