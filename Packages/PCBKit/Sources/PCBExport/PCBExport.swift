import PCBCore

/// Turns a design into the files a board house needs: Gerber X2 images per
/// layer, Excellon drill files, a BOM and a pick-and-place (CPL) list.
public enum ManufacturingExport {
    /// Every manufacturing file for `design`, keyed by file name, e.g.
    /// `simplePCB-F_Cu.gbr`. Names start with `options.baseName`.
    ///
    /// Throws when the design can't be manufactured as described, for example
    /// a part whose footprint is missing. Writing partial output instead would
    /// produce a board that silently lacks copper.
    public static func files(for design: Design, options: ExportOptions = ExportOptions()) throws -> [String: Data] {
        let model = try ExportModel(design: design)
        var files: [String: Data] = [:]
        for layer in GerberLayer.all(layerCount: model.layerCount) {
            let text = try GerberExport.render(layer, model: model, options: options)
            files["\(options.baseName)-\(layer.fileSuffix(layerCount: model.layerCount)).gbr"] = Data(text.utf8)
        }
        for plated in [true, false] {
            let text = ExcellonExport.render(plated: plated, model: model, options: options)
            files["\(options.baseName)-\(plated ? "PTH" : "NPTH").drl"] = Data(text.utf8)
        }
        files["\(options.baseName)-bom.csv"] = Data(BOMExport.csv(for: design, options: options).utf8)
        files["\(options.baseName)-cpl.csv"] = Data(PickAndPlaceExport.csv(for: design).utf8)
        return files
    }

    /// Whether a file from `files(for:options:)` belongs in the archive sent
    /// to the board house. The BOM and CPL go to assembly separately.
    public static func isFabricationFile(_ name: String) -> Bool {
        name.hasSuffix(".gbr") || name.hasSuffix(".drl")
    }

    /// A ZIP archive of `files`, e.g. the "gerbers.zip" fabs ask for.
    public static func zipArchive(files: [String: Data], modificationDate: Date = Date()) -> Data {
        ZipArchive.make(files: files, modificationDate: modificationDate)
    }
}

/// Settings for `ManufacturingExport`. The defaults suit common low-cost fabs.
public struct ExportOptions: Hashable, Sendable {
    public enum BOMFormat: Hashable, Sendable {
        /// `Comment,Designator,Footprint,LCSC Part #`, as JLCPCB's assembly
        /// service expects.
        case jlcpcb
        /// Designator, quantity, value, footprint, MPN and manufacturer.
        case generic
    }

    /// Reference designators printed on the silkscreen.
    public struct ReferenceText: Hashable, Sendable {
        public var isEnabled: Bool
        public var height: Length
        public var strokeWidth: Length

        public init(isEnabled: Bool = true, height: Length = .mm(1), strokeWidth: Length = .mm(0.15)) {
            self.isEnabled = isEnabled
            self.height = height
            self.strokeWidth = strokeWidth
        }
    }

    /// Prefix of every file name.
    public var baseName: String
    /// How far each solder mask opening extends past its pad on every side.
    public var solderMaskExpansion: Length
    /// Tented vias stay covered by solder mask, which keeps solder from wicking
    /// into them and is what most designs want.
    public var tentVias: Bool
    /// Growth of each paste stencil opening per side; negative shrinks it.
    public var pasteExpansion: Length
    /// Width of the copper ring around plated mounting holes. The model only
    /// stores the hole, but plating needs a pad to anchor to.
    public var mountingHoleRing: Length
    public var referenceText: ReferenceText
    public var bomFormat: BOMFormat
    /// LCSC part numbers keyed by MPN, for the JLCPCB BOM.
    public var lcscPartNumbers: [String: String]
    /// Manufacturer names keyed by MPN, for the generic BOM.
    public var manufacturers: [String: String]
    /// Written into the X2 attributes. Defaults to now; fix it for
    /// reproducible output.
    public var creationDate: Date
    public var timeZone: TimeZone
    public var generatorVersion: String

    public init(
        baseName: String = "simplePCB",
        solderMaskExpansion: Length = .mm(0.05),
        tentVias: Bool = true,
        pasteExpansion: Length = .zero,
        mountingHoleRing: Length = MountingHole.platedRing,
        referenceText: ReferenceText = ReferenceText(),
        bomFormat: BOMFormat = .jlcpcb,
        lcscPartNumbers: [String: String] = [:],
        manufacturers: [String: String] = [:],
        creationDate: Date = Date(),
        timeZone: TimeZone = .current,
        generatorVersion: String = "0.1"
    ) {
        self.baseName = baseName
        self.solderMaskExpansion = solderMaskExpansion
        self.tentVias = tentVias
        self.pasteExpansion = pasteExpansion
        self.mountingHoleRing = mountingHoleRing
        self.referenceText = referenceText
        self.bomFormat = bomFormat
        self.lcscPartNumbers = lcscPartNumbers
        self.manufacturers = manufacturers
        self.creationDate = creationDate
        self.timeZone = timeZone
        self.generatorVersion = generatorVersion
    }
}

/// Why a design couldn't be exported.
public enum ExportError: Error, Hashable, Sendable {
    case openBoardOutline
    case missingFootprint(reference: String, footprint: String)
    /// A through-hole pad needs a drill size to be manufactured.
    case missingDrill(reference: String, pad: String)
    /// A track on a layer the stackup doesn't have.
    case invalidLayer(CopperLayer)
    /// Blind and buried vias need extra drill files and fab support that
    /// export doesn't offer yet.
    case blindOrBuriedVia(at: Point)
    /// Gerber's 4.6 format holds at most ±9999.999999 mm.
    case coordinateOutOfRange
}

extension ExportError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .openBoardOutline:
            "The board outline isn't closed, so the board can't be cut out."
        case .missingFootprint(let reference, let footprint):
            "\(reference) has no footprint (\(footprint))."
        case .missingDrill(let reference, let pad):
            "Pad \(pad) of \(reference) is through-hole but has no drill size."
        case .invalidLayer(let layer):
            "A track is on copper layer \(layer.index + 1), which the board doesn't have."
        case .blindOrBuriedVia(let point):
            "The via at \(point) doesn't go through the whole board; blind and buried vias can't be exported yet."
        case .coordinateOutOfRange:
            "The board is too large to describe in Gerber coordinates."
        }
    }
}
