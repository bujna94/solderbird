import PCBCore
import PCBLibrary
import PCBRules
import RealityKit
import SwiftUI

/// The board in 3D, as editable as the board view: drag a part to move it
/// (⌘- or ⇧-click to add to the selection), drag a board corner to resize
/// the board, drop parts from the library where they should go. Dragging
/// anywhere else orbits (over the top or under the board), Shift-drag pans,
/// scroll or pinch zooms, double-clicking empty space resets the view.
/// Unrouted connections show as thin lines, and copper a move broke as red
/// dashes with a pill to re-route it.
struct Board3DView: View {
    let editor: EditorModel
    /// Where the cards and toolbar cover the view.
    var insets = EdgeInsets()
    /// On iPhone and iPad, where the re-route pill sits.
    var pillDock: PillDock?
    @State var scene: Board3DScene?
    @State private var cameraEntity: PerspectiveCamera?
    @State var camera: OrbitCamera?
    @State var gesture: Gesture?
    /// The pointer went past the click threshold during this press, so it's
    /// a drag even if it comes back.
    @State private var dragged = false
    /// The camera gliding back to the whole-board view.
    @State private var flight: Task<Void, Never>?
    /// The Dimension tool's picks, and the value being typed.
    @State var dimensionPick = DimensionPick3D()
    @State var dimensionInput: DimensionInput3D?
    @FocusState var dimensionInputFocused: Bool
    /// The Text tool's field, while text is being typed.
    @State var textInput: TextInput3D?
    @FocusState var textInputFocused: Bool
    /// The design as last seen, to tell what a change did.
    @State private var shownDesign: Design?
    /// The parts the last change moved (undo and redo too): their routed
    /// nets may have lost connections, to offer re-routing beside them.
    @State var movedParts: Set<ID<Part>> = []
    /// The broken connections the pill was hidden for.
    @State var dismissedRepair: Set<ID<Net>>?
    @State var pillSize = CGSize.zero
    @State var holePillSize = CGSize.zero
    /// A part being dragged in from the library, once its id is read.
    @State private var draggedPart: LibraryPart?

    #if DEBUG
    /// Lets snapshot mode compare where RealityKit projects a world point
    /// with where the view's own camera math puts it.
    @MainActor static var probe: ((_ project: (SIMD3<Float>) -> CGPoint?, _ camera: OrbitCamera?, _ size: CGSize) -> Void)?
    #endif

    enum Gesture {
        case orbit(from: OrbitCamera)
        case pan(from: OrbitCamera)
        /// Moving `parts`, grabbed at `grab` (board coordinates) when the drag began.
        case move(parts: Set<ID<Part>>, grab: Point, anchor: Point, offset: Point)
        /// Dragging a board corner; `frame` is the new board in the current
        /// one's coordinates, `grab` where on the outline the corner was
        /// taken, from its square corner.
        case resize(corner: BoardCorner, grab: Point, frame: Rect)
        case refused
    }

    var body: some View {
        GeometryReader { proxy in
            RealityView { content in
                let scene = Board3DScene(library: editor.library)
                content.add(scene.root)
                Self.addLighting(to: content)
                let cameraEntity = PerspectiveCamera()
                cameraEntity.camera.fieldOfViewInDegrees = OrbitCamera.fitting(width: 1, height: 1, target: .zero, aspect: 1).fieldOfView
                content.add(cameraEntity)
                updateScene(scene)
                let camera = camera ?? Self.fittingCamera(for: editor.design, in: proxy.size, insets: insets, side: editor.prefersSideView)
                cameraEntity.transform = camera.transform
                self.cameraEntity = cameraEntity
                self.camera = camera
                self.scene = scene
                // Reflections arrive a moment later; the board is usable before they do.
                if let environment = try? await StudioEnvironment.make() {
                    scene.root.components.set(ImageBasedLightComponent(source: .single(environment), intensityExponent: 0.4))
                    scene.root.components.set(ImageBasedLightReceiverComponent(imageBasedLight: scene.root))
                    Self.applyLightReceivers(in: scene.root)
                }
            } update: { content in
                if let scene {
                    updateScene(scene)
                    Self.applyLightReceivers(in: scene.root)
                }
                #if DEBUG
                Self.probe?({ content.project(point: $0, to: .local) }, camera, proxy.size)
                #endif
            }
            .overlay {
                airwireLayer(in: proxy.size)
            }
            .overlay {
                PointerInput(events: pointerEvents(in: proxy.size))
            }
            .overlay {
                if editor.tool == .dimension || dimensionInput != nil {
                    dimensionLayer(in: proxy.size)
                }
            }
            .overlay {
                textLayer(in: proxy.size)
            }
            .overlay {
                resizeLayer(in: proxy.size)
            }
            .overlay {
                repairLayer(in: proxy.size)
            }
            .overlay {
                holeLayer(in: proxy.size)
            }
            .onChange(of: editor.tool) {
                dimensionPick = DimensionPick3D()
                dimensionInput = nil
                if editor.tool != .text { textInput = nil }
            }
            .onDrop(of: [.plainText], delegate: LibraryDropOn3D(
                library: editor.library,
                part: $draggedPart,
                preview: { part, location in previewDrop(of: part, at: location, in: proxy.size) },
                drop: { part, location in drop(part, at: location, in: proxy.size) }
            ))
            .onChange(of: editor.zoomToFitRequest) {
                fly(to: wholeBoard(in: proxy.size))
            }
            .onChange(of: editor.zoomStepRequest) { _, step in
                flight?.cancel()
                camera?.zoom(by: Float(1 / step.factor))
            }
            .onChange(of: editor.focusRequest) { _, focus in
                guard let focus, let camera = Self.focusingCamera(on: [focus.point], side: focus.side, design: editor.design, in: proxy.size, insets: insets) else { return }
                fly(to: camera)
            }
            .onChange(of: camera, initial: true) {
                reportFit(in: proxy.size)
            }
            .onChange(of: proxy.size) { old, new in
                // Framed before the view had its size (or for the size it
                // had): framed again for the new one.
                if let camera, gesture == nil, camera == wholeBoard(in: old) {
                    self.camera = wholeBoard(in: new)
                }
                reportFit(in: new)
            }
            .onChange(of: editor.design.board) {
                reportFit(in: proxy.size)
            }
            .onChange(of: editor.document.revision, initial: true) {
                noteDesignChange()
            }
            .onChange(of: editor.workingSide) {
                // Choosing Bottom turns the board over; Top turns it back.
                guard let camera, camera.isUnderneath != (editor.workingSide == .bottom) else { return }
                fly(to: wholeBoard(in: proxy.size, underneath: editor.workingSide == .bottom))
            }
            .onChange(of: insets) {
                // Panels opening or closing keep a fitted board in the clear.
                if editor.showsWholeBoard { fly(to: wholeBoard(in: proxy.size)) }
            }
        }
        // Every check that finishes redraws the parts it marks (problems
        // cleared after an undo, say), which the scene's own update can
        // miss. Keyed on the check, not on what it found: a change of the
        // red parts seen only in between can slip past, leaving them red.
        .onChange(of: editor.latestAnalysis?.revision) {
            if let scene { updateScene(scene) }
        }
        .onChange(of: camera) { _, camera in
            if let camera { cameraEntity?.transform = camera.transform }
        }
        .background(
            LinearGradient(
                colors: [Color(platform: Theme.Canvas.background).opacity(0.85), Color(platform: Theme.Canvas.background)],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .accessibilityLabel("3D view of the board")
    }

    private func updateScene(_ scene: Board3DScene) {
        let analysis = editor.analysis
        // Copper a move left behind, once the board as it is has been
        // checked (an older check would mark the wrong pieces).
        let dead = analysis.revision == editor.document.revision ? analysis.deadCopper : DeadCopper()
        scene.update(design: editor.design, selection: editor.selection, problems: analysis.problemParts, dead: dead)
    }

    /// The whole board, centered in the part of the view `insets` leave clear.
    /// From the front corner, low, when `side`.
    static func fittingCamera(for design: Design, in size: CGSize, insets: EdgeInsets = EdgeInsets(), underneath: Bool = false, side: Bool = false) -> OrbitCamera {
        fittingCamera(
            for: design.board.bounds, height: design.board.stackup.thickness.millimeters, in: size, insets: insets, underneath: underneath,
            elevation: side ? OrbitCamera.sideElevation : 0.85, azimuth: side ? OrbitCamera.sideAzimuth : 0
        )
    }

    /// A close look at `points` (board coordinates) on the face `side`
    /// is on, a little steeper than the whole board, so pads between parts
    /// can be seen.
    static func focusingCamera(on points: [Point], side: BoardSide, design: Design, in size: CGSize, insets: EdgeInsets = EdgeInsets()) -> OrbitCamera? {
        guard let area = Rect.bounding(points) else { return nil }
        let width = max(area.width.millimeters + 10, 24), height = max(area.height.millimeters + 10, 20)
        let frame = Rect(area.center - Point.mm(width / 2, height / 2), area.center + Point.mm(width / 2, height / 2))
        let face = side == .top ? design.board.stackup.thickness.millimeters : 0
        return fittingCamera(for: frame, height: face, in: size, insets: insets, underneath: side == .bottom, elevation: 1.0)
    }

    /// `bounds` (board coordinates, at `height` mm above the bottom face)
    /// filling the part of the view `insets` leave clear.
    static func fittingCamera(for bounds: Rect, height: Double, in size: CGSize, insets: EdgeInsets = EdgeInsets(), underneath: Bool = false, elevation: Float = 0.85, azimuth: Float = 0) -> OrbitCamera {
        let target = OrbitCamera.world(bounds.center, height: height)
        var clear = CGSize(width: size.width - insets.leading - insets.trailing, height: size.height - insets.top - insets.bottom)
        if clear.width < 200 || clear.height < 160 || size.height <= 0 { clear = size }
        let aspect = clear.height > 0 ? clear.width / clear.height : 1.6
        var camera = azimuth == 0
            ? OrbitCamera.fitting(width: bounds.width.millimeters, height: bounds.height.millimeters, target: target, aspect: aspect, elevation: elevation)
            : OrbitCamera.fitting(width: bounds.width.millimeters, height: bounds.height.millimeters, target: target, aspect: aspect, azimuth: azimuth, elevation: elevation)
        if underneath { camera.elevation = -camera.elevation }
        guard clear != size else { return camera }
        // Fitted to the clear part's height, then slid to its middle.
        camera.distance *= Float(size.height / clear.height)
        let shift = CGSize(width: (insets.leading - insets.trailing) / 2, height: (insets.top - insets.bottom) / 2)
        camera.pan(by: shift, from: camera, in: size)
        return camera
    }

    // MARK: - Changes

    /// Notes which parts a change moved, for the re-route pill, and keeps
    /// the board still on screen when a resize (or its undo) moved
    /// everything on it.
    private func noteDesignChange() {
        let design = editor.design
        defer { shownDesign = design }
        guard let old = shownDesign else { return }
        let resized = old.board.bounds.width != design.board.bounds.width || old.board.bounds.height != design.board.bounds.height
        if resized, let shift = Board3DScene.contentShift(parts: old.parts, vias: old.vias, tracks: old.tracks, to: design) {
            if shift != .zero { keepStill(shiftedBy: shift) }
            return
        }
        let before = Dictionary(old.parts.map { ($0.id, $0.placement) }, uniquingKeysWith: { first, _ in first })
        let moved = Set(design.parts.filter { part in before[part.id].map { $0 != part.placement } ?? false }.map(\.id))
        if !moved.isEmpty { movedParts = moved }
    }

    /// Everything on the board moved by `shift` in board coordinates, as
    /// the board's lower-left corner moved: the camera follows, so nothing
    /// jumps and the view isn't framed again.
    func keepStill(shiftedBy shift: Point) {
        guard var moved = camera else { return }
        moved.target += SIMD3(Float(shift.x.millimeters) * 0.001, 0, -Float(shift.y.millimeters) * 0.001)
        flight?.cancel()
        camera = moved
    }

    /// Seen with the design as it is now, so a change made here isn't
    /// taken for someone else's.
    func noteShown() {
        shownDesign = editor.design
    }

    // MARK: - Pointer

    /// The part under the pointer. Parts on the far side of the board are
    /// hidden by it and can't be picked.
    private func part(at location: CGPoint, in size: CGSize) -> ID<Part>? {
        guard let camera, let scene else { return nil }
        let hidden: BoardSide = camera.isUnderneath ? .top : .bottom
        let excluded = Set(editor.design.parts.filter { $0.placement.side == hidden }.map(\.id))
        return scene.part(hitBy: camera.ray(through: location, in: size), excluding: excluded)
    }

    /// Where the pointer meets the face of the board the camera sees, in
    /// board coordinates.
    func boardPoint(at location: CGPoint, in size: CGSize) -> Point? {
        guard let camera else { return nil }
        let height = camera.isUnderneath ? 0 : Float(editor.design.board.stackup.thickness.millimeters) * 0.001
        return OrbitCamera.intersect(camera.ray(through: location, in: size), planeY: height).map(OrbitCamera.board)
    }

    private func pointerEvents(in size: CGSize) -> PointerInput.Events {
        PointerInput.Events(
            down: { location, modifiers, clickCount in
                flight?.cancel()
                // While Claude works the board can be turned and zoomed,
                // but nothing on it changes: Claude's edit would replace it.
                if editor.aiActivity != nil {
                    if let camera { gesture = modifiers.contains(.shift) ? .pan(from: camera) : .orbit(from: camera) }
                    return
                }
                if editor.tool == .dimension {
                    dimensionInput = nil
                    if let target = dimensionLabel(at: location, in: size) {
                        beginDimensionInput(target, in: size)
                        gesture = .refused
                    } else if let camera {
                        // Dragging still turns the board; a click picks.
                        gesture = modifiers.contains(.shift) ? .pan(from: camera) : .orbit(from: camera)
                    }
                    return
                }
                if editor.tool == .text, let camera {
                    // Dragging turns the board; a click opens the field.
                    gesture = modifiers.contains(.shift) ? .pan(from: camera) : .orbit(from: camera)
                    return
                }
                if let corner = boardCorner(at: location, in: size), let grab = boardPoint(at: location, in: size) {
                    gesture = .resize(corner: corner, grab: grab - corner.point(of: editor.design.board.bounds), frame: editor.design.board.bounds)
                    return
                }
                if clickCount == 2, part(at: location, in: size) == nil {
                    fly(to: wholeBoard(in: size))
                    gesture = .refused
                    return
                }
                gesture = beginGesture(at: location, in: size, modifiers: modifiers)
            },
            drag: { location, translation, modifiers in
                if hypot(translation.width, translation.height) > 3 { dragged = true }
                guard let gesture, dragged else { return }
                switch gesture {
                case .orbit(let start):
                    // Turned by hand: fitting the board goes back to the front view.
                    if editor.prefersSideView { editor.prefersSideView = false }
                    camera?.orbit(by: translation, from: start)
                case .pan(let start):
                    camera?.pan(by: translation, from: start, in: size)
                case .move(let parts, let grab, let anchor, _):
                    guard let point = boardPoint(at: location, in: size) else { return }
                    let raw = anchor + (point - grab)
                    let target = modifiers.contains(.option) ? raw : Self.snapped(raw)
                    let offset = target - anchor
                    self.gesture = .move(parts: parts, grab: grab, anchor: anchor, offset: offset)
                    preview(parts, offset: offset)
                    CursorShape.closedHand.set()
                case .resize(let corner, let grab, let frame):
                    dragResize(corner, grab: grab, from: frame, to: location, in: size, free: modifiers.contains(.option))
                case .refused:
                    break
                }
            },
            up: { location, translation, modifiers in
                defer {
                    gesture = nil
                    dragged = false
                }
                if case .resize(_, _, let frame)? = gesture {
                    endResize(frame, dragged: dragged)
                    updateCursor(at: location, in: size)
                    return
                }
                if !dragged {
                    if case .refused? = gesture { return }
                    if editor.aiActivity != nil { return }
                    if editor.tool == .dimension {
                        pickDimensionFeature(at: location, in: size)
                        return
                    }
                    if editor.tool == .text {
                        beginTextInput(at: location, in: size)
                        return
                    }
                    let extending = modifiers.contains(.shift) || modifiers.contains(.command)
                    if let id = part(at: location, in: size) {
                        select(id, extending: extending)
                    } else if let text = text(at: location, in: size) {
                        selectText(text.id, extending: extending)
                    } else if let hole = hole(at: location, in: size) {
                        selectHole(hole.id, extending: extending)
                    } else {
                        select(nil, extending: extending)
                    }
                    return
                }
                if case .move(let parts, _, _, let offset)? = gesture {
                    // Back where it was drawn before the edit (or before a
                    // drag that ended where it started).
                    preview(parts, offset: .zero)
                    if offset != .zero { editor.perform(.moveParts(parts, by: offset)) }
                }
                CursorShape.arrow.set()
            },
            hover: { location in
                guard gesture == nil else { return }
                if editor.tool == .dimension {
                    dimensionPick.hovered = location.flatMap { dimensionFeature(at: $0, in: size) }
                    CursorShape.crosshair.set()
                    return
                }
                if editor.tool == .text {
                    (location == nil ? CursorShape.arrow : CursorShape.iBeam).set()
                    return
                }
                guard let location else {
                    CursorShape.arrow.set()
                    return
                }
                updateCursor(at: location, in: size)
            },
            cancel: {
                if case .move(let parts, _, _, _)? = gesture { preview(parts, offset: .zero) }
                gesture = nil
                dragged = false
            },
            zoom: { factor in
                flight?.cancel()
                camera?.zoom(by: factor)
            },
            key: { event in
                key(event, in: size)
            },
            selectAll: {
                editor.selectAll()
            },
            menu: { location in
                guard editor.tool == .select else { return nil }
                if let id = part(at: location, in: size) {
                    if !editor.selection.contains(id) { select(id, extending: false) }
                } else if let text = text(at: location, in: size) {
                    if !editor.selectedTexts.contains(text.id) { selectText(text.id, extending: false) }
                } else {
                    return nil
                }
                return PartMenu.make(for: editor)
            },
            describe: { location in
                describe(at: location, in: size)
            }
        )
    }

    private func updateCursor(at location: CGPoint, in size: CGSize) {
        if editor.tool == .dimension {
            CursorShape.crosshair.set()
        } else if editor.tool == .text {
            CursorShape.iBeam.set()
        } else if let corner = boardCorner(at: location, in: size) {
            CursorShape.resize(cursorPosition(of: corner, in: size)).set()
        } else if part(at: location, in: size) != nil {
            CursorShape.openHand.set()
        } else {
            (hole(at: location, in: size) != nil ? CursorShape.pointingHand : CursorShape.arrow).set()
        }
    }

    /// What the part under the pointer is, and the pin and net of the pad
    /// under it, as on the board view.
    private func describe(at location: CGPoint, in size: CGSize) -> HoverBubbleContent? {
        guard editor.tool == .select, gesture == nil, boardCorner(at: location, in: size) == nil else { return nil }
        let design = editor.design
        let hit = part(at: location, in: size)
        // A pad on the face the camera sees, of the part under the pointer
        // (or of none, where a pad sticks out from under a part).
        let side: BoardSide = camera?.isUnderneath == true ? .bottom : .top
        let layer = side == .top ? CopperLayer.top : CopperLayer.bottom(of: design.board.stackup)
        let pad = boardPoint(at: location, in: size).flatMap { point in
            design.padInstances().last { $0.layers.contains(layer) && $0.contour.contains(point) && (hit == nil || $0.part == hit) }
        }
        guard let id = hit ?? pad?.part, let part = design.part(id) else { return nil }
        var pin: String?
        if let pad {
            var text = "Pin \(pad.pad.number)"
            if let name = design.symbol(of: part)?.pinMap()[pad.pad.number]?.name, !name.isEmpty, name != "~", name != pad.pad.number {
                text += " (\(DisplayText.pinName(name)))"
            }
            pin = text + " · " + (pad.net.flatMap { design.net($0)?.name } ?? "not connected")
        }
        return HoverBubbleContent(PartDescription(part, in: design, library: editor.library), pin: pin)
    }

    // MARK: - Keyboard

    /// The board view's keys, while the 3D view has focus.
    private func key(_ event: KeyInput, in size: CGSize) -> Bool {
        // ⌘-keys belong to the menus (Undo, Redo, Select All), even ones no
        // menu item claims.
        if event.modifiers.contains(.command) {
            // Only without an Edit › Select All to take it.
            guard event.characters == "a" else { return false }
            editor.selectAll()
            return true
        }
        let shift = event.modifiers.contains(.shift)
        switch event.characters {
        case "0":
            fly(to: wholeBoard(in: size))
            return true
        case "+", "=", "-":
            flight?.cancel()
            camera?.zoom(by: event.characters == "-" ? 1.5 : 1 / 1.5)
            return true
        default:
            break
        }
        switch event.special {
        case .delete?:
            editor.deleteSelection()
            return true
        case .leftArrow?, .rightArrow?, .upArrow?, .downArrow?:
            if let step = nudge(for: event.special!, by: shift ? BoardCanvasView.gridStep * 10 : BoardCanvasView.gridStep) {
                editor.nudgeSelection(by: step)
            }
            return true
        default:
            break
        }
        switch event.characters.lowercased() {
        case "r": editor.rotateSelection(clockwise: shift)
        case "f": editor.flipSelection()
        case "l": editor.toggleLockSelection()
        case "d": editor.tool = editor.tool == .dimension ? .select : .dimension
        case "t": editor.tool = editor.tool == .text ? .select : .text
        case "\u{1b}":
            if editor.tool == .dimension {
                if dimensionPick.first != nil { dimensionPick.first = nil } else { editor.tool = .select }
            } else if editor.tool == .text {
                editor.tool = .select
            } else {
                editor.clearSelection()
            }
        default: return false
        }
        return true
    }

    /// An arrow key's step along the board's axis nearest to that way on
    /// screen, so ↑ moves a part away from you however the board is turned.
    private func nudge(for key: KeyInput.Special, by step: Length) -> Point? {
        guard let camera else { return nil }
        let (right, up, forward) = camera.basis
        // Screen right and up, laid on the board (world X is board X, world
        // −Z is board Y). Edge on, "up" is straight ahead.
        let level = SIMD2(up.x, -up.z)
        let ahead = simd_length(level) > 1e-3 ? level : SIMD2(forward.x, -forward.z)
        let direction: SIMD2<Float> = switch key {
        case .rightArrow: SIMD2(right.x, -right.z)
        case .leftArrow: -SIMD2(right.x, -right.z)
        case .upArrow: ahead
        default: -ahead
        }
        guard simd_length(direction) > 1e-4 else { return nil }
        if abs(direction.x) >= abs(direction.y) {
            return Point(x: direction.x > 0 ? step : .zero - step, y: .zero)
        }
        return Point(x: .zero, y: direction.y > 0 ? step : .zero - step)
    }

    // MARK: - Camera

    /// The whole board from the side the camera is on, or from `underneath`.
    private func wholeBoard(in size: CGSize, underneath: Bool? = nil) -> OrbitCamera {
        Self.fittingCamera(for: editor.design, in: size, insets: insets, underneath: underneath ?? camera?.isUnderneath ?? false, side: editor.prefersSideView)
    }

    private func reportFit(in size: CGSize) {
        guard let camera else { return }
        let fit = wholeBoard(in: size)
        let turn = remainder(camera.azimuth - fit.azimuth, 2 * .pi)
        let fitted = simd_distance(camera.target, fit.target) < 1e-4 && abs(camera.distance / fit.distance - 1) < 0.01
            && abs(remainder(camera.elevation - fit.elevation, 2 * .pi)) < 0.01 && abs(turn) < 0.01
        if editor.showsWholeBoard != fitted { editor.showsWholeBoard = fitted }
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
                let t = min((ContinuousClock.now - began) / .milliseconds(450), 1)
                camera = start.interpolated(to: destination, by: Float(1 - pow(1 - t, 3)))
                if t >= 1 { break }
                try? await Task.sleep(for: .milliseconds(8))
            }
        }
    }

    // MARK: - Library drops

    /// Where a library part dragged to `location` would land, on the side of
    /// the board the camera is looking at.
    private func dropPlacement(at location: CGPoint, in size: CGSize) -> Placement? {
        guard let point = boardPoint(at: location, in: size) else { return nil }
        return Placement(position: Self.snapped(point), side: camera?.isUnderneath == true ? .bottom : .top)
    }

    /// The part being dragged in, see-through where it would land.
    private func previewDrop(of part: LibraryPart?, at location: CGPoint, in size: CGSize) {
        scene?.showGhost(of: part, at: part == nil ? nil : dropPlacement(at: location, in: size), thickness: editor.design.board.stackup.thickness)
    }

    private func drop(_ part: LibraryPart, at location: CGPoint, in size: CGSize) {
        scene?.showGhost(of: nil, at: nil, thickness: .zero)
        guard let placement = dropPlacement(at: location, in: size) else { return }
        editor.place(part, at: placement.position, side: placement.side)
    }

    // MARK: - Selection and moving

    private func beginGesture(at location: CGPoint, in size: CGSize, modifiers: PointerModifiers) -> Gesture? {
        guard let camera else { return nil }
        if modifiers.contains(.shift) { return .pan(from: camera) }
        guard let id = part(at: location, in: size), let grab = boardPoint(at: location, in: size),
              let anchor = editor.design.part(id)?.placement.position
        else { return .orbit(from: camera) }
        #if os(iOS)
        // By touch only what's selected moves, as in 2D: a finger on
        // another part turns the board, and a tap selects it.
        if !editor.selection.contains(id) { return .orbit(from: camera) }
        #endif
        // Dragging a selected part moves the whole selection, as in 2D.
        let parts = editor.selection.contains(id) ? editor.selection : [id]
        if parts.contains(where: { editor.design.part($0)?.locked == true }) {
            editor.show("Locked parts can't be moved. Unlock them first.")
            return .refused
        }
        if !editor.selection.contains(id), !modifiers.contains(.command) {
            editor.clearSelection()
            editor.selection = [id]
        }
        return .move(parts: parts, grab: grab, anchor: anchor, offset: .zero)
    }

    private func select(_ id: ID<Part>?, extending: Bool) {
        guard let id else {
            if !extending { editor.clearSelection() }
            return
        }
        if extending {
            editor.selection.formSymmetricDifference([id])
        } else {
            editor.clearSelection()
            editor.selection = [id]
        }
    }

    private func selectText(_ id: ID<BoardText>, extending: Bool) {
        if extending {
            editor.selectedTexts.formSymmetricDifference([id])
        } else {
            editor.clearSelection()
            editor.selectedTexts = [id]
        }
    }

    private func preview(_ parts: Set<ID<Part>>, offset: Point) {
        let thickness = editor.design.board.stackup.thickness
        for id in parts {
            guard var placement = editor.design.part(id)?.placement else { continue }
            placement.position = placement.position + offset
            scene?.preview(id, at: placement, thickness: thickness)
        }
    }

    static func snapped(_ point: Point) -> Point {
        let step = BoardCanvasView.gridStep.nanometers
        func snap(_ value: Length) -> Length { .nm(Int64((Double(value.nanometers) / Double(step)).rounded()) * step) }
        return Point(x: snap(point.x), y: snap(point.y))
    }

    // MARK: - Lighting

    static func addLighting(to content: some RealityViewContentProtocol) {
        let key = DirectionalLight()
        key.light.intensity = 2_600
        key.shadow = DirectionalLightComponent.Shadow(maximumDistance: 1, depthBias: 2)
        key.look(at: .zero, from: [0.25, 0.6, 0.35], relativeTo: nil)
        content.add(key)

        let fill = DirectionalLight()
        fill.light.intensity = 900
        fill.look(at: .zero, from: [-0.4, 0.3, -0.2], relativeTo: nil)
        content.add(fill)

        // For the underside, when the camera orbits below the board.
        let under = DirectionalLight()
        under.light.intensity = 1_600
        under.look(at: .zero, from: [0.2, -0.6, 0.35], relativeTo: nil)
        content.add(under)
    }

    /// Image-based light only reaches entities that opt in, including parts
    /// added after the scene was first built.
    static func applyLightReceivers(in root: Entity) {
        guard root.components.has(ImageBasedLightComponent.self) else { return }
        var stack = root.children.map { $0 }
        while let entity = stack.popLast() {
            if entity.components.has(ModelComponent.self), !entity.components.has(ImageBasedLightReceiverComponent.self) {
                entity.components.set(ImageBasedLightReceiverComponent(imageBasedLight: root))
            }
            stack.append(contentsOf: entity.children)
        }
    }
}

/// A part dragged from the library onto the 3D board: a see-through copy
/// follows the pointer, and it's placed where it's let go.
private struct LibraryDropOn3D: DropDelegate {
    let library: PartLibrary
    /// The part being dragged, once its id has been read.
    @Binding var part: LibraryPart?
    let preview: (LibraryPart?, CGPoint) -> Void
    let drop: (LibraryPart, CGPoint) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.plainText])
    }

    private func read(_ info: DropInfo, then use: @escaping @MainActor (LibraryPart) -> Void) {
        guard let provider = info.itemProviders(for: [.plainText]).first else { return }
        let prefix = BoardCanvasView.libraryDragPrefix
        let library = library
        _ = provider.loadTransferable(type: String.self) { result in
            guard let string = try? result.get(), string.hasPrefix(prefix) else { return }
            let id = String(string.dropFirst(prefix.count))
            Task { @MainActor in
                if let found = library.part(id: id) { use(found) }
            }
        }
    }

    func dropEntered(info: DropInfo) {
        let location = info.location
        read(info) { found in
            part = found
            preview(found, location)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        if let part { preview(part, info.location) }
        return DropProposal(operation: .copy)
    }

    func dropExited(info: DropInfo) {
        part = nil
        preview(nil, info.location)
    }

    func performDrop(info: DropInfo) -> Bool {
        defer { part = nil }
        if let part {
            drop(part, info.location)
            return true
        }
        // Let go before the id was read.
        let location = info.location
        read(info) { found in drop(found, location) }
        return true
    }
}

/// A soft studio backdrop for reflections, generated instead of shipping an
/// HDR image: bright overhead, neutral horizon, dark floor.
enum StudioEnvironment {
    @MainActor
    static func make() async throws -> EnvironmentResource {
        let width = 256, height = 128
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            let t = Double(y) / Double(height - 1)
            let brightness = t < 0.45 ? 0.95 - t * 0.6 : 0.68 - (t - 0.45) * 1.0
            for x in 0..<width {
                // Two soft-box highlights near the top.
                let dx1 = Double(x - width / 4), dx2 = Double(x - 3 * width / 4), dy = Double(y - height / 6)
                let box = exp(-(dx1 * dx1 + dy * dy) / 120) + 0.6 * exp(-(dx2 * dx2 + dy * dy) / 200)
                let value = UInt8(max(0, min(255, (brightness + box * 0.6) * 255)))
                let index = (y * width + x) * 4
                pixels[index] = value
                pixels[index + 1] = value
                pixels[index + 2] = UInt8(min(255, Double(value) * 1.03))
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        let image = CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )!
        return try await EnvironmentResource(equirectangular: image)
    }
}
