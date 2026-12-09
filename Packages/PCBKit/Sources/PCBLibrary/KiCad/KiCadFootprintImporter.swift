import PCBCore

/// Why a KiCad file couldn't be turned into our model.
public struct KiCadImportError: Error, Hashable, Sendable, CustomStringConvertible {
    public var message: String

    public init(_ message: String) {
        self.message = message
    }

    public var description: String { message }
}

/// Reads KiCad footprints (`.kicad_mod`, the S-expression format of KiCad 6
/// through 10) into `Footprint`. The older KiCad 5 `(module …)` form is
/// accepted too, since many third-party libraries still ship it.
///
/// ## Coordinates
/// KiCad works in millimeters with Y pointing *down* the screen; our model is
/// Y up. Every point has its Y negated, which mirrors the picture top to
/// bottom in numbers but leaves it looking the same when each is drawn in its
/// own convention.
///
/// Rotations keep their sign. KiCad's positive angles are counter-clockwise as
/// seen on screen: its `RotatePoint` maps (1, 0) to (0, -1) for 90°, which is
/// *up* the screen in Y-down coordinates. Counter-clockwise on screen is still
/// counter-clockwise after the flip, and that is `Angle`'s convention, so a pad
/// written `(at 1 2 90)` becomes position (1, -2) with rotation +90°.
///
/// Trapezoid and custom pads become polygon pads with their exact outline.
///
/// Rule areas (a `zone` with `keepout`, such as the area under an RF
/// module's antenna) become `Keepout`s, with their outline, copper layers and
/// what they don't allow.
///
/// ## What isn't carried over
/// Text (`fp_text`, properties), Bézier curves, copper zones, rule areas on no
/// copper layer or that allow everything, and graphics on layers other than
/// silkscreen, fabrication and courtyard are skipped. KiCad doesn't
/// record a component height, so `height` stays zero.
public enum KiCadFootprintImporter {
    /// Parses the contents of a `.kicad_mod` file.
    ///
    /// - Parameters:
    ///   - text: The file's contents.
    ///   - library: The library name, usually the `.pretty` folder without its
    ///     extension. The footprint's id becomes "library:name".
    /// - Throws: `SExpressionParseError` for malformed syntax, or
    ///   `KiCadImportError` when the syntax is fine but isn't a usable footprint.
    public static func footprint(from text: String, library: String) throws -> Footprint {
        let root = try SExpression.parse(text)
        guard root.head == "footprint" || root.head == "module" else {
            throw KiCadImportError("expected a (footprint …) expression, found \(root.head.map { "(\($0) …)" } ?? "something else")")
        }
        guard var name = root.arguments.first?.text, !name.isEmpty else {
            throw KiCadImportError("footprint has no name")
        }
        // Footprints copied out of a board carry their library prefix.
        if let colon = name.lastIndex(of: ":") {
            name = String(name[name.index(after: colon)...])
        }

        var pads: [Pad] = []
        var graphics: [FootprintGraphic] = []
        var model: ModelReference?
        var keepouts: [Keepout] = []
        for node in root.arguments {
            switch node.head {
            case "pad":
                pads.append(try pad(from: node))
            case "zone":
                if var keepout = keepout(from: node) {
                    keepout.antenna = isAntennaArea(keepout, library: library, name: name)
                    keepouts.append(keepout)
                }
            case "fp_line", "fp_arc", "fp_circle", "fp_rect", "fp_poly":
                if let graphic = try graphic(from: node) {
                    graphics.append(graphic)
                }
            case "model":
                if model == nil {
                    model = modelReference(from: node)
                }
            default:
                break
            }
        }

        return Footprint(
            id: "\(library):\(name)",
            summary: root.child(named: "descr")?.arguments.first?.text ?? "",
            pads: pads,
            graphics: graphics,
            courtyard: courtyard(from: graphics),
            height: .zero,
            model: model,
            keepouts: keepouts
        )
    }

    // MARK: - Rule areas

    /// A footprint rule area: `(zone … (keepout (tracks not_allowed) …)
    /// (polygon (pts …)))`. Nil for a copper zone (no `keepout`), an area
    /// that allows everything, one on no copper layer, or one without an
    /// outline.
    static func keepout(from node: SExpression) -> Keepout? {
        guard let rulesNode = node.child(named: "keepout") else { return nil }
        var rules: Set<Keepout.Rule> = []
        for rule in rulesNode.arguments {
            guard rule.arguments.first?.text == "not_allowed" else { continue }
            switch rule.head {
            case "tracks": rules.insert(.tracks)
            case "vias": rules.insert(.vias)
            case "pads": rules.insert(.pads)
            case "copperpour": rules.insert(.copperPour)
            case "footprints": rules.insert(.footprints)
            default: continue
            }
        }
        guard !rules.isEmpty else { return nil }

        let names = (node.child(named: "layers") ?? node.child(named: "layer"))?.arguments.compactMap(\.text) ?? []
        let layers = keepoutLayers(names)
        guard !layers.isEmpty else { return nil }

        let outline = polygonPoints(node.child(named: "polygon")?.child(named: "pts"))
        guard outline.count >= 3 else { return nil }
        return Keepout(name: node.child(named: "name")?.arguments.first?.text ?? "", outline: outline, layers: layers, rules: rules)
    }

    /// Whether a footprint's rule area is under an antenna. KiCad doesn't say
    /// (most areas have no name), so: one named so, or one of an RF footprint
    /// (the `RF_…` libraries, or a Wi-Fi module such as an ESP8266 board in
    /// `Module`) that keeps pours off both sides, as the areas under RF
    /// modules' antennas do. Other areas that cover both sides, under power
    /// modules or card edges, aren't antennas.
    static func isAntennaArea(_ keepout: Keepout, library: String, name: String) -> Bool {
        if keepout.name.lowercased().contains("antenna") { return true }
        let lowered = name.lowercased()
        let radio = library.hasPrefix("RF_") || lowered.contains("esp") || lowered.contains("wifi")
        return radio && keepout.layers.front && keepout.layers.back && keepout.forbids(.copperPour)
    }

    /// KiCad's layer names to the copper layers they cover: `*.Cu` is every
    /// copper layer, `F&B.Cu` the two outer ones, `In3.Cu` the third inner.
    /// Names of other layers (paste, courtyard) are ignored. A list naming
    /// all 30 inner layers KiCad has (as recent KiCad saves in place of
    /// `*.Cu`) means every inner layer, however many the board has.
    static func keepoutLayers(_ names: [String]) -> Keepout.Layers {
        var front = false, back = false, allInner = false
        var inner: Set<Int> = []
        for name in names {
            switch name {
            case "*.Cu":
                front = true; back = true; allInner = true
            case "F&B.Cu":
                front = true; back = true
            case "F.Cu":
                front = true
            case "B.Cu":
                back = true
            default:
                if name.hasPrefix("In"), name.hasSuffix(".Cu"), let number = Int(name.dropFirst(2).dropLast(3)), number >= 1 {
                    inner.insert(number)
                }
            }
        }
        if inner.isSuperset(of: 1...30) { allInner = true }
        return Keepout.Layers(front: front, back: back, allInner: allInner, inner: inner.sorted())
    }

    // MARK: - Pads

    static func pad(from node: SExpression) throws -> Pad {
        let arguments = Array(node.arguments)
        // Pad numbers are names: they may be quoted, bare, or empty.
        guard arguments.count >= 3, let number = arguments[0].text, let type = arguments[1].text, let shapeName = arguments[2].text else {
            throw KiCadImportError("pad: expected (pad <number> <type> <shape> …)")
        }
        let context = "pad \"\(number)\""

        var kind: Pad.Kind
        switch type {
        // `connect` pads are copper with no mask or paste opening, such as
        // edge-connector fingers; electrically they behave like SMD pads.
        case "smd", "connect": kind = .smd
        case "thru_hole": kind = .throughHole
        case "np_thru_hole": kind = .mechanical
        default: throw KiCadImportError("\(context): unknown pad type '\(type)'")
        }

        guard let at = node.child(named: "at"), let hole = point(at) else {
            throw KiCadImportError("\(context): missing (at x y)")
        }
        let rotation = at.number(at: 2).map(Angle.degrees) ?? .zero
        guard let sizeNode = node.child(named: "size"), let width = sizeNode.number(at: 0), let height = sizeNode.number(at: 1) else {
            throw KiCadImportError("\(context): missing (size width height)")
        }
        var size = Size(width: .mm(width), height: .mm(height))

        let shape: Pad.Shape
        switch shapeName {
        case "circle":
            shape = .circle
        case "oval":
            shape = .oval
        case "roundrect":
            // KiCad's default when the ratio is left out.
            let ratio = node.child(named: "roundrect_rratio")?.number(at: 0) ?? 0.25
            shape = .roundedRectangle(ratio: min(max(ratio, 0), 0.5))
        case "trapezoid":
            shape = trapezoid(size: size, delta: node.child(named: "rect_delta"))
        case "custom":
            shape = try customShape(node, size: size, context: context)
        default:
            // `rect`, and anything newer we don't know: a rectangle of the
            // pad's size, so the pad still exists and can be connected.
            shape = .rectangle
        }
        if case .polygon(let points) = shape, let bounds = Rect.bounding(points) {
            // A polygon pad's size is its outline's extent.
            size = Size(width: bounds.width, height: bounds.height)
        }

        // KiCad's `at` is the hole; `(drill … (offset x y))` moves the copper
        // shape away from it, in the pad's own unrotated frame. Our pad position
        // is the copper's center, so apply the offset there and record the
        // hole's offset back from it.
        let drillNode = node.child(named: "drill")
        let shapeOffset = drillNode?.child(named: "offset").flatMap(point) ?? .zero
        let position = Placement(position: hole, rotation: rotation).apply(to: shapeOffset)
        var drill: Pad.Drill?
        if kind == .throughHole || kind == .mechanical, let drillNode, let drillSize = drillSize(drillNode) {
            drill = Pad.Drill(size: drillSize, offset: .zero - shapeOffset)
        }

        let layers = node.child(named: "layers")?.arguments.compactMap(\.text) ?? []
        let onBackOnly = (layers.contains("B.Cu") || layers.contains("B.Paste")) && !layers.contains("F.Cu") && !layers.contains("*.Cu")
        // SMD pads on paste layers only (e.g. a QFN exposed pad's paste
        // windows) have no copper.
        let hasCopperLayer = layers.contains { $0.hasSuffix(".Cu") }
        if kind == .smd && !hasCopperLayer && !layers.isEmpty {
            kind = .paste
        }
        return Pad(
            number: number,
            kind: kind,
            shape: shape,
            position: position,
            rotation: rotation,
            size: size,
            drill: drill,
            side: (kind == .smd || kind == .paste) && onBackOnly ? .bottom : .top,
            paste: layers.contains { $0.hasSuffix(".Paste") },
            // `(options (clearance convexhull))`: other nets keep clear of the
            // custom shape's hull. `outline`, the default, is the shape itself.
            convexClearance: shapeName == "custom" && node.child(named: "options")?.child(named: "clearance")?.arguments.first?.text == "convexhull"
        )
    }

    // MARK: - Trapezoid and custom pads

    /// A `trapezoid` pad: its rectangle with `(rect_delta dx dy)` narrowing
    /// one pair of opposite sides, as KiCad builds it. `dx` lengthens the
    /// left side and shortens the right by half of it each; `dy` widens the
    /// bottom (on screen) and narrows the top. Without a delta it's a
    /// rectangle.
    static func trapezoid(size: Size, delta node: SExpression?) -> Pad.Shape {
        let dx = Length.mm((node?.number(at: 0) ?? 0) / 2)
        let dy = Length.mm((node?.number(at: 1) ?? 0) / 2)
        guard dx != .zero || dy != .zero else { return .rectangle }
        let hx = size.width / 2, hy = size.height / 2
        // KiCad's corners in its Y-down frame, then Y flipped.
        let corners = [
            (Length.zero - hx - dy, hy + dx),
            (hx + dy, hy - dx),
            (hx - dy, Length.zero - hy + dx),
            (Length.zero - hx + dy, Length.zero - hy - dx),
        ]
        return .polygon(points: corners.map { Point(x: $0.0, y: Length.zero - $0.1) })
    }

    /// A `custom` pad: its anchor (a circle of the pad's width, or its
    /// rectangle, per `(options (anchor …))`; KiCad's default is a circle)
    /// united with every primitive, in the pad's own frame. Polygons fill,
    /// and grow by half their width when they have one; lines and arcs are
    /// strokes with round ends; circles and rectangles fill when marked
    /// filled (or when they have no width), otherwise they're a ring or a
    /// frame of their width. The union is one outline: holes and separate
    /// pieces are joined to it by zero-width cuts, which leave the copper's
    /// area as it was.
    static func customShape(_ node: SExpression, size: Size, context: String) throws -> Pad.Shape {
        let tolerance = Length.mm(0.005)
        let anchorRect = node.child(named: "options")?.child(named: "anchor")?.arguments.first?.text == "rect"
        let half = Point(x: size.width / 2, y: size.height / 2)
        let anchor = anchorRect
            ? PolygonSet.rectangle(Rect(.zero - half, half))
            : PolygonSet.circle(center: .zero, radius: size.width / 2, tolerance: tolerance)
        var pieces = [anchor]

        for primitive in node.child(named: "primitives")?.arguments ?? [] {
            let width = strokeWidth(primitive)
            let fill = primitive.child(named: "fill")?.arguments.first?.text
            let filled = fill == "yes" || fill == "solid"
            switch primitive.head {
            case "gr_poly":
                let points = polygonPoints(primitive.child(named: "pts"))
                guard points.count >= 2 else { continue }
                // Pad polygons are filled unless a file says otherwise.
                if points.count >= 3, fill != "none", fill != "no" {
                    pieces.append(PolygonSet(rings: [points], fillRule: .nonZero))
                }
                if width > .zero {
                    pieces.append(PolygonSet.stroke(path: points.closedRing, width: width, tolerance: tolerance))
                }
            case "gr_line":
                guard width > .zero, let start = primitive.child(named: "start").flatMap(point), let end = primitive.child(named: "end").flatMap(point) else { continue }
                pieces.append(PolygonSet.stroke(path: [start, end], width: width, tolerance: tolerance))
            case "gr_circle":
                guard let center = primitive.child(named: "center").flatMap(point), let end = primitive.child(named: "end").flatMap(point) else { continue }
                let radius = center.distance(to: end)
                if filled || width == .zero {
                    pieces.append(PolygonSet.circle(center: center, radius: radius + width / 2, tolerance: tolerance))
                } else {
                    let ring = Contour.circle(center: center, radius: radius).flattened(tolerance: tolerance).closedRing
                    pieces.append(PolygonSet.stroke(path: ring, width: width, tolerance: tolerance))
                }
            case "gr_arc":
                let shape: FootprintGraphic.Shape
                if let mid = primitive.child(named: "mid").flatMap(point) {
                    shape = arc(start: try requiredPoint(primitive, "start"), mid: mid, end: try requiredPoint(primitive, "end"))
                } else if let sweep = primitive.child(named: "angle")?.number(at: 0) {
                    shape = legacyArc(center: try requiredPoint(primitive, "start"), from: try requiredPoint(primitive, "end"), sweep: sweep)
                } else {
                    throw KiCadImportError("\(context): gr_arc needs (mid x y) or (angle a)")
                }
                guard width > .zero else { continue }
                var path = outlinePoints(of: shape)
                if case .circle = shape { path = path.closedRing }
                pieces.append(PolygonSet.stroke(path: path, width: width, tolerance: tolerance))
            case "gr_rect":
                guard let a = primitive.child(named: "start").flatMap(point), let b = primitive.child(named: "end").flatMap(point) else { continue }
                if filled || width == .zero {
                    pieces.append(PolygonSet.rectangle(Rect(a, b)))
                }
                if width > .zero {
                    let corners = [a, Point(x: b.x, y: a.y), b, Point(x: a.x, y: b.y)]
                    pieces.append(PolygonSet.stroke(path: corners.closedRing, width: width, tolerance: tolerance))
                }
            case "gr_curve":
                let controls = (primitive.child(named: "pts")?.arguments ?? []).filter { $0.head == "xy" }.compactMap(point)
                guard controls.count == 4, width > .zero else { continue }
                pieces.append(PolygonSet.stroke(path: bezier(controls), width: width, tolerance: tolerance))
            default:
                // Text and anything newer: not copper we can draw.
                continue
            }
        }

        let ring = singleRing(PolygonSet.union(pieces))
        guard ring.count >= 3 else {
            throw KiCadImportError("\(context): custom pad has no copper outline")
        }
        return .polygon(points: ring)
    }

    /// A cubic Bézier curve through its four control points, in short pieces.
    private static func bezier(_ controls: [Point]) -> [Point] {
        (0...32).map { step in
            let t = Double(step) / 32, u = 1 - t
            let weights = [u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t]
            var x = 0.0, y = 0.0
            for (point, weight) in zip(controls, weights) {
                x += Double(point.x.nanometers) * weight
                y += Double(point.y.nanometers) * weight
            }
            return Point(x: .nm(Int64(x.rounded())), y: .nm(Int64(y.rounded())))
        }
    }

    /// One ring for the whole of `set`: the largest polygon's outer ring, with
    /// each hole and each other polygon spliced in through a cut between the
    /// nearest pair of corners whose cut crosses no edge. The cut runs both
    /// ways along the same line, so it adds no area: filled with either
    /// rule, the ring covers exactly the set.
    static func singleRing(_ set: PolygonSet) -> [Point] {
        let polygons = set.polygons.sorted { $0.outerArea > $1.outerArea }
        guard var ring = polygons.first?.outer else { return [] }
        var pending: [[Point]] = polygons.flatMap(\.holes) + polygons.dropFirst().map(\.outer)
        while !pending.isEmpty {
            let edges = ([ring] + pending).flatMap { r in zip(r, r.dropFirst() + r.prefix(1)).map { ($0, $1) } }
            var best: (pending: Int, ringIndex: Int, otherIndex: Int, distance: Double)?
            for (p, other) in pending.enumerated() {
                for (j, b) in other.enumerated() {
                    for (i, a) in ring.enumerated() {
                        let d = squaredDistance(a, b)
                        if let best, d >= best.distance { continue }
                        if crossesAny(a, b, edges) { continue }
                        best = (p, i, j, d)
                    }
                }
            }
            guard let best else { break }
            let other = pending.remove(at: best.pending)
            let a = ring[best.ringIndex]
            let rotated = Array(other[best.otherIndex...] + other[..<best.otherIndex])
            ring = Array(ring[...best.ringIndex]) + rotated + [rotated[0], a] + Array(ring[(best.ringIndex + 1)...])
        }
        return ring
    }

    private static func squaredDistance(_ a: Point, _ b: Point) -> Double {
        let dx = Double((a.x - b.x).nanometers), dy = Double((a.y - b.y).nanometers)
        return dx * dx + dy * dy
    }

    /// Whether the segment a–b properly crosses any edge (meeting one at a
    /// shared corner doesn't count).
    private static func crossesAny(_ a: Point, _ b: Point, _ edges: [(Point, Point)]) -> Bool {
        func orientation(_ p: Point, _ q: Point, _ r: Point) -> Double {
            Double((q.x - p.x).nanometers) * Double((r.y - p.y).nanometers) - Double((q.y - p.y).nanometers) * Double((r.x - p.x).nanometers)
        }
        for (c, d) in edges {
            if c == a || c == b || d == a || d == b { continue }
            let o1 = orientation(a, b, c), o2 = orientation(a, b, d)
            let o3 = orientation(c, d, a), o4 = orientation(c, d, b)
            if ((o1 > 0 && o2 < 0) || (o1 < 0 && o2 > 0)) && ((o3 > 0 && o4 < 0) || (o3 < 0 && o4 > 0)) { return true }
        }
        return false
    }

    /// `(drill d)` or `(drill oval w h)`; nil when there's no positive size, as
    /// in `(drill (offset x y))`.
    private static func drillSize(_ node: SExpression) -> Size? {
        let values = node.arguments.compactMap(\.number)
        guard let width = values.first, width > 0 else { return nil }
        let height = node.hasFlag("oval") && values.count > 1 ? values[1] : width
        return Size(width: .mm(width), height: .mm(height))
    }

    // MARK: - Graphics

    static func graphic(from node: SExpression) throws -> FootprintGraphic? {
        guard let layerName = node.child(named: "layer")?.arguments.first?.text,
              let (layer, side) = graphicLayer(layerName)
        else { return nil }

        let shape: FootprintGraphic.Shape
        switch node.head {
        case "fp_line":
            shape = .line(from: try requiredPoint(node, "start"), to: try requiredPoint(node, "end"))
        case "fp_arc":
            if let mid = node.child(named: "mid").flatMap(point) {
                shape = arc(start: try requiredPoint(node, "start"), mid: mid, end: try requiredPoint(node, "end"))
            } else if let sweep = node.child(named: "angle")?.number(at: 0) {
                // KiCad 5: `start` is the center, `end` is where the arc
                // begins, and `angle` is the sweep.
                shape = legacyArc(center: try requiredPoint(node, "start"), from: try requiredPoint(node, "end"), sweep: sweep)
            } else {
                throw KiCadImportError("\(node.head ?? ""): expected (mid x y) or (angle a)")
            }
        case "fp_circle":
            let center = try requiredPoint(node, "center")
            shape = .circle(center: center, radius: center.distance(to: try requiredPoint(node, "end")))
        case "fp_rect":
            let a = try requiredPoint(node, "start")
            let b = try requiredPoint(node, "end")
            shape = .polygon([a, Point(x: b.x, y: a.y), b, Point(x: a.x, y: b.y)])
        case "fp_poly":
            shape = .polygon(polygonPoints(node.child(named: "pts")))
        default:
            return nil
        }

        return FootprintGraphic(layer: layer, side: side, shape: shape, strokeWidth: strokeWidth(node), filled: isFilled(node))
    }

    private static func graphicLayer(_ name: String) -> (FootprintGraphic.Layer, BoardSide)? {
        let side: BoardSide
        switch name.prefix(2) {
        case "F.": side = .top
        case "B.": side = .bottom
        default: return nil
        }
        // KiCad 7 renamed some layers in its UI; files use the short names,
        // but accept the long ones in case a tool wrote those.
        switch name.dropFirst(2) {
        case "SilkS", "Silkscreen": return (.silkscreen, side)
        case "Fab": return (.fabrication, side)
        case "CrtYd", "Courtyard": return (.courtyard, side)
        default: return nil
        }
    }

    /// `(stroke (width w) …)` from KiCad 6 on, `(width w)` before that.
    private static func strokeWidth(_ node: SExpression) -> Length {
        let width = node.child(named: "stroke")?.child(named: "width")?.number(at: 0)
            ?? node.child(named: "width")?.number(at: 0)
            ?? 0
        return .mm(max(width, 0))
    }

    /// `(fill solid)` (KiCad 6–7) or `(fill yes)` (KiCad 8 on); `no`, `none`
    /// and anything else, such as hatching, isn't a solid fill.
    private static func isFilled(_ node: SExpression) -> Bool {
        let value = node.child(named: "fill")?.arguments.first?.text
        return value == "solid" || value == "yes"
    }

    /// The outline of an `fp_poly`. Since KiCad 7 the outline may mix in
    /// `(arc (start …) (mid …) (end …))` pieces; those are flattened, because a
    /// graphic polygon is a plain point list.
    private static func polygonPoints(_ pts: SExpression?) -> [Point] {
        var points: [Point] = []
        for element in pts?.arguments ?? [] {
            switch element.head {
            case "xy":
                if let point = point(element) { points.append(point) }
            case "arc":
                guard let start = element.child(named: "start").flatMap(point),
                      let mid = element.child(named: "mid").flatMap(point),
                      let end = element.child(named: "end").flatMap(point)
                else { continue }
                if points.last != start { points.append(start) }
                points += outlinePoints(of: arc(start: start, mid: mid, end: end)).dropFirst()
            default:
                continue
            }
        }
        if points.count > 1, points.first == points.last {
            points.removeLast()
        }
        return points
    }

    /// Converts KiCad's three-point arc into center, ends and direction.
    ///
    /// The arguments are already in our Y-up coordinates. Three collinear
    /// points make a straight line; an arc that ends where it starts is a full
    /// circle through `mid`.
    static func arc(start: Point, mid: Point, end: Point) -> FootprintGraphic.Shape {
        if start == end {
            let center = Point(x: start.x + (mid.x - start.x) / 2, y: start.y + (mid.y - start.y) / 2)
            return .circle(center: center, radius: start.distance(to: mid) / 2)
        }
        // Work relative to `start` to keep the squared terms small.
        let bx = Double((mid.x - start.x).nanometers), by = Double((mid.y - start.y).nanometers)
        let cx = Double((end.x - start.x).nanometers), cy = Double((end.y - start.y).nanometers)
        // Twice the signed area of the triangle start-mid-end: positive when the
        // path turns left (counter-clockwise).
        let d = 2 * (bx * cy - by * cx)
        let b2 = bx * bx + by * by
        let c2 = cx * cx + cy * cy
        guard abs(d) > 1e-9 * (b2 * c2).squareRoot() else {
            return .line(from: start, to: end)
        }
        let ux = (cy * b2 - by * c2) / d
        let uy = (bx * c2 - cx * b2) / d
        let center = Point(x: start.x + .nm(Int64(ux.rounded())), y: start.y + .nm(Int64(uy.rounded())))
        return .arc(center: center, from: start, to: end, clockwise: d < 0)
    }

    /// A KiCad 5 arc: centered on `center`, starting at `from` and sweeping
    /// `sweep` degrees. KiCad 5 finds the end with `RotatePoint(from, -sweep)`,
    /// so a positive sweep runs clockwise on screen, and so clockwise here.
    static func legacyArc(center: Point, from: Point, sweep: Double) -> FootprintGraphic.Shape {
        if abs(sweep) >= 360 {
            return .circle(center: center, radius: center.distance(to: from))
        }
        let to = Placement(position: center, rotation: .degrees(-sweep)).apply(to: from - center)
        return .arc(center: center, from: from, to: to, clockwise: sweep > 0)
    }

    // MARK: - Courtyard

    /// A closed outline built from the front courtyard graphics.
    ///
    /// Courtyards are usually drawn as separate lines and arcs in no particular
    /// order or direction (KiCad sorts them by coordinates when saving), so the
    /// pieces are chained end to end. A single rectangle, polygon or circle is
    /// used as it is. When the pieces don't form exactly one closed loop, the
    /// bounding rectangle of all of them is the safe answer: it can only make
    /// the part claim more room, never less.
    static func courtyard(from graphics: [FootprintGraphic]) -> Contour? {
        let shapes = graphics.filter { $0.layer == .courtyard && $0.side == .top }.map(\.shape)
        guard !shapes.isEmpty else { return nil }
        if shapes.count == 1, let contour = closedContour(shapes[0]) {
            return contour
        }
        if let contour = chain(shapes) {
            return contour
        }
        return Rect.bounding(shapes.flatMap(outlinePoints)).map { .rectangle($0) }
    }

    private static func closedContour(_ shape: FootprintGraphic.Shape) -> Contour? {
        switch shape {
        case .circle(let center, let radius):
            return radius > .zero ? .circle(center: center, radius: radius) : nil
        case .polygon(let points):
            guard points.count >= 3 else { return nil }
            return Contour(start: points[0], segments: points.dropFirst().map { .line(to: $0) } + [.line(to: points[0])])
        case .line, .arc:
            return nil
        }
    }

    /// One piece of a courtyard outline, traversable in either direction.
    private struct Edge {
        var from: Point
        var to: Point
        /// Nil for a straight line.
        var center: Point?
        var clockwise: Bool

        var reversed: Edge {
            Edge(from: to, to: from, center: center, clockwise: !clockwise)
        }

        func segment(endingAt end: Point) -> Contour.Segment {
            if let center { .arc(center: center, to: end, clockwise: clockwise) } else { .line(to: end) }
        }
    }

    /// Joins lines and arcs into one closed contour, or nil if they don't form
    /// exactly one loop.
    private static func chain(_ shapes: [FootprintGraphic.Shape]) -> Contour? {
        var remaining: [Edge] = []
        for shape in shapes {
            switch shape {
            case .line(let from, let to):
                if from != to { remaining.append(Edge(from: from, to: to, center: nil, clockwise: false)) }
            case .arc(let center, let from, let to, let clockwise):
                remaining.append(Edge(from: from, to: to, center: center, clockwise: clockwise))
            case .circle, .polygon:
                return nil
            }
        }
        guard !remaining.isEmpty else { return nil }

        // Ends written with the same decimals match exactly; the tolerance only
        // absorbs rounding in hand-edited or converted files.
        func matches(_ a: Point, _ b: Point) -> Bool {
            (a.x - b.x).magnitude <= .nm(1000) && (a.y - b.y).magnitude <= .nm(1000)
        }

        let first = remaining.removeFirst()
        let start = first.from
        var segments = [first.segment(endingAt: first.to)]
        var current = first.to
        while !matches(current, start) {
            guard let index = remaining.firstIndex(where: { matches($0.from, current) || matches($0.to, current) }) else {
                return nil
            }
            var edge = remaining.remove(at: index)
            if !matches(edge.from, current) {
                edge = edge.reversed
            }
            segments.append(edge.segment(endingAt: edge.to))
            current = edge.to
        }
        // Pieces left over mean a second loop or a stray line; don't guess.
        guard remaining.isEmpty, segments.count >= 2 else { return nil }

        // Land exactly on the start so the contour counts as closed.
        let last = segments.removeLast()
        if case .arc(let center, _, let clockwise) = last {
            segments.append(.arc(center: center, to: start, clockwise: clockwise))
        } else {
            segments.append(.line(to: start))
        }
        return Contour(start: start, segments: segments)
    }

    /// Points that bound a shape: ends and corners, with arcs and circles
    /// traced along their curve.
    private static func outlinePoints(of shape: FootprintGraphic.Shape) -> [Point] {
        switch shape {
        case .line(let from, let to):
            return [from, to]
        case .arc(let center, let from, let to, let clockwise):
            // `flattened` drops the end when it equals the start (a full turn).
            let points = Contour(start: from, segments: [.arc(center: center, to: to, clockwise: clockwise)]).flattened()
            return points.last == to ? points : points + [to]
        case .circle(let center, let radius):
            return Contour.circle(center: center, radius: radius).flattened()
        case .polygon(let points):
            return points
        }
    }

    // MARK: - 3D model

    /// The model's file name and placement.
    ///
    /// The values are kept as KiCad wrote them, in KiCad's 3D convention:
    /// millimeters in the footprint's Y-*up* frame with Z up from the board
    /// (KiCad flips Y when it builds the 3D scene, so these already match our
    /// axes), rotation in degrees applied about X, then Y, then Z with each
    /// angle negated (KiCad builds `Rz(-z)·Ry(-y)·Rx(-x)`), and scale applied
    /// first in the model's own axes. KiCad 5 files wrote the offset as
    /// `(at (xyz …))` in inches; it's converted to millimeters here.
    static func modelReference(from node: SExpression) -> ModelReference? {
        guard let path = node.arguments.first?.text, !path.isEmpty else { return nil }
        // KiCad paths use "/" but Windows-made libraries sometimes use "\".
        let fileName = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? path
        var name = fileName
        if let dot = fileName.lastIndex(of: "."), dot != fileName.startIndex {
            name = String(fileName[..<dot])
        }

        func xyz(_ name: String) -> [Double]? {
            guard let values = node.child(named: name)?.child(named: "xyz")?.arguments.compactMap(\.number), values.count == 3 else { return nil }
            return values
        }
        let offset = xyz("offset") ?? xyz("at").map { $0.map { $0 * 25.4 } } ?? [0, 0, 0]
        return ModelReference(name: name, offset: offset, rotation: xyz("rotate") ?? [0, 0, 0], scale: xyz("scale") ?? [1, 1, 1])
    }

    // MARK: - Helpers

    /// The first two numbers of a node such as `(at x y)` or `(xy x y)`, with
    /// Y flipped from KiCad's Y-down to our Y-up.
    private static func point(_ node: SExpression) -> Point? {
        guard let x = node.number(at: 0), let y = node.number(at: 1) else { return nil }
        return Point(x: .mm(x), y: .mm(-y))
    }

    private static func requiredPoint(_ node: SExpression, _ name: String) throws -> Point {
        guard let point = node.child(named: name).flatMap(point) else {
            throw KiCadImportError("\(node.head ?? "graphic"): missing (\(name) x y)")
        }
        return point
    }
}

extension Array where Element == Point {
    /// The points with the first repeated at the end, for stroking a loop.
    fileprivate var closedRing: [Point] {
        guard let first else { return self }
        return last == first ? self : self + [first]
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
