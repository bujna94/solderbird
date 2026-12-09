import PCBCore
import SwiftUI

/// Mounting holes in 3D: a click or tap on one picks it, ringed, with a
/// pill above to remove it.
extension Board3DView {
    /// The hole under the pointer on the face the camera sees, with a
    /// little room round it so a fingertip finds a 3 mm hole.
    func hole(at location: CGPoint, in size: CGSize) -> MountingHole? {
        guard editor.tool == .select, let point = boardPoint(at: location, in: size) else { return nil }
        let slop = Length.mm(screenMillimeters(PointerSlop.hole, near: location, in: size) ?? 1.5)
        return editor.design.board.holes
            .map { ($0, $0.position.distance(to: point)) }
            .filter { $0.1 <= $0.0.diameter / 2 + slop }
            .min { $0.1 < $1.1 }?.0
    }

    /// How many millimeters on the board `points` on screen span at `location`.
    private func screenMillimeters(_ points: CGFloat, near location: CGPoint, in size: CGSize) -> Double? {
        guard let here = boardPoint(at: location, in: size),
              let there = boardPoint(at: CGPoint(x: location.x + points, y: location.y), in: size)
        else { return nil }
        return min(here.distance(to: there).millimeters, 5)
    }

    func selectHole(_ id: ID<MountingHole>, extending: Bool) {
        if extending {
            editor.selectedHoles.formSymmetricDifference([id])
        } else {
            editor.clearSelection()
            editor.selectedHoles = [id]
        }
    }

    /// The picked holes ringed, and the pill to remove them.
    @ViewBuilder
    func holeLayer(in size: CGSize) -> some View {
        let rings = selectedHoleRings(in: size)
        if !rings.isEmpty {
            ZStack {
                ForEach(rings.indices, id: \.self) { index in
                    let ring = Path { path in path.addLines(rings[index]); path.closeSubpath() }
                    ring.fill(Color(platform: Theme.Canvas.selection).opacity(0.25))
                    ring.stroke(Color(platform: Theme.Canvas.selection), lineWidth: 2.5)
                }
            }
            .allowsHitTesting(false)
            let points = rings.flatMap { $0 }
            if !isTurning, let left = points.map(\.x).min(), let right = points.map(\.x).max(),
               let top = points.map(\.y).min(), let bottom = points.map(\.y).max() {
                HolePill(count: rings.count) { editor.deleteSelection() }
                    .fixedSize()
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { holePillSize = $0 }
                    .position(pillCenter(above: ((left + right) / 2, top, bottom), in: size, pill: holePillSize))
                    .transition(.opacity)
            }
        }
    }

    private var isTurning: Bool {
        switch gesture {
        case .orbit?, .pan?: true
        default: false
        }
    }

    /// Each picked hole's edge, a little outside it, on screen.
    private func selectedHoleRings(in size: CGSize) -> [[CGPoint]] {
        guard let camera, !editor.selectedHoles.isEmpty else { return [] }
        let face = camera.isUnderneath ? 0 : editor.design.board.stackup.thickness.millimeters
        return editor.design.board.holes.filter { editor.selectedHoles.contains($0.id) }.compactMap { hole in
            let radius = (hole.diameter / 2 + .mm(0.6)).millimeters
            let points = (0..<48).compactMap { step -> CGPoint? in
                let angle = Double(step) / 48 * 2 * .pi
                let point = hole.position + Point.mm(radius * cos(angle), radius * sin(angle))
                return camera.project(OrbitCamera.world(point, height: face), in: size)
            }
            return points.count == 48 ? points : nil
        }
    }
}
