/// An object that owns a design, such as an open document.
@MainActor
public protocol DesignContainer: AnyObject {
    var design: Design { get set }
}

// The browser build has no UndoManager; the web editor keeps its own undo stack.
#if canImport(Darwin)
extension DesignContainer {
    /// Applies `edit` and registers undo and redo with `undoManager`.
    ///
    /// Undo restores a snapshot of the whole design. Designs are value types
    /// with copy-on-write storage, so a snapshot shares everything the edit
    /// didn't touch.
    public func perform(_ edit: DesignEdit, undoManager: UndoManager?) throws {
        let previous = design
        try edit.apply(to: &design)
        registerRestore(of: previous, named: edit.name, with: undoManager)
    }

    private func registerRestore(of snapshot: Design, named name: String, with undoManager: UndoManager?) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { container in
            let current = container.design
            container.design = snapshot
            container.registerRestore(of: current, named: name, with: undoManager)
        }
        undoManager.setActionName(name)
    }
}
#endif
