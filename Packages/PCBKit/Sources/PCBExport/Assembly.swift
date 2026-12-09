import PCBCore

/// The bill of materials: one row per distinct part, listing every place it
/// goes.
enum BOMExport {
    private struct Group {
        var value: String
        var footprint: String
        var mpn: String
        var symbol: String
        var references: [String]

        /// What the line is: its value, or failing that its part number or
        /// the name of its symbol, so no line goes out blank.
        var comment: String {
            [value, mpn, symbol].first { !$0.isEmpty } ?? ""
        }
    }

    static func csv(for design: Design, options: ExportOptions) -> String {
        var groups: [[String]: Group] = [:]
        for part in design.parts {
            let value = part.value ?? ""
            let footprint = footprintName(part.library.footprint)
            let mpn = part.mpn ?? ""
            // Identical value, package and part number means one line item
            // and one reel at assembly. Parts with neither a value nor a
            // part number are told apart by what they are: two different
            // chips in the same package aren't one line.
            let symbol = value.isEmpty && mpn.isEmpty ? footprintName(part.library.symbol ?? "") : ""
            let key = [value, footprint, mpn, symbol]
            groups[key, default: Group(value: value, footprint: footprint, mpn: mpn, symbol: symbol, references: [])].references.append(part.reference)
        }
        let rows = groups.values
            .map { group in
                var group = group
                group.references.sort(by: naturalLess)
                return group
            }
            .sorted { naturalLess($0.references[0], $1.references[0]) }

        var lines: [[String]]
        switch options.bomFormat {
        case .jlcpcb:
            lines = [["Comment", "Designator", "Footprint", "LCSC Part #"]]
            for group in rows {
                lines.append([
                    group.comment,
                    group.references.joined(separator: ","),
                    group.footprint,
                    options.lcscPartNumbers[group.mpn] ?? "",
                ])
            }
        case .generic:
            lines = [["Designator", "Quantity", "Value", "Footprint", "MPN", "Manufacturer"]]
            for group in rows {
                lines.append([
                    group.references.joined(separator: ","),
                    String(group.references.count),
                    group.value.isEmpty ? group.comment : group.value,
                    group.footprint,
                    group.mpn,
                    options.manufacturers[group.mpn] ?? "",
                ])
            }
        }
        return csvText(lines)
    }

    /// The name without its library, e.g. "R_0603_1608Metric" from
    /// "Resistor_SMD:R_0603_1608Metric": what assembly houses match packages on.
    static func footprintName(_ id: String) -> String {
        id.split(separator: ":").last.map(String.init) ?? id
    }
}

/// The pick-and-place list (JLCPCB calls it CPL): where each part's origin
/// sits and how it's turned, for the assembly machine.
///
/// JLCPCB's feeders hold some packages at a different zero rotation than the
/// footprint libraries do, so certain packages may need a per-package
/// rotation correction table here later.
enum PickAndPlaceExport {
    static func csv(for design: Design) -> String {
        var lines = [["Designator", "Mid X", "Mid Y", "Layer", "Rotation"]]
        for part in design.parts.sorted(by: { naturalLess($0.reference, $1.reference) }) {
            let placement = part.placement
            let center = centroid(of: part, in: design)
            lines.append([
                part.reference,
                millimeters(center.x),
                millimeters(center.y),
                placement.side == .top ? "Top" : "Bottom",
                degrees(placement.rotation),
            ])
        }
        return csvText(lines)
    }

    /// The middle of the part's pads. Assembly houses place parts by their
    /// center, and a footprint's origin isn't always there: through-hole
    /// connectors often have it on pin 1.
    static func centroid(of part: Part, in design: Design) -> Point {
        let centers = design.footprint(of: part)?.pads.filter(\.kind.hasCopper).map { part.placement.apply(to: $0.position) } ?? []
        return Rect.bounding(centers)?.center ?? part.placement.position
    }

    /// JLCPCB reads the unit from a "mm" suffix.
    private static func millimeters(_ length: Length) -> String {
        decimalMillimeters(length, fractionDigits: 4) + "mm"
    }

    /// Degrees in [0, 360), without trailing zeros.
    private static func degrees(_ angle: Angle) -> String {
        decimalMillimeters(.nm(angle.normalized.millidegrees * 1000), fractionDigits: 3)
    }
}

/// RFC 4180 CSV: fields with commas, quotes or line breaks are quoted.
func csvText(_ rows: [[String]]) -> String {
    rows.map { row in
        row.map { field in
            guard field.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) else { return field }
            return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        .joined(separator: ",")
    }
    .joined(separator: "\r\n") + "\r\n"
}

/// Orders strings the way people read designators: "C2" before "C10".
func naturalLess(_ lhs: String, _ rhs: String) -> Bool {
    let left = naturalChunks(lhs)
    let right = naturalChunks(rhs)
    for (a, b) in zip(left, right) where a != b {
        switch (a, b) {
        case (.number(let x), .number(let y)):
            // Compare by magnitude without parsing, so long digit runs can't
            // overflow.
            let leftDigits = x.drop(while: { $0 == "0" })
            let rightDigits = y.drop(while: { $0 == "0" })
            if leftDigits.count != rightDigits.count { return leftDigits.count < rightDigits.count }
            if leftDigits != rightDigits { return leftDigits < rightDigits }
        case (.text(let x), .text(let y)):
            let x = x.lowercased(), y = y.lowercased()
            if x != y { return x < y }
        case (.number, .text):
            return true
        case (.text, .number):
            return false
        }
    }
    return left.count != right.count ? left.count < right.count : lhs < rhs
}

private enum NaturalChunk: Equatable {
    case text(String)
    case number(String)
}

private func naturalChunks(_ string: String) -> [NaturalChunk] {
    var chunks: [NaturalChunk] = []
    var current = ""
    var currentIsDigits = false
    for character in string {
        let isDigit = character.isASCII && character.isNumber
        if !current.isEmpty, isDigit != currentIsDigits {
            chunks.append(currentIsDigits ? .number(current) : .text(current))
            current = ""
        }
        current.append(character)
        currentIsDigits = isDigit
    }
    if !current.isEmpty {
        chunks.append(currentIsDigits ? .number(current) : .text(current))
    }
    return chunks
}
