import PCBCore
import SwiftUI

typealias ChatEntry = ConversationEntry

extension EditorModel {
    func say(_ role: ChatEntry.Role, _ text: String, footnote: String? = nil, log: String? = nil) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        conversation.append(ChatEntry(role: role, text: text, footnote: footnote, log: log))
        conversationChanged()
    }

    /// Empties the conversation, for good: without the save it would be
    /// back the next time the design is opened.
    func clearConversation() {
        conversation = []
        conversationChanged()
    }

    /// Undo doesn't cover the conversation, so nothing else tells the
    /// document it has something new to save.
    private func conversationChanged() {
        #if os(macOS)
        if let undoManager, let document = NSDocumentController.shared.documents.first(where: { $0.undoManager === undoManager }) {
            document.updateChangeCount(.changeDone)
        }
        #else
        // The document saves when its undo manager records a change; one
        // that's taken straight back off still counts as one.
        if let undoManager {
            let marker = NSObject()
            undoManager.registerUndo(withTarget: marker) { _ in }
            undoManager.removeAllActions(withTarget: marker)
        }
        #endif
    }

    /// A reply for the user: in the conversation, and over the board only
    /// while the conversation is hidden.
    func reply(_ role: ChatEntry.Role, _ text: String, footnote: String? = nil, notice: String? = nil, log: String? = nil) {
        say(role, text, footnote: footnote, log: log)
        guard !showsConversation else { return }
        if repliesAsBadge { unreadReplies += 1 } else { show(notice ?? text) }
    }
}

/// The conversation at the top of the sidebar, like Claude in a terminal:
/// everything asked and answered, then the open questions, scrolling, with
/// the field for the next request always at the foot.
struct ClaudeConversationPanel: View {
    let editor: EditorModel
    /// Off under a tab that already says who this is.
    var showsTitle = true
    /// The bar's dictation button, on a phone.
    var showsTalk = false

    private var hasHistory: Bool {
        !editor.conversation.isEmpty || editor.aiActivity != nil || !editor.design.intent.decisions.isEmpty
    }

    var body: some View {
        content
            .padding(Theme.Spacing.regular)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.small) {
            HStack {
                if showsTitle {
                    Label {
                        Text(AISettings.shared.assistantName)
                    } icon: {
                        Image(systemName: "sparkles").foregroundStyle(.tint)
                    }
                    .font(.headline)
                }
                Spacer()
                if !editor.conversation.isEmpty {
                    Button("Clear") { editor.clearConversation() }
                        .linkButtonStyle()
                        .font(.callout)
                        .disabled(editor.aiActivity != nil)
                        .help("Clear the conversation; the board and its questions stay as they are")
                }
            }
            if hasHistory {
                history
            } else {
                Text("Ask \(AISettings.shared.assistantName) to change something, or press Start to complete the circuit.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .multilineTextAlignment(.center)
            }
            if editor.answersChanged && !editor.design.intent.decisions.isEmpty {
                UpdateBoardButton(editor: editor)
            }
            AskClaudeBar(editor: editor, style: .inline, showsTalk: showsTalk)
        }
    }

    private var history: some View {
        ScrollViewReader { proxy in
            ScrollView {
                entries
            }
            .scrollIndicators(.automatic)
            #if os(iOS)
            // Reading wants the room the keyboard takes: a tap puts it
            // away, and scrolling down pulls it away under the finger, as in
            // Messages, rather than snapping it shut and the text with it.
            .scrollDismissesKeyboard(.interactively)
            // The keyboard coming and going keeps the latest lines in view,
            // just above the field, instead of uncovering the top.
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .simultaneousGesture(TapGesture().onEnded {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            })
            #endif
            .frame(maxHeight: .infinity)
            .onChange(of: editor.conversation.count, initial: true) {
                scrollToLatest(proxy)
            }
            .onChange(of: editor.aiActivity == nil) {
                scrollToLatest(proxy)
            }
            #if os(iOS)
            // The keyboard coming up (and the sheet growing for it) leaves
            // the newest lines under the field: back to the end, to see what
            // the reply is to.
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("end", anchor: .bottom) }
            }
            #endif
        }
    }

    /// To the start of the latest reply, so a long one is read from its
    /// first line and the questions after a plan follow it; to the end while
    /// Claude is working.
    private func scrollToLatest(_ proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.2)) {
            if editor.aiActivity == nil, let latest = editor.conversation.last {
                proxy.scrollTo(latest.id, anchor: .top)
            } else {
                proxy.scrollTo("end", anchor: .bottom)
            }
        }
    }

    private var latestQuestions: UUID? {
        editor.conversation.last { $0.role == .questions }?.id
    }

    private var questions: some View {
        ClaudeQuestions(editor: editor)
            .padding(.vertical, editor.conversation.count > 1 ? Theme.Spacing.tight : 0)
    }

    private var entries: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.small) {
            ForEach(editor.conversation) { entry in
                if entry.role == .questions {
                    // The questions where they were last asked.
                    if entry.id == latestQuestions {
                        questions
                    }
                } else if let offer = editor.fourLayerOffer, offer.entry == entry.id, offer.base == editor.design {
                    ChatBubble(entry: entry) {
                        Button("Use 4 Layers") { editor.useFourLayers() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("Make the board four copper layers, routed with nothing left over")
                            .padding(.top, 4)
                    }
                } else {
                    ChatBubble(entry: entry)
                }
            }
            ReviewQuestions(editor: editor)
                .padding(.vertical, Theme.Spacing.tight)
            if let activity = editor.aiActivity {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.small) {
                    // On the first line of the text, centred on it.
                    Text(verbatim: "A").font(.callout).hidden()
                        .overlay { ProgressView().controlSize(.mini) }
                    Text(activity.detail.isEmpty ? activity.title : activity.detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            // Questions from before their place was recorded go last.
            if latestQuestions == nil {
                questions
            }
            Color.clear.frame(height: 0).id("end")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension ChatBubble where Action == EmptyView {
    init(entry: ChatEntry) {
        self.init(entry: entry) { EmptyView() }
    }
}

private struct ChatBubble<Action: View>: View {
    let entry: ChatEntry
    /// What can be done about it, under the text.
    @ViewBuilder var action: Action

    var body: some View {
        switch entry.role {
        case .user:
            HStack {
                Spacer(minLength: 28)
                Text(entry.markdown)
                    .font(.callout)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: Theme.Radius.control))
            }
        case .questions:
            EmptyView()
        case .claude, .problem:
            HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.small) {
                Image(systemName: entry.role == .claude ? "sparkles" : "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(entry.role == .claude ? AnyShapeStyle(.tint) : AnyShapeStyle(.orange))
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.markdown)
                        .font(.callout)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if let footnote = entry.footnote {
                        Text(footnote)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    action
                }
            }
        }
    }
}

extension ChatEntry {
    /// The text with Claude's **bold**, *italics* and `code` shown as such;
    /// lines and list dashes stay as written. Links stay plain text: the
    /// conversation can come from a shared file or from the AI, so a click
    /// mustn't open whatever it names (a phishing page, smb://, another
    /// app's URL scheme).
    var markdown: AttributedString {
        guard var styled = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else {
            return AttributedString(text)
        }
        for run in styled.runs where run.link != nil {
            styled[run.range].link = nil
        }
        return styled
    }
}
