import Foundation
import PCBCore
import PCBLibrary

/// 3D models from a manufacturer's own KiCad library, for modules
/// kicad-packages3D has no model of. Espressif's
/// (https://github.com/espressif/kicad-libraries) are under the same
/// CC-BY-SA 4.0 licence and exception as KiCad's.
///
/// They're referred to as `Espressif.3dshapes/<Name>`, like a KiCad model;
/// `convert-all.sh` fetches them from Espressif's repository at
/// `espressifRef`. Their origins aren't KiCad's, so each is placed by
/// `fitted`: centred on the footprint's body outline, standing on the board.
enum ThirdPartyModels {
    static let espressifRef = "d5b68fd9269c639b3a60681e00b91df33b4db4a3"

    static func isThirdParty(_ path: String) -> Bool {
        path.hasPrefix("Espressif.3dshapes/")
    }

    /// KiCad footprints whose own model KiCad doesn't publish, and
    /// Espressif's model of the same module.
    static let forFootprints: [String: String] = [
        "RF_Module:ESP32-S2-MINI-1U": "Espressif.3dshapes/ESP32-S2-MINI-1U",
        "RF_Module:ESP32-C6-MINI-1": "Espressif.3dshapes/ESP32-C6-MINI-1",
        "RF_Module:ESP32-S2-WROVER": "Espressif.3dshapes/ESP32-S2-WROVER",
        "RF_Module:ESP32-S3-WROOM-1U": "Espressif.3dshapes/ESP32-S3-WROOM-1U",
    ]

    /// `reference` placed on `footprint`: as Espressif's own footprint of
    /// the module places it, moved by how far that footprint's pads are from
    /// these; failing that, centred on the footprint's body outline. Either
    /// way standing on the board.
    static func fitted(_ reference: ModelReference, bounds: (min: SIMD3<Float>, max: SIMD3<Float>), footprint: Footprint) -> ModelReference {
        // Standing on the board whatever Espressif's height: one of theirs
        // floats 0.5 mm.
        if var placed = asEspressifPlacesIt(reference, on: footprint) {
            placed.offset[2] = (-Double(bounds.min.z) * 1000).rounded() / 1000
            return placed
        }
        return centred(reference, bounds: bounds, footprint: footprint)
    }

    /// Espressif's footprint of the module named like the model, its model's
    /// placement, shifted by the difference between its pads and
    /// `footprint`'s. Nil unless every pad they share is shifted alike, so a
    /// footprint drawn turned or mirrored isn't matched.
    static func asEspressifPlacesIt(_ reference: ModelReference, on footprint: Footprint) -> ModelReference? {
        let cache = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".cache/simplepcb/espressif-\(espressifRef.prefix(12))")
        let local = cache.appending(path: "\(reference.name).kicad_mod")
        if !FileManager.default.fileExists(atPath: local.path) {
            let remote = URL(string: "https://raw.githubusercontent.com/espressif/kicad-libraries/\(espressifRef)/footprints/Espressif.pretty/\(reference.name).kicad_mod")!
            guard let data = try? Data(contentsOf: remote), !data.isEmpty else { return nil }
            try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            try? data.write(to: local)
        }
        guard let text = try? String(contentsOf: local, encoding: .utf8),
              let theirs = try? KiCadFootprintImporter.footprint(from: text, library: "Espressif"),
              let model = try? visibleModel(in: text)?.reference else { return nil }
        func centres(_ footprint: Footprint) -> [String: Point] {
            Dictionary(footprint.pads.map { ($0.number, $0.contour.bounds.center) }, uniquingKeysWith: { first, _ in first })
        }
        let mine = centres(footprint), their = centres(theirs)
        let shared = mine.keys.filter { their[$0] != nil }
        guard shared.count >= 4, let first = shared.first, let a = mine[first], let b = their[first] else { return nil }
        let shift = a - b
        guard shared.allSatisfy({ (mine[$0]! - their[$0]!).distance(to: shift) < .mm(0.02) }) else { return nil }
        var placed = reference
        placed.offset = [
            ((model.offset[0] + shift.x.millimeters) * 1000).rounded() / 1000,
            ((model.offset[1] + shift.y.millimeters) * 1000).rounded() / 1000,
            model.offset[2],
        ]
        placed.rotation = model.rotation
        placed.scale = model.scale
        return placed
    }

    /// Centred on the footprint's body outline, its underside on the board.
    /// Footprints are imported Y up, as models are.
    static func centred(_ reference: ModelReference, bounds: (min: SIMD3<Float>, max: SIMD3<Float>), footprint: Footprint) -> ModelReference {
        let body = PackageShape.bodyRect(footprint).center
        let middle = (bounds.min + bounds.max) / 2
        var fitted = reference
        fitted.rotation = [0, 0, 0]
        fitted.scale = [1, 1, 1]
        fitted.offset = [
            ((body.x.millimeters - Double(middle.x)) * 1000).rounded() / 1000,
            ((body.y.millimeters - Double(middle.y)) * 1000).rounded() / 1000,
            (-Double(bounds.min.z) * 1000).rounded() / 1000,
        ]
        return fitted
    }
}

/// Same-body stand-ins for KiCad models that aren't published: a QFN whose
/// exposed pad or thermal vias differ from a published one has the same
/// body, so it shows that model rather than a plain box.
struct SiblingModels {
    private var byKey: [String: String] = [:]
    private var published: Set<String> = []

    /// From the STEP files in a kicad-packages3D checkout.
    init(root: URL) {
        let files = FileManager.default
        for library in (try? files.contentsOfDirectory(atPath: root.path)) ?? [] where library.hasSuffix(".3dshapes") {
            for file in ((try? files.contentsOfDirectory(atPath: root.appending(path: library).path)) ?? []).sorted() where file.lowercased().hasSuffix(".step") {
                let name = String(file.dropLast(5))
                published.insert("\(library)/\(name)")
                byKey[Self.key(library, name)] = byKey[Self.key(library, name)] ?? "\(library)/\(name)"
            }
        }
    }

    var isEmpty: Bool { published.isEmpty }

    func isPublished(_ path: String) -> Bool { published.contains(path) }

    /// A published model with the same body as `path`'s, if `path` isn't
    /// published itself.
    func stand(in path: String) -> String? {
        guard !published.contains(path), let slash = path.firstIndex(of: "/") else { return nil }
        return byKey[Self.key(String(path[..<slash]), String(path[path.index(after: slash)...]))]
    }

    /// The name without what doesn't change the body: the exposed pad's
    /// size, thermal vias, hand-soldering pads, a maker's package code.
    static func key(_ library: String, _ name: String) -> String {
        guard ["Package_DFN_QFN", "Package_SO", "Package_CSP", "Package_SON", "Package_QFP"].contains(where: { library.hasPrefix($0) }) else {
            return "\(library)/\(name)"
        }
        var name = name
        for pattern in [#"_EP[\d.]+x[\d.]+mm"#, #"_EP[\d.]+mm"#, #"_ThermalVias.*$"#, #"_HandSolder(ing)?"#, #"-1EP"#,
                        #"^(Texas|TI|Analog|Infineon|NXP|ST|Microchip|Maxim|Linear|ON|Diodes|Nexperia|Toshiba|Renesas|Vishay|Rohm|Silabs)_[A-Za-z0-9]+_"#] {
            name = name.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        return "\(library)/\(name)"
    }
}
