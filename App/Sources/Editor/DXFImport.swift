import SwiftUI
import PCBCore
import PCBImport
import UniformTypeIdentifiers

extension EditorModel {
    /// Asks for a DXF file and replaces the board outline, cutouts and
    /// mounting holes with its contents.
    func importBoardOutline() {
        Task {
            guard let url = await Dialogs.open(
                title: "Import Board Outline",
                message: "Choose a DXF drawing of the board outline. Small circles become mounting holes.",
                types: [UTType(filenameExtension: "dxf") ?? .data]
            ) else { return }
            importBoardOutline(from: url)
        }
    }

    func importBoardOutline(from url: URL) {
        let result: DXFImportResult
        do {
            result = try DXFBoardImporter.importBoard(from: Data(contentsOf: url))
        } catch {
            show(error.localizedDescription)
            return
        }
        guard perform(.replaceBoardShape(outline: result.outline, cutouts: result.cutouts, holes: result.holes)) else { return }
        zoomToFit()

        let bounds = result.outline.bounds
        var summary = "Imported a \(bounds.width.description) × \(bounds.height.description) outline"
        var extras: [String] = []
        if !result.cutouts.isEmpty { extras.append(result.cutouts.count == 1 ? "1 cutout" : "\(result.cutouts.count) cutouts") }
        if !result.holes.isEmpty { extras.append(result.holes.count == 1 ? "1 hole" : "\(result.holes.count) holes") }
        if !extras.isEmpty { summary += " with " + extras.joined(separator: " and ") }
        summary += "."
        if let warning = result.warnings.first {
            summary += " " + warning
            if result.warnings.count > 1 { summary += " (+\(result.warnings.count - 1) more)" }
        }
        show(summary)
    }
}
