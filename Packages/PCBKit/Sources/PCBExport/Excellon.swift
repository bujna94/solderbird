import PCBCore

/// Excellon drill files: one for plated holes, one for unplated, as fabs
/// expect, since plating is a separate process step.
enum ExcellonExport {
    private struct Tool: Hashable, Comparable {
        var diameter: Length
        var function: String

        static func < (lhs: Tool, rhs: Tool) -> Bool {
            (lhs.diameter, lhs.function) < (rhs.diameter, rhs.function)
        }
    }

    /// Decimals written for coordinates and tool sizes: 0.1 µm, far finer
    /// than any drill, and a precision every reader accepts.
    private static let fractionDigits = 4

    static func render(plated: Bool, model: ExportModel, options: ExportOptions) -> String {
        let holes = model.holes.filter { $0.plated == plated }
        let tools = Dictionary(grouping: holes) { Tool(diameter: $0.diameter, function: $0.function) }
        let platingType = plated ? "Plated,PTH" : "NonPlated,NPTH"

        var lines = [
            "M48",
            "; DRILL file {Solderbird \(options.generatorVersion)} date \(iso8601(options.creationDate, timeZone: options.timeZone))",
            "; FORMAT={-:-/ absolute / metric / decimal}",
            // X2 attributes in comments, which KiCad and most CAM tools read.
            "; #@! TF.CreationDate,\(iso8601(options.creationDate, timeZone: options.timeZone))",
            "; #@! TF.GenerationSoftware,Solderbird,Solderbird,\(options.generatorVersion)",
            "; #@! TF.FileFunction,\(plated ? "Plated" : "NonPlated"),1,\(model.layerCount),\(plated ? "PTH" : "NPTH")",
            "FMAT,2",
            "METRIC",
        ]
        let ordered = tools.keys.sorted()
        for (index, tool) in ordered.enumerated() {
            lines.append("; #@! TA.AperFunction,\(platingType),\(tool.function)")
            lines.append("T\(index + 1)C\(number(tool.diameter))")
        }
        lines += ["%", "G90", "G05"]
        for (index, tool) in ordered.enumerated() {
            lines.append("T\(index + 1)")
            // Sort so the output doesn't depend on design order, which keeps
            // re-exports diffable.
            let toolHoles = tools[tool, default: []].sorted { ($0.start.x, $0.start.y) < ($1.start.x, $1.start.y) }
            for hole in toolHoles {
                if let end = hole.slotEnd {
                    // G85: a routed slot from the first point to the second.
                    lines.append("\(coordinates(hole.start))G85\(coordinates(end))")
                } else {
                    lines.append(coordinates(hole.start))
                }
            }
        }
        lines.append("M30")
        return lines.joined(separator: "\n") + "\n"
    }

    private static func coordinates(_ point: Point) -> String {
        "X\(number(point.x))Y\(number(point.y))"
    }

    /// Always with a decimal point, so readers never fall back to guessing
    /// zero suppression.
    private static func number(_ length: Length) -> String {
        decimalMillimeters(length, fractionDigits: fractionDigits, keepDecimalPoint: true)
    }
}
