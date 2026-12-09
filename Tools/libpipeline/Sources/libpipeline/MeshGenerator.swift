import Foundation
import PCBCore

/// Builds a `MeshAsset` from a generated model's boxes: one submesh per
/// material, in footprint coordinates (millimeters, Y up, Z up from the board).
enum MeshGenerator {
    static func mesh(for model: GeneratedModel, materials: [String: MaterialSpec]) throws -> MeshAsset {
        var order: [String] = []
        var submeshes: [String: MeshAsset.Submesh] = [:]
        for box in model.boxes {
            guard let spec = materials[box.material] else {
                throw PipelineError(description: "\(model.name): unknown material \(box.material)")
            }
            guard box.size.count == 3, box.at.count == 3, box.size.allSatisfy({ $0 > 0 }) else {
                throw PipelineError(description: "\(model.name): a box needs a positive 3-value size and a 3-value position")
            }
            if submeshes[box.material] == nil {
                order.append(box.material)
                submeshes[box.material] = MeshAsset.Submesh(name: box.material, material: try spec.material(), positions: [], normals: [], indices: [])
            }
            let count = box.count ?? [1, 1]
            let pitch = box.pitch ?? [0, 0]
            guard count.count == 2, pitch.count == 2, count.allSatisfy({ $0 >= 1 }) else {
                throw PipelineError(description: "\(model.name): count and pitch need two values")
            }
            for ix in 0..<count[0] {
                for iy in 0..<count[1] {
                    let center = SIMD3<Float>(
                        Float(box.at[0] + Double(ix) * pitch[0]),
                        Float(box.at[1] + Double(iy) * pitch[1]),
                        Float(box.at[2] + box.size[2] / 2)
                    )
                    appendBox(center: center, size: SIMD3(box.size.map(Float.init)), to: &submeshes[box.material]!)
                }
            }
        }
        var result = order.map { submeshes[$0]! }
        for plate in model.plates ?? [] {
            guard let spec = materials[plate.material] else {
                throw PipelineError(description: "\(model.name): unknown material \(plate.material)")
            }
            result += try plateMeshes(plate, material: spec.material(), model: model.name)
        }
        return MeshAsset(submeshes: result)
    }

    /// A plate is a little board: the same mesh as the 3D board, so its
    /// rounded corners and hole walls are shaded smooth.
    private static func plateMeshes(_ plate: GeneratedModel.Plate, material: MeshAsset.Material, model: String) throws -> [MeshAsset.Submesh] {
        guard plate.size.count == 2, plate.at.count == 3, plate.size.allSatisfy({ $0 > 0 }), plate.thickness > 0 else {
            throw PipelineError(description: "\(model): a plate needs a positive 2-value size, a thickness and a 3-value position")
        }
        let (width, height) = (plate.size[0], plate.size[1])
        var board = Board.rectangular(width: .mm(width), height: .mm(height), cornerRadius: .mm(plate.cornerRadius ?? 0))
        board.stackup.thickness = .mm(plate.thickness)
        // Board coordinates run from the lower-left corner; the model's from its origin.
        let origin = SIMD2(plate.at[0] - width / 2, plate.at[1] - height / 2)
        board.holes = (plate.holes ?? []).map { hole in
            MountingHole(position: .mm(hole.at[0] - origin.x, hole.at[1] - origin.y), diameter: .mm(hole.diameter))
        }
        let offset = SIMD3<Float>(Float(origin.x), Float(origin.y), Float(plate.at[2]))
        return board.mesh().submeshes.map { submesh in
            var moved = submesh
            moved.name = "\(plate.material)-\(submesh.name)"
            moved.positions = submesh.positions.map { $0 + offset }
            if submesh.name != "edge" { moved.material = material }
            return moved
        }
    }

    /// Six faces with their own vertices so each face gets a flat normal,
    /// wound counter-clockwise seen from outside.
    private static func appendBox(center: SIMD3<Float>, size: SIMD3<Float>, to submesh: inout MeshAsset.Submesh) {
        let half = size / 2
        // Each face: outward normal and two in-plane axes (u × v = normal), so
        // the corners c±u±v come out counter-clockwise from outside.
        let faces: [(normal: SIMD3<Float>, u: SIMD3<Float>, v: SIMD3<Float>)] = [
            (SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)),
            (SIMD3(-1, 0, 0), SIMD3(0, 0, 1), SIMD3(0, 1, 0)),
            (SIMD3(0, 1, 0), SIMD3(0, 0, 1), SIMD3(1, 0, 0)),
            (SIMD3(0, -1, 0), SIMD3(1, 0, 0), SIMD3(0, 0, 1)),
            (SIMD3(0, 0, 1), SIMD3(1, 0, 0), SIMD3(0, 1, 0)),
            (SIMD3(0, 0, -1), SIMD3(0, 1, 0), SIMD3(1, 0, 0)),
        ]
        for face in faces {
            let base = UInt32(submesh.positions.count)
            let c = center + face.normal * half
            let u = face.u * half
            let v = face.v * half
            submesh.positions += [c - u - v, c + u - v, c + u + v, c - u + v]
            submesh.normals += Array(repeating: face.normal, count: 4)
            submesh.indices += [base, base + 1, base + 2, base, base + 2, base + 3]
        }
    }
}
