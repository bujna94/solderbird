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
                // Replies not yet read, as on an app icon.
                .overlay(alignment: .topTrailing) {
                    let unread = editor.unreadReplies
                    if unread > 0 {
                        Text(unread > 9 ? "9+" : "\(unread)")
                            .font(.caption2.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, unread > 9 ? 4 : 0)
                            .frame(minWidth: 17, minHeight: 17)
                            .background(Capsule().fill(.red))
                            .offset(x: 7, y: -6)
                            .transition(.scale.combined(with: .opacity))
                            .accessibilityHidden(true)
                    }
                }
                .animation(.spring(duration: 0.3), value: editor.unreadReplies)
                .accessibilityLabel(editor.unreadReplies > 0 ? "Conversation, \(editor.unreadReplies) new" : "Conversation")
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
                DictationButton(dictation: editor.dictation)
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
        switch editor.dictation.state {
        case .preparing: return editor.dictation.downloading ? "Getting speech recognition ready…" : "Starting the microphone…"
        case .listening: return "Listening… tap stop when you’re done"
        default: break
        }
        if editor.aiActivity != nil { return "Add to the request…" }
        return isEmptyBoard ? "Describe your board…" : "Ask \(assistant) to change something…"
    }

    private func send() {
        guard canSend else { return }
        editor.dictation.cancel()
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

/// Dictation's one button: a microphone when off; a red stop button,
/// breathing, while it listens, so it's plain that it's on.
private struct DictationButton: View {
    let dictation: Dictation

    var body: some View {
        Button { dictation.toggle() } label: {
            ZStack {
                switch dictation.state {
                case .off:
                    Image(systemName: "mic")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                case .preparing, .finishing:
                    ProgressView()
                        .controlSize(.small)
                case .listening:
                    Circle()
                        .fill(.red)
                        .frame(width: 30, height: 30)
                        .phaseAnimator([1, 1.18]) { circle, scale in
                            circle.background(Circle().fill(.red.opacity(0.3)).scaleEffect(scale))
                        } animation: { _ in .easeInOut(duration: 0.8) }
                    Image(systemName: "stop.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: 32, height: 32)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.impact(weight: .medium), trigger: dictation.state == .listening)
        .accessibilityLabel(dictation.state == .listening ? "Stop dictating" : "Dictate")
    }
}
