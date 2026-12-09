import UIKit

extension PartMenu {
    /// The menu a long press on the selection shows.
    static func make(for editor: EditorModel) -> UIMenu {
        UIMenu(children: sections(for: editor).map { section in
            UIMenu(options: .displayInline, children: section.map { item in
                UIAction(title: item.title, image: UIImage(systemName: item.systemImage), attributes: item.destructive ? .destructive : []) { _ in item.action() }
            })
        })
    }
}
