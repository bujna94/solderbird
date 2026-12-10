#if DEBUG
import AppKit
import Metal
import PCBCore
import PCBLibrary
import RealityKit

extension SnapshotRunner {
    /// Renders the 3D scene offscreen with `RealityRenderer`, so the 3D view
    /// can be checked without a window. `orbit` turns the camera around the
    /// board (radians).
    /// `side` frames it as the 3D view frames a new board, from the front
    /// corner; `size` is the picture's, in pixels.
    static func render3D(_ design: Design, library: PartLibrary, orbit: Double, elevation: Float? = nil, side: Bool = false, size pixels: CGSize = CGSize(width: 1600, height: 1000), markers showMarkers: Bool = true, to url: URL) async throws {
        let width = Int(pixels.width), height = Int(pixels.height)
        guard let device = MTLCreateSystemDefaultDevice() else { return }

        let scene = Board3DScene(library: library)
        scene.update(design: design, selection: [], problems: Set(design.placementIssues().flatMap(\.parts)))
        await scene.textureTask?.value

        let renderer = try RealityRenderer()
        renderer.entities.append(scene.root)
        if let environment = try? await StudioEnvironment.make() {
            renderer.lighting.resource = environment
            renderer.lighting.intensityExponent = 0.4
        }

        let key = DirectionalLight()
        key.light.intensity = 2_600
        key.look(at: .zero, from: [0.25, 0.6, 0.35], relativeTo: nil)
        renderer.entities.append(key)

        // The same camera the 3D view starts with, turned by `orbit`.
        var orbitCamera = Board3DView.fittingCamera(for: design, in: CGSize(width: width, height: height), side: side)
        if !side {
            orbitCamera.azimuth = Float(orbit)
            if let elevation { orbitCamera.elevation = elevation }
        }
        let camera = PerspectiveCamera()
        camera.camera.fieldOfViewInDegrees = orbitCamera.fieldOfView
        camera.transform = orbitCamera.transform
        renderer.entities.append(camera)
        renderer.activeCamera = camera
        let size = CGSize(width: width, height: height)
        let markers = checkPicking(design, scene: scene, camera: orbitCamera, size: size)

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { return }

        let output = try RealityRenderer.CameraOutput(.singleProjection(colorTexture: texture))
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            do {
                try renderer.updateAndRender(deltaTime: 1 / 60, cameraOutput: output, onComplete: { _ in
                    continuation.resume()
                })
            } catch {
                continuation.resume(throwing: error)
            }
        }

        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(&pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(
                  width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
              )
        else { return }
        // Mark where the pointer math says each part is, so a glance at the
        // image shows whether it agrees with what RealityKit drew.
        let bitmap = NSBitmapImageRep(cgImage: image)
        if let context = NSGraphicsContext(bitmapImageRep: bitmap) {
            context.cgContext.setStrokeColor(NSColor.systemRed.cgColor)
            context.cgContext.setLineWidth(3)
            for point in showMarkers ? markers : [] {
                let y = CGFloat(height) - point.y
                context.cgContext.strokeLineSegments(between: [
                    CGPoint(x: point.x - 10, y: y), CGPoint(x: point.x + 10, y: y),
                    CGPoint(x: point.x, y: y - 10), CGPoint(x: point.x, y: y + 10),
                ])
            }
            context.flushGraphics()
        }
        try bitmap.representation(using: .png, properties: [:])?.write(to: url)
        print("snapshot: \(url.path)")
    }

    /// Checks the 3D view's pointer math: a ray through where a part appears
    /// must pick that part, and the board point under a part's origin must be
    /// its position. Returns where each part's origin appears.
    @MainActor
    private static func checkPicking(_ design: Design, scene: Board3DScene, camera: OrbitCamera, size: CGSize) -> [CGPoint] {
        let height = design.board.stackup.thickness.millimeters
        var markers: [CGPoint] = [], picked = 0, worst = 0.0
        for part in design.parts where part.placement.side == .top {
            let origin = OrbitCamera.world(part.placement.position, height: height)
            guard let point = camera.project(origin, in: size) else { continue }
            markers.append(point)
            let ray = camera.ray(through: point, in: size)
            if scene.part(hitBy: ray) != nil { picked += 1 }
            if let hit = OrbitCamera.intersect(ray, planeY: Float(height) * 0.001) {
                let error = OrbitCamera.board(hit).distance(to: part.placement.position).millimeters
                worst = max(worst, error)
            }
        }
        let ok = picked == markers.count && worst < 0.05
        print("snapshot: 3D picking \(picked)/\(markers.count) parts, board point error \(String(format: "%.3f", worst)) mm — \(ok ? "OK" : "FAILED")")
        return markers
    }
}
#endif
