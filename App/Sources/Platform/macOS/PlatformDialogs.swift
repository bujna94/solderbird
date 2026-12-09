import AppKit
import UniformTypeIdentifiers

/// The Mac's dialogs: application-modal AppKit alerts and panels.
@MainActor
enum PlatformDialogs {
    static func ask(_ dialog: Dialog) async -> DialogAnswer? {
        let alert = NSAlert()
        alert.messageText = dialog.title
        alert.informativeText = dialog.message
        switch dialog.style {
        case .informational: break
        case .warning: alert.alertStyle = .warning
        case .critical: alert.alertStyle = .critical
        }
        for title in dialog.buttons { alert.addButton(withTitle: title) }
        if dialog.cancels { alert.addButton(withTitle: "Cancel") }

        var accessory: ChoiceAccessory?
        if let choice = dialog.choice {
            let view = ChoiceAccessory(choice, goAhead: alert.buttons.first)
            alert.accessoryView = view.view
            accessory = view
        }
        let response = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        guard response >= 0, response < dialog.buttons.count else { return nil }
        return DialogAnswer(button: response, option: accessory?.selected)
    }

    static func save(_ request: SaveRequest, write: @escaping @MainActor (URL) async throws -> URL) async throws -> URL? {
        let panel = NSSavePanel()
        panel.title = request.title
        panel.message = request.message
        panel.nameFieldStringValue = request.name
        if !request.types.isEmpty { panel.allowedContentTypes = request.types }
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return try await write(url)
    }

    static func open(title: String, message: String, types: [UTType]) async -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.message = message
        panel.allowedContentTypes = types
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    static func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

/// A dialog's choice in an alert: radio buttons with a line on each, or a
/// pop-up menu with color swatches.
@MainActor
private final class ChoiceAccessory: NSObject {
    let view: NSView
    private var radios: [NSButton] = []
    private var menu: NSPopUpButton?
    private weak var goAhead: NSButton?

    var selected: Int? {
        if let menu { return menu.indexOfSelectedItem >= 0 ? menu.indexOfSelectedItem : nil }
        return radios.firstIndex { $0.state == .on }
    }

    init(_ choice: Dialog.Choice, goAhead: NSButton?) {
        switch choice.look {
        case .menu:
            let menu = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 260, height: 26), pullsDown: false)
            for option in choice.options {
                menu.addItem(withTitle: option.title)
                menu.lastItem?.image = option.swatch.map(Self.swatch)
            }
            menu.selectItem(at: choice.selected ?? 0)
            self.menu = menu
            view = menu
            super.init()
        case .radio:
            var views: [NSView] = []
            for option in choice.options {
                let button = NSButton(radioButtonWithTitle: option.title, target: nil, action: nil)
                radios.append(button)
                views.append(button)
                if let note = option.note {
                    let label = NSTextField(wrappingLabelWithString: note)
                    label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
                    label.textColor = .secondaryLabelColor
                    label.preferredMaxLayoutWidth = 280
                    views.append(label)
                }
            }
            let stack = NSStackView(views: views)
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 4
            for (index, view) in views.enumerated() where view is NSTextField {
                view.translatesAutoresizingMaskIntoConstraints = false
                view.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 20).isActive = true
                if index + 1 < views.count { stack.setCustomSpacing(10, after: view) }
            }
            stack.frame = CGRect(x: 0, y: 0, width: 300, height: stack.fittingSize.height)
            view = stack
            super.init()
            for button in radios {
                button.target = self
                button.action = #selector(pick(_:))
            }
            if let selected = choice.selected, radios.indices.contains(selected) { radios[selected].state = .on }
            self.goAhead = goAhead
            goAhead?.isEnabled = choice.selected != nil
        }
    }

    // Radio buttons with the same action in one view work as a group; this
    // keeps them so with an explicit target too.
    @objc private func pick(_ sender: NSButton) {
        for button in radios { button.state = button === sender ? .on : .off }
        goAhead?.isEnabled = true
    }

    /// A round swatch of a color, for the menu.
    private static func swatch(_ color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
            let dot = NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1))
            color.setFill()
            dot.fill()
            NSColor.black.withAlphaComponent(0.2).setStroke()
            dot.lineWidth = 1
            dot.stroke()
            return true
        }
    }
}
