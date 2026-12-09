import PCBCore
import RealityKit
import SwiftUI

/// What a bring-up step shows on the board: the parts it's about (every
/// other one fades), the probes on their pads, and where to look from.
struct BringUpTarget: Equatable {
    var spotlight: Set<ID<Part>>?
    var probes: [ProbeSpot] = []
    /// Framed by the camera, in board coordinates.
    var points: [Point] = []
    var side = BoardSide.top
    /// Changes when the step does, to fly there again.
    var key = ""
}

/// The board in 3D for the bring-up check: looked at, not edited. Drag to
/// turn it (over the top or under the board), ⇧-drag to pan, scroll or
/// pinch to zoom, double-click to go back to the step's view.
struct BringUpBoardView: View {
    let editor: EditorModel
    let target: BringUpTarget
    /// Incremented to fly back to the step's view.
    let recenter: Int
    /// Incremented to turn the board over.
    let turnOver: Int
    /// The side of the board the camera sees, as the user turns it.
    @Binding var seen: BoardSide

    @State private var scene: Board3DScene?
    @State private var cameraEntity: PerspectiveCamera?
    @State private var camera: OrbitCamera?
    @State private var gesture: Gesture?
    @State private var flight: Task<Void, Never>?
    @State private var size = CGSize.zero

    private enum Gesture {
        case orbit(from: OrbitCamera)
        case pan(from: OrbitCamera)
    }

    var body: some View {
        GeometryReader { proxy in
            RealityView { content in
                let scene = Board3DScene(library: editor.library)
                content.add(scene.root)
                Board3DView.addLighting(to: content)
                let cameraEntity = PerspectiveCamera()
                cameraEntity.camera.fieldOfViewInDegrees = OrbitCamera.fitting(width: 1, height: 1, target: .zero, aspect: 1).fieldOfView
                content.add(cameraEntity)
                show(target, in: scene)
                let camera = view(of: target, in: proxy.size) ?? Board3DView.fittingCamera(for: editor.design, in: proxy.size)
                cameraEntity.transform = camera.transform
                self.cameraEntity = cameraEntity
                self.camera = camera
                self.scene = scene
                if let environment = try? await StudioEnvironment.make() {
                    scene.root.components.set(ImageBasedLightComponent(source: .single(environment), intensityExponent: 0.4))
                    scene.root.components.set(ImageBasedLightReceiverComponent(imageBasedLight: scene.root))
                    Board3DView.applyLightReceivers(in: scene.root)
                }
            } update: { _ in
                if let scene {
                    scene.update(design: editor.design, selection: [])
                    Board3DView.applyLightReceivers(in: scene.root)
                }
            }
            .overlay {
                PointerInput(events: pointerEvents(in: proxy.size))
            }
            .onAppear { size = proxy.size }
            .onChange(of: proxy.size) { size = proxy.size }
        }
        .onChange(of: target) { _, target in
            guard let scene else { return }
            show(target, in: scene)
            fly(to: view(of: target, in: size) ?? Board3DView.fittingCamera(for: editor.design, in: size, underneath: camera?.isUnderneath ?? false))
        }
        .onChange(of: recenter) {
            fly(to: view(of: target, in: size) ?? Board3DView.fittingCamera(for: editor.design, in: size))
        }
        .onChange(of: turnOver) {
            guard let camera else { return }
            var turned = Board3DView.fittingCamera(for: editor.design, in: size, underneath: !camera.isUnderneath)
            turned.azimuth = camera.azimuth
            fly(to: turned)
        }
        .onChange(of: camera) { _, camera in
            guard let camera else { return }
            cameraEntity?.transform = camera.transform
            let side: BoardSide = camera.isUnderneath ? .bottom : .top
            if seen != side { seen = side }
        }
        .background(
            LinearGradient(
                colors: [Color(platform: Theme.Canvas.background).opacity(0.85), Color(platform: Theme.Canvas.background)],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .accessibilityLabel("3D view of the board, showing where to measure")
    }

    private func show(_ target: BringUpTarget, in scene: Board3DScene) {
        scene.spotlight = target.spotlight
        scene.update(design: editor.design, selection: [])
        scene.showProbes(target.probes, thickness: editor.design.board.stackup.thickness)
    }

    /// The step's view: its probes or parts framed, from the side they're on.
    private func view(of target: BringUpTarget, in size: CGSize) -> OrbitCamera? {
        Board3DView.focusingCamera(on: target.points, side: target.side, design: editor.design, in: size)
    }

    private func fly(to destination: OrbitCamera) {
        flight?.cancel()
        guard let start = camera else {
            camera = destination
            return
        }
        flight = Task {
            let began = ContinuousClock.now
            while !Task.isCancelled {
                let t = min((ContinuousClock.now - began) / .milliseconds(700), 1)
                camera = start.interpolated(to: destination, by: Float(1 - pow(1 - t, 3)))
                if t >= 1 { break }
                try? await Task.sleep(for: .milliseconds(8))
            }
        }
    }

    private func pointerEvents(in size: CGSize) -> PointerInput.Events {
        PointerInput.Events(
            down: { _, modifiers, clickCount in
                flight?.cancel()
                guard let camera else { return }
                if clickCount == 2, let step = view(of: target, in: size) {
                    fly(to: step)
                    gesture = nil
                    return
                }
                gesture = modifiers.contains(.shift) ? .pan(from: camera) : .orbit(from: camera)
            },
            drag: { _, translation, _ in
                switch gesture {
                case .orbit(let start)?: camera?.orbit(by: translation, from: start)
                case .pan(let start)?: camera?.pan(by: translation, from: start, in: size)
                case nil: break
                }
            },
            up: { _, _, _ in gesture = nil },
            hover: { _ in },
            zoom: { factor in
                flight?.cancel()
                camera?.zoom(by: factor)
            }
        )
    }
}
