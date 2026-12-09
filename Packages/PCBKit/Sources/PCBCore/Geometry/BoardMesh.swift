extension MeshAsset.Material {
    /// Classic green solder mask, in sRGB. Slightly glossy, like the real lacquer.
    public static let soldermask = MeshAsset.Material(red: 0.10, green: 0.36, blue: 0.20, metallic: 0, roughness: 0.35)
    /// A solder mask of the given color: glossy, or satin when matte.
    public static func soldermask(_ mask: SolderMask) -> MeshAsset.Material {
        MeshAsset.Material(red: Float(mask.red), green: Float(mask.green), blue: Float(mask.blue), metallic: 0, roughness: mask.isMatte ? 0.75 : 0.35)
    }
    /// The bare FR-4 glass-epoxy core seen on milled board edges, in sRGB.
    public static let boardEdge = MeshAsset.Material(red: 0.78, green: 0.70, blue: 0.48, metallic: 0, roughness: 0.8)
}

extension Board {
    /// A solid model of the bare board for 3D display, in millimeters with the
    /// bottom face at z = 0 and the top at the stackup thickness.
    ///
    /// Submeshes, so the app can style each one:
    /// - "soldermask_top": the top face, facing +Z.
    /// - "soldermask_bottom": the bottom face, facing −Z.
    /// - "edge": the milled side walls of the outline, cutouts and mounting
    ///   holes, facing away from the board material.
    ///
    /// Materials default to the board's solder mask and `.boardEdge`; replace a submesh's
    /// material to restyle it. Arcs are flattened so they stray from the true
    /// shape by at most `tolerance`. A degenerate outline gives an empty mesh.
    public func mesh(tolerance: Length = .mm(0.02)) -> MeshAsset {
        guard var outer = BoardRing(outline.contour, tolerance: tolerance), outer.signedArea != 0 else {
            return MeshAsset(submeshes: [])
        }
        // Wall normals point to the right of the direction of travel, so the
        // outline runs counter-clockwise and holes clockwise to make them all
        // face away from the material.
        if outer.signedArea < 0 { outer.reverse() }
        let holeContours = cutouts + holes.map { Contour.circle(center: $0.position, radius: $0.diameter / 2) }
        let rings = [outer] + holeContours.compactMap { contour -> BoardRing? in
            guard var ring = BoardRing(contour, tolerance: tolerance), ring.signedArea != 0 else { return nil }
            if ring.signedArea > 0 { ring.reverse() }
            return ring
        }

        let indices = Triangulation.triangulate(rings.map { $0.points.map(\.position) })
        let flat = rings.flatMap(\.points).map { SIMD2<Float>($0.position) }
        let thickness = Float(stackup.thickness.millimeters)

        let top = MeshAsset.Submesh(
            name: "soldermask_top",
            material: .soldermask(solderMask),
            positions: flat.map { SIMD3($0, thickness) },
            normals: Array(repeating: SIMD3(0, 0, 1), count: flat.count),
            indices: indices.map { UInt32($0) }
        )
        // Seen from below the same triangles wind clockwise, so swap two corners.
        var bottomIndices: [UInt32] = []
        bottomIndices.reserveCapacity(indices.count)
        for triangle in stride(from: 0, to: indices.count - 2, by: 3) {
            bottomIndices += [UInt32(indices[triangle]), UInt32(indices[triangle + 2]), UInt32(indices[triangle + 1])]
        }
        let bottom = MeshAsset.Submesh(
            name: "soldermask_bottom",
            material: .soldermask(solderMask),
            positions: flat.map { SIMD3($0, 0) },
            normals: Array(repeating: SIMD3(0, 0, -1), count: flat.count),
            indices: bottomIndices
        )

        var edge = MeshAsset.Submesh(name: "edge", material: .boardEdge, positions: [], normals: [], indices: [])
        for ring in rings {
            ring.appendWalls(to: &edge, height: thickness)
        }
        return MeshAsset(submeshes: [top, bottom, edge])
    }
}

/// One flattened ring of the board shape, remembering which points came from
/// arcs so the walls there can be shaded smooth.
private struct BoardRing {
    struct RingPoint {
        /// Millimeters.
        var position: SIMD2<Double>
        /// Whether an arc starts, ends or passes through this point.
        var onArc: Bool
    }

    var points: [RingPoint]

    /// Flattens the contour segment by segment (rather than with
    /// `Contour.flattened`) to learn where arcs are. The points are the same.
    /// Nil when fewer than three distinct points remain.
    init?(_ contour: Contour, tolerance: Length) {
        var points = [RingPoint(position: Self.millimeters(contour.start), onArc: false)]
        var current = contour.start
        for segment in contour.segments {
            switch segment {
            case .line(let end):
                points.append(RingPoint(position: Self.millimeters(end), onArc: false))
            case .arc:
                points[points.count - 1].onArc = true
                let arc = Contour(start: current, segments: [segment]).flattened(tolerance: tolerance)
                points += arc.dropFirst().map { RingPoint(position: Self.millimeters($0), onArc: true) }
            }
            current = segment.end
        }

        // Drop repeats, such as the closing point, keeping the arc flag of either.
        var unique: [RingPoint] = []
        for point in points {
            if let last = unique.last, last.position == point.position {
                unique[unique.count - 1].onArc = last.onArc || point.onArc
            } else {
                unique.append(point)
            }
        }
        while unique.count > 1, let last = unique.last, last.position == unique[0].position {
            unique[0].onArc = unique[0].onArc || last.onArc
            unique.removeLast()
        }
        guard unique.count >= 3 else { return nil }
        self.points = unique
    }

    private static func millimeters(_ point: Point) -> SIMD2<Double> {
        SIMD2(point.x.millimeters, point.y.millimeters)
    }

    /// Positive when counter-clockwise.
    var signedArea: Double {
        Triangulation.doubleSignedArea(points.map(\.position)) / 2
    }

    mutating func reverse() {
        points.reverse()
    }

    /// Walls more than this far from their neighbor keep a hard edge even on
    /// arcs, e.g. where an arc meets a line at a corner instead of tangentially.
    /// Arc steps at board-scale tolerances are far smaller.
    private static let maxSmoothAngle = 60.0 * .pi / 180

    /// Adds one quad per edge of the ring, from z = 0 to `height`, with normals
    /// to the right of the direction of travel.
    ///
    /// Each quad gets its own vertices so straight walls have flat normals and
    /// crisp corners. Where a point lies on an arc, the two walls meeting there
    /// share the averaged normal instead, so holes and rounded corners shade as
    /// smooth curves rather than facets.
    func appendWalls(to submesh: inout MeshAsset.Submesh, height: Float) {
        let count = points.count
        let wallNormals = (0..<count).map { index -> SIMD2<Double> in
            let direction = points[(index + 1) % count].position - points[index].position
            let normal = SIMD2(direction.y, -direction.x)
            return normal / (normal * normal).sum().squareRoot()
        }
        let cosMaxSmooth = cos(Self.maxSmoothAngle)

        /// The normal at `point` for the wall `own`, blending with `neighbor`.
        func normal(at point: RingPoint, own: SIMD2<Double>, neighbor: SIMD2<Double>) -> SIMD3<Float> {
            var normal = own
            if point.onArc, (own * neighbor).sum() >= cosMaxSmooth {
                let sum = own + neighbor
                normal = sum / (sum * sum).sum().squareRoot()
            }
            return SIMD3(Float(normal.x), Float(normal.y), 0)
        }

        for index in 0..<count {
            let next = (index + 1) % count
            let a = SIMD2<Float>(points[index].position)
            let b = SIMD2<Float>(points[next].position)
            let own = wallNormals[index]
            let normalA = normal(at: points[index], own: own, neighbor: wallNormals[(index + count - 1) % count])
            let normalB = normal(at: points[next], own: own, neighbor: wallNormals[next])

            let base = UInt32(submesh.positions.count)
            submesh.positions += [SIMD3(a, 0), SIMD3(b, 0), SIMD3(b, height), SIMD3(a, height)]
            submesh.normals += [normalA, normalB, normalB, normalA]
            // Counter-clockwise seen from the side the normal points to.
            submesh.indices += [base, base + 1, base + 2, base, base + 2, base + 3]
        }
    }
}
