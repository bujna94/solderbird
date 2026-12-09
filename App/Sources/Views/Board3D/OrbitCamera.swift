import CoreGraphics
import PCBCore
import RealityKit
import simd

/// A camera circling a target point. The 3D view owns it rather than using
/// RealityKit's built-in orbit controls, because knowing exactly where the
/// camera is lets a pointer position be turned into a ray, and so parts can be
/// dragged across the board.
///
/// World coordinates are RealityKit's: meters, Y up.
struct OrbitCamera: Equatable {
    var target: SIMD3<Float>
    /// Angle around the vertical axis, radians.
    var azimuth: Float
    /// Angle above the board, radians; negative looks up at the underside.
    /// Unbounded: dragging keeps tumbling over the top and round underneath.
    var elevation: Float
    var distance: Float
    /// Vertical field of view, degrees.
    var fieldOfView: Float = 40

    /// Looking at the board from below.
    var isUnderneath: Bool { sin(elevation) < 0 }

    /// A view of a board `width` × `height` mm centered on `target`, from the
    /// front at a comfortable angle, filling most of a view with `aspect`
    /// (width over height).
    static func fitting(width: Double, height: Double, target: SIMD3<Float>, aspect: Double, elevation: Float = 0.85) -> OrbitCamera {
        var camera = OrbitCamera(target: target, azimuth: 0, elevation: elevation, distance: 1)
        let tanHalf = tan(camera.fieldOfView * .pi / 360)
        let halfWidth = Float(width) * 0.0005, halfDepth = Float(height) * 0.0005
        // Far enough for the width to fit across and the depth, foreshortened by the tilt, to fit vertically.
        let across = halfWidth / (tanHalf * Float(max(aspect, 0.2)))
        let down = (halfDepth * sin(camera.elevation)) / tanHalf + halfDepth * cos(camera.elevation)
        camera.distance = max(across, down) * 1.4
        return camera
    }

    /// The view of a new board: from the front right corner, low, so the
    /// board's edge and thickness show.
    static let sideAzimuth: Float = 0.62
    static let sideElevation: Float = 0.5

    /// A view of a board `width` × `height` mm centered on `target` from
    /// `azimuth` round and `elevation` up, just far enough that every
    /// corner is inside a view with `aspect`, with a little room round it.
    static func fitting(width: Double, height: Double, target: SIMD3<Float>, aspect: Double, azimuth: Float, elevation: Float) -> OrbitCamera {
        var camera = OrbitCamera(target: target, azimuth: azimuth, elevation: elevation, distance: 1)
        let (right, up, forward) = camera.basis
        let reach = tan(camera.fieldOfView * .pi / 360) / 1.15
        let halfWidth = Float(width) * 0.0005, halfDepth = Float(height) * 0.0005
        var distance: Float = 0.01
        for x in [-halfWidth, halfWidth] {
            for z in [-halfDepth, halfDepth] {
                // Each corner, as far from the middle as the view reaches at its depth.
                let corner = SIMD3<Float>(x, 0, z)
                let ahead = simd_dot(corner, forward)
                distance = max(
                    distance,
                    abs(simd_dot(corner, right)) / (reach * Float(max(aspect, 0.2))) - ahead,
                    abs(simd_dot(corner, up)) / reach - ahead
                )
            }
        }
        camera.distance = distance
        return camera
    }

    var position: SIMD3<Float> {
        let horizontal = cos(elevation) * distance
        return target + SIMD3(horizontal * sin(azimuth), sin(elevation) * distance, horizontal * cos(azimuth))
    }

    /// Right, up and forward unit vectors of the view. "Up" is the way the
    /// camera moves as elevation grows, so it turns smoothly over the poles
    /// instead of flipping there; short of them it's the usual world-up view.
    var basis: (right: SIMD3<Float>, up: SIMD3<Float>, forward: SIMD3<Float>) {
        let forward = simd_normalize(target - position)
        let up = SIMD3(-sin(elevation) * sin(azimuth), cos(elevation), -sin(elevation) * cos(azimuth))
        let right = simd_normalize(simd_cross(forward, up))
        return (right, up, forward)
    }

    /// The camera entity's transform: looking along `forward` (cameras look
    /// down their local −Z).
    var transform: Transform {
        let (right, up, forward) = basis
        let rotation = simd_quatf(simd_float3x3(columns: (right, up, -forward)))
        return Transform(scale: .one, rotation: rotation, translation: position)
    }

    /// The ray from the camera through `point` in a view of `size`, with the
    /// view's origin at its top-left corner.
    func ray(through point: CGPoint, in size: CGSize) -> (origin: SIMD3<Float>, direction: SIMD3<Float>) {
        let (right, up, forward) = basis
        let tanHalf = tan(fieldOfView * .pi / 360)
        let aspect = Float(size.width / max(size.height, 1))
        let x = (2 * Float(point.x / max(size.width, 1)) - 1) * tanHalf * aspect
        let y = (1 - 2 * Float(point.y / max(size.height, 1))) * tanHalf
        return (position, simd_normalize(right * x + up * y + forward))
    }

    /// Where a world point appears in a view of `size` (origin top-left), or
    /// nil when it's behind the camera.
    func project(_ world: SIMD3<Float>, in size: CGSize) -> CGPoint? {
        let (right, up, forward) = basis
        let relative = world - position
        let depth = simd_dot(relative, forward)
        guard depth > 0 else { return nil }
        let tanHalf = tan(fieldOfView * .pi / 360)
        let aspect = Float(size.width / max(size.height, 1))
        let x = simd_dot(relative, right) / depth / (tanHalf * aspect)
        let y = simd_dot(relative, up) / depth / tanHalf
        return CGPoint(x: CGFloat((x + 1) / 2) * size.width, y: CGFloat((1 - y) / 2) * size.height)
    }

    /// Where a ray meets the horizontal plane at height `planeY`.
    static func intersect(_ ray: (origin: SIMD3<Float>, direction: SIMD3<Float>), planeY: Float) -> SIMD3<Float>? {
        guard abs(ray.direction.y) > 1e-6 else { return nil }
        let t = (planeY - ray.origin.y) / ray.direction.y
        return t > 0 ? ray.origin + ray.direction * t : nil
    }

    mutating func orbit(by translation: CGSize, from start: OrbitCamera) {
        azimuth = start.azimuth - Float(translation.width) * 0.008
        elevation = start.elevation + Float(translation.height) * 0.008
    }

    /// Slides the target across the board so the scene follows the pointer.
    mutating func pan(by translation: CGSize, from start: OrbitCamera, in size: CGSize) {
        let (right, up, forward) = start.basis
        // The top of the screen, laid on the ground: away from the camera
        // from above, toward it from underneath. Edge on, straight ahead.
        let level = SIMD3(up.x, 0, up.z)
        let ahead = simd_length(level) > 1e-3 ? simd_normalize(level) : simd_normalize(SIMD3(forward.x, 0, forward.z))
        let scale = 2 * start.distance * tan(fieldOfView * .pi / 360) / Float(max(size.height, 1))
        // The camera sees the ground shortened up and down, so the ground
        // moves further to keep up with the pointer.
        let foreshortening = max(abs(sin(start.elevation)), 0.2)
        target = start.target - right * Float(translation.width) * scale + ahead * Float(translation.height) * scale / foreshortening
    }

    /// Part of the way, `t` from 0 to 1, to `other`: the shorter way round,
    /// zooming evenly in proportion.
    func interpolated(to other: OrbitCamera, by t: Float) -> OrbitCamera {
        let turn = remainder(other.azimuth - azimuth, 2 * .pi)
        let tilt = remainder(other.elevation - elevation, 2 * .pi)
        return OrbitCamera(
            target: simd_mix(target, other.target, SIMD3(repeating: t)),
            azimuth: azimuth + turn * t,
            elevation: elevation + tilt * t,
            distance: distance * pow(other.distance / distance, t),
            fieldOfView: fieldOfView + (other.fieldOfView - fieldOfView) * t
        )
    }

    mutating func zoom(by factor: Float) {
        distance = min(max(distance * factor, 0.01), 5)
    }
}

extension OrbitCamera {
    /// Board millimeters (Z up) to world meters (Y up), matching the 3D
    /// scene's root transform.
    static func world(_ point: Point, height: Double = 0) -> SIMD3<Float> {
        SIMD3(Float(point.x.millimeters) * 0.001, Float(height) * 0.001, -Float(point.y.millimeters) * 0.001)
    }

    static func board(_ world: SIMD3<Float>) -> Point {
        .mm(Double(world.x) * 1000, -Double(world.z) * 1000)
    }
}
