import UIKit
import UniformTypeIdentifiers

/// iPad and iPhone dialogs: UIKit alerts over the frontmost screen, and
/// Files for saving and opening.
@MainActor
enum PlatformDialogs {
    static func ask(_ dialog: Dialog) async -> DialogAnswer? {
        var option: Int?
        if let choice = dialog.choice {
            // The choice first, as a list; UIKit alerts hold no controls.
            guard let picked = await pick(choice) else { return nil }
            option = picked
        }
        guard let presenter = topViewController() else { return nil }
        return await withCheckedContinuation { continuation in
            let alert = UIAlertController(title: dialog.title, message: dialog.message, preferredStyle: .alert)
            for (index, title) in dialog.buttons.enumerated() {
                let destructive = title.hasSuffix("Anyway")
                let action = UIAlertAction(title: title, style: destructive ? .destructive : .default) { _ in
                    continuation.resume(returning: DialogAnswer(button: index, option: option))
                }
                alert.addAction(action)
                if index == 0 { alert.preferredAction = action }
            }
            if dialog.cancels {
                alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in continuation.resume(returning: nil) })
            }
            presenter.present(alert, animated: true)
        }
    }

    /// One of the choice's options, from a list; nil if cancelled.
    private static func pick(_ choice: Dialog.Choice) async -> Int? {
        guard let presenter = topViewController() else { return nil }
        return await withCheckedContinuation { continuation in
            let sheet = UIAlertController(title: choice.prompt, message: nil, preferredStyle: .actionSheet)
            for (index, option) in choice.options.enumerated() {
                let title = index == choice.selected ? "\(option.title) ✓" : option.title
                let action = UIAlertAction(title: title, style: .default) { _ in continuation.resume(returning: index) }
                sheet.addAction(action)
            }
            sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in continuation.resume(returning: nil) })
            if let notes = noteText(choice) { sheet.message = notes }
            anchor(sheet, in: presenter)
            presenter.present(sheet, animated: true)
        }
    }

    private static func noteText(_ choice: Dialog.Choice) -> String? {
        let notes = choice.options.compactMap { option in option.note.map { "\(option.title): \($0)" } }
        return notes.isEmpty ? nil : notes.joined(separator: "\n\n")
    }

    static func save(_ request: SaveRequest, write: @escaping @MainActor (URL) async throws -> URL) async throws -> URL? {
        // Made in a fresh temporary folder, then copied where the user picks.
        let staging = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let made = try await write(staging.appending(path: request.name))
        defer { try? FileManager.default.removeItem(at: staging) }
        guard let presenter = topViewController() else { return nil }
        let picker = UIDocumentPickerViewController(forExporting: [made], asCopy: true)
        return await DocumentPickerDelegate.run(picker, from: presenter)
    }

    static func open(title: String, message: String, types: [UTType]) async -> URL? {
        guard let presenter = topViewController() else { return nil }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types.isEmpty ? [.data] : types, asCopy: true)
        picker.allowsMultipleSelection = false
        return await DocumentPickerDelegate.run(picker, from: presenter)
    }

    static func reveal(_ url: URL) {}

    /// The view controller on top, to present over.
    static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.first?.windows.first
        var top = window?.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed { top = presented }
        return top
    }

    /// Action sheets on iPad come from a point; the middle of the screen.
    private static func anchor(_ sheet: UIAlertController, in presenter: UIViewController) {
        guard let popover = sheet.popoverPresentationController else { return }
        popover.sourceView = presenter.view
        popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 0, height: 0)
        popover.permittedArrowDirections = []
    }
}

/// Waits for a document picker to finish.
@MainActor
private final class DocumentPickerDelegate: NSObject, UIDocumentPickerDelegate {
    private var continuation: CheckedContinuation<URL?, Never>?
    private static var running: Set<DocumentPickerDelegate> = []

    static func run(_ picker: UIDocumentPickerViewController, from presenter: UIViewController) async -> URL? {
        let delegate = DocumentPickerDelegate()
        running.insert(delegate)
        defer { running.remove(delegate) }
        return await withCheckedContinuation { continuation in
            delegate.continuation = continuation
            picker.delegate = delegate
            presenter.present(picker, animated: true)
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        continuation?.resume(returning: urls.first)
        continuation = nil
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        continuation?.resume(returning: nil)
        continuation = nil
    }
}
