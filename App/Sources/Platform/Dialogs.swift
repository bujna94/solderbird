import SwiftUI
import UniformTypeIdentifiers

/// An alert with a few buttons, and maybe one choice to make in it (bare or
/// assembled, a solder mask color). The Mac shows an AppKit alert, iPad and
/// iPhone a UIKit one, with the choice as a list before it.
struct Dialog {
    enum Style { case informational, warning, critical }

    /// One option of the choice, with a line on what it means.
    struct Option {
        var title: String
        var note: String? = nil
        /// A color dot beside the title (mask colors).
        var swatch: PlatformColor? = nil
    }

    struct Choice {
        enum Look {
            /// Radio buttons with their notes, under the message.
            case radio
            /// A pop-up menu.
            case menu
        }
        var prompt: String
        var options: [Option]
        /// Nil until one is picked: the first button can't be used until then.
        var selected: Int?
        var look: Look = .radio
    }

    var title: String
    var message: String
    /// The buttons, first the default; Cancel is added last when `cancels`.
    var buttons: [String] = ["OK"]
    var cancels = true
    var style: Style = .informational
    var choice: Choice? = nil
}

/// What was answered: the button (its index in `buttons`) and the option
/// picked, if the dialog had a choice.
struct DialogAnswer {
    var button: Int
    var option: Int?
}

/// A file to save or open, asked for where the platform asks.
struct SaveRequest {
    var title: String
    var message: String
    /// The suggested name, with its extension.
    var name: String
    var types: [UTType] = []
}

@MainActor
enum Dialogs {
    /// Shows `dialog`; nil when it's cancelled.
    static func ask(_ dialog: Dialog) async -> DialogAnswer? {
        await PlatformDialogs.ask(dialog)
    }

    /// Asks where to save, then has `write` make the file (or folder) at
    /// the URL it's given. On the Mac that's where the user chose; on iPad
    /// and iPhone it's made first, then handed to Files to put somewhere.
    /// Returns where it ended up, or nil if cancelled.
    @discardableResult
    static func save(_ request: SaveRequest, write: @escaping @MainActor (URL) async throws -> URL) async throws -> URL? {
        try await PlatformDialogs.save(request, write: write)
    }

    /// Asks for a file to open.
    static func open(title: String, message: String, types: [UTType]) async -> URL? {
        await PlatformDialogs.open(title: title, message: message, types: types)
    }

    /// Shows a saved file or folder: in the Finder on the Mac; on iPad and
    /// iPhone, Files already showed it.
    static func reveal(_ url: URL) {
        PlatformDialogs.reveal(url)
    }
}
