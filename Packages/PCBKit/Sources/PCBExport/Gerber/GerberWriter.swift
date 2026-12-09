import PCBCore

/// The shape of a Gerber aperture, in board millimeters.
enum ApertureShape: Hashable {
    case circle(diameter: Length)
    case rectangle(width: Length, height: Length)
    case obround(width: Length, height: Length)
    /// An instance of one of the macros in `ApertureMacro`, with its
    /// parameters in order.
    case macro(ApertureMacro, [Length])
    /// Any outline (a custom or trapezoid pad), relative to the flash point
    /// and already turned as it lies on the board. Each shape gets a macro
    /// of its own, written with outline primitives: every polygon's outer
    /// ring adds copper and its holes take it away again.
    case outline([Polygon])

    /// The aperture's template and parameters as they follow the D code;
    /// `outlineName` names the macro an `.outline` shape was given.
    func definition(outlineName: String? = nil) -> String {
        switch self {
        case .circle(let diameter):
            "C,\(gerberDecimal(diameter))"
        case .rectangle(let width, let height):
            "R,\(gerberDecimal(width))X\(gerberDecimal(height))"
        case .obround(let width, let height):
            "O,\(gerberDecimal(width))X\(gerberDecimal(height))"
        case .macro(let macro, let parameters):
            "\(macro.rawValue),\(parameters.map(gerberDecimal).joined(separator: "X"))"
        case .outline:
            outlineName ?? "PadOutline"
        }
    }

    /// The macro an `.outline` shape is flashed with, under `name`.
    func outlineMacro(named name: String) -> String? {
        guard case .outline(let polygons) = self else { return nil }
        var lines = ["%AM\(name)*", "0 Pad outline: copper rings, then the holes in them*"]
        func primitive(_ ring: [Point], exposure: Int) {
            guard ring.count >= 3 else { return }
            // The first point is repeated at the end: n vertices, n + 1 points.
            let points = (ring + [ring[0]]).map { "\(gerberDecimal($0.x)),\(gerberDecimal($0.y))" }
            lines.append("4,\(exposure),\(ring.count),")
            for (index, point) in points.enumerated() {
                lines.append(point + (index == points.count - 1 ? ",0*" : ","))
            }
        }
        // Larger polygons first, so a hole only clears what's under it and
        // an island inside a hole (a polygon of its own) is drawn after it.
        for polygon in polygons.sorted(by: { $0.outerArea > $1.outerArea }) {
            primitive(polygon.outer, exposure: 1)
            for hole in polygon.holes { primitive(hole, exposure: 0) }
        }
        lines[lines.count - 1] += "%"
        return lines.joined(separator: "\n")
    }
}

/// Aperture macros for pad shapes the standard apertures can't express.
///
/// Corner and end points are passed in already rotated rather than using
/// primitive rotation, because circle-primitive rotation is a late addition
/// to the spec that older viewers and CAM tools ignore.
enum ApertureMacro: String, CaseIterable {
    /// $1 corner radius, $2–$9 the four corner-circle centers.
    case roundRect = "RoundRect"
    /// $1–$8 the four corners.
    case rotatedRect = "RotRect"
    /// $1 width (the short side), $2–$5 the centers of the two end circles.
    case oval = "Oval"

    var definition: String {
        switch self {
        case .roundRect:
            """
            %AMRoundRect*
            0 Rectangle with rounded corners: $1 radius, $2-$9 corner circle centers*
            4,1,4,$2,$3,$4,$5,$6,$7,$8,$9,$2,$3,0*
            1,1,$1+$1,$2,$3*
            1,1,$1+$1,$4,$5*
            1,1,$1+$1,$6,$7*
            1,1,$1+$1,$8,$9*
            20,1,$1+$1,$2,$3,$4,$5,0*
            20,1,$1+$1,$4,$5,$6,$7,0*
            20,1,$1+$1,$6,$7,$8,$9,0*
            20,1,$1+$1,$8,$9,$2,$3,0*%
            """
        case .rotatedRect:
            """
            %AMRotRect*
            0 Rectangle at any angle: $1-$8 corners*
            4,1,4,$1,$2,$3,$4,$5,$6,$7,$8,$1,$2,0*%
            """
        case .oval:
            """
            %AMOval*
            0 Stadium at any angle: $1 width, $2-$5 end circle centers*
            1,1,$1,$2,$3*
            1,1,$1,$4,$5*
            20,1,$1,$2,$3,$4,$5,0*%
            """
        }
    }
}

/// Builds one Gerber X2 file (RS-274X, revision 2023.08).
///
/// Coordinates use the 4.6 format in millimeters, so the integer written for
/// a coordinate is exactly its value in nanometers: the model's `Length`
/// goes out with no rounding at all.
struct GerberWriter {
    private struct ApertureKey: Hashable {
        var shape: ApertureShape
        /// The X2 `.AperFunction` value. Part of the key because the attribute
        /// belongs to the aperture, so pads and tracks of the same size still
        /// need separate D codes.
        var function: String?
    }

    private enum Interpolation: String {
        case linear = "G01"
        case clockwise = "G02"
        case counterClockwise = "G03"
    }

    private let fileAttributes: [String]
    private var apertures: [ApertureKey: Int] = [:]
    private var apertureOrder: [ApertureKey] = []
    private var body: [String] = []
    private var currentAperture: Int?
    private var currentPoint: Point?
    private var interpolation: Interpolation?
    private var objectAttributes: [String] = []
    private var outOfRange = false

    /// - Parameters:
    ///   - fileFunction: e.g. "Copper,L1,Top".
    ///   - polarity: "Positive", or "Negative" for images that mark where
    ///     material is removed, such as solder mask openings.
    init(fileFunction: String, polarity: String = "Positive", options: ExportOptions) {
        fileAttributes = [
            "%TF.GenerationSoftware,Solderbird,Solderbird,\(gerberField(options.generatorVersion))*%",
            "%TF.CreationDate,\(iso8601(options.creationDate, timeZone: options.timeZone))*%",
            "%TF.SameCoordinates*%",
            "%TF.FileFunction,\(fileFunction)*%",
            "%TF.FilePolarity,\(polarity)*%",
        ]
    }

    // MARK: Objects

    mutating func flash(_ shape: ApertureShape, function: String? = nil, at point: Point, attributes: [String] = []) {
        setAttributes(attributes)
        select(shape, function: function)
        body.append("\(coordinates(point))D03*")
        currentPoint = point
    }

    /// Strokes a path with a round aperture: the start, then each segment.
    mutating func stroke(from start: Point, _ segments: [Contour.Segment], width: Length, function: String? = nil, attributes: [String] = []) {
        guard !segments.isEmpty else { return }
        setAttributes(attributes)
        select(.circle(diameter: width), function: function)
        path(from: start, segments)
    }

    mutating func stroke(_ contour: Contour, width: Length, function: String? = nil, attributes: [String] = []) {
        stroke(from: contour.start, contour.segments, width: width, function: function, attributes: attributes)
    }

    mutating func stroke(polyline points: [Point], width: Length, function: String? = nil, attributes: [String] = []) {
        guard let first = points.first else { return }
        // A single point still marks something, e.g. a period in text.
        let rest = points.count == 1 ? [first] : Array(points.dropFirst())
        stroke(from: first, rest.map { .line(to: $0) }, width: width, function: function, attributes: attributes)
    }

    /// Switches between adding copper (dark) and removing it again (clear)
    /// for the objects that follow.
    mutating func setPolarity(clear: Bool) {
        body.append(clear ? "%LPC*%" : "%LPD*%")
    }

    /// Fills the inside of a closed contour.
    mutating func fill(_ contour: Contour, attributes: [String] = []) {
        guard !contour.segments.isEmpty else { return }
        setAttributes(attributes)
        body.append("G36*")
        currentPoint = nil
        path(from: contour.start, contour.segments)
        body.append("G37*")
        currentPoint = nil
    }

    // MARK: Output

    func render() throws -> String {
        if outOfRange { throw ExportError.coordinateOutOfRange }
        var lines = ["G04 Generated by Solderbird*"]
        lines += fileAttributes
        lines += [
            "%FSLAX46Y46*%",
            "%MOMM*%",
            "%LPD*%",
            // Multi-quadrant arcs, the only mode the 2021+ spec allows.
            "G75*",
        ]
        let macros = Set(apertureOrder.compactMap { key -> ApertureMacro? in
            if case .macro(let macro, _) = key.shape { macro } else { nil }
        })
        for macro in ApertureMacro.allCases where macros.contains(macro) {
            lines.append(macro.definition)
        }
        // One macro per distinct outline, shared by every D code that
        // flashes it (a pad's copper and its mask opening differ anyway).
        var outlineNames: [ApertureShape: String] = [:]
        for key in apertureOrder where outlineNames[key.shape] == nil {
            let name = "PadOutline\(outlineNames.count + 1)"
            guard let macro = key.shape.outlineMacro(named: name) else { continue }
            outlineNames[key.shape] = name
            lines.append(macro)
        }
        for key in apertureOrder {
            if let function = key.function {
                lines.append("%TA.AperFunction,\(function)*%")
            }
            lines.append("%ADD\(apertures[key]!)\(key.shape.definition(outlineName: outlineNames[key.shape]))*%")
            if key.function != nil {
                lines.append("%TD*%")
            }
        }
        lines += body
        if !objectAttributes.isEmpty {
            lines.append("%TD*%")
        }
        lines.append("M02*")
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: Internals

    private mutating func path(from start: Point, _ segments: [Contour.Segment]) {
        if currentPoint != start {
            body.append("\(coordinates(start))D02*")
        }
        var current = start
        for segment in segments {
            switch segment {
            case .line(let end):
                setInterpolation(.linear)
                body.append("\(coordinates(end))D01*")
            case .arc(let center, let end, let clockwise):
                setInterpolation(clockwise ? .clockwise : .counterClockwise)
                let offset = center - current
                body.append("\(coordinates(end))I\(offset.x.nanometers)J\(offset.y.nanometers)D01*")
            }
            current = segment.end
        }
        currentPoint = current
    }

    private mutating func select(_ shape: ApertureShape, function: String?) {
        let key = ApertureKey(shape: shape, function: function)
        let code: Int
        if let existing = apertures[key] {
            code = existing
        } else {
            // D10 is the first code the spec leaves free for apertures.
            code = 10 + apertureOrder.count
            apertures[key] = code
            apertureOrder.append(key)
        }
        if currentAperture != code {
            body.append("D\(code)*")
            currentAperture = code
        }
    }

    private mutating func setInterpolation(_ mode: Interpolation) {
        if interpolation != mode {
            body.append("\(mode.rawValue)*")
            interpolation = mode
        }
    }

    /// Object attributes apply to every following object until deleted, so
    /// they are only rewritten when they change.
    private mutating func setAttributes(_ attributes: [String]) {
        guard attributes != objectAttributes else { return }
        if !objectAttributes.isEmpty {
            body.append("%TD*%")
        }
        for attribute in attributes {
            body.append("%TO\(attribute)*%")
        }
        objectAttributes = attributes
    }

    private mutating func coordinates(_ point: Point) -> String {
        // 4 integer digits: anything at or past 10 m can't be written.
        let limit: Int64 = 9_999_999_999
        if abs(point.x.nanometers) > limit || abs(point.y.nanometers) > limit {
            outOfRange = true
        }
        return "X\(point.x.nanometers)Y\(point.y.nanometers)"
    }
}

/// An X2 object attribute, e.g. `.P,R1,1`, with reserved characters escaped.
func objectAttribute(_ name: String, _ values: String...) -> String {
    ([name] + values.map(gerberField)).joined(separator: ",")
}

/// Escapes the characters Gerber reserves for its own syntax using the
/// spec's `\uXXXX` notation.
func gerberField(_ value: String) -> String {
    var result = ""
    for character in value.unicodeScalars {
        switch character {
        case "%", "*", ",", "\\":
            result += String(format: "\\u%04X", character.value)
        case "\n", "\r":
            result += " "
        default:
            result.unicodeScalars.append(character)
        }
    }
    return result
}

/// Exact millimeters for aperture sizes, e.g. "0.95" or "-0.4", built from
/// the integer nanometers so no floating point rounding creeps in.
func gerberDecimal(_ length: Length) -> String {
    decimalMillimeters(length, fractionDigits: 6)
}

/// Millimeters with at most `fractionDigits` decimals and trailing zeros
/// dropped.
func decimalMillimeters(_ length: Length, fractionDigits: Int, keepDecimalPoint: Bool = false) -> String {
    precondition((0...6).contains(fractionDigits))
    let step = Int64(pow(10, Double(6 - fractionDigits)))
    // Round half away from zero to the requested precision.
    var nanometers = length.nanometers
    let remainder = nanometers % step
    nanometers -= remainder
    if abs(remainder) * 2 >= step {
        nanometers += remainder < 0 ? -step : step
    }
    let negative = nanometers < 0
    let magnitude = abs(nanometers)
    var fraction = String(magnitude % 1_000_000)
    fraction = String(repeating: "0", count: 6 - fraction.count) + fraction
    while fraction.hasSuffix("0") { fraction.removeLast() }
    if fraction.isEmpty, keepDecimalPoint { fraction = "0" }
    let whole = String(magnitude / 1_000_000)
    let sign = negative ? "-" : ""
    return fraction.isEmpty ? sign + whole : "\(sign)\(whole).\(fraction)"
}

/// ISO 8601 with a numeric UTC offset, as the X2 `.CreationDate` attribute
/// requires (`Z` isn't in the spec's examples and some readers reject it).
func iso8601(_ date: Date, timeZone: TimeZone) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    let offset = timeZone.secondsFromGMT(for: date)
    let offsetMinutes = abs(offset) / 60
    return String(
        format: "%04d-%02d-%02dT%02d:%02d:%02d%c%02d:%02d",
        parts.year ?? 0, parts.month ?? 0, parts.day ?? 0,
        parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0,
        Int32(UInt8(ascii: offset < 0 ? "-" : "+")), offsetMinutes / 60, offsetMinutes % 60
    )
}
