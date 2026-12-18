import PCBAI
import SwiftUI

struct SettingsView: View {
    @State private var settings = AISettings.shared

    var body: some View {
        Form {
            Section {
                Picker("Designing", selection: $settings.designModelID) {
                    ForEach(AIProvider.allCases.filter { settings.hasKey($0) || (!settings.hasAPIKey && $0 == .anthropic) }) { provider in
                        Section(provider.company) {
                            ForEach(settings.models(for: provider)) { model in
                                Text(model.displayName).tag(model.id)
                            }
                        }
                    }
                }
                // The chosen model may have gone with its key; show what's used.
                .onAppear { settings.designModelID = settings.designModel.id }
                .onChange(of: settings.providersWithKeys) { settings.designModelID = settings.designModel.id }
                Text(costNote)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } header: {
                Text("Model")
            } footer: {
                Text("AI features call the chosen model directly from your \(Self.device) with your own key, and usage is billed to that provider. Your design goes only to that provider, and only when you use an AI feature. The prompts were tuned on Claude Opus 5.5; other models work too and may plan differently.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Picker("Stop checking at", selection: $settings.jobSpendingLimit) {
                    ForEach(AISettings.spendingLimits, id: \.self) { limit in
                        Text(limit > 0 ? SpendingLimitReached.format(limit) : "No limit").tag(limit)
                    }
                }
            } header: {
                Text("Spending")
            } footer: {
                Text(spendingNote)
                    .foregroundStyle(.secondary)
            }
            APIKeySection(
                settings: settings,
                provider: .anthropic,
                placeholder: "sk-ant-…",
                keysURL: URL(string: "https://console.anthropic.com/settings/keys")!,
                keysLink: "Get an API key from the Anthropic Console"
            )
            APIKeySection(
                settings: settings,
                provider: .openAI,
                placeholder: "sk-…",
                keysURL: URL(string: "https://platform.openai.com/api-keys")!,
                keysLink: "Get an API key from the OpenAI Platform"
            )
        }
        .formStyle(.grouped)
        #if os(macOS)
        // A window as tall as its contents. On iPhone and iPad it's a
        // sheet that scrolls; sized like this there it would be empty.
        .frame(width: 540)
        .fixedSize(horizontal: false, vertical: true)
        #else
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await settings.refreshModels() }
    }

    private static var device: String {
        #if os(macOS)
        "Mac"
        #else
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #endif
    }

    private var spendingNote: String {
        let assistant = settings.assistantName
        if settings.designModel.price == nil {
            return "Solderbird doesn't know \(settings.designModel.displayName)'s prices yet, so its jobs can't be limited."
        }
        return settings.jobSpendingLimit > 0
            ? "\(assistant) always finishes the change you ask for. The checking and fixing that follow stop once they have cost this much: what's left is listed, and the engineering review waits until you export or order."
            : "After a change, \(assistant) checks the board and fixes what it finds for as long as that takes."
    }

    private var costNote: String {
        let model = settings.designModel
        guard let price = model.price else {
            return "Solderbird doesn't know \(model.displayName)'s prices yet, so each run shows the tokens it used instead of its cost. Planning a board uses a few thousand tokens; Start uses more, growing with the number of parts."
        }
        return "\(model.displayName) costs $\(format(price.input)) per million input tokens and $\(format(price.output)) per million output tokens. Planning a board uses a few thousand tokens; Start uses more, growing with the number of parts. Each run shows what it cost."
    }

    private func format(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(format: "%.2f", value)
    }
}

/// A provider's API key: saved in the Keychain, or a field to enter one.
private struct APIKeySection: View {
    let settings: AISettings
    let provider: AIProvider
    let placeholder: String
    let keysURL: URL
    let keysLink: String
    @State private var draft = ""

    var body: some View {
        Section(provider.company) {
            keyRow
            if settings.saveFailed.contains(provider) {
                Label("The Keychain didn't accept the key. It works until you quit; save it again after reopening the app.", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
            if settings.hasKey(provider) {
                HStack {
                    if settings.refreshing.contains(provider) {
                        ProgressView().controlSize(.small)
                        Text("Getting the models this key can use…")
                    } else if let error = settings.refreshErrors[provider] {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    } else {
                        Text("\(settings.models(for: provider).count) models available")
                    }
                    Spacer()
                    Button("Refresh") { Task { await settings.refreshModels(for: provider) } }
                        .buttonStyle(.borderless)
                        .disabled(settings.refreshing.contains(provider))
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            } else {
                Link(keysLink, destination: keysURL)
                    .font(.callout)
            }
        }
    }

    /// One row either way, the key saved or a field to enter it: a row
    /// that comes and goes leaves its height behind on iPhone. Buttons are
    /// borderless so a tap on the row presses only the one tapped.
    @ViewBuilder
    private var keyRow: some View {
        #if os(macOS)
        LabeledContent("API key") {
            if settings.hasKey(provider) {
                HStack {
                    savedLabel
                    Button("Remove") { settings.setAPIKey(nil, for: provider) }
                }
            } else {
                HStack {
                    SecureField(placeholder, text: $draft)
                        .frame(minWidth: 240)
                        .onSubmit(save)
                    Button("Save", action: save)
                        .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        #else
        HStack {
            if settings.hasKey(provider) {
                savedLabel
                Spacer()
                Button("Remove", role: .destructive) { settings.setAPIKey(nil, for: provider) }
                    .buttonStyle(.borderless)
            } else {
                SecureField(placeholder, text: $draft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit(save)
                Button("Save", action: save)
                    .buttonStyle(.borderedProminent)
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        #endif
    }

    @ViewBuilder
    private var savedLabel: some View {
        // The Mac's row is already labelled "API key".
        #if os(macOS)
        Label("Saved in Keychain", systemImage: "checkmark.seal.fill")
            .foregroundStyle(.green)
        #else
        Label("API key saved in Keychain", systemImage: "checkmark.seal.fill")
            .foregroundStyle(.green)
        #endif
    }

    private func save() {
        guard !draft.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        settings.setAPIKey(draft, for: provider)
        draft = ""
    }
}
