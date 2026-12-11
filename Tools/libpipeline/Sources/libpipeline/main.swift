import Foundation
import PCBCore
import PCBLibrary

/// Builds the app's bundled parts library from `catalog.json`:
///
/// 1. downloads each listed KiCad footprint (cached),
/// 2. imports it, or composes a module footprint from several (see
///    `ModuleSpec`),
/// 3. converts its STEP model to a `.pcbmesh` with `Tools/stepconvert`, or
///    generates a box model for modules,
/// 4. records the model's height for 3D collision checks,
/// 5. attaches the entry's KiCad symbol (downloaded and cached like
///    footprints) if its pins match the footprint's pads, or generates a box
///    symbol from a module's pin names,
/// 6. writes `library.json`, `Meshes/` and `ATTRIBUTION.md`.
///
/// Usage, from the repository root:
///
///     make -C Tools/stepconvert
///     swift run --package-path Tools/libpipeline libpipeline
///
/// Options: `--catalog <file>`, `--output <dir>`, `--kicad-ref <branch or tag>`
/// for the curated parts; `--bulk-ref <tag>` for the extended parts (see
/// `BulkImport`), `--mesh-budget <MB>` for how much converted 3D they may add,
/// `--largest-mesh <MB>` for the biggest single model, `--jobs <n>` for
/// parallel STEP conversions, and `--no-bulk` to rebuild only
/// the curated parts and leave the extended pack as it is.
///
/// `--search <query>…` instead searches the built library (see `searchTool`).

let arguments = CommandLine.arguments
func option(_ name: String, default value: String) -> String {
    guard let index = arguments.firstIndex(of: name), arguments.indices.contains(index + 1) else { return value }
    return arguments[index + 1]
}

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let catalogURL = URL(fileURLWithPath: option("--catalog", default: "Tools/libpipeline/catalog.json"), relativeTo: root)
let outputURL = URL(fileURLWithPath: option("--output", default: "Packages/PCBKit/Sources/PCBLibrary/Resources"), relativeTo: root)
let kicadRef = option("--kicad-ref", default: "master")
let bulkRef = option("--bulk-ref", default: "10.0.8")
let meshBudget = (Double(option("--mesh-budget", default: "45")) ?? 45) * 1_000_000
/// Compressed meshes bigger than this (BGAs with hundreds of balls nobody
/// sees) get a generated body instead.
/// The biggest compressed mesh a part may bring, in bytes (`--largest-mesh <MB>`).
let largestMesh = Int((Double(option("--largest-mesh", default: "0.6")) ?? 0.6) * 1_000_000)
let jobs = max(1, Int(option("--jobs", default: "6")) ?? 6)
let buildsBulk = !arguments.contains("--no-bulk")
let cacheURL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".cache/simplepcb/kicad-footprints/\(kicadRef)")
let symbolCacheURL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".cache/simplepcb/kicad-symbols/\(kicadRef)")
let convertScript = root.appending(path: "Tools/stepconvert/convert-all.sh")

func download(_ remote: URL, to local: URL) async throws {
    if FileManager.default.fileExists(atPath: local.path) { return }
    let (data, response) = try await URLSession.shared.data(from: remote)
    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
        throw PipelineError(description: "HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0) for \(remote.absoluteString)")
    }
    try FileManager.default.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: local)
}

/// Downloads (or reads from the cache) and imports `<Library>/<Footprint>`.
func kicadFootprint(_ path: String) async throws -> (footprint: Footprint, text: String) {
    let components = path.split(separator: "/", maxSplits: 1).map(String.init)
    guard components.count == 2 else {
        throw PipelineError(description: "bad kicad path \(path)")
    }
    let (library, name) = (components[0], components[1])
    let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
    let remote = URL(string: "https://gitlab.com/kicad/libraries/kicad-footprints/-/raw/\(kicadRef)/\(library).pretty/\(encoded).kicad_mod")!
    let local = cacheURL.appending(path: "\(library).pretty/\(name).kicad_mod")
    try await download(remote, to: local)
    let text = try String(contentsOf: local, encoding: .utf8)
    return (try KiCadFootprintImporter.footprint(from: text, library: library), text)
}

/// The footprint's first 3D model that isn't hidden: its `<Lib>.3dshapes/<Name>`
/// path for `convert-all.sh`, and its placement.
///
/// The importer takes the first model whatever its visibility, but footprints
/// such as the Raspberry Pi Pico list several variants and show only one.
func visibleModel(in text: String) throws -> (path: String, reference: ModelReference)? {
    let root = try SExpression.parse(text)
    for node in root.children(named: "model") {
        // `(hide yes)` since KiCad 8, a bare `hide` before.
        if node.child(named: "hide")?.arguments.first?.text == "yes" || node.hasFlag("hide") { continue }
        guard let file = node.arguments.first?.text else { continue }
        let components = file.split(whereSeparator: { $0 == "/" || $0 == "\\" })
        guard components.count >= 2 else { continue }
        let name = components[components.count - 1].split(separator: ".").dropLast().joined(separator: ".")

        func xyz(_ key: String) -> [Double]? {
            guard let values = node.child(named: key)?.child(named: "xyz")?.arguments.compactMap(\.number), values.count == 3 else { return nil }
            return values
        }
        // Same conventions as `KiCadFootprintImporter`: KiCad 5's `at` is in inches.
        let reference = ModelReference(
            name: name,
            offset: xyz("offset") ?? xyz("at").map { $0.map { $0 * 25.4 } } ?? [0, 0, 0],
            rotation: xyz("rotate") ?? [0, 0, 0],
            scale: xyz("scale") ?? [1, 1, 1]
        )
        return ("\(components[components.count - 2])/\(name)", reference)
    }
    return nil
}

/// Pin names from the entry and its sidecar file, checked against the pads.
func pinNames(for entry: CatalogEntry, footprint: Footprint) throws -> [String: String] {
    var names = entry.pinNames ?? [:]
    if let file = entry.pinNamesFile {
        let url = URL(fileURLWithPath: file, relativeTo: catalogURL.deletingLastPathComponent())
        let sidecar = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: url))
        names.merge(sidecar) { inline, _ in inline }
    }
    let padNumbers = Set(footprint.pads.map(\.number))
    if let unknown = names.keys.first(where: { !padNumbers.contains($0) }) {
        throw PipelineError(description: "pin name for pad \(unknown), which the footprint doesn't have")
    }
    return names
}

/// The entry's symbol: imported from KiCad, or generated from its pin names.
/// Nil, with a warning, when the KiCad symbol doesn't fit the footprint.
func symbol(for entry: CatalogEntry, footprint: Footprint, warnings: inout [String]) async throws -> Symbol? {
    let names = try pinNames(for: entry, footprint: footprint)
    if entry.symbol != nil && !names.isEmpty {
        throw PipelineError(description: "give either `symbol` or pin names, not both")
    }
    if !names.isEmpty {
        var types: [String: SymbolPin.ElectricalType] = [:]
        for (name, raw) in entry.pinTypes ?? [:] {
            guard let type = SymbolPin.ElectricalType(rawValue: raw) else {
                throw PipelineError(description: "pinTypes: unknown electrical type \(raw)")
            }
            guard names.values.contains(name) else {
                throw PipelineError(description: "pinTypes: no pin is named \(name)")
            }
            types[name] = type
        }
        return SyntheticSymbol.make(
            id: "simplePCB_Module:\(entry.id)",
            summary: entry.summary,
            keywords: entry.keywords ?? [],
            referencePrefix: entry.prefix,
            footprint: footprint.id,
            pinNames: names,
            typeOverrides: types
        )
    }
    guard let id = entry.symbol else { return nil }

    var symbol = try await SymbolSource.kicadSymbol(id, ref: kicadRef, cache: symbolCacheURL)
    if let renames = entry.symbolPinNames {
        try SymbolSource.renamePins(of: &symbol, renames)
    }
    let check = SymbolCheck(symbol: symbol, footprint: footprint)
    guard check.isValid else {
        warnings.append("\(entry.id): \(id) NOT attached; pins without a pad on \(footprint.id): \(SymbolCheck.describe(check.missingPads))")
        return nil
    }
    if !check.hiddenWithoutPad.isEmpty {
        print("    note: \(entry.id): \(id) hidden pins without a pad: \(SymbolCheck.describe(check.hiddenWithoutPad))")
    }
    if !check.padsWithoutPin.isEmpty {
        print("    note: \(entry.id): pads with no \(id) pin: \(check.padsWithoutPin.joined(separator: ", "))")
    }
    if !footprintFits(footprint.id, symbol: symbol) {
        print("    note: \(entry.id): \(footprint.id) is neither \(id)'s default footprint nor matches its filters")
    }
    return symbol
}

func run() async throws {
    let catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: catalogURL))
    print("Catalog: \(catalog.parts.count) parts")

    var parts: [LibraryPart] = []
    var stepModels: Set<String> = []
    var generatedModels: [GeneratedModel] = []
    var failures: [String] = []
    var warnings: [String] = []

    for entry in catalog.parts {
        do {
            var footprint: Footprint
            var stepModel: String?
            if let spec = entry.module, !(spec.components ?? []).isEmpty || !(spec.pads ?? []).isEmpty {
                guard spec.outline != nil else {
                    throw PipelineError(description: "a composed module needs an outline for its courtyard")
                }
                footprint = Footprint(id: spec.footprintName ?? "simplePCB_Module:\(entry.id)", summary: spec.description ?? entry.summary)
                for component in spec.components ?? [] {
                    let placed = try ModuleBuilder.place(try await kicadFootprint(component.kicad).footprint, as: component)
                    footprint.pads += placed.pads
                    footprint.graphics += placed.graphics
                }
                footprint.pads += try ModuleBuilder.pads(spec.pads ?? [], module: entry.id)
            } else {
                guard let kicad = entry.kicad else {
                    throw PipelineError(description: "needs `kicad` or `module.components`")
                }
                let (imported, text) = try await kicadFootprint(kicad)
                footprint = imported
                footprint.model = nil
                if let model = try visibleModel(in: text) {
                    footprint.model = model.reference
                    stepModel = model.path
                }
                if let replacement = entry.model {
                    guard replacement.contains(".3dshapes/"), let name = replacement.split(separator: "/").last.map(String.init) else {
                        throw PipelineError(description: "model \(replacement): expected <Lib>.3dshapes/<Name>")
                    }
                    // Keeps the footprint's placement of its own model.
                    footprint.model = footprint.model ?? ModelReference(name: name)
                    footprint.model?.name = name
                    stepModel = replacement
                }
            }

            if let spec = entry.module {
                try ModuleBuilder.decorate(&footprint, with: spec)
                if let generated = spec.generatedModel {
                    footprint.model = ModelReference(name: generated.name)
                    generatedModels.append(generated)
                    stepModel = nil
                }
            }
            if let stepModel {
                stepModels.insert(stepModel)
            }

            parts.append(LibraryPart(
                id: entry.id,
                name: entry.name,
                summary: entry.summary,
                category: entry.category,
                keywords: entry.keywords ?? [],
                referencePrefix: entry.prefix,
                footprint: footprint,
                mpn: entry.mpn,
                manufacturer: entry.manufacturer,
                value: entry.value,
                symbol: try await symbol(for: entry, footprint: footprint, warnings: &warnings)
            ))
            print("  ✓ \(entry.id)")
        } catch {
            failures.append("\(entry.id): \(error)")
            print("  ✗ \(entry.id): \(error)")
        }
    }

    // Convert 3D models.
    let meshesURL = outputURL.appending(path: "Meshes")
    try FileManager.default.createDirectory(at: meshesURL, withIntermediateDirectories: true)
    let listURL = FileManager.default.temporaryDirectory.appending(path: "libpipeline-models.txt")
    try stepModels.sorted().joined(separator: "\n").write(to: listURL, atomically: true, encoding: .utf8)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/bash")
    process.arguments = [convertScript.path, listURL.path, meshesURL.path]
    process.environment = ProcessInfo.processInfo.environment.merging(["KICAD_3D_REF": kicadRef, "ESPRESSIF_REF": ThirdPartyModels.espressifRef]) { $1 }
    try process.run()
    process.waitUntilExit()
    // Not fatal: a few footprints name STEP models kicad-packages3D doesn't
    // publish, and those parts still work with a placeholder body.
    if process.terminationStatus != 0 {
        let failed = (try? String(contentsOf: meshesURL.appending(path: "failed.txt"), encoding: .utf8))?
            .split(separator: "\n").map(String.init) ?? []
        warnings.append("3D models missing, shown as a placeholder body: \(failed.isEmpty ? "see log" : failed.joined(separator: ", "))")
    }
    try? FileManager.default.removeItem(at: meshesURL.appending(path: "failed.txt"))

    let thirdPartyNames = Set(stepModels.filter(ThirdPartyModels.isThirdParty).map(modelName))

    // Generated models are cheap, so always rebuild them.
    for model in generatedModels {
        let mesh = try MeshGenerator.mesh(for: model, materials: catalog.materials ?? [:])
        try mesh.encoded().write(to: meshesURL.appending(path: "\(model.name).pcbmesh"))
    }

    // Attach meshes and heights; drop model references whose mesh is missing.
    for index in parts.indices {
        guard var model = parts[index].footprint.model else { continue }
        let meshURL = meshesURL.appending(path: "\(model.name).pcbmesh")
        guard let data = try? Data(contentsOf: meshURL), let mesh = try? MeshAsset(data: data), let bounds = mesh.bounds else {
            parts[index].footprint.model = nil
            continue
        }
        if thirdPartyNames.contains(model.name) {
            model = ThirdPartyModels.fitted(model, bounds: bounds, footprint: parts[index].footprint)
            parts[index].footprint.model = model
        }
        let scaleZ = model.scale.count > 2 ? model.scale[2] : 1
        let offsetZ = model.offset.count > 2 ? model.offset[2] : 0
        parts[index].footprint.height = .mm(max(0, Double(bounds.max.z) * scaleZ + offsetZ))
    }

    var used = Set(parts.compactMap { $0.footprint.model?.name })
    let packURL = outputURL.appending(path: "Parts")
    if buildsBulk {
        used.formUnion(try await buildBulk(curated: parts, meshesURL: meshesURL, packURL: packURL))
    } else if let pack = try? PartPack(directory: packURL) {
        // Keep the meshes the existing pack uses.
        for index in pack.footprintIDs.indices {
            if let name = try? pack.footprint(at: index).model?.name { used.insert(name) }
        }
    }

    // Remove meshes no part uses (e.g. from an older catalog); compress the rest.
    for file in (try? FileManager.default.contentsOfDirectory(atPath: meshesURL.path)) ?? [] where file.hasSuffix(".pcbmesh") {
        if !used.contains(String(file.dropLast(".pcbmesh".count))) {
            try? FileManager.default.removeItem(at: meshesURL.appending(path: file))
        } else {
            compressMesh(at: meshesURL.appending(path: file))
        }
    }

    let order = Dictionary(uniqueKeysWithValues: PartCategory.allCases.enumerated().map { ($1, $0) })
    parts.sort { (order[$0.category]!, $0.name) < (order[$1.category]!, $1.name) }

    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    try encoder.encode(parts).write(to: outputURL.appending(path: "library.json"))
    try attribution(kicadRef: kicadRef, bulkRef: bulkRef).write(to: outputURL.appending(path: "ATTRIBUTION.md"), atomically: true, encoding: .utf8)
    try? FileManager.default.removeItem(at: outputURL.appending(path: ".gitkeep"))

    print("Wrote \(parts.count) curated parts (\(parts.filter { $0.symbol != nil }.count) with symbols); \(used.filter { GeneratedBody(name: $0) == nil }.count) meshes in \(outputURL.path)")
    if !warnings.isEmpty {
        print("Warnings:\n" + warnings.map { "  \($0)" }.joined(separator: "\n"))
    }
    if !failures.isEmpty {
        print("Failures:\n" + failures.map { "  \($0)" }.joined(separator: "\n"))
        throw PipelineError(description: "\(failures.count) parts failed")
    }
}

/// Imports the extended parts, converts the 3D models of the most used
/// footprints within the mesh budget, and writes the part pack. Returns the
/// mesh names the pack uses.
func buildBulk(curated: [LibraryPart], meshesURL: URL, packURL: URL) async throws -> Set<String> {
    let symbolsRoot = try await KiCadCheckout.directory(repository: "kicad-symbols", ref: bulkRef)
    let footprintsRoot = try await KiCadCheckout.directory(repository: "kicad-footprints", ref: bulkRef)
    print("Extended parts from KiCad \(bulkRef)…")
    var bulk = BulkImport(symbolsRoot: symbolsRoot, footprintsRoot: footprintsRoot, curated: curated)
    try bulk.run()
    // Models KiCad doesn't publish: the module maker's, or a same-body one.
    let siblings = SiblingModels(root: FileManager.default.homeDirectoryForCurrentUser.appending(path: ".cache/simplepcb/kicad-packages3D-\(bulkRef)"))
    if !siblings.isEmpty {
        let (makers, standIns) = bulk.substituteModels(siblings)
        print("  3D stand-ins: \(makers) from the module maker, \(standIns) of the same body")
    }
    print("  skipped: " + bulk.skipped.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))

    // Convert STEP models, most shared footprints first, until the budget is
    // spent. Models the curated parts use already are free.
    let curatedMeshes = Set(curated.compactMap { $0.footprint.model?.name })
    var spent = 0.0
    var chosen: Set<String> = []
    // Models kicad-packages3D doesn't publish, that don't convert or that are
    // too big, remembered so a rebuild doesn't try them again. Delete the
    // file to retry them.
    let unavailableURL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".cache/simplepcb/kicad-packages3D-\(bulkRef)/unavailable.txt")
    var unavailable = Set(((try? String(contentsOf: unavailableURL, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init))
    var pending = bulk.meshPriorities().filter { !unavailable.contains($0.path) }[...]
    budget: while !pending.isEmpty {
        let batch = Array(pending.prefix(jobs * 12))
        pending = pending.dropFirst(batch.count)
        let missing = batch.filter { !FileManager.default.fileExists(atPath: meshesURL.appending(path: "\(modelName($0.path)).pcbmesh").path) }
        try convert(missing.map(\.path), into: meshesURL)
        for model in batch {
            let name = modelName(model.path)
            guard !curatedMeshes.contains(name) else { continue }
            let url = meshesURL.appending(path: "\(name).pcbmesh")
            guard let size = compressMesh(at: url) else {
                unavailable.insert(model.path)
                continue
            }
            guard size <= largestMesh else {
                try? FileManager.default.removeItem(at: url)
                unavailable.insert(model.path)
                continue
            }
            if spent + Double(size) > meshBudget { break budget }
            spent += Double(size)
            chosen.insert(name)
        }
        print("  3D: \(chosen.count) models, \(String(format: "%.1f", spent / 1_000_000)) MB")
    }
    try? unavailable.sorted().joined(separator: "\n").write(to: unavailableURL, atomically: true, encoding: .utf8)
    // Drop what the budget didn't reach, so `finish` gives those a generated body.
    for file in (try? FileManager.default.contentsOfDirectory(atPath: meshesURL.path)) ?? [] where file.hasSuffix(".pcbmesh") {
        let name = String(file.dropLast(".pcbmesh".count))
        if !chosen.contains(name) && !curatedMeshes.contains(name) {
            try? FileManager.default.removeItem(at: meshesURL.appending(path: file))
        }
    }

    let (converted, generated) = bulk.finish(meshesURL: meshesURL)
    bulk.sortEntries()
    try PartPack.write(entries: bulk.entries, footprints: bulk.footprints, symbols: bulk.symbols, to: packURL)
    let withModel = bulk.entries.filter { entry in bulk.footprints[entry.footprint].model.map { GeneratedBody(name: $0.name) == nil } ?? false }.count
    print("Wrote \(bulk.entries.count) extended parts, \(bulk.footprints.count) footprints (\(converted) with a converted 3D model, \(generated) with a generated body), \(bulk.symbols.count) symbols; \(String(format: "%.1f", spent / 1_000_000)) MB of new meshes; \(withModel) parts (\(withModel * 100 / max(1, bulk.entries.count))%) show a real 3D model")

    // Read the pack back and check every part, as the app will use it.
    let pack = try PartPack(directory: packURL)
    var problems: [String] = []
    for part in pack.parts() {
        let footprint = part.footprint
        if footprint.id != part.footprintID || footprint.pads.isEmpty { problems.append("\(part.id): footprint didn't decode") }
        if let symbol = part.symbol {
            let pads = Set(footprint.pads.map(\.number))
            if let pin = symbol.pins.first(where: { !$0.hidden && !pads.contains($0.number) }) {
                problems.append("\(part.id): pin \(pin.number) has no pad")
            }
        } else {
            problems.append("\(part.id): no symbol")
        }
        if let model = footprint.model, GeneratedBody(name: model.name) == nil,
           !FileManager.default.fileExists(atPath: meshesURL.appending(path: "\(model.name).pcbmesh").path) {
            problems.append("\(part.id): mesh \(model.name) missing")
        }
        if footprint.height <= .zero { problems.append("\(part.id): no height") }
    }
    guard problems.isEmpty else {
        throw PipelineError(description: "the extended pack has problems:\n" + problems.prefix(20).joined(separator: "\n"))
    }
    return Set(bulk.footprints.compactMap { $0.model?.name })
}

/// Compresses a mesh file in place if it isn't yet; returns its size, or nil
/// when it's missing or unreadable.
@discardableResult
func compressMesh(at url: URL) -> Int? {
    guard let data = try? Data(contentsOf: url), let mesh = try? MeshAsset(data: data) else { return nil }
    if data.prefix(4) == Data("PCBM".utf8) {
        guard let compressed = try? mesh.compressedEncoding(), (try? compressed.write(to: url)) != nil else { return nil }
        return compressed.count
    }
    return data.count
}

func modelName(_ path: String) -> String {
    String(path.split(separator: "/").last ?? "")
}

/// Runs `convert-all.sh` on `paths`, split across `jobs` processes. Failed
/// downloads or conversions just leave those footprints a generated body.
func convert(_ paths: [String], into meshesURL: URL) throws {
    guard !paths.isEmpty else { return }
    let size = (paths.count + jobs - 1) / jobs
    let chunks = stride(from: 0, to: paths.count, by: size).map { Array(paths[$0..<min(paths.count, $0 + size)]) }
    var processes: [Process] = []
    for (number, chunk) in chunks.enumerated() {
        let listURL = FileManager.default.temporaryDirectory.appending(path: "libpipeline-bulk-\(number).txt")
        try chunk.joined(separator: "\n").write(to: listURL, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [convertScript.path, listURL.path, meshesURL.path]
        process.environment = ProcessInfo.processInfo.environment.merging([
            "KICAD_3D_REF": bulkRef,
            "ESPRESSIF_REF": ThirdPartyModels.espressifRef,
            "CACHE_DIR": FileManager.default.homeDirectoryForCurrentUser.appending(path: ".cache/simplepcb/kicad-packages3D-\(bulkRef)").path,
        ]) { $1 }
        process.standardError = FileHandle.nullDevice
        try process.run()
        processes.append(process)
    }
    for process in processes { process.waitUntilExit() }
    try? FileManager.default.removeItem(at: meshesURL.appending(path: "failed.txt"))
}

func attribution(kicadRef: String, bulkRef: String) -> String {
    """
    # Parts library attribution

    The footprints, schematic symbols and 3D models in this folder are derived
    from the KiCad libraries (https://gitlab.com/kicad/libraries:
    kicad-footprints, kicad-symbols and kicad-packages3D) by the KiCad Libraries
    Team and contributors: the curated parts (`library.json`) and their meshes
    from the `\(kicadRef)` branch, the extended parts (`Parts/`) and the meshes
    only they use from the `\(bulkRef)` release tag.

    They are licensed under the Creative Commons CC-BY-SA 4.0 License, with the
    following exception:

    > To the extent that the creation of electronic designs that use 'Licensed
    > Material' can be considered to be 'Adapted Material', then the copyright
    > holder waives article 3 of the license with respect to these designs and
    > any generated files which use data provided as part of the 'Licensed
    > Material'.

    Footprints and symbols were converted to simplePCB's format by
    `Tools/libpipeline`, and STEP models to meshes by `Tools/stepconvert`.

    A few ESP32 modules KiCad has no 3D model of use Espressif's own
    (https://github.com/espressif/kicad-libraries, `espressif.3dshapes`, at
    commit \(ThirdPartyModels.espressifRef.prefix(12))), under the same CC-BY-SA 4.0
    licence and exception; the extended parts whose footprint's model isn't
    published but differs from a published one only in its exposed pad or
    thermal vias use that one.

    A few
    symbols have pins renamed for clarity (e.g. a TVS diode's "A1"/"A2" to
    "K"/"A"), and a few parts use a STEP model of the same package body where
    their footprint's own model isn't published; `Tools/libpipeline/catalog.json`
    lists each change (`symbolPinNames`, `model`). The converted library is
    distributed under the same CC-BY-SA 4.0 license with the same exception.
    Full license: https://creativecommons.org/licenses/by-sa/4.0/legalcode

    ## Extended parts

    `Parts/` holds every KiCad symbol whose pins fit its default footprint, and
    generic symbols (resistor, capacitor, LED, `Conn_01xNN` …) paired with each
    matching footprint of the passive, LED, diode, switch, connector and
    terminal-block libraries. Names, summaries and keywords are taken from the
    KiCad symbols and footprints (links and generator credits removed, a few
    search words added per library). Only the most widely used footprints carry
    a mesh converted from their KiCad STEP model; the others show a plain box
    (mesh names starting `simplePCB_Body:`) sized from the footprint's
    fabrication outline and generated by simplePCB, not derived from any CAD
    model.

    ## Modules

    Module footprints (category "modules", ids starting with
    `simplePCB_Module:`) are composed by `Tools/libpipeline` from the KiCad
    footprints above (e.g. `Connector_Hirose_DF40`, `Connector_PinSocket_2.54mm`),
    placed at positions taken from the manufacturers' published mechanical
    dimensions (Raspberry Pi Compute Module 4 and 5 datasheets; Pololu's A4988
    carrier dimension diagram). No Raspberry Pi design files are included.
    Pin names come from the same datasheets and pinout pages; the box symbols
    for these modules (ids starting with `simplePCB_Module:`) are generated
    from them by `Tools/libpipeline`.

    Hobby modules and breakout boards (charger, regulator, radio, display and
    sensor modules, dev boards) are footprints for soldering the module onto a
    carrier board. Their pad and hole positions and pin names were measured
    from published mechanical drawings, datasheets and open hardware design
    files (manufacturers' documentation, open KiCad and Fritzing libraries),
    cross-checked where two sources were available; each footprint's
    description in `catalog.json` names its sources. Only the dimensions are
    used; no third-party footprint files are included.

    Meshes for modules (`*_Generated.pcbmesh`) are simple box models generated
    by `Tools/libpipeline` from `catalog.json`; they are not derived from any
    vendor CAD model.

    """
}

/// `libpipeline --search "LM358" "JST PH" …` searches the built library and
/// prints the best matches with timings, for checking search quality.
func searchTool(_ queries: [String]) throws {
    let clock = ContinuousClock()
    var started = clock.now
    let library = try PartLibrary.load(from: outputURL)
    print("Loaded \(library.allParts.count) parts (\(library.parts.count) curated) in \(clock.now - started)")
    started = clock.now
    let curated = try JSONDecoder().decode([LibraryPart].self, from: Data(contentsOf: outputURL.appending(path: "library.json")))
    let curatedTime = clock.now - started
    started = clock.now
    let pack = try PartPack(directory: outputURL.appending(path: "Parts"))
    let packTime = clock.now - started
    started = clock.now
    let extended = pack.parts()
    let partsTime = clock.now - started
    started = clock.now
    _ = PartLibrary(curated: curated, extended: extended)
    print("  library.json \(curatedTime), pack index \(packTime), parts \(partsTime), search index \(clock.now - started)")
    for query in queries {
        started = clock.now
        let results = library.search(query)
        let elapsed = clock.now - started
        print("\n\"\(query)\": \(results.count) results in \(elapsed)")
        for part in results.prefix(8) {
            print("  \(library.isCurated(part.id) ? "★" : " ") \(part.name) — \(part.id) [\(part.category.rawValue)]")
        }
    }
}

do {
    if arguments.contains("--unused") {
        // Footprints in KiCad's library that no part uses yet, per library.
        let pack = try PartPack(directory: outputURL.appending(path: "Parts"))
        let used = Set(pack.footprintIDs)
        let root = try await KiCadCheckout.directory(repository: "kicad-footprints", ref: bulkRef)
        var counts: [(String, Int, Int)] = []
        for library in try FileManager.default.contentsOfDirectory(atPath: root.path).filter({ $0.hasSuffix(".pretty") }) {
            let name = String(library.dropLast(".pretty".count))
            let files = (try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: library).path))?.filter { $0.hasSuffix(".kicad_mod") } ?? []
            let unused = files.filter { !used.contains("\(name):\(String($0.dropLast(".kicad_mod".count)))") }.count
            if unused > 0 { counts.append((name, unused, files.count)) }
        }
        for (name, unused, total) in counts.sorted(by: { $0.1 > $1.1 }) { print("\(unused)/\(total) \(name)") }
        print("total unused: \(counts.reduce(0) { $0 + $1.1 })")
        exit(0)
    }
    if let index = arguments.firstIndex(of: "--search") {
        try searchTool(Array(arguments[(index + 1)...]))
        exit(0)
    }
    try await run()
} catch {
    FileHandle.standardError.write(Data("libpipeline: \(error)\n".utf8))
    exit(1)
}
