import Foundation
import PCBCore
import PCBLibrary
import Synchronization
#if canImport(PDFKit)
import PDFKit
#endif

/// Reads the datasheets of the chips on a board that the library knows
/// nothing about yet, so the AI designs and reviews with what they say:
/// the same knowledge `Tools/knowledge` gathers for the shipped parts, kept
/// on the device and learned by the library, so each part's datasheet is
/// read once.
public struct DatasheetReader: Sendable {
    public var client: any AIClient
    public var model: AIModel
    public var library: PartLibrary
    /// Where what's read is kept between runs; nil keeps it for this run.
    public var directory: URL?
    /// Downloads a datasheet; a test hands over its own.
    public var download: @Sendable (URL) async throws -> Data = DatasheetReader.download

    public init(client: any AIClient, model: AIModel, library: PartLibrary, directory: URL? = DatasheetReader.defaultDirectory) {
        self.client = client
        self.model = model
        self.library = library
        self.directory = directory
    }

    /// What reading found.
    public struct Outcome: Sendable {
        /// The parts whose datasheets were read, e.g. "U3 (TPS63020)".
        public var read: [String] = []
        /// Datasheets that couldn't be read, and why.
        public var problems: [String] = []
        public var usage = ClaudeUsage()
        public init() {}
    }

    /// A chip on the board with a datasheet to read.
    public struct Unread: Sendable, Hashable {
        public var reference: String
        public var name: String
        public var symbol: String
        public var url: String
        public var pins: String
    }

    /// The chips and modules on `design` (U, IC, Q, M references) whose
    /// datasheets the library hasn't read, one per symbol.
    /// Chips, transistors and modules, and diodes with four pins or more
    /// (addressable LEDs, ESD arrays): parts whose pins have rules the
    /// review needs from the datasheet.
    public static func needsDatasheet(_ part: Part, in design: Design) -> Bool {
        let prefix = part.reference.prefix { $0.isLetter }.uppercased()
        if ["U", "IC", "Q", "M", "MOD"].contains(prefix) { return true }
        guard ["D", "LED"].contains(prefix) else { return false }
        return Set(design.symbol(of: part)?.pins.map(\.number) ?? []).count >= 4
    }

    public static func unread(in design: Design, library: PartLibrary) -> [Unread] {
        var seen = Set<String>()
        return design.parts.compactMap { part in
            guard needsDatasheet(part, in: design),
                  let symbol = design.symbol(of: part),
                  library.knowledge(forSymbol: symbol.id) == nil,
                  !failed.withLock({ $0.contains(symbol.id) }),
                  let url = symbol.datasheet?.trimmingCharacters(in: .whitespaces), url.hasPrefix("http"),
                  seen.insert(symbol.id).inserted
            else { return nil }
            var pinSeen = Set<String>()
            let pins = symbol.pins.filter { pinSeen.insert($0.number).inserted }
                .map { "\($0.number) \($0.name.isEmpty ? "~" : $0.name) (\($0.electricalType.rawValue))" }
                .joined(separator: ", ")
            return Unread(reference: part.reference, name: part.mpn ?? part.value ?? String(symbol.id.split(separator: ":").last ?? ""), symbol: symbol.id, url: url, pins: pins)
        }
    }

    /// Symbols whose datasheets couldn't be read in this run, so each
    /// request doesn't try again.
    static let failed = Mutex<Set<String>>([])

    /// Reads every unread datasheet on `design`, one after another, and
    /// teaches the library what they say. A datasheet that can't be read is
    /// a problem listed, not a failure.
    public func read(_ design: Design, status: @Sendable (String) -> Void = { _ in }) async throws -> Outcome {
        var outcome = Outcome()
        for chip in Self.unread(in: design, library: library) {
            try Task.checkCancellation()
            status("Reading \(chip.reference)'s datasheet (\(chip.name))…")
            do {
                let (record, usage) = try await read(chip)
                outcome.usage = outcome.usage + usage
                library.learn([record])
                save(record)
                outcome.read.append("\(chip.reference) (\(chip.name))")
            } catch {
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                Self.failed.withLock { _ = $0.insert(chip.symbol) }
                outcome.problems.append("Couldn't read \(chip.reference)'s datasheet (\(chip.name)): \(error.localizedDescription)")
            }
        }
        return outcome
    }

    func read(_ chip: Unread) async throws -> (ComponentKnowledge, ClaudeUsage) {
        // iOS refuses plain http; makers' sites answer on https too.
        let link = chip.url.hasPrefix("http://") ? "https://" + chip.url.dropFirst("http://".count) : chip.url
        guard let url = URL(string: link) else { throw ReadError("its link isn't a web address") }
        let data = try await download(url)
        let text = try Self.text(ofPDF: data)
        let message = try await client.send(ClaudeRequest(
            model: model,
            messages: [["role": "user", "content": .string(Self.prompt(chip, url: link, text: text))]],
            maxTokens: 32_000,
            effort: "high",
            outputSchema: Self.schema
        ), onEvent: nil)
        guard let json = DesignPlanner.jsonObject(in: message.text), var object = json.objectValue else {
            throw ReadError("the AI's answer wasn't readable")
        }
        object["symbols"] = [.string(chip.symbol)]
        var record = try JSONValue.object(object).decode(as: ComponentKnowledge.self)
        // Pins it names must be the symbol's, or the checks can't use them.
        let names = Set(chip.pins.split(separator: ", ").compactMap { $0.split(separator: " ").dropFirst().first.map(String.init) })
        record.pinNotes = record.pinNotes.filter { names.contains($0.pin) || $0.mayLeaveOpen != true }
        return (record, message.usage)
    }

    struct ReadError: LocalizedError {
        var errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    /// Longest text sent, about 100k tokens: a long datasheet's pinout,
    /// ratings and application sections come first.
    static let maxCharacters = 400_000

    /// The PDF's text, pages marked "--- page N ---".
    static func text(ofPDF data: Data) throws -> String {
        guard data.starts(with: Data("%PDF-".utf8)) else { throw ReadError("its link doesn't lead to a PDF") }
        #if canImport(PDFKit)
        guard let document = PDFDocument(data: data) else { throw ReadError("the PDF couldn't be opened") }
        var text = ""
        for index in 0..<document.pageCount {
            text += "--- page \(index + 1) ---\n" + (document.page(at: index)?.string ?? "") + "\n"
            if text.count > maxCharacters {
                text += "--- the rest of the document, from page \(index + 2) of \(document.pageCount), is left out ---\n"
                break
            }
        }
        guard text.count > 2_000 else { throw ReadError("the PDF has no text to read (a scan?)") }
        return text
        #else
        throw ReadError("PDFs can't be read here")
        #endif
    }

    public static func download(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 15_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        request.setValue("application/pdf,*/*", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ReadError("the maker's site answered \(http.statusCode)")
        }
        guard data.count < 40_000_000 else { throw ReadError("the PDF is too large") }
        return data
    }

    // MARK: Keeping what's read

    /// Application Support/Datasheet Knowledge.
    public static var defaultDirectory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appending(path: "Datasheet Knowledge")
    }

    func save(_ record: ComponentKnowledge) {
        guard let directory, let symbol = record.symbols.first else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = symbol.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try? encoder.encode(record).write(to: directory.appending(path: String(name) + ".json"))
    }

    /// Teaches `library` the datasheets read on this device before.
    public static func loadSaved(into library: PartLibrary, from directory: URL? = defaultDirectory) {
        guard let directory else { return }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
        library.learn(names.filter { $0.hasSuffix(".json") }.sorted().compactMap {
            try? JSONDecoder().decode(ComponentKnowledge.self, from: Data(contentsOf: directory.appending(path: $0)))
        })
    }

    // MARK: The request

    static func prompt(_ chip: Unread, url: String, text: String) -> String {
        """
        You gather design knowledge for a PCB design app from a part's datasheet. An AI designs \
        boards with it and the app checks boards against it, so it must be exact.

        Part: \(chip.name), KiCad symbol \(chip.symbol).
        The symbol's pins (number, name, electrical type): \(chip.pins)

        Rules:
        - Use only what the document below says, never memory. Every item cites the document and \
        where in it, as printed: e.g. "TMC2209 datasheet rev 1.09, §5.2, p. 14". Pages are marked \
        "--- page N ---".
        - Name pins by the symbol's pin names above, mapping the document's names to them.
        - supportParts: every external part the document requires or recommends at the chip: \
        decoupling for each supply pin (one entry per distinct supply), bulk capacitance, bootstrap, \
        charge pump, compensation, feedback divider, inductor, sense resistors, pull-ups and \
        pull-downs on configuration or enable pins, crystal and load capacitors, protection. Give \
        values with ratings as the document states them, and the formula when a value sets \
        something (a current, a voltage, a time). otherEnd is "GND", another of the chip's pin \
        names, "supply", or null when in series. maxDistanceMM only when the document gives a \
        number. required is true only when the document says the part must be fitted, or its \
        typical application shows it fitted without calling it optional.
        - layout: the document's PCB layout guidance as short imperative sentences.
        - pinNotes: boot and strapping pins with the level they need at reset, mode and enable \
        pins with what each level does, pins that must not float, pins that must be tied together \
        or to a level, internal pull-ups, voltage limits that matter for wiring. mayLeaveOpen is \
        true only when the document says the pin may be left unconnected (for a default setting).
        - mistakes: up to five pitfalls the document warns about.
        - summary: two or three sentences on what a board designer must get right with this part.
        - sources: the document's title, URL (\(url)) and revision as printed.
        - Write in your own words and keep it concise. Leave a list empty when the document \
        doesn't cover it.

        === Document: \(url) ===
        \(text)
        """
    }

    static let schema: JSONValue = [
        "type": "object",
        "additionalProperties": false,
        "required": ["part", "sources", "summary", "supportParts", "layout", "pinNotes", "mistakes"],
        "properties": [
            "part": ["type": "string"],
            "sources": ["type": "array", "items": [
                "type": "object", "additionalProperties": false,
                "required": ["title", "url", "revision"],
                "properties": ["title": ["type": "string"], "url": ["type": "string"], "revision": ["type": ["string", "null"]]],
            ]],
            "summary": ["type": "string"],
            "supportParts": ["type": "array", "items": [
                "type": "object", "additionalProperties": false,
                "required": ["role", "kind", "value", "pins", "otherEnd", "placement", "maxDistanceMM", "required", "cite"],
                "properties": [
                    "role": ["type": "string"],
                    "kind": ["type": "string", "enum": .array(ComponentKnowledge.SupportPart.Kind.allCases.map { .string($0.rawValue) })],
                    "value": ["type": "string"],
                    "pins": ["type": "array", "items": ["type": "string"]],
                    "otherEnd": ["type": ["string", "null"]],
                    "placement": ["type": ["string", "null"]],
                    "maxDistanceMM": ["type": ["number", "null"]],
                    "required": ["type": "boolean"],
                    "cite": ["type": "string"],
                ],
            ]],
            "layout": ["type": "array", "items": [
                "type": "object", "additionalProperties": false,
                "required": ["rule", "kind", "pins", "cite"],
                "properties": [
                    "rule": ["type": "string"],
                    "kind": ["type": "string", "enum": .array(ComponentKnowledge.LayoutRule.Kind.allCases.map { .string($0.rawValue) })],
                    "pins": ["type": "array", "items": ["type": "string"]],
                    "cite": ["type": "string"],
                ],
            ]],
            "pinNotes": ["type": "array", "items": [
                "type": "object", "additionalProperties": false,
                "required": ["pin", "note", "cite", "mayLeaveOpen"],
                "properties": ["pin": ["type": "string"], "note": ["type": "string"], "cite": ["type": "string"], "mayLeaveOpen": ["type": "boolean"]],
            ]],
            "mistakes": ["type": "array", "items": ["type": "string"]],
        ],
    ]
}
