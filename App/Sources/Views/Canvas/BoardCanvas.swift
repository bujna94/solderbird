import PCBCore
import PCBLibrary
import SwiftUI
import UniformTypeIdentifiers

/// SwiftUI wrapper for the board canvas.
@MainActor
struct BoardCanvas {
    let editor: EditorModel
    /// Where the cards and toolbar cover the canvas.
    var insets = EdgeInsets()
    var pillDock: PillDock?

    func makeView() -> BoardCanvasView {
        let view = BoardCanvasView()
        view.editor = editor
        #if os(macOS)
        view.setAccessibilityLabel("Board editor")
        view.setAccessibilityRole(.group)
        #else
        view.accessibilityLabel = "Board editor"
        #endif
        editor.canvas = view
        return view
    }

    func update(_ view: BoardCanvasView, coordinator: Coordinator) {
        view.design = editor.design
        view.fitInsets = PlatformEdgeInsets(top: insets.top, left: insets.leading, bottom: insets.bottom, right: insets.trailing)
        view.pillDock = pillDock
        view.selection = editor.selection
        view.selectedTracks = editor.selectedTracks
        view.selectedVias = editor.selectedVias
        view.selectedTexts = editor.selectedTexts
        view.selectedHoles = editor.selectedHoles
        view.tool = editor.tool
        view.activeLayer = editor.activeLayer
        let analysis = editor.analysis
        view.analysis = analysis
        // The re-route pill says when a job is running.
        view.activity = editor.aiActivity?.title
        view.problemParts = analysis.problemParts
        if coordinator.zoomToFitRequest != editor.zoomToFitRequest {
            coordinator.zoomToFitRequest = editor.zoomToFitRequest
            view.zoomToFit(animated: true)
        }
        if let focus = editor.focusRequest, coordinator.focusRequest != focus.id {
            coordinator.focusRequest = focus.id
            view.focus(on: focus.point)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(zoomToFitRequest: editor.zoomToFitRequest, focusRequest: editor.focusRequest?.id)
    }

    final class Coordinator {
        var zoomToFitRequest: Int
        /// The focus request already shown; one made in another view isn't
        /// shown again on coming back here.
        var focusRequest: UUID?

        init(zoomToFitRequest: Int, focusRequest: UUID?) {
            self.zoomToFitRequest = zoomToFitRequest
            self.focusRequest = focusRequest
        }
    }
}

#if os(macOS)
extension BoardCanvas: NSViewRepresentable {
    func makeNSView(context: Context) -> BoardCanvasView { makeView() }
    func updateNSView(_ view: BoardCanvasView, context: Context) { update(view, coordinator: context.coordinator) }
}
#else
extension BoardCanvas: UIViewRepresentable {
    func makeUIView(context: Context) -> BoardCanvasView { makeView() }
    func updateUIView(_ view: BoardCanvasView, context: Context) { update(view, coordinator: context.coordinator) }
}
#endif

/// A part dragged from the library onto the 2D board: its outline follows the
/// pointer, and it's placed where it's let go.
struct LibraryDropOnCanvas: DropDelegate {
    let editor: EditorModel
    /// The part being dragged, once its id has been read.
    @Binding var part: LibraryPart?

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.plainText])
    }

    func dropEntered(info: DropInfo) {
        guard let provider = info.itemProviders(for: [.plainText]).first else { return }
        let location = info.location
        _ = provider.loadTransferable(type: String.self) { result in
            guard let string = try? result.get() else { return }
            Task { @MainActor in
                guard let found = editor.canvas?.libraryPart(fromDrag: string) else { return }
                part = found
                editor.canvas?.previewDrop(of: found, at: location)
            }
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        if let part { editor.canvas?.previewDrop(of: part, at: info.location) }
        return DropProposal(operation: .copy)
    }

    func dropExited(info: DropInfo) {
        editor.canvas?.endDropPreview()
    }

    func performDrop(info: DropInfo) -> Bool {
        defer { part = nil }
        if let part {
            editor.canvas?.drop(part, at: info.location)
            return true
        }
        // Let go before the id was read.
        guard let provider = info.itemProviders(for: [.plainText]).first else { return false }
        let location = info.location
        _ = provider.loadTransferable(type: String.self) { result in
            guard let string = try? result.get() else { return }
            Task { @MainActor in
                guard let canvas = editor.canvas, let found = canvas.libraryPart(fromDrag: string) else { return }
                canvas.drop(found, at: location)
            }
        }
        return true
    }
}
