import PCBCore
import PCBSchematic
import SwiftUI

/// The schematic generated from the design. Drag symbols to rearrange it;
/// connections stay correct because the rest is regenerated around them.
struct SchematicView: View {
    let editor: EditorModel
    /// Where floating panels cover the view.
    var insets = EdgeInsets()
    @State private var schematic: Schematic?
    @State private var renderedRevision = -1
    @State private var sheetIndex = 0

    var body: some View {
        ZStack {
            Color(platform: Theme.Canvas.background)
            if editor.design.parts.isEmpty {
                ContentUnavailableView(
                    "No Parts Yet",
                    systemImage: "point.3.connected.trianglepath.dotted",
                    description: Text("Drag parts from the library, or describe the board. Each part's symbol appears here, ready to wire.")
                )
                .padding(insets)
                // Nothing to fit, so Zoom to Fit has nothing to do.
                .onAppear { editor.showsWholeBoard = true }
            } else if let schematic {
                SchematicCanvas(editor: editor, schematic: schematic, sheetIndex: sheetIndex, insets: insets)
                    .overlay(alignment: .bottom) { controls(for: schematic).padding(insets) }
            } else {
                ProgressView("Drawing the schematic…")
                    .padding(insets)
            }
        }
        .task(id: editor.document.revision) {
            let revision = editor.document.revision
            guard revision != renderedRevision, !editor.design.parts.isEmpty else { return }
            let design = editor.design
            let generated = await Task.detached(priority: .userInitiated) {
                SchematicGenerator.generate(for: design)
            }.value
            guard !Task.isCancelled else { return }
            schematic = generated
            renderedRevision = revision
        }
        .accessibilityLabel("Schematic")
    }

    private func controls(for schematic: Schematic) -> some View {
        HStack(spacing: Theme.Spacing.regular) {
            if schematic.sheets.count > 1 {
                Picker("Sheet", selection: $sheetIndex) {
                    ForEach(schematic.sheets.indices, id: \.self) { index in
                        Text("Sheet \(index + 1)").tag(index)
                    }
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
            Text(editor.design.nets.isEmpty
                ? "Drag from pin to pin to connect, or press Start · R rotates"
                : "Drag symbols to rearrange · drag from pin to pin to connect · R rotates")
                .font(.caption)
                .foregroundStyle(.secondary)
            if !editor.design.schematicLayout.placements.isEmpty {
                Button("Tidy Up") { editor.perform(.resetSchematicLayout()) }
                    .controlSize(.small)
                    .help("Forget hand placements and lay out the whole schematic again")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .capsule)
        .padding(.bottom, Theme.Spacing.regular)
    }
}

@MainActor
private struct SchematicCanvas {
    let editor: EditorModel
    let schematic: Schematic
    let sheetIndex: Int
    let insets: EdgeInsets

    func makeView() -> SchematicCanvasView {
        let view = SchematicCanvasView()
        view.editor = editor
        // A fresh view starts fitted.
        DispatchQueue.main.async { editor.showsWholeBoard = true }
        #if os(macOS)
        view.setAccessibilityLabel("Schematic editor")
        #else
        view.accessibilityLabel = "Schematic editor"
        #endif
        return view
    }

    func update(_ view: SchematicCanvasView, coordinator: Coordinator) {
        view.title = editor.documentName
        view.design = editor.design
        view.schematic = schematic
        view.sheetIndex = sheetIndex
        view.fitInsets = PlatformEdgeInsets(top: insets.top, left: insets.leading, bottom: insets.bottom, right: insets.trailing)
        if coordinator.zoomToFitRequest != editor.zoomToFitRequest {
            coordinator.zoomToFitRequest = editor.zoomToFitRequest
            view.zoomToFit()
        }
        if coordinator.zoomStep != editor.zoomStepRequest.count {
            coordinator.zoomStep = editor.zoomStepRequest.count
            view.zoom(by: editor.zoomStepRequest.factor)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(zoomToFitRequest: editor.zoomToFitRequest, zoomStep: editor.zoomStepRequest.count)
    }

    final class Coordinator {
        var zoomToFitRequest: Int
        /// The zoom step already taken; one asked for in another view isn't
        /// taken again on coming here.
        var zoomStep: Int
        init(zoomToFitRequest: Int, zoomStep: Int) {
            self.zoomToFitRequest = zoomToFitRequest
            self.zoomStep = zoomStep
        }
    }
}

#if os(macOS)
extension SchematicCanvas: NSViewRepresentable {
    func makeNSView(context: Context) -> SchematicCanvasView { makeView() }
    func updateNSView(_ view: SchematicCanvasView, context: Context) { update(view, coordinator: context.coordinator) }
}
#else
extension SchematicCanvas: UIViewRepresentable {
    func makeUIView(context: Context) -> SchematicCanvasView { makeView() }
    func updateUIView(_ view: SchematicCanvasView, context: Context) { update(view, coordinator: context.coordinator) }
}
#endif

extension EditorModel {
    /// The schematic as PDF data, generated off the main thread.
    func schematicPDF() async -> Data {
        let design = design
        let title = documentName
        return await Task.detached(priority: .userInitiated) {
            SchematicPDF.render(SchematicGenerator.generate(for: design), design: design, title: title)
        }.value
    }

    func exportSchematicPDF() {
        Task {
            do {
                let request = SaveRequest(title: "Export Schematic", message: "", name: "\(documentName) Schematic.pdf", types: [.pdf])
                if try await Dialogs.save(request, write: { url in
                    try await self.schematicPDF().write(to: url)
                    return url
                }) != nil {
                    show("Exported the schematic.")
                }
            } catch {
                show("Export failed: \(error.localizedDescription)")
            }
        }
    }
}
