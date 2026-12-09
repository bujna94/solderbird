import PCBCore
import Synchronization
#if os(WASI) || os(Linux)
import CLZFSE
#endif

/// The large part of the built-in library: thousands of parts imported in bulk
/// from the KiCad libraries, stored so the app opens quickly and decodes a
/// part's footprint and symbol only when it's used.
///
/// A pack is a folder of four files:
///
/// - `index.lzfse`: LZFSE-compressed UTF-8 text. The first line is
///   `simplePCB part pack 2`. Then a line `#footprints` and one footprint id
///   per line, a line `#parts` and one tab-separated line per part:
///   id, name, summary, category, reference prefix, keywords (space
///   separated), MPN, manufacturer, value, footprint number, symbol number
///   (-1 for none). Empty optional fields are written as nothing.
/// - `footprints.bin`: `Footprint`s as JSON.
/// - `symbols.bin`: `Symbol`s as JSON without their units, each with the
///   number of its units in `units.bin`, since many symbols (a regulator's
///   voltage variants, say) share one drawing.
/// - `units.bin`: arrays of `SymbolUnit` as JSON.
///
/// The `.bin` files hold numbered items in LZFSE-compressed chunks of about
/// 64 KB, so similar neighbors compress together while reading one item
/// decompresses only its chunk: the magic `PCBPACK2`, little-endian u32 item
/// and chunk counts, per chunk a u64 offset and u32 length in the file, per
/// item a u32 chunk, u32 offset and u32 length in the decompressed chunk, then
/// the chunks.
///
/// The index lists parts in the order search should prefer among equal
/// matches (the pipeline puts parts in common packages first, then sorts by
/// name), so results are ordered without comparing names at run time.
public final class PartPack: Sendable {
    public struct Entry: Sendable, Hashable {
        public var id: String
        public var name: String
        public var summary: String
        public var category: PartCategory
        public var referencePrefix: String
        public var keywords: [String]
        public var mpn: String?
        public var manufacturer: String?
        public var value: String?
        public var footprint: Int
        public var symbol: Int?

        public init(
            id: String, name: String, summary: String, category: PartCategory, referencePrefix: String,
            keywords: [String], mpn: String? = nil, manufacturer: String? = nil, value: String? = nil,
            footprint: Int, symbol: Int?
        ) {
            self.id = id
            self.name = name
            self.summary = summary
            self.category = category
            self.referencePrefix = referencePrefix
            self.keywords = keywords
            self.mpn = mpn
            self.manufacturer = manufacturer
            self.value = value
            self.footprint = footprint
            self.symbol = symbol
        }
    }

    public struct FormatError: Error, CustomStringConvertible {
        public var description: String
    }

    /// A symbol as stored: everything but the units, and where they are.
    private struct SymbolRecord: Codable {
        var symbol: Symbol
        var units: Int
    }

    static let indexHeader = "simplePCB part pack 2"

    public let entries: [Entry]
    public let footprintIDs: [String]
    private let footprints: ChunkFile
    private let symbols: ChunkFile
    private let units: ChunkFile
    private let footprintCache = Mutex<[Int: Footprint]>([:])
    private let symbolCache = Mutex<[Int: Symbol]>([:])

    /// Opens the pack in `directory`. The item files are memory-mapped, so
    /// only the index is read up front.
    public init(directory: URL) throws {
        let compressed = try Data(contentsOf: directory.appending(path: "index.lzfse"))
        (footprintIDs, entries) = try Self.parseIndex(try Self.decompress(compressed))
        footprints = try ChunkFile(url: directory.appending(path: "footprints.bin"))
        symbols = try ChunkFile(url: directory.appending(path: "symbols.bin"))
        units = try ChunkFile(url: directory.appending(path: "units.bin"))
        guard footprints.count == footprintIDs.count else {
            throw FormatError(description: "footprints.bin has \(footprints.count) items, the index names \(footprintIDs.count)")
        }
        for entry in entries {
            guard footprintIDs.indices.contains(entry.footprint), entry.symbol.map({ (0..<symbols.count).contains($0) }) ?? true else {
                throw FormatError(description: "\(entry.id) refers to a footprint or symbol the pack doesn't have")
            }
        }
    }

    /// The pack's parts. Each decodes its footprint and symbol on first use;
    /// one that fails to decode (a damaged file) gets an empty footprint, so
    /// the app keeps working.
    public func parts() -> [LibraryPart] {
        entries.map { entry in
            LibraryPart(
                id: entry.id,
                name: entry.name,
                summary: entry.summary,
                category: entry.category,
                keywords: entry.keywords,
                referencePrefix: entry.referencePrefix,
                footprintID: footprintIDs[entry.footprint],
                mpn: entry.mpn,
                manufacturer: entry.manufacturer,
                value: entry.value
            ) { [self] in
                let footprint = (try? footprint(at: entry.footprint)) ?? Footprint(id: footprintIDs[entry.footprint])
                return (footprint, entry.symbol.flatMap { try? symbol(at: $0) })
            }
        }
    }

    public func footprint(at index: Int) throws -> Footprint {
        if let cached = footprintCache.withLock({ $0[index] }) { return cached }
        var footprint = try JSONDecoder().decode(Footprint.self, from: footprints.item(index))
        GeneratedBody.upgrade(&footprint)
        footprintCache.withLock { $0[index] = footprint }
        return footprint
    }

    public func symbol(at index: Int) throws -> Symbol {
        if let cached = symbolCache.withLock({ $0[index] }) { return cached }
        let decoder = JSONDecoder()
        let record = try decoder.decode(SymbolRecord.self, from: symbols.item(index))
        var symbol = record.symbol
        symbol.units = try decoder.decode([SymbolUnit].self, from: units.item(record.units))
        symbolCache.withLock { $0[index] = symbol }
        return symbol
    }

    public var symbolCount: Int { symbols.count }

    // MARK: Writing

    /// Writes a pack to `directory`, replacing one there. `entries` are
    /// written in the order given (see above) and refer to
    /// `footprints` and `symbols` by position.
    public static func write(entries: [Entry], footprints: [Footprint], symbols: [Symbol], to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]

        // Similar items side by side compress best: footprints and symbols by id.
        let footprintOrder = footprints.indices.sorted { footprints[$0].id < footprints[$1].id }
        let symbolOrder = symbols.indices.sorted { symbols[$0].id < symbols[$1].id }
        var footprintNumber = [Int](repeating: 0, count: footprints.count)
        for (new, old) in footprintOrder.enumerated() { footprintNumber[old] = new }
        var symbolNumber = [Int](repeating: 0, count: symbols.count)
        for (new, old) in symbolOrder.enumerated() { symbolNumber[old] = new }

        var lines = [indexHeader, "#footprints"]
        lines += footprintOrder.map { clean(footprints[$0].id) }
        lines.append("#parts")
        for entry in entries {
            lines.append([
                clean(entry.id), clean(entry.name), clean(entry.summary), entry.category.rawValue,
                clean(entry.referencePrefix), entry.keywords.map(clean).joined(separator: " "),
                clean(entry.mpn ?? ""), clean(entry.manufacturer ?? ""), clean(entry.value ?? ""),
                String(footprintNumber[entry.footprint]), String(entry.symbol.map { symbolNumber[$0] } ?? -1),
            ].joined(separator: "\t"))
        }
        try compress(Data(lines.joined(separator: "\n").utf8)).write(to: directory.appending(path: "index.lzfse"))

        try ChunkFile.write(footprintOrder.map { try encoder.encode(footprints[$0]) }, to: directory.appending(path: "footprints.bin"))

        var unitItems: [Data] = []
        var unitNumbers: [Data: Int] = [:]
        var records: [Data] = []
        for old in symbolOrder {
            var symbol = symbols[old]
            let drawn = try encoder.encode(symbol.units)
            let number = unitNumbers[drawn] ?? unitItems.count
            if number == unitItems.count {
                unitNumbers[drawn] = number
                unitItems.append(drawn)
            }
            symbol.units = []
            records.append(try encoder.encode(SymbolRecord(symbol: symbol, units: number)))
        }
        try ChunkFile.write(records, to: directory.appending(path: "symbols.bin"))
        try ChunkFile.write(unitItems, to: directory.appending(path: "units.bin"))
    }

    /// Fields can't hold tabs or line breaks.
    private static func clean(_ text: String) -> String {
        guard text.contains(where: { $0 == "\t" || $0.isNewline }) else { return text }
        return text.split(whereSeparator: { $0 == "\t" || $0.isNewline }).joined(separator: " ")
    }

    // MARK: Index

    /// Parsed as bytes rather than `String` lines and fields, which is several
    /// times faster for tens of thousands of parts.
    private static func parseIndex(_ data: Data) throws -> ([String], [Entry]) {
        let bytes = [UInt8](data)
        var lines = bytes.split(separator: 0x0A, omittingEmptySubsequences: false)[...]
        func text(_ slice: ArraySlice<UInt8>) -> String { String(decoding: slice, as: UTF8.self) }
        guard let header = lines.popFirst(), text(header) == indexHeader, let marker = lines.popFirst(), text(marker) == "#footprints" else {
            throw FormatError(description: "not a simplePCB part pack index, or another version")
        }
        var footprintIDs: [String] = []
        while let line = lines.popFirst(), text(line) != "#parts" {
            footprintIDs.append(text(line))
        }
        func integer(_ slice: ArraySlice<UInt8>) -> Int? {
            var value = 0, negative = false, any = false
            for byte in slice {
                if byte == 0x2D && !any && !negative { negative = true; continue }
                guard byte >= 0x30 && byte <= 0x39 else { return nil }
                value = value * 10 + Int(byte - 0x30)
                any = true
            }
            return any ? (negative ? -value : value) : nil
        }
        var entries: [Entry] = []
        entries.reserveCapacity(lines.count)
        for line in lines where !line.isEmpty {
            let fields = line.split(separator: 0x09, omittingEmptySubsequences: false)
            guard fields.count == 11, let category = PartCategory(rawValue: text(fields[3])),
                  let footprint = integer(fields[9]), let symbol = integer(fields[10]) else {
                throw FormatError(description: "malformed index line: \(text(line.prefix(80)))")
            }
            func optional(_ field: ArraySlice<UInt8>) -> String? { field.isEmpty ? nil : text(field) }
            entries.append(Entry(
                id: text(fields[0]),
                name: text(fields[1]),
                summary: text(fields[2]),
                category: category,
                referencePrefix: text(fields[4]),
                keywords: fields[5].split(separator: 0x20).map(text),
                mpn: optional(fields[6]),
                manufacturer: optional(fields[7]),
                value: optional(fields[8]),
                footprint: footprint,
                symbol: symbol < 0 ? nil : symbol
            ))
        }
        return (footprintIDs, entries)
    }

    // MARK: Compression

    // The browser and Linux builds have no Apple compression: they read
    // packs with the vendored LZFSE decoder, and never write them.
    #if os(WASI) || os(Linux)
    struct LZFSEError: Swift.Error {}

    static func compress(_ data: Data) throws -> Data { throw LZFSEError() }

    static func decompress(_ data: Data) throws -> Data {
        // The decoded size isn't stored, so grow the buffer until it fits.
        var capacity = max(data.count * 4, 64 * 1024)
        while capacity <= 1 << 30 {
            var output = Data(count: capacity)
            let written = output.withUnsafeMutableBytes { destination in
                data.withUnsafeBytes { source in
                    lzfse_decode_buffer(
                        destination.baseAddress!.assumingMemoryBound(to: UInt8.self), capacity,
                        source.baseAddress!.assumingMemoryBound(to: UInt8.self), data.count,
                        nil
                    )
                }
            }
            if written == 0 { throw LZFSEError() }
            if written < capacity {
                output.count = written
                return output
            }
            capacity *= 4
        }
        throw LZFSEError()
    }
    #else
    static func compress(_ data: Data) throws -> Data {
        try (data as NSData).compressed(using: .lzfse) as Data
    }

    static func decompress(_ data: Data) throws -> Data {
        try (data as NSData).decompressed(using: .lzfse) as Data
    }
    #endif
}

/// A file of numbered items in compressed chunks: see `PartPack`.
private final class ChunkFile: Sendable {
    static let magic = Data("PCBPACK2".utf8)
    static let chunkSize = 64 * 1024

    private struct Item {
        var chunk: Int
        var offset: Int
        var length: Int
    }

    private let data: Data
    private let chunks: [Range<Int>]
    private let items: [Item]
    /// The last few chunks decompressed, since neighbors are often read together.
    private let recent = Mutex<[(chunk: Int, data: Data)]>([])

    var count: Int { items.count }

    init(url: URL) throws {
        data = try Data(contentsOf: url, options: .alwaysMapped)
        let name = url.lastPathComponent
        guard data.count >= 16, data.prefix(8) == Self.magic else {
            throw PartPack.FormatError(description: "\(name) isn't a part pack file of this version")
        }
        let base = data.startIndex
        let itemCount = Int(Self.readUInt32(data, at: base + 8)), chunkCount = Int(Self.readUInt32(data, at: base + 12))
        let tables = 16 + chunkCount * 12 + itemCount * 12
        guard data.count >= tables else { throw PartPack.FormatError(description: "\(name) is truncated") }
        var chunks: [Range<Int>] = []
        for number in 0..<chunkCount {
            let entry = base + 16 + number * 12
            let offset = Int(Self.readUInt64(data, at: entry)), length = Int(Self.readUInt32(data, at: entry + 8))
            guard offset >= tables, offset + length <= data.count else { throw PartPack.FormatError(description: "\(name): chunk \(number) lies outside the file") }
            chunks.append((base + offset)..<(base + offset + length))
        }
        var items: [Item] = []
        items.reserveCapacity(itemCount)
        for number in 0..<itemCount {
            let entry = base + 16 + chunkCount * 12 + number * 12
            let item = Item(chunk: Int(Self.readUInt32(data, at: entry)), offset: Int(Self.readUInt32(data, at: entry + 4)), length: Int(Self.readUInt32(data, at: entry + 8)))
            guard item.chunk < chunkCount else { throw PartPack.FormatError(description: "\(name): item \(number) is in a missing chunk") }
            items.append(item)
        }
        self.chunks = chunks
        self.items = items
    }

    func item(_ number: Int) throws -> Data {
        guard items.indices.contains(number) else { throw PartPack.FormatError(description: "no item \(number)") }
        let item = items[number]
        let chunk = try chunkData(item.chunk)
        guard item.offset >= 0, item.length >= 0, item.offset + item.length <= chunk.count else {
            throw PartPack.FormatError(description: "item \(number) lies outside its chunk")
        }
        return chunk.subdata(in: item.offset..<(item.offset + item.length))
    }

    private func chunkData(_ number: Int) throws -> Data {
        if let hit = recent.withLock({ $0.first { $0.chunk == number }?.data }) { return hit }
        let decompressed = try PartPack.decompress(data[chunks[number]])
        recent.withLock { recent in
            recent.insert((number, decompressed), at: 0)
            if recent.count > 4 { recent.removeLast() }
        }
        return decompressed
    }

    static func write(_ items: [Data], to url: URL) throws {
        var chunks: [Data] = []
        var table: [(chunk: Int, offset: Int, length: Int)] = []
        var current = Data()
        for item in items {
            if !current.isEmpty && current.count + item.count > chunkSize {
                chunks.append(current)
                current = Data()
            }
            table.append((chunks.count, current.count, item.count))
            current.append(item)
        }
        if !current.isEmpty { chunks.append(current) }
        let compressed = try chunks.map { try PartPack.compress($0) }

        var file = magic
        append(UInt32(items.count), to: &file)
        append(UInt32(compressed.count), to: &file)
        var offset = 16 + compressed.count * 12 + items.count * 12
        for chunk in compressed {
            append(UInt64(offset), to: &file)
            append(UInt32(chunk.count), to: &file)
            offset += chunk.count
        }
        for entry in table {
            append(UInt32(entry.chunk), to: &file)
            append(UInt32(entry.offset), to: &file)
            append(UInt32(entry.length), to: &file)
        }
        for chunk in compressed { file.append(chunk) }
        try file.write(to: url)
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    private static func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
        (0..<4).reduce(UInt32(0)) { $0 | UInt32(data[offset + $1]) << (8 * $1) }
    }

    private static func readUInt64(_ data: Data, at offset: Int) -> UInt64 {
        (0..<8).reduce(UInt64(0)) { $0 | UInt64(data[offset + $1]) << (8 * $1) }
    }
}
