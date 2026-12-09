/// A triangle mesh for 3D display, such as a component body or the board.
///
/// Units are millimeters in footprint coordinates: X right, Y up (toward the
/// top of the board drawing), Z up out of the board's top surface.
///
/// Meshes are stored in a small binary format (`encoded()`), written by the
/// library pipeline and read at runtime. All values are little-endian:
///
///     "PCBM"  magic
///     u32     version (1)
///     u32     submesh count
///     per submesh:
///       u32 name byte count, UTF-8 name
///       f32×4 base color RGBA (0…1), f32 metallic, f32 roughness
///       u32 vertex count, u32 index count
///       f32×3 × vertex count   positions
///       f32×3 × vertex count   normals
///       u32 × index count      triangle indices (counter-clockwise front faces)
///
/// A file may hold that data LZFSE-compressed instead (`compressedEncoding()`),
/// which makes typical component meshes about four times smaller; `init(data:)`
/// reads either.
public struct MeshAsset: Hashable, Sendable {
    public struct Material: Hashable, Sendable {
        public var red: Float
        public var green: Float
        public var blue: Float
        public var alpha: Float
        public var metallic: Float
        public var roughness: Float

        public init(red: Float, green: Float, blue: Float, alpha: Float = 1, metallic: Float = 0, roughness: Float = 0.5) {
            self.red = red
            self.green = green
            self.blue = blue
            self.alpha = alpha
            self.metallic = metallic
            self.roughness = roughness
        }
    }

    public struct Submesh: Hashable, Sendable {
        public var name: String
        public var material: Material
        public var positions: [SIMD3<Float>]
        public var normals: [SIMD3<Float>]
        public var indices: [UInt32]

        public init(name: String, material: Material, positions: [SIMD3<Float>], normals: [SIMD3<Float>], indices: [UInt32]) {
            self.name = name
            self.material = material
            self.positions = positions
            self.normals = normals
            self.indices = indices
        }
    }

    public var submeshes: [Submesh]

    public init(submeshes: [Submesh]) {
        self.submeshes = submeshes
    }

    public enum DecodingError: Error, Hashable, Sendable {
        case notAMesh
        case unsupportedVersion(UInt32)
        case truncated
        case invalidIndex
    }

    static let magic = Data("PCBM".utf8)
    static let version: UInt32 = 1

    public func encoded() -> Data {
        var data = Self.magic
        data.appendLittleEndian(Self.version)
        data.appendLittleEndian(UInt32(submeshes.count))
        for submesh in submeshes {
            let name = Data(submesh.name.utf8)
            data.appendLittleEndian(UInt32(name.count))
            data.append(name)
            let material = submesh.material
            for value in [material.red, material.green, material.blue, material.alpha, material.metallic, material.roughness] {
                data.appendLittleEndian(value.bitPattern)
            }
            data.appendLittleEndian(UInt32(submesh.positions.count))
            data.appendLittleEndian(UInt32(submesh.indices.count))
            for vector in submesh.positions + submesh.normals {
                data.appendLittleEndian(vector.x.bitPattern)
                data.appendLittleEndian(vector.y.bitPattern)
                data.appendLittleEndian(vector.z.bitPattern)
            }
            for index in submesh.indices {
                data.appendLittleEndian(index)
            }
        }
        return data
    }

    // LZFSE compression is Apple-only; elsewhere meshes are only read.
    #if canImport(Darwin)
    /// `encoded()`, LZFSE-compressed.
    public func compressedEncoding() throws -> Data {
        try (encoded() as NSData).compressed(using: .lzfse) as Data
    }
    #endif

    /// Reads `encoded()` or `compressedEncoding()` data.
    public init(data: Data) throws {
        var data = data
        if data.prefix(4) != Self.magic {
            #if os(WASI) || os(Linux)
            throw DecodingError.notAMesh
            #else
            guard let decompressed = try? (data as NSData).decompressed(using: .lzfse) as Data else {
                throw DecodingError.notAMesh
            }
            data = decompressed
            #endif
        }
        var reader = ByteReader(data: data)
        guard try reader.read(count: 4) == Self.magic else { throw DecodingError.notAMesh }
        let version = try reader.readUInt32()
        guard version == Self.version else { throw DecodingError.unsupportedVersion(version) }

        let count = try reader.readUInt32()
        var submeshes: [Submesh] = []
        for _ in 0..<count {
            let nameLength = try reader.readCount(bytesEach: 1)
            let name = String(decoding: try reader.read(count: nameLength), as: UTF8.self)
            let values = try (0..<6).map { _ in try reader.readFloat() }
            let material = Material(red: values[0], green: values[1], blue: values[2], alpha: values[3], metallic: values[4], roughness: values[5])
            // Positions and normals: 24 bytes a vertex.
            let vertexCount = try reader.readCount(bytesEach: 24)
            let indexCount = try reader.readCount(bytesEach: 4)
            let positions = try (0..<vertexCount).map { _ in try reader.readVector() }
            let normals = try (0..<vertexCount).map { _ in try reader.readVector() }
            let indices = try (0..<indexCount).map { _ in try reader.readUInt32() }
            guard indices.allSatisfy({ Int($0) < vertexCount }) else { throw DecodingError.invalidIndex }
            submeshes.append(Submesh(name: name, material: material, positions: positions, normals: normals, indices: indices))
        }
        self.submeshes = submeshes
    }

    /// Axis-aligned bounds of all vertices, or nil for an empty mesh.
    public var bounds: (min: SIMD3<Float>, max: SIMD3<Float>)? {
        let all = submeshes.flatMap(\.positions)
        guard var lower = all.first else { return nil }
        var upper = lower
        for position in all {
            lower = pointwiseMin(lower, position)
            upper = pointwiseMax(upper, position)
        }
        return (lower, upper)
    }
}

extension Data {
    fileprivate mutating func appendLittleEndian(_ value: UInt32) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}

private struct ByteReader {
    let data: Data
    var offset: Int

    init(data: Data) {
        self.data = data
        offset = data.startIndex
    }

    mutating func read(count: Int) throws -> Data {
        guard count >= 0, offset + count <= data.endIndex else { throw MeshAsset.DecodingError.truncated }
        defer { offset += count }
        return data[offset..<(offset + count)]
    }

    mutating func readUInt32() throws -> UInt32 {
        let bytes = try read(count: 4)
        return bytes.reversed().reduce(0) { $0 << 8 | UInt32($1) }
    }

    /// A count of things still to come, each at least `bytesEach` long. A
    /// count the rest of the file can't hold is a damaged file: refused
    /// here, before it's used as a size (and where `Int` is 32 bits, before
    /// it overflows one).
    mutating func readCount(bytesEach: Int) throws -> Int {
        let count = try readUInt32()
        guard UInt64(count) * UInt64(bytesEach) <= UInt64(data.endIndex - offset) else { throw MeshAsset.DecodingError.truncated }
        return Int(count)
    }

    mutating func readFloat() throws -> Float {
        Float(bitPattern: try readUInt32())
    }

    mutating func readVector() throws -> SIMD3<Float> {
        SIMD3(try readFloat(), try readFloat(), try readFloat())
    }
}
