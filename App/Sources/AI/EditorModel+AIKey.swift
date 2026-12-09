import SwiftUI
import PCBAI

extension EditorModel {
    #if DEBUG
    /// The self-test shows no alerts.
    nonisolated(unsafe) static var answersAlertsForTesting = false
    #endif

    /// The client for the chosen model, or nil (with a way to add a key
    /// shown) when no key of the user's own is saved.
    func aiClient() -> (any AIClient)? {
        if let client = AISettings.shared.client() { return client }
        Self.askForKey()
        return nil
    }

    /// Says the AI needs an API key, one click from Settings.
    static func askForKey() {
        #if DEBUG
        if answersAlertsForTesting { print("snapshot: AI asks for an API key"); return }
        #endif
        Task {
            let answer = await Dialogs.ask(Dialog(
                title: "Add an API key to use the AI",
                message: "Solderbird's AI runs on your \(PlatformDevice.name) with your own Anthropic or OpenAI API key; usage is billed to that provider.",
                buttons: ["Open Settings…"]
            ))
            if answer?.button == 0 { openSettings() }
        }
    }

    /// Opens Settings: its window on the Mac, a sheet on iPad and iPhone.
    static func openSettings() {
        #if os(macOS)
        NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        #else
        NotificationCenter.default.post(name: .showSettings, object: nil)
        #endif
    }
}

extension Notification.Name {
    /// Asks the iPad and iPhone app to show Settings.
    static let showSettings = Notification.Name("SolderbirdShowSettings")
}
