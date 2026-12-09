import SwiftUI
import PCBCore
import RealityKit

/// A multimeter probe's tip on the board, for the bring-up check.
struct ProbeSpot: Equatable {
    enum Lead { case red, black }

    let lead: Lead
    /// Board coordinates.
    let point: Point
    /// The face it touches.
    let side: BoardSide
    /// The pad's copper outline, to light it.
    let pad: Contour?
}

extension Board3DScene {
    /// Puts the probes on their pads: each a slim pen with a metal tip,
    /// leaning away from the other so neither covers the pads, which glow
    /// in the probes' colors. They come down onto the pads.
    func showProbes(_ spots: [ProbeSpot], thickness: Length) {
        probesEntity.children.removeAll()
        guard !spots.isEmpty else { return }
        let top = Float(thickness.millimeters)
        let red = spots.first { $0.lead == .red }, black = spots.first { $0.lead == .black }
        var apart = SIMD2<Float>(1, 0)
        if let red, let black {
            let difference = SIMD2(Float((red.point.x - black.point.x).millimeters), Float((red.point.y - black.point.y).millimeters))
            if simd_length(difference) > 0.01 { apart = simd_normalize(difference) }
        }
        // Coming down needs the scene to play it; until the view is up they
        // just stand there.
        let still = PlatformAccessibility.reduceMotion || probesEntity.scene == nil
        for spot in spots {
            let onTop = spot.side == .top
            let glow = Self.padGlow(spot)
            glow.position.z = onTop ? top + 0.06 : -0.06
            probesEntity.addChild(glow)

            let outward = simd_normalize((spot.lead == .red ? apart : -apart) + SIMD2(0, 0.4))
            let lean: Float = 50 * .pi / 180
            let axis = simd_normalize(SIMD3(outward.x * sin(lean), outward.y * sin(lean), cos(lean) * (onTop ? 1 : -1)))
            let probe = Self.probeModel(spot.lead)
            let tip = contactPoint(for: spot, thickness: top)
            let resting = Transform(scale: .one, rotation: simd_quatf(from: [0, 0, 1], to: axis), translation: tip)
            var lifted = resting
            lifted.translation += axis * 14
            probe.transform = still ? resting : lifted
            probesEntity.addChild(probe)
            if !still {
                probe.move(to: resting, relativeTo: probesEntity, duration: 0.52, timingFunction: .easeOut)
            }
        }
    }

    // MARK: - Where the tip goes

    /// Where a probe can really touch the pad at `spot`: the first point,
    /// from the spot outwards across the pad, where looking straight down
    /// from that side reaches the bare pad or a part's metal (a pin's tip, a
    /// screw head, an end cap) rather than plastic or a coil's shield. As a
    /// last resort, the top of whatever covers the spot, never inside it.
    private func contactPoint(for spot: ProbeSpot, thickness: Float) -> SIMD3<Float> {
        let top = spot.side == .top
        let here = SIMD2(Float(spot.point.x.millimeters), Float(spot.point.y.millimeters))
        let surface = SIMD3(here.x, here.y, top ? thickness + 0.04 : -0.04)
        var candidates = [here]
        if let pad = spot.pad {
            let box = pad.bounds
            let steps = [-0.85, -0.6, -0.3, 0, 0.3, 0.6, 0.85]
            for a in steps {
                for b in steps {
                    let point = Point.mm(box.center.x.millimeters + box.width.millimeters / 2 * a, box.center.y.millimeters + box.height.millimeters / 2 * b)
                    if pad.contains(point) { candidates.append(SIMD2(Float(point.x.millimeters), Float(point.y.millimeters))) }
                }
            }
            candidates.sort { simd_distance_squared($0, here) < simd_distance_squared($1, here) }
        }
        let down = SIMD3<Float>(0, 0, top ? -1 : 1)
        // First the bare pad (or the solder on it, just above the board),
        // then raised metal (a pin's tip, a screw head), then whatever
        // covers it.
        var metal: SIMD3<Float>?, cover: SIMD3<Float>?
        for point in candidates {
            let origin = SIMD3(point.x, point.y, top ? thickness + 200 : -200)
            guard let hit = nearestHit(from: origin, along: down) else { return SIMD3(point.x, point.y, surface.z) }
            let height = top ? hit.point.z - thickness : -hit.point.z
            let touch = hit.point - down * 0.02
            if hit.metallic >= 0.5 {
                if height < 0.35 { return touch }
                if metal == nil { metal = touch }
            }
            if cover == nil { cover = touch }
        }
        return metal ?? cover ?? surface
    }

    /// The first part surface a ray (board coordinates) meets, and whether
    /// it's metal there.
    private func nearestHit(from origin: SIMD3<Float>, along direction: SIMD3<Float>) -> (point: SIMD3<Float>, metallic: Float)? {
        var best: (t: Float, metallic: Float)?
        for entity in partEntities.values {
            let bounds = entity.visualBounds(relativeTo: root)
            guard !bounds.isEmpty, (bounds.min.x...bounds.max.x).contains(origin.x), (bounds.min.y...bounds.max.y).contains(origin.y) else { continue }
            var stack: [Entity] = [entity]
            while let node = stack.popLast() {
                stack.append(contentsOf: node.children)
                guard let model = node as? ModelEntity, let component = model.model else { continue }
                let toBoard = model.transformMatrix(relativeTo: root)
                for instance in component.mesh.contents.instances {
                    guard let mesh = component.mesh.contents.models[instance.model] else { continue }
                    let inverse = (toBoard * instance.transform).inverse
                    let localOrigin = inverse * SIMD4(origin, 1), localDirection = inverse * SIMD4(direction, 0)
                    let o = SIMD3(localOrigin.x, localOrigin.y, localOrigin.z), d = SIMD3(localDirection.x, localDirection.y, localDirection.z)
                    for part in mesh.parts {
                        guard let indices = part.triangleIndices?.elements else { continue }
                        let positions = part.positions.elements
                        var nearest: Float?
                        var index = 0
                        while index + 2 < indices.count {
                            let (a, b, c) = (Int(indices[index]), Int(indices[index + 1]), Int(indices[index + 2]))
                            index += 3
                            guard a < positions.count, b < positions.count, c < positions.count,
                                  let t = Self.intersect(o, d, positions[a], positions[b], positions[c]),
                                  t < (nearest ?? best?.t ?? .infinity)
                            else { continue }
                            nearest = t
                        }
                        guard let nearest else { continue }
                        let material = component.materials.indices.contains(part.materialIndex) ? component.materials[part.materialIndex] : nil
                        best = (nearest, (material as? PhysicallyBasedMaterial)?.metallic.scale ?? 0)
                    }
                }
            }
        }
        return best.map { (origin + direction * $0.t, $0.metallic) }
    }

    /// Where a ray meets a triangle, either face, as a multiple of its
    /// direction (Möller–Trumbore).
    private static func intersect(_ origin: SIMD3<Float>, _ direction: SIMD3<Float>, _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) -> Float? {
        let edge1 = b - a, edge2 = c - a
        let p = simd_cross(direction, edge2)
        let determinant = simd_dot(edge1, p)
        guard abs(determinant) > 1e-12 else { return nil }
        let inverse = 1 / determinant
        let s = origin - a
        let u = simd_dot(s, p) * inverse
        guard u >= 0, u <= 1 else { return nil }
        let q = simd_cross(s, edge1)
        let v = simd_dot(direction, q) * inverse
        guard v >= 0, u + v <= 1 else { return nil }
        let t = simd_dot(edge2, q) * inverse
        return t > 0 ? t : nil
    }

    // MARK: - The probe

    private static let probeColors: [ProbeSpot.Lead: PlatformColor] = [
        .red: PlatformColor(srgbRed: 0.878, green: 0.141, blue: 0.247, alpha: 1),
        .black: PlatformColor(srgbRed: 0.122, green: 0.114, blue: 0.133, alpha: 1),
    ]

    @MainActor private static var probeModels: [ProbeSpot.Lead: Entity] = [:]

    /// A probe, tip at the origin, pointing down its +Z axis: a steel tip,
    /// a collar, a tapered nose, the finger guard, the grip and the lead.
    /// Millimeters, about life size.
    private static func probeModel(_ lead: ProbeSpot.Lead) -> Entity {
        if let cached = probeModels[lead] { return cached.clone(recursive: true) }
        let color = probeColors[lead]!
        func material(_ tint: PlatformColor, metallic: Float, roughness: Float, clearcoat: Float = 0) -> PhysicallyBasedMaterial {
            var material = PhysicallyBasedMaterial()
            material.baseColor = .init(tint: tint)
            material.metallic = .init(floatLiteral: metallic)
            material.roughness = .init(floatLiteral: roughness)
            if clearcoat > 0 {
                material.clearcoat = .init(floatLiteral: clearcoat)
                material.clearcoatRoughness = .init(floatLiteral: 0.3)
            }
            return material
        }
        let steel = material(PlatformColor(srgbRed: 0.85, green: 0.86, blue: 0.88, alpha: 1), metallic: 1, roughness: 0.22)
        let dark = material(PlatformColor(srgbRed: 0.49, green: 0.50, blue: 0.53, alpha: 1), metallic: 0.9, roughness: 0.35)
        let plastic = material(color, metallic: 0, roughness: 0.38, clearcoat: 0.6)
        let gripTint = lead == .red ? color.blended(withFraction: 0.28, of: .black) ?? color : color.blended(withFraction: 0.25, of: .white) ?? color
        let grip = material(gripTint, metallic: 0, roughness: 0.75)
        // Radius at the bottom, at the top, length; bottom up.
        let stack: [(Float, Float, Float, PhysicallyBasedMaterial)] = [
            (0.04, 0.32, 6.5, steel),
            (0.32, 0.32, 1.2, steel),
            (0.85, 0.85, 1.4, dark),
            (1.05, 2.3, 5, plastic),
            (3.6, 3.6, 1.6, plastic),
            (2.35, 2.5, 4, plastic),
            (2.55, 2.6, 26, grip),
            (2.6, 2.6, 18, plastic),
            (2.6, 1.6, 3, plastic),
            (1.4, 1.4, 5, plastic),
            (1.05, 1.05, 60, grip),
        ]
        let group = Entity()
        var z: Float = 0
        for (bottom, top, length, material) in stack {
            if let mesh = try? frustum(bottom: bottom, top: top, length: length) {
                let piece = ModelEntity(mesh: mesh, materials: [material])
                piece.position.z = z
                group.addChild(piece)
            }
            z += length
        }
        probeModels[lead] = group
        return group.clone(recursive: true)
    }

    /// A cone with its tip cut off, standing on the origin along +Z.
    private static func frustum(bottom: Float, top: Float, length: Float, sides: Int = 32) throws -> MeshResource {
        var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], indices: [UInt32] = []
        let slope = (bottom - top) / length
        for index in 0...sides {
            let angle = Float(index) / Float(sides) * 2 * .pi
            let (c, s) = (cos(angle), sin(angle))
            let normal = simd_normalize(SIMD3(c, s, slope))
            positions += [SIMD3(c * bottom, s * bottom, 0), SIMD3(c * top, s * top, length)]
            normals += [normal, normal]
        }
        for index in 0..<sides {
            let b0 = UInt32(index * 2), t0 = b0 + 1, b1 = b0 + 2, t1 = b0 + 3
            indices += [b0, b1, t1, b0, t1, t0]
        }
        // The two ends.
        for (z, radius, up) in [(Float(0), bottom, false), (length, top, true)] where radius > 0.001 {
            let center = UInt32(positions.count)
            positions.append(SIMD3(0, 0, z))
            normals.append(SIMD3(0, 0, up ? 1 : -1))
            for index in 0..<sides {
                let angle = Float(index) / Float(sides) * 2 * .pi
                positions.append(SIMD3(cos(angle) * radius, sin(angle) * radius, z))
                normals.append(SIMD3(0, 0, up ? 1 : -1))
            }
            for index in 0..<sides {
                let a = center + 1 + UInt32(index), b = center + 1 + UInt32((index + 1) % sides)
                indices += up ? [center, a, b] : [center, b, a]
            }
        }
        var descriptor = MeshDescriptor(name: "probe")
        descriptor.positions = MeshBuffer(positions)
        descriptor.normals = MeshBuffer(normals)
        descriptor.primitives = .triangles(indices)
        return try MeshResource.generate(from: [descriptor])
    }

    // MARK: - The lit pad

    /// The pad a probe touches, lit in the probe's color with a soft halo,
    /// and a ring around it so even the black one reads on a dark board.
    /// It shows through what stands over the pad (a part's body, or the
    /// probe), so the place is never lost.
    private static func padGlow(_ spot: ProbeSpot) -> Entity {
        let group = Entity()
        let center = SIMD2(Float(spot.point.x.millimeters), Float(spot.point.y.millimeters))
        let red = spot.lead == .red
        let outline = spot.pad.map { pad in
            pad.flattened(tolerance: .mm(0.02)).map { SIMD2(Float($0.x.millimeters), Float($0.y.millimeters)) }
        } ?? []
        let size = outline.isEmpty ? 1 : outline.map { simd_distance($0, center) }.max()! * 2

        // A soft halo: rings fading outward.
        let reach = max(size * 2.2, 2.4)
        let tint = red ? PlatformColor(srgbRed: 1, green: 0.16, blue: 0.30, alpha: 1) : .white
        for (fraction, alpha) in [(1.0, 0.16), (0.72, 0.2), (0.48, 0.28)] as [(Float, CGFloat)] {
            let radius = reach / 2 * fraction
            if let disc = try? flat(polygon: circle(center: center, radius: radius), z: 0) {
                group.addChild(ModelEntity(mesh: disc, materials: [overlay(tint.withAlphaComponent(alpha * (red ? 1 : 0.8)), throughEverything: true)]))
            }
        }
        // The pad itself, a little bigger, and a light ring round it.
        if outline.count >= 3 {
            let grown = outline.map { center + ($0 - center) * 1.08 }
            let fill = red ? PlatformColor(srgbRed: 1, green: 0.2, blue: 0.33, alpha: 0.9) : PlatformColor(srgbRed: 0.16, green: 0.15, blue: 0.19, alpha: 0.9)
            if let mesh = try? flat(polygon: grown, z: 0.01) {
                group.addChild(ModelEntity(mesh: mesh, materials: [overlay(fill)]))
            }
            let ringColor = red ? PlatformColor(srgbRed: 1, green: 0.82, blue: 0.85, alpha: 1) : .white
            if let mesh = try? ring(around: grown, center: center, width: 0.14, z: 0.02) {
                group.addChild(ModelEntity(mesh: mesh, materials: [overlay(ringColor)]))
            }
        }
        return group
    }

    /// Unlit and see-through; drawn over what's in front of it too when
    /// `throughEverything`.
    private static func overlay(_ color: PlatformColor, throughEverything: Bool = false) -> UnlitMaterial {
        var material = UnlitMaterial(color: color.withAlphaComponent(1))
        material.blending = .transparent(opacity: .init(floatLiteral: Float(color.cgColor.alpha)))
        material.readsDepth = !throughEverything
        material.writesDepth = false
        return material
    }

    private static func circle(center: SIMD2<Float>, radius: Float, sides: Int = 40) -> [SIMD2<Float>] {
        (0..<sides).map { index in
            let angle = Float(index) / Float(sides) * 2 * .pi
            return center + SIMD2(cos(angle), sin(angle)) * radius
        }
    }

    /// A convex polygon at height `z`, seen from above and below.
    private static func flat(polygon: [SIMD2<Float>], z: Float) throws -> MeshResource {
        let middle = polygon.reduce(SIMD2<Float>.zero, +) / Float(polygon.count)
        var positions = [SIMD3(middle.x, middle.y, z)] + polygon.map { SIMD3($0.x, $0.y, z) }
        positions += positions
        let count = UInt32(polygon.count + 1)
        var indices: [UInt32] = []
        for index in 0..<UInt32(polygon.count) {
            let a = 1 + index, b = 1 + (index + 1) % UInt32(polygon.count)
            indices += [0, a, b, count, count + b, count + a]
        }
        var descriptor = MeshDescriptor(name: "glow")
        descriptor.positions = MeshBuffer(positions)
        descriptor.primitives = .triangles(indices)
        return try MeshResource.generate(from: [descriptor])
    }

    /// A band `width` wide just outside a convex polygon, seen from above
    /// and below.
    private static func ring(around polygon: [SIMD2<Float>], center: SIMD2<Float>, width: Float, z: Float) throws -> MeshResource {
        var positions: [SIMD3<Float>] = []
        for point in polygon {
            let out = point + simd_normalize(point - center) * width
            positions += [SIMD3(point.x, point.y, z), SIMD3(out.x, out.y, z)]
        }
        let count = UInt32(polygon.count)
        var indices: [UInt32] = []
        for index in 0..<count {
            let i0 = index * 2, o0 = i0 + 1, i1 = ((index + 1) % count) * 2, o1 = i1 + 1
            indices += [i0, o0, o1, i0, o1, i1, i0, o1, o0, i0, i1, o1]
        }
        var descriptor = MeshDescriptor(name: "ring")
        descriptor.positions = MeshBuffer(positions)
        descriptor.primitives = .triangles(indices)
        return try MeshResource.generate(from: [descriptor])
    }
}
