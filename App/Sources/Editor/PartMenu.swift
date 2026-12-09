import SwiftUI
import PCBCore

/// The right-click (or long-press) menu for the selected parts and texts,
/// the same on the 2D and 3D boards. Each platform builds its own menu from
/// these sections.
@MainActor
enum PartMenu {
    struct Item {
        var title: String
        /// The key that does the same on the board, shown beside it.
        var key: String
        var systemImage: String
        var destructive = false
        var action: () -> Void
    }

    static func sections(for editor: EditorModel) -> [[Item]] {
        let parts = editor.selectedParts
        let sides = Set(parts.map(\.placement.side) + editor.selectedTextItems.map(\.side))
        let flip = sides == [.top] ? "Flip to Bottom" : sides == [.bottom] ? "Flip to Top" : "Flip to Other Side"
        // As the action does: unlocks only when every selected part is locked.
        let states = parts.map(\.locked) + editor.selectedTextItems.map(\.locked)
        let locked = !states.isEmpty && states.allSatisfy { $0 }
        var sections: [[Item]] = [[
            Item(title: "Rotate 90°", key: "r", systemImage: "rotate.left") { editor.rotateSelection() },
            Item(title: flip, key: "f", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") { editor.flipSelection() },
            Item(title: locked ? "Unlock" : "Lock", key: "l", systemImage: locked ? "lock.open" : "lock") { editor.toggleLockSelection() },
        ]]
        var arrange: [Item] = []
        if !parts.isEmpty {
            arrange.append(Item(title: "Auto Place", key: "", systemImage: "square.grid.3x3") { editor.autoPlace() })
        }
        let connectors = Set(parts.filter(editor.isConnector).map(\.id))
        if !connectors.isEmpty {
            arrange.append(Item(title: "Label Connector Pins", key: "", systemImage: "tag") { editor.labelConnectorPins(connectors) })
        }
        if !arrange.isEmpty { sections.append(arrange) }
        sections.append([Item(title: "Delete", key: "\u{8}", systemImage: "trash", destructive: true) { editor.deleteSelection() }])
        return sections
    }
}
