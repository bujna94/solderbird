import PCBCore
import SwiftUI

/// The questions Claude asked while planning, each with a recommended answer,
/// at the end of the conversation like questions in a terminal session.
/// Answers apply as they're picked; changing one offers to update the board.
struct ClaudeQuestions: View {
    let editor: EditorModel

    var body: some View {
        let decisions = editor.design.intent.decisions
        let planning = decisions.filter { $0.stage != .review }
        if !planning.isEmpty {
            VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                HStack {
                    Text("Questions")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !editor.answersChanged {
                        Label("Board matches", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .font(.caption)
                            .help("The board is built with these answers")
                    }
                }
                ForEach(planning) { decision in
                    DecisionCard(decision: decision) { option in
                        // Picking the recommended option answers the question
                        // too, so it folds away, but changes no hardware.
                        editor.perform(.choose(option, for: decision.id))
                    } answer: { text in
                        editor.perform(.answer(text, for: decision.id))
                    }
                    .questionCard()
                }
                Text(editor.answersChanged
                    ? "Changed answers apply when you update the board."
                    : planning.contains { $0.chosen == nil }
                        ? "The board is built with the recommended answers. Pick one to confirm it, another to change it, or write your own."
                        : "The board is built with these answers.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The engineering review's questions still to answer, at the end of the
/// conversation, each with a recommended answer. Picking one has the
/// assistant change the board to suit it; answered, a question goes (the
/// conversation keeps the answer, and the brief tells the review).
struct ReviewQuestions: View {
    let editor: EditorModel

    var body: some View {
        let review = editor.design.intent.decisions.filter { $0.stage == .review && $0.chosen == nil }
        if !review.isEmpty {
            VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                Text("Your Call")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(review) { decision in
                    DecisionCard(decision: decision) { option in
                        editor.answerReviewQuestion(decision.id, choosing: option)
                    } answer: { text in
                        editor.answerReviewQuestion(decision.id, ownAnswer: text)
                    }
                    .disabled(editor.aiActivity != nil)
                    .questionCard()
                }
                Text("The engineering review needs these answers. Pick one and \(AISettings.shared.assistantName) changes the board to suit it, or write your own.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private extension View {
    func questionCard() -> some View {
        padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: Theme.Radius.control))
    }
}

/// Applies changed answers: the board is planned again with them.
struct UpdateBoardButton: View {
    let editor: EditorModel

    var body: some View {
        Button {
            editor.planBoard(from: editor.design.intent.description)
        } label: {
            Label(editor.aiActivity == nil ? "Update Board with These Answers" : "Updating…", systemImage: "sparkles")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(editor.aiActivity != nil)
    }
}

private struct DecisionCard: View {
    let decision: Decision
    let choose: (Decision.Option.ID) -> Void
    let answer: (String) -> Void

    @State private var draft = ""
    @State private var isWriting = false
    /// An answered question shows only its answer until Change opens it.
    @State private var isReopened = false
    @FocusState private var fieldFocused: Bool

    private var ownSelected: Bool { decision.shownChoice == Decision.ownAnswer }

    var body: some View {
        if decision.chosen != nil && !isReopened && !isWriting {
            answered
        } else {
            options
        }
    }

    /// The question in one line with its answer, and a way back in.
    private var answered: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(decision.question)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.small) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Color.accentColor)
                Text(decision.answerText)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Change") { isReopened = true }
                    .linkButtonStyle()
                    .font(.callout)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Answered. Choose Change to pick another answer.")
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.small) {
            Text(decision.question)
                .font(.callout.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            ForEach(decision.options) { option in
                Button {
                    choose(option.id)
                    isReopened = false
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.small) {
                        Image(systemName: decision.shownChoice == option.id ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(decision.shownChoice == option.id ? Color.accentColor : .secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            if option.id == decision.recommended {
                                // The badge follows a short title; a long one keeps
                                // its line and the badge goes underneath.
                                ViewThatFits(in: .horizontal) {
                                    HStack(spacing: 6) {
                                        Text(option.title).fixedSize()
                                        RecommendedBadge()
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(option.title).fixedSize(horizontal: false, vertical: true)
                                        RecommendedBadge()
                                    }
                                }
                            } else {
                                Text(option.title).fixedSize(horizontal: false, vertical: true)
                            }
                            if !option.detail.isEmpty {
                                Text(option.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(decision.shownChoice == option.id ? .isSelected : [])
            }
            ownAnswerRow
        }
        .padding(.vertical, 4)
    }

    /// "Something else…": the user's own answer, written in a field.
    @ViewBuilder
    private var ownAnswerRow: some View {
        Button {
            if let text = decision.ownAnswer, !isWriting {
                choose(Decision.ownAnswer)
                draft = text
            } else {
                draft = decision.ownAnswer ?? ""
            }
            isWriting = true
            fieldFocused = true
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.small) {
                Image(systemName: ownSelected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(ownSelected ? Color.accentColor : .secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Something else…")
                    if let text = decision.ownAnswer, !isWriting {
                        Text(text)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(ownSelected ? .isSelected : [])
        if isWriting {
            TextField("Your answer", text: $draft, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...4)
                .focused($fieldFocused)
                .padding(.leading, 22)
                .returnToSubmit(commit)
                .onEscape {
                    isWriting = false
                }
                .onChange(of: fieldFocused) { _, focused in
                    if !focused { commit() }
                }
        }
    }

    private func commit() {
        guard isWriting else { return }
        isWriting = false
        isReopened = false
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            // Nothing written: back to what was picked before.
            if ownSelected { answer("") }
        } else if text != decision.ownAnswer || !ownSelected {
            answer(text)
        }
    }
}

private struct RecommendedBadge: View {
    var body: some View {
        Text("Recommended")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Color.accentColor.opacity(0.15), in: .capsule)
            .foregroundStyle(Color.accentColor)
            .fixedSize()
    }
}
