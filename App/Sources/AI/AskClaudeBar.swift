import PCBCore
import SwiftUI

/// "Ask Claude to change something…": a follow-up request for the board as
/// it is, such as "add a buzzer on GPIO 4" or "put the buttons on the left
/// edge". On an empty board it's where the board is described instead, and
/// Claude plans it.
struct AskClaudeBar: View {
    enum Style {
        /// Floating over the board.
        case floating
        /// In the sidebar, under the questions.
        case inline
    }

    @Bindable var editor: EditorModel
    var style = Style.floating
    /// The Talk button, beside Send; on iPhone, where the toolbar has no
    /// room for it.
    var showsTalk = false
    /// Opens the whole conversation; on iPhone, where it's in a sheet.
    var onShowConversation: (() -> Void)?
    @FocusState private var isEditing: Bool

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.small) {
            if let onShowConversation {
                Button(action: onShowConversation) {
                    Image(systemName: "bubble.left.and.text.bubble.right")
                        .font(.title3)
                        .frame(width: 28, height: 28)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
                .accessibilityLabel("Conversation")
            } else {
                Image(systemName: "sparkles")
                    .foregroundStyle(.tint)
            }
            // In a form the title would become a label beside the field.
            TextField("Ask \(assistant)", text: $editor.requestDraft, prompt: Text(prompt), axis: .vertical)
                .labelsHidden()
                .textFieldStyle(.plain)
                .lineLimit(1...5)
                .focused($isEditing)
                .returnToSubmit(send)
                .onEscape { isEditing = false }
            if showsTalk {
                let listening = editor.voice.isDictating
                Button { editor.voice.toggleDictation() } label: {
                    Image(systemName: listening ? "mic.fill" : "mic")
                        .font(.title3)
                        .frame(width: 28, height: 28)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(listening ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .accessibilityLabel(listening ? "Stop dictating" : "Dictate")
            }
            Button(action: send) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.title2)
            }
            .buttonStyle(.plain)
            .foregroundStyle(canSend ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
            .disabled(!canSend)
            .help("Send to \(assistant) (Return; Shift-Return starts a new line)")
            .accessibilityLabel("Send")
        }
        .padding(.leading, style == .floating ? 14 : 10)
        .padding(.trailing, style == .floating ? 8 : 6)
        .padding(.vertical, 7)
        .background {
            if style == .floating {
                Color.clear.glassEffect(.regular.interactive(), in: .rect(cornerRadius: 20))
            } else {
                RoundedRectangle(cornerRadius: Theme.Radius.control)
                    .fill(.background)
                    .stroke(isEditing ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator))
            }
        }
        .help("\(assistant) changes the board you have and keeps the rest. Undo with ⌘Z.")
    }

    private var assistant: String { AISettings.shared.assistantName }

    private var isEmptyBoard: Bool { editor.design.parts.isEmpty }

    private var canSend: Bool {
        !editor.requestDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (editor.aiActivity == nil || editor.lastRequest != nil)
    }

    /// While Claude works, what's sent is added to what it's doing.
    private var prompt: String {
        if editor.aiActivity != nil { return "Add to the request…" }
        return isEmptyBoard ? "Describe your board…" : "Ask \(assistant) to change something…"
    }

    private func send() {
        guard canSend else { return }
        if editor.voice.isDictating { editor.voice.stop() }
        let request = editor.requestDraft
        // Sent while Claude works: it starts over with this added.
        if editor.aiActivity != nil {
            guard editor.amendRequest(request) else { return }
            editor.requestDraft = ""
            isEditing = false
            return
        }
        // Not sent (no API key yet, say): what was typed stays.
        if isEmptyBoard {
            editor.planBoard(from: editor.requestDraft)
            guard editor.aiActivity != nil else { return }
        } else {
            guard editor.askClaude(editor.requestDraft) else { return }
        }
        editor.lastRequest = request
        editor.lastRequestPlans = isEmptyBoard
        editor.requestDraft = ""
        isEditing = false
    }
}

/// Shown while parts wait beside the board: place them, or make the board
/// big enough.
struct OffBoardBanner: View {
    let editor: EditorModel

    var body: some View {
        let waiting = editor.partsOffBoard
        if !waiting.isEmpty && editor.aiActivity == nil && !editor.showsDescribePanel {
            HStack(spacing: Theme.Spacing.regular) {
                if let work = editor.placementWork {
                    ProgressView()
                        .controlSize(.small)
                    Group {
                        switch work {
                        case .placing:
                            Text("Finding room on the board…")
                        case .growing(let width, let height):
                            Text("Growing the board… trying \(DimensionPicking.format(width)) × \(DimensionPicking.format(height)) mm")
                                .monospacedDigit()
                        }
                    }
                    .font(.callout.weight(.medium))
                    .contentTransition(.numericText())
                } else {
                    Label {
                        Text(editor.placementResult ?? (waiting.count == 1 ? "1 part doesn't fit on the board" : "\(waiting.count) parts don't fit on the board"))
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    .font(.callout.weight(.medium))
                    // Tried and failed: growing the board is what's left.
                    if editor.placementResult == nil {
                        Button("Auto Place") { editor.autoPlace(waiting) }
                            .help("Find room for them on the board, using the back too if it already has parts there (⌥⌘P)")
                    }
                    if editor.placementResult == nil {
                        growButton
                    } else {
                        growButton.buttonStyle(.borderedProminent)
                    }
                }
            }
            .animation(.default, value: editor.placementWork)
            .controlSize(.small)
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .padding(.vertical, 7)
            .glassEffect(.regular, in: .capsule)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private var growButton: some View {
        Button("Grow Board") { editor.growBoardToFit() }
            .disabled(!editor.boardIsRectangle)
            .help(editor.boardIsRectangle ? "Make the board just big enough for them" : "An imported outline keeps its shape")
    }
}
