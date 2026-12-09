import SwiftUI
import PCBCore
import PCBExport

extension EditorModel {
    /// Asks where to save, then writes a folder with `<name>-gerbers.zip`
    /// (upload this to the fab), the BOM and the pick-and-place file.
    func exportManufacturingFiles() {
        Task {
            guard await mayRelease(.export), await confirmRelease(
                title: "Export manufacturing files?",
                goAhead: "Export",
                details: "Upload the gerbers.zip to your board house; the BOM and pick-and-place files are for assembly.",
                askWhenClean: false
            ) != nil else { return }
            let request = SaveRequest(
                title: "Export Manufacturing Files",
                message: "Creates a folder with gerbers.zip for the board house, plus a BOM and pick-and-place file for assembly.",
                name: "\(documentName) – Manufacturing"
            )
            // A failed export says why itself.
            if let saved = try? await Dialogs.save(request, write: { url in
                guard let folder = self.exportManufacturingFiles(to: url, reveal: false) else { throw CancellationError() }
                return folder
            }) {
                Dialogs.reveal(saved)
            }
        }
    }

    /// Writes the files; returns the folder they went in, or nil (with why
    /// shown) if they couldn't be written.
    @discardableResult
    func exportManufacturingFiles(to chosen: URL, reveal: Bool = true) -> URL? {
        // The whole name: "board v1.2" is a folder, not a file ending ".2".
        let baseName = chosen.lastPathComponent
            .replacingOccurrences(of: " – Manufacturing", with: "")
            .replacingOccurrences(of: "/", with: "-")
        var options = ExportOptions()
        options.baseName = baseName.isEmpty ? "board" : baseName
        let folder: URL
        do {
            let files = try ManufacturingExport.files(for: design, options: options)
            let fabrication = files.filter { ManufacturingExport.isFabricationFile($0.key) }
            let assembly = files.filter { !ManufacturingExport.isFabricationFile($0.key) }
            let archive = "\(options.baseName)-gerbers.zip"
            folder = Self.exportFolder(for: chosen, writing: Set(assembly.keys).union([archive]))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try ManufacturingExport.zipArchive(files: fabrication).write(to: folder.appending(path: archive))
            for (name, data) in assembly {
                try data.write(to: folder.appending(path: name))
            }
        } catch {
            show("Export failed: \(error.localizedDescription)")
            return nil
        }

        // Somewhere else than asked for: say where, and why.
        let exported = folder == chosen
            ? "Exported"
            : "Exported to “\(folder.lastPathComponent)”, as “\(chosen.lastPathComponent)” holds other files"
        let blocking = freshAnalysis.problems.filter { $0.severity != .todo }
        if freshAnalysis.unroutedCount > 0 || !blocking.isEmpty {
            var parts: [String] = []
            if !blocking.isEmpty { parts.append(blocking.count == 1 ? "1 problem" : "\(blocking.count) problems") }
            if freshAnalysis.unroutedCount > 0 { parts.append("\(freshAnalysis.unroutedCount) unrouted") }
            show("\(exported), but the board has \(parts.joined(separator: " and ")). Check them before ordering.")
        } else {
            show("\(exported). Upload \(options.baseName)-gerbers.zip to your board house.")
        }
        if reveal { Dialogs.reveal(folder) }
        return folder
    }

    /// Where an export to `chosen` goes: there, if it's new, empty or holds
    /// only files this export writes over (an earlier export of the same
    /// board); otherwise a numbered folder beside it. So old files never
    /// end up mixed with the new ones, and nothing of the user's is deleted.
    private static func exportFolder(for chosen: URL, writing names: Set<String>) -> URL {
        let files = FileManager.default
        func isClear(_ folder: URL) -> Bool {
            guard files.fileExists(atPath: folder.path) else { return true }
            // Nil for a file of that name: not a folder to write into.
            guard let contents = try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else { return false }
            return contents.allSatisfy { names.contains($0.lastPathComponent) }
        }
        var folder = chosen, number = 2
        while !isClear(folder) {
            folder = chosen.deletingLastPathComponent().appending(path: "\(chosen.lastPathComponent) \(number)")
            number += 1
        }
        return folder
    }
}
