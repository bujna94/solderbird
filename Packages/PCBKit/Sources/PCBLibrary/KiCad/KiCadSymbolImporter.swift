import PCBCore

/// Reads KiCad schematic symbol libraries into `Symbol`.
///
/// Two layouts are accepted, both in the S-expression format of KiCad 6
/// through 10:
/// - a single `.kicad_sym` file holding the whole library (KiCad 6–9), and
/// - a `.kicad_symdir` folder with one `.kicad_sym` file per symbol, the
///   layout the official library uses from KiCad 10 on.
///
/// ## Coordinates
/// Unlike footprints, symbol libraries are written with Y pointing *up*:
/// KiCad's parser negates Y as it loads library items into its Y-down
/// schematic. A regulator's GND pin sits below the body at negative Y, and
/// pin angles follow suit (90° is a pin pointing up from its connection point
/// into the body). Our model is Y up too, so positions are taken as written.
///
/// Text angles are the one oddity: `(text … (at x y 900))` is in tenths of a
/// degree, while every other angle in the file is in degrees.
///
/// ## Units and body styles
/// A unit's graphics and pins live in a child `(symbol "Name_U_S" …)`, where U
/// is the unit (0 = shared by every unit) and S the body style (0 = shared, 1
/// = normal, 2 = the De Morgan alternative). Shared items are copied into each
/// unit; the De Morgan style is dropped.
///
/// ## Derived symbols
/// `(extends "Parent")` makes a symbol that reuses its parent's units and pins
/// with its own properties (value, description, footprint …). Parents are
/// looked up in the same library and may themselves be derived.
///
/// ## What isn't carried over
/// Property positions and text effects, simulation models, text boxes,
/// jumper pin groups and the pre-release KiCad 5.99 arc format.
public enum KiCadSymbolImporter {
    /// Parses one `.kicad_sym` file: a whole library, or a single symbol from
    /// a `.kicad_symdir` folder (in which case a derived symbol's parent must
    /// be in the same file; use `symbols(fromFiles:library:)` otherwise).
    ///
    /// - Parameters:
    ///   - text: The file's contents.
    ///   - library: The library name, the file or folder name without its
    ///     extension. Each symbol's id becomes "library:name".
    /// - Throws: `SExpressionParseError` for malformed syntax, or
    ///   `KiCadImportError` when a symbol can't be used.
    public static func symbols(from text: String, library: String) throws -> [Symbol] {
        try symbols(fromFiles: [text], library: library)
    }

    /// Parses the files of one library together, so symbols in one file can
    /// extend symbols in another, as they do in a `.kicad_symdir` folder.
    /// Symbols come back in the order they appear.
    public static func symbols(fromFiles texts: some Sequence<String>, library: String) throws -> [Symbol] {
        var raws: [RawSymbol] = []
        for text in texts {
            let root = try SExpression.parse(text)
            guard root.head == "kicad_symbol_lib" else {
                throw KiCadImportError("expected a (kicad_symbol_lib …) expression, found \(root.head.map { "(\($0) …)" } ?? "something else")")
            }
            for node in root.children(named: "symbol") {
                raws.append(try RawSymbol(node))
            }
        }

        let byName = Dictionary(raws.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        return try raws.map { raw in
            try symbol(from: resolve(raw, in: byName), library: library)
        }
    }

    // The browser build has no file system to read; the web app passes
    // the files' text to `symbols(from:library:)`.
    #if !os(WASI)
    /// Reads a `.kicad_sym` file or a `.kicad_symdir` folder. The library name
    /// is the file or folder name without its extension.
    public static func symbols(contentsOf url: URL) throws -> [Symbol] {
        let library = url.deletingPathExtension().lastPathComponent
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory) else {
            throw KiCadImportError("\(url.lastPathComponent): no such file or folder")
        }
        guard isDirectory.boolValue else {
            return try symbols(from: String(contentsOf: url, encoding: .utf8), library: library)
        }
        // Sorted so the result doesn't depend on the file system's order.
        let files = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "kicad_sym" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let texts = try files.map { try String(contentsOf: $0, encoding: .utf8) }
        return try symbols(fromFiles: texts, library: library)
    }
    #endif

    // MARK: - Raw symbols

    /// A top-level `(symbol …)` as written, before inheritance is applied.
    struct RawSymbol {
        var name: String
        var extends: String?
        var properties: [String: String]
        var isPower: Bool?
        var pinNamesOffset: Double?
        var pinNamesHidden: Bool?
        var pinNumbersHidden: Bool?
        /// The `(symbol "Name_U_S" …)` children.
        var unitNodes: [SExpression]
        /// The library symbol this one inherits from, set once resolved.
        var parent: String?

        init(_ node: SExpression) throws {
            guard let name = node.arguments.first?.text, !name.isEmpty else {
                throw KiCadImportError("symbol has no name")
            }
            self.name = name
            extends = node.child(named: "extends")?.arguments.first?.text
            var properties: [String: String] = [:]
            for property in node.children(named: "property") {
                let arguments = Array(property.arguments)
                guard arguments.count >= 2, let key = arguments[0].text, let value = arguments[1].text else { continue }
                properties[key] = value
            }
            self.properties = properties
            isPower = node.child(named: "power") != nil ? true : nil
            if let pinNames = node.child(named: "pin_names") {
                pinNamesOffset = pinNames.child(named: "offset")?.number(at: 0)
                pinNamesHidden = KiCadSymbolImporter.isHidden(pinNames)
            }
            if let pinNumbers = node.child(named: "pin_numbers") {
                pinNumbersHidden = KiCadSymbolImporter.isHidden(pinNumbers)
            }
            unitNodes = node.children(named: "symbol")
        }
    }

    /// Fills in what a derived symbol takes from its ancestors: its own
    /// properties win, and units come from the nearest ancestor that has any.
    private static func resolve(_ raw: RawSymbol, in library: [String: RawSymbol]) throws -> RawSymbol {
        var resolved = raw
        var visited: Set<String> = [raw.name]
        var next = raw.extends
        resolved.parent = raw.extends
        while let parentName = next {
            guard visited.insert(parentName).inserted else {
                throw KiCadImportError("symbol \"\(raw.name)\": circular (extends …) through \"\(parentName)\"")
            }
            guard let parent = library[parentName] else {
                throw KiCadImportError("symbol \"\(raw.name)\" extends \"\(parentName)\", which isn't in the library")
            }
            resolved.properties.merge(parent.properties) { own, _ in own }
            resolved.isPower = resolved.isPower ?? parent.isPower
            resolved.pinNamesOffset = resolved.pinNamesOffset ?? parent.pinNamesOffset
            resolved.pinNamesHidden = resolved.pinNamesHidden ?? parent.pinNamesHidden
            resolved.pinNumbersHidden = resolved.pinNumbersHidden ?? parent.pinNumbersHidden
            if resolved.unitNodes.isEmpty {
                resolved.unitNodes = parent.unitNodes
            }
            next = parent.extends
        }
        return resolved
    }

    private static func symbol(from raw: RawSymbol, library: String) throws -> Symbol {
        let properties = raw.properties
        // KiCad writes "" or, in older files, "~" for an empty field.
        func property(_ key: String) -> String? {
            guard let value = properties[key], !value.isEmpty, value != "~" else { return nil }
            return value
        }
        func words(_ key: String) -> [String] {
            property(key)?.split(whereSeparator: \.isWhitespace).map(String.init) ?? []
        }

        return Symbol(
            id: "\(library):\(raw.name)",
            // KiCad 8 renamed `ki_description` to a regular "Description" field.
            summary: property("Description") ?? property("ki_description") ?? "",
            keywords: words("ki_keywords"),
            datasheet: property("Datasheet"),
            defaultFootprint: property("Footprint"),
            footprintFilters: words("ki_fp_filters"),
            referencePrefix: property("Reference") ?? "U",
            derivedFrom: raw.parent.map { "\(library):\($0)" },
            isPower: raw.isPower ?? false,
            units: try units(from: raw.unitNodes, symbol: raw.name),
            // KiCad's default when `pin_names` leaves the offset out.
            pinNamesOffset: .mm(raw.pinNamesOffset ?? 0.508),
            showPinNumbers: !(raw.pinNumbersHidden ?? false),
            showPinNames: !(raw.pinNamesHidden ?? false)
        )
    }

    // MARK: - Units

    private static func units(from nodes: [SExpression], symbol: String) throws -> [SymbolUnit] {
        var graphics: [Int: [SymbolGraphic]] = [:]
        var pins: [Int: [SymbolPin]] = [:]
        var names: [Int: String] = [:]
        for node in nodes {
            guard let name = node.arguments.first?.text, let (unit, bodyStyle) = unitAndBodyStyle(name) else {
                throw KiCadImportError("symbol \"\(symbol)\": unit \(node.arguments.first?.text.map { "\"\($0)\"" } ?? "") isn't named Name_unit_style")
            }
            guard bodyStyle <= 1 else { continue }
            if let unitName = node.child(named: "unit_name")?.arguments.first?.text, !unitName.isEmpty {
                names[unit] = unitName
            }
            for item in node.arguments {
                switch item.head {
                case "pin":
                    pins[unit, default: []] += stacked(try pin(from: item, unit: unit, symbol: symbol))
                case let head?:
                    if let graphic = try graphic(from: item, head: head, symbol: symbol) {
                        graphics[unit, default: []].append(graphic)
                    }
                case nil:
                    continue
                }
            }
        }

        // A symbol drawn entirely in the shared unit still has one unit.
        let numbers = Set(graphics.keys).union(pins.keys).subtracting([0]).sorted()
        return (numbers.isEmpty ? [1] : numbers).map { number in
            SymbolUnit(
                number: number,
                name: names[number],
                graphics: (graphics[0] ?? []) + (graphics[number] ?? []),
                pins: (pins[0] ?? []) + (pins[number] ?? [])
            )
        }
    }

    /// The unit and body style from a unit's name, e.g. (1, 1) for
    /// "AP1117-15_1_1". The symbol name before them may contain underscores.
    static func unitAndBodyStyle(_ name: String) -> (unit: Int, bodyStyle: Int)? {
        let parts = name.split(separator: "_", omittingEmptySubsequences: false)
        guard parts.count >= 3, let unit = Int(parts[parts.count - 2]), let style = Int(parts[parts.count - 1]), unit >= 0, style >= 0 else {
            return nil
        }
        return (unit, style)
    }

    // MARK: - Pins

    static func pin(from node: SExpression, unit: Int, symbol: String) throws -> SymbolPin {
        let arguments = Array(node.arguments)
        guard arguments.count >= 2, let typeName = arguments[0].text, let shapeName = arguments[1].text else {
            throw KiCadImportError("symbol \"\(symbol)\": expected (pin <type> <shape> …)")
        }
        let number = node.child(named: "number")?.arguments.first?.text ?? ""
        guard let at = node.child(named: "at"), let position = point(at) else {
            throw KiCadImportError("symbol \"\(symbol)\", pin \"\(number)\": missing (at x y angle)")
        }

        let alternates = node.children(named: "alternate").compactMap { alternate -> SymbolPin.Alternate? in
            let arguments = Array(alternate.arguments)
            guard let name = arguments.first?.text else { return nil }
            return SymbolPin.Alternate(
                name: name,
                electricalType: electricalType(arguments.count > 1 ? arguments[1].text : nil),
                shape: pinShape(arguments.count > 2 ? arguments[2].text : nil)
            )
        }

        return SymbolPin(
            number: number,
            name: displayName(node.child(named: "name")?.arguments.first?.text),
            electricalType: electricalType(typeName),
            shape: pinShape(shapeName),
            position: position,
            orientation: orientation(at.number(at: 2) ?? 0),
            length: .mm(node.child(named: "length")?.number(at: 0) ?? 0),
            hidden: isHidden(node),
            unit: unit,
            alternates: alternates
        )
    }

    /// A KiCad 10 stacked pin, numbered e.g. "[1,15,38,39]" or "[2-4]", is one
    /// drawn pin for several pads: it becomes a pin per number, the first as
    /// drawn and the others hidden at the same place, so every pad maps to a
    /// pin of the same name.
    static func stacked(_ pin: SymbolPin) -> [SymbolPin] {
        guard pin.number.hasPrefix("["), pin.number.hasSuffix("]"), pin.number.count > 2 else { return [pin] }
        var numbers: [String] = []
        for item in pin.number.dropFirst().dropLast().split(separator: ",") {
            let item = item.trimmingCharacters(in: .whitespaces)
            let bounds = item.split(separator: "-").map(String.init)
            if bounds.count == 2, let low = Int(bounds[0]), let high = Int(bounds[1]), low <= high, high - low < 1000 {
                numbers += (low...high).map(String.init)
            } else if !item.isEmpty {
                numbers.append(item)
            }
        }
        guard !numbers.isEmpty else { return [pin] }
        return numbers.enumerated().map { index, number in
            var copy = pin
            copy.number = number
            if index > 0 { copy.hidden = true }
            return copy
        }
    }

    /// KiCad writes "~" for a pin with no name. Names such as "~{RESET}" use
    /// KiCad's overbar markup and are kept as they are.
    private static func displayName(_ name: String?) -> String {
        guard let name, name != "~" else { return "" }
        return name
    }

    /// Unknown types are treated as unspecified, the type the electrical rule
    /// check is least strict about.
    static func electricalType(_ name: String?) -> SymbolPin.ElectricalType {
        switch name {
        case "input": .input
        case "output": .output
        case "bidirectional": .bidirectional
        case "tri_state": .tristate
        case "passive": .passive
        case "free": .free
        case "power_in": .powerIn
        case "power_out": .powerOut
        case "open_collector": .openCollector
        case "open_emitter": .openEmitter
        case "no_connect": .noConnect
        default: .unspecified
        }
    }

    static func pinShape(_ name: String?) -> SymbolPin.Shape {
        switch name {
        case "inverted": .inverted
        case "clock": .clock
        case "inverted_clock": .invertedClock
        case "input_low": .inputLow
        case "clock_low": .clockLow
        case "output_low": .outputLow
        // Despite the name, KiCad draws this as a falling-edge clock.
        case "edge_clock_high": .fallingEdgeClock
        case "non_logic": .nonLogic
        default: .line
        }
    }

    /// Pins are only ever drawn at quarter turns; anything else snaps to the
    /// nearest one.
    static func orientation(_ degrees: Double) -> SymbolPin.Orientation {
        let quarter = Int((degrees / 90).rounded()) % 4
        switch quarter < 0 ? quarter + 4 : quarter {
        case 1: return .up
        case 2: return .left
        case 3: return .down
        default: return .right
        }
    }

    // MARK: - Graphics

    private static func graphic(from node: SExpression, head: String, symbol: String) throws -> SymbolGraphic? {
        let shape: SymbolGraphic.Shape
        switch head {
        case "rectangle":
            shape = .rectangle(Rect(try requiredPoint(node, "start", symbol: symbol), try requiredPoint(node, "end", symbol: symbol)))
        case "polyline":
            shape = .polyline(points(node.child(named: "pts")))
        case "circle":
            let center = try requiredPoint(node, "center", symbol: symbol)
            shape = .circle(center: center, radius: .mm(node.child(named: "radius")?.number(at: 0) ?? 0))
        case "arc":
            // Only the three-point form of KiCad 6 on; the 5.99 pre-release
            // `(radius …)` form is skipped.
            guard let mid = node.child(named: "mid").flatMap(point) else { return nil }
            let start = try requiredPoint(node, "start", symbol: symbol)
            let end = try requiredPoint(node, "end", symbol: symbol)
            switch KiCadFootprintImporter.arc(start: start, mid: mid, end: end) {
            case .arc(let center, let from, let to, let clockwise):
                shape = .arc(center: center, from: from, to: to, clockwise: clockwise)
            case .circle(let center, let radius):
                shape = .circle(center: center, radius: radius)
            case .line(let from, let to):
                shape = .polyline([from, to])
            case .polygon(let points):
                shape = .polyline(points)
            }
        case "bezier":
            shape = .polyline(flattenedBezier(points(node.child(named: "pts"))))
        case "text":
            guard let text = node.arguments.first?.text, let at = node.child(named: "at"), let position = point(at) else {
                throw KiCadImportError("symbol \"\(symbol)\": text needs a string and (at x y angle)")
            }
            let size = node.child(named: "effects")?.child(named: "font")?.child(named: "size")?.number(at: 0) ?? 1.27
            shape = .text(text, position: position, rotation: .degrees((at.number(at: 2) ?? 0) / 10), size: .mm(size))
        default:
            return nil
        }
        return SymbolGraphic(shape: shape, strokeWidth: strokeWidth(node), fill: fill(node))
    }

    private static func strokeWidth(_ node: SExpression) -> Length {
        .mm(max(node.child(named: "stroke")?.child(named: "width")?.number(at: 0) ?? 0, 0))
    }

    /// `(fill (type …))`. A custom color (KiCad 7) or hatching (KiCad 10)
    /// still fills the shape, so they count as a background fill.
    private static func fill(_ node: SExpression) -> SymbolGraphic.Fill {
        switch node.child(named: "fill")?.child(named: "type")?.arguments.first?.text {
        case nil, "none": .none
        case "outline": .outline
        default: .background
        }
    }

    /// A cubic Bézier traced as straight segments, fine enough at symbol scale.
    private static func flattenedBezier(_ control: [Point]) -> [Point] {
        guard control.count == 4 else { return control }
        let segments = 16
        return (0...segments).map { step in
            let t = Double(step) / Double(segments)
            let u = 1 - t
            let weights = [u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t]
            var x = 0.0, y = 0.0
            for (point, weight) in zip(control, weights) {
                x += Double(point.x.nanometers) * weight
                y += Double(point.y.nanometers) * weight
            }
            return Point(x: .nm(Int64(x.rounded())), y: .nm(Int64(y.rounded())))
        }
    }

    // MARK: - Helpers

    /// `hide` as a bare flag (KiCad 6–7) or `(hide yes)` (KiCad 8 on).
    static func isHidden(_ node: SExpression) -> Bool {
        if node.hasFlag("hide") { return true }
        guard let hide = node.child(named: "hide") else { return false }
        return hide.arguments.first?.text != "no"
    }

    /// The first two numbers of `(at x y …)` or `(xy x y)`, as written: symbol
    /// files are already Y up.
    private static func point(_ node: SExpression) -> Point? {
        guard let x = node.number(at: 0), let y = node.number(at: 1) else { return nil }
        return Point(x: .mm(x), y: .mm(y))
    }

    private static func points(_ pts: SExpression?) -> [Point] {
        pts?.children(named: "xy").compactMap(point) ?? []
    }

    private static func requiredPoint(_ node: SExpression, _ name: String, symbol: String) throws -> Point {
        guard let point = node.child(named: name).flatMap(point) else {
            throw KiCadImportError("symbol \"\(symbol)\": \(node.head ?? "graphic") is missing (\(name) x y)")
        }
        return point
    }
}

extension SExpression {
    /// The argument at `index` as a number, e.g. `number(at: 1)` is 2 for `(at 1 2)`.
    fileprivate func number(at index: Int) -> Double? {
        let arguments = self.arguments
        guard index < arguments.count else { return nil }
        return arguments[arguments.startIndex + index].number
    }
}
