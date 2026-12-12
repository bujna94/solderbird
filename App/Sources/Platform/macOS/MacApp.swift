import PCBAI
import PCBCore
import PCBLibrary
import SwiftUI

@main
struct SimplePCBApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate

    init() {
        // Start on a new design rather than an Open panel; where it's saved
        // is decided on the first Save.
        UserDefaults.standard.register(defaults: ["NSShowAppCentricOpenPanelInsteadOfUntitledFile": false])
        // Datasheets the AI read here before.
        DatasheetReader.loadSaved(into: .builtIn)
    }

    var body: some Scene {
        DocumentGroup(newDocument: { PCBDocument.blank() }) { file in
            ContentView(document: file.document, fileURL: file.fileURL)
                .frame(minWidth: 1000, minHeight: 640)
                .background(ScreenFillingWindow())
        }
        .commands {
            CommandGroup(after: .newItem) {
                NewFromExampleButton()
            }
            EditorCommands()
            CommandGroup(replacing: .appInfo) {
                AboutButton()
            }
            CommandGroup(replacing: .help) {
                HelpButton()
                Divider()
                FeedbackButtons()
                Divider()
                AcknowledgementsButton()
            }
        }

        Settings {
            SettingsView()
        }

        Window("Solderbird Guide", id: "help") {
            HelpView()
        }
        .commandsRemoved()
        .defaultSize(width: 640, height: 720)

        Window("Acknowledgements", id: "acknowledgements") {
            AcknowledgementsView()
        }
        .commandsRemoved()
        .defaultSize(width: 620, height: 640)
    }
}

private struct NewFromExampleButton: View {
    @Environment(\.newDocument) private var newDocument

    var body: some View {
        Menu("New from Example") {
            ForEach(Examples.all) { example in
                Button(example.title) {
                    newDocument { Examples.document(example) }
                }
            }
        }
    }
}

private struct AboutButton: View {
    var body: some View {
        Button("About Solderbird") {
            NSApplication.shared.orderFrontStandardAboutPanel(options: [
                .credits: NSAttributedString(
                    string: "Board-first PCB design with Claude.\nFree software under the GNU GPL v3. Parts library from KiCad (CC-BY-SA 4.0).",
                    attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]
                ),
            ])
        }
    }
}

private struct HelpButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Solderbird Guide") { openWindow(id: "help") }
            .keyboardShortcut("?", modifiers: .command)
    }
}

/// Report a Problem and Suggest a Part: a new issue on GitHub, with the app
/// and macOS versions filled in.
private struct FeedbackButtons: View {
    var body: some View {
        Button("Report a Problem…") { Feedback.reportProblem() }
        Button("Suggest a Part…") { Feedback.suggestPart() }
    }
}

private struct AcknowledgementsButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Acknowledgements") { openWindow(id: "acknowledgements") }
    }
}

/// Opens its window to fill the screen, less the menu bar and Dock, so the
/// board has room between the floating cards. Document windows ignore
/// SwiftUI's placement, so this sizes the window once it's shown.
private struct ScreenFillingWindow: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { FillingView() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class FillingView: NSView {
        private var filled = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard !filled, window != nil else { return }
            filled = true
            // After SwiftUI has given the window its own first size.
            DispatchQueue.main.async { [weak self] in
                guard let window = self?.window, let screen = window.screen ?? NSScreen.main else { return }
                window.setFrame(screen.visibleFrame, display: true)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        #if DEBUG
        // A snapshot run shares the app's saved state; restoring the
        // windows someone has open would put one on screen and take the
        // keyboard from them.
        if SnapshotRunner.outputDirectory != nil {
            UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
        }
        #endif
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        #if DEBUG
        // Snapshot runs draw offscreen and put nothing on the screen.
        if SnapshotRunner.outputDirectory != nil { return false }
        #endif
        return true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if let directory = SnapshotRunner.outputDirectory {
            SnapshotRunner.run(in: directory)
            return
        }
        #endif
        // Restoring a design that has since gone (deleted, or never saved
        // before the app was quit) opens no window, and AppKit then opens no
        // new design either. Never leave the app running with nothing on screen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            let showing = NSApp.windows.contains { $0.isVisible && $0.canBecomeMain }
            if NSDocumentController.shared.documents.isEmpty && !showing {
                NSDocumentController.shared.newDocument(nil)
            }
        }
    }
}
