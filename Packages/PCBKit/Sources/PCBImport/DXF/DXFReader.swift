import PCBCore

/// Reads ASCII DXF files, R12 through R2018.
///
/// A DXF file is a flat list of group code / value line pairs. The reader
/// keeps only what a board outline needs: the unit from the HEADER and the
/// curves from the ENTITIES section. Everything else (tables, blocks,
/// objects, handles, subclass markers, extended data) is skipped, so files
/// from any tool that writes valid DXF load the same way.
public enum DXFReader {
    public static func read(_ data: Data) throws(DXFImportError) -> DXFDocument {
        if data.starts(with: Data("AutoCAD Binary DXF".utf8)) {
            throw .binaryDXF
        }
        // R2007 and later are UTF-8. Older files use the writer's ANSI code
        // page, almost always Windows-1252; it decodes any bytes, so the
        // fallback never fails.
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) else {
            throw .notDXF
        }
        return try read(text)
    }

    public static func read(_ text: String) throws(DXFImportError) -> DXFDocument {
        let tags = try tags(in: text)
        var document = DXFDocument()
        var foundSection = false
        var index = 0
        while index < tags.count {
            let tag = tags[index]
            index += 1
            guard tag.code == 0 else { continue }
            if tag.value == "EOF" { break }
            guard tag.value == "SECTION", index < tags.count, tags[index].code == 2 else { continue }
            foundSection = true
            let name = tags[index].value
            index += 1
            let end = tags[index...].firstIndex { $0.code == 0 && $0.value == "ENDSEC" } ?? tags.endIndex
            switch name {
            case "HEADER":
                readHeader(tags[index..<end], into: &document)
            case "ENTITIES":
                readEntities(tags[index..<end], into: &document)
            default:
                break
            }
            index = end
        }
        guard foundSection else { throw .notDXF }
        return document
    }

    // MARK: - Tags

    struct Tag {
        var code: Int
        var value: String
    }

    private static func tags(in text: String) throws(DXFImportError) -> [Tag] {
        // Splitting on `isNewline` handles \n, \r\n and \r alike, since Swift
        // treats \r\n as a single character.
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        if lines.first?.hasPrefix("\u{FEFF}") == true {
            lines[0] = lines[0].dropFirst()
        }
        while let last = lines.last, last.allSatisfy(\.isWhitespace) {
            lines.removeLast()
        }
        var tags: [Tag] = []
        tags.reserveCapacity(lines.count / 2)
        var index = 0
        while index + 1 < lines.count {
            guard let code = Int(lines[index].trimmingCharacters(in: .whitespaces)) else {
                throw .malformed(line: index + 1)
            }
            // 999 is a comment.
            if code != 999 {
                tags.append(Tag(code: code, value: lines[index + 1].trimmingCharacters(in: .whitespaces)))
            }
            index += 2
        }
        return tags
    }

    // MARK: - Header

    private static func readHeader(_ tags: ArraySlice<Tag>, into document: inout DXFDocument) {
        var variable = ""
        for tag in tags {
            switch tag.code {
            case 9:
                variable = tag.value
            case 1 where variable == "$ACADVER":
                document.version = tag.value
            case 70 where variable == "$INSUNITS":
                guard let code = Int(tag.value) else { break }
                if let unit = DXFUnit(rawValue: code) {
                    document.unit = unit
                } else {
                    document.unit = .unitless
                    document.unknownUnitCode = code
                }
            default:
                break
            }
        }
    }

    // MARK: - Entities

    /// One entity's group codes, from its `0` tag up to the next one.
    struct Record {
        var type: String
        var tags: ArraySlice<Tag>

        func string(_ code: Int) -> String? {
            tags.first { $0.code == code }?.value
        }

        /// Numbers past a billion drawing units, or not numbers at all
        /// ("nan", "inf"), are treated as missing: no real outline has them,
        /// and the geometry downstream can't take them.
        func double(_ code: Int) -> Double? {
            guard let value = string(code).flatMap({ Double($0) }), value.isFinite, abs(value) <= 1e9 else { return nil }
            return value
        }

        func int(_ code: Int) -> Int? {
            string(code).flatMap { Int($0) }
        }

        /// The point whose X is in group `code` and whose Y and Z follow in
        /// `code + 10` and `code + 20`.
        func vector(_ code: Int) -> DXFVector? {
            guard let x = double(code), let y = double(code + 10) else { return nil }
            return DXFVector(x, y, double(code + 20) ?? 0)
        }

        var extrusion: DXFVector {
            vector(210).flatMap { $0.z == 0 && $0.x == 0 && $0.y == 0 ? nil : $0 } ?? .up
        }

        var layer: String {
            string(8) ?? "0"
        }

        /// Entities in paper space belong to a printed sheet (title block,
        /// viewport frames), not to the model.
        var isInPaperSpace: Bool {
            int(67) == 1
        }
    }

    /// Geometry this reader can't turn into an outline. Annotation such as
    /// TEXT or DIMENSION is dropped without being listed.
    private static let reportedUnsupportedTypes: Set<String> = [
        "3DSOLID", "BODY", "REGION", "SURFACE", "MESH", "HELIX", "MLINE", "RAY", "XLINE", "3DFACE",
    ]

    private static func readEntities(_ tags: ArraySlice<Tag>, into document: inout DXFDocument) {
        var records: [Record] = []
        var start = tags.startIndex
        while start < tags.endIndex {
            var end = start + 1
            while end < tags.endIndex, tags[end].code != 0 { end += 1 }
            if tags[start].code == 0 {
                records.append(Record(type: tags[start].value, tags: tags[(start + 1)..<end]))
            }
            start = end
        }

        var index = 0
        while index < records.count {
            let record = records[index]
            index += 1
            if record.type == "POLYLINE" {
                // A POLYLINE's vertices follow it as separate VERTEX entities,
                // ended by SEQEND.
                var vertices: [Record] = []
                while index < records.count, records[index].type == "VERTEX" {
                    vertices.append(records[index])
                    index += 1
                }
                if index < records.count, records[index].type == "SEQEND" { index += 1 }
                guard !record.isInPaperSpace else { continue }
                if let polyline = polyline(record, vertices: vertices) {
                    document.entities.append(DXFEntity(layer: record.layer, kind: .polyline(polyline)))
                } else {
                    document.skippedEntities["POLYLINE mesh", default: 0] += 1
                }
                continue
            }
            guard !record.isInPaperSpace else { continue }
            if let kind = kind(of: record) {
                document.entities.append(DXFEntity(layer: record.layer, kind: kind))
            } else if reportedUnsupportedTypes.contains(record.type) {
                document.skippedEntities[record.type, default: 0] += 1
            }
        }
    }

    private static func kind(of record: Record) -> DXFEntity.Kind? {
        switch record.type {
        case "LINE":
            guard let start = record.vector(10), let end = record.vector(11) else { return nil }
            return .line(start: start, end: end)
        case "ARC":
            guard let center = record.vector(10), let radius = record.double(40) else { return nil }
            return .arc(
                center: center,
                radius: radius,
                startAngle: record.double(50) ?? 0,
                endAngle: record.double(51) ?? 360,
                extrusion: record.extrusion
            )
        case "CIRCLE":
            guard let center = record.vector(10), let radius = record.double(40) else { return nil }
            return .circle(center: center, radius: radius, extrusion: record.extrusion)
        case "LWPOLYLINE":
            return .polyline(lightweightPolyline(record))
        case "SPLINE":
            return .spline(spline(record))
        case "ELLIPSE":
            guard let center = record.vector(10), let majorAxis = record.vector(11) else { return nil }
            return .ellipse(DXFEllipse(
                center: center,
                majorAxis: majorAxis,
                ratio: record.double(40) ?? 1,
                startParameter: record.double(41) ?? 0,
                endParameter: record.double(42) ?? 2 * .pi,
                extrusion: record.extrusion
            ))
        case "INSERT":
            return .insert(blockName: record.string(2) ?? "")
        default:
            return nil
        }
    }

    private static func lightweightPolyline(_ record: Record) -> DXFPolyline {
        // Vertex groups repeat in order: 10 and 20 start a vertex, and the
        // optional 42 after them is that vertex's bulge.
        var vertices: [DXFPolyline.Vertex] = []
        for tag in record.tags {
            switch tag.code {
            case 10:
                vertices.append(DXFPolyline.Vertex(DXFVector(Double(tag.value) ?? 0, 0)))
            case 20 where !vertices.isEmpty:
                vertices[vertices.count - 1].point.y = Double(tag.value) ?? 0
            case 42 where !vertices.isEmpty:
                vertices[vertices.count - 1].bulge = Double(tag.value) ?? 0
            default:
                break
            }
        }
        let flags = record.int(70) ?? 0
        return DXFPolyline(vertices: vertices, isClosed: flags & 1 != 0, extrusion: record.extrusion)
    }

    /// A 2D or 3D POLYLINE, or nil for polygon and polyface meshes.
    private static func polyline(_ record: Record, vertices: [Record]) -> DXFPolyline? {
        let flags = record.int(70) ?? 0
        let isMesh = flags & (16 | 64) != 0
        guard !isMesh else { return nil }
        let is3D = flags & 8 != 0
        let points: [DXFPolyline.Vertex] = vertices.compactMap { vertex in
            // Spline frame control points (flag 16) aren't on the curve; the
            // fitted vertices (flag 8) that follow them are.
            let vertexFlags = vertex.int(70) ?? 0
            guard vertexFlags & 16 == 0, let point = vertex.vector(10) else { return nil }
            return DXFPolyline.Vertex(point, bulge: is3D ? 0 : vertex.double(42) ?? 0)
        }
        // 3D polyline vertices are world coordinates, not relative to an
        // extrusion direction.
        return DXFPolyline(vertices: points, isClosed: flags & 1 != 0, extrusion: is3D ? .up : record.extrusion)
    }

    private static func spline(_ record: Record) -> DXFSpline {
        var spline = DXFSpline(degree: record.int(71) ?? 3, isClosed: (record.int(70) ?? 0) & 1 != 0)
        for tag in record.tags {
            let value = Double(tag.value) ?? 0
            switch tag.code {
            case 10: spline.controlPoints.append(DXFVector(value, 0))
            case 20 where !spline.controlPoints.isEmpty: spline.controlPoints[spline.controlPoints.count - 1].y = value
            case 30 where !spline.controlPoints.isEmpty: spline.controlPoints[spline.controlPoints.count - 1].z = value
            case 11: spline.fitPoints.append(DXFVector(value, 0))
            case 21 where !spline.fitPoints.isEmpty: spline.fitPoints[spline.fitPoints.count - 1].y = value
            case 31 where !spline.fitPoints.isEmpty: spline.fitPoints[spline.fitPoints.count - 1].z = value
            case 40: spline.knots.append(value)
            case 41: spline.weights.append(value)
            default: break
            }
        }
        return spline
    }
}
