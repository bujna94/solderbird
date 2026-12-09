import Foundation
import PCBCore
import PCBLibrary

/// What a placed part is, what it does and what it's for, as the inspector
/// and the hover bubbles say it.
struct PartDescription: Equatable {
    /// Reference and value or part number, e.g. "U2 · USBLC6-2SC6".
    var title: String
    /// What it is and does, from the library: "Very low capacitance ESD
    /// protection for USB…".
    var what: String?
    /// Why it's on this board, as Claude said when adding it.
    var why: String?
    /// Its package, e.g. "SOT-23-6"; nil for modules, whose footprint names
    /// say nothing more (and may be a sibling module's).
    var package: String?
    /// What to look it up by: its part number, or the library part's name.
    var lookup: String?
    var datasheet: URL?

    init(_ part: Part, in design: Design, library: PartLibrary) {
        func nonEmpty(_ text: String?) -> String? {
            text.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        let source = library.part(placedAs: part.library, mpn: part.mpn)
        // A package part's name is only its footprint's: no use for looking it up.
        let sourceName = source.flatMap { $0.id.hasPrefix("package@") ? nil : nonEmpty($0.name) }
        lookup = nonEmpty(part.mpn) ?? sourceName
        title = [part.reference, nonEmpty(part.value) ?? lookup].compactMap { $0 }.joined(separator: " · ")
        let sheet = nonEmpty(design.symbol(of: part)?.datasheet) ?? nonEmpty(source?.symbol?.datasheet)
        datasheet = sheet.flatMap { $0.hasPrefix("http") ? URL(string: $0) : nil }
        what = nonEmpty(source.map { DisplayText.summary($0.summary) }) ?? nonEmpty(source?.name)
        why = nonEmpty(part.reason)
        let footprintParts = part.library.footprint.split(separator: ":").map(String.init)
        let isModule = footprintParts.first.map { $0.hasPrefix("RF_Module") || $0.hasPrefix("Module") } ?? false
        package = isModule ? nil : footprintParts.last?.replacingOccurrences(of: "_", with: " ")
        // Nothing better known: what the footprint says about itself.
        if what == nil {
            what = nonEmpty(design.footprint(of: part).map { DisplayText.summary($0.summary) })
        }
    }
}
