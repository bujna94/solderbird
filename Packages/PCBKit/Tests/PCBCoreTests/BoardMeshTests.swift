import Foundation
import Testing
@testable import PCBCore

struct BoardMeshTests {
    let cm5 = Design.Examples.cm5MotorController.board

    /// A board with a clockwise custom outline, a cutout and holes, to check
    /// that orientation is normalized.
    var irregular: Board {
        let outline = Contour(start: .mm(0, 0), segments: [
            .line(to: .mm(0, 60)),
            .arc(center: .mm(20, 60), to: .mm(40, 60), clockwise: true),
            .line(to: .mm(80, 60)),
            .line(to: .mm(80, 0)),
            .line(to: .mm(0, 0)),
        ])
        var board = Board(outline: .custom(outline))
        board.cutouts = [Contour.rectangle(Rect(origin: .mm(50, 20), width: .mm(15), height: .mm(10)), cornerRadius: .mm(2))]
        board.holes = [MountingHole(position: .mm(10, 10), diameter: .mm(3.2)), MountingHole(position: .mm(70, 50), diameter: .mm(2.5))]
        board.stackup.thickness = .mm(1.0)
        return board
    }

    @Test func hasTheThreeSubmeshes() {
        let mesh = cm5.mesh()
        #expect(mesh.submeshes.map(\.name) == ["soldermask_top", "soldermask_bottom", "edge"])
        // New boards are black.
        #expect(mesh.submeshes[0].material == .soldermask(.black))
        #expect(mesh.submeshes[1].material == .soldermask(.black))
        #expect(mesh.submeshes[2].material == .boardEdge)
    }

    @Test(arguments: [0, 1])
    func structureIsValid(boardIndex: Int) {
        let board = [cm5, irregular][boardIndex]
        for submesh in board.mesh().submeshes {
            #expect(submesh.positions.count == submesh.normals.count)
            #expect(!submesh.indices.isEmpty)
            #expect(submesh.indices.count % 3 == 0)
            #expect(submesh.indices.allSatisfy { Int($0) < submesh.positions.count })
            #expect(submesh.normals.allSatisfy { abs(length($0) - 1) < 1e-5 }, "\(submesh.name) normals")
        }
    }

    @Test func topAndBottomFaceOutward() {
        let mesh = cm5.mesh()
        let thickness = Float(cm5.stackup.thickness.millimeters)
        let top = mesh.submeshes[0], bottom = mesh.submeshes[1]
        #expect(top.normals.allSatisfy { $0 == SIMD3(0, 0, 1) })
        #expect(bottom.normals.allSatisfy { $0 == SIMD3(0, 0, -1) })
        #expect(top.positions.allSatisfy { $0.z == thickness })
        #expect(bottom.positions.allSatisfy { $0.z == 0 })
    }

    @Test(arguments: [0, 1])
    func windingMatchesNormals(boardIndex: Int) {
        let board = [cm5, irregular][boardIndex]
        for submesh in board.mesh().submeshes {
            var mismatches = 0
            for start in stride(from: 0, to: submesh.indices.count, by: 3) {
                let corners = submesh.indices[start..<(start + 3)].map { Int($0) }
                let (a, b, c) = (submesh.positions[corners[0]], submesh.positions[corners[1]], submesh.positions[corners[2]])
                let face = cross(b - a, c - a)
                for corner in corners where dot(face, submesh.normals[corner]) <= 0 {
                    mismatches += 1
                }
            }
            #expect(mismatches == 0, "\(submesh.name)")
        }
    }

    @Test(arguments: [0, 1])
    func topAreaIsBoardMinusHoles(boardIndex: Int) {
        let board = [cm5, irregular][boardIndex]
        let mesh = board.mesh()
        let holes = board.holes.map { Double.pi * pow($0.diameter.millimeters / 2, 2) }
        let expected = board.outline.contour.area - board.cutouts.map(\.area).reduce(0, +) - holes.reduce(0, +)
        let flattened = ([board.outline.contour] + board.cutouts + board.holes.map { Contour.circle(center: $0.position, radius: $0.diameter / 2) })
            .map { polygonArea(millimeters($0.flattened(tolerance: .mm(0.02)))) }
        let flattenedArea = flattened[0] - flattened.dropFirst().reduce(0, +)
        for submesh in mesh.submeshes.prefix(2) {
            var area = 0.0
            for start in stride(from: 0, to: submesh.indices.count, by: 3) {
                let a = submesh.positions[Int(submesh.indices[start])]
                let b = submesh.positions[Int(submesh.indices[start + 1])]
                let c = submesh.positions[Int(submesh.indices[start + 2])]
                area += Double(length(cross(b - a, c - a))) / 2
            }
            // Exactly the flattened shape, which is within tolerance of the true one.
            #expect(abs(area - flattenedArea) / flattenedArea < 1e-5, "\(submesh.name): \(area) vs \(flattenedArea)")
            #expect(abs(area - expected) / expected < 1e-3, "\(submesh.name): \(area) vs \(expected)")
        }
    }

    @Test func boundsAreOutlineTimesThickness() throws {
        for board in [cm5, irregular] {
            let bounds = try #require(board.mesh().bounds)
            let outline = board.bounds
            let thickness = Float(board.stackup.thickness.millimeters)
            let expectedMin = SIMD3(Float(outline.min.x.millimeters), Float(outline.min.y.millimeters), 0)
            let expectedMax = SIMD3(Float(outline.max.x.millimeters), Float(outline.max.y.millimeters), thickness)
            // Arcs may be flattened to different points than `Board.bounds` uses.
            #expect(length(bounds.min - expectedMin) < 0.021)
            #expect(length(bounds.max - expectedMax) < 0.021)
            #expect(bounds.min.z == 0 && bounds.max.z == thickness)
        }
    }

    @Test func edgeNormalsPointAwayFromMaterial() {
        let board = cm5
        let edge = board.mesh().submeshes[2]
        let center = SIMD2<Float>(100, 50)
        let holeCenters = board.holes.map { SIMD2(Float($0.position.x.millimeters), Float($0.position.y.millimeters)) }
        for (position, normal) in zip(edge.positions, edge.normals) {
            #expect(normal.z == 0)
            let point = SIMD2(position.x, position.y)
            let flat = SIMD2(normal.x, normal.y)
            if let hole = holeCenters.first(where: { length(point - $0) < 2 }) {
                // Radial, pointing into the hole.
                let inward = normalize(hole - point)
                #expect(dot(flat, inward) > 0.999)
            } else {
                // The outline is convex, so outward means away from the center.
                #expect(dot(flat, point - center) > 0)
            }
        }
    }

    @Test func straightWallsHaveFlatNormals() {
        let edge = Board.rectangular(width: .mm(30), height: .mm(20)).mesh().submeshes[2]
        #expect(edge.positions.count == 4 * 4)
        let axes: [SIMD3<Float>] = [[1, 0, 0], [-1, 0, 0], [0, 1, 0], [0, -1, 0]]
        #expect(edge.normals.allSatisfy { axes.contains($0) })
        // Each wall is flat: all four corners share its normal.
        for wall in stride(from: 0, to: edge.normals.count, by: 4) {
            #expect(Set(edge.normals[wall..<(wall + 4)].map { "\($0)" }).count == 1)
        }
    }

    @Test func roundedCornersShadeSmoothly() {
        let edge = Board.rectangular(width: .mm(30), height: .mm(20), cornerRadius: .mm(3)).mesh().submeshes[2]
        // Where walls meet on an arc or its tangent ends, both share one normal.
        var positionNormals: [SIMD3<Float>: Set<SIMD3<Float>>] = [:]
        for (position, normal) in zip(edge.positions, edge.normals) {
            positionNormals[position, default: []].insert(normal)
        }
        #expect(positionNormals.values.allSatisfy { $0.count == 1 })
    }

    @Test func squareCornerOnArcStaysCrisp() {
        // A half disc: the arc meets the straight side at right angles.
        let outline = Contour(start: .mm(0, 0), segments: [
            .line(to: .mm(20, 0)),
            .arc(center: .mm(10, 0), to: .mm(0, 0), clockwise: false),
        ])
        let edge = Board(outline: .custom(outline)).mesh().submeshes[2]
        let corner = SIMD3<Float>(20, 0, 0)
        let normals = Set(zip(edge.positions, edge.normals).filter { $0.0 == corner }.map(\.1))
        #expect(normals.count == 2)
        #expect(normals.contains(SIMD3(0, -1, 0)))
    }

    @Test func edgeIncludesEveryHoleAndCutout() {
        let board = irregular
        let tolerance = Length.mm(0.02)
        let edge = board.mesh(tolerance: tolerance).submeshes[2]
        let rings = [board.outline.contour] + board.cutouts + board.holes.map { Contour.circle(center: $0.position, radius: $0.diameter / 2) }
        let wallCount = rings.map { $0.flattened(tolerance: tolerance).count }.reduce(0, +)
        #expect(edge.positions.count == 4 * wallCount)
        #expect(edge.indices.count == 6 * wallCount)
        // Wall area: perimeter × thickness.
        var area = 0.0
        for start in stride(from: 0, to: edge.indices.count, by: 3) {
            let a = edge.positions[Int(edge.indices[start])]
            let b = edge.positions[Int(edge.indices[start + 1])]
            let c = edge.positions[Int(edge.indices[start + 2])]
            area += Double(length(cross(b - a, c - a))) / 2
        }
        let perimeter = 80 + 60 + 40 + 60 + Double.pi * 20 // Outline: three sides, two flat top runs and a semicircle.
            + 2 * (11 + 6) + 2 * Double.pi * 2 // Rounded cutout.
            + Double.pi * (3.2 + 2.5) // Holes.
        #expect(abs(area - perimeter * 1.0) / area < 1e-3, "\(area) vs \(perimeter)")
    }

    @Test func degenerateOutlineGivesEmptyMesh() {
        #expect(Board.rectangular(width: .zero, height: .mm(10)).mesh().submeshes.isEmpty)
    }

    @Test func survivesEncoding() throws {
        let mesh = cm5.mesh()
        #expect(try MeshAsset(data: mesh.encoded()) == mesh)
    }
}

private func cross(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> {
    SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
}

private func dot<V: SIMD>(_ a: V, _ b: V) -> V.Scalar where V.Scalar: FloatingPoint {
    (a * b).sum()
}

private func length<V: SIMD>(_ v: V) -> V.Scalar where V.Scalar: FloatingPoint {
    dot(v, v).squareRoot()
}

private func normalize(_ v: SIMD2<Float>) -> SIMD2<Float> {
    v / length(v)
}
