import PCBCore

public enum DXFImportError: Error, Hashable, Sendable {
    case binaryDXF
    case notDXF
    /// A line that should hold a group code doesn't. Lines count from 1.
    case malformed(line: Int)
    /// Nothing on the chosen layers is a line, arc or curve.
    case noGeometry
    /// No set of entities closes into a loop.
    case noClosedOutline(openSegments: Int)
}

extension DXFImportError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .binaryDXF:
            "Binary DXF files aren't supported. Save the drawing as ASCII DXF and try again."
        case .notDXF:
            "The file isn't a DXF drawing."
        case .malformed(let line):
            "The DXF is damaged: line \(line) should hold a group code number."
        case .noGeometry:
            "The DXF has no lines, arcs or curves to make a board outline from. If the outline is a block, explode it in your CAD tool first."
        case .noClosedOutline(let openSegments):
            "The DXF has no closed outline: \(openSegments) \(openSegments == 1 ? "segment doesn't" : "segments don't") join up into a closed shape. Check that the corners of the outline meet."
        }
    }
}

public struct DXFImportOptions: Hashable, Sendable {
    /// Only entities on these layers are imported. Nil imports every layer.
    public var layers: Set<String>?
    /// Circles up to this diameter inside the outline become mounting holes;
    /// larger ones become cutouts.
    public var maxHoleDiameter: Length
    /// How far apart two ends may be and still count as joined. Nil picks one
    /// from the drawing's size: 10 µm for drawings 200 mm across or larger,
    /// 1/20 000 of the size below that, and never less than 1 µm. That covers
    /// coordinates rounded to six significant digits, which is what many
    /// tools write, without merging the ends of genuinely tiny features.
    public var joinTolerance: Length?
    /// Largest distance between a spline or ellipse and the straight lines
    /// that replace it.
    public var curveTolerance: Length

    public init(
        layers: Set<String>? = nil,
        maxHoleDiameter: Length = .mm(8),
        joinTolerance: Length? = nil,
        curveTolerance: Length = .mm(0.005)
    ) {
        self.layers = layers
        self.maxHoleDiameter = maxHoleDiameter
        self.joinTolerance = joinTolerance
        self.curveTolerance = curveTolerance
    }
}

public struct DXFImportResult: Hashable, Sendable {
    /// The board edge, counter-clockwise, with its bounding box's lower-left
    /// corner at the origin.
    public var outline: Contour
    /// Closed shapes inside the outline that are cut out of the board,
    /// counter-clockwise.
    public var cutouts: [Contour]
    /// Small circles inside the outline.
    public var holes: [MountingHole]
    /// Things the user should know about, such as ignored entities or an
    /// assumed unit. Each is a full sentence.
    public var warnings: [String]
    /// The unit the file declares.
    public var detectedUnit: DXFUnit
    /// The unit the coordinates were read in: the override if one was given,
    /// otherwise the detected unit, with `.unitless` read as millimeters.
    public var unit: DXFUnit
    /// Every layer in the drawing that holds entities, including ones the
    /// layer filter left out.
    public var layers: [String]
    /// Where the board's origin was in the drawing, in millimeters. Everything
    /// was moved by minus this.
    public var drawingOrigin: Point

    /// A board with this outline, cutouts and holes, and default stackup and
    /// rules.
    public var board: Board {
        Board(outline: .custom(outline), cutouts: cutouts, holes: holes)
    }
}

/// Turns a DXF drawing into a board outline with cutouts and mounting holes.
///
/// The largest closed shape is the outline. Shapes inside it are cutouts,
/// except small circles, which become mounting holes. Lines and arcs keep
/// their exact geometry; only splines and ellipses are approximated.
public enum DXFBoardImporter {
    public static func importBoard(
        from data: Data,
        unitOverride: DXFUnit? = nil,
        options: DXFImportOptions = DXFImportOptions()
    ) throws(DXFImportError) -> DXFImportResult {
        try importBoard(from: DXFReader.read(data), unitOverride: unitOverride, options: options)
    }

    public static func importBoard(
        from document: DXFDocument,
        unitOverride: DXFUnit? = nil,
        options: DXFImportOptions = DXFImportOptions()
    ) throws(DXFImportError) -> DXFImportResult {
        var warnings: [String] = []

        let unit: DXFUnit
        if let unitOverride {
            unit = unitOverride == .unitless ? .millimeters : unitOverride
        } else if document.unit == .unitless {
            unit = .millimeters
            if let code = document.unknownUnitCode {
                warnings.append("The DXF uses an unknown unit (code \(code)); assuming millimeters.")
            } else {
                warnings.append("The DXF doesn't say which unit it uses; assuming millimeters.")
            }
        } else {
            unit = document.unit
        }
        let scale = unit.millimetersPerUnit ?? 1

        let entities = document.entities.filter { options.layers?.contains($0.layer) ?? true }
        let blockReferences = entities.count { if case .insert = $0.kind { true } else { false } }
        if blockReferences > 0 {
            warnings.append("Ignored \(count: blockReferences, "block reference"). Explode blocks in your CAD tool to import their geometry.")
        }
        for (type, count) in document.skippedEntities.sorted(by: { $0.key < $1.key }) {
            warnings.append("Ignored \(count: count, "\(type) entity", plural: "\(type) entities"), which can't be part of an outline.")
        }

        var builder = PathBuilder(scale: scale, curveTolerance: options.curveTolerance.millimeters)
        let paths = entities.flatMap { builder.paths(for: $0.kind) }.compactMap(\.withoutDegenerateParts)
        if builder.tiltedEntityCount > 0 {
            warnings.append("Ignored \(count: builder.tiltedEntityCount, "entity", plural: "entities") not drawn flat in the XY plane.")
        }
        if builder.invalidSplineCount > 0 {
            warnings.append("\(count: builder.invalidSplineCount, "spline has", plural: "splines have") invalid knots and may be slightly off.")
        }
        guard !paths.isEmpty else { throw .noGeometry }

        let tolerance = options.joinTolerance?.millimeters ?? automaticTolerance(for: paths)
        let chained = LoopChainer(tolerance: tolerance).chain(paths)
        var openSegments = chained.openPathCount
        if chained.duplicateCount > 0 {
            warnings.append("Ignored \(count: chained.duplicateCount, "duplicate segment").")
        }
        if chained.hasBranches {
            warnings.append("Some segment ends meet more than one other segment, so the shapes may not be traced as drawn.")
        }

        var loops: [Loop] = []
        var duplicateLoops = 0
        for path in chained.loops {
            guard let loop = Loop(path, tolerance: tolerance) else {
                openSegments += path.primitives.count
                continue
            }
            if loops.contains(where: { $0.duplicates(loop, tolerance: tolerance) }) {
                duplicateLoops += 1
                continue
            }
            loops.append(loop)
        }
        if duplicateLoops > 0 {
            warnings.append("Ignored \(count: duplicateLoops, "closed shape") drawn twice.")
        }
        if openSegments > 0 {
            warnings.append("Ignored \(count: openSegments, "segment") that \(openSegments == 1 ? "doesn't" : "don't") form a closed shape.")
        }
        guard let outlineIndex = loops.indices.max(by: { loops[$0].area < loops[$1].area }) else {
            throw .noClosedOutline(openSegments: openSegments)
        }

        let outline = loops[outlineIndex]
        var inside: [Loop] = []
        var outsideCount = 0
        for (index, loop) in loops.enumerated() where index != outlineIndex {
            if loop.isInside(outline) {
                inside.append(loop)
            } else {
                outsideCount += 1
            }
        }
        if outsideCount > 0 {
            warnings.append("Ignored \(count: outsideCount, "closed shape") outside the board outline.")
        }

        // A shape inside a cutout would be a loose piece of board.
        var nestedCount = 0
        let topLevel = inside.filter { loop in
            let isNested = inside.contains { $0.area > loop.area && loop.isInside($0) }
            if isNested { nestedCount += 1 }
            return !isNested
        }
        if nestedCount > 0 {
            warnings.append("Ignored \(count: nestedCount, "shape") inside a cutout.")
        }

        let origin = outline.lowerLeft
        var cutouts: [Contour] = []
        var holes: [MountingHole] = []
        for loop in topLevel {
            if let circle = loop.circle, circle.diameter <= options.maxHoleDiameter {
                holes.append(MountingHole(position: circle.center - origin, diameter: circle.diameter))
            } else {
                cutouts.append(loop.contour.translated(by: Point.zero - origin))
            }
        }

        let outlineContour = outline.contour.translated(by: Point.zero - origin)
        let size = outlineContour.bounds
        let largestSide = max(size.width, size.height)
        if largestSide < .mm(5) || largestSide > .mm(2000) {
            warnings.append("The outline is \(size.width) × \(size.height) when read in \(unit.name). If that's wrong, pick a different unit.")
        }

        return DXFImportResult(
            outline: outlineContour,
            cutouts: cutouts,
            holes: holes,
            warnings: warnings,
            detectedUnit: document.unit,
            unit: unit,
            layers: document.layers,
            drawingOrigin: origin
        )
    }

    private static func automaticTolerance(for paths: [Path]) -> Double {
        let ends = paths.flatMap { [$0.start, $0.end] }
        let xs = ends.map(\.x), ys = ends.map(\.y)
        let extent = max((xs.max() ?? 0) - (xs.min() ?? 0), (ys.max() ?? 0) - (ys.min() ?? 0))
        return max(0.001, min(0.01, extent / 20_000))
    }
}

/// A closed path ready to become a contour, with what classification needs.
private struct Loop {
    var contour: Contour
    var area: Double
    var circle: (center: Point, diameter: Length)?
    /// The lower-left corner of the exact bounding box. `Contour.bounds`
    /// works on a flattened copy, which can miss an arc's extreme by a few
    /// micrometers and would leave holes at slightly odd coordinates.
    var lowerLeft: Point
    /// The flattened contour, kept for the many containment tests.
    var polygon: [Point] = []

    init?(_ path: Path, tolerance: Double) {
        var path = path
        // A path going out and straight back encloses nothing.
        guard abs(path.signedArea) > tolerance * tolerance else { return nil }
        if path.signedArea < 0 { path = path.reversed }
        area = path.signedArea
        lowerLeft = Point.mm(path.lowerLeft.x, path.lowerLeft.y)

        // Circles, including ones drawn as several arcs, become exact circles
        // so they can turn into mounting holes.
        if case .arc(let center, let from, _, _) = path.primitives[0] {
            let radius = from.distance(to: center)
            var sweep = 0.0
            let isCircle = path.primitives.allSatisfy { primitive in
                guard case .arc(let c, let f, _, let s) = primitive else { return false }
                sweep += s
                return c.distance(to: center) <= tolerance && abs(f.distance(to: c) - radius) <= tolerance
            }
            if isCircle, abs(sweep - 2 * .pi) < 1e-6 {
                let centerPoint = Point.mm(center.x, center.y)
                circle = (centerPoint, .mm(2 * radius))
                contour = .circle(center: centerPoint, radius: .mm(radius))
                polygon = contour.flattened()
                return
            }
        }

        guard let contour = Self.contour(path) else { return nil }
        self.contour = contour
        polygon = contour.flattened()
    }

    /// Rounds the path to whole nanometers. Each segment starts where the
    /// previous one ended, so ends that only met within tolerance are joined
    /// exactly, and the last segment ends exactly at the start.
    private static func contour(_ path: Path) -> Contour? {
        func point(_ vec: Vec) -> Point { Point.mm(vec.x, vec.y) }
        let start = point(path.start)
        var current = start
        var segments: [Contour.Segment] = []
        for (index, primitive) in path.primitives.enumerated() {
            let end = index == path.primitives.count - 1 ? start : point(primitive.to)
            switch primitive {
            case .line:
                guard end != current else { continue }
                segments.append(.line(to: end))
            case .arc(let center, _, _, let sweep):
                // Ends that round to the same point would read as a full circle.
                guard end != current || abs(sweep) > .pi else { continue }
                segments.append(.arc(center: point(center), to: end, clockwise: sweep < 0))
            }
            current = end
        }
        guard !segments.isEmpty else { return nil }
        return Contour(start: start, segments: segments)
    }

    /// Whether most of this loop lies inside `other`. A majority vote over
    /// points along the edge tolerates shapes that touch the other's edge.
    func isInside(_ other: Loop) -> Bool {
        let step = max(1, polygon.count / 64)
        let samples = stride(from: 0, to: polygon.count, by: step).map { polygon[$0] }
        let insideCount = samples.count { other.polygonContains($0) }
        return insideCount * 2 > samples.count
    }

    /// Even-odd test against the cached polygon; `Contour.contains` would
    /// flatten the contour again for every point.
    private func polygonContains(_ point: Point) -> Bool {
        let px = Double(point.x.nanometers), py = Double(point.y.nanometers)
        var inside = false
        for (a, b) in zip(polygon, polygon.dropFirst() + polygon.prefix(1)) {
            let (ax, ay) = (Double(a.x.nanometers), Double(a.y.nanometers))
            let (bx, by) = (Double(b.x.nanometers), Double(b.y.nanometers))
            if (ay > py) != (by > py), px < (bx - ax) * (py - ay) / (by - ay) + ax {
                inside.toggle()
            }
        }
        return inside
    }

    func duplicates(_ other: Loop, tolerance: Double) -> Bool {
        let a = contour.bounds, b = other.contour.bounds
        let slack = Length.mm(tolerance)
        return abs(area - other.area) <= max(area, other.area) * 1e-6
            && (a.min.x - b.min.x).magnitude <= slack && (a.min.y - b.min.y).magnitude <= slack
            && (a.max.x - b.max.x).magnitude <= slack && (a.max.y - b.max.y).magnitude <= slack
    }
}

extension Path {
    /// The path without zero-length lines and non-finite coordinates, or nil
    /// when nothing is left.
    fileprivate var withoutDegenerateParts: Path? {
        let kept = primitives.filter { primitive in
            let finite = [primitive.from, primitive.to].allSatisfy { $0.x.isFinite && $0.y.isFinite }
            guard finite else { return false }
            if case .line(let from, let to) = primitive { return from.distance(to: to) > 1e-9 }
            return true
        }
        return kept.isEmpty ? nil : Path(primitives: kept, isClosed: isClosed)
    }
}

extension Contour {
    fileprivate func translated(by offset: Point) -> Contour {
        Contour(start: start + offset, segments: segments.map { segment in
            switch segment {
            case .line(let end):
                .line(to: end + offset)
            case .arc(let center, let end, let clockwise):
                .arc(center: center + offset, to: end + offset, clockwise: clockwise)
            }
        })
    }
}

extension String.StringInterpolation {
    /// "1 hole", "3 holes".
    fileprivate mutating func appendInterpolation(count: Int, _ singular: String, plural: String? = nil) {
        appendLiteral("\(count) \(count == 1 ? singular : plural ?? singular + "s")")
    }
}
