import PCBCore
import SwiftUI

/// Progress of Start (or any AI step outside the Describe card), with Cancel.
struct AIActivityBar: View {
    let editor: EditorModel
    /// The Describe card is on screen, showing the progress itself. On
    /// iPhone it lives in a sheet, so it can be "open" without showing.
    var describeCardShowing: Bool
    /// Opens the conversation, on a phone, where it isn't on screen.
    var onOpen: (() -> Void)?

    var body: some View {
        if let activity = editor.aiActivity, !describeCardShowing {
            HStack(spacing: Theme.Spacing.regular) {
                ProgressView()
                    .controlSize(.small)
                VStack(alignment: .leading, spacing: 2) {
                    Text(activity.title)
                        .font(.callout.weight(.medium))
                    Text(activity.detail.isEmpty ? "Working…" : activity.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: 420, alignment: .leading)
                }
                Button("Cancel") { editor.cancelStart() }
                    .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .contentShape(.capsule)
            .glassEffect(onOpen == nil ? .regular : .regular.interactive(), in: .capsule)
            .onTapGesture { onOpen?() }
            .accessibilityAction(named: "Show the conversation") { onOpen?() }
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}
