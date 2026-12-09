/// Reads and writes the design package format: a folder containing
///
/// - `manifest.json`: format version and the app that wrote it
/// - `design.json`: the design
/// - `conversation.json`: the conversation with Claude, when there is one
///
/// JSON keys are sorted and pretty-printed so designs diff cleanly in git.
/// Later phases add files (3D model cache, schematic sheets) next to these.
public enum DesignArchive {
    public static let formatVersion = 1

    static let manifestFileName = "manifest.json"
    static let designFileName = "design.json"
    static let conversationFileName = "conversation.json"

    public enum Error: Swift.Error, Hashable, Sendable {
        case notAPackage
        case missingFile(String)
        case unsupportedFormatVersion(Int)
        /// More than any real board has: a damaged or hostile file.
        case tooLarge
    }

    struct Manifest: Codable {
        var formatVersion: Int
        var generator: String
    }

    /// The files making up the package, keyed by file name.
    public static func encode(_ design: Design, conversation: [ConversationEntry] = [], generator: String = "PCBCore") throws -> [String: Data] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        var files = [
            manifestFileName: try encoder.encode(Manifest(formatVersion: formatVersion, generator: generator)),
            designFileName: try encoder.encode(design),
        ]
        if !conversation.isEmpty {
            files[conversationFileName] = try encoder.encode(conversation)
        }
        return files
    }

    /// The conversation saved with a design; none if there isn't one or it
    /// can't be read, which never keeps the design from opening.
    public static func conversation(from files: [String: Data]) -> [ConversationEntry] {
        guard let data = files[conversationFileName] else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([ConversationEntry].self, from: data)) ?? []
    }

    public static func decode(_ files: [String: Data]) throws -> Design {
        guard let manifestData = files[manifestFileName] else { throw Error.missingFile(manifestFileName) }
        let decoder = JSONDecoder()
        let manifest = try decoder.decode(Manifest.self, from: manifestData)
        guard manifest.formatVersion <= formatVersion else {
            throw Error.unsupportedFormatVersion(manifest.formatVersion)
        }
        guard let designData = files[designFileName] else { throw Error.missingFile(designFileName) }
        guard designData.count <= limits.bytes else { throw Error.tooLarge }
        let design = try decoder.decode(Design.self, from: designData)
        guard design.parts.count <= limits.parts, design.footprints.count <= limits.parts, design.symbols.count <= limits.parts,
              design.nets.count <= limits.nets, design.tracks.count <= limits.tracks, design.vias.count <= limits.vias,
              design.zones.count <= limits.zones, design.texts.count <= limits.texts, design.dimensions.count <= limits.texts
        else { throw Error.tooLarge }
        return design
    }

    /// Far beyond any real board, so a file can't make the app spend all
    /// its memory or time on filling and checking what it describes.
    static let limits = (bytes: 256 << 20, parts: 20_000, nets: 50_000, tracks: 1_000_000, vias: 200_000, zones: 5_000, texts: 20_000)

    // FileWrapper is Apple-only; the browser build reads and writes the files directly.
    #if canImport(Darwin)
    public static func fileWrapper(for design: Design, conversation: [ConversationEntry] = [], generator: String = "PCBCore") throws -> FileWrapper {
        let files = try encode(design, conversation: conversation, generator: generator)
        return FileWrapper(directoryWithFileWrappers: files.mapValues { FileWrapper(regularFileWithContents: $0) })
    }

    public static func design(from fileWrapper: FileWrapper) throws -> Design {
        try contents(of: fileWrapper).design
    }

    /// The design and the conversation saved with it.
    public static func contents(of fileWrapper: FileWrapper) throws -> (design: Design, conversation: [ConversationEntry]) {
        guard fileWrapper.isDirectory, let children = fileWrapper.fileWrappers else { throw Error.notAPackage }
        let files = children.compactMapValues { $0.isRegularFile ? $0.regularFileContents : nil }
        return (try decode(files), conversation(from: files))
    }
    #endif
}

extension DesignArchive.Error: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .notAPackage:
            "The file isn't a design package."
        case .missingFile(let name):
            "The design is damaged: \(name) is missing."
        case .tooLarge:
            "The design is far larger than any board can be, so it wasn't opened. The file may be damaged."
        case .unsupportedFormatVersion(let version):
            "The design was saved by a newer version of the app (format \(version)). Update the app to open it."
        }
    }
}
