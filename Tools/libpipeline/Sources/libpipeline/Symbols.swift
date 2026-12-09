import Foundation
import PCBCore
import PCBLibrary

/// Downloads KiCad symbols, checks them against footprints, and builds
/// synthetic symbols for modules KiCad has none for.
enum SymbolSource {
    /// Downloads (or reads from the cache) `<Library>:<Name>` and every symbol
    /// it extends, then imports it.
    ///
    /// The official library is a `.kicad_symdir` folder per library with one
    /// file per symbol, so a derived symbol's parent is a separate file.
    static func kicadSymbol(_ id: String, ref: String, cache: URL) async throws -> Symbol {
        let components = id.split(separator: ":", maxSplits: 1).map(String.init)
        guard components.count == 2, !components[0].isEmpty, !components[1].isEmpty else {
            throw PipelineError(description: "bad symbol id \(id), expected <Library>:<Name>")
        }
        let library = components[0]
        var texts: [String] = []
        var pending: [String] = [components[1]]
        var seen: Set<String> = []
        while let name = pending.popLast() {
            guard seen.insert(name).inserted else { continue }
            let text = try await file(library: library, name: name, ref: ref, cache: cache)
            texts.append(text)
            for node in try SExpression.parse(text).children(named: "symbol") {
                if let parent = node.child(named: "extends")?.arguments.first?.text {
                    pending.append(parent)
                }
            }
        }
        let symbols = try KiCadSymbolImporter.symbols(fromFiles: texts, library: library)
        guard let symbol = symbols.first(where: { $0.id == id }) else {
            throw PipelineError(description: "\(id) isn't in its own file")
        }
        return symbol
    }

    private static func file(library: String, name: String, ref: String, cache: URL) async throws -> String {
        let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
        let remote = URL(string: "https://gitlab.com/kicad/libraries/kicad-symbols/-/raw/\(ref)/\(library).kicad_symdir/\(encoded).kicad_sym")!
        let local = cache.appending(path: "\(library).kicad_symdir/\(name).kicad_sym")
        try await download(remote, to: local)
        return try String(contentsOf: local, encoding: .utf8)
    }

    /// Renames pins by number, for symbols whose names would mislead whoever
    /// wires them (a TVS diode with pins "A1"/"A2" that are really K/A).
    static func renamePins(of symbol: inout Symbol, _ names: [String: String]) throws {
        let numbers = Set(symbol.pins.map(\.number))
        if let unknown = names.keys.sorted().first(where: { !numbers.contains($0) }) {
            throw PipelineError(description: "symbolPinNames: \(symbol.id) has no pin \(unknown)")
        }
        for unit in symbol.units.indices {
            for pin in symbol.units[unit].pins.indices {
                if let name = names[symbol.units[unit].pins[pin].number] {
                    symbol.units[unit].pins[pin].name = name
                }
            }
        }
    }
}

/// How a symbol's pins line up with a footprint's pads.
struct SymbolCheck {
    /// Visible pins whose number no pad has. Any of these means the symbol
    /// can't be used with the footprint.
    var missingPads: [SymbolPin] = []
    /// Hidden pins whose number no pad has, e.g. a hidden NC pin. Harmless.
    var hiddenWithoutPad: [SymbolPin] = []
    /// Numbered pads no pin connects to, e.g. a barrel jack's switch contact.
    var padsWithoutPin: [String] = []

    init(symbol: Symbol, footprint: Footprint) {
        let padNumbers = Set(footprint.pads.map(\.number).filter { !$0.isEmpty })
        for pin in symbol.pins where !padNumbers.contains(pin.number) {
            if pin.hidden {
                hiddenWithoutPad.append(pin)
            } else {
                missingPads.append(pin)
            }
        }
        let pinNumbers = Set(symbol.pins.map(\.number))
        padsWithoutPin = padNumbers.subtracting(pinNumbers).sorted { (Int($0) ?? .max, $0) < (Int($1) ?? .max, $1) }
    }

    var isValid: Bool { missingPads.isEmpty }

    static func describe(_ pins: [SymbolPin]) -> String {
        pins.map { $0.name.isEmpty ? $0.number : "\($0.number) (\($0.name))" }.joined(separator: ", ")
    }
}

/// Whether a footprint is the one a symbol suggests or passes its filters.
func footprintFits(_ footprintID: String, symbol: Symbol) -> Bool {
    if symbol.defaultFootprint == footprintID { return true }
    let name = footprintID.split(separator: ":", maxSplits: 1).last.map(String.init) ?? footprintID
    return symbol.footprintFilters.contains { filter in
        // A filter is matched against the bare name unless it names a library.
        let subject = filter.contains(":") ? footprintID : name
        return fnmatch(filter, subject, 0) == 0
    }
}

/// Builds a box symbol for a module from its pin names, for modules KiCad has
/// no symbol for (Compute Modules, the StepStick socket).
///
/// Pins are split in pad order: the first half down the left edge, the rest
/// down the right, so a 2 × 8 StepStick reads like the board seen from above
/// and a Compute Module shows one connector per side.
enum SyntheticSymbol {
    static let pitch = 2.54
    static let pinLength = 2.54

    static func make(
        id: String,
        summary: String,
        keywords: [String],
        referencePrefix: String,
        footprint: String,
        pinNames: [String: String],
        typeOverrides: [String: SymbolPin.ElectricalType]
    ) -> Symbol {
        let numbers = pinNames.keys.sorted { (Int($0) ?? .max, $0) < (Int($1) ?? .max, $1) }
        let leftCount = (numbers.count + 1) / 2
        let left = Array(numbers.prefix(leftCount)), right = Array(numbers.dropFirst(leftCount))

        // Width from the longest names, assuming about 1 mm per character at
        // the default 1.27 mm text size, rounded to keep pin ends on the grid.
        let longest = { (side: [String]) in side.map { pinNames[$0]!.count }.max() ?? 0 }
        let textWidth = Double(longest(left) + longest(right)) * 1.0 + 2 * 0.508 + 2.54
        let halfWidth = max(5.08, (textWidth / 2 / pitch).rounded(.up) * pitch)
        let rows = max(left.count, right.count)
        let top = Double((rows - 1) / 2) * pitch

        func y(_ row: Int) -> Double { top - Double(row) * pitch }
        func pin(_ number: String, row: Int, onLeft: Bool) -> SymbolPin {
            let name = pinNames[number]!
            return SymbolPin(
                number: number,
                name: name,
                electricalType: typeOverrides[name] ?? electricalType(forPinNamed: name),
                position: .mm(onLeft ? -halfWidth - pinLength : halfWidth + pinLength, y(row)),
                orientation: onLeft ? .right : .left,
                length: .mm(pinLength)
            )
        }

        let pins = left.enumerated().map { pin($1, row: $0, onLeft: true) }
            + right.enumerated().map { pin($1, row: $0, onLeft: false) }
        let body = SymbolGraphic(
            shape: .rectangle(Rect(.mm(-halfWidth, top + pitch), .mm(halfWidth, y(rows - 1) - pitch))),
            strokeWidth: .mm(0.254),
            fill: .background
        )
        return Symbol(
            id: id,
            summary: summary,
            keywords: keywords,
            defaultFootprint: footprint,
            referencePrefix: referencePrefix,
            units: [SymbolUnit(number: 1, graphics: [body], pins: pins)]
        )
    }

    /// A pin's electrical type guessed from its name. Rails into the module
    /// are power inputs; anything not recognized is bidirectional, the type
    /// the electrical rule check accepts on any net.
    static func electricalType(forPinNamed name: String) -> SymbolPin.ElectricalType {
        let upper = name.uppercased()
        switch upper {
        case "GND", "AGND", "VSS":
            return .powerIn
        case "5V", "+5V", "VDD", "VCC", "VIN", "VMOT", "VBAT", "3V3", "+3V3", "GPIO_VREF":
            return .powerIn
        case "NC", "RESERVED":
            return .noConnect
        default:
            return .bidirectional
        }
    }
}
