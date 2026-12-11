import Foundation
import PCBCore
import PCBLibrary

/// Imports the KiCad libraries in bulk into the extended part pack (see
/// `PartPack`), next to the hand-curated `catalog.json` parts:
///
/// 1. **Symbol parts**: every KiCad symbol that names a default footprint
///    whose pads its pins fit (power flags, graphic, mechanical and simulation
///    libraries, obsolete parts and symbols the curated library already has
///    are left out).
/// 2. **Generic parts**: a generic symbol (resistor, capacitor, LED, diode,
///    `Conn_01x04` …) in every footprint of the passive, LED, diode, switch,
///    connector and terminal-block libraries whose pads match its pins one to
///    one.
///
/// Footprints and symbols the curated library uses are reused exactly, so a
/// design never holds two versions of one footprint id.
struct BulkImport {
    let symbolsRoot: URL
    let footprintsRoot: URL

    private(set) var entries: [PartPack.Entry] = []
    /// One per footprint id; `model` and `height` are filled in by `finish`.
    private(set) var footprints: [Footprint] = []
    private(set) var symbols: [Symbol] = []
    /// STEP model (`<Lib>.3dshapes/<Name>`) per footprint index, for footprints
    /// not taken from the curated library.
    private(set) var stepModels: [Int: (path: String, reference: ModelReference)] = [:]
    /// Footprint indexes taken from the curated library, already finished.
    private var curatedFootprintIndexes: Set<Int> = []
    private(set) var skipped: [String: Int] = [:]

    private var footprintIndex: [String: Int] = [:]
    private var symbolIndex: [String: Int] = [:]
    private var ids: Set<String> = []
    private var nameAndFootprint: Set<String> = []
    private var loadedFootprints: [String: LoadedFootprint?] = [:]

    private let curatedFootprints: [String: Footprint]
    private let curatedSymbols: [String: Symbol]
    private let curatedSymbolIDs: Set<String>
    private let curatedPairs: Set<String>

    init(symbolsRoot: URL, footprintsRoot: URL, curated: [LibraryPart]) {
        self.symbolsRoot = symbolsRoot
        self.footprintsRoot = footprintsRoot
        var footprints: [String: Footprint] = [:]
        var symbols: [String: Symbol] = [:]
        for part in curated {
            footprints[part.footprint.id] = footprints[part.footprint.id] ?? part.footprint
            if let symbol = part.symbol { symbols[symbol.id] = symbols[symbol.id] ?? symbol }
        }
        curatedFootprints = footprints
        curatedSymbols = symbols
        curatedSymbolIDs = Set(symbols.keys)
        curatedPairs = Set(curated.map { "\($0.symbol?.id ?? "")|\($0.footprint.id)" })
    }

    // MARK: - Running

    mutating func run() throws {
        try importSymbolParts()
        let symbolParts = entries.count
        print("  \(symbolParts) symbol parts")
        try importGenericParts()
        let genericParts = entries.count
        print("  \(genericParts - symbolParts) generic parts")
        try importPackageParts()
        print("  \(entries.count - genericParts) package parts")
    }

    private mutating func skip(_ reason: String) {
        skipped[reason, default: 0] += 1
    }

    /// Adds a part; false (and nothing added) for a duplicate id or a second
    /// part with the same name and footprint.
    @discardableResult
    private mutating func add(
        id: String, name: String, summary: String, category: PartCategory, prefix: String,
        keywords: [String], footprint loaded: LoadedFootprint, symbol: Symbol?
    ) -> Bool {
        guard ids.insert(id).inserted else { skip("duplicate id"); return false }
        guard nameAndFootprint.insert("\(name.lowercased())|\(loaded.footprint.id)").inserted else {
            skip("duplicate name on the same footprint")
            return false
        }
        let footprint: Int
        if let existing = footprintIndex[loaded.footprint.id] {
            footprint = existing
        } else {
            footprint = footprints.count
            footprintIndex[loaded.footprint.id] = footprint
            if let curated = curatedFootprints[loaded.footprint.id] {
                footprints.append(curated)
                curatedFootprintIndexes.insert(footprint)
            } else {
                var copy = loaded.footprint
                copy.model = nil
                footprints.append(copy)
                if let model = loaded.model { stepModels[footprint] = model }
            }
        }
        var symbolNumber: Int?
        if let symbol {
            if let existing = symbolIndex[symbol.id] {
                symbolNumber = existing
            } else {
                symbolNumber = symbols.count
                symbolIndex[symbol.id] = symbols.count
                symbols.append(curatedSymbols[symbol.id] ?? symbol)
            }
        }
        var seen: Set<String> = []
        let cleanKeywords = keywords
            .flatMap { $0.lowercased().split(whereSeparator: { $0.isWhitespace || $0 == "," }) }
            .map(String.init)
            .filter { !$0.isEmpty && $0.count <= 40 && seen.insert($0).inserted }
        entries.append(PartPack.Entry(
            id: id,
            name: name,
            summary: summary,
            category: category,
            referencePrefix: prefix,
            keywords: Array(cleanKeywords.prefix(24)),
            footprint: footprint,
            symbol: symbolNumber
        ))
        return true
    }

    // MARK: - Symbol parts

    /// Libraries with nothing to place, or nothing a board needs.
    static let skippedSymbolLibraries: Set<String> = [
        "power", "Simulation_SPICE", "Graphic", "Mechanical", "Auxiliary_Items",
        "4xxx_IEEE", "74xx_IEEE",
    ]

    private mutating func importSymbolParts() throws {
        let libraries = try FileManager.default.contentsOfDirectory(atPath: symbolsRoot.path)
            .filter { $0.hasSuffix(".kicad_symdir") }
            .map { String($0.dropLast(".kicad_symdir".count)) }
            .sorted()
        var withoutFootprint: [(symbol: Symbol, library: String)] = []
        var defaultUses: [String: Int] = [:]
        for library in libraries where !Self.skippedSymbolLibraries.contains(library) {
            for symbol in librarySymbols(library) {
                guard !symbol.isPower else { skip("power symbol"); continue }
                guard !symbol.pins.isEmpty else { skip("no pins"); continue }
                guard !symbol.summary.lowercased().contains("obsolete") else { skip("obsolete"); continue }
                guard !curatedSymbolIDs.contains(symbol.id) else { skip("already curated"); continue }
                if let footprint = symbol.defaultFootprint, footprint.contains(":") {
                    defaultUses[footprint, default: 0] += 1
                    importSymbol(symbol, library: library)
                } else if !Self.genericSymbolLibraries.contains(library) && !symbol.footprintFilters.isEmpty {
                    withoutFootprint.append((symbol, library))
                } else {
                    skip("no default footprint")
                }
            }
        }
        importMultiPackageSymbols(withoutFootprint, packages: defaultUses)
    }

    /// Libraries of generic symbols, which `importGenericParts` pairs with footprints.
    static let genericSymbolLibraries: Set<String> = [
        "Device", "Connector", "Connector_Generic", "Connector_Generic_MountingPin", "Connector_Generic_Shielded",
        "Switch", "Jumper", "Motor",
    ]

    /// Symbols that name no footprint because the part comes in several
    /// packages (LM358, 74HC595, CD4017 …): one part per package, for up to
    /// three of the packages KiCad symbols use most that pass the symbol's
    /// footprint filters and whose pads are exactly its pins.
    private mutating func importMultiPackageSymbols(_ symbols: [(symbol: Symbol, library: String)], packages uses: [String: Int]) {
        // Hand-soldering and socket variants of a package aren't packages of their own.
        let variants = ["LongPads", "Socket", "HandSolder"]
        let pool = uses.keys.sorted { (uses[$0]!, $1) > (uses[$1]!, $0) }.compactMap { id -> (String, Footprint, Set<String>)? in
            guard !variants.contains(where: { id.contains($0) }), let loaded = loadFootprint(id) else { return nil }
            let footprint = curatedFootprints[id] ?? loaded.footprint
            return (id, footprint, Set(footprint.pads.map(\.number).filter { !$0.isEmpty }))
        }
        for (symbol, library) in symbols {
            let pins = Set(symbol.pins.map(\.number))
            let visible = Set(symbol.pins.filter { !$0.hidden }.map(\.number))
            let fitting = pool.filter { id, _, pads in
                visible.isSubset(of: pads) && pads.isSubset(of: pins) && footprintFits(id, symbol: symbol)
            }
            guard !fitting.isEmpty else { skip("no default footprint, no common package fits"); continue }
            let chosen = fitting.prefix(3).map(\.0)
            for id in chosen {
                guard let loaded = loadFootprint(id) else { continue }
                // "DIP-16", or "DIP-16 W10.16mm" when another chosen package is a DIP-16 too.
                func tokens(_ id: String) -> [String] {
                    (id.split(separator: ":").last.map(String.init) ?? id).split(separator: "_").map(String.init)
                }
                let own = tokens(id)
                let shared = chosen.filter { $0 != id && tokens($0).first == own.first }.count > 0
                let package = own.prefix(shared ? 2 : 1).joined(separator: " ")
                add(
                    id: "\(symbol.id)@\(id)",
                    name: "\(symbol.name) \(package)",
                    summary: Self.cleanSummary(symbol.summary),
                    category: Self.category(symbolLibrary: library, footprintLibrary: String(id.prefix { $0 != ":" }), symbol: symbol),
                    prefix: Self.referencePrefix(symbol.referencePrefix),
                    keywords: symbol.keywords + Self.libraryKeywords(library) + Self.aliases(symbol.name, library: library) + [own[0]],
                    footprint: loaded,
                    symbol: symbol
                )
            }
        }
    }

    private mutating func importSymbol(_ symbol: Symbol, library: String) {
        guard let footprintID = symbol.defaultFootprint else { return }
        guard let loaded = loadFootprint(footprintID) else { skip("footprint missing or unreadable"); return }
        let footprint = curatedFootprints[footprintID] ?? loaded.footprint
        guard Self.pinsFit(symbol, footprint) else { skip("pins don't match the footprint's pads"); return }

        let footprintLibrary = String(footprintID.prefix(while: { $0 != ":" }))
        add(
            id: symbol.id,
            name: symbol.name,
            summary: Self.cleanSummary(symbol.summary),
            category: Self.category(symbolLibrary: library, footprintLibrary: footprintLibrary, symbol: symbol),
            prefix: Self.referencePrefix(symbol.referencePrefix),
            keywords: symbol.keywords + Self.libraryKeywords(library) + Self.aliases(symbol.name, library: library),
            footprint: loaded,
            symbol: symbol
        )
    }

    /// Every visible pin has a pad; hidden pins without one are harmless.
    static func pinsFit(_ symbol: Symbol, _ footprint: Footprint) -> Bool {
        let pads = Set(footprint.pads.map(\.number).filter { !$0.isEmpty })
        guard !pads.isEmpty else { return false }
        return symbol.pins.allSatisfy { $0.hidden || pads.contains($0.number) }
    }

    /// A library's symbols, parsed together so derived symbols find their
    /// parents. A library that fails as a whole is retried symbol by symbol.
    private mutating func librarySymbols(_ library: String) -> [Symbol] {
        let folder = symbolsRoot.appending(path: "\(library).kicad_symdir")
        if let symbols = try? KiCadSymbolImporter.symbols(contentsOf: folder) {
            return symbols
        }
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasSuffix(".kicad_sym") }.sorted()
        var texts: [String: String] = [:]
        for file in files {
            texts[String(file.dropLast(".kicad_sym".count))] = try? String(contentsOf: folder.appending(path: file), encoding: .utf8)
        }
        var result: [Symbol] = []
        for name in texts.keys.sorted() {
            var chain: [String] = []
            var next: String? = name
            var seen: Set<String> = []
            while let current = next, seen.insert(current).inserted, let text = texts[current] {
                chain.append(text)
                next = (try? SExpression.parse(text))?.children(named: "symbol").first?.child(named: "extends")?.arguments.first?.text
            }
            if let symbol = (try? KiCadSymbolImporter.symbols(fromFiles: chain, library: library))?.first(where: { $0.name == name }) {
                result.append(symbol)
            } else {
                skip("symbol unreadable")
            }
        }
        return result
    }

    // MARK: - Generic parts

    /// A generic symbol put on every matching footprint of some libraries.
    struct GenericRule {
        var libraries: [String]
        /// fnmatch patterns on the footprint name; any may match.
        var patterns: [String]
        /// The symbol, or nil for `Conn_01xNN` / `Conn_02xNN_Odd_Even` chosen by
        /// the footprint's pin count.
        var symbol: String?
        var kind: String
        var category: PartCategory
        var keywords: [String]
    }

    static let connectorLibraryPrefixes = ["Connector_", "TerminalBlock"]

    static let genericRules: [GenericRule] = [
        GenericRule(libraries: ["Resistor_SMD", "Resistor_THT"], patterns: ["R_*"], symbol: "Device:R", kind: "Resistor", category: .passives, keywords: ["resistor"]),
        GenericRule(libraries: ["Capacitor_SMD", "Capacitor_THT"], patterns: ["C_*"], symbol: "Device:C", kind: "Capacitor", category: .passives, keywords: ["capacitor"]),
        GenericRule(libraries: ["Capacitor_SMD", "Capacitor_THT", "Capacitor_Tantalum_SMD"], patterns: ["CP_*"], symbol: "Device:C_Polarized", kind: "Polarized Capacitor", category: .passives, keywords: ["capacitor", "polarized"]),
        GenericRule(libraries: ["Inductor_SMD", "Inductor_THT", "Inductor_SMD_Wurth", "Inductor_THT_Wurth"], patterns: ["*"], symbol: "Device:L", kind: "Inductor", category: .passives, keywords: ["inductor"]),
        GenericRule(libraries: ["Fuse"], patterns: ["*"], symbol: "Device:Fuse", kind: "Fuse", category: .power, keywords: ["fuse", "protection"]),
        GenericRule(libraries: ["Crystal"], patterns: ["*4Pin*"], symbol: "Device:Crystal_GND24", kind: "Crystal", category: .passives, keywords: ["crystal", "xtal", "clock"]),
        GenericRule(libraries: ["Crystal"], patterns: ["*"], symbol: "Device:Crystal", kind: "Crystal", category: .passives, keywords: ["crystal", "xtal", "clock"]),
        GenericRule(libraries: ["Varistor"], patterns: ["*"], symbol: "Device:Varistor", kind: "Varistor", category: .passives, keywords: ["varistor", "mov", "surge", "protection"]),
        GenericRule(libraries: ["Potentiometer_SMD", "Potentiometer_THT"], patterns: ["*"], symbol: "Device:R_Potentiometer", kind: "Potentiometer", category: .passives, keywords: ["potentiometer", "trimmer", "pot"]),
        GenericRule(libraries: ["Buzzer_Beeper"], patterns: ["*"], symbol: "Device:Buzzer", kind: "Buzzer", category: .other, keywords: ["buzzer", "beeper", "sound"]),
        GenericRule(libraries: ["Battery"], patterns: ["*"], symbol: "Device:Battery_Cell", kind: "Battery Holder", category: .power, keywords: ["battery", "holder", "cell"]),
        GenericRule(libraries: ["LED_SMD", "LED_THT"], patterns: ["*"], symbol: "Device:LED", kind: "LED", category: .leds, keywords: ["led", "indicator"]),
        GenericRule(libraries: ["Diode_SMD", "Diode_THT"], patterns: ["*"], symbol: "Device:D", kind: "Diode", category: .discretes, keywords: ["diode"]),
        GenericRule(libraries: ["Button_Switch_SMD", "Button_Switch_THT"], patterns: ["*"], symbol: "Switch:SW_Push", kind: "Push Button", category: .switches, keywords: ["button", "switch", "push", "tactile"]),
        GenericRule(libraries: ["Button_Switch_SMD", "Button_Switch_THT"], patterns: ["*SPDT*", "*Slide*"], symbol: "Switch:SW_SPDT", kind: "Switch SPDT", category: .switches, keywords: ["switch", "spdt", "slide", "toggle"]),
        // Special-purpose connectors with their own generic symbols, matched
        // through the symbols' footprint filters.
        GenericRule(libraries: ["Connector_USB", "Connector_Card", "Connector_BarrelJack", "Connector_Audio", "Connector_RJ", "Connector_Coaxial", "Connector_Dsub", "Connector_Video", "Connector_SATA_SAS"], patterns: ["*"], symbol: "Connector:*", kind: "", category: .connectors, keywords: ["connector"]),
        // Everything with N pins in a row or two rows.
        GenericRule(libraries: [], patterns: ["*_1x??_*", "*_1x???_*", "*_1x?_*"], symbol: nil, kind: "", category: .connectors, keywords: ["connector"]),
        GenericRule(libraries: [], patterns: ["*_2x??_*", "*_2x?_*"], symbol: nil, kind: "", category: .connectors, keywords: ["connector"]),
    ]

    /// Footprint libraries of no use as parts: drawings, holes, panel tabs.
    static let skippedFootprintLibraries: Set<String> = [
        "Symbol", "Calibration_Scale", "Panelization", "Fiducial", "NetTie", "Heatsink", "RF_Shielding",
        "MountingHole", "Mounting_Wuerth", "TestPoint", "Jumper", "Connector_Wire",
    ]

    /// Every footprint no part uses yet, as a part of its own with a box
    /// symbol of numbered pins: any package, connector or switch KiCad draws
    /// can be placed and wired, even without a symbol made for it.
    private mutating func importPackageParts() throws {
        let libraries = try FileManager.default.contentsOfDirectory(atPath: footprintsRoot.path)
            .filter { $0.hasSuffix(".pretty") }
            .map { String($0.dropLast(".pretty".count)) }
            .filter { !Self.skippedFootprintLibraries.contains($0) }
            .sorted()
        for library in libraries {
            for name in footprintNames(in: library) {
                let id = "\(library):\(name)"
                guard footprintIndex[id] == nil, let loaded = loadFootprint(id) else { continue }
                var numbers: [String] = []
                for pad in loaded.footprint.pads where !pad.number.isEmpty && pad.kind.hasCopper && !numbers.contains(pad.number) {
                    numbers.append(pad.number)
                }
                guard !numbers.isEmpty, numbers.count <= 400 else { skip("package with no or too many pins"); continue }
                let prefix = Self.packagePrefix(library: library)
                let summary = Self.cleanSummary(loaded.footprint.summary.isEmpty ? name.replacingOccurrences(of: "_", with: " ") : loaded.footprint.summary)
                let symbol = SyntheticSymbol.make(
                    id: "simplePCB_Package:\(name)",
                    summary: summary,
                    keywords: loaded.tags,
                    referencePrefix: prefix,
                    footprint: id,
                    pinNames: Dictionary(uniqueKeysWithValues: numbers.map { ($0, $0) }),
                    typeOverrides: [:]
                )
                _ = add(
                    id: "package@\(id)",
                    name: name.replacingOccurrences(of: "_", with: " "),
                    summary: summary,
                    category: Self.packageCategory(library: library),
                    prefix: prefix,
                    keywords: loaded.tags + library.split(separator: "_").map { $0.lowercased() },
                    footprint: loaded,
                    symbol: symbol
                )
            }
        }
    }

    static func packagePrefix(library: String) -> String {
        let table: [(String, String)] = [
            ("Connector", "J"), ("TerminalBlock", "J"), ("Button_Switch", "SW"), ("Crystal", "Y"), ("Oscillator", "Y"),
            ("Inductor", "L"), ("Resistor", "R"), ("Capacitor", "C"), ("LED", "D"), ("Diode", "D"), ("Relay", "K"),
            ("Transformer", "T"), ("Fuse", "F"), ("Buzzer", "BZ"), ("Battery", "BT"), ("Potentiometer", "RV"),
            ("Varistor", "RV"), ("Filter", "FL"), ("Display", "DS"),
        ]
        return table.first { library.hasPrefix($0.0) }?.1 ?? "U"
    }

    static func packageCategory(library: String) -> PartCategory {
        func starts(_ prefixes: String...) -> Bool { prefixes.contains { library.hasPrefix($0) } }
        if starts("RF_Module", "Module") { return .modules }
        if starts("Connector", "TerminalBlock") { return .connectors }
        if starts("Button_Switch", "Relay") { return .switches }
        if starts("LED") { return .leds }
        if starts("Diode", "Package_TO_SOT") { return .discretes }
        if starts("Crystal", "Oscillator", "Inductor", "Resistor", "Capacitor", "Transformer", "Filter", "Fuse", "Varistor", "Potentiometer") { return .passives }
        if starts("Sensor") { return .sensors }
        if starts("Package_", "OptoDevice") { return .ics }
        return .other
    }

    private mutating func importGenericParts() throws {
        let footprintLibraries = try FileManager.default.contentsOfDirectory(atPath: footprintsRoot.path)
            .filter { $0.hasSuffix(".pretty") }
            .map { String($0.dropLast(".pretty".count)) }
            .filter { !Self.skippedFootprintLibraries.contains($0) }
            .sorted()
        let connectorSymbols = librarySymbols("Connector").filter { $0.defaultFootprint == nil && !$0.footprintFilters.isEmpty && !$0.pins.isEmpty }
        let genericConnectors = Dictionary(
            librarySymbols("Connector_Generic").map { ($0.name, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var symbolCache: [String: Symbol] = [:]
        var done: Set<String> = []

        for rule in Self.genericRules {
            let libraries = rule.libraries.isEmpty
                ? footprintLibraries.filter { library in Self.connectorLibraryPrefixes.contains { library.hasPrefix($0) } }
                : rule.libraries.filter(footprintLibraries.contains)
            for library in libraries {
                for name in footprintNames(in: library) where !done.contains("\(library):\(name)") {
                    guard rule.patterns.contains(where: { fnmatch($0, name, 0) == 0 }) else { continue }
                    let id = "\(library):\(name)"
                    guard let loaded = loadFootprint(id) else { continue }
                    let footprint = curatedFootprints[id] ?? loaded.footprint
                    let numbered = Set(footprint.pads.map(\.number).filter { !$0.isEmpty })

                    var symbol: Symbol?
                    switch rule.symbol {
                    case nil:
                        symbol = Self.genericConnector(for: numbered, name: name, among: genericConnectors)
                    case "Connector:*":
                        symbol = connectorSymbols.first { candidate in
                            footprintFits(id, symbol: candidate) && Set(candidate.pins.map(\.number)) == numbered.subtracting(["MP"])
                        }
                    case let symbolID?:
                        if symbolCache[symbolID] == nil {
                            let parts = symbolID.split(separator: ":").map(String.init)
                            symbolCache[symbolID] = librarySymbols(parts[0]).first { $0.name == parts[1] }
                        }
                        if let candidate = symbolCache[symbolID], Set(candidate.pins.map(\.number)) == numbered.subtracting(["MP"]) {
                            symbol = candidate
                        }
                    }
                    guard let symbol else { continue }
                    done.insert(id)
                    guard !curatedPairs.contains("\(symbol.id)|\(id)") else { skip("already curated"); continue }

                    let kind = rule.symbol == nil ? "" : rule.kind.isEmpty ? Self.connectorKind(symbol) : rule.kind
                    add(
                        id: "\(symbol.id)@\(id)",
                        name: Self.genericName(kind: kind, footprintName: name),
                        summary: Self.cleanSummary(footprint.summary.isEmpty ? "\(kind), \(name)" : footprint.summary),
                        category: rule.category,
                        prefix: Self.referencePrefix(symbol.referencePrefix),
                        keywords: rule.keywords + loaded.tags + (rule.symbol == nil ? Self.connectorKeywords(library: library) : []),
                        footprint: loaded,
                        symbol: symbol
                    )
                }
            }
        }
    }

    /// `Conn_01xNN` for pads 1…N in a row, `Conn_02xNN_Odd_Even` for two rows;
    /// other pads (mounting, shield) stay unconnected.
    static func genericConnector(for pads: Set<String>, name: String, among symbols: [String: Symbol]) -> Symbol? {
        let numbers = pads.compactMap { Int($0) }.sorted()
        let count = numbers.count
        guard count > 0, numbers == Array(1...count), pads.count - count <= 4 else { return nil }
        if name.range(of: #"_1x0*\#(count)_"#, options: .regularExpression) != nil {
            return symbols[String(format: "Conn_01x%02d", count)]
        }
        if count.isMultiple(of: 2), name.range(of: #"_2x0*\#(count / 2)_"#, options: .regularExpression) != nil {
            return symbols[String(format: "Conn_02x%02d_Odd_Even", count / 2)]
        }
        return nil
    }

    static func connectorKind(_ symbol: Symbol) -> String {
        symbol.name.replacingOccurrences(of: "_", with: " ")
    }

    static func connectorKeywords(library: String) -> [String] {
        if library.hasPrefix("TerminalBlock") { return ["terminal", "screw", "wire"] }
        if library.contains("PinHeader") { return ["header", "pin"] }
        if library.contains("PinSocket") { return ["socket", "female", "header"] }
        return []
    }

    // MARK: - Footprints

    struct LoadedFootprint {
        var footprint: Footprint
        var tags: [String]
        var model: (path: String, reference: ModelReference)?
    }

    private func footprintNames(in library: String) -> [String] {
        let folder = footprintsRoot.appending(path: "\(library).pretty")
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasSuffix(".kicad_mod") }
            .map { String($0.dropLast(".kicad_mod".count)) }
            .sorted()
    }

    private mutating func loadFootprint(_ id: String) -> LoadedFootprint? {
        if let cached = loadedFootprints[id] { return cached }
        let parts = id.split(separator: ":", maxSplits: 1).map(String.init)
        var result: LoadedFootprint?
        if parts.count == 2 {
            let url = footprintsRoot.appending(path: "\(parts[0]).pretty/\(parts[1]).kicad_mod")
            if let text = try? String(contentsOf: url, encoding: .utf8),
               let footprint = try? KiCadFootprintImporter.footprint(from: text, library: parts[0]),
               footprint.pads.contains(where: { !$0.number.isEmpty }) {
                let tags = (try? SExpression.parse(text))?.child(named: "tags")?.arguments.first?.text?
                    .split(whereSeparator: \.isWhitespace).map(String.init) ?? []
                result = LoadedFootprint(footprint: footprint, tags: tags, model: try? visibleModel(in: text))
            }
        }
        if result == nil { skip("footprint unreadable: \(id)") }
        loadedFootprints[id] = result
        return result
    }

    // MARK: - 3D

    /// For footprints whose model KiCad doesn't publish: the module maker's
    /// model, or a published one of the same body. Returns how many of each.
    mutating func substituteModels(_ siblings: SiblingModels) -> (makers: Int, standIns: Int) {
        var makers = 0, standIns = 0
        for (index, model) in stepModels where !siblings.isPublished(model.path) {
            if let maker = ThirdPartyModels.forFootprints[footprints[index].id] {
                stepModels[index] = (maker, ModelReference(name: modelName(maker)))
                makers += 1
            } else if let standIn = siblings.stand(in: model.path) {
                var reference = model.reference
                reference.name = modelName(standIn)
                stepModels[index] = (standIn, reference)
                standIns += 1
            }
        }
        return (makers, standIns)
    }

    /// STEP models to convert, most useful first: by how many parts share the
    /// footprint, with common hobbyist packages first among equals.
    func meshPriorities() -> [(path: String, uses: Int)] {
        var uses: [Int: Int] = [:]
        for entry in entries { uses[entry.footprint, default: 0] += 1 }
        var best: [String: Int] = [:]
        for (footprint, model) in stepModels {
            let name = footprints[footprint].id.split(separator: ":").last.map(String.init) ?? ""
            let bonus = Self.popularGeneric.contains { fnmatch($0, name, 0) == 0 } ? 4 : 0
            best[model.path] = max(best[model.path] ?? 0, (uses[footprint] ?? 0) + bonus)
        }
        return best.map { (path: $0.key, uses: $0.value) }
            .sorted { $0.uses != $1.uses ? $0.uses > $1.uses : $0.path < $1.path }
    }

    /// Generic footprints hobby boards use most, converted to 3D before others
    /// with as few parts on them.
    static let popularGeneric = [
        "R_0201_*", "R_0402_*", "R_0603_*", "R_0805_*", "R_1206_*", "R_1210_*", "R_2512_*",
        "C_0201_*", "C_0402_*", "C_0603_*", "C_0805_*", "C_1206_*", "C_1210_*", "CP_Elec_*",
        "L_0402_*", "L_0603_*", "L_0805_*", "L_1206_*", "LED_0402_*", "LED_0603_*", "LED_0805_*", "LED_1206_*",
        "LED_D3.0mm", "LED_D5.0mm", "D_SOD-123*", "D_SOD-323*", "D_SMA", "D_SMB", "D_SMC", "D_DO-41*",
        "R_Axial_DIN0207_L6.3mm_D2.5mm_P10.16mm_Horizontal", "R_Axial_DIN0207_L6.3mm_D2.5mm_P7.62mm_Horizontal",
        "C_Disc_D5.0mm_W2.5mm_P5.00mm", "CP_Radial_D5.0mm_P2.00mm", "CP_Radial_D6.3mm_P2.50mm", "CP_Radial_D8.0mm_P3.50mm", "CP_Radial_D10.0mm_P5.00mm",
        "PinHeader_1x??_P2.54mm_Vertical", "PinHeader_2x??_P2.54mm_Vertical", "PinHeader_1x??_P2.54mm_Horizontal",
        "PinSocket_1x??_P2.54mm_Vertical", "PinSocket_2x??_P2.54mm_Vertical",
        "JST_PH_B*B-PH-K_*", "JST_PH_S*B-PH-K_*", "JST_XH_B*B-XH-A_*", "JST_XH_S*B-XH-A_*", "JST_SH_SM*B-SRSS-TB_*", "JST_SH_BM*B-SRSS-TB_*",
        "JST_GH_SM*B-GHS-TB_*", "JST_GH_BM*B-GHS-TBT_*", "JST_ZH_B*B-ZR_*",
        "Molex_PicoBlade_53047-*", "Molex_PicoBlade_53261-*", "Molex_Micro-Fit_3.0_43650-*", "Molex_KK-254_AE-6410-*",
        "TerminalBlock_Phoenix_MKDS-1,5-*-5.08_*", "TerminalBlock_Phoenix_MKDS-1,5-*_P5.00mm_*", "TerminalBlock_Phoenix_PT-1,5-*-3.5-H_*",
        "USB_*", "IDC-Header_2x*_P2.54mm_Vertical", "Crystal_SMD_*", "Crystal_HC49-*", "SW_PUSH_6mm*", "SW_SPST_*",
        "Fuse_0603_*", "Fuse_0805_*", "Fuse_1206_*",
    ]

    /// Orders the parts for the pack: those with a converted 3D model (the
    /// most used packages) first, then by name, so among equally good search
    /// matches the common part comes first.
    mutating func sortEntries() {
        let real = footprints.map { $0.model.map { GeneratedBody(name: $0.name) == nil } ?? false }
        entries.sort { a, b in
            if real[a.footprint] != real[b.footprint] { return real[a.footprint] }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    /// Sets each footprint's 3D model and height: the converted mesh where
    /// there is one, else a generated body sized from the fabrication outline.
    mutating func finish(meshesURL: URL) -> (converted: Int, generated: Int) {
        var converted = 0, generated = 0
        var meshBounds: [String: (min: SIMD3<Float>, max: SIMD3<Float>)?] = [:]
        for index in footprints.indices where !curatedFootprintIndexes.contains(index) {
            if var model = stepModels[index] {
                let name = model.reference.name
                if meshBounds[name] == nil {
                    let data = try? Data(contentsOf: meshesURL.appending(path: "\(name).pcbmesh"))
                    meshBounds[name] = data.flatMap { try? MeshAsset(data: $0) }?.bounds
                }
                let bounds = meshBounds[name] ?? nil
                if let bounds, ThirdPartyModels.isThirdParty(model.path) {
                    model.reference = ThirdPartyModels.fitted(model.reference, bounds: bounds, footprint: footprints[index])
                }
                if let height = bounds.map({ Double($0.max.z) }) {
                    let scaleZ = model.reference.scale.count > 2 ? model.reference.scale[2] : 1
                    let offsetZ = model.reference.offset.count > 2 ? model.reference.offset[2] : 0
                    footprints[index].model = model.reference
                    footprints[index].height = .mm(max(0.1, height * scaleZ + offsetZ))
                    converted += 1
                    continue
                }
            }
            let body = PackageShape.body(for: footprints[index])
            footprints[index].model = ModelReference(name: body.name)
            footprints[index].height = .mm(body.size.z)
            generated += 1
        }
        return (converted, generated)
    }

    // MARK: - Text

    static func referencePrefix(_ prefix: String) -> String {
        let cleaned = prefix.filter { $0.isLetter }
        return cleaned.isEmpty ? "U" : cleaned
    }

    /// The description without links, generator credits or doubled spaces.
    static func cleanSummary(_ text: String) -> String {
        var text = text
        text = text.replacingOccurrences(of: #"\(?\s*(see\s+)?https?://\S+?\s*\)?(?=[\s,;]|$)"#, with: "", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: #",?\s*generated with kicad-footprint-generator.*$"#, with: "", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\s+([,;.)])"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\(\s*\)"#, with: "", options: .regularExpression)
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: " ,;"))
        if text.count > 240 {
            text = String(text.prefix(237)).trimmingCharacters(in: .whitespaces) + "…"
        }
        return text
    }

    /// "Resistor 0603 1608Metric" from "R_0603_1608Metric"; connectors keep
    /// their footprint names, which carry series, pin count and pitch.
    static func genericName(kind: String, footprintName: String) -> String {
        var tokens = footprintName.split(separator: "_").map(String.init)
        let redundant = ["R", "C", "CP", "L", "D", "LED", "Fuse", "Crystal", "RV", "Potentiometer", "Buzzer", "SW", "Battery", "BatteryHolder"]
        if tokens.count > 1, redundant.contains(tokens[0]) { tokens.removeFirst() }
        var name = tokens.joined(separator: " ")
        name = name.replacingOccurrences(of: "PinHeader", with: "Pin Header")
            .replacingOccurrences(of: "PinSocket", with: "Pin Socket")
            .replacingOccurrences(of: "TerminalBlock", with: "Terminal Block")
            .replacingOccurrences(of: "HandSolder", with: "hand solder")
        return kind.isEmpty || name.localizedCaseInsensitiveContains(kind) ? name : "\(kind) \(name)"
    }

    /// Names a part is sold under that KiCad's symbol name leaves out: the
    /// CD/HEF prefixes of 4000-series logic, SN of TI's 74-series.
    static func aliases(_ name: String, library: String) -> [String] {
        switch library {
        case "4xxx": ["cd\(name)", "hef\(name)"]
        case "74xx", "74xGxx": ["sn\(name)"]
        default: []
        }
    }

    /// Search words a library implies but its symbols' keywords often leave out.
    static func libraryKeywords(_ library: String) -> [String] {
        let table: [(String, [String])] = [
            ("Regulator_Linear", ["regulator", "ldo", "linear"]),
            ("Regulator_Switching", ["regulator", "switching", "dc-dc"]),
            ("Regulator_Controller", ["regulator", "controller"]),
            ("Converter_DCDC", ["dc-dc", "converter", "module"]),
            ("Converter_ACDC", ["ac-dc", "converter", "power supply", "module"]),
            ("Amplifier_Operational", ["op-amp", "opamp", "amplifier"]),
            ("Amplifier_", ["amplifier"]),
            ("Transistor_FET", ["transistor", "fet", "mosfet"]),
            ("Transistor_BJT", ["transistor", "bjt"]),
            ("Diode_Bridge", ["rectifier", "bridge"]),
            ("Interface_USB", ["usb"]),
            ("Interface_UART", ["uart", "serial"]),
            ("Interface_CAN_LIN", ["can", "lin", "transceiver"]),
            ("Interface_Ethernet", ["ethernet", "phy"]),
            ("Interface_Expansion", ["io expander", "gpio"]),
            ("Memory_Flash", ["flash", "memory"]),
            ("Memory_EEPROM", ["eeprom", "memory"]),
            ("Memory_RAM", ["ram", "memory"]),
            ("Battery_Management", ["battery"]),
            ("Driver_Motor", ["motor", "driver"]),
            ("Driver_LED", ["led", "driver"]),
            ("Driver_FET", ["gate driver", "driver"]),
            ("Logic_LevelTranslator", ["level shifter", "translator"]),
            ("Isolator", ["isolator", "optocoupler"]),
            ("Relay", ["relay"]),
            ("Sensor", ["sensor"]),
            ("RF_Module", ["module", "wireless", "rf"]),
            ("MCU_Module", ["module", "board"]),
            ("MCU_", ["mcu", "microcontroller"]),
            ("Timer", ["timer"]),
            ("Analog_ADC", ["adc"]),
            ("Analog_DAC", ["dac"]),
            ("Reference_Voltage", ["reference", "vref"]),
            ("Power_Protection", ["protection"]),
            ("74xx", ["logic"]),
            ("74xGxx", ["logic"]),
            ("4xxx", ["logic", "cmos"]),
            ("Display", ["display"]),
            ("Oscillator", ["oscillator", "clock"]),
        ]
        return table.filter { library.hasPrefix($0.0) }.flatMap(\.1)
    }

    static func category(symbolLibrary library: String, footprintLibrary: String, symbol: Symbol) -> PartCategory {
        if ["RF_Module", "Module"].contains(footprintLibrary) || library == "MCU_Module" || library == "RF_Module" { return .modules }
        func starts(_ prefixes: String...) -> Bool { prefixes.contains { library.hasPrefix($0) } }
        if starts("MCU_", "CPU", "FPGA", "CPLD", "DSP_", "GPU", "Logic_Programmable") { return .microcontrollers }
        if starts("Regulator_", "Converter_", "Power_Management", "Power_Protection", "Power_Supervisor", "Battery_Management",
                  "Reference_Voltage", "Reference_Current", "Driver_Motor", "Driver_FET", "Transistor_Power_Module") { return .power }
        if starts("Diode", "Transistor_", "Triac_Thyristor") { return .discretes }
        if starts("LED") { return .leds }
        if starts("Sensor") { return .sensors }
        if starts("Switch", "Relay") { return .switches }
        if starts("Connector") { return .connectors }
        if starts("Filter", "RF_Filter", "Transformer", "Oscillator", "Crystal", "Inductor", "Resistor", "Capacitor") { return .passives }
        if library == "Device" {
            switch referencePrefix(symbol.referencePrefix) {
            case "R", "C", "L", "Y", "FB", "RV", "TH": return .passives
            case "D", "Q": return symbol.name.uppercased().contains("LED") ? .leds : .discretes
            default: return .other
            }
        }
        if starts("Amplifier_", "Analog", "Audio", "Comparator", "Interface", "Isolator", "Logic_", "74xx", "74xGxx", "4xxx",
                  "Memory_", "Timer", "Video", "Driver", "Buffer", "Security", "Potentiometer_Digital", "RF") { return .ics }
        return .other
    }
}

// MARK: - Downloading the libraries

/// Full copies of the KiCad library repositories at a ref, downloaded once as
/// archives into `~/.cache/simplepcb/full/<ref>`.
enum KiCadCheckout {
    static func directory(repository: String, ref: String) async throws -> URL {
        let base = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".cache/simplepcb/full/\(ref)")
        let folder = base.appending(path: "\(repository)-\(ref)")
        if FileManager.default.fileExists(atPath: folder.path) { return folder }
        let archive = base.appending(path: "\(repository)-\(ref).tar.gz")
        print("Downloading \(repository) \(ref)…")
        try await download(URL(string: "https://gitlab.com/kicad/libraries/\(repository)/-/archive/\(ref)/\(repository)-\(ref).tar.gz")!, to: archive)
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-xzf", archive.path, "-C", base.path]
        try tar.run()
        tar.waitUntilExit()
        guard tar.terminationStatus == 0, FileManager.default.fileExists(atPath: folder.path) else {
            throw PipelineError(description: "couldn't unpack \(archive.path)")
        }
        try? FileManager.default.removeItem(at: archive)
        return folder
    }
}
