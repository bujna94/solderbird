// Runs the `claude` command-line tool, so it exists only where processes
// can be started: macOS and Linux (the AI server), not iOS.
#if os(macOS) || os(Linux)
import Foundation
import PCBAI
import PCBCore
import PCBLibrary
import Synchronization

/// Runs the AI stages through headless Claude Code (`claude -p`) instead of
/// the API, so evaluations can run on a Claude subscription. The system
/// prompts, output schema and tools are the app's own; Claude Code runs the
/// tool loop and reaches the circuit tools through an MCP server, which is
/// the calling executable started with `--mcp-serve` (which it hands to
/// `CircuitToolServer.serve`).
public enum ClaudeCode {
    public struct Run: Sendable {
        public var text: String
        public var structured: JSONValue?
        public var turns: Int
        /// What the run would have cost on the API, as Claude Code reports it.
        public var equivalentCost: Double
        /// The tokens it used, as the API would have counted them.
        public var usage = ClaudeUsage()
    }

    public struct Failure: LocalizedError {
        public var errorDescription: String?

        public init(errorDescription: String?) {
            self.errorDescription = errorDescription
        }
    }

    public static func run(
        prompt: String,
        system: String,
        model: AIModel,
        effort: String?,
        schema: JSONValue? = nil,
        mcpConfig: URL? = nil,
        maxTurns: Int? = nil
    ) throws -> Run {
        var arguments = [
            "claude", "-p",
            "--model", model.id,
            "--output-format", "json",
            "--no-session-persistence",
            "--setting-sources", "",
            "--strict-mcp-config",
            "--system-prompt", system,
            "--tools", "",
        ]
        if let effort { arguments += ["--effort", effort] }
        if let schema { arguments += ["--json-schema", String(decoding: try schema.encoded(), as: UTF8.self)] }
        if let mcpConfig { arguments += ["--mcp-config", mcpConfig.path, "--allowedTools", "mcp__pcb"] }
        if let maxTurns { arguments += ["--max-turns", String(maxTurns)] }

        // An empty working directory, so no project instructions are picked up.
        let directory = FileManager.default.temporaryDirectory.appending(path: "simplepcb-evals-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = arguments
        process.currentDirectoryURL = directory
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        // The prompt goes in on stdin: `--tools` and `--allowedTools` take lists.
        input.fileHandleForWriting.write(Data(prompt.utf8))
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let errorText = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()

        guard let json = try? JSONValue.decode(data) else {
            throw Failure(errorDescription: "claude -p returned no JSON (exit \(process.terminationStatus)): \(errorText.prefix(400))")
        }
        if json["is_error"]?.boolValue == true {
            throw Failure(errorDescription: "claude -p failed: \(json["subtype"]?.stringValue ?? "") \(json["result"]?.stringValue ?? "")")
        }
        return Run(
            text: json["result"]?.stringValue ?? "",
            structured: json["structured_output"],
            turns: json["num_turns"]?.intValue ?? 0,
            equivalentCost: json["total_cost_usd"]?.doubleValue ?? 0,
            usage: ClaudeUsage(
                inputTokens: json["usage"]?["input_tokens"]?.intValue ?? 0,
                outputTokens: json["usage"]?["output_tokens"]?.intValue ?? 0,
                cacheReadTokens: json["usage"]?["cache_read_input_tokens"]?.intValue ?? 0,
                cacheWriteTokens: json["usage"]?["cache_creation_input_tokens"]?.intValue ?? 0
            )
        )
    }

    /// The outcome of a circuit run, as the MCP server leaves it on disk.
    public struct CircuitState: Codable, Sendable {
        public var design: Design
        public var added: [String]
        public var summary: String?
        public var notes: [String]
        public var toolCalls: Int

        public init(design: Design, added: [String], summary: String?, notes: [String], toolCalls: Int) {
            self.design = design
            self.added = added
            self.summary = summary
            self.notes = notes
            self.toolCalls = toolCalls
        }
    }

    /// Runs the circuit stage: Claude Code with the designer's instructions and
    /// tools, starting from the same brief the app sends.
    public static func completeCircuit(_ design: Design, model: AIModel, library: PartLibrary, progress: (@Sendable (CircuitState) -> Void)? = nil) throws -> (CircuitState, Run) {
        try circuit(design, request: nil, model: model, library: library, progress: progress)
    }

    /// Runs the planning stage with the planner's library search, as the app
    /// does. Returns the plan's JSON.
    public static func plan(_ request: ClaudeRequest) throws -> (JSONValue?, Run) {
        let state = FileManager.default.temporaryDirectory.appending(path: "simplepcb-plan-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: state) }
        try JSONEncoder().encode(Design()).write(to: state.appending(path: "design.json"))
        let executable = Bundle.main.executablePath ?? CommandLine.arguments[0]
        let config: JSONValue = ["mcpServers": ["pcb": ["type": "stdio", "command": .string(executable), "args": ["--mcp-serve", .string(state.path), "--plan"], "env": serverEnvironment]]]
        let configURL = state.appending(path: "mcp.json")
        try config.encoded().write(to: configURL)
        let run = try run(
            prompt: request.messages.first?["content"]?.stringValue ?? "",
            system: request.system.joined(separator: "\n\n"),
            model: request.model,
            effort: request.effort,
            schema: request.outputSchema,
            mcpConfig: configURL,
            maxTurns: DesignPlanner.maxSearchTurns + 2
        )
        return (run.structured ?? (try? JSONValue.decode(Data(run.text.utf8))), run)
    }

    /// Runs Ask Claude: the revision instructions and tools on `request`.
    public static func reviseCircuit(_ design: Design, request: String, model: AIModel, library: PartLibrary, progress: (@Sendable (CircuitState) -> Void)? = nil) throws -> (CircuitState, Run) {
        try circuit(design, request: request, model: model, library: library, progress: progress)
    }

    /// `progress` hears the working state as the tool server saves it, about
    /// every two seconds while it changes.
    private static func circuit(_ design: Design, request: String?, model: AIModel, library: PartLibrary, progress: (@Sendable (CircuitState) -> Void)?) throws -> (CircuitState, Run) {
        let state = FileManager.default.temporaryDirectory.appending(path: "simplepcb-circuit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: state) }
        try JSONEncoder().encode(design).write(to: state.appending(path: "design.json"))

        let executable = Bundle.main.executablePath ?? CommandLine.arguments[0]
        let serverArguments: [JSONValue] = ["--mcp-serve", .string(state.path)] + (request == nil ? [] : ["--revise"])
        let config: JSONValue = ["mcpServers": ["pcb": ["type": "stdio", "command": .string(executable), "args": .array(serverArguments), "env": serverEnvironment]]]
        let configURL = state.appending(path: "mcp.json")
        try config.encoded().write(to: configURL)

        let session = CircuitSession(design: design, library: library, revising: request != nil)
        let brief = request.map { session.brief(request: $0) } ?? session.brief()
        let system = request == nil ? CircuitDesigner.instructions : CircuitDesigner.revisionInstructions
        let resultURL = state.appending(path: "result.json")
        let watching = Mutex(progress != nil)
        if let progress {
            Thread.detachNewThread {
                var lastCalls = -1
                while watching.withLock({ $0 }) {
                    Thread.sleep(forTimeInterval: 2)
                    if let data = try? Data(contentsOf: resultURL),
                       let current = try? JSONDecoder().decode(CircuitState.self, from: data),
                       current.toolCalls != lastCalls {
                        lastCalls = current.toolCalls
                        if watching.withLock({ $0 }) { progress(current) }
                    }
                }
            }
        }
        defer { watching.withLock { $0 = false } }
        // The app's effort and step limit (CircuitDesigner), plus one turn
        // for the answer after the last tool call.
        let run = try run(prompt: brief, system: system, model: model, effort: "xhigh", mcpConfig: configURL, maxTurns: CircuitDesigner(client: ClaudeCodeClient(), model: model, library: library).maxTurns + 1)
        let result = try JSONDecoder().decode(CircuitState.self, from: Data(contentsOf: state.appending(path: "result.json")))
        return (result, run)
    }
}

extension ClaudeCode {
    /// A circuit run as the app's designer returns it, refused the same way
    /// when it wired nothing.
    public static func circuitResult(_ state: CircuitState, _ run: Run) throws -> (result: CircuitResult, usage: ClaudeUsage) {
        var result = CircuitResult(design: state.design, summary: state.summary ?? "", notes: state.notes, addedParts: state.added)
        result.finished = state.summary != nil
        result.turns = run.turns
        let pinned = state.design.parts.contains { !(state.design.footprint(of: $0)?.pads.isEmpty ?? true) }
        if state.design.nets.isEmpty, pinned, !result.finished || result.summary.isEmpty {
            throw CircuitUnfinished(turns: run.turns, usage: run.usage)
        }
        if !result.finished {
            result.notes.append("The AI ran out of steps before it said it was done.")
        }
        return (result, run.usage)
    }
}

/// Answers single requests without tools (the engineering review, datasheet
/// reading) through `claude -p` on the subscription, so the app's own code
/// runs them unchanged. Requests with tools aren't supported: the circuit
/// stages go through `ClaudeCode.completeCircuit` and `reviseCircuit`.
public struct ClaudeCodeClient: AIClient {
    public init() {}

    public func send(_ request: ClaudeRequest, onEvent: (@Sendable (ClaudeStreamEvent) -> Void)?) async throws -> ClaudeMessage {
        guard request.tools.isEmpty else {
            throw ClaudeCode.Failure(errorDescription: "ClaudeCodeClient can't run tools; use ClaudeCode.completeCircuit or reviseCircuit.")
        }
        let prompt = request.messages
            .filter { $0["role"]?.stringValue == "user" }
            .compactMap { $0["content"]?.stringValue }
            .joined(separator: "\n\n")
        let run = try await Task.detached {
            try ClaudeCode.run(prompt: prompt, system: request.system.joined(separator: "\n\n"), model: request.model, effort: request.effort, schema: request.outputSchema)
        }.value
        let text = try run.structured.map { String(decoding: try $0.encoded(), as: UTF8.self) } ?? run.text
        return ClaudeMessage(id: UUID().uuidString, model: request.model.id, content: [ContentBlock(raw: ["type": "text", "text": .string(text)])], stopReason: "end_turn", usage: run.usage)
    }
}

/// A minimal MCP server over stdio exposing the circuit designer's tools on a
/// design read from `directory/design.json`. After every call it writes the
/// working state to `directory/result.json`.
public enum CircuitToolServer {
    public static func serve(in directory: URL, revising: Bool, planning: Bool = false) -> Never {
        let library = PartLibrary.builtIn
        guard let data = try? Data(contentsOf: directory.appending(path: "design.json")),
              let design = try? JSONDecoder().decode(Design.self, from: data)
        else { exit(1) }
        let session = CircuitSession(design: design, library: library, revising: revising)
        var state = ClaudeCode.CircuitState(design: design, added: [], summary: nil, notes: [], toolCalls: 0)
        func save() {
            state.design = session.design
            state.added = session.added
            try? JSONEncoder().encode(state).write(to: directory.appending(path: "result.json"))
        }
        save()

        // Planning searches the library and nothing else.
        let planner = DesignPlanner(client: ClaudeClient(apiKey: ""), model: .opus55, library: library)
        let offered = planning ? DesignPlanner.tools : CircuitDesigner.tools + (revising ? CircuitDesigner.revisionTools : [])
        let tools: [JSONValue] = offered.map { tool in
            ["name": tool["name"] ?? "", "description": tool["description"] ?? "", "inputSchema": tool["input_schema"] ?? ["type": "object"]]
        }

        while let line = readLine() {
            guard let request = try? JSONValue.decode(Data(line.utf8)), let method = request["method"]?.stringValue else { continue }
            // Notifications have no id and get no reply.
            guard let id = request["id"] else { continue }
            let result: JSONValue
            switch method {
            case "initialize":
                result = [
                    "protocolVersion": request["params"]?["protocolVersion"] ?? "2025-06-18",
                    "capabilities": ["tools": [:]],
                    "serverInfo": ["name": "simplepcb-circuit", "version": "1"],
                ]
            case "tools/list":
                result = ["tools": .array(tools)]
            case "tools/call":
                let name = request["params"]?["name"]?.stringValue ?? ""
                let input = request["params"]?["arguments"] ?? [:]
                state.toolCalls += 1
                if planning {
                    result = ["content": [["type": "text", "text": .string(planner.search(input["query"]?.stringValue ?? ""))]], "isError": false]
                } else {
                    let outcome = session.handle(name: name, input: input)
                    if let finish = outcome.finish {
                        state.summary = finish.summary
                        state.notes = finish.notes
                    }
                    save()
                    result = ["content": [["type": "text", "text": .string(outcome.text)]], "isError": .bool(outcome.isError)]
                }
            default:
                result = [:]
            }
            let reply: JSONValue = ["jsonrpc": "2.0", "id": id, "result": result]
            if let encoded = try? reply.encoded() {
                FileHandle.standardOutput.write(encoded + Data("\n".utf8))
            }
        }
        exit(0)
    }
}

/// Settings the tool server needs from this process: leaving out the
/// datasheet knowledge, for measuring what it adds.
private var serverEnvironment: JSONValue {
    var environment: [String: JSONValue] = [:]
    if let off = ProcessInfo.processInfo.environment["SIMPLEPCB_NO_KNOWLEDGE"] { environment["SIMPLEPCB_NO_KNOWLEDGE"] = .string(off) }
    return .object(environment)
}
#endif
