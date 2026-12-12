import PCBCore
import PCBRules
import SwiftUI

/// What's drawn over the 3D board, as on the board view: the connections
/// still to route, the pill offering to re-route what a move broke, and the
/// board's size while a corner is dragged.
extension Board3DView {
    // MARK: - Airwires

    /// Thin lines from pad to pad for the connections not routed yet, over
    /// everything. Lines to parts being dragged follow them.
    @ViewBuilder
    func airwireLayer(in size: CGSize) -> some View {
        let lines = editor.analysis.ratsnest
        if !lines.isEmpty, camera != nil {
            Canvas { context, _ in
                drawAirwires(lines, in: &context, size: size)
            }
            .allowsHitTesting(false)
        }
    }

    private func drawAirwires(_ lines: [RatsnestLine], in context: inout GraphicsContext, size: CGSize) {
        guard let camera else { return }
        let design = editor.design
        let thickness = design.board.stackup.thickness.millimeters
        let bottom = Set(design.parts.filter { $0.placement.side == .bottom }.map(\.id))
        var moving: Set<ID<Part>> = [], offset = Point.zero
        if case .move(let parts, _, _, let by)? = gesture {
            moving = parts
            offset = by
        }
        // Each end on the face its part is on.
        func end(_ point: Point, of part: ID<Part>) -> CGPoint? {
            let position = moving.contains(part) ? point + offset : point
            return camera.project(OrbitCamera.world(position, height: bottom.contains(part) ? 0 : thickness), in: size)
        }
        var path = Path()
        for line in lines {
            guard let start = end(line.start, of: line.from.part), let finish = end(line.end, of: line.to.part) else { continue }
            path.move(to: start)
            path.addLine(to: finish)
        }
        context.stroke(path, with: .color(.white.opacity(0.8)), lineWidth: 1)
    }

    // MARK: - Broken connections

    /// The connections the last move broke, once the board as it is has
    /// been checked (an older check would point at the wrong pieces).
    var brokenConnections: BrokenConnections? {
        let analysis = editor.analysis
        guard analysis.revision == editor.document.revision else { return nil }
        let broken = analysis.brokenConnections(in: editor.design, moved: movedParts)
        return broken.isEmpty ? nil : broken
    }

    /// "3 connections broken · Re-route these 3" above the moved part (below
    /// it when there's no room above), following it as the board turns.
    /// Re-routing is local and free, one undoable step.
    @ViewBuilder
    func repairLayer(in size: CGSize) -> some View {
        if !isEditingBoard, let broken = brokenConnections, broken.nets != dismissedRepair,
           let anchor = repairAnchor(for: broken, in: size) {
            let activity = editor.aiActivity?.title
            RepairPill(
                connections: broken.connections,
                busy: activity == RepairPill.busyTitle,
                blocked: activity != nil,
                compact: pillDock != nil,
                repair: { editor.repair(broken) },
                dismiss: { dismissedRepair = broken.nets }
            )
            .fixedSize()
            .onGeometryChange(for: CGSize.self) { $0.size } action: { pillSize = $0 }
            .position(pillDock.map { dock in
                let frame = dock.frame(for: pillSize, width: size.width)
                return CGPoint(x: frame.midX, y: frame.midY)
            } ?? pillCenter(above: anchor, in: size))
            .transition(.opacity)
        }
    }

    /// Parts or the board being dragged: the pill steps aside meanwhile.
    private var isEditingBoard: Bool {
        switch gesture {
        case .move?, .resize?: true
        default: false
        }
    }

    /// Where on screen the moved parts on the broken nets are (or else the
    /// broken pieces): the middle across, and their top and bottom.
    private func repairAnchor(for broken: BrokenConnections, in size: CGSize) -> (x: CGFloat, top: CGFloat, bottom: CGFloat)? {
        guard let camera else { return nil }
        let design = editor.design
        let thickness = design.board.stackup.thickness.millimeters
        var corners: [SIMD3<Float>] = []
        for part in design.parts where broken.parts.contains(part.id) {
            guard let bounds = design.courtyard(of: part)?.bounds else { continue }
            // The part's box: from the face it's on to its top.
            let height = max(design.footprint(of: part)?.height.millimeters ?? 0, 0.5)
            let levels = part.placement.side == .top ? [thickness, thickness + height] : [0, -height]
            for x in [bounds.min.x, bounds.max.x] {
                for y in [bounds.min.y, bounds.max.y] {
                    for level in levels { corners.append(OrbitCamera.world(Point(x: x, y: y), height: level)) }
                }
            }
        }
        if corners.isEmpty {
            let face = camera.isUnderneath ? 0 : thickness
            for track in design.tracks where broken.tracks.contains(track.id) {
                corners += [OrbitCamera.world(track.start, height: face), OrbitCamera.world(track.end, height: face)]
            }
        }
        let points = corners.compactMap { camera.project($0, in: size) }
        guard let left = points.map(\.x).min(), let right = points.map(\.x).max(),
              let top = points.map(\.y).min(), let bottom = points.map(\.y).max()
        else { return nil }
        return ((left + right) / 2, top, bottom)
    }

    /// Where a pill `pill` big (the re-route pill's size if not given)
    /// goes above `anchor`, or below it when there's no room, inside the view.
    func pillCenter(above anchor: (x: CGFloat, top: CGFloat, bottom: CGFloat), in size: CGSize, pill: CGSize? = nil) -> CGPoint {
        let margin: CGFloat = 4, gap: CGFloat = 4
        let pill = pill ?? pillSize
        let (width, height) = (max(pill.width, 1), max(pill.height, 1))
        var y = anchor.top - gap - height / 2
        if y - height / 2 < margin { y = anchor.bottom + gap + height / 2 }
        y = min(max(y, margin + height / 2), max(margin + height / 2, size.height - margin - height / 2))
        let x = min(max(anchor.x, margin + width / 2), max(margin + width / 2, size.width - margin - width / 2))
        return CGPoint(x: x.rounded(), y: y.rounded())
    }

    // MARK: - Resizing the board

    /// The corner of a rectangular board under the pointer, on the top face
    /// (seen from below, its corners aren't there to hold).
    func boardCorner(at location: CGPoint, in size: CGSize) -> BoardCorner? {
        guard editor.tool == .select, let camera, !camera.isUnderneath else { return nil }
        let board = editor.design.board
        guard case .rectangle = board.outline else { return nil }
        return BoardCorner.allCases.first { corner in
            guard let point = screenPoint(corner.grabPoint(on: board), in: size) else { return false }
            return hypot(point.x - location.x, point.y - location.y) <= 10
        }
    }

    /// The resize cursor for a corner as it appears on screen, however the
    /// board is turned.
    func cursorPosition(of corner: BoardCorner, in size: CGSize) -> ResizeCorner {
        let board = editor.design.board
        guard let center = screenPoint(board.bounds.center, in: size), let point = screenPoint(corner.point(of: board.bounds), in: size) else {
            return corner.cursorPosition
        }
        // Screen Y grows downward.
        switch (point.x >= center.x, point.y <= center.y) {
        case (true, true): return .topRight
        case (true, false): return .bottomRight
        case (false, true): return .topLeft
        case (false, false): return .bottomLeft
        }
    }

    /// The board, live, with the dragged corner under the pointer: on the
    /// half-millimeter grid (Option for free), at least 5 mm and twice the
    /// corner radius, at most 2 m.
    func dragResize(_ corner: BoardCorner, grab: Point, from frame: Rect, to location: CGPoint, in size: CGSize, free: Bool) {
        guard let point = boardPoint(at: location, in: size) else { return }
        // The square corner goes where the pointer is, less where on the
        // outline it took hold, so the board doesn't jump.
        let raw = point - grab
        let board = editor.design.board
        let resized = corner.resizedFrame(of: board, to: free ? raw : Self.snapped(raw))
        CursorShape.resize(cursorPosition(of: corner, in: size)).set()
        guard resized != frame else { return }
        gesture = .resize(corner: corner, grab: grab, frame: resized)
        scene?.previewBoard(board.resizedPreview(to: resized))
    }

    /// Lets go of a corner: the new size as one undoable step, the camera
    /// staying where it is.
    func endResize(_ frame: Rect, dragged: Bool) {
        let board = editor.design.board
        guard dragged, frame != board.bounds else {
            // Only a drag showed another board.
            if dragged { scene?.previewBoard(nil) }
            return
        }
        if editor.perform(.resizeBoard(to: frame)) {
            // The board starts at the origin, so moving its lower-left
            // corner moves everything on it the other way; the camera moves
            // with it, now rather than on the next update, so nothing jumps.
            keepStill(shiftedBy: Point(x: .zero - frame.min.x, y: .zero - frame.min.y))
            noteShown()
        } else {
            scene?.previewBoard(nil)
        }
    }

    /// The new board's width and height on its top face while a corner is
    /// dragged, as on the board view.
    @ViewBuilder
    func resizeLayer(in size: CGSize) -> some View {
        if case .resize(_, _, let frame)? = gesture, frame != editor.design.board.bounds {
            let board = editor.design.board.resizedPreview(to: frame)
            let gap = Length.mm(18 * millimetersPerPoint(in: size))
            Canvas { context, _ in
                for axis in [PlacementDimension.Axis.x, .y] {
                    let item = ShownDimension(
                        geometry: DimensionPicking.boardSizeGeometry(axis, of: board, gap: gap),
                        value: axis == .x ? frame.width : frame.height,
                        target: .board(axis),
                        color: Color(platform: Theme.Canvas.selection)
                    )
                    drawMeasure(item, labelled: true, in: &context, size: size)
                }
            }
            .allowsHitTesting(false)
        }
    }
}

extension BoardCorner {
    /// Where the corner is taken hold of: on the outline, in the middle of a
    /// rounded corner's arc.
    func grabPoint(on board: Board) -> Point {
        let square = point(of: board.bounds)
        guard case .rectangle(_, _, let radius) = board.outline else { return square }
        let inset = Length.mm(radius.millimeters * (1 - 1 / 2.0.squareRoot()))
        return Point(x: isRight ? square.x - inset : square.x + inset, y: isTop ? square.y - inset : square.y + inset)
    }

    /// The board with this corner at `point` and the opposite corner where
    /// it is, no smaller than its rounded corners allow nor bigger than any
    /// fab makes.
    func resizedFrame(of board: Board, to point: Point) -> Rect {
        let fixed = opposite.point(of: board.bounds)
        var smallest = Length.mm(5)
        if case .rectangle(_, _, let radius) = board.outline { smallest = max(smallest, radius * 2) }
        func clamp(_ value: Length, from anchor: Length, outward: Bool) -> Length {
            outward
                ? min(max(value, anchor + smallest), anchor + Board.largestSide)
                : max(min(value, anchor - smallest), anchor - Board.largestSide)
        }
        return Rect(fixed, Point(x: clamp(point.x, from: fixed.x, outward: isRight), y: clamp(point.y, from: fixed.y, outward: isTop)))
    }
}

extension Board {
    /// The board as it will be once resized to `frame` (in its current
    /// coordinates), shown while a corner is dragged: holes keep to their
    /// nearest edge, as resizing leaves them.
    func resizedPreview(to frame: Rect) -> Board {
        var board = self
        let old = bounds
        guard let outline = resizedRectangle(width: frame.width, height: frame.height),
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
}
