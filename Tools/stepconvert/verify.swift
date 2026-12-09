// Inspect and sanity-check .pcbmesh files written by stepconvert.
//
//   swift Tools/stepconvert/verify.swift file.pcbmesh [more.pcbmesh ...]
//
// Parses the "PCBM" v1 format (see Packages/PCBKit/Sources/PCBCore/Geometry/Mesh.swift)
// independently of PCBKit and prints per-submesh materials, counts and bounds, plus
// two orientation checks:
//   - signed volume: positive when triangles are counter-clockwise seen from outside
//     (only meaningful for closed solids, which KiCad models are);
//   - flipped: triangles whose winding disagrees with their stored vertex normals.
// Exits with status 1 if any file fails to parse or fails a check.

import Foundation

struct ParseError: Error, CustomStringConvertible {
    let description: String
}

struct Reader {
    let bytes: [UInt8]
    var offset = 0

    mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
        guard count >= 0, offset + count <= bytes.count else { throw ParseError(description: "truncated at byte \(offset)") }
        defer { offset += count }
        return bytes[offset..<(offset + count)]
    }

    mutating func u32() throws -> UInt32 {
        try take(4).reversed().reduce(0) { $0 << 8 | UInt32($1) }
    }

    mutating func f32() throws -> Float {
        Float(bitPattern: try u32())
    }

    mutating func vec() throws -> SIMD3<Float> {
        SIMD3(try f32(), try f32(), try f32())
    }
}

func cross(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> {
    SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
}

func dot(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
    (a * b).sum()
}

func fmt(_ v: Float, _ digits: Int = 3) -> String {
    String(format: "%.\(digits)f", v)
}

func describe(_ v: SIMD3<Float>) -> String {
    "(\(fmt(v.x)), \(fmt(v.y)), \(fmt(v.z)))"
}

/// Returns true if the file parsed and passed the checks.
func verify(path: String) -> Bool {
    guard let data = FileManager.default.contents(atPath: path) else {
        print("\(path): cannot read")
        return false
    }
    var reader = Reader(bytes: [UInt8](data))
    var ok = true
    do {
        guard try reader.take(4).elementsEqual("PCBM".utf8) else { throw ParseError(description: "bad magic") }
        let version = try reader.u32()
        guard version == 1 else { throw ParseError(description: "unsupported version \(version)") }
        let count = try reader.u32()
        print("\(path): \(data.count) bytes, \(count) submeshes")

        var lower = SIMD3<Float>(repeating: .infinity)
        var upper = SIMD3<Float>(repeating: -.infinity)
        var totalVertices = 0
        var totalTriangles = 0
        var totalVolume: Float = 0
        var totalFlipped = 0

        for _ in 0..<count {
            let nameLength = Int(try reader.u32())
            let name = String(decoding: try reader.take(nameLength), as: UTF8.self)
            let m = try (0..<6).map { _ in try reader.f32() }
            let vertexCount = Int(try reader.u32())
            let indexCount = Int(try reader.u32())
            let positions = try (0..<vertexCount).map { _ in try reader.vec() }
            let normals = try (0..<vertexCount).map { _ in try reader.vec() }
            let indices = try (0..<indexCount).map { _ in Int(try reader.u32()) }

            guard indexCount % 3 == 0 else { throw ParseError(description: "\(name): index count \(indexCount) not a multiple of 3") }
            guard indices.allSatisfy({ $0 < vertexCount }) else { throw ParseError(description: "\(name): index out of range") }
            let badNormals = normals.filter { abs(($0 * $0).sum().squareRoot() - 1) > 1e-3 }.count
            let badPositions = positions.filter { !($0.x.isFinite && $0.y.isFinite && $0.z.isFinite) }.count

            var lo = SIMD3<Float>(repeating: .infinity)
            var hi = SIMD3<Float>(repeating: -.infinity)
            for p in positions {
                lo = pointwiseMin(lo, p)
                hi = pointwiseMax(hi, p)
            }
            lower = pointwiseMin(lower, lo)
            upper = pointwiseMax(upper, hi)

            var volume: Float = 0
            var flipped = 0
            for t in stride(from: 0, to: indexCount, by: 3) {
                let (a, b, c) = (indices[t], indices[t + 1], indices[t + 2])
                let (p0, p1, p2) = (positions[a], positions[b], positions[c])
                volume += dot(p0, cross(p1, p2)) / 6
                let faceNormal = cross(p1 - p0, p2 - p0)
                if dot(faceNormal, normals[a] + normals[b] + normals[c]) < 0 { flipped += 1 }
            }
            totalVertices += vertexCount
            totalTriangles += indexCount / 3
            totalVolume += volume
            totalFlipped += flipped

            print("  \(name)")
            print("    rgba \(fmt(m[0])) \(fmt(m[1])) \(fmt(m[2])) \(fmt(m[3], 2))  metallic \(fmt(m[4], 2))  roughness \(fmt(m[5], 2))")
            print("    \(vertexCount) vertices, \(indexCount / 3) triangles, bounds \(describe(lo))…\(describe(hi)), flipped \(flipped)")
            if badNormals > 0 || badPositions > 0 {
                print("    ERROR: \(badNormals) non-unit normals, \(badPositions) non-finite positions")
                ok = false
            }
        }
        guard reader.offset == reader.bytes.count else {
            throw ParseError(description: "\(reader.bytes.count - reader.offset) trailing bytes")
        }
        let size = upper - lower
        print("  total: \(totalVertices) vertices, \(totalTriangles) triangles")
        print("  bounds mm: min \(describe(lower)) max \(describe(upper)) size \(fmt(size.x)) × \(fmt(size.y)) × \(fmt(size.z))")
        print("  signed volume \(fmt(totalVolume, 4)) mm³, flipped triangles \(totalFlipped)")
        if totalVolume <= 0 {
            print("  ERROR: non-positive signed volume (inside-out winding?)")
            ok = false
        }
        if totalFlipped * 100 > max(totalTriangles, 1) {
            print("  ERROR: more than 1% of triangles disagree with their normals")
            ok = false
        }
    } catch {
        print("\(path): ERROR \(error)")
        return false
    }
    return ok
}

let paths = Array(CommandLine.arguments.dropFirst())
if paths.isEmpty {
    print("usage: swift verify.swift file.pcbmesh [...]")
    exit(2)
}
var allOK = true
for path in paths {
    if !verify(path: path) { allOK = false }
}
exit(allOK ? 0 : 1)
