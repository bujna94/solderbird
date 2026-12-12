import PCBCore
import PCBLibrary
import PCBRules
import QuartzCore
import SwiftUI

/// The 2D board editor: draws the board and parts and turns pointer, touch
/// and keyboard input into edits. Mouse and trackpad input are in the Mac's
/// `BoardCanvasView+Mouse`, touches in the iPad and iPhone `+Touch`.
///
/// The view works in AppKit's coordinates (origin bottom-left, Y up), which
/// match board coordinates, so the only transform is a scale and an offset;
/// on iPad and iPhone the drawing and touches are flipped into them.
@MainActor
final class BoardCanvasView: PlatformView {
    weak var editor: EditorModel?

    var design = Design() {
        didSet {
            keepContentStill(from: oldValue)
            noteMoves(from: oldValue)
            // A part moved or deleted from under the pointer takes its bubble.
            if hoverBubble.content != nil, let hoverLocation {
                hoverBubble.hover(hoverContent(at: hoverLocation), at: hoverLocation, in: self)
            }
            needsDisplay = true
            reportFit()
        }
    }
    var selection: Set<ID<Part>> = [] {
        didSet {
            guard selection != oldValue else { return }
            // Parts and a dimension aren't selected together; Delete acts on one.
            if !selection.isEmpty { selectedDimension = nil }
            needsDisplay = true
        }
    }
    var selectedTexts: Set<ID<BoardText>> = [] {
        didSet {
            guard selectedTexts != oldValue else { return }
            if !selectedTexts.isEmpty { selectedDimension = nil }
            needsDisplay = true
        }
    }
    var problemParts: Set<ID<Part>> = [] { didSet { if problemParts != oldValue { needsDisplay = true } } }
    var selectedTracks: Set<ID<Track>> = [] { didSet { if selectedTracks != oldValue { needsDisplay = true } } }
    var selectedVias: Set<ID<Via>> = [] { didSet { if selectedVias != oldValue { needsDisplay = true } } }
    var selectedHoles: Set<ID<MountingHole>> = [] { didSet { if selectedHoles != oldValue { needsDisplay = true } } }
    var analysis: DesignAnalysis? { didSet { needsDisplay = true } }
    var activeLayer = CopperLayer.top { didSet { if activeLayer != oldValue { needsDisplay = true } } }
    var tool = EditorModel.Tool.select {
        didSet {
            guard tool != oldValue else { return }
            if tool != .route { cancelRoute() }
            if tool != .dimension { cancelDimension() }
            if tool != .text { cancelTextField() }
            boardSizeLinger?.invalidate()
            boardSizeLinger = nil
            hoverBubble.hide()
            needsDisplay = true
        }
    }
    /// The track being drawn with the route tool.
    var route: RouteState?
    /// The Dimension tool's picks and the value being typed.
    var dimensionTool = DimensionToolState()
    var selectedDimension: ID<PlacementDimension>? { didSet { if selectedDimension != oldValue { needsDisplay = true } } }
    /// Value labels as last drawn, for clicking.
    var dimensionLabels: [ID<PlacementDimension>: CGRect] = [:]
    /// The board's width and height labels, shown with the Dimension tool.
    var boardSizeLabels: [PlacementDimension.Axis: CGRect] = [:]
    var dimensionField: CanvasTextField?
    /// The value as the field first showed it.
    var dimensionFieldInitialText = ""
    /// The Text tool's field, and where on the board the text goes.
    var textField: CanvasTextField?
    var textFieldPosition: Point?

    /// Points per millimeter.
    private(set) var scale: CGFloat = 4 { didSet { hoverBubble.hide() } }
    /// The context being drawn into, while drawing.
    var drawingContext: CGContext?
    /// Where board coordinate (0, 0) sits in the view.
    private(set) var origin = CGPoint.zero { didSet { hoverBubble.hide() } }
    /// Until the user zooms or pans, the board stays fitted as the view resizes.
    private var followsFit = true { didSet { reportFit() } }
    /// Where floating panels cover the view; fitting keeps the board clear
    /// of them.
    var fitInsets = PlatformEdgeInsets() {
        didSet {
            guard !fitInsets.isSame(as: oldValue) else { return }
            if followsFit, window != nil, bounds.width > 0 { zoomToFit(animated: true) }
        }
    }
    /// What the last fit framed; the view no longer shows the whole board
    /// once parts reach beyond it.
    private var fittedArea: Rect?
    private var reportedFit: Bool?
    private var fittedSize = CGSize.zero

    static let gridStep = Length.mm(0.5)
    static let libraryDragPrefix = "simplepcb-part:"

    private enum Interaction {
        case none
        case pressing(on: ID<Part>, start: CGPoint)
        case pressingText(on: ID<BoardText>, start: CGPoint)
        case dragging(start: Point, anchor: Point, offset: Point)
        case marquee(start: CGPoint, current: CGPoint, base: Set<ID<Part>>, texts: Set<ID<BoardText>>)
        /// Dragging a corner of a rectangular board; `frame` is the new board
        /// in the current one's coordinates, `grab` where on the outline the
        /// corner was taken, from its square corner.
        case resizingBoard(corner: BoardCorner, frame: Rect, grab: Point)
    }

    private var interaction = Interaction.none
    private var hovered: ID<Part>?
    private var hoveredText: ID<BoardText>?
    private var hoveredCorner: BoardCorner?
    /// What the part under the pointer is, after a moment's rest.
    let hoverBubble = HoverBubble()
    private var hoverLocation: CGPoint?
    /// After a corner drag the board's size stays up a moment, to click
    /// and type an exact one.
    var boardSizeLinger: Timer?
    /// Where a corner drag being committed moves the board's contents.
    private var resizeShift: Point?
    /// The parts the last change moved (undo and redo too): their routed
    /// nets may have lost connections, to offer re-routing beside them.
    var movedParts: Set<ID<Part>> = []
    /// "Re-route these N", beside the moved part, while connections are broken.
    var repairPill: PlatformHostingView<RepairPill>?
    /// "Mounting hole · Remove", over the holes picked.
    var holePill: PlatformHostingView<HolePill>?
    /// The broken connections the pill was hidden for.
    var dismissedRepair: Set<ID<Net>>?
    /// On iPhone and iPad, where the re-route pill sits instead of beside
    /// the part.
    var pillDock: PillDock? {
        didSet { if pillDock != oldValue { updateRepairPill() } }
    }
    /// What the AI or the router is doing, if anything.
    var activity: String? { didSet { if activity != oldValue { needsDisplay = true } } }

    /// Parts are being dragged (the pill steps aside meanwhile).
    var isDraggingParts: Bool {
        if case .dragging = interaction { return true }
        return false
    }
    private var dropPreview: (part: LibraryPart, position: Point)?
    /// Where a problem just shown is, ringed for a moment.
    private var focusMark: Point?
    private var focusMarkTimer: Timer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setUpPlatform()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The view was laid out: a fitted board stays fitted.
    func layoutChanged() {
        if followsFit, bounds.width > 0, bounds.height > 0, bounds.size != fittedSize {
            zoomToFit()
        }
    }

    // MARK: - Viewport

    func viewPoint(_ point: Point) -> CGPoint {
        CGPoint(x: origin.x + point.x.millimeters * scale, y: origin.y + point.y.millimeters * scale)
    }

    func boardPoint(_ point: CGPoint) -> Point {
        .mm((point.x - origin.x) / scale, (point.y - origin.y) / scale)
    }

    /// Fits the board and its parts in view, gliding there when `animated`.
    func zoomToFit(animated: Bool = false) {
        let area = fitArea
        fittedArea = area
        let margin: CGFloat = 48
        let visible = clearArea
        let width = max(area.width.millimeters, 1)
        let height = max(area.height.millimeters, 1)
        let targetScale = max(0.2, min((visible.width - 2 * margin) / width, (visible.height - 2 * margin) / height))
        let center = area.center
        let targetOrigin = CGPoint(x: visible.midX - center.x.millimeters * targetScale, y: visible.midY - center.y.millimeters * targetScale)
        followsFit = true
        fittedSize = bounds.size
        fitAnimation?.link.invalidate()
        fitAnimation = nil
        if animated, window != nil, abs(targetScale / scale - 1) > 0.01 || hypot(targetOrigin.x - origin.x, targetOrigin.y - origin.y) > 1 {
            let link = makeDisplayLink(#selector(stepFitAnimation))
            fitAnimation = FitAnimation(
                link: link,
                start: CACurrentMediaTime(),
                focus: CGPoint(x: visible.midX, y: visible.midY),
                from: (scale, boardPoint(CGPoint(x: visible.midX, y: visible.midY))),
                to: (targetScale, center)
            )
            link.add(to: .main, forMode: .common)
        } else {
            scale = targetScale
            origin = targetOrigin
            needsDisplay = true
        }
    }

    /// The view less what floating panels cover, unless that leaves too
    /// little to be worth it.
    private var clearArea: CGRect {
        let clear = CGRect(
            x: bounds.minX + fitInsets.left,
            y: bounds.minY + fitInsets.bottom,
            width: bounds.width - fitInsets.left - fitInsets.right,
            height: bounds.height - fitInsets.top - fitInsets.bottom
        )
        return clear.width >= 200 && clear.height >= 160 ? clear : bounds
    }

    /// The board and every part's courtyard.
    private var fitArea: Rect {
        var area = design.board.bounds
        for part in design.parts {
            if let courtyard = design.courtyard(of: part) {
                area = area.union(courtyard.bounds)
            }
        }
        return area
    }

    private func reportFit() {
        let fitted = followsFit && fittedArea == fitArea
        guard fitted != reportedFit else { return }
        reportedFit = fitted
        // Not during SwiftUI's update of this view.
        DispatchQueue.main.async { [weak editor] in editor?.showsWholeBoard = fitted }
    }

    /// A glide to the fitted view: the point in the middle of the view and
    /// the zoom move together, the zoom evenly in proportion.
    private struct FitAnimation {
        let link: CADisplayLink
        let start: CFTimeInterval
        /// Where in the view the board's center ends up.
        let focus: CGPoint
        let from: (scale: CGFloat, center: Point)
        let to: (scale: CGFloat, center: Point)
        static let duration: CFTimeInterval = 0.35
    }

    private var fitAnimation: FitAnimation?

    @objc private func stepFitAnimation(_ link: CADisplayLink) {
        guard let animation = fitAnimation else { return link.invalidate() }
        let t = min((CACurrentMediaTime() - animation.start) / FitAnimation.duration, 1)
        let eased = 1 - pow(1 - t, 3)
        scale = animation.from.scale * pow(animation.to.scale / animation.from.scale, eased)
        let x = animation.from.center.x.millimeters + (animation.to.center.x.millimeters - animation.from.center.x.millimeters) * eased
        let y = animation.from.center.y.millimeters + (animation.to.center.y.millimeters - animation.from.center.y.millimeters) * eased
        origin = CGPoint(x: animation.focus.x - x * scale, y: animation.focus.y - y * scale)
        needsDisplay = true
        if t >= 1 {
            link.invalidate()
            fitAnimation = nil
        }
    }

    /// The user took over the view; a glide in progress stops where it is.
    func stopFitAnimation() {
        fitAnimation?.link.invalidate()
        fitAnimation = nil
    }

    /// The display link holds the view; it can't wait for a window that's gone.
    func windowWillChange(toNone leaving: Bool) {
        if leaving { stopFitAnimation() }
    }

    /// A display link calling `selector` on this view each frame.
    private func makeDisplayLink(_ selector: Selector) -> CADisplayLink {
        #if os(macOS)
        displayLink(target: self, selector: selector)
        #else
        CADisplayLink(target: self, selector: selector)
        #endif
    }

    func zoom(by factor: CGFloat, around point: CGPoint) {
        stopFitAnimation()
        followsFit = false
        let anchor = boardPoint(point)
        scale = min(max(scale * factor, 0.2), 600)
        origin = CGPoint(x: point.x - anchor.x.millimeters * scale, y: point.y - anchor.y.millimeters * scale)
        needsDisplay = true
    }

    /// Glides to `point`, in the middle of the clear part of the view and
    /// close enough to see what's there, and rings it for a moment.
    func focus(on point: Point) {
        stopFitAnimation()
        followsFit = false
        let visible = clearArea
        let targetScale = max(scale, Self.focusScale)
        let middle = CGPoint(x: visible.midX, y: visible.midY)
        focusMark = point
        focusMarkTimer?.invalidate()
        focusMarkTimer = Timer.scheduledTimer(withTimeInterval: 1.6, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.focusMark = nil
                self?.needsDisplay = true
            }
        }
        guard window != nil else {
            scale = targetScale
            origin = CGPoint(x: middle.x - point.x.millimeters * targetScale, y: middle.y - point.y.millimeters * targetScale)
            needsDisplay = true
            return
        }
        let link = makeDisplayLink(#selector(stepFitAnimation))
        fitAnimation = FitAnimation(link: link, start: CACurrentMediaTime(), focus: middle, from: (scale, boardPoint(middle)), to: (targetScale, point))
        link.add(to: .main, forMode: .common)
    }

    /// Points per millimeter a problem is shown at, at least: pads and the
    /// gaps between them can be told apart.
    private static let focusScale: CGFloat = 12

    /// Zooms around the middle of the clear part of the view.
    func zoom(by factor: CGFloat) { zoom(by: factor, around: CGPoint(x: clearArea.midX, y: clearArea.midY)) }

    /// Scrolls the view by `delta` points (Y up), as two fingers on a
    /// trackpad do.
    func pan(by delta: CGSize) {
        stopFitAnimation()
        followsFit = false
        origin.x += delta.width
        origin.y += delta.height
        needsDisplay = true
    }

    // MARK: - Hit testing

    /// The working side, drawn over the other.
    private var workingSide: BoardSide {
        activeLayer == .bottom(of: design.board.stackup) ? .bottom : .top
    }

    /// The topmost part under `point`; parts on the working side win over
    /// those on the other.
    private func part(at point: CGPoint) -> Part? {
        let location = boardPoint(point)
        let other: BoardSide = workingSide == .top ? .bottom : .top
        let ordered = design.parts.filter { $0.placement.side == other } + design.parts.filter { $0.placement.side == workingSide }
        return ordered.last { part in
            design.courtyard(of: part)?.contains(location) == true
        }
    }

    // MARK: - Pointer

    /// A press (click or touch) at `location`, in view coordinates.
    func pointerDown(at location: CGPoint, clickCount: Int, modifiers: PointerModifiers) {
        hoverBubble.hide()
        // Taking focus from the Text tool's field adds what was typed.
        let typing = textField != nil
        takeFocus()
        let extend = modifiers.contains(.shift) || modifiers.contains(.command)

        if tool == .route {
            routeMouseDown(at: location, clickCount: clickCount)
            return
        }
        if tool == .dimension {
            dimensionMouseDown(at: location, clickCount: clickCount)
            return
        }
        if tool == .text {
            if !typing { textMouseDown(at: location) }
            return
        }
        if let id = dimensionLabel(at: location) {
            selectedDimension = id
            if clickCount == 2 { beginEditingDimension(id) }
            interaction = .none
            return
        }
        selectedDimension = nil
        // The board's size, still up after a corner drag: type an exact one.
        if let axis = boardSizeLabel(at: location) {
            endBoardSizeLinger()
            beginEditingBoardSize(axis)
            interaction = .none
            return
        }
        endBoardSizeLinger()

        if let corner = boardCorner(at: location) {
            interaction = .resizingBoard(corner: corner, frame: design.board.bounds, grab: grabPoint(of: corner) - corner.point(of: design.board.bounds))
            return
        }

        if let hole = hole(at: location) {
            updateSelection(extend ? selection : [])
            if !extend {
                updateTextSelection([])
                updateCopperSelection(tracks: [], vias: [])
            }
            updateHoleSelection(extend ? selectedHoles.symmetricDifference([hole.id]) : [hole.id])
            interaction = .none
            return
        }
        if !extend { updateHoleSelection([]) }

        // Text is printed over everything else, so it's picked first.
        if let text = text(at: location) {
            if extend {
                updateTextSelection(selectedTexts.symmetricDifference([text.id]))
            } else if !selectedTexts.contains(text.id) {
                updateSelection([])
                updateCopperSelection(tracks: [], vias: [])
                updateTextSelection([text.id])
            }
            interaction = selectedTexts.contains(text.id) ? .pressingText(on: text.id, start: location) : .none
            return
        }
        if !extend { updateTextSelection([]) }

        if let hit = copper(at: location) {
            var tracks = extend ? selectedTracks : [], vias = extend ? selectedVias : []
            switch hit {
            case .track(let id): tracks.formSymmetricDifference([id])
            case .via(let id): vias.formSymmetricDifference([id])
            }
            if !extend { updateSelection([]) }
            updateCopperSelection(tracks: tracks, vias: vias)
            interaction = .none
            return
        }
        if !extend { updateCopperSelection(tracks: [], vias: []) }

        if let part = part(at: location) {
            if extend {
                updateSelection(selection.symmetricDifference([part.id]))
            } else if !selection.contains(part.id) {
                updateSelection([part.id])
            }
            interaction = selection.contains(part.id) ? .pressing(on: part.id, start: location) : .none
        } else {
            if !extend { updateSelection([]) }
            interaction = .marquee(start: location, current: location, base: selection, texts: selectedTexts)
        }
    }

    func pointerDragged(to location: CGPoint, modifiers: PointerModifiers) {
        switch interaction {
        case .pressing(let id, let start):
            guard hypot(location.x - start.x, location.y - start.y) > 3, let anchor = design.part(id)?.placement.position else { return }
            if selectedPartsAreLocked || selectedTextsAreLocked {
                editor?.show(selectedPartsAreLocked ? "Locked parts can't be moved. Unlock them first." : "Locked text can't be moved. Unlock it first.")
                interaction = .none
                return
            }
            interaction = .dragging(start: boardPoint(start), anchor: anchor, offset: .zero)
            CursorShape.closedHand.set()
            pointerDragged(to: location, modifiers: modifiers)
        case .pressingText(let id, let start):
            guard hypot(location.x - start.x, location.y - start.y) > 3, let anchor = design.texts.first(where: { $0.id == id })?.position else { return }
            if selectedPartsAreLocked || selectedTextsAreLocked {
                editor?.show(selectedPartsAreLocked ? "Locked parts can't be moved. Unlock them first." : "Locked text can't be moved. Unlock it first.")
                interaction = .none
                return
            }
            interaction = .dragging(start: boardPoint(start), anchor: anchor, offset: .zero)
            CursorShape.closedHand.set()
            pointerDragged(to: location, modifiers: modifiers)
        case .dragging(let start, let anchor, _):
            let raw = boardPoint(location) - start
            let snap = !modifiers.contains(.option)
            let target = snap ? snapped(anchor + raw) : anchor + raw
            interaction = .dragging(start: start, anchor: anchor, offset: target - anchor)
            needsDisplay = true
        case .marquee(let start, _, let base, let baseTexts):
            interaction = .marquee(start: start, current: location, base: base, texts: baseTexts)
            let rect = marqueeRect(start, location)
            let hits = design.parts.filter { part in
                design.courtyard(of: part).map { $0.intersects(.rectangle(rect)) } ?? false
            }
            updateSelection(base.union(hits.map(\.id)))
            let texts = design.texts.filter { $0.outline.intersects(.rectangle(rect)) }
            updateTextSelection(baseTexts.union(texts.map(\.id)))
            needsDisplay = true
        case .resizingBoard(let corner, _, let grab):
            // The square corner goes where the pointer is, less where on the
            // outline it took hold, so the board doesn't jump.
            let raw = boardPoint(location) - grab
            let point = modifiers.contains(.option) ? raw : snapped(raw)
            interaction = .resizingBoard(corner: corner, frame: resizedFrame(dragging: corner, to: point), grab: grab)
            needsDisplay = true
        case .none:
            break
        }
    }

    func pointerUp(at location: CGPoint) {
        if case .dragging(_, _, let offset) = interaction, offset != .zero {
            interaction = .none
            editor?.moveSelection(by: offset)
        }
        if case .resizingBoard(_, let frame, _) = interaction, frame != design.board.bounds, let editor {
            interaction = .none
            // Known here even on a board with nothing on it to measure by.
            resizeShift = Point(x: -frame.min.x, y: -frame.min.y)
            if editor.perform(.resizeBoard(to: frame)) {
                // Now, not on SwiftUI's next update, so the board doesn't
                // flash in its old place.
                design = editor.design
                lingerBoardSize()
            }
            resizeShift = nil
        }
        interaction = .none
        updateCursor(at: location)
        needsDisplay = true
    }

    /// A press taken over by a second finger or the menu: whatever it
    /// started is dropped.
    func pointerCancelled() {
        interaction = .none
        needsDisplay = true
    }

    /// The pointer moved, with nothing pressed.
    func pointerMoved(to location: CGPoint) {
        hoverLocation = location
        if tool == .route {
            hoverBubble.hide()
            routeMouseMoved(to: location)
            CursorShape.crosshair.set()
            return
        }
        if tool == .dimension {
            hoverBubble.hide()
            dimensionMouseMoved(to: location)
            return
        }
        if tool == .text {
            hoverBubble.hide()
            CursorShape.iBeam.set()
            return
        }
        // Up while it's being looked at.
        if boardSizeLinger != nil, boardSizeLabel(at: location) != nil { lingerBoardSize() }
        hoveredCorner = boardCorner(at: location)
        let textID = hoveredCorner == nil ? text(at: location)?.id : nil
        let id = hoveredCorner == nil && textID == nil ? part(at: location)?.id : nil
        if id != hovered || textID != hoveredText {
            hovered = id
            hoveredText = textID
            needsDisplay = true
        }
        updateCursor(at: location)
        hoverBubble.hover(hoverContent(at: location), at: location, in: self)
    }

    func pointerExited() {
        hoverBubble.hide()
        hoverLocation = nil
        hovered = nil
        hoveredText = nil
        hoveredCorner = nil
        needsDisplay = true
    }

    /// The part menu at `location`, with what's there selected first; nil
    /// where there's nothing to have one for.
    func partMenu(at location: CGPoint) -> PlatformMenu? {
        if let text = text(at: location) {
            if !selectedTexts.contains(text.id) {
                updateSelection([])
                updateCopperSelection(tracks: [], vias: [])
                updateTextSelection([text.id])
            }
            return editor.map(PartMenu.make)
        }
        guard let part = part(at: location) else { return nil }
        if !selection.contains(part.id) {
            updateTextSelection([])
            updateSelection([part.id])
        }
        return editor.map(PartMenu.make)
    }

    /// Whether a press at `location` lands on something to pick or drag
    /// (or the tool takes every press); a finger elsewhere pans the view.
    func pressHitsSomething(at location: CGPoint) -> Bool {
        tool != .select || dimensionLabel(at: location) != nil || boardSizeLabel(at: location) != nil
            || boardCorner(at: location) != nil || text(at: location) != nil || copper(at: location) != nil || part(at: location) != nil
            || hole(at: location) != nil
    }

    /// Whether a finger here takes hold of something to drag. By touch only
    /// what's already selected moves: a finger on anything else moves the
    /// board, and a tap selects it, so moving the board never drags a part
    /// by accident. Tools other than Select, the board's size labels and its
    /// corners take hold as a press does.
    func touchGrabs(at location: CGPoint) -> Bool {
        if tool != .select || dimensionLabel(at: location) != nil || boardSizeLabel(at: location) != nil || boardCorner(at: location) != nil {
            return true
        }
        if let hole = hole(at: location) { return selectedHoles.contains(hole.id) }
        if let text = text(at: location) { return selectedTexts.contains(text.id) }
        if let hit = copper(at: location) {
            switch hit {
            case .track(let id): return selectedTracks.contains(id)
            case .via(let id): return selectedVias.contains(id)
            }
        }
        if let part = part(at: location) { return selection.contains(part.id) }
        return false
    }

    /// The mounting hole at `point`, give or take a fingertip, unless a
    /// part is there.
    func hole(at point: CGPoint) -> MountingHole? {
        guard tool == .select, part(at: point) == nil else { return nil }
        let location = boardPoint(point)
        let slop = Length.mm(min(Double(PointerSlop.hole) / scale, 5))
        return design.board.holes
            .map { ($0, $0.position.distance(to: location)) }
            .filter { $0.1 <= $0.0.diameter / 2 + slop }
            .min { $0.1 < $1.1 }?.0
    }

    private var selectedPartsAreLocked: Bool {
        design.parts.contains { selection.contains($0.id) && $0.locked }
    }

    private var selectedTextsAreLocked: Bool {
        design.texts.contains { selectedTexts.contains($0.id) && $0.locked }
    }

    private func updateCursor(at location: CGPoint) {
        if tool == .route || tool == .dimension {
            CursorShape.crosshair.set()
        } else if tool == .text {
            CursorShape.iBeam.set()
        } else if let corner = boardCorner(at: location) {
            CursorShape.resize(corner.cursorPosition).set()
        } else if boardSizeLabel(at: location) != nil || (part(at: location) == nil && hole(at: location) != nil) {
            CursorShape.pointingHand.set()
        } else {
            (text(at: location) != nil || part(at: location) != nil ? CursorShape.openHand : CursorShape.arrow).set()
        }
    }

    /// What the part under the pointer is, and the pin and net of the pad
    /// under it.
    private func hoverContent(at location: CGPoint) -> HoverBubbleContent? {
        guard tool == .select, hoveredCorner == nil, boardSizeLabel(at: location) == nil, dimensionLabel(at: location) == nil else { return nil }
        let point = boardPoint(location)
        let pad = design.padInstances().last { $0.contour.contains(point) }
        guard let part = pad.flatMap({ design.part($0.part) }) ?? part(at: location) else { return nil }
        guard let library = editor?.library else { return nil }
        var pin: String?
        if let pad, pad.part == part.id {
            var text = "Pin \(pad.pad.number)"
            if let name = design.symbol(of: part)?.pinMap()[pad.pad.number]?.name, !name.isEmpty, name != "~", name != pad.pad.number {
                text += " (\(DisplayText.pinName(name)))"
            }
            pin = text + " · " + (pad.net.flatMap { design.net($0)?.name } ?? "not connected")
        }
        return HoverBubbleContent(PartDescription(part, in: design, library: library), pin: pin)
    }

    /// The board starts at the origin, so moving its lower-left corner (or
    /// undoing that) moves everything on it the other way in board
    /// coordinates. The view moves with it, so nothing jumps on screen.
    private func keepContentStill(from old: Design) {
        guard old.board.bounds.width != design.board.bounds.width || old.board.bounds.height != design.board.bounds.height else { return }
        guard let shift = resizeShift ?? contentShift(from: old), shift != .zero else { return }
        origin.x -= shift.x.millimeters * scale
        origin.y -= shift.y.millimeters * scale
    }

    /// How far everything on the board moved together since `old`, as it
    /// does when a resize (or its undo) moves the board's lower-left corner.
    private func contentShift(from old: Design) -> Point? {
        func moves<T: Identifiable>(_ before: [T], _ after: [T], _ position: (T) -> Point) -> [Point]? {
            let old = Dictionary(before.map { ($0.id, position($0)) }, uniquingKeysWith: { first, _ in first })
            let shifts = after.compactMap { item in old[item.id].map { position(item) - $0 } }
            return shifts.count == after.count ? shifts : nil
        }
        guard let parts = moves(old.parts, design.parts, \.placement.position),
              let vias = moves(old.vias, design.vias, \.position),
              let tracks = moves(old.tracks, design.tracks, \.start) else { return nil }
        let shifts = Set(parts + vias + tracks)
        return shifts.count == 1 ? shifts.first : nil
    }

    /// The corner of a rectangular board under `point`, which dragging
    /// resizes.
    private func boardCorner(at point: CGPoint) -> BoardCorner? {
        guard tool == .select, case .rectangle = design.board.outline else { return nil }
        return BoardCorner.allCases.first { corner in
            let view = viewPoint(grabPoint(of: corner))
            return hypot(view.x - point.x, view.y - point.y) <= 8
        }
    }

    /// Where a corner is taken hold of: on the outline, in the middle of a
    /// rounded corner's arc.
    func grabPoint(of corner: BoardCorner) -> Point {
        let square = corner.point(of: design.board.bounds)
        guard case .rectangle(_, _, let radius) = design.board.outline else { return square }
        let inset = Length.mm(radius.millimeters * (1 - 1 / 2.0.squareRoot()))
        return Point(x: corner.isRight ? square.x - inset : square.x + inset, y: corner.isTop ? square.y - inset : square.y + inset)
    }

    /// The board with `corner` at `point` and the opposite corner where it
    /// is, no smaller than its rounded corners allow nor bigger than any fab
    /// makes.
    private func resizedFrame(dragging corner: BoardCorner, to point: Point) -> Rect {
        let bounds = design.board.bounds
        let fixed = corner.opposite.point(of: bounds)
        var smallest = Length.mm(5)
        if case .rectangle(_, _, let radius) = design.board.outline { smallest = max(smallest, radius * 2) }
        func clamp(_ value: Length, from anchor: Length, outward: Bool) -> Length {
            outward
                ? min(max(value, anchor + smallest), anchor + Board.largestSide)
                : max(min(value, anchor - smallest), anchor - Board.largestSide)
        }
        let x = clamp(point.x, from: fixed.x, outward: corner.isRight)
        let y = clamp(point.y, from: fixed.y, outward: corner.isTop)
        return Rect(fixed, Point(x: x, y: y))
    }

    private enum CopperHit {
        case track(ID<Track>)
        case via(ID<Via>)
    }

    /// The via or track under `point`, active layer first.
    ///
    /// A part is drawn over the copper, so over a part the click is the
    /// part's: always on its pads, and elsewhere unless it's right on a
    /// track or via (no slop), which is how one under a part is picked.
    private func copper(at point: CGPoint) -> CopperHit? {
        let location = boardPoint(point)
        let overPart = part(at: point) != nil
        if overPart, design.padInstances().contains(where: { $0.contour.contains(location) }) { return nil }
        let slop = overPart ? Length.zero : Length.mm(2 / scale)
        if let via = design.vias.last(where: { $0.position.distance(to: location) <= $0.diameter / 2 + slop }) {
            return .via(via.id)
        }
        let ordered = design.tracks.filter { $0.layer == activeLayer } + design.tracks.filter { $0.layer != activeLayer }
        for track in ordered where Contour(start: track.start, segments: [.line(to: track.end), .line(to: track.start)]).distance(from: location) <= track.width / 2 + slop {
            return .track(track.id)
        }
        return nil
    }

    private func updateCopperSelection(tracks: Set<ID<Track>>, vias: Set<ID<Via>>) {
        selectedTracks = tracks
        selectedVias = vias
        editor?.selectedTracks = tracks
        editor?.selectedVias = vias
    }

    private func updateSelection(_ newSelection: Set<ID<Part>>) {
        selection = newSelection
        editor?.selection = newSelection
    }

    private func updateTextSelection(_ texts: Set<ID<BoardText>>) {
        selectedTexts = texts
        editor?.selectedTexts = texts
    }

    private func updateHoleSelection(_ holes: Set<ID<MountingHole>>) {
        selectedHoles = holes
        editor?.selectedHoles = holes
    }

    private func snapped(_ point: Point) -> Point {
        let step = Self.gridStep.nanometers
        func snap(_ value: Length) -> Length {
            .nm(Int64((Double(value.nanometers) / Double(step)).rounded()) * step)
        }
        return Point(x: snap(point.x), y: snap(point.y))
    }

    private func marqueeRect(_ a: CGPoint, _ b: CGPoint) -> Rect {
        Rect(boardPoint(a), boardPoint(b))
    }

    // MARK: - Keyboard

    /// A key pressed while the board has focus; false when it's not one
    /// of the board's, to pass on.
    func keyPressed(_ event: KeyInput) -> Bool {
        // ⌘-keys belong to the menus, even ones no menu item claims. ⌘A
        // reaches here only without an Edit › Select All to take it.
        if event.modifiers.contains(.command) {
            guard event.characters == "a" else { return false }
            selectEverything()
            return true
        }
        let shift = event.modifiers.contains(.shift)
        let key = event.characters.lowercased()
        // Zooming works whatever else is going on, a track being drawn too.
        switch key {
        case "0": zoomToFit(animated: true); return true
        case "+", "=": zoom(by: 1.5); return true
        case "-": zoom(by: 1 / 1.5); return true
        default: break
        }
        if route != nil {
            switch event.special {
            case .delete?: removeLastSegment(); return true
            case .enter?: finishRoute(); return true
            default: break
            }
            switch key {
            case "v": placeVia(); return true
            case "/": toggleRoutePosture(); return true
            case "\u{1b}": cancelRoute(); return true
            default: break
            }
        }
        switch key {
        case "x": editor?.tool = tool == .route ? .select : .route; return true
        case "d": editor?.tool = tool == .dimension ? .select : .dimension; return true
        case "t": editor?.tool = tool == .text ? .select : .text; return true
        default: break
        }
        if tool == .text, key == "\u{1b}" {
            editor?.tool = .select
            return true
        }
        if tool == .dimension, key == "\u{1b}" {
            cancelCurrent()
            return true
        }
        if tool == .route, key == "\u{1b}" {
            editor?.tool = .select
            return true
        }
        let step = shift ? Self.gridStep * 10 : Self.gridStep
        switch event.special {
        case .delete?:
            if let id = selectedDimension {
                selectedDimension = nil
                editor?.perform(.removeDimensions([id]))
            } else {
                deleteSelection()
            }
            return true
        case .leftArrow?: editor?.nudgeSelection(by: Point(x: -step, y: .zero)); return true
        case .rightArrow?: editor?.nudgeSelection(by: Point(x: step, y: .zero)); return true
        case .upArrow?: editor?.nudgeSelection(by: Point(x: .zero, y: step)); return true
        case .downArrow?: editor?.nudgeSelection(by: Point(x: .zero, y: -step)); return true
        default: break
        }
        switch key {
        case "r": editor?.rotateSelection(clockwise: shift)
        case "f": flipSelection()
        case "l": toggleLock()
        case "\u{1b}":
            updateSelection([])
            updateTextSelection([])
        default: return false
        }
        return true
    }

    /// Escape (or ⌘. on the Mac): steps back out of whatever is going on.
    func cancelCurrent() {
        if dimensionField != nil || dimensionTool.pending != nil {
            cancelDimension()
            takeFocus()
        } else if route != nil {
            cancelRoute()
        } else if tool == .dimension, dimensionTool.first != nil || dimensionTool.pending != nil {
            cancelDimension()
        } else if textField != nil {
            cancelTextField()
        } else if tool == .route || tool == .dimension || tool == .text {
            editor?.tool = .select
        } else {
            updateSelection([])
            updateCopperSelection(tracks: [], vias: [])
            updateTextSelection([])
        }
    }

    @objc private func rotateSelection() { editor?.rotateSelection() }
    @objc private func flipSelection() { editor?.flipSelection() }
    @objc private func toggleLock() { editor?.toggleLockSelection() }
    @objc private func deleteSelection() { editor?.deleteSelection() }

    /// Edit › Select All (⌘A): every part, as Part › Select All Parts.
    func selectEverything() {
        guard let editor else { return }
        editor.selectAll()
        updateCopperSelection(tracks: [], vias: [])
        updateTextSelection(editor.selectedTexts)
        updateSelection(editor.selection)
    }

    // MARK: - Drag and drop from the library

    // SwiftUI delivers library drags (see `BoardCanvas`); the canvas shows
    // where the part will land and places it. Points are in SwiftUI's
    // top-left coordinates.

    func libraryPart(fromDrag string: String) -> LibraryPart? {
        guard string.hasPrefix(Self.libraryDragPrefix) else { return nil }
        return editor?.library.part(id: String(string.dropFirst(Self.libraryDragPrefix.count)))
    }

    private func dropPoint(_ point: CGPoint) -> Point {
        snapped(boardPoint(CGPoint(x: point.x, y: bounds.height - point.y)))
    }

    func previewDrop(of part: LibraryPart, at point: CGPoint) {
        dropPreview = (part, dropPoint(point))
        needsDisplay = true
    }

    func endDropPreview() {
        dropPreview = nil
        needsDisplay = true
    }

    func drop(_ part: LibraryPart, at point: CGPoint) {
        endDropPreview()
        takeFocus()
        editor?.place(part, at: dropPoint(point))
    }

    // MARK: - Drawing

    /// Draws the canvas into `context`, in view coordinates (Y up).
    func drawContents(in context: CGContext, dirtyRect: CGRect) {
        drawingContext = context
        defer { drawingContext = nil }
        context.setFillColor(Theme.Canvas.background.cgColor)
        context.fill(dirtyRect)

        let renderer = CanvasRenderer(context: context, scale: scale, origin: origin, mask: design.board.solderMask)
        let resizing: Board?
        if case .resizingBoard(_, let frame, _) = interaction {
            resizing = previewBoard(frame)
        } else {
            resizing = nil
        }
        renderer.drawBoard(resizing ?? design.board)
        if resizing == nil {
            for hole in design.board.holes where selectedHoles.contains(hole.id) { renderer.drawSelectedHole(hole) }
        }
        drawCopper(with: renderer)

        let dragOffset: Point
        if case .dragging(_, _, let offset) = interaction { dragOffset = offset } else { dragOffset = .zero }

        // The other side first, faded, as if seen through the board; its
        // color already says which side it is, so it stays readable.
        let other: BoardSide = workingSide == .top ? .bottom : .top
        for side in [other, workingSide] {
            context.setAlpha(side == workingSide ? 1 : 0.65)
            defer { context.setAlpha(1) }
            for part in design.parts where part.placement.side == side {
                guard let footprint = design.footprint(of: part) else { continue }
                var placement = part.placement
                let isSelected = selection.contains(part.id)
                if isSelected { placement.position = placement.position + dragOffset }
                let state = CanvasRenderer.PartState(
                    selected: isSelected,
                    hovered: hovered == part.id,
                    problem: problemParts.contains(part.id),
                    locked: part.locked
                )
                renderer.drawPart(footprint, reference: part.reference, placement: placement, state: state, name: analysis?.partNames[part.id]?.text(at: placement))
            }
            for text in design.texts where text.side == side {
                let isSelected = selectedTexts.contains(text.id)
                renderer.drawText(
                    text, color: renderer.silkscreenColor(side),
                    offset: isSelected ? dragOffset : .zero,
                    selected: isSelected, hovered: hoveredText == text.id
                )
            }
        }

        drawRouteAndRatsnest(with: renderer)
        drawDimensions(dragOffset: dragOffset)

        if let preview = dropPreview {
            context.setAlpha(0.6)
            renderer.drawPart(preview.part.footprint, reference: preview.part.referencePrefix + "?", placement: Placement(position: preview.position, side: workingSide), state: .init(selected: true))
            context.setAlpha(1)
        }

        if let resizing {
            drawBoardSize(of: resizing)
        }

        if let focusMark {
            let center = viewPoint(focusMark)
            let ring = CGRect(x: center.x - 14, y: center.y - 14, width: 28, height: 28)
            context.setLineWidth(4)
            context.setStrokeColor(PlatformColor.white.withAlphaComponent(0.7).cgColor)
            context.strokeEllipse(in: ring)
            context.setLineWidth(2)
            context.setStrokeColor(Theme.Canvas.problem.cgColor)
            context.strokeEllipse(in: ring)
        }

        if case .marquee(let start, let current, _, _) = interaction {
            let rect = CGRect(x: min(start.x, current.x), y: min(start.y, current.y), width: abs(current.x - start.x), height: abs(current.y - start.y))
            context.setFillColor(Theme.Canvas.marqueeFill.cgColor)
            context.fill(rect)
            context.setStrokeColor(Theme.Canvas.selection.cgColor)
            context.setLineWidth(1)
            context.stroke(rect.insetBy(dx: 0.5, dy: 0.5))
        }
    }
}

/// A corner of the board's bounding box.
enum BoardCorner: CaseIterable {
    case bottomLeft, bottomRight, topRight, topLeft

    var isRight: Bool { self == .bottomRight || self == .topRight }
    var isTop: Bool { self == .topLeft || self == .topRight }

    var opposite: BoardCorner {
        switch self {
        case .bottomLeft: .topRight
        case .bottomRight: .topLeft
        case .topRight: .bottomLeft
        case .topLeft: .bottomRight
        }
    }

    func point(of rect: Rect) -> Point {
        Point(x: isRight ? rect.max.x : rect.min.x, y: isTop ? rect.max.y : rect.min.y)
    }

    var cursorPosition: ResizeCorner {
        switch self {
        case .bottomLeft: .bottomLeft
        case .bottomRight: .bottomRight
        case .topRight: .topRight
        case .topLeft: .topLeft
        }
    }
}

extension BoardCanvasView {
    /// The board as it will be once resized to `frame`, drawn while a corner
    /// is dragged: holes keep to their nearest edge, as resizing leaves them.
    fileprivate func previewBoard(_ frame: Rect) -> Board {
        var board = design.board
        let old = board.bounds
        guard let outline = board.resizedRectangle(width: frame.width, height: frame.height),
              case .rectangle(_, _, let radius) = outline
        else { return board }
        board.outline = .custom(.rectangle(frame, cornerRadius: radius))
        for index in board.holes.indices {
            var position = board.holes[index].position
            position.x += position.x * 2 > old.width ? frame.max.x - old.max.x : frame.min.x
            position.y += position.y * 2 > old.height ? frame.max.y - old.max.y : frame.min.y
            board.holes[index].position = position
        }
        return board
    }

    /// Inactive layers first and dimmed, then the active layer on top.
    fileprivate func drawCopper(with renderer: CanvasRenderer) {
        let stackup = design.board.stackup
        let layers = (0..<stackup.copperLayerCount).map(CopperLayer.init(index:))
        let ordered = layers.filter { $0 != activeLayer }.reversed() + [activeLayer]
        let dead = currentDeadCopper
        for layer in ordered {
            let active = layer == activeLayer
            let color = Theme.Board.copperLayer(layer, of: stackup)
            for zone in design.zones where zone.layer == layer {
                if let fill = analysis?.fills[zone.id] {
                    renderer.drawFill(fill, color: color.withAlphaComponent(active ? 0.32 : 0.08))
                }
            }
            for track in design.tracks where track.layer == layer && !dead.tracks.contains(track.id) {
                renderer.drawTrack(
                    from: track.start, to: track.end, width: track.width,
                    color: color.withAlphaComponent(active ? 0.95 : 0.45),
                    selected: selectedTracks.contains(track.id)
                )
            }
        }
        // A moved part's leftovers: red and dashed, on every layer alike.
        for track in design.tracks where dead.tracks.contains(track.id) {
            renderer.drawBrokenTrack(from: track.start, to: track.end, width: track.width, selected: selectedTracks.contains(track.id))
        }
        for via in design.vias {
            renderer.drawVia(via, selected: selectedVias.contains(via.id))
            if dead.vias.contains(via.id) { renderer.drawBrokenVia(via) }
        }
    }

    fileprivate func drawRouteAndRatsnest(with renderer: CanvasRenderer) {
        if let analysis {
            renderer.drawRatsnest(analysis.ratsnest)
        }
        guard let route else { return }
        let color = Theme.Board.copperLayer(route.layer, of: design.board.stackup)
        for track in route.tracks {
            renderer.drawTrack(from: track.start, to: track.end, width: track.width, color: Theme.Board.copperLayer(track.layer, of: design.board.stackup))
        }
        for via in route.vias {
            renderer.drawVia(via, selected: false)
        }
        var previous = route.end
        for point in previewPoints(for: route) {
            renderer.drawTrack(from: previous, to: point, width: route.width, color: color.withAlphaComponent(0.6))
            previous = point
        }
    }
}
