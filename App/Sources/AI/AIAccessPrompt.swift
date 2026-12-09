import SwiftUI

/// What the AI needs before it can run, where its button would be: an API
/// key of the user's own, added in Settings.
struct AIAccessPrompt: View {
    /// What it's for, finishing "Add an API key in Settings to …".
    let purpose: String

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.small) {
            Label("Add an Anthropic or OpenAI API key in Settings to \(purpose). The AI runs on your \(PlatformDevice.name), and usage is billed to that provider.", systemImage: "key")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            #if os(macOS)
            SettingsLink {
                Text("Open Settings…").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            #else
            Button {
                EditorModel.openSettings()
            } label: {
                Text("Open Settings…").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            #endif
        }
    }
}
