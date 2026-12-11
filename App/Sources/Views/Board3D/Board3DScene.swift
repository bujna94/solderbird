import SwiftUI
import Metal
import PCBCore
import PCBLibrary
import RealityKit

/// Builds and updates the RealityKit scene for a design.
///
/// Everything under `root` is in board coordinates: millimeters, Z up out of
/// the top surface. The root scales to meters and turns Z-up into RealityKit's
/// Y-up, so board +Y points away from the viewer.
@MainActor
final class Board3DScene {
    let root = Entity()
    private let boardEntity = Entity()
    private let partsEntity = Entity()
    private(set) var partEntities: [ID<Part>: ModelEntity] = [:]
    private var meshCache: [String: (MeshResource, [any RealityKit.Material])] = [:]
    private var builtBoard: Board?
    private var builtParts: [ID<Part>: (Part, Footprint)] = [:]
    private var builtSelection: Set<ID<Part>> = []
    private var builtProblems: Set<ID<Part>> = []
    /// The parts to show as they are while every other one fades to
    /// see-through (the bring-up check's spotlight); nil shows them all.
    var spotlight: Set<ID<Part>>?
    private var builtSpotlight: Set<ID<Part>>?
    /// The bring-up check's probes and the pads they light.
    let probesEntity = Entity()
    private let library: PartLibrary
    /// The board's model, whose top and bottom faces carry the texture.
    private var boardModel: ModelEntity?
    /// The rectangle, in board coordinates, the board model's faces map
    /// their texture onto.
    private var boardTextureFrame: Rect?
    /// The faces' textured materials as last applied, and the rectangle the
    /// pictures span: a board being resized, or just resized, shows them
    /// where the copper was until its new pictures are ready.
    private var faces: (top: PhysicallyBasedMaterial, bottom: PhysicallyBasedMaterial, frame: Rect)?
    /// What the board texture was drawn from.
    private var texturedFrom: TextureInputs?
    /// The materials of the meshes tinted for a problem, to put back.
    private var glowing: [ID<Part>: [(entity: ModelEntity, materials: [any RealityKit.Material])]] = [:]
    /// A part from the library being dragged over the board.
    private var ghost: (id: String, entity: ModelEntity)?
    /// Applying the latest texture, for callers that render right away.
    private(set) var textureTask: Task<Void, Never>?

    private struct TextureInputs: Equatable {
        var board: Board
        var tracks: [Track]
        var vias: [Via]
        var zones: [Zone]
        var parts: [Part]
        var texts: [BoardText]
        var dead: DeadCopper
    }

    init(library: PartLibrary) {
        self.library = library
        root.name = "board-root"
        root.scale = SIMD3(repeating: 0.001)
        root.orientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
        root.addChild(boardEntity)
        root.addChild(partsEntity)
        root.addChild(probesEntity)
    }

    /// Brings the scene in line with `design`, rebuilding only what changed.
    /// Selected parts are boxed in the accent color, parts with problems
    /// (overlapping, off the board) glow red. `dead` is the copper a moved
    /// part left leading nowhere, drawn red and dashed.
    func update(design: Design, selection: Set<ID<Part>>, problems: Set<ID<Part>> = [], dead: DeadCopper = DeadCopper()) {
        var rebuilt = false
        if builtBoard != design.board {
            // Until the new pictures are ready the faces keep the old ones,
            // moved with everything on the board (as resizing from the
            // lower-left corner moves it), rather than going blank.
            if let faces, let texturedFrom, let shift = Self.contentShift(from: texturedFrom, to: design) {
                let frame = Rect(faces.frame.min + shift, faces.frame.max + shift)
                rebuildBoard(design.board, textureFrame: frame, faces: (faces.top, faces.bottom))
                self.faces?.frame = frame
            } else {
                rebuildBoard(design.board, textureFrame: design.board.bounds, faces: nil)
                faces = nil
            }
            texturedFrom = nil
            builtBoard = design.board
            for (id, entity) in partEntities {
                if let built = builtParts[id] {
                    entity.transform = transform(for: built.0.placement, thickness: design.board.stackup.thickness)
                }
            }
        }

        let current = Set(design.parts.map(\.id))
        for (id, entity) in partEntities where !current.contains(id) {
            entity.removeFromParent()
            partEntities[id] = nil
            builtParts[id] = nil
            glowing[id] = nil
        }

        for part in design.parts {
            guard let footprint = design.footprint(of: part) else { continue }
            if let built = builtParts[part.id], built.1 == footprint {
                if built.0.placement != part.placement, let entity = partEntities[part.id] {
                    entity.transform = transform(for: part.placement, thickness: design.board.stackup.thickness)
                }
            } else {
                partEntities[part.id]?.removeFromParent()
                glowing[part.id] = nil
                let entity = makePartEntity(named: part.reference, footprint: footprint)
                entity.transform = transform(for: part.placement, thickness: design.board.stackup.thickness)
                partsEntity.addChild(entity)
                partEntities[part.id] = entity
                rebuilt = true
            }
            builtParts[part.id] = (part, footprint)
        }

        if rebuilt || selection != builtSelection || problems != builtProblems {
            for (id, entity) in partEntities {
                setHighlight(id, entity, selection.contains(id) ? .selected : problems.contains(id) ? .problem : nil)
            }
            builtSelection = selection
            builtProblems = problems
        }
        if rebuilt || spotlight != builtSpotlight {
            for (id, entity) in partEntities {
                if let spotlight, !spotlight.contains(id) {
                    entity.components.set(OpacityComponent(opacity: 0.16))
                } else {
                    entity.components.remove(OpacityComponent.self)
                }
            }
            builtSpotlight = spotlight
        }
        updateTexture(design, dead: dead)
    }

    private static func contentShift(from old: TextureInputs, to design: Design) -> Point? {
        contentShift(parts: old.parts, vias: old.vias, tracks: old.tracks, to: design)
    }

    /// How far everything on the board moved together since it was `parts`,
    /// `vias` and `tracks`, as resizing from the lower-left corner (or
    /// undoing that) moves it: zero when nothing moved or there's nothing,
    /// nil when things moved differently or came and went.
    static func contentShift(parts: [Part], vias: [Via], tracks: [Track], to design: Design) -> Point? {
        func shifts<T: Identifiable>(_ before: [T], _ after: [T], _ position: (T) -> Point) -> [Point]? {
            guard before.count == after.count else { return nil }
            let old = Dictionary(before.map { ($0.id, position($0)) }, uniquingKeysWith: { first, _ in first })
            let moves = after.compactMap { item in old[item.id].map { position(item) - $0 } }
            return moves.count == after.count ? moves : nil
        }
        guard let parts = shifts(parts, design.parts, \.placement.position),
              let vias = shifts(vias, design.vias, \.position),
              let tracks = shifts(tracks, design.tracks, \.start)
        else { return nil }
        let all = Set(parts + vias + tracks)
        if all.isEmpty { return .zero }
        return all.count == 1 ? all.first : nil
    }

    /// Paints copper, pads and silkscreen onto the board's faces when they
    /// changed. The picture is drawn here and handed to RealityKit when it's
    /// ready; a newer one replaces it if the board changed meanwhile.
    private func updateTexture(_ design: Design, dead: DeadCopper) {
        let inputs = TextureInputs(board: design.board, tracks: design.tracks, vias: design.vias, zones: design.zones, parts: design.parts, texts: design.texts, dead: dead)
        guard inputs != texturedFrom, let model = boardModel else { return }
        texturedFrom = inputs
        guard let pictures = BoardTexture.render(design, fills: ZoneFiller.fill(design), dead: dead) else { return }
        let board = design.board
        textureTask = Task { @MainActor [weak self] in
            guard let top = try? await TextureResource(image: pictures.top, withName: nil, options: .init(semantic: .color)),
                  let bottom = try? await TextureResource(image: pictures.bottom, withName: nil, options: .init(semantic: .color)),
                  let self, self.texturedFrom == inputs, self.boardModel === model,
                  var materials = model.model?.materials, materials.count >= 2
            else { return }
            let matte = board.solderMask.isMatte
            let top3D = Self.boardFace(top, matte: matte), bottom3D = Self.boardFace(bottom, matte: matte)
            // The faces showed the old pictures where the copper was; now
            // they map the new ones onto the board as it is.
            if self.boardTextureFrame != board.bounds,
               let (resource, _) = try? Self.resource(for: BoardMeshProvider.mesh(for: board), textureCoordinates: Self.coordinates(spanning: board.bounds)) {
                model.model?.mesh = resource
                self.boardTextureFrame = board.bounds
            }
            materials[0] = top3D
            materials[1] = bottom3D
            model.model?.materials = materials
            self.faces = (top3D, bottom3D, board.bounds)
        }
    }

    private static func boardFace(_ texture: TextureResource, matte: Bool) -> PhysicallyBasedMaterial {
        var material = PhysicallyBasedMaterial()
        // Clamped, so a board being resized beyond its pictures shows the
        // bare mask at their edge there rather than the far side repeated.
        let sampler = MTLSamplerDescriptor()
        sampler.sAddressMode = .clampToEdge
        sampler.tAddressMode = .clampToEdge
        sampler.minFilter = .linear
        sampler.magFilter = .linear
        sampler.mipFilter = .linear
        sampler.maxAnisotropy = 8
        material.baseColor = .init(texture: .init(texture, sampler: .init(sampler)))
        material.roughness = .init(floatLiteral: matte ? 0.75 : 0.42)
        material.metallic = .init(floatLiteral: 0)
        return material
    }

    /// The nearest part whose bounds a world-space ray passes through.
    func part(hitBy ray: (origin: SIMD3<Float>, direction: SIMD3<Float>), excluding excluded: Set<ID<Part>> = []) -> ID<Part>? {
        var best: (id: ID<Part>, distance: Float)?
        for (id, entity) in partEntities where !excluded.contains(id) {
            let bounds = entity.visualBounds(relativeTo: nil)
            guard !bounds.isEmpty, let distance = Self.intersect(ray, bounds.min, bounds.max) else { continue }
            if best == nil || distance < best!.distance { best = (id, distance) }
        }
        return best?.id
    }

    /// Slab test: where a ray enters an axis-aligned box, if it does.
    private static func intersect(_ ray: (origin: SIMD3<Float>, direction: SIMD3<Float>), _ low: SIMD3<Float>, _ high: SIMD3<Float>) -> Float? {
        var near: Float = 0, far = Float.greatestFiniteMagnitude
        for axis in 0..<3 {
            let origin = ray.origin[axis], direction = ray.direction[axis]
            if abs(direction) < 1e-9 {
                if origin < low[axis] || origin > high[axis] { return nil }
                continue
            }
            var t1 = (low[axis] - origin) / direction, t2 = (high[axis] - origin) / direction
            if t1 > t2 { swap(&t1, &t2) }
            near = max(near, t1)
            far = min(far, t2)
            if near > far { return nil }
        }
        return near
    }

    /// Shows a part at `placement` while it's being dragged, before the edit.
    func preview(_ id: ID<Part>, at placement: Placement, thickness: Length) {
        partEntities[id]?.transform = transform(for: placement, thickness: thickness)
    }

    /// Shows a library part being dragged in, see-through, at `placement`;
    /// nil takes it away.
    func showGhost(of part: LibraryPart?, at placement: Placement?, thickness: Length) {
        guard let part, let placement else {
            ghost?.entity.removeFromParent()
            ghost = nil
            return
        }
        if ghost?.id != part.id {
            ghost?.entity.removeFromParent()
            let entity = makePartEntity(named: part.id, footprint: part.footprint)
            entity.components.remove(CollisionComponent.self)
            entity.components.remove(InputTargetComponent.self)
            entity.components.set(OpacityComponent(opacity: 0.55))
            partsEntity.addChild(entity)
            ghost = (part.id, entity)
        }
        ghost?.entity.transform = transform(for: placement, thickness: thickness)
    }

    /// The part an entity belongs to, if any.
    func partID(for entity: Entity) -> ID<Part>? {
        var current: Entity? = entity
        while let node = current {
            if let id = partEntities.first(where: { $0.value === node })?.key { return id }
            current = node.parent
        }
        return nil
    }

    // MARK: - Board

    /// Shows `board` in place of the design's while a corner is dragged:
    /// the faces keep the copper where it is, with bare mask beyond it. Nil
    /// goes back to the design's board.
    func previewBoard(_ board: Board?) {
        guard let built = builtBoard else { return }
        let shown = board ?? built
        rebuildBoard(shown, textureFrame: faces?.frame ?? built.bounds, faces: faces.map { ($0.top, $0.bottom) })
        // A picture on its way was for the model just replaced.
        if faces == nil { texturedFrom = nil }
    }

    /// Builds the board's model, its faces mapping a picture of
    /// `textureFrame` (board coordinates), with `faces` on them when there
    /// are pictures yet.
    private func rebuildBoard(_ board: Board, textureFrame: Rect, faces: (top: PhysicallyBasedMaterial, bottom: PhysicallyBasedMaterial)?) {
        boardEntity.children.removeAll()
        boardModel = nil
        boardTextureFrame = nil
        let mesh = BoardMeshProvider.mesh(for: board)
        guard let (resource, built) = try? Self.resource(for: mesh, textureCoordinates: Self.coordinates(spanning: textureFrame)) else { return }
        var materials = built
        if let faces, materials.count >= 2 {
            materials[0] = faces.top
            materials[1] = faces.bottom
        }
        let entity = ModelEntity(mesh: resource, materials: materials)
        entity.name = "board"
        boardEntity.addChild(entity)
        boardModel = entity
        boardTextureFrame = textureFrame
    }

    /// Texture coordinates for a picture spanning `frame`.
    private static func coordinates(spanning frame: Rect) -> (SIMD3<Float>) -> SIMD2<Float> {
        let origin = SIMD2(Float(frame.min.x.millimeters), Float(frame.min.y.millimeters))
        let size = SIMD2(Float(max(frame.width.millimeters, 1e-3)), Float(max(frame.height.millimeters, 1e-3)))
        return { position in (SIMD2(position.x, position.y) - origin) / size }
    }

    // MARK: - Parts

    /// A part's 3D model with its pads, in footprint millimeters (Z up).
    func makePartEntity(named name: String, footprint: Footprint) -> ModelEntity {
        let container = ModelEntity()
        container.name = name

        if let model = footprint.model, let (resource, materials) = cachedModel(named: model.name) {
            let body = ModelEntity(mesh: resource, materials: materials)
            body.position = SIMD3(Float(model.offset[safe: 0] ?? 0), Float(model.offset[safe: 1] ?? 0), Float(model.offset[safe: 2] ?? 0))
            body.scale = SIMD3(Float(model.scale[safe: 0] ?? 1), Float(model.scale[safe: 1] ?? 1), Float(model.scale[safe: 2] ?? 1))
            // KiCad's model matrix is T(offset) · Rz(−z) · Ry(−y) · Rx(−x) · S(scale):
            // its rotation angles are clockwise-positive.
            let rotation = model.rotation.map { -Float($0) * .pi / 180 }
            body.orientation = simd_quatf(angle: rotation[safe: 2] ?? 0, axis: [0, 0, 1])
                * simd_quatf(angle: rotation[safe: 1] ?? 0, axis: [0, 1, 0])
                * simd_quatf(angle: rotation[safe: 0] ?? 0, axis: [1, 0, 0])
            container.addChild(body)
        } else if !Self.isBareCopper(footprint) {
            container.addChild(placeholderBody(for: footprint))
        }
        addPads(of: footprint, to: container)

        // Collision for clicking, from the visual bounds.
        let bounds = container.visualBounds(relativeTo: container)
        if !bounds.isEmpty {
            container.components.set(CollisionComponent(shapes: [ShapeResource.generateBox(size: bounds.extents).offsetBy(translation: bounds.center)]))
            container.components.set(InputTargetComponent())
        }
        return container
    }

    /// Footprints that are only copper, with nothing on top: wire pads,
    /// test points, mounting holes. They get no stand-in block.
    private static func isBareCopper(_ footprint: Footprint) -> Bool {
        footprint.height == .zero && ["TestPoint:", "Connector_Wire:", "MountingHole:"].contains { footprint.id.hasPrefix($0) }
    }

    /// A rounded block the size of the courtyard, for parts without a 3D model.
    private func placeholderBody(for footprint: Footprint) -> ModelEntity {
        let bounds = footprint.outline.bounds
        let height = Float(max(footprint.height.millimeters, 1))
        let width = Float(bounds.width.millimeters) * 0.9
        let depth = Float(bounds.height.millimeters) * 0.9
        let mesh = MeshResource.generateBox(width: width, height: depth, depth: height, cornerRadius: min(width, depth, height) * 0.08)
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: PlatformColor(white: 0.16, alpha: 1))
        material.roughness = .init(floatLiteral: 0.55)
        let entity = ModelEntity(mesh: mesh, materials: [material])
        let center = bounds.center
        entity.position = SIMD3(Float(center.x.millimeters), Float(center.y.millimeters), height / 2)
        return entity
    }

    /// Exposed copper pads as thin gold slabs on the board surface.
    private func addPads(of footprint: Footprint, to container: ModelEntity) {
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: Theme.Board.copper)
        material.metallic = .init(floatLiteral: 1)
        material.roughness = .init(floatLiteral: 0.3)
        for pad in footprint.pads where pad.kind.hasCopper {
            // Custom and trapezoid pads: their exact outline, extruded.
            if let mesh = pad.polygonSlab(thickness: .mm(0.035), material: .init(red: 0, green: 0, blue: 0)),
               let (resource, _) = try? Self.resource(for: mesh) {
                let slab = ModelEntity(mesh: resource, materials: [material])
                slab.position = SIMD3(Float(pad.position.x.millimeters), Float(pad.position.y.millimeters), 0)
                slab.orientation = simd_quatf(angle: Float(pad.rotation.radians), axis: [0, 0, 1])
                container.addChild(slab)
                continue
            }
            let width = Float(pad.size.width.millimeters)
            let depth = Float(pad.size.height.millimeters)
            let radius: Float = switch pad.shape {
            case .circle, .oval: min(width, depth) / 2
            case .roundedRectangle(let ratio): min(width, depth) * Float(ratio)
            case .rectangle, .polygon: 0
            }
            let slab = ModelEntity(mesh: .generateBox(width: width, height: depth, depth: 0.035, cornerRadius: radius), materials: [material])
            slab.position = SIMD3(Float(pad.position.x.millimeters), Float(pad.position.y.millimeters), 0.0175)
            slab.orientation = simd_quatf(angle: Float(pad.rotation.radians), axis: [0, 0, 1])
            container.addChild(slab)
        }
    }

    private func cachedModel(named name: String) -> (MeshResource, [any RealityKit.Material])? {
        if let cached = meshCache[name] { return cached }
        guard let mesh = library.mesh(named: name), let model = try? Self.resource(for: mesh) else { return nil }
        meshCache[name] = model
        return model
    }

    /// Maps a placement to a transform within the board root. Bottom-side
    /// parts are turned over (mirroring X, as the 2D view does) and hang from
    /// the underside.
    private func transform(for placement: Placement, thickness: Length) -> Transform {
        var transform = Transform()
        let z = placement.side == .top ? Float(thickness.millimeters) : 0
        transform.translation = SIMD3(Float(placement.position.x.millimeters), Float(placement.position.y.millimeters), z)
        let spin = simd_quatf(angle: Float(placement.rotation.radians), axis: [0, 0, 1])
        transform.rotation = placement.side == .top ? spin : spin * simd_quatf(angle: .pi, axis: [0, 1, 0])
        return transform
    }

    private enum Highlight { case selected, problem }

    private static let outlineName = "selection-outline"

    /// A selected part sits in a see-through box of the accent color; a
    /// part with a problem glows red, as it's tinted on the board view.
    private func setHighlight(_ id: ID<Part>, _ entity: ModelEntity, _ highlight: Highlight?) {
        entity.children.first { $0.name == Self.outlineName }?.removeFromParent()
        setGlow(id, entity, highlight == .problem)
        guard highlight == .selected else { return }
        let bounds = entity.visualBounds(relativeTo: entity)
        guard !bounds.isEmpty else { return }
        let opacity: Float = 0.25
        var material = UnlitMaterial(color: PlatformColor.platformAccent.withAlphaComponent(CGFloat(opacity)))
        material.blending = .transparent(opacity: .init(floatLiteral: opacity))
        let box = ModelEntity(mesh: .generateBox(size: bounds.extents + SIMD3(repeating: 0.4), cornerRadius: 0.3), materials: [material])
        box.name = Self.outlineName
        box.position = bounds.center
        entity.addChild(box)
    }

    private func setGlow(_ id: ID<Part>, _ entity: ModelEntity, _ on: Bool) {
        guard on != (glowing[id] != nil) else { return }
        guard on else {
            for (model, materials) in glowing[id] ?? [] { model.model?.materials = materials }
            glowing[id] = nil
            return
        }
        var originals: [(entity: ModelEntity, materials: [any RealityKit.Material])] = []
        var stack: [Entity] = [entity]
        while let node = stack.popLast() {
            stack.append(contentsOf: node.children.filter { $0.name != Self.outlineName })
            guard let model = node as? ModelEntity, let materials = model.model?.materials else { continue }
            originals.append((model, materials))
            model.model?.materials = materials.map(Self.glowing)
        }
        glowing[id] = originals
    }

    private static let glowRed = PlatformColor(srgbRed: 0.88, green: 0.11, blue: 0.28, alpha: 1)

    /// A material lit from within in red, its own color reddened too.
    private static func glowing(_ material: any RealityKit.Material) -> any RealityKit.Material {
        guard var material = material as? PhysicallyBasedMaterial else { return material }
        material.emissiveColor = .init(color: glowRed)
        material.emissiveIntensity = 0.6
        let tint = material.baseColor.tint
        material.baseColor.tint = tint.blended(withFraction: 0.45, of: glowRed) ?? tint
        return material
    }

    // MARK: - Mesh conversion

    /// `textureCoordinates`, when given, maps the faces' positions (not the
    /// edge walls) to texture coordinates.
    static func resource(for mesh: MeshAsset, textureCoordinates: ((SIMD3<Float>) -> SIMD2<Float>)? = nil) throws -> (MeshResource, [any RealityKit.Material]) {
        var descriptors: [MeshDescriptor] = []
        var materials: [any RealityKit.Material] = []
        for submesh in mesh.submeshes where !submesh.indices.isEmpty {
            var descriptor = MeshDescriptor(name: submesh.name)
            descriptor.positions = MeshBuffer(submesh.positions)
            descriptor.normals = MeshBuffer(submesh.normals)
            if let textureCoordinates, submesh.name.hasPrefix("soldermask") {
                descriptor.textureCoordinates = MeshBuffer(submesh.positions.map(textureCoordinates))
            }
            descriptor.primitives = .triangles(submesh.indices)
            descriptor.materials = .allFaces(UInt32(materials.count))
            descriptors.append(descriptor)

            var material = PhysicallyBasedMaterial()
            let color = submesh.material
            material.baseColor = .init(tint: PlatformColor(srgbRed: CGFloat(color.red), green: CGFloat(color.green), blue: CGFloat(color.blue), alpha: CGFloat(color.alpha)))
            material.metallic = .init(floatLiteral: color.metallic)
            material.roughness = .init(floatLiteral: color.roughness)
            if color.alpha < 1 {
                material.blending = .transparent(opacity: .init(floatLiteral: color.alpha))
            }
            materials.append(material)
        }
        return (try MeshResource.generate(from: descriptors), materials)
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
