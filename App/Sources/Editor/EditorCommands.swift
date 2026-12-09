import SwiftUI

extension FocusedValues {
    /// The editor of the frontmost design window.
    @Entry var editor: EditorModel?
}

/// Menu bar commands that act on the frontmost design window.
struct EditorCommands: Commands {
    @FocusedValue(\.editor) private var editor

    var body: some Commands {
        CommandGroup(after: .importExport) {
            Button("Import Board Outline from DXF…") { editor?.importBoardOutline() }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(editor == nil)
            Button("Review Before Manufacturing…") { editor?.showsSafetyReview = true }
                .disabled(editor == nil)
            Button("Export Manufacturing Files…") { editor?.exportManufacturingFiles() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(editor == nil)
            Button("Order from PCBWay…") { editor?.orderFromPCBWay() }
                .disabled(editor == nil || editor?.isUploadingOrder == true)
            Button("Export Schematic PDF…") { editor?.exportSchematicPDF() }
                .disabled(editor?.design.nets.isEmpty ?? true)
        }

        CommandGroup(before: .toolbar) {
            Button("2D Editor") { editor?.viewMode = .board2D }
                .keyboardShortcut("1")
                .disabled(editor == nil)
            Button("3D View") { editor?.viewMode = .board3D }
                .keyboardShortcut("2")
                .disabled(editor == nil)
            Button("Schematic") { editor?.viewMode = .schematic }
                .keyboardShortcut("3")
                .disabled(editor == nil)
            Divider()
            Button("Zoom to Fit") { editor?.zoomToFit() }
                .keyboardShortcut("0")
                .disabled(editor == nil || editor?.showsWholeBoard == true)
            Button("Zoom In") { editor?.zoom(in: true) }
                .keyboardShortcut("+")
                .disabled(editor == nil)
            Button("Zoom Out") { editor?.zoom(in: false) }
                .keyboardShortcut("-")
                .disabled(editor == nil)
            Divider()
        }

        CommandMenu("Design") {
            Button("Describe Board…") { editor?.showsDescribePanel = true }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(editor == nil)
            Button("Start") { editor?.start() }
                .keyboardShortcut(.return, modifiers: [.command, .shift])
                .disabled(editor?.canStart != true)
            Divider()
            Button("Auto Place") { editor?.autoPlace() }
                .keyboardShortcut("p", modifiers: [.command, .option])
                .disabled(editor == nil || editor?.aiActivity != nil)
            Button("Grow Board to Fit") { editor?.growBoardToFit() }
                .disabled(editor?.partsOffBoard.isEmpty != false || editor?.boardIsRectangle != true)
            Button("Autoroute") { editor?.autoroute() }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(editor == nil || editor?.aiActivity != nil || editor?.design.nets.isEmpty == true)
            Divider()
            Button(editor?.voice.isOn == true ? "Stop Talking" : "Talk") { editor?.voice.toggle() }
                .disabled(editor == nil)
            Button("Bring-Up Check…") { editor?.openBringUpCheck() }
                .disabled(editor == nil || editor?.bringUpBlocked != nil)
        }

        CommandMenu("Part") {
            let hasSelection = editor?.hasMovableSelection == true
            Button("Rotate 90° Counter-Clockwise") { editor?.rotateSelection() }
                .disabled(!hasSelection)
            Button("Rotate 90° Clockwise") { editor?.rotateSelection(clockwise: true) }
                .disabled(!hasSelection)
            Button("Flip to Other Side") { editor?.flipSelection() }
                .disabled(!hasSelection)
            Button("Lock or Unlock") { editor?.toggleLockSelection() }
                .disabled(!hasSelection)
            Divider()
            Button("Select All Parts") { editor?.selectAll() }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(editor == nil)
            Button("Delete") { editor?.deleteSelection() }
                .disabled(editor?.hasSelection != true)
        }
    }
}
