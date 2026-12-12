import Testing
@testable import PCBAI

/// The API checks tool and output schemas before running anything; a
/// schema it rejects breaks Start and Ask Claude for everyone.
struct ToolSchemaTests {
    /// Every enum sits on one plain type its values all have. The API
    /// rejected `"type": ["string", "null"]` with an enum that included null
    /// ("Enum value 'signal' does not match declared type").
    @Test func enumsHaveOnePlainType() {
        var problems: [String] = []
        func walk(_ value: JSONValue, path: String) {
            switch value {
            case .object(let object):
                if let values = object["enum"]?.arrayValue {
                    if case .string(let type)? = object["type"] {
                        for item in values {
                            let matches = switch (type, item) {
                            case ("string", .string), ("number", .number), ("integer", .number), ("boolean", .bool): true
                            default: false
                            }
                            if !matches { problems.append("\(path): \(item) isn't a \(type)") }
                        }
                    } else {
                        problems.append("\(path): an enum needs one plain type")
                    }
                }
                for (key, child) in object { walk(child, path: "\(path).\(key)") }
            case .array(let items):
                for (index, item) in items.enumerated() { walk(item, path: "\(path)[\(index)]") }
            default:
                break
            }
        }
        for tool in CircuitDesigner.tools + CircuitDesigner.revisionTools + [CircuitDesigner.askTool] + DesignPlanner.tools {
            walk(tool, path: tool["name"]?.stringValue ?? "tool")
        }
        walk(DesignPlanner.schema, path: "plan")
        walk(EngineeringReview.schema, path: "review")
        walk(DatasheetReader.schema, path: "datasheet")
        #expect(problems.isEmpty, "\(problems)")
    }

    /// The board text tool is offered both when completing a circuit and
    /// when changing a board, with the schema the handler reads.
    @Test func addTextToolIsOffered() throws {
        let tool = try #require(CircuitDesigner.tools.first { $0["name"]?.stringValue == "add_text" })
        let properties = try #require(tool["input_schema"]?["properties"]?.objectValue)
        #expect(Set(properties.keys) == ["text", "near", "x", "y", "side", "height_mm", "rotation"])
        #expect(properties["side"]?["enum"] == ["top", "bottom"])
        #expect(properties["near"]?["type"] == ["string", "null"])
        #expect(properties["x"]?["type"] == ["number", "null"])
        #expect(tool["strict"] == true)
    }

    /// Strict tools must list every property as required and allow no others.
    @Test func strictToolsRequireEveryProperty() {
        for tool in CircuitDesigner.tools + CircuitDesigner.revisionTools + [CircuitDesigner.askTool] + DesignPlanner.tools {
            let schema = tool["input_schema"]
            #expect(schema?["additionalProperties"] == .bool(false))
            guard tool["strict"] == true else { continue }
            let properties = Set(schema?["properties"]?.objectValue?.keys.map { $0 } ?? [])
            let required = Set(schema?["required"]?.arrayValue?.compactMap(\.stringValue) ?? [])
            #expect(properties == required, "\(tool["name"]?.stringValue ?? "")")
        }
    }

    /// Structured answers: every object closed, every property required,
    /// and few enough nullable fields for the API.
    @Test func outputSchemasAreStrict() {
        for (name, schema) in [("review", EngineeringReview.schema), ("datasheet", DatasheetReader.schema)] {
            var unions = 0
            func walk(_ value: JSONValue, path: String) {
                guard case .object(let object) = value else {
                    if case .array(let items) = value { items.forEach { walk($0, path: path) } }
                    return
                }
                if object["type"]?.arrayValue != nil { unions += 1 }
                if let properties = object["properties"]?.objectValue {
                    #expect(object["additionalProperties"] == .bool(false), "\(path)")
                    let required = Set(object["required"]?.arrayValue?.compactMap(\.stringValue) ?? [])
                    #expect(Set(properties.keys) == required, "\(path)")
                }
                for (key, child) in object { walk(child, path: "\(path).\(key)") }
            }
            walk(schema, path: name)
            #expect(unions <= 16, "\(name)")
        }
    }

    /// The API refuses a request whose tools have more than 16 nullable
    /// (union-typed) parameters in all, which the evals don't catch.
    @Test func atMost16NullableParametersPerRequest() {
        func unions(_ tools: [JSONValue]) -> Int {
            tools.reduce(0) { count, tool in
                count + (tool["input_schema"]?["properties"]?.objectValue ?? [:]).values.filter { $0["type"]?.arrayValue != nil || $0["anyOf"] != nil }.count
            }
        }
        #expect(unions(CircuitDesigner.tools + [CircuitDesigner.askTool]) <= 16)
        #expect(unions(CircuitDesigner.tools + CircuitDesigner.revisionTools) <= 16)
        #expect(unions(DesignPlanner.tools) <= 16)
    }
}
