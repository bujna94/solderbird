import Foundation
import PCBCore

/// One part in `catalog.json`.
///
/// A plain entry names a KiCad footprint (`kicad`) whose STEP model is
/// converted to a mesh. A module entry (`module`) can instead compose its
/// footprint from several KiCad footprints, add holes and an outline, and
/// generate its 3D model from boxes; see `ModuleSpec`.
struct CatalogEntry: Decodable {
    var id: String
    var name: String
    var summary: String
    var category: PartCategory
    var prefix: String
    var value: String?
    var keywords: [String]?
    /// `<Library>/<Footprint>` in the KiCad footprint libraries. Optional for
    /// modules composed from `module.components`.
    var kicad: String?
    /// `<Lib>.3dshapes/<Name>` in kicad-packages3D, replacing the footprint's
    /// own STEP model when that one isn't published (e.g. a QFN variant that
    /// differs only in its exposed pad).
    var model: String?
    var mpn: String?
    var manufacturer: String?
    /// Whether the part must sit at the board edge (connectors). Not carried
    /// into `LibraryPart` yet.
    var edgeMount: Bool?
    /// `<Library>:<Name>` in the KiCad symbol libraries, e.g. "Device:R". It
    /// is attached only if every visible pin number is a pad of the
    /// footprint, since parts are wired by pin number.
    var symbol: String?
    /// Pin number → name, replacing the KiCad symbol's names where they would
    /// mislead (e.g. a TVS diode's "A1"/"A2" for its cathode and anode).
    var symbolPinNames: [String: String]?
    /// Pad number → signal name, e.g. `"1": "EN"`, for modules with no KiCad
    /// symbol; a box symbol is generated from them.
    var pinNames: [String: String]?
    /// A JSON file of pad number → signal name, relative to the catalog, for
    /// pinouts too long to inline (e.g. the 200 pins of a Compute Module).
    var pinNamesFile: String?
    /// Pin name → electrical type (`SymbolPin.ElectricalType` raw value) for
    /// a generated symbol, where guessing from the name isn't enough.
    var pinTypes: [String: String]?
    var module: ModuleSpec?
}

struct Catalog: Decodable {
    /// Named materials that generated models refer to.
    var materials: [String: MaterialSpec]?
    var parts: [CatalogEntry]
}

/// How a module's carrier-board footprint and 3D model are built.
///
/// All positions are millimeters in simplePCB's footprint frame: origin at the
/// footprint anchor, X right, Y *up*, Z up from the board, rotations in
/// degrees counter-clockwise. (KiCad's files are Y-down; the importer converts
/// component footprints before they are placed.)
struct ModuleSpec: Decodable {
    /// Footprints placed to build this one. When empty (and there are no
    /// `pads`), the entry's `kicad` footprint is used as the base.
    var components: [Component]?
    /// Through-hole pads placed directly, in rows: a hobby module's header
    /// holes or the plated pads along its edge, at the module's own pin
    /// positions. Combine with `components` or use alone.
    var pads: [PadRow]?
    /// Library-qualified name of a composed footprint, e.g.
    /// "simplePCB_Module:RaspberryPi_CM5". Defaults to "simplePCB_Module:<id>".
    var footprintName: String?
    var description: String?
    /// Unplated holes, e.g. for the module's mounting screws.
    var holes: [Hole]?
    /// The module's board outline. When set, it becomes the fabrication and
    /// silkscreen outline, and the courtyard is the outline grown by
    /// `courtyardClearance`, replacing the components' own courtyards.
    var outline: Outline?
    var courtyardClearance: Double?
    /// Pad shape overrides after renumbering, e.g. `"9": "circle"` so only pin
    /// 1 stays square when two headers are combined.
    var padShapes: [String: String]?
    /// Adds a silkscreen triangle outside the outline pointing at pad 1.
    var pinOneMarker: Bool?
    var generatedModel: GeneratedModel?

    struct Component: Decodable {
        /// `<Library>/<Footprint>` in the KiCad footprint libraries.
        var kicad: String
        /// Where the component's origin goes, `[x, y]`.
        var at: [Double]
        var rotation: Double?
        /// Added to numeric pad numbers, e.g. 100 for a second 100-pin connector.
        var padOffset: Int?
        /// Graphic layers to keep: "silkscreen", "fabrication". Default: both.
        /// Component courtyards are always replaced by the module's.
        var keepGraphics: [String]?
    }

    struct Hole: Decodable {
        var at: [Double]
        var diameter: Double
    }

    /// `count` plated through-hole pads numbered `number`, `number + 1`, …,
    /// the first at `at` and each next one `pitch` further, e.g. a 1×8 header
    /// running down: `"at": [-8.89, 3.81], "count": 8, "pitch": [0, -2.54]`.
    struct PadRow: Decodable {
        var number: Int
        var at: [Double]
        var count: Int?
        /// `[dx, dy]` from one pad to the next; needed when `count` > 1.
        var pitch: [Double]?
        /// Copper `[width, height]`; default 1.7 × 1.7 mm, as KiCad's 2.54 mm
        /// headers.
        var size: [Double]?
        /// Hole diameter; default 1.0 mm.
        var drill: Double?
        /// "circle", "rectangle" or "oval". Default: pad 1 square, others round
        /// (or oval when not square).
        var shape: String?
    }

    struct Outline: Decodable {
        /// `[width, height]`.
        var size: [Double]
        /// Center `[x, y]`; default the origin.
        var center: [Double]?
        var cornerRadius: Double?
    }
}

/// A 3D model built from boxes, for parts with no usable STEP model.
struct GeneratedModel: Decodable {
    /// Mesh name; the mesh is written to `Meshes/<name>.pcbmesh`.
    var name: String
    var boxes: [Box]
    /// Rounded flat shapes with holes, e.g. a module's own circuit board.
    var plates: [Plate]?

    struct Plate: Decodable {
        /// A key of the catalog's `materials` for the faces.
        var material: String
        /// `[x, y]` extent.
        var size: [Double]
        var thickness: Double
        /// `[x, y, z]`: center in X and Y, *bottom* in Z.
        var at: [Double]
        var cornerRadius: Double?
        var holes: [Hole]?

        struct Hole: Decodable {
            /// `[x, y]` in model coordinates.
            var at: [Double]
            var diameter: Double
        }
    }

    struct Box: Decodable {
        /// A key of the catalog's `materials`.
        var material: String
        /// `[x, y, z]` extent.
        var size: [Double]
        /// `[x, y, z]`: center in X and Y, *bottom* in Z.
        var at: [Double]
        /// Repeat the box `[nx, ny]` times, `pitch` apart, starting at `at`.
        var count: [Int]?
        var pitch: [Double]?
    }
}

struct MaterialSpec: Decodable {
    /// "#rrggbb".
    var color: String
    var metallic: Double?
    var roughness: Double?

    func material() throws -> MeshAsset.Material {
        let hex = color.hasPrefix("#") ? String(color.dropFirst()) : color
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else {
            throw PipelineError(description: "bad color \(color)")
        }
        return MeshAsset.Material(
            red: Float((value >> 16) & 0xFF) / 255,
            green: Float((value >> 8) & 0xFF) / 255,
            blue: Float(value & 0xFF) / 255,
            metallic: Float(metallic ?? 0),
            roughness: Float(roughness ?? 0.5)
        )
    }
}

struct PipelineError: Error, CustomStringConvertible {
    let description: String
}
