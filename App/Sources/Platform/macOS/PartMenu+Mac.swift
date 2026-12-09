import AppKit

extension PartMenu {
    static func make(for editor: EditorModel) -> NSMenu {
        let menu = NSMenu()
        for (index, section) in sections(for: editor).enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            for item in section {
                menu.addItem(ActionMenuItem(item.title, key: item.key, handler: item.action))
            }
        }
        return menu
    }
}

/// A menu item that runs a closure.
final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, key: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: key)
        keyEquivalentModifierMask = []
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    @objc private func run() {
        handler()
    }
}
