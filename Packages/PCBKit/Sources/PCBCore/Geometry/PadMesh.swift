extension Pad {
    /// A polygon pad's copper as a slab `thickness` thick, from z = 0 up, in
    /// millimeters in the pad's own frame (around `position`, before
    /// `rotation`), for the 3D views. Nil for the other shapes, which those
    /// views draw as rounded boxes.
    ///
    /// The outline is rebuilt as a region first, so a pad whose outline joins
    /// a hole or a separate piece through a zero-width cut gets the hole and
    /// the pieces back, with walls only where copper really ends.
    public func polygonSlab(thickness: Length, material: MeshAsset.Material) -> MeshAsset? {
        guard case .polygon(let points) = shape, points.count >= 3 else { return nil }
        let region = PolygonSet(rings: [points], fillRule: .nonZero)
        let height = Float(thickness.millimeters)
        var slab = MeshAsset.Submesh(name: "pad", material: material, positions: [], normals: [], indices: [])
        for polygon in region.polygons {
            // Outer rings run counter-clockwise and holes clockwise, so the
            // right of travel is always away from the copper.
            let rings = polygon.rings.map { ring in ring.map { SIMD2($0.x.millimeters, $0.y.millimeters) } }
            let triangles = Triangulation.triangulate(rings)
            let flat = rings.flatMap { $0 }.map { SIMD2<Float>($0) }

            var base = UInt32(slab.positions.count)
            slab.positions += flat.map { SIMD3($0, height) }
            slab.normals += Array(repeating: SIMD3(0, 0, 1), count: flat.count)
            slab.indices += triangles.map { base + UInt32($0) }

            base = UInt32(slab.positions.count)
            slab.positions += flat.map { SIMD3($0, 0) }
            slab.normals += Array(repeating: SIMD3(0, 0, -1), count: flat.count)
            for triangle in stride(from: 0, to: triangles.count - 2, by: 3) {
                slab.indices += [base + UInt32(triangles[triangle]), base + UInt32(triangles[triangle + 2]), base + UInt32(triangles[triangle + 1])]
            }

            for ring in rings {
                for index in ring.indices {
                    let a = SIMD2<Float>(ring[index]), b = SIMD2<Float>(ring[(index + 1) % ring.count])
                    let direction = b - a
                    let length = (direction * direction).sum().squareRoot()
                    guard length > 0 else { continue }
                    let normal = SIMD3(direction.y / length, -direction.x / length, 0)
                    let start = UInt32(slab.positions.count)
                    slab.positions += [SIMD3(a, 0), SIMD3(b, 0), SIMD3(b, height), SIMD3(a, height)]
                    slab.normals += [normal, normal, normal, normal]
                    slab.indices += [start, start + 1, start + 2, start, start + 2, start + 3]
                }
            }
        }
        return slab.indices.isEmpty ? nil : MeshAsset(submeshes: [slab])
    }
}
