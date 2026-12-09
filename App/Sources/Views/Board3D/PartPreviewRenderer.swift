import SwiftUI
import Metal
import PCBCore
import PCBLibrary
import RealityKit

/// 3D pictures of single library parts, for the bubble shown when the
/// pointer rests on one: the part's model on a patch of board, lit like the
/// 3D view. The default view, from the front at an angle, is rendered once
/// per part; turning the part renders it again from where the user drags it.
@MainActor
final class PartPreviewRenderer {
    static let shared = PartPreviewRenderer()

    /// Pixels; shown at half size on Retina screens.
    static let size = CGSize(width: 520, height: 400)
    /// The default view, from the front-right and above.
    static let azimuth: Float = 0.55
    static let elevation: Float = 0.62

    private var images: [String: CGImage] = [:]
    private var scenes: [ObjectIdentifier: Board3DScene] = [:]
    private var renderer: RealityRenderer?
    private var lightingLoaded = false
    /// The part last drawn, kept so turning it doesn't rebuild its model.
    private var prepared: (id: String, root: Entity)?

    /// The part from the default angle.
    func image(for part: LibraryPart, library: PartLibrary) async -> CGImage? {
        if let image = images[part.id] { return image }
        guard let image = try? await render(part, library: library, azimuth: Self.azimuth, elevation: Self.elevation) else { return nil }
        images[part.id] = image
        return image
    }

    /// The part seen from another angle, as the user turns it.
    func image(for part: LibraryPart, library: PartLibrary, azimuth: Float, elevation: Float) async -> CGImage? {
        try? await render(part, library: library, azimuth: azimuth, elevation: elevation)
    }

    /// The part's model on its patch of board, in RealityKit's meters, Y up.
    private func model(for part: LibraryPart, library: PartLibrary) -> Entity {
        if let prepared, prepared.id == part.id { return prepared.root }
        // The 3D view's scene builds the model, so the bubble shows exactly
        // what lands on the board.
        let key = ObjectIdentifier(library)
        let scene = scenes[key] ?? Board3DScene(library: library)
        scenes[key] = scene
        let model = scene.makePartEntity(named: part.id, footprint: part.footprint)

        // Millimeters, Z up, turned into RealityKit's meters, Y up.
        let root = Entity()
        root.scale = SIMD3(repeating: 0.001)
        root.orientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
        root.addChild(model)

        // A patch of board under it, a little larger than the part.
        let bounds = model.visualBounds(relativeTo: root)
        let margin: Float = 2
        let patchWidth = max(bounds.extents.x, 4) + margin * 2
        let patchDepth = max(bounds.extents.y, 4) + margin * 2
        var mask = PhysicallyBasedMaterial()
        mask.baseColor = .init(tint: PlatformColor(srgbRed: 0.10, green: 0.36, blue: 0.20, alpha: 1))
        mask.roughness = .init(floatLiteral: 0.42)
        let patch = ModelEntity(
            mesh: .generateBox(width: patchWidth, height: patchDepth, depth: 1.6, cornerRadius: 0.15),
            materials: [mask]
        )
        patch.position = SIMD3(bounds.center.x, bounds.center.y, -0.8)
        root.addChild(patch)
        prepared = (part.id, root)
        return root
    }

    private func render(_ part: LibraryPart, library: PartLibrary, azimuth: Float, elevation: Float) async throws -> CGImage? {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        let renderer = try self.renderer ?? RealityRenderer()
        self.renderer = renderer
        if !lightingLoaded, let environment = try? await StudioEnvironment.make() {
            renderer.lighting.resource = environment
            renderer.lighting.intensityExponent = 0.4
            lightingLoaded = true
        }
        renderer.entities.removeAll()
        let root = model(for: part, library: library)
        renderer.entities.append(root)

        let light = DirectionalLight()
        light.light.intensity = 2_600
        light.look(at: .zero, from: [0.25, 0.6, 0.35], relativeTo: nil)
        renderer.entities.append(light)

        // Far enough that the whole part and its patch fit from any angle.
        let world = root.visualBounds(relativeTo: nil)
        let radius = max(simd_length(world.extents) / 2, 0.002)
        var orbit = OrbitCamera(target: world.center, azimuth: azimuth, elevation: elevation, distance: 1)
        orbit.distance = radius / sin(orbit.fieldOfView * .pi / 360) * 1.02
        let camera = PerspectiveCamera()
        camera.camera.fieldOfViewInDegrees = orbit.fieldOfView
        camera.camera.near = orbit.distance / 100
        camera.transform = orbit.transform
        renderer.entities.append(camera)
        renderer.activeCamera = camera

        let width = Int(Self.size.width), height = Int(Self.size.height)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        let output = try RealityRenderer.CameraOutput(.singleProjection(colorTexture: texture))
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            do {
                try renderer.updateAndRender(deltaTime: 1 / 60, cameraOutput: output, onComplete: { _ in continuation.resume() })
            } catch {
                continuation.resume(throwing: error)
            }
        }
        renderer.entities.removeAll()

        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(&pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }
}
