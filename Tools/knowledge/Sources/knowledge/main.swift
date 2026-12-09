import Foundation
import PCBCore
import PCBLibrary

// Gathers what a part's datasheet and design guides say a board needs around
// it, as a `ComponentKnowledge` record in the library's Knowledge folder.
//
//   swift run -c release --package-path Tools/knowledge knowledge tmc2209 ap63203 …
//
// For each part (a library id or a KiCad symbol id) it downloads the
// datasheet the symbol links to, plus any guides listed for the part in
// Tools/knowledge/sources.json, into Tools/knowledge/cache (not committed),
// turns them into text with pdftotext, and has Claude, through headless
// Claude Code on the user's subscription, write the record against a JSON
// schema. Every item cites the document and page; check the records before
// committing them.
//
// Options: --model <id> (default claude-opus-5-5), --force to redo parts that
// already have a record.

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let output = root.appending(path: "Packages/PCBKit/Sources/PCBLibrary/Resources/Knowledge")
let cache = root.appending(path: "Tools/knowledge/cache")

var arguments = Array(CommandLine.arguments.dropFirst())
@MainActor func option(_ name: String) -> String? {
    guard let index = arguments.firstIndex(of: name), arguments.indices.contains(index + 1) else { return nil }
    let value = arguments[index + 1]
    arguments.removeSubrange(index...index + 1)
    return value
}
let model = option("--model") ?? "claude-opus-5-5"
let force = arguments.contains("--force")
arguments.removeAll { $0 == "--force" }

struct Extra: Decodable {
    var urls: [String]?
    var symbols: [String]?
    var replacesDatasheet: Bool?
    /// The part's LCSC number (e.g. "C7519"): the datasheet copy LCSC hosts
    /// stands in when the maker's link fails.
    var lcsc: String?
}
let extras = (try? JSONDecoder().decode([String: Extra].self, from: Data(contentsOf: root.appending(path: "Tools/knowledge/sources.json")))) ?? [:]

let library = PartLibrary.builtIn
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

@discardableResult
func run(_ executable: String, _ arguments: [String], input: Data? = nil, environment: [String: String]? = nil) throws -> Data {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    if let environment { process.environment = environment }
    let stdout = Pipe(), stdin = Pipe()
    process.standardOutput = stdout
    process.standardInput = stdin
    try process.run()
    if let input {
        // Large prompts: write from another thread so the pipe can't fill both ways.
        DispatchQueue.global().async {
            stdin.fileHandleForWriting.write(input)
            try? stdin.fileHandleForWriting.close()
        }
    } else {
        try? stdin.fileHandleForWriting.close()
    }
    let data = stdout.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw NSError(domain: "knowledge", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "\(executable) \(arguments.prefix(3).joined(separator: " ")) failed (\(process.terminationStatus))"])
    }
    return data
}

/// Downloads `url` as a PDF and returns its text with page markers.
func documentText(_ url: String, into folder: URL, index: Int) throws -> String {
    let pdf = folder.appending(path: "\(index).pdf")
    // A PDF downloaded by hand, for makers whose sites refuse scripts.
    if url.hasPrefix("/") || url.hasPrefix("~") {
        try? FileManager.default.removeItem(at: pdf)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: (url as NSString).expandingTildeInPath), to: pdf)
    }
    if !FileManager.default.fileExists(atPath: pdf.path) {
        try run("/usr/bin/curl", ["-sSL", "--http1.1", "--retry", "2", "--max-time", "120", "-A", "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15", "-o", pdf.path, url])
    }
    let head = try FileHandle(forReadingFrom: pdf).read(upToCount: 5) ?? Data()
    guard head == Data("%PDF-".utf8) else {
        try? FileManager.default.removeItem(at: pdf)
        throw NSError(domain: "knowledge", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(url) isn't a PDF; give a direct PDF link in sources.json"])
    }
    let text = String(decoding: try run("/opt/homebrew/bin/pdftotext", ["-layout", pdf.path, "-"]), as: UTF8.self)
    return text.split(separator: "\u{0C}", omittingEmptySubsequences: false).enumerated()
        .map { "--- page \($0.offset + 1) ---\n\($0.element)" }
        .joined(separator: "\n")
}

/// The datasheet LCSC hosts for part `number`: the one its product page
/// links for that part (`?productCode=<number>`), not the alternatives'
/// datasheets the page also links.
func lcscDatasheet(_ number: String, into folder: URL) throws -> (url: String, text: String) {
    let page = String(decoding: try run("/usr/bin/curl", ["-sSL", "--max-time", "60", "https://www.lcsc.com/product-detail/\(number).html"]), as: UTF8.self)
    guard let match = page.matches(of: /datasheet\.lcsc\.com\/datasheet\/pdf\/[0-9a-f]+\.pdf\?productCode=(C[0-9]+)/).first(where: { $0.output.1 == number }) else {
        throw NSError(domain: "knowledge", code: 2, userInfo: [NSLocalizedDescriptionKey: "LCSC's page for \(number) links no datasheet of its own"])
    }
    let link = "https://" + String(match.output.0)
    return (link, try documentText(link, into: folder, index: 100))
}

let schema = """
{"type":"object","additionalProperties":false,
 "required":["part","sources","summary","supportParts","layout","pinNotes","mistakes"],
 "properties":{
  "part":{"type":"string"},
  "sources":{"type":"array","items":{"type":"object","additionalProperties":false,"required":["title","url","revision"],"properties":{"title":{"type":"string"},"url":{"type":"string"},"revision":{"type":["string","null"]}}}},
  "summary":{"type":"string"},
  "supportParts":{"type":"array","items":{"type":"object","additionalProperties":false,
    "required":["role","kind","value","pins","otherEnd","placement","maxDistanceMM","required","cite"],
    "properties":{"role":{"type":"string"},"kind":{"type":"string","enum":["capacitor","resistor","inductor","diode","ferriteBead","crystal","other"]},
      "value":{"type":"string"},"pins":{"type":"array","items":{"type":"string"}},"otherEnd":{"type":["string","null"]},
      "placement":{"type":["string","null"]},"maxDistanceMM":{"type":["number","null"]},"required":{"type":"boolean"},"cite":{"type":"string"}}}},
  "layout":{"type":"array","items":{"type":"object","additionalProperties":false,"required":["rule","kind","pins","cite"],
    "properties":{"rule":{"type":"string"},"kind":{"type":"string","enum":["placement","routing","thermal","keepout","grounding","other"]},"pins":{"type":"array","items":{"type":"string"}},"cite":{"type":"string"}}}},
  "pinNotes":{"type":"array","items":{"type":"object","additionalProperties":false,"required":["pin","note","cite"],"properties":{"pin":{"type":"string"},"note":{"type":"string"},"cite":{"type":"string"}}}},
  "mistakes":{"type":"array","items":{"type":"string"}}
 }}
"""

func prompt(part: LibraryPart, symbol: Symbol, documents: [(url: String, text: String)]) -> String {
    var seen = Set<String>()
    let pins = symbol.pins.filter { seen.insert($0.number).inserted }
        .map { "\($0.number) \($0.name.isEmpty ? "~" : $0.name) (\($0.electricalType.rawValue))" }
        .joined(separator: ", ")
    return """
    You gather design knowledge for a PCB design app from a part's datasheet and design guides. \
    An AI designs boards with it and the app checks boards against it, so it must be exact.

    Part: \(part.name) (library id \(part.id)), KiCad symbol \(symbol.id).
    The symbol's pins (number, name, electrical type): \(pins)

    Rules:
    - Use only what the documents below say, never memory. Every item cites the document and \
    where in it, as printed: e.g. "TMC2209 datasheet rev 1.09, §5.2, p. 14". Pages are marked \
    "--- page N ---".
    - Name pins by the symbol's pin names above, mapping the document's names to them.
    - supportParts: every external part the documents require or recommend at the chip: \
    decoupling for each supply pin (one entry per distinct supply), bulk capacitance, bootstrap, \
    charge pump, compensation, feedback divider, inductor, sense resistors, pull-ups and \
    pull-downs on configuration or enable pins, crystal and load capacitors, protection. Give \
    values with ratings (voltage, dielectric, tolerance, power) as the documents state them. \
    otherEnd is "GND", another of the chip's pin names, "supply", or null when in series. \
    maxDistanceMM only when a document gives a number. required is true only when a document says \
    the part must be fitted, or its typical application shows it fitted without calling it \
    optional; "recommended", "suggested", "reserve" or "if needed" make it false. A part about \
    the board as a whole (an ESD diode at the power entrance) rather than a pin of this chip is \
    false too.
    - layout: the documents' PCB layout guidance as short imperative sentences: what goes \
    closest, loops to keep small, keep-outs (antennas, sensitive nodes), thermal vias and copper, \
    track widths, ground connections, differential pairs.
    - pinNotes: boot and strapping pins with the level they need at reset, pins that must not \
    float, pins that must be tied together or to a level, internal pull-ups, voltage limits that \
    matter for wiring.
    - mistakes: up to five pitfalls the documents warn about.
    - summary: two or three sentences on what a board designer must get right with this part.
    - sources: each document's title, URL and revision as printed.
    - Write in your own words and keep it concise; don't copy passages. Leave a list empty when \
    the documents don't cover it.

    \(documents.enumerated().map { "=== Document \($0.offset + 1): \($0.element.url) ===\n\($0.element.text)" }.joined(separator: "\n\n"))
    """
}

for name in arguments {
    let slug = name.replacingOccurrences(of: ":", with: "_").replacingOccurrences(of: "/", with: "_")
    let destination = output.appending(path: "\(slug).json")
    if !force, FileManager.default.fileExists(atPath: destination.path) {
        print("\(name): already gathered (use --force to redo)")
        continue
    }
    guard let part = library.part(id: name) ?? library.allParts.first(where: { $0.symbol?.id == name }), let symbol = part.symbol else {
        print("\(name): no such part with a symbol in the library")
        continue
    }
    let extra = extras[part.id] ?? extras[name]
        // A part's own list in sources.json replaces the symbol's link when it
    // says so (the maker's site refuses scripts, or the link isn't a PDF).
    let linked = extra?.replacesDatasheet == true ? [] : [symbol.datasheet].compactMap { $0 }
    let urls = (linked + (extra?.urls ?? [])).filter { $0.hasPrefix("http") || $0.hasPrefix("/") || $0.hasPrefix("~") }
    guard !urls.isEmpty else {
        print("\(name): no datasheet link; add one to Tools/knowledge/sources.json")
        continue
    }
    do {
        let folder = cache.appending(path: slug)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var documents: [(url: String, text: String)] = []
        for (index, url) in urls.enumerated() {
            do {
                documents.append((url, try documentText(url, into: folder, index: index)))
            } catch where index == 0 && extra?.lcsc != nil {
                // The maker's site refused or moved it: LCSC's copy.
                let copy = try lcscDatasheet(extra!.lcsc!, into: folder)
                print("\(name): \(url) failed (\(error.localizedDescription)); using LCSC's copy \(copy.url)")
                documents.append(copy)
            }
        }
        let text = prompt(part: part, symbol: symbol, documents: documents)
        print("\(name): \(documents.count) document\(documents.count == 1 ? "" : "s"), \(text.count / 1000)k characters, asking \(model)…")
        var environment = ProcessInfo.processInfo.environment
        environment.removeValue(forKey: "ANTHROPIC_API_KEY")
        let started = Date()
        let reply = try run("/usr/bin/env", ["claude", "-p", "--model", model, "--output-format", "json", "--json-schema", schema, "--tools", "", "--no-session-persistence"], input: Data(text.utf8), environment: environment)
        guard let json = try JSONSerialization.jsonObject(with: reply) as? [String: Any], let structured = json["structured_output"] else {
            print("\(name): no structured answer: \(String(decoding: reply.prefix(400), as: UTF8.self))")
            continue
        }
        var record = try JSONDecoder().decode(ComponentKnowledge.self, from: JSONSerialization.data(withJSONObject: [
            "symbols": [symbol.id] + (extra?.symbols ?? []),
        ].merging(structured as? [String: Any] ?? [:]) { first, _ in first }))
        // Pins the record names must exist on the symbol.
        let names = Set(symbol.pins.map(\.name))
        let unknown = Set(record.supportParts.flatMap(\.pins) + record.layout.flatMap(\.pins) + record.pinNotes.map(\.pin)).subtracting(names)
        record.symbols = Array(NSOrderedSet(array: record.symbols)) as? [String] ?? record.symbols
        record.part = part.name
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(record).write(to: destination)
        let cost = json["total_cost_usd"] as? Double ?? 0
        print(String(format: "%@: %d support parts, %d layout rules, %d pin notes in %.0f s ($%.2f API equivalent)%@", name, record.supportParts.count, record.layout.count, record.pinNotes.count, Date().timeIntervalSince(started), cost, unknown.isEmpty ? "" : "; pin names not on the symbol: \(unknown.sorted().joined(separator: ", "))"))
    } catch {
        print("\(name): \(error.localizedDescription)")
    }
}
